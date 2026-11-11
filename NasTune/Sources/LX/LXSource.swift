#if !NASTUNE_APPSTORE

import Foundation

// MARK: - 第三方音源适配器（v2.2 多源版）
/// 只负责「给定 songId + quality → 换取播放直链」；曲库元数据由 MetadataProvider 提供。
/// 多个平台源共享同一个 LXRuntime（内含多个自定义源脚本），由运行时按「自动切换音源」策略
/// 决定尝试顺序，命中后回报源名用于 UI 反馈。
final class LXSource: TrackSource {

    let sourceID: SourceID
    private(set) var health: SourceHealth

    private let runtime: LXRuntime
    private let autoSwitchProvider: () -> Bool
    private let ttl: TimeInterval

    init(sourceID: SourceID,
         runtime: LXRuntime,
         autoSwitchProvider: @escaping () -> Bool,
         ttl: TimeInterval = 300) {
        self.sourceID = sourceID
        self.runtime = runtime
        self.autoSwitchProvider = autoSwitchProvider
        self.ttl = ttl
        self.health = SourceHealth(sourceID: sourceID, state: .degraded,
                                   detail: "待导入自定义音源", rateLimitRemaining: nil, lastChecked: nil)
    }

    /// 第三方不提供曲库，返回空；曲库元数据来自 MetadataProvider（见 MetadataProvider.swift）
    func fetchLibrary() async throws -> [Track] { [] }

    func resolve(ref: TrackRef, quality: MusicQuality?) async throws -> ResolvedPlayback {
        ensureLoaded()
        let chosen = quality ?? ref.preferredQuality ?? .flac
        let resolved = try await runtime.getMusicUrlDetailed(
            source: sourceID.rawValue,
            songId: ref.nativeID,
            quality: chosen.rawValue
        )
        health = SourceHealth(sourceID: sourceID, state: .healthy,
                              detail: "命中 \(resolved.sourceName) · TTL \(Int(ttl))s",
                              rateLimitRemaining: nil, lastChecked: Date())
        return ResolvedPlayback(url: resolved.url, headers: [:], quality: chosen,
                                expiresAt: Date().addingTimeInterval(ttl),
                                resolvedFrom: sourceID)
    }

    func checkHealth() async -> SourceHealth {
        if !runtime.hasLoadedScripts { ensureLoaded() }
        return health
    }

    /// 懒加载：源列表由 AppServices 组合根 / 自定义源管理页刷新；这里做一次兜底，
    /// 保证「导入音源后直接从资料库播放」也能工作。
    private func ensureLoaded() {
        guard !runtime.hasLoadedScripts else { return }
        let scripts = CustomSourceStore.diskEnabledScripts()
        guard !scripts.isEmpty else {
            health = SourceHealth(sourceID: sourceID, state: .degraded,
                                  detail: "尚未导入或启用自定义音源",
                                  rateLimitRemaining: nil, lastChecked: Date())
            return
        }
        runtime.reload(scripts: scripts, autoSwitch: autoSwitchProvider())
        health = SourceHealth(sourceID: sourceID, state: .healthy,
                              detail: "已装载 \(runtime.loadedSourceNames.count) 个自定义源",
                              rateLimitRemaining: nil, lastChecked: Date())
    }
}

// MARK: - 音源脚本来源（Sideload 变体：本地导入 / URL 导入，均只存 App 沙盒）
enum LXScriptSource {
    /// 兼容旧版 Keychain 单一脚本读取（迁移用）
    static func current() -> String? {
        if let scripts = CustomSourceStore.diskEnabledScripts().first {
            return scripts.script
        }
        return KeychainStore.shared.readString(service: "cn.nastune.lx", account: "script")
    }

    /// 内置占位脚本（Sideload target 可打包；AppStore target 不含）
    static func bundled() -> String? {
        guard let url = Bundle.main.url(forResource: "source_placeholder", withExtension: "js"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text
    }
}

#endif
