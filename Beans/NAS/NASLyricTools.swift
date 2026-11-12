import Foundation
import CoreFoundation

/// NAS 同目录下的一个文件条目（用于找 sidecar 歌词 / 目录封面）。
/// v3.3.5：primuse 的 SynologyScanner 也是靠列同目录文件来认 sidecar，
/// 这里只保留播放页需要的 name / path / isdir 三要素。
struct NASFileRef {
    let name: String
    let path: String
    let isDirectory: Bool
}

/// 本地歌词文件的解码与格式归一化。
/// primuse 的 `SynologyScanner` 支持 .lrc/.ttml/.vtt、语言标签、CUE 分轨与内嵌歌词；
/// 本版按用户选择的「标准 sidecar」力度实现：同名 .lrc/.ttml/.vtt + 常见目录封面，
/// 把非 LRC 时间轴统一转成 LyricParser 认识的 `[mm:ss.xx]` 行。
enum NASLyricNormalizer {

    /// 歌词扩展名优先级（primuse readableLyricsExtensions 的常用子集）。
    static let lyricExtensions = ["lrc", "ttml", "vtt"]
    /// 常见目录封面文件名（小写，不含扩展名）。
    static let folderCoverNames = ["cover", "folder", "front", "album", "albumart", "artwork"]
    static let coverExtensions = ["jpg", "jpeg", "png", "webp", "gif"]

    static func baseName(for path: String) -> String {
        let file = (path as NSString).lastPathComponent
        return (file as NSString).deletingPathExtension
    }

    /// 同名 sidecar 歌词；再兼容 `<曲名>.<语言>.<ext>` 这类带语言标签的命名。
    static func pickLyric(baseName: String, files: [NASFileRef]) -> NASFileRef? {
        let target = baseName.lowercased()
        for ext in lyricExtensions {
            let wanted = "\(target).\(ext)"
            if let hit = files.first(where: { !$0.isDirectory && $0.name.lowercased() == wanted }) {
                return hit
            }
        }
        for ext in lyricExtensions {
            if let hit = files.first(where: {
                !$0.isDirectory
                    && $0.name.lowercased().hasPrefix(target + ".")
                    && $0.name.lowercased().hasSuffix("." + ext)
            }) { return hit }
        }
        return nil
    }

    /// 同目录封面：与歌曲同名图 → `歌名-cover.jpg` → 目录封面 `cover.jpg`/`folder.jpg`…
    static func pickCover(baseName: String, files: [NASFileRef]) -> NASFileRef? {
        let target = baseName.lowercased()
        for ext in coverExtensions {
            for wanted in ["\(target).\(ext)", "\(target)-cover.\(ext)"] {
                if let hit = files.first(where: { !$0.isDirectory && $0.name.lowercased() == wanted }) {
                    return hit
                }
            }
        }
        for name in folderCoverNames {
            for ext in coverExtensions {
                let wanted = "\(name).\(ext)"
                if let hit = files.first(where: { !$0.isDirectory && $0.name.lowercased() == wanted }) {
                    return hit
                }
            }
        }
        return nil
    }

