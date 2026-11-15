import Foundation
import AVFoundation

// MARK: - 已下载歌曲的歌词侧车

/// v3.3.11：已下载歌曲走 `file://` 离线播放，在线歌词链路按「假 ID」查必然为空，
/// 且 v3.3.9 的下载流程只落了封面侧车、没落歌词。这里在下载目录放一份同名
/// 歌词侧车 `<音频同名>.mtunelyric.json`，保存完整结构（LRC + 翻译 + 逐字），
/// 播放时优先读本地，断网也有歌词；无侧车时依次尝试音频内嵌歌词、在线匹配。
///
/// 与 LyricsCache（UserDefaults，14 天过期）分开：侧车随文件长期存在，
/// 删除歌曲时一并清理，不会被缓存淘汰。
struct DownloadedLyricPayload: Codable {
    let lyric: String
    let translation: String?
    let wordTiming: String?
    /// LyricWordFormat.rawValue，旧侧车无此字段时为 nil。
    let wordFormat: String?
    let savedAt: Date
    /// "download" / "embedded" / "online"，便于排查与「重新匹配」区分来源。
    let sourceTag: String

    init(lyric: String,
         translation: String? = nil,
         wordTiming: String? = nil,
         wordFormat: LyricWordFormat? = nil,
         sourceTag: String = "download",
         savedAt: Date = Date()) {
        self.lyric = lyric
        self.translation = translation
        self.wordTiming = wordTiming
        self.wordFormat = wordFormat?.rawValue
        self.savedAt = savedAt
        self.sourceTag = sourceTag
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lyric = try c.decode(String.self, forKey: .lyric)
        translation = try c.decodeIfPresent(String.self, forKey: .translation)
        wordTiming = try c.decodeIfPresent(String.self, forKey: .wordTiming)
        wordFormat = try c.decodeIfPresent(String.self, forKey: .wordFormat)
        sourceTag = try c.decodeIfPresent(String.self, forKey: .sourceTag) ?? "download"
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date.distantPast
    }

    var parsedWordFormat: LyricWordFormat? {
        wordFormat.flatMap(LyricWordFormat.init(rawValue:))
    }

    var parsedLines: [LyricLine] {
        LyricParser.parse(lyric, translationRaw: translation,
                          wordRaw: wordTiming, wordFormat: parsedWordFormat)
    }
}

/// 非 @MainActor：播放页 Task、mini 条 Task、下载流程、下载管理页都能直接调用。
/// 文件写入用 `.atomic`，并发集合用独立锁保护，避免下载与播放同时补写同一首歌。
final class DownloadedLyricStore {
    static let shared = DownloadedLyricStore()

    private static let suffix = ".mtunelyric.json"
    private let stateLock = NSLock()
    private var inFlight: Set<String> = []
    private var failedAttempts: Set<String> = []

    private init() {}

    // MARK: 路径与读写

    static func sidecarURL(for audioFileName: String) -> URL {
        let stem = (audioFileName as NSString).deletingPathExtension
        return DownloadedTrack.downloadsDirectory
            .appendingPathComponent(stem + suffix, isDirectory: false)
    }

    func hasSidecar(for audioFileName: String) -> Bool {
        FileManager.default.fileExists(atPath: Self.sidecarURL(for: audioFileName).path)
    }

    func read(for audioFileName: String) -> DownloadedLyricPayload? {
        let url = Self.sidecarURL(for: audioFileName)
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(DownloadedLyricPayload.self, from: data),
              !payload.lyric.isEmpty else { return nil }
        return payload
    }

