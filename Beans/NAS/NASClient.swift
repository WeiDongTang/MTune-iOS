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
    /// v3.3.3：按 primuse `SynologyAudioStationSong` 的口径解析全部元数据与真实 NAS 路径，
    /// 供文件夹视图、封面与信息展示使用；字段取值一律宽松（DSM 会把数字写成字符串）。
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
                guard let id = Self.string(item["id"]) else { continue }
                let path = Self.string(item["path"])
                let additional = item["additional"] as? [String: Any] ?? [:]
                let tag = additional["song_tag"] as? [String: Any] ?? [:]
                let audio = additional["song_audio"] as? [String: Any] ?? [:]
                let ratingBox = additional["song_rating"] as? [String: Any] ?? [:]
                func tagString(_ key: String, _ fallback: String) -> String {
                    let value = Self.string(tag[key]) ?? Self.string(item[key])
                    return (value?.isEmpty ?? true) ? fallback : value!
                }
                let filename = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
                let title = tagString("title", (filename?.isEmpty ?? true) ? "未知曲目" : filename!)
                let artist = tagString("artist", "未知艺术家")
                let album = tagString("album", "未知专辑")
                let duration = Self.double(audio["duration"]) ?? Self.double(item["duration"]) ?? 0
                let bitrateBps = Self.int(audio["bitrate"])
                let bitrateKbps = bitrateBps.map { max(1, Int((Double($0) / 1000.0).rounded())) }
                let fileExtension = path.map { ($0 as NSString).pathExtension.lowercased() }
                result.append(NASItem(
                    key: "as:\(id)", kind: .audioStation(songID: id),
                    title: title, artist: artist, album: album,
                    duration: duration, coverID: id,
                    path: path,
                    albumArtist: Self.string(tag["album_artist"]),
                    composer: Self.string(tag["composer"]),
                    genre: Self.normalizedGenre(Self.string(tag["genre"])),
                    year: Self.int(tag["year"]),
                    trackNumber: Self.int(tag["track"]),
                    discNumber: Self.int(tag["disc"]),
                    bitrateKbps: bitrateKbps,
                    codec: Self.string(audio["codec"]),
                    container: Self.string(audio["container"]) ?? (fileExtension?.isEmpty == false ? fileExtension : nil),
                    sampleRate: Self.int(audio["frequency"]) ?? Self.int(audio["sample_rate"]),
                    fileSize: Self.int64(audio["filesize"]) ?? Self.int64(item["filesize"]),
                    rating: Self.int(ratingBox["rating"]) ?? Self.int(additional["song_rating"])))
            }
            let total = Self.int(body["total"]) ?? result.count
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
                                      duration: 0, coverID: nil,
                                      // WebDAV 通道本来就有真实目录，直接用于文件夹视图。
                                      path: p,
                                      container: (name as NSString).pathExtension.lowercased()))
            }
        }
        for dir in subdirs {
            if let more = try? await listMusicFiles(at: dir, depth: depth + 1, maxDepth: maxDepth) {
                result.append(contentsOf: more)
            }
        }
        return result
    }

    /// v3.3.5：列出同目录文件，用于找 sidecar 歌词 / 目录封面。
    /// 请求形状与 primuse `SynologyAPI.downloadFile` 一致：SYNO.FileStation.* + `_sid`。
    func listFiles(in directory: String) async throws -> [NASFileRef] {
        try await ensureSession()
        let url = try cgiURL(api: "SYNO.FileStation.List", method: "list", version: 2, extra: [
            "folder_path": directory,
            "additional": "real_path,size,time,type",
            "limit": "1000", "offset": "0"
        ])
        let (data, _) = try await session.data(from: url)
        let json = try Self.parseEnvelope(data, api: "SYNO.FileStation.List")
        guard let body = json["data"] as? [String: Any],
              let files = body["files"] as? [[String: Any]] else {
            throw NASError.invalidResponse("FileStation.List 无 files")
        }
        return files.compactMap { item -> NASFileRef? in
            guard let p = item["path"] as? String, let n = item["name"] as? String else { return nil }
            return NASFileRef(name: n, path: p, isDirectory: (item["isdir"] as? Bool) ?? false)
        }
    }

    /// v3.3.5：下载 sidecar 文件全文（`entry.cgi?api=SYNO.FileStation.Download&method=download&path=...&mode=download&_sid=...`）。
    /// primuse 明确提醒：二进制端点在 sid 过期 / 路径不存在时会回 `HTTP 200 + JSON` 错误体。
    func downloadFile(at path: String) async throws -> Data {
        try await ensureSession()
        let url = try cgiURL(api: "SYNO.FileStation.Download", method: "download", version: 2, extra: [
            "path": path, "mode": "download"
        ])
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw NASError.http(http.statusCode)
        }
        let head = String(data: Data(data.prefix(256)), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.hasPrefix("{"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let ok = json["success"] as? Bool, !ok {
            let code = (json["error"] as? [String: Any])?["code"] as? Int ?? -1
            if [105, 106, 107, 119, 150].contains(code) { throw NASError.sessionExpired }
            throw NASError.invalidResponse("FileStation.Download 错误 \(code)")
        }
        return data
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
    /// v3.3.3：只靠 URL 里的 `_sid` 认证（primuse 同款），不再注入 Cookie；
    /// CUE 整轨切出的虚拟音轨改走 `method=transcode` + `/0.mp3` 后缀。
    func playback(for item: NASItem) async throws -> NASPlayback {
        try await ensureSession()
        switch item.kind {
        case .audioStation(let songID):
            // primuse 同款「播放前先验会话」：stream URL 里带 _sid，而 DSM 的 _sid
            // 绑定登录来源 IP —— 内网登录后切到手机流量，旧 _sid 请求 stream.cgi
            // 会失效（150），直接交给 AVPlayer 只会表现为「点击后没反应」。
            // 先用一次轻量 song.cgi 请求确认会话有效：失效时抛 sessionExpired，
            // 由 NASService.playback 的 catch 清 sid 重登（新 IP 拿新 _sid）再重试。
            let checkURL = try audioStationCGI(
                cgi: "song.cgi", api: "SYNO.AudioStation.Song",
                method: "list", version: 3,
                extra: ["limit": "1", "offset": "0", "library": "all"])
            let (checkData, _) = try await session.data(from: checkURL)
            _ = try Self.parseEnvelope(checkData, api: "SYNO.AudioStation.Song")
            // primuse SynologyAudioStationAPI.streamCall：`music_v_` 没有独立文件，
            // `method=stream` 播不了，必须由服务端现转成 mp3。
            let isVirtualTrack = songID.hasPrefix("music_v_")
            let url = try audioStationCGI(
                cgi: "stream.cgi", api: "SYNO.AudioStation.Stream",
                method: isVirtualTrack ? "transcode" : "stream", version: 2,
                extra: isVirtualTrack ? ["id": songID, "format": "mp3"] : ["id": songID],
                pathSuffix: isVirtualTrack ? "/0.mp3" : "")
            let headers = ["User-Agent": "MTune/3.3 (iOS)"]
            let fileExtension = isVirtualTrack ? "mp3" : Self.fileExtension(for: item)
            return NASPlayback(
                url: url, headers: headers, channel: .audioStation, sessionScoped: true,
                contentTypeHint: fileExtension.map { NASAudioFormat.uti(fileExtension: $0, mime: nil) },
                fileExtension: fileExtension)

        case .file(let path):
            // WebDAV 原生 Range，Basic Auth 由 NASStreamLoader 每次请求注入。
            guard let url = webDAVURL(for: path) else { throw NASError.invalidURL }
            var headers: [String: String] = ["User-Agent": "MTune/3.3 (iOS)"]
            if let password = credential(),
               let auth = "\(config.account):\(password)".data(using: .utf8) {
                headers["Authorization"] = "Basic \(auth.base64EncodedString())"
            }
            let fileExtension = (path as NSString).pathExtension.lowercased()
            let ext: String? = fileExtension.isEmpty ? nil : fileExtension
            return NASPlayback(
                url: url, headers: headers, channel: .webdav, sessionScoped: false,
                contentTypeHint: ext.map { NASAudioFormat.uti(fileExtension: $0, mime: nil) },
                fileExtension: ext)

        case .feiniu, .subsonic:
            // 这两类由 NASService 分发到对应客户端，群晖客户端不应收到
            throw NASError.invalidResponse("曲目类型与群晖客户端不匹配")
        }
    }

    /// Audio Station 封面（可选，失败返回 nil 不影响播放）。
    /// 依 primuse coverCall 补 `library=all`，且不加 `output_default`（避免拿到占位图）。
    func coverURL(for item: NASItem) -> URL? {
        guard item.coverID != nil else { return nil }
        guard case .audioStation(let songID) = item.kind else { return nil }
        return try? audioStationCGI(cgi: "cover.cgi", api: "SYNO.AudioStation.Cover",
                                    method: "getsongcover", version: 3,
                                    extra: ["id": songID, "library": "all"])
    }

    /// 封面请求带 `_sid`（已在 URL query）与 Cookie，供 NASArtworkView 自取。
    func coverRequest(for item: NASItem) -> URLRequest? {
        guard let url = coverURL(for: item) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("MTune/3.3 (iOS)", forHTTPHeaderField: "User-Agent")
        if let sid { request.setValue("sid=\(sid)", forHTTPHeaderField: "Cookie") }
        return request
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
                                 version: Int, extra: [String: String],
                                 pathSuffix: String = "") throws -> URL {
        let base = try baseURL()
        // 路径以 SYNO.API.Info 下发为准（只读 webapi 下相对 .cgi），fallback 到套件默认路径；
        // 版本与服务端 min/max 协商，避免 DSM 升级后固定版本号被拒绝。
        let fallback = "AudioStation/\(cgi)"
        let path = apiInfo?.safePath(for: api, fallback: fallback) ?? fallback
        let negotiated = apiInfo?.version(for: api, preferred: version) ?? version
        // 用字符串拼接而非 appendingPathComponent：转码流的 `/0.mp3` 必须原样
        // 接在 cgi 路径末尾（primuse endpointComponents + pathSuffix 同款），
        // 被当作文件名编码会让 DSM 认不出转码请求。
        let root = base.absoluteString.hasSuffix("/")
            ? base.absoluteString : base.absoluteString + "/"
        guard var comps = URLComponents(string: root + "webapi/" + path + pathSuffix) else {
            throw NASError.invalidURL
        }
        var items = [
            URLQueryItem(name: "api", value: api),
            URLQueryItem(name: "version", value: "\(negotiated)"),
            URLQueryItem(name: "method", value: method)
        ]
        if let sid = sid { items.append(URLQueryItem(name: "_sid", value: sid)) }
        for (k, v) in extra { items.append(URLQueryItem(name: k, value: v)) }
        comps.queryItems = items
        guard let url = comps.url else { throw NASError.invalidURL }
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
            // primuse: 105/106/107/119/150 都属于会话失效（150 = 换网络后登录 IP 与请求 IP 不符）。
            if [105, 106, 107, 119, 150].contains(code) { throw NASError.sessionExpired }
            let hint = NASError.dsmHint(code)
            if api == "SYNO.API.Auth" {
                throw NASError.loginFailed(hint)
            }
            throw NASError.operationFailed("\(hint)（接口：\(api)）")
        }
        return json
    }

    // MARK: - 宽松取值（DSM 同一字段时而是数字、时而是字符串）
    private static func string(_ value: Any?) -> String? {
        if let text = value as? String { return text.isEmpty ? nil : text }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    private static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// Audio Station 会把多值流派重复拼接并在 128 字节处截断，这里去重后合并。
    private static func normalizedGenre(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.components(separatedBy: ";")
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !piece.isEmpty {
            if seen.insert(piece).inserted { result.append(piece) }
        }
        return result.isEmpty ? nil : result.joined(separator: "; ")
    }

    /// 容器格式优先取 song_audio.container，否则退回文件扩展名。
    private static func fileExtension(for item: NASItem) -> String? {
        if let container = item.container, !container.isEmpty {
            let trimmed = container.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
            return trimmed.isEmpty ? nil : trimmed
        }
        if let path = item.path {
            let ext = (path as NSString).pathExtension.lowercased()
            return ext.isEmpty ? nil : ext
        }
        return nil
    }
}
