import Foundation

// MARK: - SYNO.API.Info 动态探测结果
/// 群晖各 API 的 cgi 路径与版本跨 DSM 版本会变，一律运行时探测，不硬编码。
private struct NASAPIInfo {
    var paths: [String: String] = [:]
    var versions: [String: Int] = [:]

    init(json: [String: Any]) {
        for (key, value) in json {
            guard let e = value as? [String: Any] else { continue }
            if let p = e["path"] as? String { paths[key] = p }
            if let v = e["maxVersion"] as? Int { versions[key] = v }
        }
    }
    func path(for api: String) -> String { paths[api] ?? "entry.cgi" }
    func version(for api: String, fallback: Int) -> Int { versions[api] ?? fallback }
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
            URLQueryItem(name: "query", value:
                "SYNO.API.Auth,SYNO.FileStation.List,SYNO.FileStation.Download,SYNO.FileStation.Upload," +
                "SYNO.AudioStation.Song,SYNO.AudioStation.Cover,SYNO.AudioStation.Stream," +
                "SYNO.AudioStation.Lyrics,SYNO.AudioStation.Search")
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
        let url = try cgiURL(api: "SYNO.API.Auth", method: "login", version: 6, extra: [
            "account": config.account,
            "passwd": password,
            "session": "NasTune",
            "format": "sid"
        ])
        let (data, _) = try await session.data(from: url)
        let json = try Self.parseEnvelope(data, api: "SYNO.API.Auth")
        guard let body = json["data"] as? [String: Any],
              let token = body["sid"] as? String else {
            throw NASError.loginFailed("未返回 sid")
        }
        sid = token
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
        try await ensureSession()
        let url = try audioStationCGI(cgi: "song.cgi", api: "SYNO.AudioStation.Song",
                                      method: "list", version: 3,
                                      extra: ["limit": "1", "offset": "0",
                                              "additional": "song_tag,song_audio"])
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
                extra: ["limit": "\(limit)", "offset": "\(offset)",
                        "additional": "song_tag,song_audio,song_rating",
                        "sort_by": "title", "sort_direction": "asc"])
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
            var headers: [String: String] = ["User-Agent": "NasTune/3.1 (iOS)"]
            if let sid = sid { headers["Cookie"] = "sid=\(sid)" }
            return NASPlayback(url: url, headers: headers,
                               channel: .audioStation, sessionScoped: true)

        case .file(let path):
            // WebDAV 原生 Range，Basic Auth 透传；不依赖 _sid 的短时超时
            guard let url = webDAVURL(for: path) else { throw NASError.invalidURL }
            var headers: [String: String] = ["User-Agent": "NasTune/3.1 (iOS)"]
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
        let path = apiInfo?.path(for: api) ?? "entry.cgi"
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(apiInfo?.version(for: api, fallback: version) ?? version)"),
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
        let discovered = apiInfo?.path(for: api)
        let path = (discovered?.isEmpty == false && discovered != "entry.cgi")
                   ? discovered! : "AudioStation/\(cgi)"
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(version)"),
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
