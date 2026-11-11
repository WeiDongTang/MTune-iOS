import Foundation

// MARK: - 曲目元数据（与「播放链接」彻底解耦）
struct Track: Codable, Hashable, Identifiable {
    var ref: TrackRef
    var title: String
    var artist: String
    var album: String?
    var duration: TimeInterval
    var artworkURL: URL?
    var lyrics: String?
    var localFileURL: URL?      // 已下载到本机或已归档到 NAS 后的可用播放地址
    var addedAt: Date

    var id: String { ref.id }
    var sourceID: SourceID { ref.sourceID }

    init(ref: TrackRef,
         title: String,
         artist: String = "未知艺术家",
         album: String? = nil,
         duration: TimeInterval = 0,
         artworkURL: URL? = nil,
         lyrics: String? = nil,
         localFileURL: URL? = nil,
         addedAt: Date = Date()) {
        self.ref = ref
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
        self.lyrics = lyrics
        self.localFileURL = localFileURL
        self.addedAt = addedAt
    }
}

// MARK: - 音质档位（来自音源脚本 MUSIC_QUALITY 声明，按 source 动态渲染）
enum MusicQuality: String, Codable, CaseIterable, Identifiable, Hashable {
    case k128       = "128k"
    case k320       = "320k"
    case flac       = "flac"
    case flac24bit  = "flac24bit"
    case hires      = "hires"
    case atmos      = "atmos"
    case atmosPlus  = "atmos_plus"
    case master     = "master"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .k128:      return "标准 128k"
        case .k320:      return "HQ 320k"
        case .flac:      return "FLAC 无损"
        case .flac24bit: return "FLAC 24bit"
        case .hires:     return "Hi-Res"
        case .atmos:     return "全景声"
        case .atmosPlus: return "全景声 Plus"
        case .master:    return "Master 母带"
        }
    }

    /// 4 分钟曲目的预估体积（MB），仅用于 UI 展示
    var approxMB: Double {
        switch self {
        case .k128:      return 3.8
        case .k320:      return 9.6
        case .flac:       return 28.0
        case .flac24bit: return 56.0
        case .hires:      return 92.0
        case .atmos:      return 68.0
        case .atmosPlus:  return 84.0
        case .master:     return 160.0
        }
    }

    /// 各源可用档位（自研 JSC 运行时不受洛雪移动端 4 档白名单限制）
    static func supported(for source: SourceID) -> [MusicQuality] {
        switch source {
        case .synology, .local:
            return [.flac]
        case .kugou:
            return [.k128, .k320, .flac, .flac24bit, .hires, .atmos, .master]
        case .netease:
            return [.k128, .k320, .flac, .flac24bit, .hires, .atmos, .master]
        case .qq:
            return [.k128, .k320, .flac, .flac24bit, .hires, .atmos, .atmosPlus, .master]
        case .kuwo, .migu:
            return [.k128, .k320, .flac, .flac24bit, .hires]
        }
    }
}
