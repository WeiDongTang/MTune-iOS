import SwiftUI
import UIKit

// MARK: - 浏览方式（v3.3.3）
enum NASBrowseMode: String, CaseIterable, Identifiable {
    case folders = "文件夹"
    case songs = "全部歌曲"
    var id: String { rawValue }
}

// MARK: - NAS 曲库主视图（v2.1.1 重构：常驻 Tab 页面）
/// 布局原则（v2.1.1 build 9 重排）：
///   * 搜索框、连接状态、分段控件全部放进**同一个滚动内容区**，随列表一起滚动，
///     下拉刷新时整体联动，消除此前「搜索框跟随导航栏收缩、下面却固定」的割裂；
///   * 不再使用系统的 .searchable（其下拉时跟随导航栏收缩，与 safeAreaInset
///     固定头部的行为不一致），改为自定义搜索栏作为列表首元素；
///   * 连接状态收为一行紧凑胶囊，点击弹出「连接详情」。
struct NASView: View {
    @EnvironmentObject private var player: PlayerManager
    @StateObject private var nas = NASService.shared

    @State private var showSettings = false
    @State private var showDiagnostics = false
    @State private var searchText = ""
    @State private var browseMode: NASBrowseMode = .folders
    /// 全部歌曲一次最多渲染的行数。几千首一次性塞进 List 是 iOS 17 上
    /// 「进入曲库页慢」的另一主因，这里改为分页增量渲染。
    @State private var visibleCount = 80
    private let pageSize = 100

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [NASItem] {
        guard !query.isEmpty else { return nas.items }
        return nas.items.filter {
            $0.title.localizedCaseInsensitiveContains(query) ||
            $0.artist.localizedCaseInsensitiveContains(query) ||
            $0.album.localizedCaseInsensitiveContains(query)
        }
    }

    private var visibleSongs: [NASItem] { Array(filtered.prefix(visibleCount)) }

