import Foundation

// MARK: - 音源注册中心（双源协调的第一层）
final class SourceRegistry {

    private(set) var sources: [SourceID: TrackSource] = [:]
    private(set) var health: [SourceID: SourceHealth] = [:]

    func register(_ source: TrackSource) {
        sources[source.sourceID] = source
        health[source.sourceID] = source.health
    }

    func source(for id: SourceID) -> TrackSource? { sources[id] }

    var allSources: [TrackSource] { Array(sources.values) }

    /// 全局健康刷新：第三方源整体不可用时，UI 显示非阻塞横幅，群晖链路不受影响
    func refreshHealth() async {
        // 顺序刷新：checkHealth 是轻量探测，避免并发修改可变状态与 Sendable 检查
        for source in allSources {
            let h = await source.checkHealth()
            health[source.sourceID] = h
        }
    }

    var thirdPartyAllOffline: Bool {
        let third = health.filter { $0.key.isThirdParty }
        guard !third.isEmpty else { return false }
        return third.allSatisfy { $0.value.state == .offline }
    }

    var nasHealthy: Bool {
        health[.synology]?.state == .healthy
    }

    var globalBannerMessage: String? {
        guard thirdPartyAllOffline else { return nil }
        return nasHealthy
            ? "第三方音源暂时不可用，群晖音乐库不受影响"
            : "所有音源均不可用，请检查网络与 NAS 连接"
    }
}
