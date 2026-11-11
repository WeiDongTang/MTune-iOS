import SwiftUI

// MARK: - 首次启动引导（v2.2 新增）
/// 目标：解决「打开 App 没有任何网络/权限说明，先添加第三方音源时毫无反馈」。
/// 诚实说明 iOS 机制：公网访问无需授权，只有访问局域网 NAS 才会弹「本地网络」权限。
struct OnboardingView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var network: NetworkMonitor
    @AppStorage("nt.onboarding.completed") private var completed = false
    @Environment(\.dismiss) private var dismiss

    @State private var didTrigger = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "network")
                            .font(.system(size: 30))
                            .foregroundColor(NT.brand)
                            .frame(width: 46)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("NasTune 需要联网").font(.ntTitle)
                            Text("两类用途，权限机制不同")
                                .font(.ntCap).foregroundColor(NT.ink2)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    usageRow(icon: "globe", title: "第三方音源 / 脚本 URL",
                             detail: "访问公网。iOS 上公网访问不需要权限弹窗，因此添加音源时不会弹出提示。",
                             badge: "无需授权")
                    usageRow(icon: "externaldrive.connected.to.line.below",
                             title: "群晖 NAS（局域网）",
                             detail: "访问 192.168.x.x 等内网地址时，系统会弹出「本地网络」权限，请点「允许」，否则无法连接 NAS。",
                             badge: "需本地网络权限")
                } header: {
                    Text("网络用途")
                } footer: {
                    Text("iOS 没有「首次启动统一申请网络权限」的弹窗，也没有 App 可主动申请的上网授权；能申请的只有「本地网络」权限。若曾在系统设置里关闭过 NasTune 的无线数据，请到「设置 → 无线数据」重新开启。")
                }

                Section {
                    HStack {
                        Image(systemName: network.isReachable ? "wifi" : "wifi.slash")
                            .foregroundColor(network.isReachable ? NT.brand : NT.amber)
                        Text("当前网络")
                        Spacer()
                        Text(network.statusText)
                            .font(.ntCap)
                            .foregroundColor(network.isReachable ? NT.ink2 : NT.amber)
                    }
                    Button {
                        LocalNetworkProbe.shared.trigger { didTrigger = true }
                    } label: {
                        Label(didTrigger ? "已发起本地网络权限申请" : "现在申请本地网络权限",
                              systemImage: didTrigger ? "checkmark.circle" : "hand.raised")
                    }
                    .foregroundColor(NT.brand)
                    .disabled(didTrigger)
                } header: {
                    Text("权限与状态")
                } footer: {
                    Text("点击后系统会弹出「NasTune 想要查找并连接到您本地网络上的设备」。若未弹出，通常是已经授权过，或需要在系统设置中手动开启。")
                }

                Section {
                    Button {
                        // 只置 completed 让 fullScreenCover 收起；跳转交由 RootView 处理，
                        // 避免同一事务里既 dismiss 又 post 通知导致的呈现时序竞争。
                        completed = true
                        NotificationCenter.default.post(name: .ntOpenSettings, object: nil)
                    } label: {
                        Label("去连接群晖 NAS", systemImage: "externaldrive.badge.plus")
                    }
                    .foregroundColor(NT.brand)

                    #if !NASTUNE_APPSTORE
                    Button {
                        completed = true
                        NotificationCenter.default.post(name: .ntOpenCustomSources, object: nil)
                    } label: {
                        Label("去添加自定义音源", systemImage: "plus.circle")
                    }
                    .foregroundColor(NT.brand)
                    #endif
                } header: {
                    Text("下一步")
                } footer: {
                    Text("也可以稍后在「设置」中完成这两项配置。引导只显示一次，可在设置页重新打开。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("开始使用")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("跳过") {
                        completed = true
                        dismiss()
                    }
                    .foregroundColor(NT.ink2)
                }
            }
        }
    }

    private func usageRow(icon: String, title: String, detail: String, badge: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundColor(NT.ink2)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.ntSub.weight(.semibold)).foregroundColor(NT.ink)
                Text(detail).font(.ntCap).foregroundColor(NT.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                StatusChip(text: badge, style: .dashed)
            }
        }
        .padding(.vertical, 4)
    }
}

extension Notification.Name {
    static let ntOpenCustomSources = Notification.Name("nt.open.customSources")
}
