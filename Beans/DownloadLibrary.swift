import SwiftUI
import Foundation
import UIKit

// MARK: - 已下载歌曲记录

/// 一条已下载歌曲的展示记录。`fileName` 即主键，目录扫描与登记索引会合并，
/// 因此旧版本 / 批量下载遗留的文件也能被管理页看到。
struct DownloadedTrack: Identifiable, Hashable, Codable {
    var fileName: String
    var title: String
    var artist: String
    var quality: String
    var addedAt: TimeInterval
    var fileSize: Int64
    /// v3.3.9：下载时落盘的侧车封面文件名（`<同名>.jpg`），离线播放可用。
    /// Optional 字段用 decodeIfPresent，旧 index.json 无此键也能正常解码。
    var coverFileName: String?
    /// v3.3.11：下载时的原始在线歌曲（JSON 编码）。用于「重新匹配歌词」时按真实
    /// 平台 ID 精确抓取；旧 index.json 无此键时为 nil，退化为按歌名 / 艺人在线匹配。
    /// 带默认值，所有既有构造点与旧索引解码均不受影响。
    var originSongData: Data? = nil

    var id: String { fileName }

    var fileURL: URL {
        Self.downloadsDirectory.appendingPathComponent(fileName)
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 与 DownloadManager / BatchDownloadManager 使用的目录保持完全一致。
    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MTuneDownloads", isDirectory: true)
    }

    /// 下载时的原始在线歌曲；旧记录为 nil。
    var originSong: Song? {
        guard let data = originSongData else { return nil }
        return try? JSONDecoder().decode(Song.self, from: data)
    }

    /// v3.3.11：同名歌词侧车（`DownloadedLyricStore` 落盘），文件存在才返回，
    /// 供离线 Song 在 loadLyrics 最前面短路读取。
    var localLyricURL: URL? {
        let url = DownloadedLyricStore.sidecarURL(for: fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var formattedSize: String {
        let bytes = Double(max(fileSize, 0))
        if bytes >= 1024 * 1024 * 1024 { return String(format: "%.2f GB", bytes / 1024 / 1024 / 1024) }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", bytes / 1024 / 1024) }
        if bytes >= 1024 { return String(format: "%.0f KB", bytes / 1024) }
        return "\(fileSize) B"
    }

    var formattedDate: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: Date(timeIntervalSince1970: addedAt))
    }
}

// MARK: - 离线播放用 Song

extension DownloadedTrack {
    /// 侧车封面（下载时落盘），无则回落占位图；file:// 保证断网也能显示。
    var localCoverURL: URL? {
        guard let name = coverFileName, !name.isEmpty else { return nil }
        let url = Self.downloadsDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 构造离线播放曲目。`source` 仅为占位：identityKey 由 localFileURL 决定，
    /// PlayerManager.loadCurrent 会在最前面直接短路到 file://，完全不触网。
    func asSong() -> Song {
        Song(
            id: Self.stableID(for: fileName),
            name: title,
            artists: artist,
            album: "",
            coverURL: localCoverURL,
            duration: 0,
            source: .netease,
            localFileURL: fileURL,
            localLyricURL: localLyricURL
        )
    }

    /// djb2：跨启动稳定。String.hashValue 带随机种子，不能用作持久化标识。
    static func stableID(for fileName: String) -> Int {
        var hash: UInt64 = 5381
        for byte in fileName.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return Int(hash % 2_000_000_000)
    }
}

// MARK: - 下载库（持久化索引 + 目录扫描）

@MainActor
final class DownloadLibraryStore: ObservableObject {
    static let shared = DownloadLibraryStore()

    @Published private(set) var items: [DownloadedTrack] = []

    let downloadsDirectory: URL
    private let indexURL: URL
    private let audioExtensions: Set<String> = [
        "mp3", "flac", "m4a", "aac", "wav", "ogg", "aiff", "aif", "alac", "ape", "wma", "opus"
    ]

