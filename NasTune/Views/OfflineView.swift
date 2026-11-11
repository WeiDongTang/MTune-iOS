import SwiftUI
import Foundation

enum OfflineSegment: String, CaseIterable, Identifiable {
    case finished, active, failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .finished: return "已下载"
        case .active:   return "下载中"
        case .failed:   return "失败"
        }
    }
}

// MARK: ③ 离线：分段改下载状态三态、功能卡改为保存位置 + 默认音质
struct OfflineView: View {
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerEngine

    @State private var segment: OfflineSegment = .finished

    private var items: [DownloadTask] {
        switch segment {
        case .finished:
            return downloads.tasks.filter { $0.state == .finished || $0.state == .archivedToNAS }
        case .active:
            return downloads.tasks.filter {
                $0.state == .queued || $0.state == .downloading || $0.state == .paused
            }
        case .failed:
            return downloads.tasks.filter { $0.state == .failed }
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 0) {
                    ForEach(OfflineSegment.allCases) { s in
                        Button {
                            segment = s
                        } label: {
                            VStack(spacing: 7) {
                                Text(s.title)
                                    .font(.ntSub.weight(segment == s ? .semibold : .regular))
                                    .foregroundColor(segment == s ? NT.ink : NT.ink3)
                                Rectangle()
                                    .fill(segment == s ? NT.brand : Color.clear)
                                    .frame(height: 2)
                            }
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section {
                HStack(spacing: 10) {
                    functionCard(icon: "externaldrive",
                                 title: "保存位置",
                                 value: settings.defaultDestination == .synologyNAS
                                    ? settings.downloadFolder : "App 本地",
                                 note: settings.defaultDestination == .synologyNAS
                                    ? "可写账号已隔离" : "卸载 App 会删除")
                    functionCard(icon: "waveform",
                                 title: "默认音质",
                                 value: settings.defaultQuality.label,
                                 note: "按源可用档动态")
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if let notice = downloads.lastArchiveNotice, segment == .finished {
                Section {
                    StatusBanner(message: notice, actionTitle: "重扫归档目录") {
                        // v2.4：此前是空实现。Audio Station 没有官方刷新 API，
                        // 但 App 自建索引可以立即重扫，让按钮有真实动作与可见结果。
                        Task {
                            await library.refreshDownloadsFolder()
                            downloads.acknowledgeArchiveNotice()
                        }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }

            if items.isEmpty {
                Section {
                    EmptyStateView(
                        systemImage: "arrow.down.circle",
                        title: segment == .finished ? "暂无下载" : (segment == .active ? "没有进行中的任务" : "没有失败任务"),
                        detail: "两类音源均可下载，音质可选。\n可保存到 App 本地，或直接归档到群晖。",
                        actionTitle: "去搜索歌曲",
                        action: { NotificationCenter.default.post(name: .ntOpenSearch, object: nil) }
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(items) { task in
                        taskRow(task)
                    }
                } header: {
                    Text("\(items.count) 个任务")
                }
            }

            Section {
                Text("后台任务由 URLSession background session 承载；直链过期会自动重新解析，不复用旧 URL。归档后重扫目标目录，App 内立即可见。")
                    .font(.ntCap2)
                    .foregroundColor(NT.ink3)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("离线")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await library.refreshDownloadsFolder() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重扫归档目录")
            }
        }
    }

    private func functionCard(icon: String, title: String, value: String, note: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 17))
                .foregroundColor(NT.brand)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ntCap2).foregroundColor(NT.ink3)
                Text(value).font(.ntCap.weight(.semibold)).foregroundColor(NT.ink).lineLimit(1)
                Text(note).font(.ntCap2).foregroundColor(NT.ink3).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .ntCard()
    }

    private func taskRow(_ task: DownloadTask) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(task.title)
                    .font(.ntSub.weight(.semibold))
                    .foregroundColor(NT.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                StatusChip(text: TrackRowView.label(for: task.state),
                           style: TrackRowView.style(for: task.state))
            }
            Text(subtitle(for: task))
                .font(.ntCap2)
                .foregroundColor(NT.ink3)
                .lineLimit(2)

            if task.state == .downloading || task.state == .queued {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(NT.hairline)
                        RoundedRectangle(cornerRadius: 2).fill(NT.brand)
                            .frame(width: geo.size.width * CGFloat(task.progress))
                    }
                }
                .frame(height: 3)
            }

            if task.state == .failed {
                HStack(spacing: 12) {
                    Button("重试") {
                        // v2.4：直接调用 DownloadManager，不再发无人监听的 .ntRetryDownload
                        Task {
                            await downloads.retry(taskID: task.trackID, quality: task.quality)
                        }
                    }
                    .font(.ntCap.weight(.semibold))
                    .foregroundColor(NT.brand)
                    Button("移除") {
                        downloads.cancel(trackID: task.trackID, quality: task.quality)
                    }
                    .font(.ntCap)
                    .foregroundColor(NT.ink3)
                }
            }

            if task.state == .finished || task.state == .archivedToNAS {
                Button {
                    let t = Self.track(for: task)
                    player.play(track: t, in: [t])
                } label: {
                    Label("播放已下载文件", systemImage: "play.circle")
                        .font(.ntCap.weight(.semibold))
                        .foregroundColor(NT.brand)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 5)
        .frame(minHeight: NT.touchMin)
    }

    /// 下载任务里只存了 Track.id（形如 "wy:5257138"），这里还原成最小 Track；
    /// PlaybackResolver 会按 sidecar 反查本地音频并优先离线播放。
    private static func track(for task: DownloadTask) -> Track {
        let parts = task.trackID.split(separator: ":", maxSplits: 1)
        let sid = parts.first.flatMap { SourceID(rawValue: String($0)) } ?? .netease
        let native = parts.count > 1 ? String(parts[1]) : task.trackID
        return Track(ref: TrackRef(sourceID: sid, nativeID: native),
                     title: task.title, artist: "")
    }

    private func subtitle(for task: DownloadTask) -> String {
        if let msg = task.errorMessage { return msg }
        let mb = Double(task.totalBytes) / 1_048_576
        if task.totalBytes > 0 {
            return "\(task.quality.label) · \(String(format: "%.1f", mb)) MB · \(task.destination.label)"
        }
        return "\(task.quality.label) · \(task.destination.label)"
    }
}

extension Notification.Name {
    static let ntOpenSearch = Notification.Name("nt.open.search")
}
