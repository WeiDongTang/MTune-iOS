import Foundation

// MARK: - 设置
enum ThemeMode: String, Codable, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .dark:   return "深色"
        case .light:  return "浅色"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {

    private enum Key {
        static let host        = "nt.nas.host"
        static let account     = "nt.nas.account"
        static let webDAVPort  = "nt.nas.webdavPort"
        static let musicRoot   = "nt.nas.musicRoot"
        static let downloadDir = "nt.nas.downloadFolder"
        static let writable    = "nt.nas.writableAccount"
        static let quality     = "nt.download.quality"
        static let destination = "nt.download.destination"
        static let theme       = "nt.theme"
        static let rights      = "nt.rights.confirmed"
        static let carPlayOnly = "nt.carplay.onlyDownloaded"
        static let transport   = "nt.nas.transport"
        static let autoSwitch  = "nt.source.autoSwitch"
    }

    // MARK: NAS 连接（密码在 Keychain，不在这里）
    @Published var nasHost: String = ""            { didSet { persist() } }
    @Published var nasAccount: String = ""         { didSet { persist() } }
    @Published var webDAVPort: Int = 5006          { didSet { persist() } }
    @Published var musicRoot: String = "/music"    { didSet { persist() } }
    @Published var downloadFolder: String = "/music/下载" { didSet { persist() } }
    @Published var writableAccount: String = ""    { didSet { persist() } }

    // MARK: 下载
    @Published var defaultQuality: MusicQuality = .flac        { didSet { persist() } }
    @Published var defaultDestination: DownloadDestination = .appSandbox { didSet { persist() } }
    @Published var thirdPartyDownloadConfirmed: Bool = false   { didSet { persist() } }

    // MARK: 音源 / 连接通道
    /// 三通道可切换：自动 / WebDAV / Audio Station，默认自动
    @Published var transportMode: SynologyTransportMode = .auto { didSet { persist() } }
    /// 自动切换音源：当前音源解析失败时，尝试其它可用音源（对应自定义源管理页的开关）
    @Published var autoSwitchSource: Bool = true { didSet { persist() } }

    // MARK: 外观 / 系统
    @Published var themeMode: ThemeMode = .system  { didSet { persist() } }
    @Published var carPlayOnlyDownloaded: Bool = true { didSet { persist() } }

    private let defaults = UserDefaults.standard

    init() {
        // 先读，避免 didSet 在初始化期间触发 persist
        nasHost = defaults.string(forKey: Key.host) ?? ""
        nasAccount = defaults.string(forKey: Key.account) ?? ""
        webDAVPort = defaults.object(forKey: Key.webDAVPort) as? Int ?? 5006
        musicRoot = defaults.string(forKey: Key.musicRoot) ?? "/music"
        downloadFolder = defaults.string(forKey: Key.downloadDir) ?? "/music/下载"
        writableAccount = defaults.string(forKey: Key.writable) ?? ""
        if let q = defaults.string(forKey: Key.quality),
           let quality = MusicQuality(rawValue: q) { defaultQuality = quality }
        if let d = defaults.string(forKey: Key.destination),
           let dest = DownloadDestination(rawValue: d) { defaultDestination = dest }
        if let t = defaults.string(forKey: Key.theme),
           let theme = ThemeMode(rawValue: t) { themeMode = theme }
        if let m = defaults.string(forKey: Key.transport),
           let mode = SynologyTransportMode(rawValue: m) { transportMode = mode }
        thirdPartyDownloadConfirmed = defaults.bool(forKey: Key.rights)
        carPlayOnlyDownloaded = defaults.object(forKey: Key.carPlayOnly) as? Bool ?? true
        autoSwitchSource = defaults.object(forKey: Key.autoSwitch) as? Bool ?? true
        applyConfiguration()
    }

    var synologyConfig: SynologyConfig {
        SynologyConfig(host: nasHost,
                       account: nasAccount,
                       webDAVPort: webDAVPort,
                       musicRoot: musicRoot,
                       downloadFolder: downloadFolder,
                       writableAccount: writableAccount,
                       transportMode: transportMode)
    }

    var isConfigured: Bool { !nasHost.isEmpty && !nasAccount.isEmpty && hasNASPassword }

    var hasNASPassword: Bool { KeychainStore.shared.readNASPassword() != nil }

    #if !NASTUNE_APPSTORE
    var hasAPIKey: Bool {
        KeychainStore.shared.readString(service: "cn.nastune.lx", account: "apikey") != nil
    }

    func saveAPIKey(_ key: String) {
        _ = KeychainStore.shared.save(key, service: "cn.nastune.lx", account: "apikey")
    }

    /// 用户运行时导入音源脚本（绝不内置在线下载，App Store 2.5.2）
    func importScript(_ text: String) {
        _ = KeychainStore.shared.save(text, service: "cn.nastune.lx", account: "script")
    }

    var hasImportedScript: Bool {
        KeychainStore.shared.readString(service: "cn.nastune.lx", account: "script") != nil
    }
    #endif

    func saveNASPassword(_ password: String) {
        _ = KeychainStore.shared.saveNASPassword(password, account: nasAccount)
        applyConfiguration()
    }

    func applyConfiguration() {
        AppServices.shared.applyConfiguration(synologyConfig)
    }

    private func persist() {
        defaults.set(nasHost, forKey: Key.host)
        defaults.set(nasAccount, forKey: Key.account)
        defaults.set(webDAVPort, forKey: Key.webDAVPort)
        defaults.set(musicRoot, forKey: Key.musicRoot)
        defaults.set(downloadFolder, forKey: Key.downloadDir)
        defaults.set(writableAccount, forKey: Key.writable)
        defaults.set(defaultQuality.rawValue, forKey: Key.quality)
        defaults.set(defaultDestination.rawValue, forKey: Key.destination)
        defaults.set(themeMode.rawValue, forKey: Key.theme)
        defaults.set(thirdPartyDownloadConfirmed, forKey: Key.rights)
        defaults.set(carPlayOnlyDownloaded, forKey: Key.carPlayOnly)
        defaults.set(transportMode.rawValue, forKey: Key.transport)
        defaults.set(autoSwitchSource, forKey: Key.autoSwitch)
        applyConfiguration()
    }
}
