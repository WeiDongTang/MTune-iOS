#if !NASTUNE_APPSTORE

import Foundation

// MARK: - 自定义源模型（v2.2）
/// 对应参考图「自定义源管理」的每一个源卡片。
/// 注意：脚本正文只存 App 沙盒（运行时数据），绝不进代码仓库、绝不随二进制打包。
struct LXCustomSource: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var version: String
    var script: String
    var sourceURL: String?      // 非 nil = 从 URL 导入，可刷新；对应卡片上的 "URL" 标记
    var isEnabled: Bool
    var importedAt: Date

    var isURLSource: Bool { sourceURL != nil }
}

// MARK: - 自定义源仓库
/// 支持：多源并存、启用/禁用、URL 导入（GitHub 自动转 raw）、本地 .js 多选导入、
///       从原 URL 刷新更新、编辑（改名/绑定 URL）、删除。
/// 仅 Sideload 变体编译；App Store 变体由 NASTUNE_APPSTORE 编译条件整块移除。
/// 并发约定：@Published 变更均发生在主线程（UI 事件）；磁盘读写用 atomic write，
///          故静态快照方法可被组合根等非主线程上下文安全调用。
final class CustomSourceStore: ObservableObject, @unchecked Sendable {

    static let shared = CustomSourceStore()

    @Published private(set) var sources: [LXCustomSource] = []
    @Published var lastMessage: String?

    private let fileManager = FileManager.default

