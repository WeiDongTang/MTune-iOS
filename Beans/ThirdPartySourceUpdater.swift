import Foundation

/// 一次音源更新的汇总结果。
struct ThirdPartySourceUpdateOutcome: Sendable {
    /// 内容发生变化并已就地覆盖的音源数量
    var updated: Int = 0
    /// 远程内容与本地一致、无需改动的音源数量
    var unchanged: Int = 0
    /// 远程新增、本地此前没有的音源数量
    var added: Int = 0
    /// 拉取失败的链接描述（全部更新时其它链接仍会继续）
    var failures: [String] = []

    mutating func absorb(_ other: ThirdPartySourceUpdateOutcome) {
        updated += other.updated
        unchanged += other.unchanged
        added += other.added
        failures.append(contentsOf: other.failures)
    }

    /// 手动更新 / 全部更新后的提示文案。
    var message: String {
        var parts: [String] = []
        if updated > 0 { parts.append(beansLocalized("更新 \(updated) 个", "Updated \(updated)")) }
        if added > 0 { parts.append(beansLocalized("新增 \(added) 个", "Added \(added)")) }
        if parts.isEmpty {
            if unchanged > 0 {
                return beansLocalized("已是最新，无需更新", "Already up to date")
            }
            return beansLocalized("没有可更新的音源", "Nothing to update")
        }
        if unchanged > 0 {
            parts.append(beansLocalized("\(unchanged) 个无变化", "\(unchanged) unchanged"))
        }
        var text = beansLocalized("音源：", "Sources: ") + parts.joined(separator: " · ")
        if !failures.isEmpty {
            text += beansLocalized("；\(failures.count) 个链接未成功", "; \(failures.count) link(s) failed")
        }
        return text
    }

    /// 导入同一链接时的提示文案。
    var importMessage: String {
        if updated > 0 || unchanged > 0 {
            return beansLocalized(
                "已更新 \(updated) 个音源（新增 \(added) 个）",
                "Updated \(updated) sources (added \(added))"
            )
        }
        return beansLocalized("已导入 \(added) 个音源", "Imported \(added) sources")
    }
}

enum ThirdPartySourceUpdateError: LocalizedError {
    case missingSourceURL
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .missingSourceURL:
            return beansLocalized("该音源没有来源链接，无法更新", "No source URL, cannot update")
        case .invalidURL:
            return beansLocalized("来源链接无效", "Invalid source URL")
        }
    }
}

/// 第三方音源更新：把 `ThirdPartySource.sourceURL` 用起来，重新拉取后就地更新。
///
/// 设计要点：
/// - 匹配键 `originName`（导入时的原始名称），因此用户手动改名后仍能对应远程同一条；
///   旧缓存没有 `originName` 时回退到本地名称，并对「单链接 / 单音源」做保守兜底。
/// - 只覆盖来自远程的内容字段；本地的 `id`、启用状态、列表位置与自定义名称保持不变。
/// - 增量同步：远程新增的追加，本地多出来的保留不删。
enum ThirdPartySourceUpdater {

    // MARK: - 对外入口

