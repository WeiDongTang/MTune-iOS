import Foundation
import CryptoKit

// MARK: - 飞牛 NAS 原生音乐 API 客户端
/// 网关：http(s)://HOST:5666/music/api/v1（fnOS「音乐」应用）。
/// 登录：/user/password-login（密码 SHA256），成功后持有 token；
/// 统一信封 { code, msg, data }，code == 120001 表示 token 失效需重新登录。
/// 说明：这是非公开接口，字段随固件版本可能变化，故全部做防御式多字段名解析；
/// 若失败，请在「NAS 连接」中改用 OpenSubsonic（飞牛音桥）通用协议。
final class FeiNiuClient {

    private(set) var config: NASConnection
    private let session: URLSession
    private let credential: () -> String?
    private var token: String?

    private(set) var activeChannel: NASActiveChannel = .unknown
    private(set) var channelNote: String = "尚未连接飞牛 NAS 音乐服务。"

    init(config: NASConnection, session: URLSession = .shared,
         credential: @escaping () -> String?) {
        self.config = config
        self.session = session
        self.credential = credential
    }

    func update(config: NASConnection) {
        self.config = config
        token = nil
        activeChannel = .unknown
    }

    // MARK: - URL 构造

    private func apiURL(_ path: String, query: [String: String] = [:]) throws -> URL {
        guard var comps = URLComponents(string: config.normalizedHost), comps.host != nil else {
            throw NASError.invalidURL
        }
        // 用户可能填不带端口的 host，这里补上飞牛音乐网关端口
        if comps.port == nil { comps.port = config.feiniuPort }
        var base = comps.path
        if base.hasSuffix("/") { base.removeLast() }
        comps.path = base + "/music/api/v1" + path
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = comps.url else { throw NASError.invalidURL }
        return url
    }

    // MARK: - 登录

