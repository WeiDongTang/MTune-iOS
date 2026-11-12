import Foundation
import UIKit

/// 播放页 / 锁屏 / mini 条用的 NAS 封面。
///
/// v3.3.3 的曲库列表封面走 `coverRequest(for:)` 自取（带 `_sid` / Cookie / authx），
/// 但通用 `CoverImage` / `MPMediaItemArtwork` / 封面取色都是裸 URL 加载，带不了鉴权头。
/// 这里把带鉴权的封面下成 JPEG 落到 Caches 目录，对外只给 `file://` URL，
/// 于是播放页、mini 条、锁屏、取色链路全部零改动自动生效，也不用改 `Song` 模型。
final class NASArtworkStore {
    static let shared = NASArtworkStore()

    private let memory = NSCache<NSString, NSURL>()
    private let directory: URL = {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = root.appendingPathComponent("MTuneNASArtwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private init() {}

    /// 返回本地封面 URL；未配置 / 鉴权失败 / 无封面时返回 nil，绝不影响播放。
    func localURL(for item: NASItem) async -> URL? {
        let key = "nas-art:" + item.key
        if let cached = memory.object(forKey: key as NSString) {
            return cached as URL
        }
        let file = directory.appendingPathComponent(Self.fileName(for: item.key), isDirectory: false)
        if FileManager.default.fileExists(atPath: file.path) {
            memory.setObject(file as NSURL, forKey: key as NSString)
            return file
        }
        guard let data = await Self.fetchImageData(for: item),
              let image = UIImage(data: data),
              image.size.width >= 32, image.size.height >= 32,
              let jpeg = image.jpegData(compressionQuality: 0.9) else { return nil }
        try? jpeg.write(to: file, options: .atomic)
        memory.setObject(file as NSURL, forKey: key as NSString)
        return file
    }

    /// FNV-1a：稳定、无依赖、避免把 NAS 路径里的 `/` 当文件名。
    private static func fileName(for key: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return "nas_" + String(hash, radix: 16) + ".jpg"
    }

    /// ① 服务端封面接口；② 同目录封面 sidecar（primuse 标准命名）。
    private static func fetchImageData(for item: NASItem) async -> Data? {
        if let request = await NASService.shared.coverRequest(for: item),
           let data = await validatedImageData(for: request) { return data }

        switch item.kind {
        case .audioStation, .file:
            break
        default:
            return nil
        }
        guard let path = item.path, !path.isEmpty else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        guard let files = try? await NASService.shared.listFiles(in: folder),
              let cover = NASLyricNormalizer.pickCover(
                  baseName: NASLyricNormalizer.baseName(for: path), files: files
              ),
              let data = try? await NASService.shared.downloadFile(at: cover.path),
              UIImage(data: data) != nil else { return nil }
        return data
    }

    /// 二进制端点在会话失效 / 路径错误时会回 `HTTP 200 + JSON` 错误体，不能当图片。
    private static func validatedImageData(for request: URLRequest) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return nil }
        let head = String(data: Data(data.prefix(256)), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.hasPrefix("{") { return nil }
        return UIImage(data: data) != nil ? data : nil
    }
}

/// NAS 曲目的歌词：**本地优先 → 在线兜底**。
///
/// 对照 primuse：群晖 Audio Station 没有歌词 CGI，靠 `SYNO.FileStation.Download`
/// 读同目录 sidecar；飞牛有原生 `/lyric/list`；OpenSubsonic 有 `getLyricsBySongId`。
/// 三条服务端/本地链路都拿不到时，才按「歌名+艺人」走在线歌词。
final class NASLyricsProvider {
    static let shared = NASLyricsProvider()

    private init() {}

    func lyrics(for item: NASItem) async -> String? {
        if let local = await localLyrics(for: item), !local.isEmpty { return local }
        return await NASOnlineLyricFallback.search(
            name: item.title,
            artist: item.artist,
            duration: item.duration
        )
    }

    private func localLyrics(for item: NASItem) async -> String? {
        switch item.kind {
        case .audioStation, .file:
            return await sidecarLyrics(for: item)
        case .feiniu:
            return await NASService.shared.feiniuLyrics(for: item)
        case .subsonic:
            return await NASService.shared.subsonicLyrics(for: item)
        }
    }

    /// 群晖：列歌曲所在目录 → 找同名 .lrc/.ttml/.vtt → 下载全文 → 解码 + 归一化。
    private func sidecarLyrics(for item: NASItem) async -> String? {
        guard let path = item.path, !path.isEmpty else { return nil }
        let folder = (path as NSString).deletingLastPathComponent
        guard let files = try? await NASService.shared.listFiles(in: folder),
              let hit = NASLyricNormalizer.pickLyric(
                  baseName: NASLyricNormalizer.baseName(for: path), files: files
              ),
              let data = try? await NASService.shared.downloadFile(at: hit.path),
              let raw = NASLyricNormalizer.decode(data), !raw.isEmpty else { return nil }
        let lrc = NASLyricNormalizer.toLRC(raw, fileName: hit.name)
        // 纯文本无时间轴时 LyricParser 会得到空数组，继续走在线兜底，不做假时间轴。
        return NASLyricNormalizer.hasLRCTimeTag(lrc) ? lrc : nil
    }
}
