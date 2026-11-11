import Foundation

// MARK: - 音源标识
enum SourceID: String, Codable, CaseIterable, Identifiable, Hashable {
    case synology = "nas"
    case local     = "local"
    case netease   = "wy"
    case qq        = "tx"
    case kugou     = "kg"
    case kuwo      = "kw"
    case migu      = "mg"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .synology: return "NAS"
        case .local:   return "本机"
        case .netease: return "网易云"
        case .qq:      return "QQ音乐"
        case .kugou:   return "酷狗"
        case .kuwo:   return "酷我"
        case .migu:   return "咪咕"
        }
    }

    var isOwned: Bool { self == .synology || self == .local }
    var isThirdParty: Bool { !isOwned }
}

// MARK: - 能力标签（不靠颜色区分，靠结构化字段）
struct Capabilities: Codable, Hashable {
    var canStream: Bool        = true
    var canDownload: Bool      = true
    var canArchiveToNAS: Bool  = false
    var canExport: Bool        = false
    var canWritePlaylist: Bool = false
    var canOffline: Bool       = false
    var hasArtwork: Bool       = true
    var hasLyrics: Bool        = false
}

// MARK: - 权利标签
struct Rights: Codable, Hashable {
    var canShareOutside: Bool      = true
    var canPersist: Bool           = true
    var requiresConfirmation: Bool = false
    var note: String?              = nil
}

// MARK: - 曲目引用：播放队列只存这个，不存播放链接
struct TrackRef: Codable, Hashable, Identifiable {
    var sourceID: SourceID
    var nativeID: String
    var preferredQuality: MusicQuality?
    var capabilities: Capabilities
    var rights: Rights

    var id: String { "\(sourceID.rawValue):\(nativeID)" }

    init(sourceID: SourceID,
         nativeID: String,
         preferredQuality: MusicQuality? = nil,
         capabilities: Capabilities? = nil,
         rights: Rights? = nil) {
        self.sourceID = sourceID
        self.nativeID = nativeID
        self.preferredQuality = preferredQuality
        self.capabilities = capabilities ?? TrackRef.defaultCapabilities(for: sourceID)
        self.rights = rights ?? TrackRef.defaultRights(for: sourceID)
    }

    static func defaultCapabilities(for source: SourceID) -> Capabilities {
        if source.isOwned {
            return Capabilities(canStream: true, canDownload: true,
                                canArchiveToNAS: true, canExport: true,
                                canWritePlaylist: true, canOffline: true,
                                hasArtwork: true, hasLyrics: true)
        }
        return Capabilities(canStream: true, canDownload: true,
                            canArchiveToNAS: false, canExport: false,
                            canWritePlaylist: false, canOffline: true,
                            hasArtwork: true, hasLyrics: false)
    }

    static func defaultRights(for source: SourceID) -> Rights {
        if source.isOwned {
            return Rights(canShareOutside: true, canPersist: true,
                          requiresConfirmation: false, note: nil)
        }
        return Rights(canShareOutside: false, canPersist: true,
                      requiresConfirmation: true,
                      note: "第三方内容，仅供个人使用，禁止对外分享或再分发")
    }
}

// MARK: - 音源健康状态
enum HealthState: String, Codable, Hashable {
    case healthy
    case degraded
    case offline
}

struct SourceHealth: Codable, Hashable, Identifiable {
    var sourceID: SourceID
    var state: HealthState
    var detail: String?
    var rateLimitRemaining: Int?
    var lastChecked: Date?

    var id: String { sourceID.rawValue }
}
