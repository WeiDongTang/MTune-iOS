import Foundation

// MARK: - SYNO.API.Info 动态探测结果
/// 群晖各 API 的 cgi 路径与版本跨 DSM 版本会变，不做硬编码，一律运行时探测。
struct SynologyAPIInfo {
    private(set) var paths: [String: String] = [:]
    private(set) var versions: [String: Int] = [:]

    init(json: [String: Any]) {
        for (key, value) in json {
            guard let entry = value as? [String: Any] else { continue }
            if let path = entry["path"] as? String { paths[key] = path }
            if let maxV = entry["maxVersion"] as? Int { versions[key] = maxV }
        }
    }

    func path(for api: String) -> String { paths[api] ?? "entry.cgi" }
    func version(for api: String, fallback: Int = 1) -> Int { versions[api] ?? fallback }
}

// MARK: - 连接配置（密码不落地，运行时从 Keychain 读）
struct SynologyConfig {
    var host: String = ""                // https://nas.example.com:5001
    var account: String = ""
    var webDAVPort: Int = 5006
    var musicRoot: String = "/music"
    var downloadFolder: String = "/music/下载"
    var writableAccount: String = ""    // 独立可写账号，仅授权 downloadFolder
    var transportMode: SynologyTransportMode = .auto
}

// MARK: - 群晖客户端
/// 官方公开 API：SYNO.API.Info / SYNO.Auth / SYNO.FileStation.List / Download / Upload
/// 播放流优先走 WebDAV（原生 Range 支持，不依赖 15 分钟超时的 _sid）。
final class SynologyClient: SynologyServing {

    private(set) var config: SynologyConfig
    private let session: URLSession
    private var sid: String?
    private var apiInfo: SynologyAPIInfo?
    private let credential: () -> String?

    // MARK: 当前生效通道（v2.2 三通道可切换，供设置页展示与降级说明）
    private(set) var activeTransport: ActiveSynologyTransport = .unknown
    private(set) var transportNote: String = "尚未连接群晖，或未执行通道探测。"

    init(config: SynologyConfig,
         session: URLSession = .shared,
         credential: @escaping () -> String?) {
        self.config = config
        self.session = session
        self.credential = credential
    }

    func update(config: SynologyConfig) {
        self.config = config
        self.sid = nil
        self.apiInfo = nil
    }

    // MARK: SYNO.API.Info
    func probe() async throws {
        guard let base = baseURL else { throw PlayerError.notConfigured }
        var comps = URLComponents(url: base.appendingPathComponent("webapi/query.cgi"),
                                 resolvingAgainstBaseURL: false)
        comps?.queryItems = [
            URLQueryItem(name: "api", value: "SYNO.API.Info"),
            URLQueryItem(name: "version", value: "1"),
            URLQueryItem(name: "method", value: "query"),
            // 一并探测 Audio Station 相关 API：非官方接口，路径/版本跨 DSM 会变，运行时以探测结果为准
            URLQueryItem(name: "query", value:
                "SYNO.API.Auth,SYNO.FileStation.List,SYNO.FileStation.Download,SYNO.FileStation.Upload," +
                "SYNO.AudioStation.Song,SYNO.AudioStation.Folder,SYNO.AudioStation.Cover," +
                "SYNO.AudioStation.Stream,SYNO.AudioStation.Lyrics,SYNO.AudioStation.Search")
        ]
        guard let url = comps?.url else { throw PlayerError.notConfigured }
        let (data, _) = try await session.data(from: url)
        let json = try SynologyClient.parseEnvelope(data)
        guard let body = json["data"] as? [String: Any] else { throw PlayerError.invalidResponse }
        apiInfo = SynologyAPIInfo(json: body)
    }

