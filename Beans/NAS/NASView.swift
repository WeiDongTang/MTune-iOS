import SwiftUI

// MARK: - NAS 曲库主视图（作为 sheet / NavigationStack 页面呈现）
struct NASView: View {
    @EnvironmentObject private var player: PlayerManager
    @StateObject private var nas = NASService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showSettings = false
    @State private var searchText = ""
    @State private var diagnosticsExpanded = false

    private var filtered: [NASItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return nas.items }
        return nas.items.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !nas.connection.isValid {
                    emptyConfig
                } else if nas.items.isEmpty {
                    emptyLibrary
                } else {
                    libraryList
                }
            }
            .navigationTitle("NAS 曲库")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索曲库")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            Task { await nas.refresh() }
                        } label: {
                            if nas.isLoading { ProgressView() }
                            else { Image(systemName: "arrow.clockwise") }
                        }
                        .disabled(nas.isLoading)
                        .accessibilityLabel("刷新曲库")
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                        }
                        .accessibilityLabel("NAS 连接设置")
                    }
                }
            }
            .sheet(isPresented: $showSettings) { NASSettingsView() }
            .task {
                if nas.connection.isValid && nas.items.isEmpty {
                    await nas.connect()
                }
            }
        }
    }

    // MARK: - 子视图

    private var emptyConfig: some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.badge.plus")
                .font(.system(size: 52)).foregroundStyle(.secondary)
            Text("连接你的 NAS")
                .font(.title3.bold())
            Text("支持群晖、飞牛 NAS，以及 OpenSubsonic / Subsonic 通用协议（含飞牛音桥、Navidrome 等）。")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 32)
            Button {
                showSettings = true
            } label: {
                Text("设置连接").bold()
                    .padding(.horizontal, 28).padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyLibrary: some View {
        ScrollView {
            VStack(spacing: 16) {
                if nas.isLoading {
                    ProgressView()
                    Text("正在连接 NAS 并扫描曲库…").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 48)).foregroundStyle(.secondary)
                    Text("曲库为空").font(.title3.bold())

                    // 四态可操作提示：不再笼统显示「曲库为空」
                    VStack(spacing: 6) {
                        Text(emptyHintTitle).font(.subheadline.bold())
                            .multilineTextAlignment(.center)
                        Text(emptyHintDetail).font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        if let err = nas.lastError {
                            Text(err).font(.caption2)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .padding(.horizontal, 28)

                    HStack(spacing: 12) {
                        Button("重新扫描") { Task { await nas.refresh() } }
                            .buttonStyle(.borderedProminent)
                        Button("连接设置") { showSettings = true }
                            .buttonStyle(.bordered)
                    }
                }

                diagnosticsSection
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    private var emptyHintTitle: String {
        if nas.lastError != nil { return "连接或列库未成功" }
        switch nas.connection.provider {
        case .synology:
            return nas.activeChannel == .webdav ? "WebDAV 目录下没有找到歌曲" : "Audio Station 返回 0 首"
        case .feiniu:
            return "飞牛曲库返回 0 首"
        case .subsonic:
            return "OpenSubsonic 返回 0 首"
        }
    }

    private var emptyHintDetail: String {
        if nas.lastError != nil {
            return "上面是服务端返回的原始错误。请展开下方「连接诊断」确认通道与地址，或点「连接设置」调整后重新扫描。"
        }
        switch nas.connection.provider {
        case .synology:
            if nas.activeChannel == .webdav {
                return "当前走 WebDAV 通道，扫描目录是 \(nas.connection.musicRoot)。若音乐不在这个目录，请到「连接设置」修改「音乐根目录」；也可切换为「自动 / Audio Station」通道后重扫。"
            }
            return "请确认 DSM 已安装并启用 Audio Station、该账号已获套件授权，且套件内已完成媒体索引。也可在「连接设置」里切换到 WebDAV 通道重试。"
        case .feiniu:
            return "请确认飞牛已安装「音乐」应用、应用内已完成曲库扫描，且登录的是有音乐权限的账号。也可改用 OpenSubsonic（音桥）通用协议。"
        case .subsonic:
            return "请确认服务端已建立曲库索引、接口路径 \(nas.connection.subsonicBasePath) 正确，且账号具备浏览权限。"
        }
    }

    private var libraryList: some View {
        List {
            Section {
                channelBanner
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section {
                ForEach(filtered) { item in
                    NASRow(item: item) {
                        play(item, in: filtered)
                    }
                }
            } header: {
                Text("共 \(filtered.count) 首")
            }

            Section {
                diagnosticsSection
            }

            if let err = nas.lastError {
                Section {
                    Text(err).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await nas.refresh() }
    }

    /// 常驻可折叠「连接诊断」：服务类型 / 脱敏地址 / 通道 / 扫描范围 / 首数 / 耗时 / 来源 / 原始错误。
    private var diagnosticsSection: some View {
        DisclosureGroup(isExpanded: $diagnosticsExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                diagRow("服务类型", nas.diagnostics.providerTitle)
                diagRow("连接地址", nas.diagnostics.hostDisplay)
                diagRow("当前通道", nas.diagnostics.channel)
                diagRow("扫描范围", nas.diagnostics.scanPath)
                diagRow("本次读取", "\(nas.diagnostics.scannedCount) 首")
                diagRow("扫描耗时", nas.diagnostics.durationText)
                diagRow("扫描时间", nas.diagnostics.scannedAtText)
                diagRow("数据来源", nas.diagnostics.source)
                if let err = nas.diagnostics.lastError {
                    diagRow("原始错误", err)
                }
                Text(nas.diagnostics.channelNote)
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("诊断信息仅保留地址与端口，不含账号、密码或任何会话凭据。")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 6)
        } label: {
            Label("连接诊断", systemImage: "stethoscope")
                .font(.subheadline)
        }
    }

    private func diagRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Text(value).font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var channelBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: nas.activeChannel == .unavailable ? "exclamationmark.triangle" : "checkmark.circle")
                .foregroundStyle(nas.activeChannel == .unavailable ? .red : .green)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前通道：\(nas.activeChannel.rawValue)")
                    .font(.subheadline.bold())
                Text(nas.channelNote)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    // MARK: - 播放

    private func play(_ item: NASItem, in context: [NASItem]) {
        let songs = context.map { $0.asSong() }
        guard let idx = context.firstIndex(of: item) else { return }
        player.play(songs: songs, startAt: idx)
    }
}

// MARK: - 曲目行
private struct NASRow: View {
    let item: NASItem
    let onTap: () -> Void

    private var badge: String? {
        switch item.kind {
        case .audioStation: return "AS"
        case .feiniu: return "FN"
        case .subsonic: return "SS"
        case .file: return nil
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.system(size: 18))
                    .frame(width: 38, height: 38)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.body).lineLimit(1)
                    Text("\(item.artist) · \(item.album)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let badge {
                    Text(badge).font(.caption2.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
    }
}

// MARK: - NAS 连接设置（v3.1：三种服务类型）
struct NASSettingsView: View {
    @StateObject private var nas = NASService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var provider: NASProvider = .synology
    @State private var host = ""
    @State private var account = ""
    @State private var password = ""
    @State private var webDAVPort = "5006"
    @State private var musicRoot = "/music"
    @State private var channel: NASChannel = .auto
    @State private var feiniuPort = "5666"
    @State private var subsonicBasePath = "/rest"
    @State private var subsonicPlaintextPassword = false
    @State private var useHTTPSForWebDAV = true
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                // 服务类型
                Section {
                    Picker("服务类型", selection: $provider) {
                        ForEach(NASProvider.allCases) { p in
                            Text(p.title).tag(p)
                        }
                    }
                    Text(provider.detail)
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("NAS 服务类型")
                } footer: {
                    Text("群晖 DSM 私有接口在部分版本会返回 402（权限被拒绝）。若登录正常却无法列库，请改用 WebDAV 通道或 OpenSubsonic 通用协议。")
                }

                // 通用连接信息
                Section {
                    TextField(provider.hostPlaceholder, text: $host)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("账号", text: $account).textInputAutocapitalization(.never)
                    SecureField("密码（存 Keychain）", text: $password)
                    if nas.hasPassword {
                        Text("已保存密码，留空则保持不变")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("连接地址与账号")
                } footer: {
                    Text(connectionHint)
                }

                // 群晖专属
                if provider == .synology {
                    Section {
                        Picker("播放通道", selection: $channel) {
                            ForEach(NASChannel.allCases) { ch in
                                Text(ch.title).tag(ch)
                            }
                        }
                        Text(channel.detail)
                            .font(.caption).foregroundStyle(.secondary)
                    } header: {
                        Text("群晖播放通道")
                    }
                    Section {
                        TextField("WebDAV 端口", text: $webDAVPort).keyboardType(.numberPad)
                        TextField("音乐根目录", text: $musicRoot)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle("WebDAV 使用 HTTPS", isOn: $useHTTPSForWebDAV)
                    } header: {
                        Text("WebDAV / File Station（此通道或自动降级时使用）")
                    } footer: {
                        Text("Audio Station 通道无需这些参数；音乐根目录填共享文件夹内的绝对路径，如 /music。")
                    }
                }

                // 飞牛原生专属
                if provider == .feiniu {
                    Section {
                        TextField("音乐网关端口", text: $feiniuPort).keyboardType(.numberPad)
                    } header: {
                        Text("飞牛音乐网关")
                    } footer: {
                        Text("默认 5666。飞牛原生接口为非公开接口，若连接失败请改用下方的 OpenSubsonic 通用协议（在飞牛上部署「音桥」后即可使用）。")
                    }
                }

                // OpenSubsonic 专属
                if provider == .subsonic {
                    Section {
                        TextField("接口路径", text: $subsonicBasePath)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Toggle("使用明文密码认证", isOn: $subsonicPlaintextPassword)
                    } header: {
                        Text("OpenSubsonic / Subsonic")
                    } footer: {
                        Text("接口路径通常为 /rest。默认用 MD5(password+salt) token 认证（更安全）；仅当服务端不支持时才开启明文密码，且务必配合 HTTPS 或可信局域网。")
                    }
                }

                if let err = nas.lastError {
                    Section {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    } header: { Text("状态") }
                }

                Section {
                    Button(role: .destructive) {
                        nas.clear()
                        host = ""; account = ""; password = ""
                        provider = .synology; channel = .auto
                    } label: { Text("断开并清除凭据") }
                }
            }
            .navigationTitle("NAS 连接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        save()
                    } label: {
                        if testing { ProgressView() } else { Text("保存并连接").bold() }
                    }
                    .disabled(testing || host.trimmingCharacters(in: .whitespaces).isEmpty || account.isEmpty)
                }
            }
            .onAppear(perform: load)
        }
    }

    private var connectionHint: String {
        switch provider {
        case .synology:
            return "填 DSM 地址（含端口，如 :5001）。建议使用 HTTPS。访问局域网 NAS 时，iOS 首次会弹出「本地网络」权限请求。"
        case .feiniu:
            return "填飞牛 NAS 地址（可不带端口，端口在下方单独设置）。需已安装并登录过飞牛「音乐」应用。"
        case .subsonic:
            return "填 Subsonic 服务地址（含端口，如音桥默认 :14040）。账号密码为 Subsonic 服务端配置，不一定等于 NAS 系统账号。"
        }
    }

    private func load() {
        let c = nas.connection
        provider = c.provider
        host = c.host
        account = c.account
        webDAVPort = String(c.webDAVPort)
        musicRoot = c.musicRoot
        channel = c.channel
        feiniuPort = String(c.feiniuPort)
        subsonicBasePath = c.subsonicBasePath
        subsonicPlaintextPassword = c.subsonicPlaintextPassword
        useHTTPSForWebDAV = c.useHTTPSForWebDAV
    }

    private func save() {
        testing = true
        var c = nas.connection
        c.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        c.account = account.trimmingCharacters(in: .whitespacesAndNewlines)
        c.webDAVPort = Int(webDAVPort) ?? 5006
        c.musicRoot = musicRoot.isEmpty ? "/music" : musicRoot
        c.channel = channel
        c.useHTTPSForWebDAV = useHTTPSForWebDAV
        c.provider = provider
        c.feiniuPort = Int(feiniuPort) ?? 5666
        c.subsonicBasePath = subsonicBasePath.isEmpty ? "/rest" : subsonicBasePath
        c.subsonicPlaintextPassword = subsonicPlaintextPassword
        nas.save(connection: c, password: password)
        Task {
            await nas.connect()
            await MainActor.run {
                testing = false
                if nas.lastError == nil { dismiss() }
            }
        }
    }
}

// MARK: - NASItem → Song 映射
extension NASItem {
    /// 复用 Beans 的 Song 模型，让 NAS 曲目走完整的播放页 / mini 条 / 队列 / CarPlay / 锁屏。
    /// 不加 SongSource case：source 借用 .netease，靠 nasItem 字段在 loadCurrent 里拦截。
    func asSong() -> Song {
        Song(id: stableSongID,
             name: title,
             artists: artist,
             album: album,
             coverURL: nil,
             duration: duration,
             source: .netease,
             fee: 0,
             nasItem: self)
    }
}
