#if canImport(CarPlay)
import Foundation
import CarPlay

// MARK: - CarPlay 音频类（只用系统模板，层级 ≤ 2，禁止自定义视图）
/// 启用前置条件（本仓库默认不满足，因此本类只是编译占位，不会被系统实例化）：
///  ① Apple 审批的 com.apple.developer.carplay-audio entitlement（免费 Personal Team 不可用）；
///  ② Info.plist 的 UIApplicationSceneManifest 增加
///     CPTemplateApplicationSceneSessionRoleApplication 场景配置；
///  ③ 使用付费开发者账号签名。
/// CarPlay 模拟器不需要 entitlement，可先开发验证。
///
/// 驾驶分心约束：只允许短列表与播控；禁止密钥输入、下载、导出、拖拽排序、任意自定义 UI。
/// 车机只呈现「已下载」内容，失效 / 未下载项不显示。锁屏/控制中心/CarPlay/Siri
/// 都通过 MPNowPlayingInfoCenter + MPRemoteCommandCenter 共享同一份状态（见 AppDelegate）。
final class CarPlaySceneDelegate: NSObject, CPTemplateApplicationSceneDelegate {

    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        interfaceController.setRootTemplate(rootTemplate(), animated: true, completion: nil)
    }

    /// 官方协议：音频类的断开回调为 didDisconnectInterfaceController:
    /// （didDisconnect:from: 仅用于导航类 App；写错会导致回调永不触发）。
    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
    }

    /// 根模板：一张短列表，点击后进入歌曲列表（第二层即为止）
    private func rootTemplate() -> CPTemplate {
        let items: [CPListItem] = [
            CPListItem(text: "已下载", detailText: "群晖与本机内容"),
            CPListItem(text: "最近播放", detailText: nil),
            CPListItem(text: "播放队列", detailText: nil)
        ]
        let section = CPListSection(items: items)
        return CPListTemplate(title: "NasTune", sections: [section])
    }

    /// 第二层：歌曲列表。CPNowPlayingTemplate 由系统自动呈现，不手动 push。
    private func trackListTemplate(tracks: [Track]) -> CPTemplate {
        let items: [CPListItem] = tracks.prefix(12).map { track in
            let item = CPListItem(text: track.title,
                                  detailText: "\(track.artist) · \(track.sourceID.displayName)")
            item.handler = { _, completion in
                NotificationCenter.default.post(
                    name: .ntCarPlayPlay,
                    object: nil,
                    userInfo: ["trackID": track.id]
                )
                completion()
            }
            return item
        }
        return CPListTemplate(title: "歌曲", sections: [CPListSection(items: items)])
    }
}

extension Notification.Name {
    static let ntCarPlayPlay = Notification.Name("nt.carplay.play")
}
#endif
