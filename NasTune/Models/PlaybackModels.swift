import Foundation

// MARK: - 解析结果（播放前一刻才产生，带 TTL）
struct ResolvedPlayback: Codable, Hashable {
    var url: URL
    var headers: [String: String]
    var quality: MusicQuality?
    var expiresAt: Date
    var resolvedFrom: SourceID

    var isExpiringSoon: Bool { expiresAt.timeIntervalSinceNow < 60 }
    var isExpired: Bool { expiresAt.timeIntervalSinceNow <= 0 }
}

// MARK: - 解析状态（驱动 Now Playing 的状态反馈）
enum ResolutionState: Hashable {
    case idle
    case resolving
    case ready(ResolvedPlayback)
    case fallback(source: SourceID, reason: String)
    case downgraded(MusicQuality)
    case failed(String)
}

// MARK: - 下载
enum DownloadDestination: String, Codable, Hashable, CaseIterable, Identifiable {
    case appSandbox    = "app"
    case synologyNAS   = "nas"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .appSandbox:  return "App 本地"
        case .synologyNAS: return "群晖 NAS"
        }
    }
}

enum DownloadState: String, Codable, Hashable {
    case notDownloaded
    case queued
    case downloading
    case paused
    case finished
    case failed
    case archivedToNAS
}

struct DownloadTask: Codable, Hashable, Identifiable {
    var trackID: String
    var title: String
    var quality: MusicQuality
    var destination: DownloadDestination
    var state: DownloadState
    var progress: Double
    var writtenBytes: Int64
    var totalBytes: Int64
    var retryCount: Int
    var errorMessage: String?

    var id: String { "\(trackID):\(quality.rawValue)" }
}

// MARK: - 错误
enum PlayerError: LocalizedError {
    case notConfigured
    case sourceUnavailable(SourceID)
    case scriptNotLoaded
    case linkExpired
    case invalidResponse
    case rateLimited
    case keychainDenied
    case notPermitted(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:            return "尚未配置音源或 NAS 连接"
        case .sourceUnavailable(let s): return "音源 \(s.displayName) 不可用"
        case .scriptNotLoaded:         return "音源脚本未加载"
        case .linkExpired:             return "播放直链已过期，正在重新解析"
        case .invalidResponse:         return "音源返回了无效内容"
        case .rateLimited:             return "音源请求过于频繁，请稍候"
        case .keychainDenied:          return "无法读取密钥"
        case .notPermitted(let m):     return m
        }
    }
}
