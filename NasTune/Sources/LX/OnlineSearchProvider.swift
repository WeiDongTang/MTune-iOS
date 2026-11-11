#if !NASTUNE_APPSTORE

import Foundation

// MARK: - 在线搜索 Provider（v2.3 新增）
/// 重要事实（避免误解）：LX Music 官方自定义源协议中，第三方音源的 actions
/// **固定为 ['musicUrl']**，也就是「音源脚本只负责把歌曲 ID 换成播放链接」，
/// 并不提供搜索、歌单、封面或歌词。搜索/榜单是 LX Music App 内置、走各平台
/// 自有 API 的能力，与自定义源脚本是两条独立链路。
/// 实测用户提供的 source.shiqianjiang.cn/api 也只有 /music/url 与 /script，
/// /search、/music/search、/song/info、/lyric 全部 404。
///
/// 因此这里由 App 侧另接一个**可配置的公开音乐搜索接口**提供曲库元数据，
/// 播放时再复用用户导入的音源脚本换取链接（已在真机上用卡密实测可换到真实地址）。
/// 默认使用 GD 音乐台（当前仅 netease 可用），可在「设置 → 在线搜索」改地址或关闭。
/// 本文件仅 Sideload 变体编译；App Store 变体由 NASTUNE_APPSTORE 整块移除。
final class OnlineSearchProvider: TrackMetadataSource {
    let sourceID: SourceID
    private let client = OnlineSearchClient.shared

    init(sourceID: SourceID) { self.sourceID = sourceID }

    func search(query: String) async throws -> [Track] {
        try await client.search(query: query, source: sourceID)
    }

    func enrich(_ track: Track) async throws -> Track { track }
}

// MARK: - 搜索接口客户端（每次请求读取最新设置，改地址/开关即时生效）
final class OnlineSearchClient {

    static let shared = OnlineSearchClient()

    private enum Key {
        static let enabled = "nt.search.online.enabled"
        static let base = "nt.search.online.base"
        static let defaultValue = "https://music-api.gdstudio.xyz/api.php"
    }

    /// 工程内部 SourceID → 搜索接口 source 参数
    private let sourceParams: [SourceID: String] = [
        .netease: "netease", .qq: "tencent", .kugou: "kugou",
        .kuwo: "kuwo", .migu: "migu"
    ]

    private var isEnabled: Bool {
        UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true
    }

    private var baseURLString: String {
        let s = UserDefaults.standard.string(forKey: Key.base) ?? ""
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Key.defaultValue : trimmed
    }

    /// 默认接口实测只支持 netease，其余平台直接跳过以免发出必然 400 的请求；
    /// 用户换成支持多平台的服务后（地址不含 gdstudio），五个平台都会查询。
    private var supportsAllPlatforms: Bool {
        !baseURLString.contains("music-api.gdstudio.xyz")
    }

    func search(query: String, source: SourceID) async throws -> [Track] {
        guard isEnabled, let param = sourceParams[source] else { return [] }
        if !supportsAllPlatforms && source != .netease { return [] }

        guard var comps = URLComponents(string: baseURLString) else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "types", value: "search"),
            URLQueryItem(name: "source", value: param),
            URLQueryItem(name: "name", value: query),
            URLQueryItem(name: "count", value: "20"),
            URLQueryItem(name: "pages", value: "1")
        ]
        guard let url = comps.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("NasTune/0.2", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }

        return items.compactMap { item -> Track? in
            guard let id = Self.parseID(item["id"]),
                  let title = item["name"] as? String, !title.isEmpty else { return nil }
            let artists = item["artist"] as? [String] ?? []
            let artist = artists.joined(separator: " / ")
            let ref = TrackRef(sourceID: source, nativeID: id)
            return Track(ref: ref,
                         title: title,
                         artist: artist.isEmpty ? "未知艺术家" : artist,
                         album: item["album"] as? String,
                         artworkURL: Self.artwork(item: item, source: source))
        }
    }

    /// v2.4 兜底：音源脚本换回的是带时间戳签名的直链，几分钟后就会过期
    /// （实测过期后返回 403 + 一段 146B 的 HTML，而不是音频）。
    /// 这里复用同一搜索服务的 `types=url` 端点换一条实时签名的 https 直链，
    /// 实测 br=128/320 返回 ID3 音频、br=999 返回 fLaC 音频，可直接播放与下载。
    /// 该能力依赖「设置 → 在线搜索」；关闭时返回 nil，不影响主链路。
    func fallbackURL(songId: String, quality: MusicQuality) async -> URL? {
        guard isEnabled, let param = sourceParams[.netease] else { return nil }
        guard var comps = URLComponents(string: baseURLString) else { return nil }
        let br: String
        switch quality {
        case .k128: br = "128"
        case .k320: br = "320"
        default:    br = "999"      // 无损 / 高解析档统一取 FLAC
        }
        comps.queryItems = [
            URLQueryItem(name: "types", value: "url"),
            URLQueryItem(name: "source", value: param),
            URLQueryItem(name: "id", value: songId),
            URLQueryItem(name: "br", value: br)
        ]
        guard let url = comps.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("NasTune/0.2", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let link = obj["url"] as? String,
                  let result = URL(string: link),
                  result.scheme == "https", result.host != nil else { return nil }
            return result
        } catch {
            return nil
        }
    }

    private static func parseID(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let n = raw as? Int { return String(n) }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func artwork(item: [String: Any], source: SourceID) -> URL? {
        guard source == .netease,
              let pic = item["pic_id"] as? String, !pic.isEmpty else { return nil }
        return URL(string: "https://p1.music.126.net/\(pic)/\(pic).jpg")
    }
}

#endif
