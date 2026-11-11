import Foundation
import AVFoundation

// MARK: - 曲库索引（v2.2：按当前生效通道分流）
/// .webdav       File Station 递归扫描 + 本地解析元数据（自建索引，上传后重扫立即可见）
/// .audioStation SYNO.AudioStation.Song 直接给出完整标签、时长、封面，元数据更全
final class SynologyLibrary {

    private let client: SynologyClient
    private let fileManager = FileManager.default

    init(client: SynologyClient) { self.client = client }

    /// 入口：先解析通道（auto 会探测并降级），再按通道取索引
    func scan(root: String, maxDepth: Int = 4) async throws -> [Track] {
        let transport = await client.resolveTransport()
        switch transport {
        case .audioStation:
            return try await scanViaAudioStation()
        case .webdav, .unknown, .unavailable:
            return try await scanViaFileStation(root: root, maxDepth: maxDepth)
        }
    }

    /// Audio Station：一次分页拉取全曲库，标签/时长/封面直接可用
    private func scanViaAudioStation() async throws -> [Track] {
        let songs = try await client.listAudioStationSongs()
        return songs.map { song in
            let ref = TrackRef(sourceID: .synology, nativeID: song.id, preferredQuality: .flac)
            return Track(ref: ref, title: song.title, artist: song.artist,
                         album: song.album, duration: song.duration,
                         artworkURL: client.audioStationCoverURL(for: song.id),
                         lyrics: nil, localFileURL: nil, addedAt: Date())
        }
    }

    /// File Station：递归扫描音乐目录（TrackRef 只存引用，不存播放链接）
    private func scanViaFileStation(root: String, maxDepth: Int) async throws -> [Track] {
        var result: [Track] = []
        var queue: [(path: String, depth: Int)] = [(root, 0)]
        var visited = Set<String>()

        while let (current, depth) = queue.first {
            queue.removeFirst()
            guard depth <= maxDepth, !visited.contains(current) else { continue }
            visited.insert(current)

            let files: [SynologyFile]
            do { files = try await client.listMusicFiles(at: current) }
            catch { continue }   // 单个目录失败不影响整体，降级为跳过

            for file in files {
                if file.isDirectory {
                    queue.append((file.path, depth + 1))
                } else if file.isAudio {
                    result.append(makeTrack(from: file))
                }
            }
        }
        return result
    }

    /// 上传后只重扫目标目录（增量刷新，比全库扫描便宜）
    func refresh(folder: String) async throws -> [Track] {
        let files = try await client.rescan(folder: folder)
        return files.filter { $0.isAudio }.map { makeTrack(from: $0) }
    }

    private func makeTrack(from file: SynologyFile) -> Track {
        let name = (file.name as NSString).deletingPathExtension
        var title = name
        var artist = "未知艺术家"

        // 常见「歌手 - 歌名」命名约定
        let separators = [" - ", " – ", " — "]
        for sep in separators {
            if let range = name.range(of: sep) {
                artist = String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                title = String(name[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        let ref = TrackRef(sourceID: .synology, nativeID: file.path, preferredQuality: .flac)
        return Track(ref: ref, title: title, artist: artist,
                     album: nil, duration: 0, artworkURL: nil,
                     lyrics: nil, localFileURL: nil, addedAt: file.modified)
    }
}

// MARK: - 本地元数据解析（ID3 / Vorbis Comment）
/// 播放时按需解析，避免全库扫描时对每个文件发起网络请求。
final class LocalMetadataParser {

    /// 用 AVAsset 同步读取时长与内嵌元数据（不依赖 iOS 17 专属 async load API）
    static func metadata(for url: URL, headers: [String: String] = [:])
        -> (duration: TimeInterval, title: String?, artist: String?, artwork: Data?) {
        let options: [String: Any]? = headers.isEmpty
            ? nil
            : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: url, options: options)
        let seconds = CMTimeGetSeconds(asset.duration)
        var title: String?
        var artist: String?
        var artwork: Data?
        for item in asset.commonMetadata {
            guard let key = item.commonKey else { continue }
            switch key {
            case .commonKeyTitle:   title = item.stringValue
            case .commonKeyArtist:  artist = item.stringValue
            case .commonKeyArtwork: artwork = item.dataValue
            default: break
            }
        }
        return (seconds.isFinite ? seconds : 0, title, artist, artwork)
    }
}
