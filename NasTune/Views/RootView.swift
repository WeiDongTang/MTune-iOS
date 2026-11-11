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

// MARK: - 根视图统一弹层
/// 关键修复（v2.4）：同一个视图上叠加多个 `.sheet(isPresented:)` 时，SwiftUI 只会
/// 呈现其中一个，其余绑定即使被置 true 也不会弹出 —— 这正是此前
/// 「点 mini 播放条没有播放页」「设置里自定义源管理点不开」「队列点不开」的共同根因。
/// 改为单一 `.sheet(item:)` 按枚举切换，播放器 / 队列 / 自定义源管理共用这一个入口。
enum RootSheet: String, Identifiable {
    case nowPlaying, queue, sourceManager
    var id: String { rawValue }
}

// MARK: - 根视图
struct RootView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var network: NetworkMonitor
    @Environment(\.scenePhase) private var scenePhase

    // 首次启动引导只显示一次（引导页内部会把 completed 置 true，本绑定自动收起）
    @AppStorage("nt.onboarding.completed") private var onboardingCompleted = false
    @State private var activeSheet: RootSheet?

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
        // 首次启动引导：fullScreenCover 与 sheet 属不同类型，可以共存
        .fullScreenCover(isPresented: Binding(
            get: { !onboardingCompleted },
            set: { newValue in if !newValue { onboardingCompleted = true } }
        )) {
            OnboardingView()
                .environmentObject(settings)
                .environmentObject(network)
        }
        // 唯一的弹层入口：所有 sheet 都走这里，彻底消除多 sheet 互相吞掉的问题。
        // 统一注入环境对象，避免 sheet 内容因环境缺失导致按钮无响应。
        .sheet(item: $activeSheet) { sheet in
            rootSheetContent(sheet)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(settings)
                .environmentObject(downloads)
                .environmentObject(network)
        }
        // PlayerEngine 的两个布尔只作为「请求」标记，统一映射到 activeSheet
        .onChange(of: player.isNowPlayingPresented) { presented in
            if presented { activeSheet = .nowPlaying }
        }
        .onChange(of: player.isQueuePresented) { presented in
            if presented { activeSheet = .queue }
        }
        // 弹层收起（含用户下拉 dismiss）后复位标记，保证下次置 true 能再次触发 onChange
        .onChange(of: activeSheet) { newValue in
            if newValue == nil {
                player.isNowPlayingPresented = false
                player.isQueuePresented = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenCustomSources)) { _ in
            // 引导页是 fullScreenCover：等它收起动画结束再弹 sheet，避免被吞。
            // 已完成引导时几乎立即弹出，不再有可感知延迟。
            let delay: Double = onboardingCompleted ? 0.12 : 0.5
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                activeSheet = .sourceManager
            }
        }
        // CarPlay 列表点歌：CarPlaySceneDelegate 只发通知，这里负责真正播放。
        // 用字符串构造通知名，避免与 #if canImport(CarPlay) 的条件编译耦合。
        .onReceive(NotificationCenter.default.publisher(
            for: Notification.Name("nt.carplay.play"))) { note in
            guard let id = note.userInfo?["trackID"] as? String,
                  let track = library.tracks.first(where: { $0.id == id }) else { return }
            player.play(track: track, in: library.tracks)
        }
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
        // 切后台 / 失活时强制落盘所有设置（v2.4：避免上划杀进程后
        // 「默认音质」等修改回退）。放在 View 层读取 scenePhase 最稳妥。
        .onChange(of: scenePhase) { phase in
            if phase == .background || phase == .inactive {
                settings.persistAll()
            }
        }
        .task {
            await library.load()
        }
    }

    @ViewBuilder
    private func rootSheetContent(_ sheet: RootSheet) -> some View {
        switch sheet {
        case .nowPlaying:
            NowPlayingView()
        case .queue:
            // 队列页有 EditButton / 完成按钮，必须有 NavigationStack 才有 toolbar
            NavigationStack { QueueView() }
        case .sourceManager:
            #if !NASTUNE_APPSTORE
            NavigationStack { CustomSourceManageView() }
            #else
            EmptyView()
            #endif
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

// MARK: - iPhone：4 Tab + 悬浮 mini-player
/// v2.4 布局修复：此前把 mini-player 放进 `TabView.safeAreaInset(edge:.bottom)`，
/// iOS 16 不会把 tab bar 计入该 inset，卡片会直接压住底部标签（用户截图里
/// 「资料库/搜索/离线/设置」只露出半截）。改为 ZStack + GeometryReader 精确定位，
/// 让卡片落在 tab bar 上方，同时给每个页面内容留出等高的底部占位。
struct PhoneRootView: View {
    @EnvironmentObject var player: PlayerEngine
    @State private var tab: NTTab = .library

    private var hasMini: Bool { player.current != nil }
    private var reserved: CGFloat { hasMini ? NT.miniPlayerH + 18 : 0 }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                TabView(selection: $tab) {
                    NavigationStack { LibraryView().ntBottomSpacing(reserved) }
                        .tabItem { Label("资料库", systemImage: "square.stack.fill") }
                        .tag(NTTab.library)
                    NavigationStack { SearchView().ntBottomSpacing(reserved) }
                        .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                        .tag(NTTab.search)
                    NavigationStack { OfflineView().ntBottomSpacing(reserved) }
                        .tabItem { Label("离线", systemImage: "arrow.down.circle") }
                        .tag(NTTab.offline)
                    NavigationStack { SettingsView().ntBottomSpacing(reserved) }
                        .tabItem { Label("设置", systemImage: "gearshape") }
                        .tag(NTTab.settings)
                }

                if hasMini {
                    MiniPlayerView()
                        .padding(.horizontal, 12)
                        // tab bar 固定高度 + 屏幕底部安全区 + 8pt 间隙 = 卡片正好浮在标签上方，
                        // 不再压住「资料库/搜索/离线/设置」。
                        // 注意：这里只做定位，交互（点击/拖拽）全部在 MiniPlayerView 内部处理。
                        .padding(.bottom, geo.safeAreaInsets.bottom + NT.tabBarH + 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .zIndex(5)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSettings)) { _ in
            tab = .settings
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSearch)) { _ in
            tab = .search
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
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSearch)) { _ in
            section = .search
        }
    }
}
