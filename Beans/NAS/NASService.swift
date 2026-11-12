import Foundation
import Security

// MARK: - Keychain（密码不落 UserDefaults）
private enum NASKeychain {
    static let service = "cn.mtune.ios.sideload.nas"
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

// MARK: - NAS 服务（UI 与播放层共享，v3.1 起统一调度三种服务类型）
@MainActor
final class NASService: ObservableObject {
    static let shared = NASService()

    @Published var connection: NASConnection
    @Published private(set) var items: [NASItem] = []
    @Published private(set) var activeChannel: NASActiveChannel = .unknown
    @Published private(set) var channelNote: String = "尚未连接 NAS，或未执行通道探测。"
    @Published private(set) var isLoading = false
    @Published private(set) var lastError: String?
    @Published var isConnected = false
    /// v3.3.1：列库诊断（只读展示，绝不含凭据）
    @Published private(set) var diagnostics = NASDiagnostics()

    /// v3.3.8：通道探测与整库扫描解耦后的连接指纹与在途去重。
    private var probedFingerprint: String?
    private var probeTask: Task<Void, Never>?

    // 三个后端客户端，按服务类型 / 曲目类型分发
    private var synologyClient: NASClient
    private var feiniuClient: FeiNiuClient
    private var subsonicClient: OpenSubsonicClient

    private let cacheURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("nas-library-cache.json")
    }()

    private init() {
        let c = NASConnection.load()
        connection = c
        let credential: () -> String? = { NASKeychain.read() }
        synologyClient = NASClient(config: c, credential: credential)
        feiniuClient = FeiNiuClient(config: c, credential: credential)
        subsonicClient = OpenSubsonicClient(config: c, credential: credential)
        // v3.3.3：整份曲库 JSON 的读取 + 解码搬到后台线程。此前在 init() 主线程
        // 同步解码几千首歌，是 iOS 17 上点开「NAS 曲库」白屏 / 卡顿的主因。
        restoreCacheInBackground()
    }

    // MARK: - 配置

    /// v3.1：完整配置保存（支持三种服务类型）
    func save(connection c: NASConnection, password: String) {
        connection = c
        c.save()
        if !password.isEmpty { NASKeychain.save(password) }
        synologyClient.update(config: c)
        feiniuClient.update(config: c)
        subsonicClient.update(config: c)
        invalidateChannelProbe()
        isConnected = false
    }

    /// 兼容旧调用点（群晖三通道）
    func save(host: String, account: String, password: String,
              webDAVPort: Int, musicRoot: String, channel: NASChannel) {
        var c = connection
        c.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        c.account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        c.webDAVPort = webDAVPort
        c.musicRoot = musicRoot.isEmpty ? "/music" : musicRoot
        c.channel = channel
        c.provider = .synology
        save(connection: c, password: password)
    }

    func clear() {
        let c = NASConnection()
        connection = c
        c.save()
        NASKeychain.remove()
        synologyClient.update(config: c)
        feiniuClient.update(config: c)
        subsonicClient.update(config: c)
        items = []
        invalidateChannelProbe()
        isConnected = false
        try? FileManager.default.removeItem(at: cacheURL)
    }

    var hasPassword: Bool { NASKeychain.read()?.isEmpty == false }

    // MARK: - 连接 / 列库

    // MARK: - 通道探测（v3.3.8，与整库扫描解耦）

    /// 连接配置指纹（不含密码；密码在 Keychain，变更时由 save() 显式使探测失效）。
    private var connectionFingerprint: String {
        guard let data = try? JSONEncoder().encode(connection),
              let text = String(data: data, encoding: .utf8) else {
            return "\(connection.provider)|\(connection.host)|\(connection.account)"
        }
        return text
    }

    /// 配置变更 / 切换通道后让探测结果失效，下次进曲库页会重新探测。
    private func invalidateChannelProbe() {
        probedFingerprint = nil
        probeTask?.cancel()
        probeTask = nil
        activeChannel = .unknown
        channelNote = "尚未连接 NAS，或未执行通道探测。"
    }

