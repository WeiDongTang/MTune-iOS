import Foundation
import CryptoKit

// MARK: - 飞牛 NAS 原生音乐 API 客户端
/// 协议依据：primuse `FnMusicAPIProtocol` / `FnMusicAPI`（飞牛音乐 Web 端请求）。
/// 网关：`http(s)://HOST:5666/music/api/v1`。
/// 登录：`POST /user/password-login`，body = {username, password: SHA256hex, deviceId}，
///       成功返回 `data.userToken`。
/// 鉴权：后续每个请求都必须带
///       ① `Cookie: music-token=<userToken>`；
///       ② `authx` 签名头 = `nonce=<6位>&timestamp=<毫秒>&sign=<MD5>`，
///          sign = MD5(prefix _ path _ nonce _ timestamp _ MD5(payload) _ key)，
///          GET 的 payload 为规范化 query，非 GET 为原始 body 字节。
/// 列库：`GET /track/list?page=&size=&sort=createdAt,asc`，列表在 `data.list`。
/// 说明：非公开接口，固件升级可能调整；解析一律防御式多字段名。
///       若失败，请在「NAS 连接」中改用 OpenSubsonic（飞牛音桥）通用协议。
final class FeiNiuClient {

    private(set) var config: NASConnection
    private let session: URLSession
    private let credential: () -> String?
    private var token: String?

    private(set) var activeChannel: NASActiveChannel = .unknown
    private(set) var channelNote: String = "尚未连接飞牛 NAS 音乐服务。"

    // MARK: - 协议常量（与飞牛 Web 端签名一致）
    private static let apiPath = "/music/api/v1"
    private static let authxSigningPrefix = "NDzZTVxnRKP8Z0jXg1VAMonaG8akvh"
    private static let authxClientKey = "6D5602D4-A342-4799-A0F0-BB795E7167D0"
    private static let deviceIDKey = "mtune.feiniu.device-id.v1"
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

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

    /// 构造 `/music/api/v1/<path>`，query 用与 authx 签名完全相同的规范化编码。
    private func apiURL(_ path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var comps = URLComponents(string: config.normalizedHost), comps.host != nil else {
            throw NASError.invalidURL
        }
        // 用户可能填不带端口的 host，这里补上飞牛音乐网关端口
        if comps.port == nil { comps.port = config.feiniuPort }
        var base = comps.path
        if base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix(Self.apiPath) {
            // 用户已填完整 API 基址
        } else if base.hasSuffix("/music") {
            base += "/api/v1"
        } else {
            base += Self.apiPath
        }
        let endpoint = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        comps.path = endpoint.isEmpty ? base : "\(base)/\(endpoint)"
        comps.percentEncodedQuery = Self.canonicalQuery(queryItems)
        guard let url = comps.url else { throw NASError.invalidURL }
        return url
    }

    // MARK: - 签名 / 编码工具

    private static func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func sha256Hex(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 与飞牛 Web 端一致：全部源共用同一个设备号（32 位小写 hex），持久化复用。
    private static func deviceID() -> String {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: deviceIDKey), !stored.isEmpty { return stored }
        let generated = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(generated, forKey: deviceIDKey)
        return generated
    }

    /// 按 name 排序、RFC 3986 非保留字符编码拼 query（同名保持原顺序）。
    private static func canonicalQuery(_ items: [URLQueryItem]) -> String? {
        guard !items.isEmpty else { return nil }
        return items.enumerated().sorted { lhs, rhs in
            if lhs.element.name != rhs.element.name { return lhs.element.name < rhs.element.name }
            return lhs.offset < rhs.offset
        }.map { _, item in
            let name = item.name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? item.name
            let raw = item.value ?? ""
            let value = raw.addingPercentEncoding(withAllowedCharacters: unreserved) ?? raw
            return "\(name)=\(value)"
        }.joined(separator: "&")
    }

    /// 签名只覆盖 `/music/api/v1` 起的规范 API 路径（反代前缀不计入）。
    private static func authxPath(for url: URL) -> String {
        let path = url.path
        guard let range = path.range(of: apiPath, options: .backwards) else { return path }
        let suffix = path[range.upperBound...]
        guard suffix.isEmpty || suffix.first == "/" else { return path }
        return String(path[range.lowerBound...])
    }

