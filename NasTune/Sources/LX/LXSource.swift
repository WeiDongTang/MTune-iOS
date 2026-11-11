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
         ttl: TimeInterval = 120) {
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

        // 脚本可能显式声明防盗链头（Referer / UA / Cookie），这些必须透传；
        // 未声明时保持空，让 AVFoundation 直连 https 直链（实测裸 GET 即返回 200 + ID3）。
        let playbackHeaders = resolved.headers
        let probeHeaders = LinkProbe.mergedHeaders(playbackHeaders, for: resolved.url)

        // v2.4 核心修复：签名直链有短 TTL，过期后返回 403 + HTML。
        // 若不做探测就把旧链交给 AVFoundation / URLSession，表现就是
        // 「点播放没声音」「下载内容不是有效音频」。这里先探 16 字节，
        // 不可用则退到公开搜索服务的实时签名直链。
        var finalURL = resolved.url
        var finalHeaders = playbackHeaders
        var detail = "命中 \(resolved.sourceName)"

        let playable = await LinkProbe.isPlayable(finalURL, headers: probeHeaders)
        if !playable {
            if let fallback = await OnlineSearchClient.shared.fallbackURL(
                songId: ref.nativeID, quality: chosen) {
                finalURL = fallback
                finalHeaders = [:]      // 兜底直链无需自定义头，直接 AV 播放
                detail = "\(resolved.sourceName) 直链已失效，已切换实时可下载直链"
                health = SourceHealth(sourceID: sourceID, state: .degraded,
                                      detail: detail, rateLimitRemaining: nil,
                                      lastChecked: Date())
            } else {
                health = SourceHealth(sourceID: sourceID, state: .offline,
                                      detail: "音源直链 403/不可播放，且兜底直链不可用",
                                      rateLimitRemaining: nil, lastChecked: Date())
                throw PlayerError.linkExpired
            }
        } else {
            health = SourceHealth(sourceID: sourceID, state: .healthy,
                                  detail: detail + " · TTL \(Int(ttl))s",
                                  rateLimitRemaining: nil, lastChecked: Date())
        }

        return ResolvedPlayback(url: finalURL, headers: finalHeaders, quality: chosen,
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

// MARK: - 直链可用性探测（v2.4）
/// 签名直链过期后返回 `403 + text/html`（实测是一段 146B 的 `<html>`，
/// Content-Type 甚至仍是 audio/mpeg），所以既不能只看状态码，也不能只看 MIME，
/// 必须读到前若干字节看音频魔数。用 Range + AsyncBytes 只读 12 字节即停止，
/// 不会为了探测就把整首 FLAC 下载下来。
private enum LinkProbe {

    static func mergedHeaders(_ declared: [String: String], for url: URL) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 NasTune/0.2",
            "Range": "bytes=0-15"
        ]
        if let host = url.host, host.contains("music.126.net") {
            headers["Referer"] = "https://music.163.com/"
        }
        for (key, value) in declared { headers[key] = value }
        return headers
    }

    static func isPlayable(_ url: URL, headers: [String: String]) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }

        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return false }
            let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            if mime.contains("text/html") || mime.contains("application/json") { return false }

            var head = Data()
            for try await byte in bytes {
                head.append(byte)
                if head.count >= 12 { break }
            }
            return looksLikeAudio(head)
        } catch {
            return false
        }
    }

    static func looksLikeAudio(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let bytes = [UInt8](data.prefix(12))
        let prefix = String(bytes: Array(bytes.prefix(4)), encoding: .ascii) ?? ""
        if ["ID3", "fLaC", "OggS", "RIFF", "MThd"].contains(where: { prefix.hasPrefix($0) }) {
            return true
        }
        if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 { return true }   // MP3 frame sync
        if bytes.count >= 8,
           String(bytes: Array(bytes[4..<8]), encoding: .ascii) == "ftyp" { return true }
        return false
    }
}

#endif
