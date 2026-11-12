import SwiftUI

// MARK: - NAS 曲库「长按平台菜单」入口（v3.3.4）
//
// 主页 / 精选 / 歌单三个页面长按标题会弹出平台切换菜单（confirmationDialog），
// 菜单里原本只列在线音源平台（网易云 / QQ / 酷狗 / 汽水 / B 站），切换后
// 当前页面主体内容会整块重拉。NAS 曲库不是一个「在线平台」——它是局域网
// 私有曲库，有自己独立的整页视图（文件夹 / 全部歌曲、封面、连接诊断）。
//
// 因此这里只把 NAS 作为菜单里的一个**跳转入口**：点击后打开 NASView，
// 不参与 source 切换，也不给 SearchProvider / LibraryProvider 增加 case，
// 彻底避免污染全工程的平台枚举与后端「启用平台」下发链路。
//
// sheet 统一挂在 RootView 顶层，四个菜单只负责调用 NASLibraryPresenter.open()：
//   1) 避免每个页面各挂一份 sheet；
//   2) 绕开 confirmationDialog dismiss 与 sheet present 的时序冲突（点了没反应）。
//
// 注意：confirmationDialog 运行时只识别标准 Button / Text 等控件，
// 把菜单项包成自定义 View 在部分系统上不会被转成菜单项。因此四个菜单
// 一律内联标准 Button，只共享下面 NASLibraryMenu 里的标题 / 图标计算。

/// 全局唯一的曲库页呈现开关。菜单项点击后，等 confirmationDialog 收起再置位。
final class NASLibraryPresenter: ObservableObject {
    static let shared = NASLibraryPresenter()

    @Published var showLibrary = false
    private init() {}

    func open() {
        // confirmationDialog 的 Button 触发时弹窗正在 dismiss；同一 runloop
        // 直接 present 另一个 sheet，在 iOS 16 / 17 上偶发被吞掉。延后一拍，
        // 让弹窗先收起，保证点按必定有响应。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.showLibrary = true
        }
    }
}

/// 菜单项标题与图标：未配置显示「去连接」引导，已配置显示「NAS 曲库」。
/// 与其它在线平台项在文案前缀和图标上明显区分，不会被误认为「又一个平台」。
///
/// 这里刻意只读非隔离的 `NASConnection.load()`（纯 UserDefaults），不访问
/// `@MainActor` 的 `NASService.shared`——confirmationDialog 的 actions 是非隔离
/// 闭包，读取主线程隔离属性在严格并发下会报错。实时连接状态 / 曲目数 / 诊断
/// 本来就在打开后的曲库页内展示，菜单项作为跳转入口无需重复。
enum NASLibraryMenu {
    static var title: String {
        NASConnection.load().isValid ? "NAS 曲库" : "NAS 曲库 · 去连接"
    }

    static var icon: String {
        NASConnection.load().isValid
            ? "externaldrive.connected.to.line.below"
            : "externaldrive.badge.plus"
    }
}
