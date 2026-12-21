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
    // 缓存写入队列：用 userInitiated 而非 utility，避免大量异步写任务在低优先级
    // 队列上积压，引发 QoS 优先级反转——高优先级的资源加载队列（loaderQueue）在
    // 消费 AsyncStream 时被低优先级写盘任务拖慢，导致播放数据交付不足、一直转圈。
    private let ioQueue = DispatchQueue(label: "cn.mtune.cache.io", qos: .userInitiated)
    private let lock = NSLock()
    /// 在途写入登记：同一缓存 key 同时只允许一个写入器，
    /// 避免 AVPlayer 并发请求（探测 + 数据 / 重试）时两个 writer 互删文件。
    private var activeWriterKeys: Set<String> = []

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
        fileURL.appendingPathExtension(Self.doneSuffix)
    }

    // MARK: - 命中判定

    /// 返回命中缓存的完整文件 URL；未命中或开关关闭时返回 nil。
    /// 额外校验数据文件大小 > 0：修复前（build16）曾因 weak self 导致「空文件/半截文件」
    /// 仍被写下 .done 标记，这里把这类脏缓存视为未命中，让播放走网络并重新缓存，
    /// 达到自愈效果。
    func cachedFile(domain: Domain, key: String, ext: String) -> URL? {
        guard isEnabled(domain) else { return nil }
        let file = fileURL(domain: domain, key: key, ext: ext)
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path),
              fm.fileExists(atPath: doneURL(for: file).path) else { return nil }
        // 数据文件大小必须 > 0，否则判为脏缓存（历史 bug 产物），走网络重建。
        let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { return nil }
        return file
    }

    // MARK: - 边下边写

    /// 打开一个缓存写入器。写入完成后调用 markComplete()；失败/取消时调用 discard()。
    /// 同一 key 已有写入器在途时返回 nil（播放请求不互相干扰，直接放弃本次缓存）。
    func writer(domain: Domain, key: String, ext: String) -> CacheWriter? {
        guard isEnabled(domain) else { return nil }
        lock.lock()
        if activeWriterKeys.contains(key) {
            lock.unlock()
            return nil
        }
        activeWriterKeys.insert(key)
        lock.unlock()
        let file = fileURL(domain: domain, key: key, ext: ext)
        let dir = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // 覆盖旧半截文件。
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: doneURL(for: file))
            guard let writer = CacheWriter(fileURL: file, doneURL: doneURL(for: file), ioQueue: ioQueue) else {
                lock.lock()
                activeWriterKeys.remove(key)
                lock.unlock()
                return nil
            }
            writer.addFinishHandler { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.activeWriterKeys.remove(key)
                self.lock.unlock()
            }
            return writer
        } catch {
            lock.lock()
            activeWriterKeys.remove(key)
            lock.unlock()
            return nil
        }
    }

    /// 标记命中（刷新 LRU 访问时间）——读本地缓存时顺带更新 mtime。
    func touch(_ fileURL: URL) {
        ioQueue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
        }
    }

    // MARK: - 缓存索引（供列表管理页：查看 / 单独删除 / 点击播放）

    /// 一条缓存记录。identifier 是曲目的稳定键（NASItem.key / Song.identityKey），
    /// 播放时用它重建 Song（localFileURL = 缓存文件）走离线播放链路。
    struct CacheEntry: Codable, Identifiable {
        let identifier: String
        let domain: String
        let title: String
        let artist: String
        let album: String
        let duration: TimeInterval
        let sourceRaw: String
        let fee: Int
        let ext: String
        var sizeBytes: Int64
        var addedAt: Date
        var id: String { domain + ":" + identifier }
    }

    private func indexURL(for domain: Domain) -> URL {
        rootURL.appendingPathComponent(domain.rawValue, isDirectory: true)
            .appendingPathComponent("index.json")
    }

    private func loadIndex(for domain: Domain) -> [CacheEntry] {
        guard let data = try? Data(contentsOf: indexURL(for: domain)),
              let entries = try? JSONDecoder().decode([CacheEntry].self, from: data) else { return [] }
        return entries
    }

    private func saveIndex(_ entries: [CacheEntry], for domain: Domain) {
        let dir = indexURL(for: domain).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexURL(for: domain), options: .atomic)
        }
    }

    /// 写入完成时登记元信息（由两个 loader 在 markComplete 完成后调用）。
    /// sizeBytes 由调用方传入（来自 CacheWriter 关句柄后读到的最终大小），
    /// 避免在此处读文件时写入尚未完全落盘而读到 0。
    func recordEntry(identifier: String, domain: Domain, title: String, artist: String,
                     album: String, duration: TimeInterval, sourceRaw: String, fee: Int, ext: String,
                     sizeBytes: Int64) {
        ioQueue.async {
            var entries = self.loadIndex(for: domain)
            entries.removeAll { $0.identifier == identifier }
            entries.append(CacheEntry(identifier: identifier, domain: domain.rawValue,
                                      title: title, artist: artist, album: album,
                                      duration: duration, sourceRaw: sourceRaw, fee: fee,
                                      ext: ext, sizeBytes: sizeBytes, addedAt: Date()))
            self.saveIndex(entries, for: domain)
        }
    }

    /// 读取某个域的缓存列表（只返回「文件 + 完整标记」都存在的记录，
    /// 半截文件/未写完整标记的不显示）。
    func entries(for domain: Domain) -> [CacheEntry] {
        let fm = FileManager.default
        return loadIndex(for: domain).filter { entry in
            let file = fileURL(domain: domain, key: Self.cacheKey(entry.identifier), ext: entry.ext)
            return fm.fileExists(atPath: file.path) && fm.fileExists(atPath: doneURL(for: file).path)
        }
    }

    /// 删除单条缓存（文件 + 完整标记 + 索引）。
    func removeEntry(_ entry: CacheEntry) {
        guard let domain = Domain(rawValue: entry.domain) else { return }
        let file = fileURL(domain: domain, key: Self.cacheKey(entry.identifier), ext: entry.ext)
        ioQueue.async {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: self.doneURL(for: file))
            var entries = self.loadIndex(for: domain)
            entries.removeAll { $0.identifier == entry.identifier }
            self.saveIndex(entries, for: domain)
        }
    }

    /// 由稳定键生成正数 Song.id（跨启动一致，与 NASItem.stableSongID 同思路）。
    static func stableSongID(from identifier: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int((hash & 0x3FFF_FFFF_FFFF_FFFF) | (1 << 61))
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
/// 所有文件操作都排在共享 ioQueue 上串行执行（write → close → markComplete/discard
/// 顺序天然成立）；close 不用 sync，避免阻塞资源加载队列导致播放卡死。
final class CacheWriter {
    private let fileURL: URL
    private let doneURL: URL
    private let ioQueue: DispatchQueue
    /// 持有 handle 直到 close 块在 ioQueue 上执行完毕，防止提前释放。
    private var handle: FileHandle?
    /// 结束回调集合（markComplete / discard 之后逐个触发），
    /// 每个回调带最终文件字节数（仅 keepFile 时有效，discard 时为 0）。
    /// 用集合而非单个闭包，让「释放写入登记」与「登记缓存索引」等
    /// 多个关注方互不覆盖。
    private var finishHandlers: [(Int64) -> Void] = []

    private var finished = false
    private let stateLock = NSLock()

    /// 待写盘的内存缓冲：播放数据先攒在这里，攒够阈值才批量落盘一次。
    /// 避免每个 chunk 都往 ioQueue 塞一个异步写任务——一首歌几千上万块，
    /// 每次都 async 会（1）产生海量队列任务、（2）触发频繁小块磁盘 I/O，
    /// 两者都会拖慢资源加载队列对 AsyncStream 的消费，表现为播放一直转圈。
    /// 批量落盘把写盘次数从「每块一次」降到「每 ~1MB 一次」，彻底与播放解耦。
    private var pendingBuffer = Data()
    /// 攒够 1MB 就落盘一次；数据块本身可能远大于此（整段直链），一次性写掉。
    private static let flushThreshold = 1 * 1024 * 1024

    init?(fileURL: URL, doneURL: URL, ioQueue: DispatchQueue) {
        self.fileURL = fileURL
        self.doneURL = doneURL
        self.ioQueue = ioQueue
        guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else { return nil }
        self.handle = try? FileHandle(forWritingTo: fileURL)
    }

    /// 登记一个结束回调（线程安全）。
    func addFinishHandler(_ handler: @escaping (Int64) -> Void) {
        stateLock.lock()
        finishHandlers.append(handler)
        stateLock.unlock()
    }

    func write(_ data: Data) {
        // 先攒进内存缓冲（O(1)，无 I/O、无队列提交），攒够阈值才批量落盘一次。
        stateLock.lock()
        pendingBuffer.append(data)
        let shouldFlush = pendingBuffer.count >= Self.flushThreshold
        stateLock.unlock()
        if shouldFlush {
            flushPending()
        }
    }

    /// 把内存缓冲整块写盘（在 ioQueue 上串行执行，与 finish 顺序天然成立）。
    /// 采用「先拿走缓冲、再写盘」的方式：拿走后新的 write 可继续攒下一批，
    /// 不会因写盘期间持锁而阻塞播放线程的数据交付。
    private func flushPending() {
        stateLock.lock()
        let chunk = pendingBuffer
        pendingBuffer = Data()
        stateLock.unlock()
        guard !chunk.isEmpty else { return }
        ioQueue.async { [self] in
            guard handle != nil else { return }
            handle?.write(chunk)
        }
    }

    /// 完成：落盘 + 关句柄 + 写「完整」标记，最后触发所有结束回调（带最终大小）。
    func markComplete() {
        finish(keepFile: true)
    }

    /// 失败/取消：删掉半截文件，不留脏缓存。
    func discard() {
        finish(keepFile: false)
    }

    private func finish(keepFile: Bool) {
        stateLock.lock()
        if finished {
            stateLock.unlock()
            return
        }
        finished = true
        let handlers = finishHandlers
        finishHandlers = []
        stateLock.unlock()
        // 强持有 self（而非 weak）：CacheWriter 在 streamOnce 返回后无其他强引用，
        // 若这里用 weak，实例会被立即释放，导致 handle 不 close、字节不 flush，
        // 却仍写下 .done —— 制造「不完整的完整缓存」，第二次播放命中即读坏数据
        // 从而无法播放。强持有保证 flush + close 一定先于写 .done 完成。
        ioQueue.async { [self, fileURL, doneURL, ioQueue] in
            // 关句柄前先把内存里最后残留的缓冲（不足阈值未触发落盘的部分）写盘，
            // 保证字节完整，不会丢尾巴。
            stateLock.lock()
            let tail = pendingBuffer
            pendingBuffer = Data()
            stateLock.unlock()
            if !tail.isEmpty, handle != nil {
                handle?.write(tail)
            }
            handle?.synchronizeFile()
            try? handle?.close()
            handle = nil
            // 关句柄后再读最终大小，保证字节全部落盘。
            let finalSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            if keepFile {
                FileManager.default.createFile(atPath: doneURL.path, contents: nil)
                for handler in handlers { handler(finalSize) }
            } else {
                try? FileManager.default.removeItem(at: fileURL)
                try? FileManager.default.removeItem(at: doneURL)
                for handler in handlers { handler(0) }
            }
            _ = ioQueue // 保留引用语义
        }
    }
}