    private init() {
        let dir = DownloadedTrack.downloadsDirectory
        downloadsDirectory = dir
        indexURL = dir.appendingPathComponent("index.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 音频文件不应占用用户的 iCloud 备份配额
        var mutableURL = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
        refresh()
    }

    var totalSize: Int64 { items.reduce(0) { $0 + max($1.fileSize, 0) } }

    var formattedTotalSize: String {
        let bytes = Double(max(totalSize, 0))
        if bytes >= 1024 * 1024 * 1024 { return String(format: "%.2f GB", bytes / 1024 / 1024 / 1024) }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", bytes / 1024 / 1024) }
        return String(format: "%.0f KB", bytes / 1024)
    }

    /// 下载成功后登记更准确的歌名 / 艺人 / 音质，并刷新列表。
    func register(url: URL, song: Song, quality: DownloadQuality) {
        let fileManager = FileManager.default
        var name = url.lastPathComponent
        guard !name.isEmpty else { return }
        // 调用方若指定了管理目录以外的位置，复制一份进来以便统一管理。
        let standardizedDir = downloadsDirectory.standardizedFileURL.path
        if url.deletingLastPathComponent().standardizedFileURL.path != standardizedDir,
           fileManager.fileExists(atPath: url.path) {
            let dest = uniqueDestination(for: name)
            do {
                try fileManager.copyItem(at: url, to: dest)
                name = dest.lastPathComponent
            } catch { return }
        }
        let attrs = try? fileManager.attributesOfItem(atPath: downloadsDirectory.appendingPathComponent(name).path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let track = DownloadedTrack(
            fileName: name,
            title: song.name,
            artist: song.artists,
            quality: quality.displayName,
            addedAt: Date().timeIntervalSince1970,
            fileSize: size,
            coverFileName: nil,
            originSongData: try? JSONEncoder().encode(song)
        )
        var index = loadIndex()
        index.removeAll { $0.fileName == name }
        index.append(track)
        writeIndex(index)
        refresh()
    }

    /// v3.3.9：把在线封面转 JPEG 落到下载目录作为侧车文件，离线播放时可用。
    /// 由 DownloadManager 在音频下载成功后异步调用，失败完全静默、不影响音频。
    func attachCover(for fileName: String, remoteURL: URL?) async {
        guard let remoteURL,
              let scheme = remoteURL.scheme?.lowercased(), scheme.hasPrefix("http") else { return }
        let stem = (fileName as NSString).deletingPathExtension
        let coverName = "\(stem).jpg"
        let dest = downloadsDirectory.appendingPathComponent(coverName)
        if FileManager.default.fileExists(atPath: dest.path) {
            linkCover(fileName: fileName, coverName: coverName)
            return
        }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 8
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) { return }
            guard let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.82) else { return }
            try jpeg.write(to: dest, options: .atomic)
            linkCover(fileName: fileName, coverName: coverName)
        } catch {
            // 封面非关键路径：无封面时播放页回落占位图，离线音频照常可播。
        }
    }

    private func linkCover(fileName: String, coverName: String) {
        var index = loadIndex()
        guard let i = index.firstIndex(where: { $0.fileName == fileName }) else { return }
        index[i].coverFileName = coverName
        writeIndex(index)
        refresh()
    }

