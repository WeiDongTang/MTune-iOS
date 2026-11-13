import Foundation
import Combine

// MARK: - 下载任务（v3.3.9）
//
// 「我的 → 下载管理 → 正在下载」的唯一数据源。此前进行中进度散落在
// DownloadManager.songProgress（全局浮层 / 歌曲行内），批量下载里排队中的歌
// 根本不显示，单曲与批量也没有统一视图。这里把两类下载收敛为一张任务表：
//
//   - 批量：start 时整批登记为 .queued，逐首转 .downloading；
//   - 单曲：download() 直接登记 .downloading；
//   - 成功 / 失败 / 中断 / 进度均由 DownloadManager 在相应时机回写；
//   - 清单持久化到 Documents/MTuneDownloads/tasks.json，App 重启后把在途
//     任务标为 .interrupted 供手动重试，绝不偷偷自动重下。
//
// 记录里保存完整 Song（Codable），重试时无需重新搜索，也避免用歌名反查。
// tasks.json 不是音频文件，不会被 DownloadLibraryStore 的目录扫描当成歌曲。

enum DownloadTaskState: String, Codable {
    case queued
    case downloading
    case succeeded
    case failed
    case interrupted
}

enum DownloadTaskOrigin: String, Codable {
    case single
    case batch
}

struct DownloadTaskRecord: Identifiable, Codable, Equatable {
    var id: String
    var song: Song
    var qualityRaw: String
    var state: DownloadTaskState
    var origin: DownloadTaskOrigin
    var fraction: Double?
    var errorMessage: String?
    var addedAt: TimeInterval
    var completedFileName: String?

    var title: String { song.name }
    var artist: String { song.artists }
    var quality: DownloadQuality {
        DownloadQuality(sourceValue: qualityRaw) ?? .high
    }
}

@MainActor
final class DownloadTaskCenter: ObservableObject {
    static let shared = DownloadTaskCenter()

    @Published private(set) var tasks: [DownloadTaskRecord] = []
    @Published private(set) var isRetrying = false

    private let storeURL: URL

    private init() {
        let dir = DownloadedTrack.downloadsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        storeURL = dir.appendingPathComponent("tasks.json", isDirectory: false)
        var restored = Self.load(from: storeURL)
        // 上次运行时的在途任务无法自动续传（临时文件与解析地址都已失效），
        // 如实标为「已中断」，由用户在页面里手动重试。
        for i in restored.indices where restored[i].state == .queued || restored[i].state == .downloading {
            restored[i].state = .interrupted
            restored[i].fraction = nil
            restored[i].errorMessage = "上次运行未完成，可重试"
        }
        tasks = restored
        persist()
    }

    /// 「正在下载」页展示：排队中 / 下载中 / 失败 / 已中断（成功项归入下载完成）。
    var activeTasks: [DownloadTaskRecord] {
        tasks.filter { $0.state != .succeeded }.sorted { $0.addedAt < $1.addedAt }
    }

    var retryableTasks: [DownloadTaskRecord] {
        tasks.filter { $0.state == .failed || $0.state == .interrupted }
    }

    var hasActiveTasks: Bool { !activeTasks.isEmpty }

    var downloadingCount: Int {
        tasks.filter { $0.state == .downloading || $0.state == .queued }.count
    }

    // MARK: - 状态写入

    /// 批量开始时整批登记。已在表中（含失败/中断）的任务保留原状态，
    /// 重新点击「开始批量下载」时这些任务会被 begin 重新激活。
    func enqueue(songs: [Song], quality: DownloadQuality, origin: DownloadTaskOrigin) {
        var list = tasks.filter { $0.state != .succeeded }
        var known = Set(list.map(\.id))
        for song in songs {
            if known.contains(song.identityKey) { continue }
            list.append(DownloadTaskRecord(
                id: song.identityKey,
                song: song,
                qualityRaw: quality.rawValue,
                state: .queued,
                origin: origin,
                fraction: nil,
                errorMessage: nil,
                addedAt: Date().timeIntervalSince1970,
                completedFileName: nil
            ))
            known.insert(song.identityKey)
        }
        tasks = list
        persist()
    }

