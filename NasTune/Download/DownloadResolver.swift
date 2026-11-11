import Foundation

// MARK: - 下载解析（播放前一刻之外的第二条解析路径）
/// 与播放共用 PlaybackResolver 的换源/降档兜底，但下载必须强制取新直链：
/// 播放缓存里的 URL 可能已接近 TTL 过期，不能复用。
final class DownloadResolver: DownloadResolving {

    private let resolver: PlaybackResolver

    init(resolver: PlaybackResolver) {
        self.resolver = resolver
    }

    func prepare(track: Track, quality: MusicQuality) async throws -> ResolvedPlayback {
        resolver.invalidate(track.ref)
        return try await resolver.resolve(track.ref, quality: quality)
    }

    func availableQualities(for track: Track) -> [MusicQuality] {
        MusicQuality.supported(for: track.sourceID)
    }
}
