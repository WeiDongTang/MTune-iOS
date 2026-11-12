import Foundation

// MARK: - NAS 服务类型（v3.1）
/// 决定用哪套协议连 NAS。群晖沿用 Audio Station / WebDAV；飞牛用原生音乐 API；
/// OpenSubsonic 是通用音乐协议（飞牛「音桥」、Navidrome、Airsonic、群晖上的 Subsonic 服务端都支持）。
/// 引入「成熟通用协议」是为了绕开 Audio Station 私有接口（song.cgi 等）在部分 DSM 上返回 402 的问题。
enum NASProvider: String, Codable, CaseIterable, Identifiable {
    case synology
    case feiniu
    case subsonic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .synology: return "群晖 NAS（Synology DSM）"
        case .feiniu:   return "飞牛 NAS（原生音乐）"
        case .subsonic: return "OpenSubsonic / Subsonic（通用）"
        }
    }

    var shortTitle: String {
        switch self {
        case .synology: return "群晖"
        case .feiniu:   return "飞牛"
        case .subsonic: return "Subsonic"
        }
    }

    var detail: String {
        switch self {
        case .synology:
            return "连接群晖 DSM，使用 Audio Station 或 WebDAV + File Station 通道。若 Audio Station 私有接口报错（如 402），请改用 WebDAV 或下方通用协议。"
        case .feiniu:
            return "连接飞牛 NAS 自带「音乐」应用（默认端口 5666），读取曲库 / 封面并播放。属非公开接口，固件升级后可能需调整；若失败请优先改用下方通用协议。"
        case .subsonic:
            return "标准 OpenSubsonic 协议，兼容飞牛「音桥」、Navidrome、Airsonic 等。推荐在 NAS 上部署音桥后使用：接口稳定、元数据最全，且不受 DSM 私有接口权限限制。"
        }
    }

    /// host 输入框的占位提示（各服务默认端口不同）
    var hostPlaceholder: String {
        switch self {
        case .synology: return "https://nas.example.com:5001"
        case .feiniu:   return "http://192.168.1.10"
        case .subsonic: return "http://192.168.1.10:14040"
        }
    }

    static let storageKey = "mtune.nas.provider"
}

// MARK: - 群晖连接通道（群晖服务类型内部使用）
/// 三通道可切换。Audio Station 是群晖自带音乐库服务，天生带曲库索引/专辑/封面/歌词，
/// 最贴合音乐播放器；WebDAV + File Station 是标准协议与官方 API，最稳但需要自己解析元数据。
enum NASChannel: String, Codable, CaseIterable, Identifiable {
    case auto
    case audioStation
    case webdav

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "自动（优先 Audio Station）"
        case .audioStation: return "Audio Station"
        case .webdav: return "WebDAV + File Station"
        }
    }

    var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .audioStation: return "Audio Station"
        case .webdav: return "WebDAV"
        }
    }

    var detail: String {
        switch self {
        case .auto: return "优先探测 Audio Station，不可用自动降级到 WebDAV + File Station"
        case .audioStation: return "列库/播放/封面/歌词走 SYNO.AudioStation.*。需安装并启用套件；属非公开接口，DSM 升级后可能变化"
        case .webdav: return "标准 WebDAV 协议播放 + 官方 File Station API 列目录，需开启 WebDAV Server"
        }
    }

    static let storageKey = "mtune.nas.channel"
    static var current: NASChannel {
        NASChannel(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .auto
    }
    func save() { UserDefaults.standard.set(rawValue, forKey: Self.storageKey) }
}

/// 本次实际生效的通道（探测后确定，供设置页展示降级原因）
enum NASActiveChannel: String {
    case unknown = "未探测"
    case audioStation = "Audio Station"
    case webdav = "WebDAV + File Station"
    case feiniu = "飞牛原生音乐"
    case subsonic = "OpenSubsonic / Subsonic"
    case unavailable = "不可用"
}

// MARK: - 曲目来源类型
/// 区分各服务曲目的原生 ID / 文件层路径，决定用哪个接口换播放地址。
enum NASItemKind: Codable, Hashable {
    case audioStation(songID: String)
    case file(path: String)
    case feiniu(guid: String)
    case subsonic(id: String)
}

