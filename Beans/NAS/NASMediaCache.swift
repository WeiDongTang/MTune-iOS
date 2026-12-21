import Foundation
import UIKit

// MARK: - NAS / 在线歌曲「播放即缓存」管理器（v2.1.1）
/// 统一承载 NAS 曲库与第三方在线音源的音频缓存：
///   * 播放时先查本地完整缓存，命中则直接读文件流式交付（零流量）；
///   * 未命中则边下边存到缓存文件，写满后标记「完整」，中断/失败删半截。
///
/// 「缓存质量 = 播放质量」天然成立：缓存的就是实际喂给播放器的字节流，
/// 播放什么质量（在线源由现有音质偏好决定）就缓存什么质量。
///
/// 缓存上限为可选项（1G/5G/10G/不限制），超出按 LRU（最近访问时间）淘汰；
/// 未设置上限时视为「不限制」。NAS 与在线各有一个独立开关。

final class NASMediaCache {

    /// 缓存域：NAS 与在线分目录存放，便于独立开关与清理。
    enum Domain: String {
        case nas = "nas"
        case online = "online"
    }

    static let shared = NASMediaCache()

    // MARK: - 设置项（AppStorage，由设置页读写）

    /// NAS 歌曲缓存开关（默认开）。
    static let nasEnabledKey = "beans.cache.nasEnabled"
    /// 在线歌曲缓存开关（默认开）。
    static let onlineEnabledKey = "beans.cache.onlineEnabled"
    /// 缓存上限（字节）。0 表示「不限制」；负值/未设置表示「未设置」。
    /// 存储为可读字符串（如 "5GB"、"unlimited"、"none"）。
    static let limitKey = "beans.cache.limit"

