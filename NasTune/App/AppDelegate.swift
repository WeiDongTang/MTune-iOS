import UIKit
import AVFoundation
import MediaPlayer

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        configureAudioSession()
        configureRemoteCommands()
        return true
    }

    // 后台播放 + AirPlay + 中断处理所需
    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothHFP])
            try session.setActive(true)
        } catch {
            NSLog("NasTune: audio session setup failed: \(error.localizedDescription)")
        }
    }

    // 锁屏 / 控制中心 / CarPlay / 耳机遥控统一由 MPRemoteCommandCenter 接管
    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let post: (Notification.Name) -> Void = { name in
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: name, object: nil)
            }
        }

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { _ in post(.ntRemotePlay); return .success }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { _ in post(.ntRemotePause); return .success }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { _ in post(.ntRemoteToggle); return .success }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { _ in post(.ntRemoteNext); return .success }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { _ in post(.ntRemotePrevious); return .success }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { event in
            if let e = event as? MPChangePlaybackPositionCommandEvent {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .ntRemoteSeek,
                        object: nil,
                        userInfo: ["position": e.positionTime]
                    )
                }
                return .success
            }
            return .commandFailed
        }
    }
}

extension Notification.Name {
    static let ntRemotePlay     = Notification.Name("nt.remote.play")
    static let ntRemotePause    = Notification.Name("nt.remote.pause")
    static let ntRemoteToggle   = Notification.Name("nt.remote.toggle")
    static let ntRemoteNext     = Notification.Name("nt.remote.next")
    static let ntRemotePrevious = Notification.Name("nt.remote.previous")
    static let ntRemoteSeek     = Notification.Name("nt.remote.seek")
}