// MARK: - NAS 曲目
/// 挂在 Song.nasItem 上，随 Song 一起 Codable 持久化（播放队列、收藏、历史都能正确还原）。
/// v3.3.3：补齐 NAS 真实路径与完整元数据，供文件夹视图、封面与信息展示使用。
/// 新增字段一律可选，并用自定义解码做 `decodeIfPresent`，旧版本缓存仍能安全读取；
/// 所有新参数都带默认值，历史构造点无需改动即可编译。
struct NASItem: Codable, Hashable, Identifiable {
    var id: String { key }
    /// 稳定唯一键（带服务前缀，避免跨服务冲突）
    let key: String
    let kind: NASItemKind
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    /// 封面 ID / 路径（Audio Station: cover.cgi；飞牛: static/cover；Subsonic: getCoverArt）
    let coverID: String?

    // MARK: v3.3.3 扩展字段
    /// NAS 上的真实文件路径（如 /music/王菲/专辑/歌.flac）。飞牛 / Subsonic 常缺失，用虚拟路径兜底。
    let path: String?
    let albumArtist: String?
    let composer: String?
    let genre: String?
    let year: Int?
    let trackNumber: Int?
    let discNumber: Int?
    /// kbps
    let bitrateKbps: Int?
    let codec: String?
    /// 容器 / 扩展名，如 flac / mp3 / m4a
    let container: String?
    /// Hz
    let sampleRate: Int?
    let fileSize: Int64?
    /// 0–5，0 视为未评分
    let rating: Int?

    init(key: String,
         kind: NASItemKind,
         title: String,
         artist: String,
         album: String,
         duration: TimeInterval,
         coverID: String? = nil,
         path: String? = nil,
         albumArtist: String? = nil,
         composer: String? = nil,
         genre: String? = nil,
         year: Int? = nil,
         trackNumber: Int? = nil,
         discNumber: Int? = nil,
         bitrateKbps: Int? = nil,
         codec: String? = nil,
         container: String? = nil,
         sampleRate: Int? = nil,
         fileSize: Int64? = nil,
         rating: Int? = nil) {
        self.key = key
        self.kind = kind
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.coverID = coverID
        self.path = path
        self.albumArtist = albumArtist
        self.composer = composer
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.bitrateKbps = bitrateKbps
        self.codec = codec
        self.container = container
        self.sampleRate = sampleRate
        self.fileSize = fileSize
        self.rating = rating
    }

    private enum CodingKeys: String, CodingKey {
        case key, kind, title, artist, album, duration, coverID
        case path, albumArtist, composer, genre, year, trackNumber, discNumber
        case bitrateKbps, codec, container, sampleRate, fileSize, rating
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        kind = try c.decode(NASItemKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        album = try c.decode(String.self, forKey: .album)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        coverID = try c.decodeIfPresent(String.self, forKey: .coverID)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist)
        composer = try c.decodeIfPresent(String.self, forKey: .composer)
        genre = try c.decodeIfPresent(String.self, forKey: .genre)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        sampleRate = try c.decodeIfPresent(Int.self, forKey: .sampleRate)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        rating = try c.decodeIfPresent(Int.self, forKey: .rating)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encode(album, forKey: .album)
        try c.encode(duration, forKey: .duration)
        try c.encodeIfPresent(coverID, forKey: .coverID)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(albumArtist, forKey: .albumArtist)
        try c.encodeIfPresent(composer, forKey: .composer)
        try c.encodeIfPresent(genre, forKey: .genre)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try c.encodeIfPresent(discNumber, forKey: .discNumber)
        try c.encodeIfPresent(bitrateKbps, forKey: .bitrateKbps)
        try c.encodeIfPresent(codec, forKey: .codec)
        try c.encodeIfPresent(container, forKey: .container)
        try c.encodeIfPresent(sampleRate, forKey: .sampleRate)
        try c.encodeIfPresent(fileSize, forKey: .fileSize)
        try c.encodeIfPresent(rating, forKey: .rating)
    }