    // MARK: SYNO.Auth（DSM 6/7 兼容）
    func login() async throws {
        guard !config.account.isEmpty, let password = credential(), !password.isEmpty else {
            throw PlayerError.notConfigured
        }
        let url = try cgiURL(api: "SYNO.API.Auth", method: "login", version: 6, extra: [
            "account": config.account,
            "passwd": password,
            "session": "NasTune",
            "format": "sid"
        ])
        let (data, _) = try await session.data(from: url)
        let json = try SynologyClient.parseEnvelope(data)
        guard let body = json["data"] as? [String: Any],
              let token = body["sid"] as? String else { throw PlayerError.invalidResponse }
        sid = token
    }

    // MARK: SYNO.FileStation.List
    func listMusicFiles(at path: String) async throws -> [SynologyFile] {
        try await ensureSession()
        let url = try cgiURL(api: "SYNO.FileStation.List", method: "list", version: 2, extra: [
            "folder_path": path,
            "additional": "real_path,size,time,type",
            "limit": "1000",
            "offset": "0"
        ])
        let (data, _) = try await session.data(from: url)
        let json = try SynologyClient.parseEnvelope(data)
        guard let body = json["data"] as? [String: Any],
              let files = body["files"] as? [[String: Any]] else { throw PlayerError.invalidResponse }

        var result: [SynologyFile] = []
        for item in files {
            guard let p = item["path"] as? String, let name = item["name"] as? String else { continue }
            let isDir = (item["isdir"] as? Bool) ?? false
            let size = (item["size"] as? Int64) ?? 0
            let additional = item["additional"] as? [String: Any]
            let mtime = (additional?["time"] as? [String: Any])?["mtime"] as? TimeInterval ?? 0
            result.append(SynologyFile(path: p, name: name, isDirectory: isDir,
                                       size: size, modified: Date(timeIntervalSince1970: mtime)))
        }
        return result
    }

    // MARK: 播放直链：优先 WebDAV（Range 原生、认证不依赖 _sid）
    func downloadURL(for path: String) -> URL? {
        guard let base = baseURL, let host = base.host else { return nil }
        let scheme = base.scheme ?? "https"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = config.webDAVPort
        // v2.2 修正：File Station 返回的 path 已包含共享文件夹名（如 /music/xxx.flac），
        // WebDAV 根与之一致，直接沿用；旧代码 "\(/music)" + path 会拼成 /music/music/xxx.flac。
        comps.path = path
        return comps.url
    }

    // MARK: - 通道判定（v2.2）
    /// 依据设置决定本次实际生效的通道；auto 会先探测 Audio Station，失败降级 WebDAV。
    /// 结果写入 activeTransport / transportNote，供设置页展示「当前生效通道 + 降级原因」。
    @discardableResult
    func resolveTransport() async -> ActiveSynologyTransport {
        switch config.transportMode {
        case .webdav:
            activeTransport = .webdav
            transportNote = "按设置固定走 WebDAV + File Station（未探测 Audio Station）。"
            return activeTransport

        case .audioStation:
            do {
                try await probeAudioStation()
                activeTransport = .audioStation
                transportNote = "按设置走 Audio Station；列库/播放/封面/歌词均来自套件 API。"
            } catch {
                activeTransport = .unavailable
                transportNote = "Audio Station 探测失败：\(error.localizedDescription)。请确认套件已安装启用，或改用 WebDAV / 自动。"
            }
            return activeTransport

        case .auto:
            do {
                try await probeAudioStation()
                activeTransport = .audioStation
                transportNote = "自动：检测到 Audio Station 可用，已选用（元数据更全）。"
            } catch {
                activeTransport = .webdav
                transportNote = "自动：Audio Station 不可用（\(error.localizedDescription)），已降级 WebDAV + File Station。"
            }
            return activeTransport
        }
    }

    /// 探测 Audio Station 是否可用：轻量列 1 首，成功即认为套件与账号权限就绪。
    func probeAudioStation() async throws {
        try await ensureSession()
        let url = try audioStationCGIURL(
            cgi: "song.cgi", api: "SYNO.AudioStation.Song",
            method: "list", version: 3,
            extra: ["limit": "1", "offset": "0", "additional": "song_tag,song_audio"]
        )
        let (data, _) = try await session.data(from: url)
        let json = try SynologyClient.parseEnvelope(data)
        guard let body = json["data"] as? [String: Any], body["songs"] != nil else {
            throw PlayerError.invalidResponse
        }
    }