    @discardableResult
    func write(_ payload: DownloadedLyricPayload, for audioFileName: String) -> Bool {
        guard !payload.parsedLines.isEmpty else { return false }
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: Self.sidecarURL(for: audioFileName), options: .atomic)
            stateLock.lock()
            failedAttempts.remove(audioFileName)
            stateLock.unlock()
            return true
        } catch {
            return false
        }
    }

    func remove(for audioFileName: String) {
        try? FileManager.default.removeItem(at: Self.sidecarURL(for: audioFileName))
        stateLock.lock()
        failedAttempts.remove(audioFileName)
        stateLock.unlock()
    }

    // MARK: 下载成功时落侧车

    /// 由 DownloadManager 在音频下载成功后异步调用；失败完全静默，绝不阻塞批量队列下一首。
    func attach(for fileName: String, song: Song) async {
        guard !hasSidecar(for: fileName) else { return }
        guard let payload = await fetch(for: song) else { return }
        write(payload, for: fileName)
    }

    /// 按原始在线歌曲的真实平台标识抓完整歌词；优先命中 LyricsCache，避免重复请求。
    /// 分派口径与 PlayerView.loadLyrics() 保持一致。
    func fetch(for song: Song, skipCache: Bool = false) async -> DownloadedLyricPayload? {
        let cacheKey = Self.cacheKey(for: song)
        // 手动「重新匹配歌词」时跳过缓存，确保真的重新联网，能纠正错配。
        if !skipCache, let cached = LyricsCache.shared.value(for: cacheKey), !cached.lyric.isEmpty {
            let payload = DownloadedLyricPayload(
                lyric: cached.lyric, translation: cached.translation,
                wordTiming: cached.wordTiming, wordFormat: cached.wordFormat,
                sourceTag: "download")
            if !payload.parsedLines.isEmpty { return payload }
        }

        var lrc: String?
        var translation: String?
        var wordTiming: String?
        var wordFormat: LyricWordFormat?

        switch song.source {
        case .kugou:
            guard let hash = song.kugouHash else { return nil }
            let payload = await KugouMusicAPI.shared.lyricPayload(
                hash: hash, duration: song.duration,
                keyword: "\(song.name) \(song.artists)")
            lrc = payload.lrc
            wordTiming = payload.krc
            wordFormat = payload.krc?.isEmpty == false ? .kugouKRC : nil
        case .qq:
            guard let mid = song.qqMid,
                  let payload = try? await QQMusicAPI.shared.lyricPayload(songmid: mid) else { return nil }
            lrc = payload.lrc
            wordTiming = payload.qrc
            wordFormat = payload.qrc?.isEmpty == false ? .qqQRC : nil
        case .kuwo, .migu:
            guard let raw = try? await AdditionalCatalogSearchAPI.lyric(for: song) else { return nil }
            lrc = raw
        case .qishui:
            // 与 PlayerView.loadLyrics() 的汽水分支保持同一写法：Swift 5 的
            // `try?` 会把 String? 扁平化，raw 是非可选值，不能再 `if let raw`。
            guard let raw = try? await QishuiAPI.shared.lyric(for: song), !raw.isEmpty else { return nil }
            lrc = raw
            // 汽水可能返回 KRC 逐字文本，沿用播放页的判定口径。
            if raw.range(of: #"(?m)^\[\d+,\d+\].*<\d+,\d+"#, options: .regularExpression) != nil {
                wordTiming = raw
                wordFormat = .kugouKRC
            }
        case .bilibili:
            guard let raw = try? await BilibiliAPI.shared.lyric(for: song) else { return nil }
            lrc = raw
        case .netease:
            guard let result = try? await NetEaseAPI.shared.lyricWithTranslation(id: song.id) else { return nil }
            lrc = result.lrc
            translation = result.tlyric
            wordTiming = result.yrc
            wordFormat = result.yrc?.isEmpty == false ? .neteaseYRC : nil
        }

        guard let raw = lrc, !raw.isEmpty else { return nil }
        let payload = DownloadedLyricPayload(
            lyric: raw, translation: translation,
            wordTiming: wordTiming, wordFormat: wordFormat,
            sourceTag: "download")
        guard !payload.parsedLines.isEmpty else { return nil }
        LyricsCache.shared.save(lyric: raw, translation: translation,
                                wordTiming: wordTiming, wordFormat: wordFormat,
                                for: cacheKey)
        return payload
    }

    static func cacheKey(for song: Song) -> String {
        switch song.source {
        case .kugou: return "kugou:\(song.kugouHash ?? song.identityKey)"
        case .qq: return "qq:\(song.qqMid ?? song.identityKey)"
        case .kuwo, .migu: return "\(song.source.rawValue):\(song.id)"
        case .qishui: return "qishui:\(song.qishuiID ?? song.identityKey)"
        case .bilibili: return "bilibili:\(song.bilibiliID ?? song.identityKey)"
        case .netease: return "netease:\(song.id)"
        }
    }

    // MARK: 历史歌曲自动补 / 手动重新匹配

    /// 有原始 Song（新下载登记过）就用真实平台 ID 精确抓；旧 index 没有则按
    /// 「歌名 + 艺人」在线模糊匹配。成功写侧车，之后离线也能显示。
    /// - force: 「重新匹配歌词」时强制覆盖已有侧车。
    @discardableResult
    func backfill(forAudio fileName: String,
                  name: String,
                  artist: String,
                  duration: TimeInterval,
                  force: Bool = false) async -> Bool {
        if !force, hasSidecar(for: fileName) { return true }
        let key = "\(fileName)#\(force ? "force" : "auto")"
        stateLock.lock()
        if inFlight.contains(key) {
            stateLock.unlock()
            return false
        }
        if !force, failedAttempts.contains(fileName) {
            stateLock.unlock()
            return false
        }
        inFlight.insert(key)
        stateLock.unlock()
        defer {
            stateLock.lock()
            inFlight.remove(key)
            stateLock.unlock()
        }

        var payload: DownloadedLyricPayload?
        // ① 新下载登记过原始 Song：按真实平台 ID 精确抓，最准。
        if let origin = originSong(forAudio: fileName) {
            payload = await fetch(for: origin, skipCache: force)
        }
        // ② 音频内嵌歌词：纯离线，不发起网络请求。force（手动重新匹配）时跳过，
        //    避免用户想换在线歌词又被旧内嵌内容盖回去。
        if payload == nil, !force {
            let audioURL = DownloadedTrack.downloadsDirectory
                .appendingPathComponent(fileName, isDirectory: false)
            if let embedded = await Self.embeddedLyrics(from: audioURL), !embedded.isEmpty {
                let candidate = DownloadedLyricPayload(lyric: embedded, sourceTag: "embedded")
                if !candidate.parsedLines.isEmpty { payload = candidate }
            }
        }
        // ③ 在线按「歌名 + 艺人」模糊匹配，供旧记录纠正错配。
        if payload == nil,
           let raw = await NASOnlineLyricFallback.search(
               name: name, artist: artist, duration: duration),
           !raw.isEmpty {
            let candidate = DownloadedLyricPayload(lyric: raw, sourceTag: "online")
            if !candidate.parsedLines.isEmpty { payload = candidate }
        }
        guard let payload else {
            markFailed(fileName)
            return false
        }
        return write(payload, for: fileName)
    }

    private func markFailed(_ fileName: String) {
        stateLock.lock()
        failedAttempts.insert(fileName)
        stateLock.unlock()
    }

    /// 直接读 index.json，避免依赖 @MainActor 的 DownloadLibraryStore 单例。
    private func originSong(forAudio fileName: String) -> Song? {
        let indexURL = DownloadedTrack.downloadsDirectory
            .appendingPathComponent("index.json", isDirectory: false)
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([DownloadedTrack].self, from: data),
              let track = list.first(where: { $0.fileName == fileName }),
              let raw = track.originSongData else { return nil }
        return try? JSONDecoder().decode(Song.self, from: raw)
    }

    // MARK: 音频内嵌歌词（纯离线兜底）

    /// 读 ID3 USLT / SYLT、iTunes ©lyr 等内嵌歌词。含 LRC 时间轴直接返回；
    /// 纯文本无时间轴时合成单行，至少让播放页显示全文，不伪造逐行时间轴。
    static func embeddedLyrics(from fileURL: URL) async -> String? {
        let asset = AVURLAsset(url: fileURL)
        // 与 PlayerManager.loadLocalPlayback 的 asset.load(.duration) 同一套
        // AVAsyncProperty API；显式标注类型，避免类型推断歧义。
        guard let items: [AVMetadataItem] = try? await asset.load(.metadata) else { return nil }
        // 直接比对 identifier.rawValue，避开不同 SDK 下常量命名 / 构造器差异。
        // USLT = ID3 非同步歌词，©lyr = iTunes/MP4 歌词，SYLT = ID3 同步歌词。
        let preferred = ["id3/USLT", "itsk/©lyr", "id3/SYLT"]
        for key in preferred {
            guard let raw = items.first(where: { $0.identifier?.rawValue == key })?
                .stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !raw.isEmpty else { continue }
            if NASLyricNormalizer.hasLRCTimeTag(raw) { return raw }
            let flat = raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return flat.isEmpty ? nil : "[00:00.00]" + flat
        }
        return nil
    }
}
