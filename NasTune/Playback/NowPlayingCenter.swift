import Foundation
import MediaPlayer
import UIKit

// MARK: - 系统播控信息统一出口
/// 锁屏 / 控制中心 / AirPlay / CarPlay / Siri 都读同一份 MPNowPlayingInfoCenter，
/// 保证 mini-player、Now Playing 页与车机显示一致。
enum NowPlayingCenter {

    static func update(track: Track,
                       isPlaying: Bool,
                       currentTime: TimeInterval,
                       duration: TimeInterval,
                       artwork: UIImage? = nil) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, currentTime),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }

        let image = artwork ?? ArtworkCache.shared.cachedData(for: track).flatMap { UIImage(data: $0) }
        if let image = image {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    static func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
