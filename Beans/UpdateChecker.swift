import Foundation

struct UpdateChecker {
    static let repoPath = "WeiDongTang/NasTune-iOS"
    static let releasePageURL = URL(string: "https://github.com/\(repoPath)/releases/latest")!
    private static let minimumHistoryVersion = "1.6.5"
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

    static func checkIfNeeded() async -> ReleaseInfo? {
        // 原项目更新服务已停用，不在启动时请求其服务器 / GitHub。
        return nil
    }

    static func checkNow() async -> CheckResult {
        // 更新服务已停用：直接返回「已是最新版本」，不发任何网络请求。
        return .upToDate
    }

    static func suppress(version: String) {
        UserDefaults.standard.set(version, forKey: suppressedVersionKey)
        UserDefaults.standard.synchronize()
    }

    static func fetchLatest() async throws -> ReleaseInfo {
        throw URLError(.notConnectedToInternet)
    }

    static func fetchHistory() async throws -> [ReleaseInfo] {
        return []
    }







    private static func releaseInfo(from payload: ServerUpdatePayload) -> ReleaseInfo {
        let assetURL = payload.ipaURL.flatMap(URL.init(string:))
        return ReleaseInfo(
            version: payload.version,
            name: payload.title.isEmpty ? "NasTune \(payload.version)" : payload.title,
            body: payload.notes.joined(separator: "\n"),
            htmlURL: assetURL ?? releasePageURL,
            assetURL: assetURL,
            notesImageURL: payload.notesImageURL.flatMap(URL.init(string:)),
            notesTextColorHex: payload.notesTextColor
        )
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

}

private struct ServerUpdatePayload: Decodable {
    let version: String
    let title: String
    let notes: [String]
    let ipaURL: String?
    let notesImageURL: String?
    let notesTextColor: String?

    enum CodingKeys: String, CodingKey {
        case version
        case title
        case notes
        case ipaURL = "ipa_url"
        case notesImageURL = "notes_image_url"
        case notesTextColor = "notes_text_color"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        ipaURL = try container.decodeIfPresent(String.self, forKey: .ipaURL)
        notesImageURL = try container.decodeIfPresent(String.self, forKey: .notesImageURL)
        notesTextColor = try container.decodeIfPresent(String.self, forKey: .notesTextColor)
        if let values = try? container.decode([String].self, forKey: .notes) {
            notes = values
        } else if let value = try? container.decode(String.self, forKey: .notes) {
            notes = value.isEmpty ? [] : [value]
        } else {
            notes = []
        }
    }
}

private struct ServerUpdateHistoryPayload: Decodable {
    let latest: ServerUpdatePayload?
    let updates: [ServerUpdatePayload]

    enum CodingKeys: String, CodingKey {
        case latest
        case updates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        latest = try container.decodeIfPresent(ServerUpdatePayload.self, forKey: .latest)
        updates = try container.decodeIfPresent([ServerUpdatePayload].self, forKey: .updates) ?? []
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
