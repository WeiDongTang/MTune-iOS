import Foundation
import UserNotifications

// MARK: - v3.3.8 锁屏 / 车载歌词输出

/// iOS 系统锁屏「正在播放」界面不向第三方开放逐字歌词渲染，
/// `MPNowPlayingInfoCenter.nowPlayingInfo` 支持的 MPMediaItem 属性子集里也没有歌词字段，
/// 因此提供两条替代通道：可覆盖的本地通知（锁屏）与写入 Now Playing 标题字段（车机 AVRCP 元数据）。
/// 不新增 Widget Extension，最低系统保持 iOS 16.0。
enum LyricOutputMode: String, CaseIterable, Identifiable {
    case off
    case notification
    case car
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return beansLocalized("关闭", "Off")
        case .notification: return beansLocalized("锁屏通知歌词", "Lock Screen notification")
        case .car: return beansLocalized("车载歌词", "Car display lyrics")
        case .both: return beansLocalized("通知 + 车载", "Notification + Car")
        }
    }

    var detail: String {
        switch self {
        case .off: return beansLocalized("不向锁屏 / 蓝牙设备输出歌词", "No lyric output to the Lock Screen or Bluetooth devices")
        case .notification: return beansLocalized("锁屏以一条可覆盖的通知显示当前歌词行，不堆叠通知列表", "A single replaceable notification shows the current line on the Lock Screen")
        case .car: return beansLocalized("把当前行写进正在播放的标题字段供车机显示；锁屏歌名会变成歌词", "Writes the current line into the Now Playing title for car displays; the Lock Screen track name becomes the lyric")
        case .both: return beansLocalized("同时启用通知与车载两种输出", "Enables both notification and car display output")
        }
    }

    var usesNotification: Bool { self == .notification || self == .both }
    var usesCar: Bool { self == .car || self == .both }
}

/// 歌词输出共享中心：播放页 / mini 条把解析好的歌词写入，AVPlayer 时间观察器按进度逐行驱动输出。
/// 所有状态只在主线程访问（SwiftUI View 与 queue:.main 的时间观察器都在主线程）。
final class LyricOutputCenter {
    static let shared = LyricOutputCenter()
    static let modeKey = "beans.lyricOutputMode"
    private static let notificationID = "mtune.lyric.currentLine"

    private let defaults = UserDefaults.standard
    private var lines: [LyricLine] = []
    private var songKey: String?
    private var songTitle = ""
    private var lastProgress: Double = 0
    private var lastLineText: String?

    /// 车载模式下当前歌词行；nil 表示 Now Playing 用真实歌名。
    private(set) var carLyricLine: String?
    /// 车载歌词行变化时通知 PlayerManager 重发 Now Playing（用回调而非持有 PlayerManager，避免循环引用）。
    var onCarLineChanged: (() -> Void)?

    var mode: LyricOutputMode {
        LyricOutputMode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .off
    }

    // MARK: - 权限与模式

    func requestNotificationAuthorizationIfNeeded() {
        guard mode.usesNotification else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in }
    }

    /// 设置项变化 / 视图出现时调用：清理旧通道并按新模式重新输出。
    func applyModeChange() {
        requestNotificationAuthorizationIfNeeded()
        if !mode.usesNotification { removeNotification() }
        if !mode.usesCar {
            carLyricLine = nil
            onCarLineChanged?()
        }
        lastLineText = nil
        emit()
    }

    // MARK: - 歌词数据

    func setLyrics(_ parsed: [LyricLine], songKey: String, songTitle: String) {
        guard !parsed.isEmpty else { return }
        if self.songKey != songKey {
            removeNotification()
            carLyricLine = nil
            lastLineText = nil
            lastProgress = 0
            onCarLineChanged?()
        }
        self.songKey = songKey
        self.songTitle = songTitle
        self.lines = parsed
        emit()
    }

    func clear() {
        lines = []
        songKey = nil
        songTitle = ""
        lastProgress = 0
        lastLineText = nil
        carLyricLine = nil
        removeNotification()
        onCarLineChanged?()
    }

    // MARK: - 时间驱动

    func update(progress: Double, songKey: String?) {
        guard mode != .off, let songKey, songKey == self.songKey, !lines.isEmpty else { return }
        lastProgress = progress
        emit()
    }

    /// 仅在「当前歌词行文本变化」时才真正输出，避免每 0.2s 刷通知 / 重发 Now Playing。
    private func emit() {
        guard mode != .off, !lines.isEmpty else { return }
        let effective = LyricTiming.effectiveProgress(lastProgress)
        let text = normalized(currentLine(at: effective)?.text)
        guard text != lastLineText else { return }
        lastLineText = text
        if mode.usesNotification {
            if let text { postNotification(line: text) } else { removeNotification() }
        }
        if mode.usesCar {
            carLyricLine = text
            onCarLineChanged?()
        }
    }

    private func currentLine(at progress: Double) -> LyricLine? {
        var low = 0
        var high = lines.count - 1
        var answer: LyricLine?
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= progress {
                answer = lines[mid]
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    private func normalized(_ text: String?) -> String? {
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - 本地通知

    private func postNotification(line: String) {
        let content = UNMutableNotificationContent()
        content.title = songTitle.isEmpty ? beansLocalized("正在播放", "Now Playing") : songTitle
        content.body = line
        content.sound = nil
        content.threadIdentifier = "mtune.lyric"
        content.interruptionLevel = .passive  // iOS 15+；工程最低 iOS 16
        // 同一个 identifier 会替换上一条通知，不堆叠通知列表；App 在前台时系统默认不展示，锁屏才显示。
        let request = UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    private func removeNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
    }
}
