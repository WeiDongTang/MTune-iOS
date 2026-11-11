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

    var body: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                PadRootView()
            } else {
                PhoneRootView()
            }
        }
        .preferredColorScheme(preferredScheme)
        .onReceive(settings.$thirdPartyDownloadConfirmed) { value in
            downloads.rightsConfirmed = value
        }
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
    }
}