    /// LRC 文件常见 UTF-8 / UTF-16 / GB18030（中文 Windows 生成的 .lrc 很多是 GBK）。
    static func decode(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8), !text.isEmpty { return text }
        if let text = String(data: data, encoding: .utf16), !text.isEmpty { return text }
        if let text = String(data: data, encoding: .utf16BigEndian), !text.isEmpty { return text }
        let gb = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let text = String(data: data, encoding: String.Encoding(rawValue: gb)), !text.isEmpty {
            return text
        }
        return String(data: data, encoding: .isoLatin1)
    }

    static func hasLRCTimeTag(_ raw: String) -> Bool {
        raw.range(of: #"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]"#, options: .regularExpression) != nil
    }

    /// 把 VTT / TTML 时间轴转成 LRC；已是 LRC 或无法识别时原样返回。
    static func toLRC(_ raw: String, fileName: String) -> String {
        if hasLRCTimeTag(raw) { return raw }
        switch (fileName as NSString).pathExtension.lowercased() {
        case "vtt":
            return vttToLRC(raw)
        case "ttml", "xml":
            return ttmlToLRC(raw)
        default:
            return raw
        }
    }

    static func lrcTime(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        let rest = total - Double(minutes * 60)
        return String(format: "%02d:%05.2f", minutes, rest)
    }

    // MARK: - VTT

    private static func vttToLRC(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        var out: [String] = []
        var i = 0
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if let start = vttSeconds(line) {
                var text = ""
                var j = i + 1
                while j < lines.count {
                    let next = lines[j].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty || next == "WEBVTT" || vttSeconds(next) != nil { break }
                    text += (text.isEmpty ? "" : " ") + stripTags(next)
                    j += 1
                }
                if !text.isEmpty { out.append("[\(lrcTime(start))]\(text)") }
                i = j
            } else {
                i += 1
            }
        }
        return out.isEmpty ? raw : out.joined(separator: "\n")
    }

    private static func vttSeconds(_ line: String) -> Double? {
        guard let arrow = line.range(of: "-->") else { return nil }
        let stamp = String(line[line.startIndex..<arrow.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        return clockSeconds(stamp)
    }

    /// 接受 `HH:MM:SS.mmm`、`MM:SS.mmm` 与 TTML 的 `12.34s`（尽力解析，不猜内容）。
    private static func clockSeconds(_ stamp: String) -> Double? {
        let raw = stamp.trimmingCharacters(in: .whitespaces)
        if raw.hasSuffix("s"), let value = Double(raw.dropLast()) { return value }
        let parts = raw.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return nil }
        if parts.count >= 3 {
            let h = Double(parts[0]) ?? 0
            let m = Double(parts[1]) ?? 0
            let s = Double(parts[2]) ?? 0
            return h * 3600 + m * 60 + s
        }
        let m = Double(parts[0]) ?? 0
        let s = Double(parts[1]) ?? 0
        return m * 60 + s
    }

    // MARK: - TTML

    private static func ttmlToLRC(_ raw: String) -> String {
        let pattern = #"<p[^>]*\bbegin\s*=\s*"([^"]+)"[^>]*>(.*?)</p>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return raw }
        var out: [String] = []
        let range = NSRange(raw.startIndex..., in: raw)
        regex.enumerateMatches(in: raw, options: [], range: range) { match, _, _ in
            guard let match,
                  let timeRange = Range(match.range(at: 1), in: raw),
                  let contentRange = Range(match.range(at: 2), in: raw) else { return }
            let text = stripTags(String(raw[contentRange]))
            guard !text.isEmpty, let time = clockSeconds(String(raw[timeRange])) else { return }
            out.append("[\(lrcTime(time))]\(text)")
        }
        return out.isEmpty ? raw : out.joined(separator: "\n")
    }

    private static func stripTags(_ value: String) -> String {
        value.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// 本地歌词缺失时的在线兜底：先网易云按「歌名+艺人」搜到 id 再取 LRC，
/// 仍失败再用酷狗按名称搜（接口形状与 KugouMusicAPI.lyricPayload 一致）。
/// 只在「本地优先」策略的最后一层调用，不会替代 NAS 里的同名 .lrc。
enum NASOnlineLyricFallback {

    static func search(name: String, artist: String, duration: TimeInterval) async -> String? {
        let cleanedArtist = (artist.isEmpty || artist == "未知艺术家") ? "" : artist
        let keyword = [name, cleanedArtist].filter { !$0.isEmpty }.joined(separator: " ")
        guard !keyword.isEmpty else { return nil }
        if let lrc = await netease(keyword: keyword), !lrc.isEmpty { return lrc }
        return await kugou(keyword: keyword, duration: duration)
    }

    private static func netease(keyword: String) async -> String? {
        guard let songs = try? await NetEaseAPI.shared.search(keyword: keyword, limit: 5),
              let first = songs.first,
              let lrc = try? await NetEaseAPI.shared.lyric(id: first.id),
              !lrc.isEmpty else { return nil }
        return lrc
    }

    private static func kugou(keyword: String, duration: TimeInterval) async -> String? {
        var search = URLComponents(string: "https://lyrics.kugou.com/search")!
        search.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword),
            URLQueryItem(name: "timelength", value: "\(Int(max(0, duration) * 1000))"),
            URLQueryItem(name: "lrctxt", value: "1")
        ]
        guard let searchURL = search.url,
              let (data, _) = try? await URLSession.shared.data(from: searchURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["candidates"] as? [[String: Any]])?.first,
              let id = first["id"], let accessKey = first["accesskey"] else { return nil }
        var download = URLComponents(string: "https://lyrics.kugou.com/download")!
        download.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: "\(id)"),
            URLQueryItem(name: "accesskey", value: "\(accessKey)"),
            URLQueryItem(name: "fmt", value: "lrc"),
            URLQueryItem(name: "charset", value: "utf8")
        ]
        guard let downloadURL = download.url,
              let (payload, _) = try? await URLSession.shared.data(from: downloadURL),
              let response = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let content = response["content"] as? String,
              let decoded = Data(base64Encoded: content.replacingOccurrences(of: "\n", with: "")),
              let lrc = String(data: decoded, encoding: .utf8), !lrc.isEmpty else { return nil }
        return lrc
    }
}
