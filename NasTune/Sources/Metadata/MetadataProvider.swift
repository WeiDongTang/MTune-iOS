import Foundation

// MARK: - 可插拔元数据 Provider
/// 框架只定义协议与聚合去重，不内置任何平台实现（避免未授权曲库聚合的合规风险）。
protocol TrackMetadataSource: AnyObject {
    var sourceID: SourceID { get }
    func search(query: String) async throws -> [Track]
    func enrich(_ track: Track) async throws -> Track
}

final class MetadataProvider: MetadataProviding {

    private var providers: [SourceID: TrackMetadataSource] = [:]

    func register(_ provider: TrackMetadataSource) {
        providers[provider.sourceID] = provider
    }

    /// 跨源聚合 + 按「歌手 + 标题」归一化去重；群晖自有文件始终优先展示
    func search(query: String, in sources: [SourceID]) async throws -> [Track] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }

        var results: [Track] = []
        for sid in sources {
            guard let provider = providers[sid] else { continue }
            let batch = (try? await provider.search(query: query)) ?? []
            results.append(contentsOf: batch)
        }
        return deduplicate(results)
    }

    func enrich(_ track: Track) async throws -> Track {
        guard let provider = providers[track.sourceID] else { return track }
        return try await provider.enrich(track)
    }

    func artworkURL(for track: Track) -> URL? {
        track.artworkURL
    }

    private func deduplicate(_ tracks: [Track]) -> [Track] {
        var seen: Set<String> = []
        var grouped: [String: [Track]] = [:]
        for track in tracks {
            let key = Self.normalized(artist: track.artist, title: track.title)
            grouped[key, default: []].append(track)
        }
        // 组内科插入队列时，群晖版本优先
        var output: [Track] = []
        for track in tracks where !seen.contains(Self.normalized(artist: track.artist, title: track.title)) {
            let key = Self.normalized(artist: track.artist, title: track.title)
            seen.insert(key)
            let group = grouped[key] ?? [track]
            let preferred = group.first { $0.sourceID.isOwned } ?? group.first ?? track
            output.append(preferred)
        }
        return output
    }

    private static func normalized(artist: String, title: String) -> String {
        let a = artist.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "&", with: "and")
        let t = title.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "(live)", with: "")
            .replacingOccurrences(of: "（live）", with: "")
        return "\(a)|\(t)"
    }
}

// MARK: - 群晖本地元数据 Provider（自有文件，无合规风险）
final class SynologyMetadataSource: TrackMetadataSource {
    let sourceID: SourceID = .synology
    private weak var library: SynologyLibrary?
    private var cache: [Track] = []

    init(library: SynologyLibrary) { self.library = library }

    func setCache(_ tracks: [Track]) { cache = tracks }

    func search(query: String) async throws -> [Track] {
        let q = query.lowercased()
        return cache.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            ($0.album?.lowercased().contains(q) ?? false)
        }
    }

    func enrich(_ track: Track) async throws -> Track { track }
}
