import SwiftUI
import Combine
import UniformTypeIdentifiers

// MARK: ④ 设置：inset 分组 / 音源管理 / 健康状态 / 下载与归档
struct SettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var downloads: DownloadManager

    @State private var password = ""
    @State private var apiKey = ""
    @State private var scriptText = ""
    @State private var showImporter = false
    @State private var message: String?

    private var allowedTypes: [UTType] { [.plainText, .text] }

    var body: some View {
        List {
            Section("外观") {
                Picker("主题模式", selection: $settings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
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
                    Task { await library.refresh() }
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
            } footer: {
                Text("播放流走 WebDAV（原生 Range），索引走 File Station 自建。Audio Station 仅作可选增强，不依赖其私有 Web API。")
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
                SecureField("API Key（仅存 Keychain，绝不入仓）", text: $apiKey)
                    .textInputAutocapitalization(.never)
                Button("保存 API Key") {
                    guard !apiKey.isEmpty else { return }
                    settings.saveAPIKey(apiKey)
                    apiKey = ""
                    message = "API Key 已存入 Keychain"
                }
                .foregroundColor(NT.brand)

                Button("导入音源脚本 (.js)") { showImporter = true }
                    .foregroundColor(NT.brand)

                TextEditor(text: $scriptText)
                    .frame(height: 88)
                    .font(.system(size: 11, design: .monospaced))
                Button("保存粘贴的脚本") {
                    guard !scriptText.isEmpty else { return }
                    settings.importScript(scriptText)
                    message = "脚本已保存到 Keychain（运行时导入，不从网络下载）"
                }
                .foregroundColor(NT.brand)

                HStack {
                    Text("API Key")
                    Spacer()
                    Text(settings.hasAPIKey ? "已设置" : "未设置")
                        .foregroundColor(settings.hasAPIKey ? NT.ink2 : NT.amber)
                }
                HStack {
                    Text("音源脚本")
                    Spacer()
                    Text(settings.hasImportedScript ? "已导入" : "未导入")
                        .foregroundColor(settings.hasImportedScript ? NT.ink2 : NT.amber)
                }
            } header: {
                Text("音源管理")
            } footer: {
                Text("音源脚本必须符合 App Store 2.5.2：随二进制打包或用户运行时自行导入，绝不在线下载执行。App Store 版会彻底移除本模块。")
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
                HStack { Text("版本"); Spacer(); Text("0.1.0 · iOS 16+").foregroundColor(NT.ink3) }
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
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: allowedTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    scriptText = text
                    settings.importScript(text)
                    message = "脚本已导入"
                } else {
                    message = "无法读取脚本文件"
                }
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .ntOpenSettings)) { _ in
            // 预留：iPhone 上由外部触发切换到设置 Tab
        }
    }

    private func healthText(_ state: HealthState) -> String {
        switch state {
        case .healthy:  return "正常"
        case .degraded: return "降级"
        case .offline:  return "不可用"
        }
    }
}
