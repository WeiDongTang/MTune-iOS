import SwiftUI

// MARK: - 群晖曲库主视图（作为 sheet / NavigationStack 页面呈现）
struct NASView: View {
    @EnvironmentObject private var player: PlayerManager
    @StateObject private var nas = NASService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showSettings = false
    @State private var searchText = ""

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
            .navigationTitle("群晖 NAS")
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
                        .accessibilityLabel("群晖连接设置")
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
            Text("连接你的群晖 NAS")
                .font(.title3.bold())
            Text("支持 Audio Station 与 WebDAV + File Station 两种通道，可随时切换。")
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
        VStack(spacing: 16) {
            if nas.isLoading {
                ProgressView()
                Text("正在连接群晖并扫描曲库…").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Image(systemName: "music.note.list")
                    .font(.system(size: 48)).foregroundStyle(.secondary)
                Text("曲库为空").font(.title3.bold())
                if let err = nas.lastError {
                    Text(err).font(.footnote).foregroundStyle(.red)
                        .multilineTextAlignment(.center).padding(.horizontal, 28)
                } else {
                    Text("点右上角刷新重新扫描，或检查连接设置与通道。")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal, 28)
                }
                Button("重新扫描") { Task { await nas.refresh() } }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

            if let err = nas.lastError {
                Section {
                    Text(err).font(.footnote).foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await nas.refresh() }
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
                if case .audioStation = item.kind {
                    Text("AS").font(.caption2.bold())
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

// MARK: - 连接设置
struct NASSettingsView: View {
    @StateObject private var nas = NASService.shared
    @Environment(\.dismiss) private var dismiss

    @State private var host = ""
    @State private var account = ""
    @State private var password = ""
    @State private var webDAVPort = "5006"
    @State private var musicRoot = "/music"
    @State private var channel: NASChannel = .auto
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://nas.example.com:5001", text: $host)
                        .keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("账号", text: $account).textInputAutocapitalization(.never)
                    SecureField("密码（存 Keychain）", text: $password)
                    if nas.hasPassword {
                        Text("已保存密码，留空则保持不变")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("DSM 连接")
                } footer: {
                    Text("建议使用 HTTPS。访问局域网 NAS 时，iOS 首次会弹出「本地网络」权限请求。")
                }

                Section {
                    Picker("播放通道", selection: $channel) {
                        ForEach(NASChannel.allCases) { ch in
                            Text(ch.title).tag(ch)
                        }
                    }
                    Text(channel.detail)
                        .font(.caption).foregroundStyle(.secondary)
                } header: {
                    Text("通道")
                }

                Section {
                    TextField("WebDAV 端口", text: $webDAVPort).keyboardType(.numberPad)
                    TextField("音乐根目录", text: $musicRoot)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("WebDAV 使用 HTTPS", isOn: Binding(
                        get: { nas.connection.useHTTPSForWebDAV },
                        set: { newValue in
                            var c = nas.connection
                            c.useHTTPSForWebDAV = newValue
                            nas.connection = c
                            c.save()
                        }))
                } header: {
                    Text("WebDAV / File Station（此通道或自动降级时使用）")
                } footer: {
                    Text("Audio Station 通道无需这些参数；音乐根目录填共享文件夹内的绝对路径，如 /music。")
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
                        channel = .auto
                    } label: { Text("断开并清除凭据") }
                }
            }
            .navigationTitle("群晖连接")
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

    private func load() {
        let c = nas.connection
        host = c.host
        account = c.account
        webDAVPort = String(c.webDAVPort)
        musicRoot = c.musicRoot
        channel = c.channel
    }

    private func save() {
        testing = true
        let port = Int(webDAVPort) ?? 5006
        nas.save(host: host, account: account, password: password,
                 webDAVPort: port, musicRoot: musicRoot, channel: channel)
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
    /// 复用 Beans 的 Song 模型，让群晖曲目走完整的播放页 / mini 条 / 队列 / CarPlay / 锁屏。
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
