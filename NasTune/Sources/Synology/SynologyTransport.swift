import Foundation

// MARK: - 群晖连接通道（v2.2 新增）
/// 三种可切换通道，解决「群晖播放是否必须走 WebDAV」：
///  .auto          先探测 Audio Station，可用则走它（元数据/封面/歌词更全），失败自动降级 WebDAV
///  .webdav        WebDAV 播放流 + File Station 自建索引（稳定、Range 原生、上传后立即可见）
///  .audioStation  整条链路走 SYNO.AudioStation.*（Song/Stream/Cover/Lyrics），无需开启 WebDAV
enum SynologyTransportMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case webdav
    case audioStation

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto:          return "自动（优先 Audio Station）"
        case .webdav:        return "WebDAV + File Station"
        case .audioStation:  return "Audio Station"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto:          return "自动"
        case .webdav:        return "WebDAV"
        case .audioStation:  return "Audio Station"
        }
    }

    var detail: String {
        switch self {
        case .auto:
            return "先尝试 Audio Station，探测失败自动降级 WebDAV；连接最省心。"
        case .webdav:
            return "播放走 WebDAV（原生 Range），索引走 File Station 自建。不依赖 Audio Station 套件；新增文件上传后立即可见。"
        case .audioStation:
            return "列库/播放/封面/歌词全部走 SYNO.AudioStation.*。需安装并启用 Audio Station 套件；属非官方接口，DSM 升级后可能变化，且新增文件需手动重建索引。"
        }
    }
}

/// auto 模式解析后「实际生效」的通道，供设置页展示
enum ActiveSynologyTransport: String {
    case unknown       = "未探测"
    case webdav        = "WebDAV + File Station"
    case audioStation  = "Audio Station"
    case unavailable   = "不可用"
}

// MARK: - Audio Station 曲目（SYNO.AudioStation.Song list 的解析结果）
struct AudioStationSong: Codable, Hashable, Identifiable {
    var id: String
    var path: String
    var title: String
    var artist: String
    var album: String?
    var duration: TimeInterval
    var trackNumber: Int?
    var year: Int?

    /// 从 Song list 的单个 JSON 对象解析；字段缺失一律给安全默认值
    static func parse(_ item: [String: Any]) -> AudioStationSong? {
        guard let id = item["id"] as? String else { return nil }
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
        let albumName = tag["album"] as? String
        let duration: TimeInterval
        if let d = audio["duration"] as? Double {
            duration = d
        } else if let i = audio["duration"] as? Int {
            duration = TimeInterval(i)
        } else {
            duration = 0
        }
        let trackNum = tag["track"] as? Int
        let year = tag["year"] as? Int

        return AudioStationSong(id: id, path: path, title: title, artist: artist,
                                album: (albumName?.isEmpty ?? true) ? nil : albumName,
                                duration: duration, trackNumber: trackNum, year: year)
    }
}
