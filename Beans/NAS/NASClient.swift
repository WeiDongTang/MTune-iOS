import Foundation

// MARK: - SYNO.API.Info 动态探测结果
/// 群晖各 API 的 cgi 路径与版本跨 DSM 版本会变，一律运行时探测，不硬编码。
private struct NASAPIInfo {
    var paths: [String: String] = [:]
    var minVersions: [String: Int] = [:]
    var maxVersions: [String: Int] = [:]

    init(json: [String: Any]) {
        for (key, value) in json {
            guard let e = value as? [String: Any] else { continue }
            if let p = e["path"] as? String { paths[key] = p }
            if let v = e["minVersion"] as? Int { minVersions[key] = v }
            if let v = e["maxVersion"] as? Int { maxVersions[key] = v }
        }
    }
    func path(for api: String) -> String { paths[api] ?? "entry.cgi" }
    /// 取 min(首选, 服务端 max)，且不低于服务端 min（DSM 各版本 API 版本会漂移）。
    func version(for api: String, preferred: Int) -> Int {
        guard let maxV = maxVersions[api] else { return preferred }
        return max(min(preferred, maxV), minVersions[api] ?? 1)
    }
    /// 只接受 webapi 下的相对 .cgi 路径，防止服务端下发的 path 把请求带去别处。
    func safePath(for api: String, fallback: String) -> String {
        let p = paths[api] ?? fallback
        guard p.hasSuffix(".cgi"), !p.hasPrefix("/") else { return fallback }
        let segments = p.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard segments.allSatisfy({ s in
            !s.isEmpty && s != "." && s != ".." &&
            s.unicodeScalars.allSatisfy({ $0.isASCII && allowed.contains($0) })
        }) else { return fallback }
        return p
    }
    /// 套件未安装 / 未启动时，DSM 根本不报这些接口。
    var hasAudioStation: Bool { paths.keys.contains { $0.hasPrefix("SYNO.AudioStation.") } }
}

// MARK: - 文件层条目（File Station / WebDAV 通道）
struct NASFileEntry: Identifiable, Hashable {
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64
    var id: String { path }
}

// MARK: - 群晖三通道客户端
/// 官方 API：SYNO.API.Info / SYNO.API.Auth / SYNO.FileStation.List / Download
/// Audio Station：SYNO.AudioStation.Song / Stream / Cover（非公开，路径与版本运行时探测）
final class NASClient {

    private(set) var config: NASConnection
    private let session: URLSession
    private let credential: () -> String?
    private var sid: String?
    private var apiInfo: NASAPIInfo?

    /// 探测后实际生效的通道与说明（供设置页展示降级原因）
    private(set) var activeChannel: NASActiveChannel = .unknown
    private(set) var channelNote: String = "尚未连接群晖，或未执行通道探测。"

    init(config: NASConnection, session: URLSession = .shared,
         credential: @escaping () -> String?) {
        self.config = config
        self.session = session
        self.credential = credential
    }

    func update(config: NASConnection) {
        self.config = config
        sid = nil
        apiInfo = nil
        activeChannel = .unknown
    }

    // MARK: - 会话

    func ensureSession() async throws {
        guard config.isValid else { throw NASError.notConfigured }
        if apiInfo == nil { try await probe() }
        if sid == nil { try await login() }
    }

