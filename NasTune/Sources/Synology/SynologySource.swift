import Foundation

// MARK: - 群晖音源（TrackSource 实现）
final class SynologySource: TrackSource {

    let sourceID: SourceID = .synology
    private(set) var health: SourceHealth

    private let client: SynologyClient
    private let library: SynologyLibrary
    private var cachedTracks: [Track] = []

    init(client: SynologyClient, library: SynologyLibrary) {
        self.client = client
        self.library = library
        self.health = SourceHealth(sourceID: .synology, state: .healthy,
                                  detail: nil, rateLimitRemaining: nil, lastChecked: nil)
    }

    func fetchLibrary() async throws -> [Track] {
        do {
            try await client.probe()
            let tracks = try await library.scan(root: client.config.musicRoot)
            cachedTracks = tracks
            health = SourceHealth(sourceID: .synology, state: .healthy,
                                  detail: "\(tracks.count) 首 · File Station 自建索引",
                                  rateLimitRemaining: nil, lastChecked: Date())
            return tracks
        } catch {
            health = SourceHealth(sourceID: .synology, state: .offline,
                                  detail: error.localizedDescription,
                                  rateLimitRemaining: nil, lastChecked: Date())
            throw error
        }
    }

    /// 三级降级链：① WebDAV ② FileStation.Download(_sid) ③ 本地已下载文件
    func resolve(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        // 已有本地文件时优先，完全离线可用
        if let local = cachedTracks.first(where: { $0.id == ref.id })?.localFileURL {
            return ResolvedPlayback(url: local, headers: [:], quality: .flac,
                                    expiresAt: .distantFuture, resolvedFrom: .synology)
        }

        var headers: [String: String] = [:]
        if let account = Optional(client.config.account), !account.isEmpty,
           let password = readCredential(),
           let auth = "\(account):\(password)".data(using: .utf8) {
            headers["Authorization"] = "Basic \(auth.base64EncodedString())"
        }

        // ① WebDAV
        if let url = client.downloadURL(for: ref.nativeID) {
            return ResolvedPlayback(url: url, headers: headers, quality: quality ?? .flac,
                                    expiresAt: .distantFuture, resolvedFrom: .synology)
        }
        // ② FileStation.Download
        if let url = try? client.fileStationDownloadURL(for: ref.nativeID) {
            return ResolvedPlayback(url: url, headers: [:], quality: quality ?? .flac,
                                    expiresAt: Date().addingTimeInterval(900), resolvedFrom: .synology)
        }
        throw PlayerError.sourceUnavailable(.synology)
    }

    func checkHealth() async -> SourceHealth {
        do {
            try await client.probe()
            health = SourceHealth(sourceID: .synology, state: .healthy,
                                  detail: "API 探测正常", rateLimitRemaining: nil, lastChecked: Date())
        } catch {
            health = SourceHealth(sourceID: .synology, state: .offline,
                                  detail: error.localizedDescription,
                                  rateLimitRemaining: nil, lastChecked: Date())
        }
        return health
    }

    private func readCredential() -> String? {
        KeychainStore.shared.readNASPassword()
    }
}
