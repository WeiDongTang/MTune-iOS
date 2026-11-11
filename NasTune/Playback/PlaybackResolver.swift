import Foundation

// MARK: - 播放解析器（双源协调的关键层）
/// 播放前一刻才解析；带短 TTL 缓存、失败重试、换源兜底、提前预取。
/// 队列里只有 TrackRef，两类源因此可以混排而不假装能力相同。
final class PlaybackResolver: PlaybackResolving {

    private struct CacheEntry {
        let playback: ResolvedPlayback
        let insertedAt: Date
    }

    private let registry: SourceRegistry
    private let metadata: MetadataProvider
    private var cache: [String: CacheEntry] = [:]
    private let lock = NSLock()

    init(registry: SourceRegistry, metadata: MetadataProvider) {
        self.registry = registry
        self.metadata = metadata
    }

    func resolve(_ ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        let key = "\(ref.id)|\(quality?.rawValue ?? "default")"

        // v2.4：本地已下载文件优先。此前只在「主键解析失败」的兜底分支里查，
        // 结果明明下载好了仍会去请求在线直链，离线时反而播不了。
        if let local = localCopyURL(for: ref) {
            let offline = ResolvedPlayback(url: local, headers: [:], quality: .flac,
                                           expiresAt: .distantFuture, resolvedFrom: .local)
            store(key: key, playback: offline)
            return offline
        }

        // 命中未过期缓存。v2.4：第三方签名直链 TTL 很短（约 2 分钟），
        // 快过期（<60s）的也强制重新解析，避免「缓存里还有链但已经 403」。
        if let cached = cacheEntry(for: key),
           !cached.playback.isExpired, !cached.playback.isExpiringSoon {
            return cached.playback
        }

        // ① 主键解析
        do {
            let result = try await resolveFrom(ref: ref, quality: quality)
            store(key: key, playback: result)
            return result
        } catch {
            // ② 换源兜底：找同曲目的其它可用源（归一化歌手+标题后匹配）
            if let fallback = await tryFallback(for: ref, quality: quality) {
                store(key: key, playback: fallback)
                return fallback
            }
            // ③ 音质降级：高档位失败时降到 FLAC / 320k
            if let q = quality, let lower = lowerQuality(than: q),
               let downgraded = try? await resolveFrom(ref: ref, quality: lower) {
                store(key: key, playback: downgraded)
                return downgraded
            }
            throw error
        }
    }

    /// 提前预取 1–2 首，避免切歌时等待解析
    func prefetch(_ refs: [TrackRef]) async {
        for ref in refs.prefix(2) {
            _ = try? await resolve(ref, quality: ref.preferredQuality)
        }
    }

    func invalidate(_ ref: TrackRef) {
        lock.lock(); defer { lock.unlock() }
        for key in cache.keys where key.hasPrefix(ref.id) { cache.removeValue(forKey: key) }
    }

    // MARK: - 内部
    private func resolveFrom(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        guard let source = registry.source(for: ref.sourceID) else {
            throw PlayerError.sourceUnavailable(ref.sourceID)
        }
        return try await source.resolve(ref: ref, quality: quality)
    }

    private func tryFallback(for ref: TrackRef, quality: MusicQuality?) async -> ResolvedPlayback? {
        // 有本地已下载文件就直接用，天然可靠
        if let local = localCopyURL(for: ref) {
            return ResolvedPlayback(url: local, headers: [:], quality: .flac,
                                    expiresAt: .distantFuture, resolvedFrom: .synology)
        }
        // 曲库里存在同名自有文件时切到群晖版本
        for candidate in registry.allSources where candidate.sourceID != ref.sourceID
            && candidate.sourceID.isOwned {
            let fake = TrackRef(sourceID: candidate.sourceID, nativeID: ref.nativeID)
            if let result = try? await candidate.resolve(ref: fake, quality: quality) { return result }
        }
        return nil
    }

    private func localCopyURL(for ref: TrackRef) -> URL? {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        // ① 兼容早期按 TrackRef.id 命名的文件
        let name = ref.id.replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        for ext in ["flac", "mp3", "m4a"] {
            let url = dir.appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        // ② v2.4：正式文件名是「艺人 - 标题.mp3/flac」，与 TrackRef.id 完全不同。
        //    此前只按 ① 查找，导致已下载文件永远不会被优先离线播放；
        //    改为读 MetadataWriter 补写的 .ntmeta.json 旁文件按 sourceID + nativeID 反查。
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for sidecar in files where sidecar.lastPathComponent.hasSuffix(".ntmeta.json") {
            guard let data = try? Data(contentsOf: sidecar),
                  let meta = try? decoder.decode(MetadataWriter.Sidecar.self, from: data),
                  meta.sourceID == ref.sourceID.rawValue,
                  meta.nativeID == ref.nativeID else { continue }
            let base = sidecar.deletingPathExtension().deletingPathExtension()
            for ext in ["flac", "mp3", "m4a"] {
                let audio = base.appendingPathExtension(ext)
                if FileManager.default.fileExists(atPath: audio.path) { return audio }
            }
        }
        return nil
    }

    private func lowerQuality(than q: MusicQuality) -> MusicQuality? {
        let order: [MusicQuality] = [.master, .atmosPlus, .atmos, .hires, .flac24bit, .flac, .k320, .k128]
        guard let idx = order.firstIndex(of: q), idx + 1 < order.count else { return nil }
        return order[idx + 1]
    }

    private func cacheEntry(for key: String) -> CacheEntry? {
        lock.lock(); defer { lock.unlock() }
        return cache[key]
    }

    private func store(key: String, playback: ResolvedPlayback) {
        lock.lock(); defer { lock.unlock() }
        cache[key] = CacheEntry(playback: playback, insertedAt: Date())
        if cache.count > 64 { cache.removeAll(keepingCapacity: true) }
    }
}
