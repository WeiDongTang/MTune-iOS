import Foundation
import Network

// MARK: - 全局网络状态（v2.2 新增）
/// 说明 iOS 机制：系统没有「首次启动统一申请网络权限」的弹窗。
///  - 公网访问（第三方音源、脚本 URL）不需要用户授权；
///  - 只有访问局域网地址（群晖 NAS 内网 IP）时，系统才弹「本地网络」权限；
///  - 因此本类做两件事：① 用 NWPathMonitor 持续反馈可达性 ② 首次启动时主动触发一次
///    本地网络权限探测，让弹窗在引导阶段出现，而不是等到用户填 NAS 才突然弹出。
@MainActor
final class NetworkMonitor: ObservableObject {

    @Published private(set) var isReachable: Bool = true
    @Published private(set) var isCellularOnly: Bool = false
    @Published private(set) var isConstrained: Bool = false   // 低数据模式
    @Published private(set) var interfaceSummary: String = "检测中"
    @Published private(set) var didTriggerLocalNetworkPrompt = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "cn.nastune.network-monitor")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let reachable = path.status == .satisfied
            let cellular = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let constrained = path.isConstrained
            let summary = Self.describe(path)
            Task { @MainActor in
                self?.isReachable = reachable
                self?.isCellularOnly = cellular
                self?.isConstrained = constrained
                self?.interfaceSummary = summary
            }
        }
        monitor.start(queue: queue)
    }

    // 生命周期跟随 App，NWPathMonitor 常驻即可；不在 deinit 访问隔离属性（Swift 6 兼容）

    /// 供 UI 展示的一行状态文案
    var statusText: String {
        if !isReachable { return "无网络连接" }
        if isCellularOnly { return "仅蜂窝数据" }
        if isConstrained { return "已连接 · 低数据模式" }
        return "已连接 · \(interfaceSummary)"
    }

    /// 是否应在顶部显示非阻塞提示
    var shouldShowBanner: Bool { !isReachable || isCellularOnly }

    var bannerText: String {
        !isReachable
            ? "当前无网络连接：群晖与第三方音源都无法加载。请检查 Wi-Fi / 蜂窝数据，或到系统「设置 → 无线数据」确认已允许 NasTune 联网。"
            : "当前仅使用蜂窝数据：在线播放与下载可能产生流量，建议连接 Wi-Fi。"
    }

    /// nonisolated：pathUpdateHandler 在专用队列回调，不能调用 @MainActor 隔离成员
    nonisolated private static func describe(_ path: NWPath) -> String {
        var parts: [String] = []
        if path.usesInterfaceType(.wifi) { parts.append("Wi-Fi") }
        if path.usesInterfaceType(.cellular) { parts.append("蜂窝") }
        if path.usesInterfaceType(.wiredEthernet) { parts.append("以太网") }
        if path.usesInterfaceType(.loopback) { parts.append("本机") }
        return parts.isEmpty ? "其他" : parts.joined(separator: " / ")
    }
}

// MARK: - 本地网络权限主动触发
/// iOS 14+ 在 App 首次访问局域网时弹出「本地网络」权限（NSLocalNetworkUsageDescription）。
/// 用一次极轻量的 Bonjour 浏览把弹窗提前到引导阶段；不连接、不传输任何数据。
/// 注意：需要 Info.plist 声明 NSBonjourServices，否则浏览会被系统直接拒绝且不会弹权限。
final class LocalNetworkProbe: NSObject, NetServiceBrowserDelegate, @unchecked Sendable {

    static let shared = LocalNetworkProbe()

    private var browser: NetServiceBrowser?
    private var onFinish: (() -> Void)?

    /// 触发一次本地网络权限探测。completion 在浏览启动后回调（不代表用户已授权）。
    func trigger(completion: (() -> Void)? = nil) {
        onFinish = completion
        let serviceBrowser = NetServiceBrowser()
        browser = serviceBrowser
        serviceBrowser.delegate = self
        // 浏览 _http._tcp 会令系统判定 App 需要访问本地网络 → 弹出授权
        serviceBrowser.searchForServices(ofType: "_http._tcp.", inDomain: "local.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.stop()
        }
    }

    private func stop() {
        browser?.stop()
        browser = nil
        let callback = onFinish
        onFinish = nil
        callback?()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // 未声明 NSBonjourServices 或用户拒绝本地网络时走这里；不视为致命错误
    }

    func netServiceBrowser(_ browser: NetServiceBrowser,
                           didFind service: NetService, moreComing: Bool) {
        // 只用于触发权限，不消费发现结果
    }
}