    /// 单曲或批量开始下载某一首：已登记则转 downloading，未登记则补一条。
    func begin(song: Song, quality: DownloadQuality, origin: DownloadTaskOrigin) {
        let key = song.identityKey
        if let i = tasks.firstIndex(where: { $0.id == key }) {
            tasks[i].state = .downloading
            tasks[i].fraction = nil
            tasks[i].errorMessage = nil
        } else {
            tasks.append(DownloadTaskRecord(
                id: key,
                song: song,
                qualityRaw: quality.rawValue,
                state: .downloading,
                origin: origin,
                fraction: nil,
                errorMessage: nil,
                addedAt: Date().timeIntervalSince1970,
                completedFileName: nil
            ))
        }
        persist()
    }

    func setProgress(id: String, fraction: Double?) {
        guard let i = tasks.firstIndex(where: { $0.id == id }),
              tasks[i].state == .downloading else { return }
        if tasks[i].fraction == fraction { return }
        tasks[i].fraction = fraction
        // 进度变化不落盘：高频写入磁盘没有意义，重启后以中断态呈现即可。
    }

    func succeed(id: String, fileName: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].state = .succeeded
        tasks[i].fraction = 1
        tasks[i].errorMessage = nil
        tasks[i].completedFileName = fileName
        persist()
    }

    func fail(id: String, reason: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].state = .failed
        tasks[i].fraction = nil
        tasks[i].errorMessage = reason
        persist()
    }

    func interrupt(id: String, reason: String) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].state = .interrupted
        tasks[i].fraction = nil
        tasks[i].errorMessage = reason
        persist()
    }

    /// 批量下载被取消时，把还没轮到的排队任务标为可重试。
    func interruptQueued() {
        var changed = false
        for i in tasks.indices where tasks[i].state == .queued {
            tasks[i].state = .interrupted
            tasks[i].errorMessage = "批量下载已取消，可重试"
            changed = true
        }
        if changed { persist() }
    }

    func remove(id: String) {
        tasks.removeAll { $0.id == id }
        persist()
    }

    func clearFinished() {
        let before = tasks.count
        tasks.removeAll { $0.state == .succeeded }
        if tasks.count != before { persist() }
    }

    // MARK: - 重试

    /// 串行重试选中的失败 / 中断任务，避免多个音源请求同时抢占网络。
    /// 与批量下载一样是应用内后台队列，关闭页面不中断。
    func retry(ids: [String]) {
        guard !isRetrying else { return }
        let targets = tasks.filter {
            ids.contains($0.id) && ($0.state == .failed || $0.state == .interrupted)
        }
        guard !targets.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        for (offset, target) in targets.enumerated() {
            guard let i = tasks.firstIndex(where: { $0.id == target.id }) else { continue }
            tasks[i].state = .queued
            tasks[i].fraction = nil
            tasks[i].errorMessage = nil
            // 让重试项按点击顺序排在列表里，不覆盖原始登记时间语义。
            tasks[i].addedAt = now + Double(offset) * 0.001
        }
        persist()
        isRetrying = true
        Task { [weak self] in
            guard let self else { return }
            for target in targets {
                if Task.isCancelled { break }
                await DownloadManager.shared.download(
                    song: target.song,
                    quality: target.quality,
                    origin: target.origin
                )
            }
            self.isRetrying = false
        }
    }

    func retryAllFailed() {
        retry(ids: retryableTasks.map(\.id))
    }

    // MARK: - 持久化

    private func persist() {
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private static func load(from url: URL) -> [DownloadTaskRecord] {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([DownloadTaskRecord].self, from: data) else { return [] }
        return list
    }
}