    /// 分页拉取 Audio Station 全曲库（additional 带上标签/音频/评分）
    func listAudioStationSongs(limit: Int = 1000, maxPages: Int = 20) async throws -> [AudioStationSong] {
        try await ensureSession()
        var result: [AudioStationSong] = []
        var offset = 0
        for _ in 0..<maxPages {
            let url = try audioStationCGIURL(
                cgi: "song.cgi", api: "SYNO.AudioStation.Song",
                method: "list", version: 3,
                extra: ["limit": "\(limit)", "offset": "\(offset)",
                        "additional": "song_tag,song_audio,song_rating",
                        "sort_by": "title", "sort_direction": "asc"]
            )
            let (data, _) = try await session.data(from: url)
            let json = try SynologyClient.parseEnvelope(data)
            guard let body = json["data"] as? [String: Any],
                  let songs = body["songs"] as? [[String: Any]] else { break }
            for item in songs {
                if let song = AudioStationSong.parse(item) { result.append(song) }
            }
            let total = body["total"] as? Int ?? result.count
            if songs.count < limit { break }
            offset += limit
            if offset >= total { break }
        }
        return result
    }

    /// Audio Station 播放流（带 _sid，短 TTL；过期由 PlaybackResolver 重新解析）
    func audioStationStreamURL(for songID: String) throws -> URL {
        try audioStationCGIURL(
            cgi: "stream.cgi", api: "SYNO.AudioStation.Stream",
            method: "stream", version: 2, extra: ["id": songID]
        )
    }

    /// Audio Station 封面（探测失败时返回 nil，不影响曲库加载）
    func audioStationCoverURL(for songID: String) -> URL? {
        try? audioStationCGIURL(
            cgi: "cover.cgi", api: "SYNO.AudioStation.Cover",
            method: "getsongcover", version: 3, extra: ["id": songID]
        )
    }

    /// Audio Station 歌词（可选增强，失败返回 nil 不影响播放）
    func audioStationLyrics(for songID: String) async -> String? {
        guard let url = try? audioStationCGIURL(
            cgi: "lyrics.cgi", api: "SYNO.AudioStation.Lyrics",
            method: "getlyrics", version: 2, extra: ["id": songID]
        ) else { return nil }
        guard let (data, _) = try? await session.data(from: url),
              let json = try? SynologyClient.parseEnvelope(data),
              let body = json["data"] as? [String: Any] else { return nil }
        return body["lyrics"] as? String
    }