    private static func authxHeader(method: String, url: URL,
                                    queryItems: [URLQueryItem], bodyData: Data?) -> String {
        let payload: Data
        if method.caseInsensitiveCompare("GET") == .orderedSame {
            let encoded = canonicalQuery(queryItems) ?? ""
            let plusDecoded = encoded.replacingOccurrences(of: "+", with: " ")
            payload = Data((plusDecoded.removingPercentEncoding ?? encoded).utf8)
        } else {
            payload = bodyData ?? Data()
        }
        let payloadHash = md5Hex(payload)
        let nonce = String(format: "%06d", Int.random(in: 100_000...999_999))
        let timestamp = String(Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down)))
        let source = [authxSigningPrefix, authxPath(for: url), nonce, timestamp,
                      payloadHash, authxClientKey].joined(separator: "_")
        let sign = md5Hex(Data(source.utf8))
        return "nonce=\(nonce)&timestamp=\(timestamp)&sign=\(sign)"
    }

    private static func musicTokenCookie(_ token: String) -> String {
        let escaped = token.addingPercentEncoding(withAllowedCharacters: unreserved)?
            .replacingOccurrences(of: "%20", with: "+") ?? token
        return "music-token=\(escaped)"
    }

    /// 统一注入 User-Agent / Cookie / authx 签名。
    private func makeRequest(url: URL, method: String, queryItems: [URLQueryItem],
                             body: [String: Any]?, includeCookie: Bool) throws -> URLRequest {
        var bodyData: Data?
        if let body { bodyData = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN", forHTTPHeaderField: "Accept-Language")
        request.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")
        if let bodyData {
            request.httpBody = bodyData
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if includeCookie, let t = token, t != "session" {
            request.setValue(Self.musicTokenCookie(t), forHTTPHeaderField: "Cookie")
        }
        request.setValue(
            Self.authxHeader(method: method, url: url, queryItems: queryItems, bodyData: bodyData),
            forHTTPHeaderField: "authx"
        )
        return request
    }

    // MARK: - 登录

    private func ensureLogin() async throws {
        if token != nil { return }
        guard let password = credential(), !password.isEmpty else { throw NASError.notConfigured }
        let url = try apiURL("/user/password-login")
        // 飞牛要求：username / password=SHA256hex / deviceId（设备号必填）。
        let body: [String: Any] = [
            "username": config.account,
            "password": Self.sha256Hex(password),
            "deviceId": Self.deviceID()
        ]
        let request = try makeRequest(url: url, method: "POST", queryItems: [],
                                      body: body, includeCookie: false)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        let envelope = try Self.parseEnvelope(data)
        let payload = envelope["data"] as? [String: Any] ?? [:]
        // 真实字段名是 userToken；保留多字段兜底以兼容不同固件。
        let found = Self.stringValue(payload["userToken"])
            ?? Self.stringValue(payload["token"])
            ?? Self.stringValue(payload["access_token"])
            ?? Self.stringValue(payload["user_token"])
            ?? Self.stringValue(envelope["userToken"])
            ?? Self.stringValue(envelope["token"])
        // 少数固件登录成功但不回 token，靠 Set-Cookie 维持会话；此时借 URLSession 自动携带。
        token = found ?? "session"
    }

    // MARK: - 请求 + 信封解析

    private func get(_ path: String, query: [String: String] = [:],
                     retryOnExpired: Bool = true) async throws -> [String: Any] {
        try await ensureLogin()
        do {
            return try await getOnce(path, query: query)
        } catch NASError.sessionExpired {
            guard retryOnExpired else { throw NASError.sessionExpired }
            token = nil
            try await ensureLogin()
            return try await getOnce(path, query: query)
        }
    }

    private func getOnce(_ path: String, query: [String: String]) async throws -> [String: Any] {
        let items = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = try apiURL(path, queryItems: items)
        let request = try makeRequest(url: url, method: "GET", queryItems: items,
                                      body: nil, includeCookie: true)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw NASError.sessionExpired }
            if http.statusCode >= 400 { throw NASError.http(http.statusCode) }
        }
        return try Self.parseEnvelope(data)
    }

    private static func parseEnvelope(_ data: Data) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NASError.invalidResponse("飞牛返回非 JSON（请确认地址 / 端口为音乐网关 5666）")
        }
        let code = intValue(json["code"]) ?? 0
        // 99999 / 120001 / 401 / 403 都表示会话失效，只认一个会导致 token 过期后反复重试。
        if code == 99999 || code == 120001 || code == 401 || code == 403 {
            throw NASError.sessionExpired
        }
        if code == 120002 {
            throw NASError.operationFailed("飞牛：账号已被停用（120002）")
        }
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
        for page in 1...40 {
            // 飞牛分页参数是 page / size（不是 pageSize / limit / offset），
            // sort 用 createdAt,asc 保证翻页顺序稳定。
            let envelope = try await get("/track/list", query: [
                "page": "\(page)",
                "size": "\(pageSize)",
                "sort": "createdAt,asc"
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

    /// v3.3.5：飞牛原生歌词 `GET /lyric/list?trackGUID=`（primuse FnMusicAPI.preferredLyrics 同款）。
    /// `data` 可能是 `{list, preferred}` 或直接是数组；候选按来源优先级排，
    /// 优先 `preferred`，再取第一份带时间轴的歌词，并把服务端校准偏移并进 `[offset:]`。
    func lyrics(for item: NASItem) async -> String? {
        guard case .feiniu(let guid) = item.kind else { return nil }
        guard let envelope = try? await get("/lyric/list", query: ["trackGUID": guid]) else {
            return nil
        }
        // data 可能是 {list, preferred}，也可能直接是数组或整包；分开传避免 Any? 类型推断歧义。
        if let inner = envelope["data"] {
            return Self.parseLyricCandidates(inner)
        }
        return Self.parseLyricCandidates(envelope)
    }

    private static func parseLyricCandidates(_ payload: Any?) -> String? {
        let dict = payload as? [String: Any]
        let rawList = dict?["list"] as? [[String: Any]]
            ?? payload as? [[String: Any]]
            ?? []
        guard !rawList.isEmpty else { return nil }
        var ordered = rawList.sorted { Self.sourceRank($0) < Self.sourceRank($1) }
        let preferred = dict.flatMap { Self.stringValue($0["preferred"]) }
        if let preferred, !preferred.isEmpty,
           let index = ordered.firstIndex(where: {
               Self.stringValue($0["guid"]) == preferred || Self.stringValue($0["id"]) == preferred
           }) {
            let chosen = ordered.remove(at: index)
            ordered.insert(chosen, at: 0)
        }
        for candidate in ordered {
            guard var text = Self.stringValue(candidate["content"])
                ?? Self.stringValue(candidate["text"]), !text.isEmpty else { continue }
            guard NASLyricNormalizer.hasLRCTimeTag(text) else { continue }
            let offset = Self.intValue(candidate["offset"]) ?? 0
            if offset != 0 {
                let embedded = Self.embeddedOffset(in: text)
                let finalOffset = offset - embedded
                text = text.replacingOccurrences(
                    of: #"\[offset:[^\]]*\]"#, with: "", options: .regularExpression
                )
                if finalOffset != 0 { text = "[offset:\(finalOffset)]\n" + text }
            }
            return text
        }
        // 纯文本候选：无时间轴时 LyricParser 会得到空数组，继续走在线兜底，不伪造时间轴。
        for candidate in ordered {
            if let text = Self.stringValue(candidate["content"])
                ?? Self.stringValue(candidate["text"]), !text.isEmpty { return text }
        }
        return nil
    }

    /// 服务端 source：1 内嵌 > 2 外部 LRC > 4 手动 > 其它（primuse FnMusicLyricSelection.Source）。
    private static func sourceRank(_ candidate: [String: Any]) -> Int {
        switch Self.intValue(candidate["source"]) ?? 99 {
        case 1: return 0
        case 2: return 1
        case 4: return 2
        default: return 3
        }
    }

    private static func embeddedOffset(in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"\[offset:([+-]?\d+)\]"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let value = Int(text[range]) else { return 0 }
        return value
    }

    func playback(for item: NASItem) async throws -> NASPlayback {
        guard case .feiniu(let guid) = item.kind else {
            throw NASError.invalidResponse("非飞牛曲目")
        }
        try await ensureLogin()
        // 播放直链同样需要 Cookie + authx；AVURLAsset 无法动态注入，
        // 故在此预计算并作为 headers 透传（见 NASPlayback.headers / PlayerManager）。
        let items = [URLQueryItem(name: "guid", value: guid)]
        let url = try apiURL("/track/stream", queryItems: items)
        let request = try makeRequest(url: url, method: "GET", queryItems: items,
                                      body: nil, includeCookie: true)
        let rawExt = item.container ?? item.path.map { ($0 as NSString).pathExtension.lowercased() }
        let ext: String? = (rawExt?.isEmpty ?? true) ? nil : rawExt?.lowercased()
        return NASPlayback(url: url, headers: request.allHTTPHeaderFields ?? [:],
                           channel: .feiniu, sessionScoped: true,
                           contentTypeHint: ext.map { NASAudioFormat.uti(fileExtension: $0, mime: nil) },
                           fileExtension: ext)
    }

    func coverURL(for item: NASItem) -> URL? {
        guard let cover = item.coverID else { return nil }
        guard case .feiniu = item.kind else { return nil }
        return try? apiURL("/static/cover", queryItems: [
            URLQueryItem(name: "coverId", value: cover),
            URLQueryItem(name: "size", value: "640")
        ])
    }

    /// v3.3.3：封面请求带 Cookie + authx（与列库 / 播放同一套签名），
    /// 交给 NASArtworkView 用 URLSession 自取，不再依赖通用图片链路注入自定义头。
    func coverRequest(for item: NASItem) -> URLRequest? {
        guard let cover = item.coverID, case .feiniu = item.kind else { return nil }
        let items = [URLQueryItem(name: "coverId", value: cover),
                     URLQueryItem(name: "size", value: "640")]
        guard let url = try? apiURL("/static/cover", queryItems: items) else { return nil }
        return try? makeRequest(url: url, method: "GET", queryItems: items,
                                body: nil, includeCookie: true)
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

    /// v3.3.3：能拿到的字段都解析出来（不同固件字段名差异大，一律多字段名兜底）；
    /// 拿不到 NAS 真实路径时，NASItem.folderPath 会退回「艺人 / 专辑」虚拟目录。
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
        let path = firstString(track, ["path", "file_path", "filePath", "file", "url"])
        let rawExt = firstString(track, ["container", "extension", "suffix", "ext", "format"])
            ?? path.map { ($0 as NSString).pathExtension.lowercased() }
        let container: String? = (rawExt?.isEmpty ?? true) ? nil : rawExt?.lowercased()
        return NASItem(key: "fn:\(id)", kind: .feiniu(guid: id),
                       title: title, artist: artist, album: album,
                       duration: duration, coverID: cover,
                       path: path,
                       albumArtist: firstString(track, ["albumArtist", "album_artist", "albumArtistName"]),
                       composer: firstString(track, ["composer"]),
                       genre: firstString(track, ["genre", "genreName"]),
                       year: intValue(track["year"]) ?? intValue(track["releaseYear"]),
                       trackNumber: intValue(track["track"]) ?? intValue(track["trackNumber"]) ?? intValue(track["track_no"]),
                       discNumber: intValue(track["disc"]) ?? intValue(track["discNumber"]),
                       bitrateKbps: intValue(track["bitrate"]) ?? intValue(track["bitRate"]) ?? intValue(track["bitrateKbps"]),
                       codec: firstString(track, ["codec", "audioCodec"]),
                       container: container,
                       sampleRate: intValue(track["sampleRate"]) ?? intValue(track["sample_rate"]) ?? intValue(track["frequency"]),
                       fileSize: int64Value(track["size"]) ?? int64Value(track["fileSize"]) ?? int64Value(track["file_size"]),
                       rating: intValue(track["rating"]))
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

    private static func int64Value(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber { return n.int64Value }
        if let s = value as? String { return Int64(s) }
        return nil
    }
}