    /// 目录扫描 + 索引合并：索引里有元数据就用索引，没有则从文件名推断。
    func refresh() {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        let indexed = Dictionary(loadIndex().map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [DownloadedTrack] = []

        for name in names where audioExtensions.contains((name as NSString).pathExtension.lowercased()) {
            let url = downloadsDirectory.appendingPathComponent(name)
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let created = (attrs?[.creationDate] as? Date)?.timeIntervalSince1970
                ?? (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
                ?? Date().timeIntervalSince1970

            if var record = indexed[name] {
                record.fileSize = size
                if record.addedAt <= 0 { record.addedAt = created }
                result.append(record)
            } else {
                let stem = (name as NSString).deletingPathExtension
                let parts = stem.components(separatedBy: " - ")
                let title = parts.first?.isEmpty == false ? parts.first! : stem
                let artist = parts.dropFirst().joined(separator: " - ")
                result.append(DownloadedTrack(
                    fileName: name,
                    title: title,
                    artist: artist,
                    quality: (name as NSString).pathExtension.uppercased(),
                    addedAt: created,
                    fileSize: size,
                    coverFileName: nil
                ))
            }
        }

        result.sort { $0.addedAt > $1.addedAt }
        items = result
        writeIndex(result)
    }

    func delete(_ track: DownloadedTrack) {
        try? FileManager.default.removeItem(at: track.fileURL)
        if let cover = track.coverFileName {
            try? FileManager.default.removeItem(
                at: downloadsDirectory.appendingPathComponent(cover))
        }
        DownloadedLyricStore.shared.remove(for: track.fileName)
        refresh()
    }

    func deleteAll() {
        for track in items {
            try? FileManager.default.removeItem(at: track.fileURL)
            if let cover = track.coverFileName {
                try? FileManager.default.removeItem(
                    at: downloadsDirectory.appendingPathComponent(cover))
            }
            DownloadedLyricStore.shared.remove(for: track.fileName)
        }
        items = []
        writeIndex([])
    }

    private func uniqueDestination(for name: String) -> URL {
        let fileManager = FileManager.default
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = downloadsDirectory.appendingPathComponent(name)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let suffix = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = downloadsDirectory.appendingPathComponent(suffix)
            index += 1
        }
        return candidate
    }

    private func loadIndex() -> [DownloadedTrack] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([DownloadedTrack].self, from: data) else { return [] }
        return list
    }

    private func writeIndex(_ list: [DownloadedTrack]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}

// MARK: - 下载管理页（v3.3.9：正在下载 / 下载完成）

private enum DownloadSection: String, CaseIterable, Identifiable {
    case active
    case finished
    var id: String { rawValue }
    var title: String {
        switch self {
        case .active: return NSLocalizedString("download.section.active", comment: "")
        case .finished: return NSLocalizedString("download.section.finished", comment: "")
        }
    }
}

struct DownloadLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var store = DownloadLibraryStore.shared
    @ObservedObject private var tasks = DownloadTaskCenter.shared
    @State private var section: DownloadSection = .active
    @State private var shareItem: ShareFileItem?
    @State private var showDeleteAllConfirm = false
    // v3.3.11：一键补全歌词 / 单曲重新匹配的进度与在途状态。
    @State private var isBackfillingLyrics = false
    @State private var backfillDone = 0
    @State private var backfillTotal = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("下载管理", selection: $section) {
                    Text(activeTabTitle).tag(DownloadSection.active)
                    Text(finishedTabTitle).tag(DownloadSection.finished)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Group {
                    switch section {
                    case .active: activeList
                    case .finished: finishedList
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("下载管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(NSLocalizedString("download.close", comment: "")) { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if section == .finished && !store.items.isEmpty {
                        Button(NSLocalizedString("download.deleteAll", comment: ""), role: .destructive) {
                            showDeleteAllConfirm = true
                        }
                    } else if section == .active && !tasks.activeTasks.isEmpty {
                        Button(NSLocalizedString("download.clearTasks", comment: "")) {
                            for task in tasks.activeTasks { tasks.remove(id: task.id) }
                        }
                    }
                }
            }
            .confirmationDialog("删除全部已下载歌曲？", isPresented: $showDeleteAllConfirm, titleVisibility: .visible) {
                Button("删除全部", role: .destructive) {
                    store.deleteAll()
                    BeansHaptics.success()
                    ToastCenter.shared.show("已清空下载")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此操作会从本机移除所有已下载音频文件，无法撤销。")
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .onAppear {
                store.refresh()
                // 没有在途任务且已有下载文件时，默认落到「下载完成」，
                // 避免每次进来都先看到空的「正在下载」。
                if !tasks.hasActiveTasks && !store.items.isEmpty {
                    section = .finished
                }
            }
        }
    }

    /// List 行左右留白，与改造前的 .padding(.horizontal, 16) 对齐。
    private var rowInsets: EdgeInsets {
        EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
    }

    private var activeTabTitle: String {
        let count = tasks.activeTasks.count
        return count > 0 ? "\(DownloadSection.active.title) (\(count))" : DownloadSection.active.title
    }

    private var finishedTabTitle: String {
        let count = store.items.count
        return count > 0 ? "\(DownloadSection.finished.title) (\(count))" : DownloadSection.finished.title
    }

    // MARK: 正在下载

    private var activeList: some View {
        Group {
            if tasks.activeTasks.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                    Text(NSLocalizedString("download.active.empty", comment: ""))
                        .font(BeansFont.appFont(17, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text(NSLocalizedString("download.active.emptyHint", comment: ""))
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // v3.3.10：改回 List —— .swipeActions 只在 List 行内生效，
                // 原先的滚动列表下左滑操作不会出现。
                List {
                    if !tasks.retryableTasks.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(Color.beansAmber)
                            Text("\(tasks.retryableTasks.count) 项失败或中断")
                                .font(BeansFont.appFont(12, .medium))
                                .foregroundStyle(Color.beansLabel)
                            Spacer()
                            Button(NSLocalizedString("download.retryAll", comment: "")) {
                                tasks.retryAllFailed()
                            }
                            .font(BeansFont.appFont(12, .semibold))
                            .buttonStyle(.borderless)
                            .disabled(tasks.isRetrying)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background {
                            BeansGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                    }
                    ForEach(tasks.activeTasks) { task in
                        activeRow(task)
                    }
                    listBottomSpacer
                }
                .listStyle(.plain)
                .beansScrollContentBackgroundHidden()
                .beansScrollIndicatorsHidden()
                .padding(.top, 4)
            }
        }
    }

    /// 列表底部留白，避免最后一行贴着屏幕底边（沿用改造前的 40pt 余量）。
    private var listBottomSpacer: some View {
        Color.clear
            .frame(height: 24)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets())
    }

    private func activeRow(_ task: DownloadTaskRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: activeIcon(for: task.state))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(activeColor(for: task.state))
                .frame(width: 34, height: 34)
                .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(task.title)
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Text(task.artist.isEmpty ? "未知歌手" : task.artist)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(activeStateLabel(task.state))
                    Text("·")
                    Text(task.origin == .batch
                         ? NSLocalizedString("download.origin.batch", comment: "")
                         : NSLocalizedString("download.origin.single", comment: ""))
                    Text("·")
                    Text(task.quality.displayName)
                }
                .font(BeansFont.appFont(10.5))
                .foregroundStyle(Color.beansComment.opacity(0.85))