    /// 由稳定哈希生成 Song.id：Swift 的 Hasher 每次启动种子随机，不能用于持久化，
    /// 这里用 FNV-1a 64 位并压到 63 位正数，保证跨启动一致且不落在在线平台 ID 段。
    /// v3.3.3 刻意保持不变，避免已有播放队列 / 收藏 / 历史里的 NAS 曲目失联。
    var stableSongID: Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int((hash & 0x3FFF_FFFF_FFFF_FFFF) | (1 << 62))
    }

    /// 所在文件夹。有真实 NAS 路径就用它；否则按 primuse `folderPlacement` 的思路
    /// 退回「艺人 / 专辑」虚拟目录，让三个服务都能用文件夹视图浏览。
    var folderPath: String {
        if let path, !path.isEmpty {
            let dir = (path as NSString).deletingLastPathComponent
            if !dir.isEmpty && dir != "/" { return dir }
        }
        let a = (artist.isEmpty || artist == "未知艺术家") ? "未分类艺人" : artist
        let b = (album.isEmpty || album == "未知专辑") ? "未分类专辑" : album
        return "/\(a)/\(b)"
    }

    var hasRealPath: Bool { !(path?.isEmpty ?? true) }

    /// 展示用格式串，如 `FLAC · 960 kbps · 44.1 kHz · 2019`
    var formatText: String? {
        let ext = container ?? path.map { (($0 as NSString).pathExtension) }
        var parts: [String] = []
        if let e = ext, !e.isEmpty { parts.append(e.uppercased()) }
        if let b = bitrateKbps, b > 0 { parts.append("\(b) kbps") }
        if let s = sampleRate, s > 0 {
            parts.append(String(format: "%.1f kHz", Double(s) / 1000.0))
        }
        if let y = year, y > 0 { parts.append("\(y)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var durationText: String {
        let t = max(0, Int(duration))
        return String(format: "%d:%02d", t / 60, t % 60)
    }

    /// 列表副标题：艺人 · 专辑，尽量补上流派 / 年份，信息量比 v3.3.2 更完整。
    var subtitleText: String {
        var base = "\(artist) · \(album)"
        if let genre, !genre.isEmpty { base += " · \(genre)" }
        if let year, year > 0 { base += " · \(year)" }
        return base
    }
}

// MARK: - 连接配置
/// 密码不落 UserDefaults，单独存 Keychain。
/// v3.1 起承载三种服务类型；自定义解码保证旧版本缓存（无新字段）也能安全读取。
struct NASConnection: Codable, Equatable {
    var host: String = ""            // 例：https://nas.example.com:5001
    var account: String = ""
    var webDAVPort: Int = 5006
    var musicRoot: String = "/music"
    var useHTTPSForWebDAV: Bool = true
    var channel: NASChannel = .auto
    // v3.1 新增
    var provider: NASProvider = .synology
    var feiniuPort: Int = 5666
    var subsonicBasePath: String = "/rest"
    var subsonicPlaintextPassword: Bool = false

    static let storageKey = "mtune.nas.connection.v1"

    enum CodingKeys: String, CodingKey {
        case host, account, webDAVPort, musicRoot, useHTTPSForWebDAV, channel
        case provider, feiniuPort, subsonicBasePath, subsonicPlaintextPassword
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        account = try c.decodeIfPresent(String.self, forKey: .account) ?? ""
        webDAVPort = try c.decodeIfPresent(Int.self, forKey: .webDAVPort) ?? 5006
        musicRoot = try c.decodeIfPresent(String.self, forKey: .musicRoot) ?? "/music"
        useHTTPSForWebDAV = try c.decodeIfPresent(Bool.self, forKey: .useHTTPSForWebDAV) ?? true
        channel = try c.decodeIfPresent(NASChannel.self, forKey: .channel) ?? .auto
        provider = try c.decodeIfPresent(NASProvider.self, forKey: .provider) ?? .synology
        feiniuPort = try c.decodeIfPresent(Int.self, forKey: .feiniuPort) ?? 5666
        subsonicBasePath = try c.decodeIfPresent(String.self, forKey: .subsonicBasePath) ?? "/rest"
        subsonicPlaintextPassword = try c.decodeIfPresent(Bool.self, forKey: .subsonicPlaintextPassword) ?? false
    }

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !account.isEmpty
    }

    /// 规范化用户输入的地址：无 scheme 时补 http://，去掉尾部斜杠。
    /// 很多「登录失败」其实只因用户填了裸 IP（如 192.168.1.10）而 URL 无法解析。
    var normalizedHost: String {
        var value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return value }
        if !value.contains("://") { value = "http://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static func load() -> NASConnection {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let c = try? JSONDecoder().decode(NASConnection.self, from: data) else {
            return NASConnection()
        }
        return c
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        channel.save()
    }
}

