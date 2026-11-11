import Foundation

// MARK: - 下载后补写元数据
/// 第三方音源下载下来的是「裸音频流」，通常没有 ID3 / 封面 / 歌词。
/// 这里做两件事：
///  ① MP3 写入 ID3v2.3 标签（标题/艺人/专辑/封面），中文用 UTF-16 + BOM；
///  ② 所有格式都写一份 .ntmeta.json 旁文件与 .lrc 歌词，
///     供 App 的 File Station 自建索引读取（不依赖 Audio Station 重建索引）。
/// 不引入第三方库，保证零依赖可编译。
enum MetadataWriter {

    struct Sidecar: Codable {
        var title: String
        var artist: String
        var album: String?
        var sourceID: String
        var nativeID: String
        var quality: String
        var downloadedAt: Date
    }

    enum WriteError: LocalizedError {
        case unreadable
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .unreadable:   return "下载文件无法读取"
            case .writeFailed:  return "元数据写入失败"
            }
        }
    }

    static func write(track: Track, quality: MusicQuality, to fileURL: URL, artwork: Data?) throws {
        // ① 旁文件（App 自建索引的主数据源）
        let sidecar = Sidecar(title: track.title,
                              artist: track.artist,
                              album: track.album,
                              sourceID: track.sourceID.rawValue,
                              nativeID: track.ref.nativeID,
                              quality: quality.rawValue,
                              downloadedAt: Date())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let sidecarURL = fileURL.deletingPathExtension().appendingPathExtension("ntmeta.json")
        try encoder.encode(sidecar).write(to: sidecarURL, options: .atomic)

        if let lyrics = track.lyrics, !lyrics.isEmpty {
            let lrcURL = fileURL.deletingPathExtension().appendingPathExtension("lrc")
            try lyrics.data(using: .utf8)?.write(to: lrcURL, options: .atomic)
        }

        // ② MP3 写 ID3v2.3（其它容器只靠旁文件，Vorbis Comment / MP4 atom 需专门解析器）
        guard fileURL.pathExtension.lowercased() == "mp3" else { return }
        guard let original = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
            throw WriteError.unreadable
        }
        let existing = stripExistingID3(original)
        var tagged = Data()
        tagged.append(id3Tag(track: track, artwork: artwork))
        tagged.append(existing)
        do {
            try tagged.write(to: fileURL, options: .atomic)
        } catch {
            throw WriteError.writeFailed
        }
    }

    /// 归档到群晖时使用的安全文件名
    static func filename(for track: Track, quality: MusicQuality) -> String {
        let ext = (quality == .k128 || quality == .k320) ? "mp3" : "flac"
        let raw = "\(track.artist) - \(track.title)"
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: " -_()[]"))
        let cleaned = raw.unicodeScalars
            .filter { allowed.contains($0) }
            .map { String($0) }
            .joined()
        let base = cleaned.isEmpty ? "track" : cleaned
        return "\(base).\(ext)"
    }

    // MARK: - ID3v2.3
    private static func id3Tag(track: Track, artwork: Data?) -> Data {
        var frames = Data()
        frames.append(textFrame("TIT2", track.title))
        frames.append(textFrame("TPE1", track.artist))
        if let album = track.album { frames.append(textFrame("TALB", album)) }
        if let artwork = artwork { frames.append(pictureFrame(artwork)) }

        var tag = Data()
        tag.append(contentsOf: Array("ID3".utf8))
        tag.append(contentsOf: [0x03, 0x00, 0x00])           // v2.3.0, flags 0
        tag.append(synchsafe(frames.count))
        tag.append(frames)
        return tag
    }

    private static func textFrame(_ id: String, _ value: String) -> Data {
        var content = Data([0x01])                            // UTF-16 with BOM
        content.append(contentsOf: [0xFF, 0xFE])             // BOM (LE)
        if let utf16 = value.data(using: .utf16LittleEndian) { content.append(utf16) }
        content.append(contentsOf: [0x00, 0x00])             // UTF-16 终止符
        return frame(id: id, content: content)
    }

    private static func pictureFrame(_ image: Data) -> Data {
        var content = Data([0x00])                            // Latin-1 描述编码
        content.append(contentsOf: Array("image/jpeg".utf8))
        content.append(0x00)
        content.append(0x03)                                  // 封面类型：Front Cover
        content.append(0x00)                                  // 空描述
        content.append(image)
        return frame(id: "APIC", content: content)
    }

    private static func frame(id: String, content: Data) -> Data {
        var f = Data()
        f.append(contentsOf: Array(id.utf8.prefix(4)))
        let size = content.count
        f.append(UInt8((size >> 24) & 0xFF))                 // v2.3 frame size: 32-bit big-endian
        f.append(UInt8((size >> 16) & 0xFF))
        f.append(UInt8((size >> 8) & 0xFF))
        f.append(UInt8(size & 0xFF))
        f.append(contentsOf: [0x00, 0x00])                   // frame flags
        f.append(content)
        return f
    }

    private static func synchsafe(_ size: Int) -> Data {
        Data([
            UInt8((size >> 21) & 0x7F),
            UInt8((size >> 14) & 0x7F),
            UInt8((size >> 7) & 0x7F),
            UInt8(size & 0x7F)
        ])
    }

    private static func stripExistingID3(_ data: Data) -> Data {
        guard data.count >= 10,
              String(data: data.prefix(3), encoding: .ascii) == "ID3" else { return data }
        let b6 = Int(data[6]), b7 = Int(data[7]), b8 = Int(data[8]), b9 = Int(data[9])
        let size = (b6 << 21) | (b7 << 14) | (b8 << 7) | b9
        let start = 10 + size
        guard start < data.count else { return Data() }
        return data.subdata(in: start..<data.count)
    }
}