    private static func sha256Hex(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    private func ensureLogin() async throws {
        if token != nil { return }
        guard let password = credential(), !password.isEmpty else { throw NASError.notConfigured }
        let url = try apiURL("/user/password-login")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("NasTune/3.1 (iOS)", forHTTPHeaderField: "User-Agent")
        // 飞牛登录通常要求密码哈希；同时带上明文字段以兼容不同固件
        let body: [String: Any] = [
            "username": config.account,
            "account": config.account,
            "password": Self.sha256Hex(password),
            "passwd": Self.sha256Hex(password)
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        let envelope = try Self.parseEnvelope(data)
        let dataDict = envelope["data"] as? [String: Any] ?? [:]
        let found = Self.stringValue(dataDict["token"])
            ?? Self.stringValue(dataDict["access_token"])
            ?? Self.stringValue(envelope["token"])
            ?? Self.stringValue(dataDict["user_token"])
        guard let t = found, !t.isEmpty else {
            // 部分实现登录成功但不返回 token，靠 Cookie 维持会话；此处仍视为可用
            token = "session"
            return
        }
        token = t
    }

    // MARK: - 请求 + 信封解析

    private func get(_ path: String, query: [String: String] = [:],
                     retryOnExpired: Bool = true) async throws -> [String: Any] {
        try await ensureLogin()
        var url = try apiURL(path, query: query)
        // token 同时放 query 与 header，兼容不同实现
        var queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let t = token, t != "session" {
            queryItems.append(URLQueryItem(name: "token", value: t))
        }
        if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.queryItems = queryItems.isEmpty ? nil : queryItems
            url = comps.url ?? url
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("NasTune/3.1 (iOS)", forHTTPHeaderField: "User-Agent")
        if let t = token, t != "session" {
            request.setValue(t, forHTTPHeaderField: "Authorization")
            request.setValue(t, forHTTPHeaderField: "X-Auth-Token")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        do {
            return try Self.parseEnvelope(data)
        } catch NASError.sessionExpired {
            guard retryOnExpired else { throw NASError.sessionExpired }
            token = nil
            return try await get(path, query: query, retryOnExpired: false)
        }
    }

    private static func parseEnvelope(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NASError.invalidResponse("飞牛返回非 JSON（请确认地址 / 端口为音乐网关 5666）")
        }
        let code = intValue(json["code"]) ?? 0
        if code == 120001 { throw NASError.sessionExpired }
        // 成功码不统一：0 / 200 / 缺失均视为成功；其余且无 data 则报错
        if code != 0 && code != 200 && json["data"] == nil {
            let message = stringValue(json["msg"]) ?? stringValue(json["message"]) ?? "错误码 \(code)"
            throw NASError.operationFailed("飞牛：\(message)（code \(code)）")
        }
        return json
    }

    // MARK: - 列库

    func fetchLibrary() async throws -> [NASItem] {
        var items: [NASItem] = []
        var seen = Set<String>()
        let pageSize = 500
        for page in 0..<40 {
            let envelope = try await get("/track/list", query: [
                "page": "\(page + 1)",
                "pageSize": "\(pageSize)",
                "limit": "\(pageSize)",
                "offset": "\(page * pageSize)"
            ])
            let tracks = Self.extractList(envelope)
            for track in tracks {
                if let item = Self.parseTrack(track), seen.insert(item.key).inserted {
                    items.append(item)
                }
            }
            if tracks.count < pageSize { break }
        }
        activeChannel = .feiniu
        channelNote = "飞牛 NAS 原生音乐接口：共读取 \(items.count) 首。"
        return items
    }

    /// 搜索（供曲库内搜索 / 后续扩展使用）
    func search(keyword: String) async throws -> [NASItem] {
        let envelope = try await get("/search/track", query: ["keyword": keyword, "key": keyword])
        return Self.extractList(envelope).compactMap(Self.parseTrack)
    }

    // MARK: - 播放 / 封面

    func playback(for item: NASItem) async throws -> NASPlayback {
        guard case .feiniu(let guid) = item.kind else {
            throw NASError.invalidResponse("非飞牛曲目")
        }
        try await ensureLogin()
        var query: [String: String] = ["guid": guid, "id": guid]
        if let t = token, t != "session" { query["token"] = t }
        let url = try apiURL("/track/stream", query: query)
        var headers: [String: String] = ["User-Agent": "NasTune/3.1 (iOS)"]
        if let t = token, t != "session" {
            headers["Authorization"] = t
            headers["X-Auth-Token"] = t
        }
        return NASPlayback(url: url, headers: headers,
                           channel: .feiniu, sessionScoped: true)
    }

    func coverURL(for item: NASItem) -> URL? {
        guard let cover = item.coverID else { return nil }
        guard case .feiniu = item.kind else { return nil }
        return try? apiURL("/static/cover", query: ["coverId": cover, "id": cover])
    }

    // MARK: - 解析工具（防御式多字段名）

    private static func extractList(_ envelope: [String: Any]) -> [[String: Any]] {
        let data = envelope["data"]
        var candidates: [Any?] = []
        if let dict = data as? [String: Any] {
            candidates += [dict["list"], dict["tracks"], dict["items"],
                           dict["records"], dict["songs"], dict["data"]]
        }
        candidates += [data, envelope["list"], envelope["tracks"]]
        for candidate in candidates {
            if let array = candidate as? [[String: Any]] { return array }
        }
        return []
    }

    private static func parseTrack(_ track: [String: Any]) -> NASItem? {
        let guid = stringValue(track["guid"])
            ?? stringValue(track["id"])
            ?? stringValue(track["track_id"])
            ?? stringValue(track["trackId"])
        guard let id = guid else { return nil }
        let title = firstString(track, ["title", "name", "track_name", "song_name"]) ?? "未知曲目"
        let artist = firstString(track, ["artist", "artist_name", "artists", "singer", "author"]) ?? "未知艺术家"
        let album = firstString(track, ["album", "album_name", "albumName"]) ?? "未知专辑"
        let duration = firstDuration(track, ["duration", "length", "time"])
        let cover = firstString(track, ["coverId", "cover_id", "cover", "album_cover", "pic", "coverUrl"])
        return NASItem(key: "fn:\(id)", kind: .feiniu(guid: id),
                       title: title, artist: artist, album: album,
                       duration: duration, coverID: cover)
    }

    private static func firstString(_ dict: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let value = stringValue(dict[key]) { return value }
        }
        return nil
    }

    private static func firstDuration(_ dict: [String: Any], _ keys: [String]) -> TimeInterval {
        for key in keys {
            guard let value = dict[key] else { continue }
            let number: Double? = (value as? NSNumber)?.doubleValue
                ?? (value as? String).flatMap(Double.init)
            if let n = number, n > 0 {
                // 大于 10000 视为毫秒
                return n > 10_000 ? n / 1000.0 : n
            }
        }
        return 0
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
}
