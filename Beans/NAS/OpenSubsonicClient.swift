import Foundation
import CryptoKit

// MARK: - OpenSubsonic / Subsonic 通用音乐协议客户端
/// 标准 REST 音乐协议（subsonic-response 信封 + u/t/s/v/c/f 认证）。
/// 兼容飞牛「音桥」、Navidrome、Airsonic、Lyrion 等，也是绕开群晖 DSM 私有接口 402 的推荐通道。
/// 认证：t = MD5(password + salt)，s = salt；可选明文密码 p=（部分老服务端 / 调试用）。
final class OpenSubsonicClient {

    private(set) var config: NASConnection
    private let session: URLSession
    private let credential: () -> String?

    private(set) var activeChannel: NASActiveChannel = .unknown
    private(set) var channelNote: String = "尚未连接 OpenSubsonic 服务。"

    /// 协议版本：1.16.1 覆盖 OpenSubsonic 与绝大多数 Subsonic 实现
    private let apiVersion = "1.16.1"
    private let clientName = "MTune"

    init(config: NASConnection, session: URLSession = .shared,
         credential: @escaping () -> String?) {
        self.config = config
        self.session = session
        self.credential = credential
    }

    func update(config: NASConnection) {
        self.config = config
        activeChannel = .unknown
    }

    // MARK: - 认证参数

    private func authItems() -> [URLQueryItem] {
        let password = credential() ?? ""
        var items: [URLQueryItem] = [
            URLQueryItem(name: "u", value: config.account),
            URLQueryItem(name: "v", value: apiVersion),
            URLQueryItem(name: "c", value: clientName),
            URLQueryItem(name: "f", value: "json")
        ]
        if config.subsonicPlaintextPassword {
            items.append(URLQueryItem(name: "p", value: password))
        } else {
            let salt = Self.randomSalt()
            let token = Self.md5Hex(password + salt)
            items.append(URLQueryItem(name: "t", value: token))
            items.append(URLQueryItem(name: "s", value: salt))
        }
        return items
    }

    private static func randomSalt(length: Int = 12) -> String {
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var result = ""
        for _ in 0..<length { result.append(alphabet.randomElement()!) }
        return result
    }

    private static func md5Hex(_ string: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    // MARK: - URL 构造

    private func viewURL(_ view: String, extra: [String: String] = [:]) throws -> URL {
        guard var comps = URLComponents(string: config.normalizedHost), comps.host != nil else {
            throw NASError.invalidURL
        }
        // host 里可能自带路径前缀（反代场景），拼上 basePath 再拼 view
        var path = comps.path
        if path.hasSuffix("/") { path.removeLast() }
        var base = config.subsonicBasePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "/rest" }
        if !base.hasPrefix("/") { base = "/" + base }
        path += base
        if path.hasSuffix("/") { path.removeLast() }
        comps.path = path + "/" + view + ".view"
        var items = authItems()
        for (key, value) in extra {
            items.append(URLQueryItem(name: key, value: value))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw NASError.invalidURL }
        return url
    }

    // MARK: - 请求 + 信封解析

    private func request(_ view: String, extra: [String: String] = [:]) async throws -> [String: Any] {
        let url = try viewURL(view, extra: extra)
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let envelope = root["subsonic-response"] as? [String: Any] else {
            throw NASError.invalidResponse("非 OpenSubsonic JSON 响应（请检查地址 / 接口路径）")
        }
        if let status = envelope["status"] as? String, status.lowercased() != "ok" {
            let err = envelope["error"] as? [String: Any] ?? [:]
            let code = Self.intValue(err["code"]) ?? -1
            let message = Self.stringValue(err["message"]) ?? "未知错误"
            throw NASError.operationFailed("OpenSubsonic 错误 \(code)：\(message)")
        }
        return envelope
    }

    // MARK: - 列库

    /// 优先用 search3 空查询分页拉全库；拿不到再用「艺术家 → 专辑 → 歌曲」遍历兜底。
    func fetchLibrary() async throws -> [NASItem] {
        // ping 先验证连通与账号
        _ = try await request("ping")

        var items: [NASItem] = []
        var seen = Set<String>()

        // 主路径：search3.view 空 query 分页
        let pageSize = 500
        for page in 0..<40 {
            let envelope = try await request("search3", extra: [
                "query": "",
                "songCount": "\(pageSize)",
                "songOffset": "\(page * pageSize)",
                "albumCount": "0",
                "artistCount": "0"
            ])
            let songs = (envelope["searchResult3"] as? [String: Any])?["song"] as? [[String: Any]] ?? []
            for song in songs {
                if let item = Self.parseSong(song), seen.insert(item.key).inserted {
                    items.append(item)
                }
            }
            if songs.count < pageSize { break }
        }

        // 兜底：遍历艺术家 → 专辑 → 歌曲
        if items.isEmpty {
            items = try await browseLibrary()
        }

        activeChannel = .subsonic
        channelNote = "OpenSubsonic / Subsonic 通用协议：共读取 \(items.count) 首（含元数据与封面）。"
        return items
    }

