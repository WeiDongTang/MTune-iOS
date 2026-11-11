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
            let channel = client.activeTransport == .audioStation
                ? "Audio Station" : "File Station 自建索引"
            health = SourceHealth(sourceID: .synology, state: .healthy,
                                  detail: "\(tracks.count) 首 · \(channel)",
                                  rateLimitRemaining: nil, lastChecked: Date())
            return tracks
        } catch {
            health = SourceHealth(sourceID: .synology, state: .offline,
                                  detail: error.localizedDescription,
                                  rateLimitRemaining: nil, lastChecked: Date())
            throw error
        }
    }

    /// v2.2 按通道取流：
    ///  Audio Station → stream.cgi（_sid 在 URL 内，短 TTL，过期由 Resolver 重新解析）
    ///  WebDAV       → ① WebDAV 原生 Range ② FileStation.Download(_sid) ③ 本地已下载文件
    func resolve(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        // 已有本地文件时优先，完全离线可用
        if let local = cachedTracks.first(where: { $0.id == ref.id })?.localFileURL {
            return ResolvedPlayback(url: local, headers: [:], quality: .flac,
                                    expiresAt: .distantFuture, resolvedFrom: .synology)
        }

        if client.activeTransport == .audioStation {
            // 会话可能在后台过期，播放前一刻确保 _sid 有效
            try? await client.ensureSession()
            if let url = try? client.audioStationStreamURL(for: ref.nativeID) {
                return ResolvedPlayback(url: url, headers: [:], quality: quality ?? .flac,
                                        expiresAt: Date().addingTimeInterval(900),
                                        resolvedFrom: .synology)
            }
            // Audio Station 流失败 → 仍可用 FileStation.Download 兜底（nativeID 为套件 id 时不可用）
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
