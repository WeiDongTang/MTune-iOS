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

        // 命中未过期缓存
        if let cached = cacheEntry(for: key), !cached.playback.isExpired {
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
        let name = ref.id.replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        let candidates = ["\(name).flac", "\(name).mp3", "\(name).m4a"]
        for c in candidates {
            let url = dir.appendingPathComponent(c)
            if FileManager.default.fileExists(atPath: url.path) { return url }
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