    /// 幂等的轻量通道探测：按连接指纹缓存结果、在途去重，只判定通道不拉全库。
    /// 进入曲库页即可无条件调用，缓存命中时也会立刻给出真实通道。
    func probeChannelIfNeeded() async {
        guard connection.isValid, hasPassword else { return }
        let fingerprint = connectionFingerprint
        if probedFingerprint == fingerprint, activeChannel != .unknown { return }
        if let existing = probeTask {
            await existing.value
            return
        }
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.performChannelProbe(fingerprint: fingerprint)
        }
        probeTask = task
        await task.value
        // Task 是 struct，不能用 === 比较；并发的其他调用只在 existing.value 后返回，不会清掉它。
        probeTask = nil
    }

    private func performChannelProbe(fingerprint: String) async {
        switch connection.provider {
        case .synology:
            let ch = await synologyClient.resolveChannel()
            activeChannel = ch
            channelNote = synologyClient.channelNote
        case .feiniu:
            // 飞牛原生音乐没有多通道选择，通道类型由服务类型决定，无需额外网络请求。
            activeChannel = .feiniu
            channelNote = "飞牛原生音乐：/track/list 分页列库、/lyric/list 歌词。"
        case .subsonic:
            activeChannel = .subsonic
            channelNote = "OpenSubsonic / Subsonic 通用协议列库。"
        }
        probedFingerprint = fingerprint
        diagnostics.channel = activeChannel.rawValue
        diagnostics.channelNote = channelNote
    }

    /// 按服务类型连接 + 拉取全库。任一步失败都会给出明确中文原因并保留旧曲库。
    func connect(forceRefresh: Bool = false) async {
        let started = Date()
        beginScanDiagnostics()
        guard connection.isValid else {
            lastError = NASError.notConfigured.localizedDescription
            finishScanDiagnostics(started: started, count: items.count,
                                  error: lastError, source: "未配置")
            return
        }
        guard hasPassword else {
            lastError = "请先填写密码"
            finishScanDiagnostics(started: started, count: items.count,
                                  error: lastError, source: "缺密码")
            return
        }
        isLoading = true
        lastError = nil
        defer { isLoading = false }
        do {
            let library: [NASItem]
            switch connection.provider {
            case .synology:
                // v3.3.8：复用 probeChannelIfNeeded() 的结果；仅 forceRefresh 时强制重探，
                // 修掉此前 forceRefresh 参数完全没被使用的死参数。
                if forceRefresh || activeChannel == .unknown {
                    let ch = await synologyClient.resolveChannel()
                    activeChannel = ch
                    channelNote = synologyClient.channelNote
                }
                if activeChannel == .unavailable {
                    throw NASError.audioStationUnavailable(channelNote)
                }
                library = try await synologyClient.fetchLibrary()
            case .feiniu:
                library = try await feiniuClient.fetchLibrary()
                activeChannel = feiniuClient.activeChannel
                channelNote = feiniuClient.channelNote
            case .subsonic:
                library = try await subsonicClient.fetchLibrary()
                activeChannel = subsonicClient.activeChannel
                channelNote = subsonicClient.channelNote
            }
            items = library
            isConnected = true
            probedFingerprint = connectionFingerprint
            persistCache()
            finishScanDiagnostics(started: started, count: library.count,
                                  error: nil, source: "实时扫描")
        } catch {
            lastError = error.localizedDescription
            finishScanDiagnostics(started: started, count: items.count,
                                  error: lastError, source: "扫描失败")
            // 会话类错误：清 sid / token，下次自动重新登录
            if case NASError.sessionExpired = error {
                invalidateSessions()
            }
        }
    }

    /// v3.3.3：自定义资源加载器在二进制端点返回会话错误体时，先强制重登再重新解析地址。
    /// 覆盖 primuse 的 105/106/107/119/150 与飞牛 token 过期等场景。
    func invalidateSessions() {
        synologyClient.invalidateSession()
        feiniuClient.update(config: connection)
        subsonicClient.update(config: connection)
    }

    // MARK: - 列库诊断（v3.3.1）

    private func beginScanDiagnostics() {
        diagnostics.providerTitle = connection.provider.shortTitle
        diagnostics.hostDisplay = NASDiagnostics.redactedHost(connection.host)
        diagnostics.scanPath = currentScanPath
    }

    private func finishScanDiagnostics(started: Date, count: Int,
                                       error: String?, source: String) {
        diagnostics.channel = activeChannel.rawValue
        diagnostics.channelNote = channelNote
        diagnostics.scanPath = currentScanPath
        diagnostics.scannedCount = count
        diagnostics.duration = Date().timeIntervalSince(started)
        diagnostics.scannedAt = Date()
        diagnostics.source = source
        diagnostics.lastError = error
    }

    /// 本次实际扫描范围，用于回答「扫了哪里却 0 首」。
    private var currentScanPath: String {
        switch connection.provider {
        case .synology:
            if activeChannel == .webdav {
                return "WebDAV 根目录 \(connection.musicRoot)（递归 4 层）"
            }
            return "Audio Station 全曲库（library=all）"
        case .feiniu:
            return "飞牛 /track/list（分页，每页 500，最多 40 页）"
        case .subsonic:
            return "OpenSubsonic \(connection.subsonicBasePath) 曲库索引"
        }
    }

    /// 切换群晖通道后立即重新探测 + 重新列库（让开关真正起作用）
    func changeChannel(_ channel: NASChannel) async {
        guard connection.provider == .synology else { return }
        var c = connection
        c.channel = channel
        connection = c
        c.save()
        synologyClient.update(config: c)
        invalidateChannelProbe()
        await connect(forceRefresh: true)
    }

    func refresh() async { await connect(forceRefresh: true) }

    // MARK: - 播放地址（供 PlayerManager 调用，按曲目类型分发）

    /// 解析单个曲目的可播放地址。会话型直链每次都重新换，避免 token / _sid 过期导致 403。
    func playback(for item: NASItem) async throws -> NASPlayback {
        switch item.kind {
        case .audioStation, .file:
            do {
                return try await synologyClient.playback(for: item)
            } catch NASError.sessionExpired {
                synologyClient.invalidateSession()
                return try await synologyClient.playback(for: item)
            }
        case .feiniu:
            return try await feiniuClient.playback(for: item)
        case .subsonic:
            return try await subsonicClient.playback(for: item)
        }
    }

    func coverURL(for item: NASItem) -> URL? {
        switch item.kind {
        case .audioStation, .file: return synologyClient.coverURL(for: item)
        case .feiniu: return feiniuClient.coverURL(for: item)
        case .subsonic: return subsonicClient.coverURL(for: item)
        }
    }

    /// v3.3.3：封面请求带各服务的鉴权头（群晖 _sid/Cookie、飞牛 Cookie + authx），
    /// 交给 NASArtworkView 用 URLSession 自取。通用图片链路不会携带自定义头，
    /// 所以这里必须返回完整 URLRequest 而不是裸 URL。
    func coverRequest(for item: NASItem) -> URLRequest? {
        switch item.kind {
        case .audioStation, .file: return synologyClient.coverRequest(for: item)
        case .feiniu: return feiniuClient.coverRequest(for: item)
        case .subsonic: return subsonicClient.coverRequest(for: item)
        }
    }

    // MARK: - 播放页封面 / 本地歌词（v3.3.5）

    /// 列同目录文件（找 sidecar 歌词 / 目录封面）。会话失效时重登一次。
    func listFiles(in directory: String) async throws -> [NASFileRef] {
        do {
            return try await synologyClient.listFiles(in: directory)
        } catch NASError.sessionExpired {
            synologyClient.invalidateSession()
            return try await synologyClient.listFiles(in: directory)
        }
    }

    /// 下载 sidecar 文件全文；会话失效时重登一次。
    func downloadFile(at path: String) async throws -> Data {
        do {
            return try await synologyClient.downloadFile(at: path)
        } catch NASError.sessionExpired {
            synologyClient.invalidateSession()
            return try await synologyClient.downloadFile(at: path)
        }
    }

    func feiniuLyrics(for item: NASItem) async -> String? {
        await feiniuClient.lyrics(for: item)
    }

    func subsonicLyrics(for item: NASItem) async -> String? {
        await subsonicClient.lyrics(for: item)
    }

    /// Song.nasItem.key → NASItem（持久化还原后仍能找到）
    func item(forKey key: String) -> NASItem? { items.first { $0.key == key } }

    // MARK: - 曲库缓存

    private func persistCache() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    /// v3.3.3：读取与解码都在后台完成，主线程只在拿到结果后被切回一次做赋值。
    /// 大曲库（数千首）在 iOS 17 上同步解码会明显拖慢「进入曲库页」的首帧。
    private func restoreCacheInBackground() {
        let cache = cacheURL
        let apply: @MainActor ([NASItem]) -> Void = { [weak self] cached in
            self?.applyRestoredCache(cached)
        }
        Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: cache),
                  let cached = try? JSONDecoder().decode([NASItem].self, from: data) else { return }
            await apply(cached)
        }
    }

    private func applyRestoredCache(_ cached: [NASItem]) {
        // 实时扫描若在后台解码完成前已返回结果，不用旧缓存覆盖新数据。
        guard items.isEmpty else { return }
        items = cached
        diagnostics.providerTitle = connection.provider.shortTitle
        diagnostics.hostDisplay = NASDiagnostics.redactedHost(connection.host)
        diagnostics.scanPath = currentScanPath
        diagnostics.scannedCount = cached.count
        diagnostics.source = "本地缓存（上次扫描结果）"
    }
}