                if let reason = task.errorMessage,
                   task.state == .failed || task.state == .interrupted {
                    Text(reason)
                        .font(BeansFont.appFont(10.5))
                        .foregroundStyle(Color.red.opacity(0.9))
                        .lineLimit(2)
                }

                // 进度条只在「正在下载」页保留：页面上的浮层/行内已简化为文字，
                // 真实百分比与进度统一收敛到这里。
                if task.state == .downloading {
                    if let fraction = task.fraction {
                        ProgressView(value: fraction)
                            .tint(Color.beansAmber)
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(BeansFont.appFont(10, .medium, .monospaced))
                            .foregroundStyle(Color.beansComment)
                            .monospacedDigit()
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(NSLocalizedString("download.resolving", comment: ""))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(spacing: 8) {
                if task.state == .failed || task.state == .interrupted {
                    Button(NSLocalizedString("download.retry", comment: "")) {
                        tasks.retry(ids: [task.id])
                    }
                    .font(BeansFont.appFont(12, .semibold))
                    .buttonStyle(.borderless)
                    .disabled(tasks.isRetrying)
                }
                Button {
                    tasks.remove(id: task.id)
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 17))
                        .foregroundStyle(Color.beansComment)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(12)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
        // v3.3.10：正在下载的任务也支持左滑移除；失败 / 中断可直接左滑重试。
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if task.state == .failed || task.state == .interrupted {
                Button {
                    tasks.retry(ids: [task.id])
                } label: {
                    Label(NSLocalizedString("download.retry", comment: ""), systemImage: "arrow.clockwise")
                }
                .tint(Color.beansAmber)
            }
            Button(role: .destructive) {
                tasks.remove(id: task.id)
            } label: {
                Label(NSLocalizedString("download.swipe.remove", comment: ""), systemImage: "trash")
            }
        }
    }

    private func activeIcon(for state: DownloadTaskState) -> String {
        switch state {
        case .queued: return "clock"
        case .downloading: return "arrow.down.circle.fill"
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .interrupted: return "pause.circle.fill"
        }
    }

