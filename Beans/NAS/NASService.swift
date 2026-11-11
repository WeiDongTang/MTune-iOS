import Foundation
import Security

// MARK: - Keychain（密码不落 UserDefaults）
private enum NASKeychain {
    static let service = "cn.nastune.ios.sideload.nas"
    static let account = "nas-password"

    static func save(_ password: String) {
        guard let data = password.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - 群晖服务（UI 与播放层共享）
@MainActor
final class NASService: ObservableObject {
    static let shared = NASService()

    @Published private(set) var connection: NASConnection
    @Published private(set) var items: [NASItem] = []
    @Published private(set) var activeChannel: NASActiveChannel = .unknown
    @Published private(set) var channelNote: String = "尚未连接群晖，或未执行通道探测。"
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published var isConnected = false

    private var client: NASClient
    private let cacheURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("nas-library-cache.json")
    }()

    private init() {
        let c = NASConnection.load()
        connection = c
        client = NASClient(config: c, credential: { NASKeychain.read() })
        restoreCache()
    }

    // MARK: - 配置

    func save(host: String, account: String, password: String,
              webDAVPort: Int, musicRoot: String, channel: NASChannel) {
        var c = NASConnection()
        c.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        c.account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        c.webDAVPort = webDAVPort
        c.musicRoot = musicRoot.isEmpty ? "/music" : musicRoot
        c.channel = channel
        connection = c
        c.save()
        if !password.isEmpty { NASKeychain.save(password) }
        client.update(config: c)
        activeChannel = .unknown
        isConnected = false
    }

    func clear() {
        var c = NASConnection()
        connection = c
        c.save()
        NASKeychain.remove()
        client.update(config: c)
        items = []
        activeChannel = .unknown
        isConnected = false
        try? FileManager.default.removeItem(at: cacheURL)
    }

    var hasPassword: Bool { NASKeychain.read()?.isEmpty == false }

    // MARK: - 连接 / 列库

    /// 探测通道 + 拉取全库。任一步失败都会给出明确中文原因并保留旧曲库。
    func connect(forceRefresh: Bool = false) async {
        guard connection.isValid else {
            lastError = NASError.notConfigured.localizedDescription
            return
        }
        guard hasPassword else {
            lastError = "请先填写密码"
            return
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            let ch = await client.resolveChannel()
            activeChannel = ch
            channelNote = client.channelNote
            if ch == .unavailable {
                throw NASError.audioStationUnavailable(channelNote)
            }
            let library = try await client.fetchLibrary()
            items = library
            isConnected = true
            persistCache()
        } catch {
            lastError = error.localizedDescription
            // 会话类错误：清 sid，下次自动重新登录
            if case NASError.sessionExpired = error { client.invalidateSession() }
        }
    }

    /// 切换通道后立即重新探测 + 重新列库（让开关真正起作用）
    func changeChannel(_ channel: NASChannel) async {
        var c = connection
        c.channel = channel
        connection = c
        c.save()
        client.update(config: c)
        await connect(forceRefresh: true)
    }

    func refresh() async { await connect(forceRefresh: true) }

    // MARK: - 播放地址（供 PlayerManager 调用）

    /// 解析单个曲目的可播放地址。会话型直链每次都重新换，避免 _sid 过期导致 403。
    func playback(for item: NASItem) async throws -> NASPlayback {
        do {
            return try await client.playback(for: item)
        } catch NASError.sessionExpired {
            client.invalidateSession()
            return try await client.playback(for: item)
        }
    }

    func coverURL(for item: NASItem) -> URL? { client.coverURL(for: item) }

    /// Song.nasItem.key → NASItem（持久化还原后仍能找到）
    func item(forKey key: String) -> NASItem? { items.first { $0.key == key } }

    // MARK: - 曲库缓存

    private func persistCache() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func restoreCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let cached = try? JSONDecoder().decode([NASItem].self, from: data) else { return }
        items = cached
    }
}