    var body: some View {
        NavigationStack {
            Group {
                if !nas.connection.isValid {
                    emptyConfig
                } else if nas.items.isEmpty {
                    emptyLibrary
                } else {
                    mainContent
                }
            }
            .navigationTitle("NAS 曲库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            let songs = nas.items.map { $0.asSong() }
                            guard !songs.isEmpty else { return }
                            player.play(songs: songs, startAt: 0)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .disabled(nas.items.isEmpty)
                        .accessibilityLabel("播放全部")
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
            .sheet(isPresented: $showDiagnostics) { NASDiagnosticsSheet(nas: nas) }
            .task {
                // v3.3.3：缓存解码已搬到后台，冷启动时先等它落地（最多 300ms），
                // 避免误判为空库而重复发起一轮整库网络扫描。
                var waited = 0
                while nas.items.isEmpty && waited < 10 {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    waited += 1
                }
                // v3.3.8：通道探测与整库扫描解耦，无条件执行（幂等 + 连接指纹去重）。
                await nas.probeChannelIfNeeded()
                if nas.connection.isValid && nas.items.isEmpty {
                    await nas.connect()
                }
            }
            .onChange(of: searchText) { _ in visibleCount = 80 }
        }
    }

    // MARK: - 主内容（v2.1.1 build 11 整体重排）
    /// 顶部控制区（搜索 + 分段 + 状态）收为一个紧凑整体；
    /// 内容区套与子文件夹页（NASFolderPage）一致的 insetGrouped 卡片样式，
    /// 根页面与点进文件夹后的页面视觉统一。

    private var mainContent: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                controlHeader

                if browseMode == .folders && query.isEmpty {
                    folderContent
                } else {
                    songsContent
                }
            }
        }
        .refreshable { await nas.refresh() }
    }

    /// 紧凑控制头：搜索框、分段、状态胶囊垂直间距仅 10pt。
    private var controlHeader: some View {
        VStack(spacing: 10) {
            NASSearchBar(text: $searchText)

            Picker("浏览方式", selection: $browseMode) {
                ForEach(NASBrowseMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if nas.connection.isValid {
                Button {
                    showDiagnostics = true
                } label: {
                    NASStatusPill(nas: nas)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    /// 与子文件夹页一致的分组卡片容器（insetGrouped 风格）。
    @ViewBuilder
    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var folderContent: some View {
        let browser = NASFolderBrowser(items: nas.items)
        let entries = browser.entries(at: browser.root)
        VStack(spacing: 6) {
            countHeader("共 \(nas.items.count) 首")
            groupedCard {
                ForEach(entries) { entry in
                    NASFolderEntryRow(entry: entry, items: nas.items, path: browser.root) { item, context in
                        let songs = context.map { $0.asSong() }
                        guard let idx = context.firstIndex(of: item) else { return }
                        player.play(songs: songs, startAt: idx)
                    }
                    Divider()
                        .padding(.leading, 72)
                }
            }
        }
    }

    private var songsContent: some View {
        VStack(spacing: 6) {
            countHeader("共 \(filtered.count) 首")
            groupedCard {
                ForEach(visibleSongs) { item in
                    NASRow(item: item) { play(item, in: filtered) }
                    Divider()
                        .padding(.leading, 70)
                }

                if filtered.count > visibleCount {
                    Button {
                        visibleCount += pageSize
                    } label: {
                        Text("加载更多（还有 \(filtered.count - visibleCount) 首）")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .foregroundStyle(Color.beansAmber)
                }
            }
        }
    }

    private func countHeader(_ text: String) -> some View {
        HStack {
            Text(text)
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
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
                        Button("连接详情") { showDiagnostics = true }
                            .buttonStyle(.bordered)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
        .refreshable { await nas.refresh() }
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

    // MARK: - 播放

    private func play(_ item: NASItem, in context: [NASItem]) {
        let songs = context.map { $0.asSong() }
        guard let idx = context.firstIndex(of: item) else { return }
        player.play(songs: songs, startAt: idx)
    }
}

// MARK: - 自定义搜索栏（随列表一起滚动，替代系统 .searchable）
private struct NASSearchBar: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索曲库", text: $text)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.vertical, 2)
    }
}

// MARK: - 文件夹页（逐级导航）
private struct NASFolderPage: View {
    let items: [NASItem]
    let path: String

    @EnvironmentObject private var player: PlayerManager
    @StateObject private var nas = NASService.shared

    private var browser: NASFolderBrowser { NASFolderBrowser(items: items) }
    private var entries: [NASFolderEntry] { browser.entries(at: path) }
    private var isRoot: Bool { path == NASFolderBrowser(items: items).root }

    var body: some View {
        List {
            Section {
                ForEach(entries) { entry in
                    NASFolderEntryRow(entry: entry, items: items, path: path) { item, context in
                        let songs = context.map { $0.asSong() }
                        guard let idx = context.firstIndex(of: item) else { return }
                        player.play(songs: songs, startAt: idx)
                    }
                }
            } header: {
                Text(isRoot ? "共 \(items.count) 首" : "\(entries.count) 项")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(isRoot ? "NAS 曲库" : (path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    let context = browser.songs(in: path)
                    guard !context.isEmpty else { return }
                    player.play(songs: context.map { $0.asSong() }, startAt: 0)
                } label: {
                    Label("播放本目录", systemImage: "play.fill")
                        .font(.subheadline)
                }
            }
        }
        .refreshable { await nas.refresh() }
    }
}

/// 文件夹页的一行：子目录用 NavigationLink，歌曲用 NASRow。
private struct NASFolderEntryRow: View {
    let entry: NASFolderEntry
    let items: [NASItem]
    let path: String
    let onPlay: (NASItem, [NASItem]) -> Void

    var body: some View {
        switch entry {
        case .folder(let childPath, let name, let count):
            // 用 AnyView 打断递归：NASFolderPage 内部又会 NavigationLink 到
            // NASFolderPage，不加类型擦除会让泛型 Body 类型无限展开。
            NavigationLink {
                AnyView(NASFolderPage(items: items, path: childPath))
            } label: {
                NASFolderRow(name: name, count: count)
            }
            // 箭头与文字同主色，避免根页面 ScrollView 里出现蓝色链接样式。
            .foregroundStyle(.primary)
        case .song(let item):
            NASRow(item: item) {
                onPlay(item, NASFolderBrowser(items: items).songs(in: path))
            }
        }
    }
}

private struct NASFolderRow: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "folder.fill")
                .font(.system(size: 22))
                .frame(width: 44, height: 44)
                .background(Color.beansAmber.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Color.beansAmber)
            VStack(alignment: .leading, spacing: 3) {
                // 显式主色：根页面在 ScrollView 里用 NavigationLink，
                // 默认会把文字染成链接蓝；子文件夹页在 List 里是主色，需统一。
                Text(name).font(.body).foregroundStyle(.primary).lineLimit(1)
                Text("\(count) 首").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
        .frame(minHeight: 52)
    }
}

// MARK: - 曲目行（v3.3.3：封面 + 完整元数据）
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
                NASArtworkView(item: item, size: 46)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.body).lineLimit(1)
                    Text(item.subtitleText)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if let format = item.formatText {
                        Text(format).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                }

                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    if item.duration > 0 {
                        Text(item.durationText).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let badge {
                        Text(badge).font(.caption2.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 56)
    }
}

// MARK: - 带鉴权的封面（v3.3.3）
/// NAS 封面端点普遍需要 _sid / Cookie / authx，通用图片链路不会携带自定义头，
/// 因此这里用 NASService.coverRequest 拿到完整 URLRequest 后自行加载并做内存缓存。
private enum NASArtworkCache {
    static let images = NSCache<NSString, UIImage>()

    static func load(_ item: NASItem) async -> UIImage? {
        let key = item.key as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let request = await NASService.shared.coverRequest(for: item) else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return nil }
        // JPEG/PNG 解码是 CPU 密集操作，滚列表时逐张在主线程解码会掉帧，
        // 这里移到后台线程解码后再进缓存。
        let decoded = await Task.detached(priority: .userInitiated) {
            UIImage(data: data)
        }.value
        guard let image = decoded else { return nil }
        images.setObject(image, forKey: key)
        return image
    }
}

private struct NASArtworkView: View {
    let item: NASItem
    let size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color.secondary.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: item.key) {
            guard image == nil, item.coverID != nil else { return }
            image = await NASArtworkCache.load(item)
        }
    }
}

// MARK: - 状态 / 诊断（v2.1.1 重构）
/// 固定头部的紧凑状态胶囊：一行显示通道与曲库规模，点击弹出连接详情。
private struct NASStatusPill: View {
    @ObservedObject var nas: NASService

    private var channelOK: Bool { nas.activeChannel != .unavailable }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(channelOK ? Color.green : Color.red)
                .frame(width: 8, height: 8)
            Text("当前通道：\(nas.activeChannel.rawValue)")
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
            Text(nas.channelNote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// 「连接详情」sheet：通道横幅 + 完整诊断 + 最近错误，从固定头部的状态胶囊进入。
private struct NASDiagnosticsSheet: View {
    @ObservedObject var nas: NASService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NASChannelBanner(nas: nas)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    NASDiagnosticsCard(nas: nas, initiallyExpanded: true)
                }

                if let err = nas.lastError {
                    Section {
                        Text(err).font(.footnote).foregroundStyle(.red)
                            .textSelection(.enabled)
                    } header: { Text("最近错误") }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("连接详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct NASChannelBanner: View {
    @ObservedObject var nas: NASService

    var body: some View {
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
}

/// 「连接诊断」：服务类型 / 脱敏地址 / 通道 / 扫描范围 / 首数 / 耗时 / 来源 / 原始错误。
private struct NASDiagnosticsCard: View {
    @ObservedObject var nas: NASService
    @State private var expanded: Bool

    init(nas: NASService, initiallyExpanded: Bool = false) {
        self.nas = nas
        self._expanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                diagRow("服务类型", nas.diagnostics.providerTitle)
                diagRow("连接地址", nas.diagnostics.hostDisplay)
                diagRow("当前通道", nas.diagnostics.channel)
                diagRow("扫描范围", nas.diagnostics.scanPath)
                diagRow("本次读取", "\(nas.diagnostics.scannedCount) 首")
                diagRow("扫描耗时", nas.diagnostics.durationText)
                diagRow("扫描时间", nas.diagnostics.scannedAtText)
                diagRow("数据来源", nas.diagnostics.source)
                diagRow("浏览方式", "文件夹 / 全部歌曲分段")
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

                if provider == .feiniu {
                    Section {
                        TextField("音乐网关端口", text: $feiniuPort).keyboardType(.numberPad)
                    } header: {
                        Text("飞牛音乐网关")
                    } footer: {
                        Text("默认 5666。飞牛原生接口为非公开接口，若连接失败请改用下方的 OpenSubsonic 通用协议（在飞牛上部署「音桥」后即可使用）。")
                    }
                }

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
    /// 不加 SongSource case：source 借用 .netease，靠 nasItem 字段在 loadCurrent 最前面拦截。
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
