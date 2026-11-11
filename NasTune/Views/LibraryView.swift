import SwiftUI
import Combine

// MARK: ① 资料库（分源浏览 + 能力状态 + 非阻塞健康横幅）
struct LibraryView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var settings: SettingsStore
    @State private var downloadTarget: Track?

    var body: some View {
        List {
            // 第三方整体不可用时：非阻塞横幅，绝不弹窗、不打断群晖播放
            if let banner = library.bannerMessage {
                Section {
                    StatusBanner(message: banner, actionTitle: "重试") {
                        Task { await library.refreshHealth() }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                HStack(spacing: 0) {
                    stat(value: "\(library.nasCount)", label: "群晖自有")
                    Divider().frame(height: 34)
                    stat(value: "\(library.thirdPartyCount)", label: "第三方")
                    Divider().frame(height: 34)
                    stat(value: "\(downloads.tasks.filter { $0.state == .finished || $0.state == .archivedToNAS }.count)",
                         label: "已下载")
                }
                .padding(.vertical, 6)
            } header: {
                Text("来源构成")
            }

            Section {
                Picker("来源筛选", selection: $library.filter) {
                    ForEach(LibraryFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                ForEach(library.displayed) { track in
                    TrackRowView(track: track,
                                 downloadState: state(for: track),
                                 showChevron: false,
                                 onDownload: { downloadTarget = track })
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(track: track, in: library.displayed)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                player.append(track)
                            } label: {
                                Label("加入队列", systemImage: "text.badge.plus")
                            }
                            .tint(NT.brand)
                        }
                }
            } header: {
                Text("曲目 · \(library.displayed.count)")
            }

            if !library.isLoading && library.displayed.isEmpty {
                Section {
                    EmptyStateView(
                        systemImage: "music.note.list",
                        title: settings.isConfigured || !library.tracks.isEmpty ? "没有匹配的曲目" : "尚未连接群晖",
                        detail: library.tracks.isEmpty
                            ? "到「设置」填写 NAS 地址与账号，随后扫描 /music 目录。\n自有文件可完整下载、导出与回写歌单。"
                            : "换一个来源筛选或搜索词试试。",
                        actionTitle: library.tracks.isEmpty ? "去设置" : nil,
                        action: library.tracks.isEmpty ? { openSettings() } : nil
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("资料库")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await library.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("刷新资料库")
            }
        }
        .overlay {
            if library.isLoading {
                ProgressView().padding().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .sheet(item: $downloadTarget) { track in
            DownloadSheet(track: track)
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntDownloadsChanged)) { _ in
            Task { await library.refreshDownloadsFolder() }
        }
    }

    private func stat(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.title3.weight(.bold)).foregroundColor(NT.ink)
            Text(label).font(.ntCap2).foregroundColor(NT.ink3)
        }
        .frame(maxWidth: .infinity)
    }

    private func state(for track: Track) -> DownloadState? {
        downloads.tasks.first { $0.trackID == track.id }?.state
    }

    private func openSettings() {
        NotificationCenter.default.post(name: .ntOpenSettings, object: nil)
    }
}

extension Notification.Name {
    static let ntOpenSettings = Notification.Name("nt.open.settings")
}