    /// 重新拉取单个来源链接并合并到音源列表。
    @MainActor
    static func update(
        sourceURL: String,
        store: UnblockSourceStore = .shared
    ) async throws -> ThirdPartySourceUpdateOutcome {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ThirdPartySourceUpdateError.missingSourceURL }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ThirdPartySourceUpdateError.invalidURL
        }

        let remote = try await ThirdPartySourceImportParser.fetch(url: url)
        guard !remote.isEmpty else { throw ThirdPartySourceImportError.noValidSource }

        let (merged, outcome) = merge(remote: remote, sourceURL: trimmed, into: store.sources)
        store.sources = merged
        return outcome
    }

    /// 一键更新所有带来源链接的音源；按链接去重、串行执行，单个失败不影响其它。
    @MainActor
    static func updateAll(store: UnblockSourceStore = .shared) async -> ThirdPartySourceUpdateOutcome {
        var seen = Set<String>()
        let urls = store.sources.compactMap { source -> String? in
            guard let value = source.sourceURL?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return seen.insert(value).inserted ? value : nil
        }

        var total = ThirdPartySourceUpdateOutcome()
        for url in urls {
            do {
                let outcome = try await update(sourceURL: url, store: store)
                total.absorb(outcome)
            } catch {
                total.failures.append("\(Self.shortHost(url))：\(error.localizedDescription)")
            }
        }
        return total
    }

    /// 本地是否已存在来自该链接的音源。
    static func hasExistingSources(for sourceURL: String, in sources: [ThirdPartySource]) -> Bool {
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return sources.contains {
            $0.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
        }
    }

    // MARK: - 纯合并逻辑（导入与更新共用）

    /// 把一次拉取到的远程音源增量合并进本地列表，返回结果与新列表。
    ///
    /// - 同名（或同 `originName`）→ 就地覆盖，保留 `id` / `enabled` / 位置 / 自定义名称；
    /// - 远程独有的 → 追加到末尾，不删除本地任何条目。
    static func merge(
        remote: [ThirdPartySource],
        sourceURL: String,
        into local: [ThirdPartySource]
    ) -> ([ThirdPartySource], ThirdPartySourceUpdateOutcome) {
        var merged = local
        var outcome = ThirdPartySourceUpdateOutcome()

        let relatedIndices = merged.indices.filter {
            merged[$0].sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines) == sourceURL
        }
        // 单个链接只对应单条音源时，即使本地改过名也按同一条处理，避免产生重复。
        let singlePairFallback = relatedIndices.count == 1 && remote.count == 1
        var matched = Set<Int>()

        for incomingRaw in remote {
            var incoming = incomingRaw
            incoming.sourceURL = sourceURL

            var matchIndex: Int?
            if let exact = relatedIndices.first(where: { index in
                !matched.contains(index) && merged[index].matchKey == incoming.name
            }) {
                matchIndex = exact
            } else if singlePairFallback, let only = relatedIndices.first, !matched.contains(only) {
                matchIndex = only
            }

            guard let index = matchIndex else {
                // 远程新增
                var fresh = incoming
                fresh.id = UUID().uuidString
                fresh.originName = incoming.name
                fresh.sourceURL = sourceURL
                merged.append(fresh)
                outcome.added += 1
                continue
            }

            matched.insert(index)
            let existing = merged[index]
            var updated = incoming
            updated.id = existing.id
            updated.enabled = existing.enabled
            updated.originName = incoming.name
            // 只有在明确知道「没改过名」时才跟随远程改名；旧数据无法判断，保守保留本地名称。
            let renamedByUser: Bool = {
                guard let origin = existing.originName, !origin.isEmpty else { return true }
                return existing.name != origin
            }()
            updated.name = renamedByUser ? existing.name : incoming.name

            if existing.hasSameRemoteContent(as: updated) {
                outcome.unchanged += 1
            } else {
                outcome.updated += 1
            }
            // 即使内容无变化也写回，用于给旧缓存补上 originName。
            merged[index] = updated
        }

        return (merged, outcome)
    }

    // MARK: - Helpers

    private static func shortHost(_ raw: String) -> String {
        guard let url = URL(string: raw), let host = url.host else { return raw }
        let last = url.lastPathComponent
        return last.isEmpty ? host : "\(host)/\(last)"
    }
}

extension ThirdPartySource {
    /// 与远程音源名称比对的稳定键；优先用导入时的原始名称。
    var matchKey: String {
        if let originName, !originName.isEmpty { return originName }
        return name
    }

    /// 比较「来自远程的内容字段」是否一致，不比较 id / enabled / originName / sourceURL。
    func hasSameRemoteContent(as other: ThirdPartySource) -> Bool {
        name == other.name
            && kind == other.kind
            && template == other.template
            && urlPath == other.urlPath
            && headers == other.headers
            && quality == other.quality
            && script == other.script
            && sourceDescription == other.sourceDescription
            && version == other.version
            && author == other.author
            && homepage == other.homepage
    }
}