// MARK: - 错误
enum NASError: LocalizedError {
    case notConfigured
    case invalidURL
    case invalidResponse(String)
    case loginFailed(String)
    case operationFailed(String)
    case audioStationUnavailable(String)
    case sessionExpired
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "尚未配置 NAS 连接（服务类型 / 地址 / 账号 / 密码）"
        case .invalidURL: return "NAS 地址无效"
        case .invalidResponse(let m): return "NAS 返回异常：\(m)"
        case .loginFailed(let m): return "登录失败：\(m)"
        case .operationFailed(let m): return "操作失败：\(m)"
        case .audioStationUnavailable(let m): return "Audio Station 不可用：\(m)"
        case .sessionExpired: return "NAS 会话已过期，请重新连接"
        case .http(let c): return "NAS 返回 HTTP \(c)"
        }
    }

    /// DSM 官方《Login Web API》错误码 + 常见业务码 → 中文友好说明。
    /// 关键：402 是「权限被拒绝」，常见于 Audio Station 私有接口未授权，绝不能笼统报成「登录失败」。
    static func dsmHint(_ code: Int) -> String {
        switch code {
        case 400: return "账号或密码错误（400）"
        case 401: return "账号已被禁用（401）"
        case 402: return "权限被拒绝（402）：该账号无权访问此接口。若是 Audio Station，请在 DSM 中授予该账号套件权限，或在「NAS 连接」里改用 WebDAV + File Station / OpenSubsonic 通用协议。"
        case 403: return "需要两步验证（403）：请在 DSM 中为账号生成应用程序密码 / 设备令牌，或临时关闭两步验证。"
        case 404: return "两步验证码不正确（404）"
        case 406: return "该账号被强制要求启用两步验证（406）"
        case 407: return "IP 被封锁（407）：请检查 DSM 自动封锁 / 防火墙设置。"
        case 408: return "密码已过期，需在 DSM 中修改（408）"
        case 409, 410: return "密码过期或必须修改（\(code)）"
        case 105, 106, 119: return "会话已过期，请重新连接"
        default: return "DSM 错误码 \(code)"
        }
    }
}

// MARK: - 播放地址解析结果
struct NASPlayback {
    let url: URL
    /// 由 NASStreamLoader 用 URLSession 自行注入的鉴权头（WebDAV Basic Auth / 飞牛 Cookie + authx）。
    /// v3.3.3 起不再依赖 AVURLAssetHTTPHeaderFieldsKey 这个私有 key。
    let headers: [String: String]
    let channel: NASActiveChannel
    /// 该地址是否依赖短时会话（token / _sid 会过期，失败时应重新解析而不是复用）
    let sessionScoped: Bool
    /// 容器格式提示（UTI，如 public.mp3 / org.xiph.flac），供资源加载器填写 contentType。
    let contentTypeHint: String?
    /// 文件扩展名（小写），用于 contentType 兜底推断。
    let fileExtension: String?

    init(url: URL,
         headers: [String: String],
         channel: NASActiveChannel,
         sessionScoped: Bool,
         contentTypeHint: String? = nil,
         fileExtension: String? = nil) {
        self.url = url
        self.headers = headers
        self.channel = channel
        self.sessionScoped = sessionScoped
        self.contentTypeHint = contentTypeHint
        self.fileExtension = fileExtension
    }
}

// MARK: - 容器格式 → AVFoundation UTI
enum NASAudioFormat {
    /// 依 primuse `SynologyAudioStationSong.audioFormat` 的口径，把容器 / MIME 映射到 UTI。
    static func uti(fileExtension rawExtension: String?, mime: String?) -> String {
        let ext = (rawExtension ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased()
        switch ext {
        case "mp3": return "public.mp3"
        case "m4a", "m4b", "aac", "mp4", "m4v", "mov", "3gp": return "public.mpeg-4-audio"
        case "flac": return "org.xiph.flac"
        case "wav": return "com.microsoft.waveform-audio"
        case "aif", "aiff": return "public.aiff-audio"
        case "ogg", "oga": return "org.xiph.ogg"
        case "opus": return "org.xiph.opus"
        case "wma": return "com.microsoft.windows-media-wma"
        case "ape": return "org.monkeysaudio.ape"
        case "alac": return "public.mpeg-4-audio"
        default: break
        }
        let mimeToken = (mime ?? "").lowercased().split(separator: ";").first.map(String.init) ?? ""
        switch mimeToken {
        case "audio/mpeg": return "public.mp3"
        case "audio/mp4", "audio/x-m4a", "audio/aac": return "public.mpeg-4-audio"
        case "audio/flac", "audio/x-flac": return "org.xiph.flac"
        case "audio/wav", "audio/x-wav", "audio/wave": return "com.microsoft.waveform-audio"
        case "audio/ogg", "application/ogg": return "org.xiph.ogg"
        default: return "public.mp3"
        }
    }
}

// MARK: - 列库诊断（v3.3.1）
/// 仅用于界面展示，用于回答「连上了却看不到歌」到底卡在哪一步。
/// 绝不包含账号、密码、token、cookie 等凭据；地址只保留 scheme + host + port。
struct NASDiagnostics: Equatable {
    var providerTitle: String = "未配置"
    /// 脱敏地址：仅 scheme://host[:port]
    var hostDisplay: String = "—"
    var channel: String = "未探测"
    var channelNote: String = "尚未连接 NAS，或未执行通道探测。"
    /// 本次实际扫描范围（群晖 WebDAV 目录 / Audio Station 全库 / 飞牛曲库 / Subsonic 索引）
    var scanPath: String = "—"
    var scannedCount: Int = 0
    var duration: TimeInterval = 0
    var scannedAt: Date?
    /// 实时扫描 / 本地缓存
    var source: String = "尚未扫描"
    var lastError: String?

