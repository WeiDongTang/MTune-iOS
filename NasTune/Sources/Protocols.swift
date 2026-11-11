import Foundation

// MARK: - 音源能力协议
/// 两类音源都实现此协议，但「能力」由 TrackRef.capabilities 表达，协议不假装能力相同。
protocol TrackSource: AnyObject {
    var sourceID: SourceID { get }
    var health: SourceHealth { get }

    /// 拉取该源的曲目清单（群晖走文件扫描；第三方走元数据 Provider）
    func fetchLibrary() async throws -> [Track]

    /// 播放前一刻才解析出可播放直链；第三方直链带 TTL，需能重新解析
    func resolve(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback

    /// 健康检查（限流、密钥过期、上游可用性）
    func checkHealth() async -> SourceHealth
}

// MARK: - 元数据能力协议（可插拔 Provider，跨源去重归并）
protocol MetadataProviding: AnyObject {
    func search(query: String, in sources: [SourceID]) async throws -> [Track]
    func enrich(_ track: Track) async throws -> Track
    func artworkURL(for track: Track) -> URL?
}

// MARK: - 播放解析协议
protocol PlaybackResolving: AnyObject {
    func resolve(_ ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback
    func prefetch(_ refs: [TrackRef]) async
    func invalidate(_ ref: TrackRef)
}

// MARK: - 下载解析协议
protocol DownloadResolving: AnyObject {
    func prepare(track: Track, quality: MusicQuality) async throws -> ResolvedPlayback
    func availableQualities(for track: Track) -> [MusicQuality]
}

// MARK: - 群晖客户端协议（便于多级降级与测试替身）
protocol SynologyServing: AnyObject {
    func probe() async throws
    func listMusicFiles(at path: String) async throws -> [SynologyFile]
    func downloadURL(for path: String) -> URL?
    func upload(data: Data, to path: String, overwrite: Bool) async throws
}

struct SynologyFile: Codable, Hashable, Identifiable {
    var path: String
    var name: String
    var isDirectory: Bool
    var size: Int64
    var modified: Date

    var id: String { path }

    var isAudio: Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["mp3", "flac", "wav", "aac", "m4a", "ogg", "opus", "wma", "aiff", "ape", "dsf", "dff"].contains(ext)
    }
}