    enum Limit: String, CaseIterable, Identifiable {
        case unlimited = "unlimited"
        case gb1 = "1GB"
        case gb5 = "5GB"
        case gb10 = "10GB"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .unlimited: return "不限制"
            case .gb1: return "1 GB"
            case .gb5: return "5 GB"
            case .gb10: return "10 GB"
            }
        }

        /// 字节数；unlimited 返回 0（0 表示不限制）。
        var byteLimit: Int64 {
            switch self {
            case .unlimited: return 0
            case .gb1: return 1 * 1024 * 1024 * 1024
            case .gb5: return 5 * 1024 * 1024 * 1024
            case .gb10: return 10 * 1024 * 1024 * 1024
            }
        }
    }

    // MARK: - 存储

    private let rootURL: URL
    private let ioQueue = DispatchQueue(label: "cn.mtune.cache.io", qos: .utility)
    private let lock = NSLock()

    /// 完整文件用同扩展名落盘；另写一个 `.done` 空标记文件表示「完整」，
    /// 避免把半截（播放中断）文件误判为有效缓存。
    private static let doneSuffix = ".done"

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        rootURL = caches.appendingPathComponent("NASMedia", isDirectory: true)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    // MARK: - 读取偏好（供 PlayerManager / 设置页）

    var nasEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.nasEnabledKey) as? Bool ?? true
    }

    var onlineEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.onlineEnabledKey) as? Bool ?? true
    }

    /// 当前上限；nil 表示「未设置」（等同于不限制）。
    var currentLimit: Limit? {
        guard let raw = UserDefaults.standard.string(forKey: Self.limitKey),
              let limit = Limit(rawValue: raw) else { return nil }
        return limit
    }

    func isEnabled(_ domain: Domain) -> Bool {
        switch domain {
        case .nas: return nasEnabled
        case .online: return onlineEnabled
        }
    }

    // MARK: - 路径

    /// 缓存 key 用曲目标识的稳定哈希（FNV-1a），避免直接拿 URL/key 里的特殊字符当文件名。
    static func cacheKey(_ identifier: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }

    private func fileURL(domain: Domain, key: String, ext: String) -> URL {
        let dir = rootURL.appendingPathComponent(domain.rawValue, isDirectory: true)
        return dir.appendingPathComponent(key + "." + ext)
    }

    private func doneURL(for fileURL: URL) -> URL {
        URL(fileURL: fileURL).appendingPathExtension(Self.doneSuffix)
    }

    // MARK: - 命中判定

    /// 返回命中缓存的完整文件 URL；未命中或开关关闭时返回 nil。
    func cachedFile(domain: Domain, key: String, ext: String) -> URL? {
        guard isEnabled(domain) else { return nil }
        let file = fileURL(domain: domain, key: key, ext: ext)
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path),
              fm.fileExists(atPath: doneURL(for: file).path) else { return nil }
        return file
    }

    // MARK: - 边下边写

    /// 打开一个缓存写入器。写入完成后调用 markComplete()；失败/取消时调用 discard()。
    func writer(domain: Domain, key: String, ext: String) -> CacheWriter? {
        guard isEnabled(domain) else { return nil }
        let file = fileURL(domain: domain, key: key, ext: ext)
        let dir = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 覆盖旧半截文件。
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: doneURL(for: file))
            return CacheWriter(fileURL: file, doneURL: doneURL(for: file), ioQueue: ioQueue)
        } catch {
            return nil
        }
    }

    /// 标记命中（刷新 LRU 访问时间）——读本地缓存时顺带更新 mtime。
    func touch(_ fileURL: URL) {
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        }
    }

    // MARK: - 统计与清理

    struct Usage {
        var bytes: Int64 = 0
        var count: Int = 0
    }

    func usage(domain: Domain? = nil) -> Usage {
        let fm = FileManager.default
        var result = Usage()
        let targetDir: URL
        if let domain {
            targetDir = rootURL.appendingPathComponent(domain.rawValue, isDirectory: true)
        } else {
            targetDir = rootURL
        }
        guard let enumerator = fm.enumerator(at: targetDir,
                                             includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else {
            return result
        }
        for case let url as URL in enumerator {
            // 只统计音频数据文件，跳过 .done 标记文件。
            if url.lastPathComponent.contains("." + Self.doneSuffix) { continue }
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                result.bytes += Int64(size)
                result.count += 1
            }
        }
        return result
    }

    /// 全部缓存总占用（含 NAS + 在线）。
    func totalUsage() -> Usage { usage(domain: nil) }

    /// 清理单个域（NAS 或在线）。
    func clear(domain: Domain) {
        let dir = rootURL.appendingPathComponent(domain.rawValue, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// 清理全部缓存。
    func clearAll() {
        try? FileManager.default.removeItem(at: rootURL)
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    /// 依据上限做 LRU 淘汰：把最旧访问的文件删到上限内。
    /// 上限未设置（nil）或 0 时不淘汰。
    func evictIfNeeded(limit: Limit?) {
        guard let limit, limit.byteLimit > 0 else { return }
        ioQueue.async { [self] in
            let fm = FileManager.default
            let cap = limit.byteLimit
            var total = totalUsage().bytes
            guard total > cap else { return }
            // 收集所有数据文件及其 mtime。
            var files: [(url: URL, mtime: Date)] = []
            if let enumerator = fm.enumerator(at: rootURL,
                                              includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                                              options: [.skipsHiddenFiles]) {
                for case let url as URL in enumerator {
                    if url.lastPathComponent.contains("." + Self.doneSuffix) { continue }
                    if let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                       values.isRegularFile == true,
                       let size = values.fileSize {
                        let mtime = values.contentModificationDate ?? .distantPast
                        files.append((url, mtime))
                    }
                }
            }
            files.sort { $0.mtime < $1.mtime } // 最旧在前
            for f in files {
                guard total > cap else { break }
                let size = Int64((try? f.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try? fm.removeItem(at: f.url)
                try? fm.removeItem(at: doneURL(for: f.url))
                total -= size
            }
        }
    }
}

// MARK: - 缓存写入器

/// 边下边写：把从源拉到的字节流 append 到缓存文件，完成后标记「完整」。
final class CacheWriter {
    private let fileURL: URL
    private let doneURL: URL
    private let ioQueue: DispatchQueue
    private let handle: FileHandle?

    init?(fileURL: URL, doneURL: URL, ioQueue: DispatchQueue) {
        self.fileURL = fileURL
        self.doneURL = doneURL
        self.ioQueue = ioQueue
        guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else { return nil }
        self.handle = try? FileHandle(forWritingTo: fileURL)
    }

    func write(_ data: Data) {
        guard let handle else { return }
        ioQueue.async {
            handle.write(data)
        }
    }

    /// 完成：写标记文件表示「完整」。
    func markComplete() {
        ioQueue.async { [doneURL] in
            FileManager.default.createFile(atPath: doneURL.path, contents: nil)
        }
    }

    /// 失败/取消：删掉半截文件，不留脏缓存。
    func discard() {
        ioQueue.async { [fileURL, doneURL] in
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: doneURL)
        }
    }

    /// 关闭文件句柄（markComplete/discard 前调用，确保落盘）。
    /// 用 ioQueue.sync 保证排在所有异步 write 之后，避免提前关句柄丢数据。
    func close() {
        ioQueue.sync {
            handle?.synchronizeFile()
            try? handle?.close()
        }
    }
}