    /// Audio Station 套件 API 走专用 CGI 路径（/webapi/AudioStation/*.cgi），
    /// 与 File Station 的 entry.cgi 不同；若 SYNO.API.Info 探测到路径则优先采用。
    private func audioStationCGIURL(cgi: String, api: String, method: String,
                                    version: Int, extra: [String: String]) throws -> URL {
        guard let base = baseURL else { throw PlayerError.notConfigured }
        let discovered = apiInfo?.path(for: api)
        let path: String
        if let d = discovered, d != "entry.cgi", !d.isEmpty {
            path = d
        } else {
            path = "AudioStation/\(cgi)"
        }
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(version)"),
            URLQueryItem(name: "method", value: method)
        ]
        if let sid = sid { items.append(URLQueryItem(name: "_sid", value: sid)) }
        for (key, value) in extra { items.append(URLQueryItem(name: key, value: value)) }
        comps?.queryItems = items
        guard let url = comps?.url else { throw PlayerError.notConfigured }
        return url
    }

    /// 降级链第 2 级：FileStation.Download（依赖 _sid）
    func fileStationDownloadURL(for path: String) throws -> URL {
        try cgiURL(api: "SYNO.FileStation.Download", method: "download", version: 2, extra: [
            "path": path,
            "mode": "open"
        ])
    }

    // MARK: 回写群晖（官方 SYNO.FileStation.Upload，RFC1867 multipart）
    func upload(data: Data, to folder: String, filename: String, overwrite: Bool = false) async throws {
        try await ensureSession()
        let url = try cgiURL(api: "SYNO.FileStation.Upload", method: "upload", version: 2, extra: [
            "path": folder,
            "create_parents": "true",
            "overwrite": overwrite ? "true" : "false"
        ])

        let boundary = "----NasTuneBoundary\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { if let d = string.data(using: .utf8) { body.append(d) } }

        // 注意：二进制文件必须是最后一个 part
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"api\"\r\n\r\nSYNO.FileStation.Upload\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"version\"\r\n\r\n2\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"method\"\r\n\r\nupload\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"path\"\r\n\r\n\(folder)\r\n")
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: application/octet-stream\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")
        request.httpBody = body
        let (responseData, _) = try await session.data(for: request)
        _ = try SynologyClient.parseEnvelope(responseData)
    }

    /// WebDAV PUT 备选上传通道（不依赖 _sid，与播放流复用同一凭据）
    func webDAVPut(data: Data, to remotePath: String) async throws {
        guard let base = baseURL, let host = base.host else { throw PlayerError.notConfigured }
        let scheme = base.scheme ?? "https"
        guard let url = URL(string: "\(scheme)://\(host):\(config.webDAVPort)/music\(remotePath)") else {
            throw PlayerError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if let account = Optional(config.writableAccount.isEmpty ? config.account : config.writableAccount),
           let password = credential(),
           let auth = "\(account):\(password)".data(using: .utf8) {
            request.setValue("Basic \(auth.base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = data
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw PlayerError.invalidResponse
        }
    }

    /// 上传后用 FileStation.List 重扫目标目录，立即刷新 App 自建索引（绕开 Audio Station 不自动索引的坑）
    func rescan(folder: String) async throws -> [SynologyFile] {
        try await listMusicFiles(at: folder)
    }

    // MARK: - 内部
    private var baseURL: URL? {
        guard !config.host.isEmpty else { return nil }
        return URL(string: config.host)
    }

    private func cgiURL(api: String, method: String, version: Int, extra: [String: String]) throws -> URL {
        guard let base = baseURL else { throw PlayerError.notConfigured }
        let path = apiInfo?.path(for: api) ?? "entry.cgi"
        var comps = URLComponents(url: base.appendingPathComponent("webapi/\(path)"),
                                  resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(apiInfo?.version(for: api, fallback: version) ?? version)"),
            URLQueryItem(name: "method", value: method)
        ]
        if let sid = sid { items.append(URLQueryItem(name: "_sid", value: sid)) }
        for (key, value) in extra { items.append(URLQueryItem(name: key, value: value)) }
        comps?.queryItems = items
        guard let url = comps?.url else { throw PlayerError.notConfigured }
        return url
    }

    /// internal 可见：Audio Station 通道在生成带 _sid 的流/封面 URL 前需先确保会话有效
    func ensureSession() async throws {
        if apiInfo == nil { try await probe() }
        if sid == nil { try await login() }
    }

    static func parseEnvelope(_ data: Data) throws -> [String: Any] {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlayerError.invalidResponse
        }
        if let success = json["success"] as? Bool, !success {
            let code = (json["error"] as? [String: Any])?["code"] as? Int ?? -1
            if code == 429 || code == 119 { throw PlayerError.rateLimited }
            throw PlayerError.invalidResponse
        }
        return json
    }
}

// MARK: 协议适配（对外暴露 public 的 upload(data:to:overwrite:) 签名）
extension SynologyClient {
    func upload(data: Data, to path: String, overwrite: Bool) async throws {
        let folder = (path as NSString).deletingLastPathComponent
        let filename = (path as NSString).lastPathComponent
        try await upload(data: data, to: folder, filename: filename, overwrite: overwrite)
    }
}