    /// 静态路径：AppServices 组合根也可读取，无需跨越 actor 隔离
    private static var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NasTune", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("custom-sources.json")
    }

    private var storeURL: URL { Self.storeURL }

    private init() { load() }

    /// 供组合根使用的磁盘快照（纯值，可跨并发边界传递）
    static func diskEnabledScripts() -> [(id: String, name: String, script: String)] {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([LXCustomSource].self, from: data) else {
            // 兼容旧版 Keychain 单一脚本
            if let legacy = KeychainStore.shared.readString(
                service: "cn.nastune.lx", account: "script"), !legacy.isEmpty {
                return [("legacy", "导入的音源", legacy)]
            }
            return []
        }
        return decoded.filter { $0.isEnabled }
            .map { (id: $0.id, name: $0.name, script: $0.script) }
    }

    // MARK: 读
    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let decoded = try? JSONDecoder().decode([LXCustomSource].self, from: data) else {
            // 兼容旧版：把设置页存到 Keychain 的单一脚本迁移为第一个源
            migrateLegacyScriptIfNeeded()
            return
        }
        sources = decoded
    }

    private func migrateLegacyScriptIfNeeded() {
        guard let legacy = KeychainStore.shared.readString(
            service: "cn.nastune.lx", account: "script"), !legacy.isEmpty else { return }
        let source = makeSource(name: "导入的音源", script: legacy, url: nil)
        sources = [source]
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(sources) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }

    private func makeSource(name: String, script: String, url: String?) -> LXCustomSource {
        let parsed = Self.parseMeta(from: script)
        return LXCustomSource(
            id: UUID().uuidString,
            name: name.isEmpty ? parsed.name ?? "自定义音源" : name,
            version: parsed.version ?? "1.0.0",
            script: script,
            sourceURL: url,
            isEnabled: true,
            importedAt: Date()
        )
    }

    // MARK: 增：本地文件（多选）
    @discardableResult
    func add(localTexts: [(name: String, text: String)]) -> [LXCustomSource] {
        var added: [LXCustomSource] = []
        for item in localTexts {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let base = (item.name as NSString).deletingPathExtension
            let source = makeSource(name: base, script: trimmed, url: nil)
            sources.append(source)
            added.append(source)
        }
        if !added.isEmpty {
            save()
            lastMessage = "已导入 \(added.count) 个本地音源"
        }
        return added
    }

    // MARK: 增：从 URL 导入
    /// @MainActor：网络请求挂起期间释放主线程，恢复后对 @Published 的写仍在主线程，
    /// 避免 "Publishing changes from background threads" 运行期警告。
    @MainActor
    func add(fromURL rawURL: String) async throws -> LXCustomSource {
        let resolved = try Self.resolveScriptURL(rawURL)
        var request = URLRequest(url: resolved)
        request.timeoutInterval = 20
        request.setValue("NasTune/0.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw SourceImportError.http(http.statusCode)
        }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw SourceImportError.notText
        }
        guard Self.looksLikeLXScript(text) else {
            throw SourceImportError.notScript
        }

        // 同名 URL 已存在 → 视为更新，避免重复堆积
        if let idx = sources.firstIndex(where: { $0.sourceURL == resolved.absoluteString }) {
            let parsed = Self.parseMeta(from: text)
            sources[idx].script = text
            sources[idx].version = parsed.version ?? sources[idx].version
            save()
            lastMessage = "音源已更新到 \(sources[idx].version)"
            return sources[idx]
        }

        let source = makeSource(name: "", script: text, url: resolved.absoluteString)
        sources.append(source)
        save()
        lastMessage = "已从 URL 导入「\(source.name)」"
        return source
    }

    // MARK: 刷新（从原 URL 拉新版本）
    @MainActor
    func refresh(_ source: LXCustomSource) async throws {
        guard let url = source.sourceURL, !url.isEmpty else {
            throw SourceImportError.noBoundURL
        }
        _ = try await add(fromURL: url)
    }

    // MARK: 改：编辑名称 / 绑定 URL（旧版源补绑一次 URL）
    func update(_ source: LXCustomSource, name: String, boundURL: String) {
        guard let idx = sources.firstIndex(where: { $0.id == source.id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = boundURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { sources[idx].name = trimmedName }
        sources[idx].sourceURL = trimmedURL.isEmpty ? nil : trimmedURL
        save()
        lastMessage = "音源信息已更新"
    }

    func toggle(_ source: LXCustomSource) {
        guard let idx = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[idx].isEnabled.toggle()
        save()
    }

    func remove(_ source: LXCustomSource) {
        sources.removeAll { $0.id == source.id }
        save()
        lastMessage = "已删除「\(source.name)」"
    }

    // MARK: 供运行时消费：已启用的脚本（自动切换音源时按顺序尝试）
    func enabledScripts() -> [(id: String, name: String, script: String)] {
        sources.filter { $0.isEnabled }
            .map { (id: $0.id, name: $0.name, script: $0.script) }
    }

    // MARK: - URL 处理
    /// GitHub blob/raw 页面 → raw.githubusercontent.com 直链；其它 URL 原样返回。
    static func resolveScriptURL(_ input: String) throws -> URL {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host != nil else {
            throw SourceImportError.badURL
        }

        let host = url.host?.lowercased() ?? ""
        var pathParts = url.path.split(separator: "/").map(String.init)

        if host == "github.com" || host == "www.github.com" {
            // /{owner}/{repo}/(blob|raw)/{branch}/{path...}
            if pathParts.count >= 5, pathParts[2] == "blob" || pathParts[2] == "raw" {
                let owner = pathParts[0]
                let repo = pathParts[1]
                let rest = pathParts[3...].joined(separator: "/")
                guard let raw = URL(string: "https://raw.githubusercontent.com/\(owner)/\(repo)/\(rest)") else {
                    throw SourceImportError.badURL
                }
                return raw
            }
        }

        if host == "gist.github.com" || host == "gist.githubusercontent.com" {
            // gist 页面拼接 /raw 取原始文件（若已含 /raw 则原样）
            if !pathParts.contains("raw") {
                pathParts.append("raw")
                var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                comps?.path = "/" + pathParts.joined(separator: "/")
                if let raw = comps?.url { return raw }
            }
        }

        return url
    }

    /// 从脚本头部注释解析 @name / @version（洛雪自定义源的通用约定）
    static func parseMeta(from script: String) -> (name: String?, version: String?) {
        let head = String(script.prefix(2000))
        func match(_ key: String) -> String? {
            let pattern = "@\(key)\\s+([^\\r\\n*]+)"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let m = re.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
                  let r = Range(m.range(at: 1), in: head) else { return nil }
            return String(head[r]).trimmingCharacters(in: .whitespaces)
        }
        return (match("name"), match("version"))
    }

    /// 宽松校验：只要出现 lx.on / musicUrl / globalThis.lx 之一即认为是音源脚本
    static func looksLikeLXScript(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("musicurl") || lower.contains("lx.on") || lower.contains("globalthis.lx")
    }
}

// MARK: - 导入错误
enum SourceImportError: LocalizedError {
    case badURL
    case http(Int)
    case notText
    case notScript
    case noBoundURL

    var errorDescription: String? {
        switch self {
        case .badURL:        return "请输入有效的 http(s) 脚本 URL"
        case .http(let c):   return "下载失败（HTTP \(c)），请检查链接或网络"
        case .notText:       return "下载内容不是有效的 UTF-8 文本"
        case .notScript:     return "内容不像 LX 音源脚本（未找到 musicUrl 注册）"
        case .noBoundURL:    return "该音源未绑定 URL，请先编辑绑定一次"
        }
    }
}

#endif