    var durationText: String {
        duration <= 0 ? "—" : String(format: "%.2f 秒", duration)
    }

    var scannedAtText: String {
        guard let date = scannedAt else { return "—" }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    /// 从用户填写的地址里只提取 scheme / host / port，丢弃 userinfo、路径与查询参数。
    static func redactedHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "—" }
        if !value.contains("://") { value = "http://" + value }
        guard let components = URLComponents(string: value),
              let host = components.host, !host.isEmpty else { return "—" }
        var result = (components.scheme ?? "http") + "://" + host
        if let port = components.port { result += ":\(port)" }
        return result
    }
}

// MARK: - 文件夹视图（v3.3.3）
/// 文件夹页的一个条目：子目录，或当前目录下的歌曲。
enum NASFolderEntry: Identifiable, Hashable {
    case folder(path: String, name: String, count: Int)
    case song(NASItem)

    var id: String {
        switch self {
        case .folder(let path, _, _): return "dir:" + path
        case .song(let item): return "song:" + item.key
        }
    }
}

/// 由 NASItem.folderPath 构建的只读目录浏览器。
/// 不递归建树对象，而是按路径前缀即时聚合，避免几千首歌时在主线程构造深层结构。
struct NASFolderBrowser {
    let items: [NASItem]
    let root: String

    init(items: [NASItem]) {
        self.items = items
        let firstSegments = Set(items.map { item -> String in
            let parts = item.folderPath.split(separator: "/")
            return parts.first.map(String.init) ?? ""
        })
        // 群晖真实路径都以 /music 开头，飞牛 / Subsonic 的虚拟路径以艺人开头。
        // 全部一致时用该段作为根，否则退回 "/"，避免出现只有一个巨大子目录的空白首页。
        root = firstSegments.count == 1 && !(firstSegments.first?.isEmpty ?? true)
            ? "/" + (firstSegments.first ?? "")
            : "/"
    }

    /// 某个目录下的直接子项（子目录按名称排序，歌曲按标题排序）。
    func entries(at path: String) -> [NASFolderEntry] {
        let normalized = Self.normalize(path)
        let prefix = normalized == "/" ? "/" : normalized + "/"
        var folderCounts: [String: Int] = [:]
        var directSongs: [NASItem] = []

        for item in items {
            let folder = Self.normalize(item.folderPath)
            if folder == normalized {
                directSongs.append(item)
                continue
            }
            guard folder.hasPrefix(prefix) else { continue }
            let rest = String(folder.dropFirst(prefix.count))
            guard let first = rest.split(separator: "/").first, !first.isEmpty else { continue }
            let child = (normalized == "/" ? "" : normalized) + "/" + first
            folderCounts[child, default: 0] += 1
        }

        var entries: [NASFolderEntry] = folderCounts.map { path, count in
            .folder(path: path, name: (path as NSString).lastPathComponent, count: count)
        }
        entries.sort { lhs, rhs in
            guard case .folder(_, let ln, _) = lhs,
                  case .folder(_, let rn, _) = rhs else { return false }
            return ln.localizedCaseInsensitiveCompare(rn) == .orderedAscending
        }
        let songs = directSongs
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { NASFolderEntry.song($0) }
        return entries + songs
    }

    /// 某个目录（含所有子目录）下的歌曲，用于「播放整个文件夹」与搜索。
    func songs(in path: String, recursive: Bool = true) -> [NASItem] {
        let normalized = Self.normalize(path)
        let prefix = normalized == "/" ? "/" : normalized + "/"
        return items.filter { item in
            let folder = Self.normalize(item.folderPath)
            guard recursive else { return folder == normalized }
            return folder == normalized || folder.hasPrefix(prefix)
        }
    }

    var totalSongs: Int { items.count }

    static func normalize(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "/" }
        if !value.hasPrefix("/") { value = "/" + value }
        while value.count > 1 && value.hasSuffix("/") { value.removeLast() }
        return value
    }
}
