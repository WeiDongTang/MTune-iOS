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

// MARK: - 群晖曲目
/// 挂在 Song.nasItem 上，随 Song 一起 Codable 持久化（播放队列、收藏、历史都能正确还原）。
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

    /// 由稳定哈希生成 Song.id：Swift 的 Hasher 每次启动种子随机，不能用于持久化，
    /// 这里用 FNV-1a 64 位并压到 63 位正数，保证跨启动一致且不落在在线平台 ID 段。
    var stableSongID: Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int((hash & 0x3FFF_FFFF_FFFF_FFFF) | (1 << 62))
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
    /// 透传给 AVURLAsset 的鉴权头（WebDAV Basic Auth / 飞牛 Bearer / Audio Station Cookie）
    let headers: [String: String]
    let channel: NASActiveChannel
    /// 该地址是否依赖短时会话（token / _sid 会过期，失败时应重新解析而不是复用）
    let sessionScoped: Bool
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
