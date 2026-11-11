import Foundation

// MARK: - 群晖连接通道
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

    static let storageKey = "nastune.nas.channel"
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
    case unavailable = "不可用"
}

// MARK: - 曲目来源类型
/// 区分 Audio Station 曲目 ID 与文件层路径，决定用哪个接口换播放地址。
enum NASItemKind: Codable, Hashable {
    case audioStation(songID: String)
    case file(path: String)
}

// MARK: - 群晖曲目
/// 挂在 Song.nasItem 上，随 Song 一起 Codable 持久化（播放队列、收藏、历史都能正确还原）。
struct NASItem: Codable, Hashable, Identifiable {
    var id: String { key }
    /// 稳定唯一键（Audio Station: 歌曲 ID；文件层: 完整路径）
    let key: String
    let kind: NASItemKind
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    /// Audio Station 封面 ID（封面走 cover.cgi，需要 _sid）
    let coverID: String?

    /// 由稳定哈希生成 Song.id：Swift 的 Hasher 每次启动种子随机，不能用于持久化，
    /// 这里用 FNV-1a 64 位并压到 63 位正数，保证跨启动一致且不落在在线平台 ID 段。
    var stableSongID: Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        // 高位段（1<<62 起）避开网易云/QQ 等在线平台 ID，同时恒为正
        return Int((hash & 0x3FFF_FFFF_FFFF_FFFF) | (1 << 62))
    }
}

// MARK: - 连接配置
/// 密码不落 UserDefaults，单独存 Keychain。
struct NASConnection: Codable, Equatable {
    var host: String = ""            // 例：https://nas.example.com:5001
    var account: String = ""
    var webDAVPort: Int = 5006
    var musicRoot: String = "/music"
    var useHTTPSForWebDAV: Bool = true
    var channel: NASChannel = .auto

    static let storageKey = "nastune.nas.connection.v1"

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && !account.isEmpty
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
    case audioStationUnavailable(String)
    case sessionExpired
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "尚未配置群晖连接（地址 / 账号 / 密码）"
        case .invalidURL: return "群晖地址无效"
        case .invalidResponse(let m): return "群晖返回异常：\(m)"
        case .loginFailed(let m): return "登录失败：\(m)"
        case .audioStationUnavailable(let m): return "Audio Station 不可用：\(m)"
        case .sessionExpired: return "群晖会话已过期，请重新连接"
        case .http(let c): return "群晖返回 HTTP \(c)"
        }
    }
}

// MARK: - 播放地址解析结果
struct NASPlayback {
    let url: URL
    /// 透传给 AVURLAsset 的鉴权头（WebDAV Basic Auth / Audio Station Cookie）
    let headers: [String: String]
    let channel: NASActiveChannel
    /// 该地址是否依赖短时会话（_sid 会过期，失败时应重新解析而不是复用）
    let sessionScoped: Bool
}
