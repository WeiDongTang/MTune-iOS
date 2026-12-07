import Foundation

struct UpdateChecker {
    static let repoPath = "WeiDongTang/MTune-iOS"
    static let releasePageURL = URL(string: "https://github.com/\(repoPath)/releases/latest")!
    private static let minimumHistoryVersion = "2.0.0"
    private static let suppressedVersionKey = "beans.updateCheck.suppressedVersion"

    struct ReleaseInfo {
        let version: String
        let name: String
        let body: String
        let htmlURL: URL
        let assetURL: URL?
        let notesImageURL: URL?
        let notesTextColorHex: String?
    }

    enum CheckResult {
        case update(ReleaseInfo)
        case upToDate
        case failed
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static var isSuppressed: Bool {
        UserDefaults.standard.string(forKey: suppressedVersionKey) == currentVersion
    }

    static func checkIfNeeded() async -> ReleaseInfo? {
        // 启动时静默检查：仅在「有新版本且当前版本未被用户忽略」时返回更新信息。
        // 网络失败 / 无新版 / 已被忽略均返回 nil，不打扰用户。
        guard !isSuppressed else { return nil }
        guard let latest = try? await fetchLatest() else { return nil }
        guard isNewer(latest.version, than: currentVersion) else { return nil }
        return latest
    }

    static func checkNow() async -> CheckResult {
        do {
            let latest = try await fetchLatest()
            if isNewer(latest.version, than: currentVersion) {
                return .update(latest)
            }
            return .upToDate
        } catch {
            return .failed
        }
    }

    static func suppress(version: String) {
        UserDefaults.standard.set(version, forKey: suppressedVersionKey)
        UserDefaults.standard.synchronize()
    }

    static func fetchLatest() async throws -> ReleaseInfo {
        let url = URL(string: "https://api.github.com/repos/\(repoPath)/releases/latest")!
        let payload: GitHubReleasePayload = try await fetch(url)
        return releaseInfo(from: payload)
    }

    static func fetchHistory() async throws -> [ReleaseInfo] {
        let url = URL(string: "https://api.github.com/repos/\(repoPath)/releases?per_page=50")!
        let payloads: [GitHubReleasePayload] = try await fetch(url)
        return payloads
            .filter { !$0.draft && !$0.prerelease }
            .filter { payload in
                // 只保留不低于最低记录版本、且是当前项目的正式版本（tag 以 v 开头）。
                guard let tag = payload.tagName, tag.hasPrefix("v") else { return false }
                return isNewerOrEqual(cleanVersion(tag), than: minimumHistoryVersion)
            }
            .map { releaseInfo(from: $0) }
    }

    private static func fetch<T: Decodable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MTune/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        // 超时控制在 10s：大陆网络直连 GitHub API 可能较慢或不可达，
        // 避免长时间转圈后仍判定失败，给用户一个可预期的反馈。
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func releaseInfo(from payload: GitHubReleasePayload) -> ReleaseInfo {
        let version = cleanVersion(payload.tagName)
        let assetURL = payload.assets
            .map { $0.browserDownloadURL }
            .first { $0.hasSuffix(".ipa") }
            .flatMap(URL.init(string:))
        return ReleaseInfo(
            version: version,
            name: payload.name ?? "MTune \(version)",
            body: cleanedBody(payload.body ?? ""),
            htmlURL: URL(string: payload.htmlURL) ?? releasePageURL,
            assetURL: assetURL,
            notesImageURL: nil,
            notesTextColorHex: nil
        )
    }

    /// 把 tag 名（如 v2.1.1-build1）归一为纯净版本号（2.1.1），
    /// 去掉 v 前缀与 -build 后缀，便于展示与版本比较。
    private static func cleanVersion(_ tagName: String?) -> String {
        guard let tag = tagName else { return currentVersion }
        var value = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        if let dash = value.firstIndex(of: "-") {
            value = String(value[..<dash])
        }
        return value.isEmpty ? currentVersion : value
    }

    /// 把 Release 正文里的元信息（版本 / 提交 / 构建号 / SHA / 签名说明等）剔除，
    /// 只保留「本次版本更新内容」的正文部分，供 App 内更新日志展示。
    private static func cleanedBody(_ body: String) -> String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let metaPrefixes = [
            "版本：", "提交：", "构建号：", "SHA-256：", "签名：",
            "本文件为", "版本:", "提交:", "构建号:", "SHA-256:", "签名:"
        ]
        var result: [String] = []
        var inContent = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" {
                // 遇到分隔符说明正文已结束，停止收集。
                if inContent { break }
                continue
            }
            if trimmed.hasPrefix("## 本次版本更新内容") || trimmed.hasPrefix("## ") {
                inContent = true
                continue
            }
            if !inContent { continue }
            if metaPrefixes.contains(where: { trimmed.hasPrefix($0) }) { continue }
            result.append(line)
        }
        let cleaned = result
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? body : cleaned
    }





    static func isNewer(_ remote: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: ".").compactMap { Int($0) }
        }
        let r = parts(remote)
        let c = parts(current)
        let count = max(r.count, c.count)
        for i in 0..<count {
            let a = i < r.count ? r[i] : 0
            let b = i < c.count ? c[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    static func isNewerOrEqual(_ remote: String, than current: String) -> Bool {
        if remote == current { return true }
        return isNewer(remote, than: current)
    }

}

private struct GitHubReleasePayload: Decodable {
    let tagName: String?
    let name: String?
    let body: String?
    let htmlURL: String
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case assets
    }

    struct GitHubAsset: Decodable {
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case browserDownloadURL = "browser_download_url"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try container.decodeIfPresent(String.self, forKey: .tagName)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        htmlURL = try container.decode(String.self, forKey: .htmlURL)
        draft = try container.decodeIfPresent(Bool.self, forKey: .draft) ?? false
        prerelease = try container.decodeIfPresent(Bool.self, forKey: .prerelease) ?? false
        assets = try container.decodeIfPresent([GitHubAsset].self, forKey: .assets) ?? []
    }
}