    private func probe() async throws {
        var comps = URLComponents(url: try baseURL().appendingPathComponent("webapi/query.cgi"),
                                  resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "api", value: "SYNO.API.Info"),
            URLQueryItem(name: "version", value: "1"),
            URLQueryItem(name: "method", value: "query"),
            // DSM 的 SYNO.API.Info 支持前缀匹配（末尾带 "."）：一次查出 Auth、
            // 全部 AudioStation.* 与 FileStation.* 接口的真实 cgi 路径与版本范围，
            // 不再逐个硬编码，避免 DSM 升级后路径 / 版本漂移导致的连不上。
            URLQueryItem(name: "query", value:
                "SYNO.API.Auth,SYNO.AudioStation.,SYNO.FileStation.")
        ]
        guard let url = comps?.url else { throw NASError.invalidURL }
        let (data, _) = try await session.data(from: url)
        let json = try Self.parseEnvelope(data, api: "SYNO.API.Info")
        guard let body = json["data"] as? [String: Any] else {
            throw NASError.invalidResponse("SYNO.API.Info 无 data")
        }
        apiInfo = NASAPIInfo(json: body)
    }

    private func login() async throws {
        guard let password = credential(), !password.isEmpty else { throw NASError.notConfigured }
        // 关键修复（依据 primuse SynologyAudioStationAPI）：
        // 1) session 必须是 "AudioStation"。DSM 用会话名区分套件，用自定义名
        //    （原为 "MTune"）登录拿到的 _sid 访问 SYNO.AudioStation.* 会返回 402 权限被拒绝。
        // 2) 登录固定走 auth.cgi（DSM 7 虽在 API.Info 里把 Auth 报成 entry.cgi，旧入口仍有效）。
        // 3) 用 POST + form-urlencoded，避免中文 / 特殊字符密码在 GET query 里被编码扭曲，
        //    造成迷惑性的 400「账号或密码错误」。
        let base = try baseURL()
        guard let url = URL(string: base.absoluteString + "/webapi/auth.cgi") else {
            throw NASError.invalidURL
        }
        let authVersion = apiInfo?.version(for: "SYNO.API.Auth", preferred: 7) ?? 7
        let form: [String: String] = [
            "api": "SYNO.API.Auth",
            "version": "\(authVersion)",
            "method": "login",
            "account": config.account,
            "passwd": password,
            "session": "AudioStation",
            "format": "sid"
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")
        request.httpBody = Self.formEncoded(form).data(using: .utf8)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        let json = try Self.parseEnvelope(data, api: "SYNO.API.Auth")
        guard let body = json["data"] as? [String: Any],
              let token = body["sid"] as? String else {
            throw NASError.loginFailed("未返回 sid")
        }
        sid = token
    }

    /// RFC 3986 非保留字符以外的字节一律转义（空格→%20 而非 +），DSM 按表单规则解一次即还原。
    private static func formEncoded(_ parameters: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        // 稳定顺序，便于排查
        return parameters.keys.sorted().compactMap { key -> String? in
            guard let name = key.addingPercentEncoding(withAllowedCharacters: allowed),
                  let value = parameters[key]?.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "&")
    }

    /// 会话失效时清空，下一次 ensureSession 会重新登录
    func invalidateSession() { sid = nil }

    // MARK: - 通道判定

    @discardableResult
    func resolveChannel() async -> NASActiveChannel {
        switch config.channel {
        case .webdav:
            activeChannel = .webdav
            channelNote = "按设置固定走 WebDAV + File Station（官方 API，不受 Audio Station 私有接口权限影响）。"
        case .audioStation:
            do {
                try await probeAudioStation()
                activeChannel = .audioStation
                channelNote = "按设置走 Audio Station；列库 / 播放 / 封面均来自套件 API。"
            } catch {
                activeChannel = .unavailable
                channelNote = "Audio Station 探测失败：\(error.localizedDescription)。请确认套件已安装并给该账号授权，或改用 WebDAV / 自动 / OpenSubsonic。"
            }
        case .auto:
            do {
                try await probeAudioStation()
                activeChannel = .audioStation
                channelNote = "自动：检测到 Audio Station 可用，已选用（元数据更全）。"
            } catch {
                activeChannel = .webdav
                channelNote = "自动：Audio Station 不可用（\(error.localizedDescription)），已降级到 WebDAV + File Station 官方 API。"
            }
        }
        return activeChannel
    }

    private func probeAudioStation() async throws {
        // ensureSession 内部会先跑 SYNO.API.Info 前缀探测，拿到全部 AudioStation.* 接口。
        try await ensureSession()
        // 套件未安装 / 未启动时 DSM 不上报任何 AudioStation 接口，
        // 此时直接给出明确原因，不必等到登录后再吃一个含糊的 402。
        if let info = apiInfo, !info.hasAudioStation {
            throw NASError.audioStationUnavailable("DSM 未上报 SYNO.AudioStation.* 接口，请确认已安装并启用 Audio Station 套件")
        }
        let url = try audioStationCGI(cgi: "song.cgi", api: "SYNO.AudioStation.Song",
                                      method: "list", version: 3,
                                      extra: ["limit": "1", "offset": "0",
                                              "library": "all",
                                              "additional": "song_tag,song_audio,song_rating"])
        let (data, _) = try await session.data(from: url)
        let json = try Self.parseEnvelope(data, api: "SYNO.AudioStation.Song")
        guard let body = json["data"] as? [String: Any], body["songs"] != nil else {
            throw NASError.audioStationUnavailable("song.cgi 未返回 songs")
        }
    }

    // MARK: - 列库

    /// Audio Station 全曲库（分页）。解析出的 NASItem 带 songID，播放走 stream.cgi。
    func listAudioStationSongs(limit: Int = 500, maxPages: Int = 40) async throws -> [NASItem] {
        try await ensureSession()
        var result: [NASItem] = []
        var offset = 0
        for _ in 0..<maxPages {
            let url = try audioStationCGI(
                cgi: "song.cgi", api: "SYNO.AudioStation.Song", method: "list", version: 3,
                // library=all 同时覆盖共享曲库与个人曲库；个人曲库未开启时等价于 shared。
                extra: ["limit": "\(limit)", "offset": "\(offset)", "library": "all",
                        "additional": "song_tag,song_audio,song_rating",
                        "sort_by": "title", "sort_direction": "ASC"])
            let (data, _) = try await session.data(from: url)
            let json = try Self.parseEnvelope(data, api: "SYNO.AudioStation.Song")
            guard let body = json["data"] as? [String: Any],
                  let songs = body["songs"] as? [[String: Any]] else { break }
            for item in songs {
                guard let id = item["id"] as? String else { continue }
                let path = item["path"] as? String ?? ""
                let additional = item["additional"] as? [String: Any] ?? [:]
                let tag = additional["song_tag"] as? [String: Any] ?? [:]
                let audio = additional["song_audio"] as? [String: Any] ?? [:]
                func str(_ key: String, _ fallback: String) -> String {
                    let v = tag[key] as? String ?? item[key] as? String
                    return (v?.isEmpty ?? true) ? fallback : v!
                }
                let title = str("title", (path as NSString).lastPathComponent)
                let artist = str("artist", "未知艺术家")
                let album = str("album", "未知专辑")
                let duration: TimeInterval
                if let d = audio["duration"] as? Double { duration = d }
                else if let i = audio["duration"] as? Int { duration = TimeInterval(i) }
                else { duration = 0 }
                result.append(NASItem(key: "as:\(id)", kind: .audioStation(songID: id),
                                      title: title, artist: artist, album: album,
                                      duration: duration, coverID: id))
            }
            let total = body["total"] as? Int ?? result.count
            if songs.count < limit { break }
            offset += limit
            if offset >= total { break }
        }
        return result
    }

    /// File Station 递归列目录（WebDAV 通道）。返回音频文件条目。
    func listMusicFiles(at path: String, depth: Int = 0, maxDepth: Int = 4) async throws -> [NASItem] {
        try await ensureSession()
        let url = try cgiURL(api: "SYNO.FileStation.List", method: "list", version: 2, extra: [
            "folder_path": path,
            "additional": "real_path,size,time,type",
            "limit": "1000", "offset": "0"
        ])
        let (data, _) = try await session.data(from: url)
        let json = try Self.parseEnvelope(data, api: "SYNO.FileStation.List")
        guard let body = json["data"] as? [String: Any],
              let files = body["files"] as? [[String: Any]] else {
            throw NASError.invalidResponse("FileStation.List 无 files")
        }
        let audioExt: Set<String> = ["mp3", "flac", "m4a", "aac", "wav", "ogg", "aiff", "ape", "wma", "alac"]
        var result: [NASItem] = []
        var subdirs: [String] = []
        for item in files {
            guard let p = item["path"] as? String, let name = item["name"] as? String else { continue }
            let isDir = (item["isdir"] as? Bool) ?? false
            if isDir {
                if depth < maxDepth { subdirs.append(p) }
            } else if audioExt.contains((name as NSString).pathExtension.lowercased()) {
                let base = (name as NSString).deletingPathExtension
                let parts = base.split(separator: "-", maxSplits: 1).map(String.init)
                let artist = parts.count > 1 ? parts[0].trimmingCharacters(in: .whitespaces) : "未知艺术家"
                let title = (parts.count > 1 ? parts[1] : base).trimmingCharacters(in: .whitespaces)
                result.append(NASItem(key: "file:\(p)", kind: .file(path: p),
                                      title: title.isEmpty ? base : title,
                                      artist: artist.isEmpty ? "未知艺术家" : artist,
                                      album: (p as NSString).deletingLastPathComponent
                                             == config.musicRoot ? "群晖音乐" :
                                             ((p as NSString).deletingLastPathComponent as NSString).lastPathComponent,
                                      duration: 0, coverID: nil))
            }
        }
        for dir in subdirs {
            if let more = try? await listMusicFiles(at: dir, depth: depth + 1, maxDepth: maxDepth) {
                result.append(contentsOf: more)
            }
        }
        return result
    }

    /// 按当前生效通道列全库
    func fetchLibrary() async throws -> [NASItem] {
        try await ensureSession()
        if activeChannel == .unknown { await resolveChannel() }
        switch activeChannel {
        case .audioStation:
            return try await listAudioStationSongs()
        case .webdav, .unavailable, .unknown, .feiniu, .subsonic:
            return try await listMusicFiles(at: config.musicRoot)
        }
    }

    // MARK: - 播放地址

    /// 为单个曲目换可播放地址 + 鉴权头。会话型 URL（_sid）会被标记，失败时解析器会强制重解析。
    func playback(for item: NASItem) async throws -> NASPlayback {
        try await ensureSession()
        switch item.kind {
        case .audioStation(let songID):
            let url = try audioStationCGI(cgi: "stream.cgi", api: "SYNO.AudioStation.Stream",
                                          method: "stream", version: 2, extra: ["id": songID])
            var headers: [String: String] = ["User-Agent": "MTune/3.1 (iOS)"]
            if let sid = sid { headers["Cookie"] = "sid=\(sid)" }
            return NASPlayback(url: url, headers: headers,
                               channel: .audioStation, sessionScoped: true)

        case .file(let path):
            // WebDAV 原生 Range，Basic Auth 透传；不依赖 _sid 的短时超时
            guard let url = webDAVURL(for: path) else { throw NASError.invalidURL }
            var headers: [String: String] = ["User-Agent": "MTune/3.1 (iOS)"]
            if let account = Optional(config.account), let password = credential(),
               let auth = "\(account):\(password)".data(using: .utf8) {
                headers["Authorization"] = "Basic \(auth.base64EncodedString())"
            }
            return NASPlayback(url: url, headers: headers,
                               channel: .webdav, sessionScoped: false)

        case .feiniu, .subsonic:
            // 这两类由 NASService 分发到对应客户端，群晖客户端不应收到
            throw NASError.invalidResponse("曲目类型与群晖客户端不匹配")
        }
    }

    /// Audio Station 封面（可选，失败返回 nil 不影响播放）
    func coverURL(for item: NASItem) -> URL? {
        guard item.coverID != nil else { return nil }
        guard case .audioStation(let songID) = item.kind else { return nil }
        return try? audioStationCGI(cgi: "cover.cgi", api: "SYNO.AudioStation.Cover",
                                    method: "getsongcover", version: 3, extra: ["id": songID])
    }

    // MARK: - URL 构造

    private func baseURL() throws -> URL {
        let host = config.normalizedHost
        guard !host.isEmpty, let url = URL(string: host), url.scheme != nil else {
            throw NASError.notConfigured
        }
        return url
    }

    private func cgiURL(api: String, method: String, version: Int,
                        extra: [String: String]) throws -> URL {
        let base = try baseURL()
        let path = apiInfo?.safePath(for: api, fallback: "entry.cgi") ?? "entry.cgi"
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(apiInfo?.version(for: api, preferred: version) ?? version)"),
            URLQueryItem(name: "method", value: method)
        ]
        if let sid = sid { items.append(URLQueryItem(name: "_sid", value: sid)) }
        for (k, v) in extra { items.append(URLQueryItem(name: k, value: v)) }
        comps?.queryItems = items
        guard let url = comps?.url else { throw NASError.invalidURL }
        return url
    }

    private func audioStationCGI(cgi: String, api: String, method: String,
                                 version: Int, extra: [String: String]) throws -> URL {
        let base = try baseURL()
        // 路径以 SYNO.API.Info 下发为准（只读 webapi 下相对 .cgi），fallback 到套件默认路径；
        // 版本与服务端 min/max 协商，避免 DSM 升级后固定版本号被拒绝。
        let fallback = "AudioStation/\(cgi)"
        let path = apiInfo?.safePath(for: api, fallback: fallback) ?? fallback
        let negotiated = apiInfo?.version(for: api, preferred: version) ?? version
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(negotiated)"),
            URLQueryItem(name: "method", value: method)
        ]
        if let sid = sid { items.append(URLQueryItem(name: "_sid", value: sid)) }
        for (k, v) in extra { items.append(URLQueryItem(name: k, value: v)) }
        comps?.queryItems = items
        guard let url = comps?.url else { throw NASError.invalidURL }
        return url
    }

    private func webDAVURL(for path: String) -> URL? {
        guard let base = try? baseURL(), let host = base.host else { return nil }
        var comps = URLComponents()
        comps.scheme = config.useHTTPSForWebDAV ? "https" : "http"
        comps.host = host
        comps.port = config.webDAVPort
        // File Station 返回的 path 已含共享文件夹名（/music/xxx.flac），直接沿用
        comps.path = path
        return comps.url
    }

    /// 统一信封解析。api 参数用于区分「登录接口」与「业务接口」：
    /// Audio Station / File Station 等私有接口返回的 402 是权限问题，不能误报成「登录失败」。
    private static func parseEnvelope(_ data: Data, api: String) throws -> [String: Any] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NASError.invalidResponse("非 JSON 响应")
        }
        if let success = json["success"] as? Bool, !success {
            let code = (json["error"] as? [String: Any])?["code"] as? Int ?? -1
            if code == 105 || code == 106 || code == 119 { throw NASError.sessionExpired }
            let hint = NASError.dsmHint(code)
            if api == "SYNO.API.Auth" {
                throw NASError.loginFailed(hint)
            }
            throw NASError.operationFailed("\(hint)（接口：\(api)）")
        }
        return json
    }
}