    private func activeColor(for state: DownloadTaskState) -> Color {
        switch state {
        case .downloading: return Color.beansAmber
        case .failed: return Color.red.opacity(0.85)
        case .succeeded: return Color.green
        case .queued, .interrupted: return Color.beansComment
        }
    }

    private func activeStateLabel(_ state: DownloadTaskState) -> String {
        switch state {
        case .queued: return NSLocalizedString("download.state.queued", comment: "")
        case .downloading: return NSLocalizedString("download.state.downloading", comment: "")
        case .succeeded: return NSLocalizedString("download.state.succeeded", comment: "")
        case .failed: return NSLocalizedString("download.state.failed", comment: "")
        case .interrupted: return NSLocalizedString("download.state.interrupted", comment: "")
        }
    }

    // MARK: 下载完成

    private var finishedList: some View {
        Group {
            if store.items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "square.and.arrow.down.on.square")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                    Text("还没有下载的歌曲")
                        .font(BeansFont.appFont(17, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("下载完成后可在这里直接点击播放（无需网络）、分享或删除。")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansComment)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // v3.3.10：同 activeList，改用 List 以支持标准左滑操作。
                List {
                    summaryBar
                    ForEach(store.items) { track in
                        trackRow(track)
                    }
                    listBottomSpacer
                }
                .listStyle(.plain)
                .beansScrollContentBackgroundHidden()
                .beansScrollIndicatorsHidden()
                .padding(.top, 4)
            }
        }
    }

    private var summaryBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "internaldrive")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
            Text("共 \(store.items.count) 首")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            Spacer()
            Text("占用 \(store.formattedTotalSize)")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
            // v3.3.11：一键补全缺少歌词的已下载歌曲（串行、可看到进度）。
            Button {
                startBackfillAll()
            } label: {
                if isBackfillingLyrics {
                    HStack(spacing: 3) {
                        ProgressView().scaleEffect(0.62)
                        Text("\(backfillDone)/\(backfillTotal)")
                            .font(BeansFont.appFont(10.5, .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(width: 46, height: 24)
                } else {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
            }
            .buttonStyle(.borderless)
            .disabled(isBackfillingLyrics)
            .accessibilityLabel(NSLocalizedString("download.lyric.backfillAll", comment: ""))
            Button {
                playAll()
            } label: {
                Label(NSLocalizedString("download.playAll", comment: ""), systemImage: "play.fill")
                    .font(BeansFont.appFont(12, .semibold))
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
    }

    private func trackRow(_ track: DownloadedTrack) -> some View {
        HStack(spacing: 12) {
            // v3.3.10：把「点击播放」收敛到左侧信息按钮，与右侧三点菜单各自独立。
            // 旧实现把 .onTapGesture 加在最外层 HStack 上并 contentShape(Rectangle())，
            // 会抢走 Menu 的点击 —— 点三点变成播放、要长按才弹菜单。
            Button {
                play(track)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "music.note")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .frame(width: 34, height: 34)
                        .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(BeansFont.appFont(14, .semibold))
                            .foregroundStyle(Color.beansLabel)
                            .lineLimit(1)
                        Text(track.artist.isEmpty ? track.fileName : track.artist)
                            .font(BeansFont.appFont(11))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                        Text("\(track.quality) · \(track.formattedSize) · \(track.formattedDate)")
                            .font(BeansFont.appFont(10.5))
                            .foregroundStyle(Color.beansComment.opacity(0.8))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    play(track)
                    BeansHaptics.tap()
                } label: {
                    Label(NSLocalizedString("download.play", comment: ""), systemImage: "play.fill")
                }
                Button {
                    shareItem = ShareFileItem(url: track.fileURL)
                    BeansHaptics.tap()
                } label: {
                    Label(NSLocalizedString("download.swipe.share", comment: ""), systemImage: "square.and.arrow.up")
                }
                // v3.3.11：纠正在线自动匹配的错配；强制跳过缓存重新联网抓取。
                Button {
                    rematchLyrics(track)
                } label: {
                    Label(NSLocalizedString("download.lyric.rematch", comment: ""), systemImage: "arrow.triangle.2.circlepath")
                }
                Button(role: .destructive) {
                    store.delete(track)
                    BeansHaptics.success()
                    ToastCenter.shared.show(NSLocalizedString("download.deleted", comment: ""))
                } label: {
                    Label(NSLocalizedString("download.swipe.delete", comment: ""), systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(12)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
        // v3.3.10：下载完成行左滑分享 / 删除。不用 allowsFullSwipe，避免误删文件。
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                shareItem = ShareFileItem(url: track.fileURL)
                BeansHaptics.tap()
            } label: {
                Label(NSLocalizedString("download.swipe.share", comment: ""), systemImage: "square.and.arrow.up")
            }
            .tint(Color.beansAmber)
            Button {
                rematchLyrics(track)
            } label: {
                Label(NSLocalizedString("download.lyric.rematch", comment: ""), systemImage: "arrow.triangle.2.circlepath")
            }
            .tint(Color.blue)
            Button(role: .destructive) {
                store.delete(track)
                BeansHaptics.success()
                ToastCenter.shared.show(NSLocalizedString("download.deleted", comment: ""))
            } label: {
                Label(NSLocalizedString("download.swipe.delete", comment: ""), systemImage: "trash")
            }
        }
    }

    // MARK: 歌词补全（v3.3.11）

    /// 对缺少侧车的已下载歌曲串行补全歌词，避免并发抢网络 / 触发接口限流。
    /// 升级前的旧记录没有原始平台 ID，会按「歌名 + 艺人」在线匹配，可在行内
    /// 用「重新匹配歌词」纠正错配。
    @MainActor
    private func startBackfillAll() {
        guard !isBackfillingLyrics else { return }
        let targets = store.items.filter {
            $0.exists && !DownloadedLyricStore.shared.hasSidecar(for: $0.fileName)
        }
        guard !targets.isEmpty else {
            ToastCenter.shared.show(NSLocalizedString("download.lyric.allReady", comment: ""))
            return
        }
        isBackfillingLyrics = true
        backfillDone = 0
        backfillTotal = targets.count
        Task { @MainActor in
            var succeeded = 0
            for track in targets {
                if Task.isCancelled { break }
                let ok = await DownloadedLyricStore.shared.backfill(
                    forAudio: track.fileName,
                    name: track.title,
                    artist: track.artist,
                    duration: track.originSong?.duration ?? 0
                )
                if ok { succeeded += 1 }
                backfillDone += 1
            }
            isBackfillingLyrics = false
            // 用 %@ 传字符串，避免跨平台下 %d 与 Int 的 varargs 宽度差异。
            ToastCenter.shared.show(String(
                format: NSLocalizedString("download.lyric.backfillDone", comment: ""),
                "\(succeeded)", "\(targets.count)"
            ))
        }
    }

    /// 强制重新匹配单曲歌词：跳过 LyricsCache 与旧侧车，重新联网抓取并覆盖。
    @MainActor
    private func rematchLyrics(_ track: DownloadedTrack) {
        ToastCenter.shared.show(NSLocalizedString("download.lyric.rematching", comment: ""))
        Task { @MainActor in
            let ok = await DownloadedLyricStore.shared.backfill(
                forAudio: track.fileName,
                name: track.title,
                artist: track.artist,
                duration: track.originSong?.duration ?? 0,
                force: true
            )
            ToastCenter.shared.show(ok
                ? NSLocalizedString("download.lyric.rematchOK", comment: "")
                : NSLocalizedString("download.lyric.rematchFailed", comment: ""))
        }
    }

    // MARK: 离线播放

    private func play(_ track: DownloadedTrack) {
        guard track.exists else {
            ToastCenter.shared.show("文件已不存在，请重新下载")
            store.refresh()
            return
        }
        player.play(songs: [track.asSong()], startAt: 0)
        dismiss()
    }

    private func playAll() {
        let songs = store.items.filter(\.exists).map { $0.asSong() }
        guard !songs.isEmpty else {
            ToastCenter.shared.show("没有可播放的本地文件")
            return
        }
        // 已下载曲目整体作为播放队列，可上一首 / 下一首连续离线听。
        player.play(songs: songs, startAt: 0)
        dismiss()
    }
}
