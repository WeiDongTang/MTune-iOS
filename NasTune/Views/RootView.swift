import SwiftUI
import UIKit

// MARK: - 导航枚举
enum NTTab: String, Hashable {
    case library, search, offline, settings
}

enum PadSection: String, Hashable, CaseIterable, Identifiable {
    case library, search, offline, queue, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library:   return "资料库"
        case .search:    return "搜索"
        case .offline:   return "离线"
        case .queue:     return "播放队列"
        case .settings:  return "设置"
        }
    }

    var icon: String {
        switch self {
        case .library:   return "square.stack.fill"
        case .search:    return "magnifyingglass"
        case .offline:   return "arrow.down.circle"
        case .queue:     return "list.bullet"
        case .settings:  return "gearshape"
        }
    }
}

// MARK: - 根视图
struct RootView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var network: NetworkMonitor

    // 首次启动引导只显示一次（引导页内部会把 completed 置 true，本绑定自动收起）
    @AppStorage("nt.onboarding.completed") private var onboardingCompleted = false
    #if !NASTUNE_APPSTORE
    @State private var showSourceManager = false
    #endif

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                PadRootView()
            } else {
                PhoneRootView()
            }
        }
        // 主题：唯一一处驱动点，跟随系统 / 深色 / 浅色
        .preferredColorScheme(preferredScheme)
        .onReceive(settings.$thirdPartyDownloadConfirmed) { value in
            downloads.rightsConfirmed = value
        }
        // 首次启动引导（iOS 网络/权限说明）
        .fullScreenCover(isPresented: Binding(
            get: { !onboardingCompleted },
            set: { newValue in if !newValue { onboardingCompleted = true } }
        )) {
            OnboardingView()
                .environmentObject(settings)
                .environmentObject(network)
        }
        #if !NASTUNE_APPSTORE
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenCustomSources)) { _ in
            // 引导页是 fullScreenCover：若在它收起的同一事务里立即 present 另一个 sheet，
            // sheet 会被吞掉（表现为「点了没反应」或卡在添加页）。延后到收起动画结束之后。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                showSourceManager = true
            }
        }
        .sheet(isPresented: $showSourceManager) {
            NavigationStack { CustomSourceManageView() }
                .environmentObject(settings)
        }
        #endif
        // 全局网络状态：无网络 / 仅蜂窝时给明确提示，而不是空白页
        .overlay(alignment: .top) {
            if network.shouldShowBanner {
                NetworkStatusBanner(text: network.bannerText)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: network.shouldShowBanner)
        .task {
            await library.load()
        }
        .sheet(isPresented: $player.isNowPlayingPresented) {
            NowPlayingView()
        }
        .sheet(isPresented: $player.isQueuePresented) {
            QueueView()
        }
    }

    private var preferredScheme: ColorScheme? {
        switch settings.themeMode {
        case .system: return nil
        case .dark:   return .dark
        case .light:  return .light
        }
    }
}

// MARK: - 网络状态横幅（非阻塞）
struct NetworkStatusBanner: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundColor(NT.amber)
                .font(.caption)
            Text(text)
                .font(.ntCap2)
                .foregroundColor(NT.ink)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(NT.amber.opacity(0.4), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - iPhone：4 Tab + 常驻横条 mini-player
struct PhoneRootView: View {
    @EnvironmentObject var player: PlayerEngine
    @State private var tab: NTTab = .library

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { LibraryView() }
                .tabItem { Label("资料库", systemImage: "square.stack.fill") }
                .tag(NTTab.library)
            NavigationStack { SearchView() }
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                .tag(NTTab.search)
            NavigationStack { OfflineView() }
                .tabItem { Label("离线", systemImage: "arrow.down.circle") }
                .tag(NTTab.offline)
            NavigationStack { SettingsView() }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(NTTab.settings)
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSettings)) { _ in
            tab = .settings
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.current != nil {
                MiniPlayerView()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }
}

// MARK: - iPad：NavigationSplitView 三栏（iOS 16 引入，正好够用）
struct PadRootView: View {
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var section: PadSection = .library

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            // iOS 上 List(selection:content:) 被标记为 unavailable（macOS-only 单选）。
            // 改用手动 selection + 行背景高亮，行为在 iPhone/iPad 一致且 iOS 16 可用。
            List {
                ForEach(PadSection.allCases) { item in
                    Button {
                        section = item
                    } label: {
                        Label(item.title, systemImage: item.icon)
                            .foregroundColor(section == item ? NT.brand : NT.ink)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(section == item ? NT.brandSoft : Color.clear)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("NasTune")
            .navigationBarTitleDisplayMode(.large)
            .navigationSplitViewColumnWidth(NT.sidebarW)
        } content: {
            Group {
                switch section {
                case .library:  LibraryView()
                case .search:   SearchView()
                case .offline:  OfflineView()
                case .queue:    QueueView(embedded: true)
                case .settings: SettingsView()
                }
            }
            .navigationSplitViewColumnWidth(NT.contentW)
        } detail: {
            PadNowPlayingPanel()
                .background(NT.canvas)
        }
        .navigationSplitViewStyle(.balanced)
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSettings)) { _ in
            section = .settings
        }
    }
}