    private func browseLibrary() async throws -> [NASItem] {
        var items: [NASItem] = []
        var seen = Set<String>()
        let artistsEnv = try await request("getArtists")
        let indexes = (artistsEnv["artists"] as? [String: Any])?["index"] as? [[String: Any]] ?? []
        var artistIDs: [String] = []
        for index in indexes {
            for artist in (index["artist"] as? [[String: Any]] ?? []) {
                if let id = Self.stringValue(artist["id"]) { artistIDs.append(id) }
            }
        }
        // 上限保护，避免超大曲库长时间阻塞
        for artistID in artistIDs.prefix(300) {
            guard let artistEnv = try? await request("getArtist", extra: ["id": artistID]) else { continue }
            let albums = (artistEnv["artist"] as? [String: Any])?["album"] as? [[String: Any]] ?? []
            for album in albums.prefix(200) {
                guard let albumID = Self.stringValue(album["id"]) else { continue }
                guard let albumEnv = try? await request("getAlbum", extra: ["id": albumID]) else { continue }
                let songs = (albumEnv["album"] as? [String: Any])?["song"] as? [[String: Any]] ?? []
                for song in songs {
                    if let item = Self.parseSong(song), seen.insert(item.key).inserted {
                        items.append(item)
                    }
                }
            }
        }
        return items
    }

    // MARK: - 播放 / 封面

    /// v3.3.5：OpenSubsonic 歌词（primuse SubsonicSource.routedLyrics 同款）：
    /// 先 `getLyricsBySongId`（结构化、可带时间轴）→ 回落老 `getLyrics`（artist+title，纯文本）。
    func lyrics(for item: NASItem) async -> String? {
        guard case .subsonic(let id) = item.kind else { return nil }
        var envelope = try? await request("getLyricsBySongId",
                                          extra: ["id": id, "enhanced": "true"])
        if envelope == nil {
            envelope = try? await request("getLyricsBySongId", extra: ["id": id])
        }
        if let env = envelope,
           let text = Self.structuredLyricsText(env), !text.isEmpty { return text }
        if let legacy = try? await request(
            "getLyrics", extra: ["artist": item.artist, "title": item.title]
        ),
           let lyrics = legacy["lyrics"] as? [String: Any],
           let value = Self.stringValue(lyrics["value"]), !value.isEmpty {
            return value
        }
        return nil
    }

    /// `structuredLyrics[].line[]` 的 `start`（毫秒）转成 `[mm:ss.xx]` 行。
    private static func structuredLyricsText(_ envelope: [String: Any]) -> String? {
        let container = envelope["lyricsList"] as? [String: Any]
        let tracks = container?["structuredLyrics"] as? [[String: Any]]
            ?? envelope["structuredLyrics"] as? [[String: Any]]
            ?? []
        let chosen = tracks.first(where: { ($0["synced"] as? Bool) ?? false }) ?? tracks.first
        guard let lines = chosen?["line"] as? [[String: Any]] else { return nil }
        var out: [String] = []
        for line in lines {
            let start = (Self.doubleValue(line["start"]) ?? 0) / 1000.0
            let text = Self.stringValue(line["value"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty {
                out.append("[\(NASLyricNormalizer.lrcTime(start))]\(text)")
            }
        }
        return out.isEmpty ? nil : out.joined(separator: "\n")
    }

    func playback(for item: NASItem) async throws -> NASPlayback {
        guard case .subsonic(let id) = item.kind else {
            throw NASError.invalidResponse("非 OpenSubsonic 曲目")
        }
        let url = try viewURL("stream", extra: ["id": id])
        // 认证参数已在 URL query 中；v3.3.3 起由 NASStreamLoader 自行发请求。
        let rawExt = item.container ?? item.path.map { ($0 as NSString).pathExtension.lowercased() }
        let ext: String? = (rawExt?.isEmpty ?? true) ? nil : rawExt?.lowercased()
        return NASPlayback(url: url,
                           headers: ["User-Agent": "MTune/3.3 (iOS)"],
                           channel: .subsonic, sessionScoped: false,
                           contentTypeHint: ext.map { NASAudioFormat.uti(fileExtension: $0, mime: nil) },
                           fileExtension: ext)
    }

    func coverURL(for item: NASItem) -> URL? {
        guard let cover = item.coverID else { return nil }
        guard case .subsonic = item.kind else { return nil }
        return try? viewURL("getCoverArt", extra: ["id": cover, "size": "600"])
    }

    /// Subsonic 认证参数已经在 URL query 里，直接交给 NASArtworkView 取即可。
    func coverRequest(for item: NASItem) -> URLRequest? {
        guard let url = coverURL(for: item) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: - 解析工具

    /// v3.3.3：解析 Subsonic 标准元数据与相对路径，供文件夹视图 / 信息展示。
    private static func parseSong(_ song: [String: Any]) -> NASItem? {
        guard let id = stringValue(song["id"]) else { return nil }
        let title = stringValue(song["title"]) ?? "未知曲目"
        let artist = stringValue(song["artist"]) ?? "未知艺术家"
        let album = stringValue(song["album"]) ?? "未知专辑"
        let duration = doubleValue(song["duration"]) ?? 0
        let cover = stringValue(song["coverArt"])
        let path = stringValue(song["path"])
        let suffix = stringValue(song["suffix"]) ?? stringValue(song["transcodedSuffix"])
            ?? path.map { ($0 as NSString).pathExtension.lowercased() }
        let container: String? = (suffix?.isEmpty ?? true) ? nil : suffix?.lowercased()
        return NASItem(key: "ss:\(id)", kind: .subsonic(id: id),
                       title: title, artist: artist, album: album,
                       duration: duration, coverID: cover,
                       path: path,
                       albumArtist: stringValue(song["albumArtist"]),
                       composer: stringValue(song["composer"]),
                       genre: stringValue(song["genre"]),
                       year: intValue(song["year"]),
                       trackNumber: intValue(song["track"]),
                       discNumber: intValue(song["discNumber"]),
                       bitrateKbps: intValue(song["bitRate"]),
                       codec: nil,
                       container: container,
                       sampleRate: intValue(song["samplingRate"]),
                       fileSize: int64Value(song["size"]),
                       rating: intValue(song["userRating"]))
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s.isEmpty ? nil : s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }
}
