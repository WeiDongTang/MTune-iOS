#if !NASTUNE_APPSTORE

import Foundation

// MARK: - 第三方音源适配器
/// 只负责「给定 songId + quality → 换取播放直链」；曲库元数据由 MetadataProvider 提供。
final class LXSource: TrackSource {

    let sourceID: SourceID
    private(set) var health: SourceHealth

    private let runtime: LXRuntime
    private let scriptProvider: () -> String?
    private var isLoaded = false
    private let ttl: TimeInterval

    init(sourceID: SourceID,
         runtime: LXRuntime,
         scriptProvider: @escaping () -> String?,
         ttl: TimeInterval = 300) {
        self.sourceID = sourceID
        self.runtime = runtime
        self.scriptProvider = scriptProvider
        self.ttl = ttl
        self.health = SourceHealth(sourceID: sourceID, state: .degraded,
                                   detail: "待加载音源脚本", rateLimitRemaining: nil, lastChecked: nil)
    }

    /// 第三方不提供曲库，返回空；曲库元数据来自 MetadataProvider（见 MetadataProvider.swift）
    func fetchLibrary() async throws -> [Track] { [] }

    func resolve(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        try ensureLoaded()
        let chosen = quality ?? ref.preferredQuality ?? .flac
        let url = try await runtime.getMusicUrl(
            source: sourceID.rawValue,
            songId: ref.nativeID,
            quality: chosen.rawValue
        )
        health = SourceHealth(sourceID: sourceID, state: .healthy,
                              detail: "直链有效 · TTL \(Int(ttl))s",
                              rateLimitRemaining: nil, lastChecked: Date())
        return ResolvedPlayback(url: url, headers: [:], quality: chosen,
                                expiresAt: Date().addingTimeInterval(ttl),
                                resolvedFrom: sourceID)
    }

    func checkHealth() async -> SourceHealth {
        // 轻量探测：确认脚本已加载且密钥存在；不主动消耗限流额度
        if !isLoaded { _ = try? ensureLoaded() }
        return health
    }

    private func ensureLoaded() throws {
        guard !isLoaded else { return }
        guard let script = scriptProvider(), !script.isEmpty else {
            throw PlayerError.scriptNotLoaded
        }
        do {
            try runtime.load(script: script)
            isLoaded = true
            health = SourceHealth(sourceID: sourceID, state: .healthy,
                                  detail: "音源脚本已加载", rateLimitRemaining: nil, lastChecked: Date())
        } catch {
            health = SourceHealth(sourceID: sourceID, state: .offline,
                                  detail: error.localizedDescription,
                                  rateLimitRemaining: nil, lastChecked: Date())
            throw error
        }
    }
}

// MARK: - 音源脚本来源（合规：绝不在线下载执行）
enum LXScriptSource {
    /// Bundle 内置占位脚本（Sideload target 可打包；AppStore target 不含）
    static func bundled() -> String? {
        guard let url = Bundle.main.url(forResource: "source_placeholder", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text
    }

    /// 用户运行时导入（设置页选择本地脚本文件，内容存 Keychain/App 沙盒，不入代码仓库）
    static func userImported() -> String? {
        KeychainStore.shared.readString(service: "cn.nastune.lx", account: "script")
    }

    /// 优先用户导入，其次内置占位
    static func current() -> String? {
        userImported() ?? bundled()
    }
}

#endif
