import Foundation
import AVFoundation

// MARK: - 自建索引（主链路）
/// 不依赖 Audio Station 的私有 Web API：按目录扫描文件 + 本地解析元数据。
/// 这样上传后重扫目标目录即可「立即可见」，绕开 Audio Station 需手动重建索引的坑。
final class SynologyLibrary {

    private let client: SynologyClient
    private let fileManager = FileManager.default

    init(client: SynologyClient) { self.client = client }

    /// 递归扫描音乐目录，产出 Track（TrackRef 只存引用，不存播放链接）
    func scan(root: String, maxDepth: Int = 4) async throws -> [Track] {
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
