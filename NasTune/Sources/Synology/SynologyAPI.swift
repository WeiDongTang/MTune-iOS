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
            URLQueryItem(name: "query", value: "SYNO.API.Auth,SYNO.FileStation.List,SYNO.FileStation.Download,SYNO.FileStation.Upload,SYNO.AudioStation.Song")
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
        // File Station 的 path 形如 /music/xxx.flac；WebDAV 共享文件夹名需可配置，这里取 root 首段
        comps.path = "/music" + path
        return comps.url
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

    private func ensureSession() async throws {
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
