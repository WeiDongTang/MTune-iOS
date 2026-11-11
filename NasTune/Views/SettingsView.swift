import SwiftUI

// MARK: ④ 设置：外观 / 群晖连接（三通道）/ 网络与权限 / 下载归档 / 音源 / 车载
struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var network: NetworkMonitor

    @State private var password = ""
    @State private var message: String?
    @State private var showOnboarding = false
    @State private var activeTransport: ActiveSynologyTransport = .unknown
    @State private var transportNote = "尚未执行通道探测。"

    var body: some View {
        List {
            Section {
                Picker("主题模式", selection: $settings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            } header: {
                Text("外观")
            } footer: {
                Text("深色 / 浅色为两套独立色板，切换后整个 App（含全屏播放器）即时生效；「跟随系统」随系统外观自动变化。")
            }

            Section {
                TextField("https://nas.example.com:5001", text: $settings.nasHost)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("只读账号（仅授权 /music）", text: $settings.nasAccount)
                    .textInputAutocapitalization(.never)
                SecureField("密码（仅存 Keychain）", text: $password)
                Button("保存密码") {
                    guard !password.isEmpty else { return }
                    settings.saveNASPassword(password)
                    password = ""
                    message = "密码已存入 Keychain"
                    Task { await library.refresh(); await refreshTransport() }
                }
                .foregroundColor(NT.brand)
                HStack {
                    Text("WebDAV 端口")
                    Spacer()
                    Text("\(settings.webDAVPort)").foregroundColor(NT.ink3)
                }
                Stepper("调整端口", value: $settings.webDAVPort, in: 1...65535)
                    .labelsHidden()
                TextField("音乐根目录", text: $settings.musicRoot)
                    .textInputAutocapitalization(.never)
                HStack {
                    Text("连接状态")
                    Spacer()
                    Text(settings.isConfigured ? "已配置" : "待配置")
                        .foregroundColor(settings.isConfigured ? NT.ink2 : NT.amber)
                }
            } header: {
                Text("群晖 NAS 连接")
            }

            Section {
                Picker("连接方式", selection: $settings.transportMode) {
                    ForEach(SynologyTransportMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .onChange(of: settings.transportMode) { _ in
                    Task { await library.refresh(); await refreshTransport() }
                }
                HStack {
                    Text("当前生效通道")
                    Spacer()
                    Text(activeTransport.rawValue)
                        .font(.ntCap)
                        .foregroundColor(activeTransport == .unavailable ? NT.amber : NT.ink2)
                }
                Text(settings.transportMode.detail)
                    .font(.ntCap2).foregroundColor(NT.ink3)
                Text(transportNote)
                    .font(.ntCap2).foregroundColor(NT.ink3)
                Button("重新探测通道") {
                    Task { await refreshTransport(forceScan: true) }
                }
                .foregroundColor(NT.brand)
            } header: {
                Text("连接方式（可切换，不必依赖 WebDAV）")
            } footer: {
                Text("Audio Station 的 SYNO.AudioStation.* 属非官方接口：需安装并启用套件，DSM 升级后可能变化，且新增文件需手动重建索引。WebDAV 通道不依赖套件，上传后重扫目录即可立即可见。")
            }

            Section {
                HStack {
                    Image(systemName: network.isReachable ? "wifi" : "wifi.slash")
                        .foregroundColor(network.isReachable ? NT.brand : NT.amber)
                    Text("网络状态")
                    Spacer()
                    Text(network.statusText).font(.ntCap).foregroundColor(NT.ink2)
                }
                Button {
                    LocalNetworkProbe.shared.trigger { message = "已发起本地网络权限申请" }
                } label: {
                    Label("重新申请本地网络权限", systemImage: "hand.raised")
                }
                .foregroundColor(NT.brand)
                Button {
                    showOnboarding = true
                } label: {
                    Label("重新查看首次启动引导", systemImage: "questionmark.circle")
                }
                .foregroundColor(NT.brand)
            } header: {
                Text("网络与权限")
            } footer: {
                Text("iOS 没有「首次启动统一申请上网权限」的弹窗：公网访问（第三方音源）无需授权，只有访问局域网 NAS 才会弹「本地网络」权限。若无法联网，请到系统「设置 → 无线数据」确认已允许 NasTune。")
            }

            Section {
                Picker("默认音质", selection: $settings.defaultQuality) {
                    ForEach(MusicQuality.allCases) { q in
                        Text(q.label).tag(q)
                    }
                }
                Picker("保存位置", selection: $settings.defaultDestination) {
                    ForEach(DownloadDestination.allCases) { d in
                        Text(d.label).tag(d)
                    }
                }
                TextField("归档目录", text: $settings.downloadFolder)
                    .textInputAutocapitalization(.never)
                TextField("独立可写账号（仅授权归档目录）", text: $settings.writableAccount)
                    .textInputAutocapitalization(.never)
                Toggle("第三方内容下载需显式确认", isOn: $settings.thirdPartyDownloadConfirmed)
            } header: {
                Text("下载与归档")
            } footer: {
                Text("回写群晖使用官方 SYNO.FileStation.Upload；overwrite=false，重名走重复扫描，绝不静默覆盖。上传后重扫目录即可在 App 内立即可见。")
            }

            #if !NASTUNE_APPSTORE
            Section {
                Button {
                    NotificationCenter.default.post(name: .ntOpenCustomSources, object: nil)
                } label: {
                    HStack {
                        Label("自定义源管理", systemImage: "square.stack.3d.up")
                        Spacer()
                        Text("\(CustomSourceStore.shared.sources.count) 个源")
                            .font(.ntCap).foregroundColor(NT.ink3)
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(NT.ink3)
                    }
                }
                .foregroundColor(NT.brand)

                HStack {
                    Text("运行时已装载")
                    Spacer()
                    Text("\(AppServices.shared.lxRuntime.loadedSourceNames.count) 个脚本")
                        .font(.ntCap)
                        .foregroundColor(AppServices.shared.lxRuntime.hasLoadedScripts ? NT.ink2 : NT.amber)
                }
            } header: {
                Text("音源管理")
            } footer: {
                Text("音源以脚本链接形式导入：粘贴脚本 URL 或选择本地 .js 即可。卡密等凭据写在脚本内部、由脚本自己携带，App 不需要也不提供单独的 API Key 输入框。脚本只存本机沙盒；App Store 版编译期移除本模块。")
            }

            Section {
                Toggle("启用在线搜索", isOn: $settings.onlineSearchEnabled)
                TextField("搜索接口地址（留空用默认）", text: $settings.onlineSearchBaseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("恢复默认接口") {
                    settings.onlineSearchBaseURL = ""
                    message = "已恢复默认搜索接口"
                }
                .foregroundColor(NT.brand)
            } header: {
                Text("在线搜索")
            } footer: {
                Text("LX Music 自定义源协议只负责「歌曲 ID → 播放链接」，不提供搜索；你给的演示服务也没有搜索端点（已实测 /search 等全部 404）。因此曲库搜索由这里另接的公开接口提供，播放仍复用你导入的音源脚本。默认接口目前仅支持网易云，可换成支持多平台的同类服务；此功能与音源脚本相互独立，可单独关闭。")
            }

            Section("音源健康") {
                Button("刷新健康状态") {
                    Task { await library.refreshHealth() }
                }
                .foregroundColor(NT.brand)
                ForEach(Array(library.health.keys).sorted { $0.rawValue < $1.rawValue }, id: \.self) { sid in
                    if let h = library.health[sid] {
                        HStack {
                            SourcePill(source: sid)
                            Spacer()
                            Text(healthText(h.state))
                                .font(.ntCap2)
                                .foregroundColor(h.state == .healthy ? NT.ink2 : NT.amber)
                        }
                    }
                }
            }
            #endif

            Section("车载与系统") {
                Toggle("CarPlay 仅展示已下载内容", isOn: $settings.carPlayOnlyDownloaded)
                Text("音频类 CarPlay 需 com.apple.developer.carplay-audio entitlement（Apple 审批，约 1–2 周），免费 Personal Team 签名不可用；CarPlay 模拟器无需 entitlement，可先行开发。")
                    .font(.ntCap2)
                    .foregroundColor(NT.ink3)
            }

            Section("关于") {
                HStack { Text("版本"); Spacer(); Text("0.3.0 · iOS 16+").foregroundColor(NT.ink3) }
                HStack { Text("分发"); Spacer(); Text("未签名 / Sideload").foregroundColor(NT.ink3) }
                Text("鸣谢 LX Music 及自定义音源脚本作者。第三方内容仅供个人使用。")
                    .font(.ntCap2)
                    .foregroundColor(NT.ink3)
            }

            if let message = message {
                Section {
                    Text(message).font(.ntCap2).foregroundColor(NT.brand)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.large)
        .sheet(isPresented: $showOnboarding) {
            OnboardingView()
                .environmentObject(settings)
                .environmentObject(network)
        }
        .task { await refreshTransport() }
    }

    /// 读取当前实际生效通道（自动模式会真实探测 Audio Station 并降级）
    private func refreshTransport(forceScan: Bool = false) async {
        let client = AppServices.shared.synologyClient
        if forceScan {
            await client.resolveTransport()
        }
        activeTransport = client.activeTransport
        transportNote = client.transportNote
    }

    private func healthText(_ state: HealthState) -> String {
        switch state {
        case .healthy:  return "正常"
        case .degraded: return "降级"
        case .offline:  return "不可用"
        }
    }
}
