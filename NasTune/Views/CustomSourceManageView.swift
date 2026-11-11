#if !NASTUNE_APPSTORE

import SwiftUI
import UniformTypeIdentifiers

// MARK: - 自定义源管理（v2.2，借鉴参考图的分区与交互，非像素级复刻）
/// 对应参考图：已导入源卡片（状态点 / 名称 / 版本 / URL 标记 / 启用 / 刷新·编辑·删除）
///           + 添加新源（URL 输入框 / 从 URL 导入 / 本地文件多选）
///           + 自动切换音源开关 + 4 条说明。
struct CustomSourceManageView: View {
    @EnvironmentObject var settings: SettingsStore
    @StateObject private var store = CustomSourceStore.shared
    /// 本页以 sheet 呈现，必须给显式关闭入口，否则 iOS 上无法下拉/返回，用户只能杀 App
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var showImporter = false
    @State private var isImporting = false
    @State private var errorMessage: String?
    @State private var editing: LXCustomSource?
    @State private var editName = ""
    @State private var editURL = ""

    // 运行时状态（applySources 后同步刷新，让装载失败原因可见）
    @State private var loadedCount = 0
    @State private var loadedOK = false
    @State private var diagnostics: [String] = []
    @State private var declaredPlatforms = ""
    // v2.4：per-row 刷新状态与操作结果（此前刷新按钮点了完全没反馈，
    // 网络请求挂起时看起来就是「无反应」）
    @State private var refreshingID: String?
    @State private var actionMessage: String?

    private var allowedTypes: [UTType] {
        [UTType(filenameExtension: "js") ?? .plainText, .plainText, .text]
    }

    var body: some View {
        List {
            // MARK: 已导入源
            Section {
                if store.sources.isEmpty {
                    EmptyStateView(
                        systemImage: "square.stack.3d.up.slash",
                        title: "还没有导入音源",
                        detail: "在下方粘贴脚本 URL，或选择本地 .js 文件导入。",
                        actionTitle: nil, action: nil
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(store.sources) { source in
                        sourceCard(source)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                            .listRowBackground(Color.clear)
                    }
                }
            } header: {
                Text("已导入源 · \(store.sources.filter { $0.isEnabled }.count) 个已启用")
            }

            // MARK: 添加新源
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "link").foregroundColor(NT.ink3)
                    TextField("输入脚本 URL（支持 GitHub）", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !urlText.isEmpty {
                        Button { urlText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(NT.ink3)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)

                HStack(spacing: 12) {
                    Button {
                        Task { await importFromURL() }
                    } label: {
                        Label("从 URL 导入", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(NT.brand)
                    .disabled(isImporting || urlText.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button { showImporter = true } label: {
                        Label("本地文件", systemImage: "doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(NT.brand)
                }
                .padding(.vertical, 2)

                if isImporting {
                    HStack {
                        ProgressView()
                        Text("正在下载并校验脚本…").font(.ntCap2).foregroundColor(NT.ink2)
                    }
                }
                if let errorMessage = errorMessage {
                    Text(errorMessage)
                        .font(.ntCap2)
                        .foregroundColor(NT.amber)
                }
            } header: {
                Text("添加新源")
            } footer: {
                Text("从 URL 导入仅在 Sideload 未签名版可用：脚本由你主动提供并下载到本机沙盒执行，App 不内置任何音源、也不会自动从网络拉取脚本。上架版会编译期移除整个模块。")
            }

            // MARK: 自动切换音源
            Section {
                Toggle("自动切换音源", isOn: $settings.autoSwitchSource)
                    .onChange(of: settings.autoSwitchSource) { enabled in
                        applySources()
                        actionMessage = enabled
                            ? "已开启：解析失败时依次尝试其余 \(max(0, loadedCount - 1)) 个已启用音源"
                            : "已关闭：只使用第一个已启用音源，不再自动换源"
                    }
                HStack {
                    Text("当前生效策略")
                    Spacer()
                    Text(settings.autoSwitchSource
                         ? "依次尝试 \(loadedCount) 个源"
                         : "仅用首个源")
                        .font(.ntCap2).foregroundColor(NT.ink2)
                }
                if loadedCount <= 1 {
                    Text("目前只装载了 1 个音源，开关在「能否切换」上看不出差别；导入第 2 个源后即可看到换源效果。")
                        .font(.ntCap2).foregroundColor(NT.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("播放策略")
            } footer: {
                VStack(alignment: .leading, spacing: 7) {
                    note("开启后，当当前音源播放失败时，将尝试自动切换并搜索其它已启用的可用音源播放。")
                    note("音源脚本只负责把歌曲 ID 换成播放链接；搜索与歌曲信息由「设置 → 在线搜索」另接的接口提供，两者相互独立。")
                    note("支持 GitHub 链接，会自动转换为 raw 格式；支持本地 .js 文件多选导入。")
                    note("URL 导入的源会显示 \"URL\" 标记，可点卡片右侧刷新按钮更新到新版本。")
                    note("旧版本已导入但没显示刷新按钮的源，可点编辑按钮绑定一次 URL。")
                }
            }

            // MARK: 运行时状态
            Section {
                HStack {
                    Text("运行时已装载")
                    Spacer()
                    Text("\(loadedCount) 个脚本")
                        .font(.ntCap).foregroundColor(loadedOK ? NT.ink2 : NT.amber)
                }
                if loadedOK && !declaredPlatforms.isEmpty {
                    HStack(alignment: .top) {
                        Text("声明支持的平台")
                        Spacer()
                        Text(declaredPlatforms)
                            .font(.ntCap2).foregroundColor(NT.ink2)
                            .multilineTextAlignment(.trailing)
                    }
                }
                ForEach(diagnostics, id: \.self) { err in
                    Text("⚠ \(err)")
                        .font(.ntCap2).foregroundColor(NT.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let actionMessage = actionMessage {
                    Text(actionMessage)
                        .font(.ntCap2).foregroundColor(NT.brand)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = store.lastMessage {
                    Text(message).font(.ntCap2).foregroundColor(NT.ink2)
                }
            } header: {
                Text("状态")
            } footer: {
                Text("导入、启用、删除或刷新后会立即重新装载脚本，无需重启 App。脚本按 LX Music 官方协议注册 request 事件；装载失败时上方会显示具体原因。点右上角 ↻ 可手动重新装载，点源卡片右侧 ↻ 可从原 URL 拉取新版本。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("自定义源管理")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("完成") { dismiss() }
                    .font(.ntSub.weight(.semibold))
                    .foregroundColor(NT.brand)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    applySources()
                    actionMessage = "已重新装载 \(loadedCount) 个脚本"
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重新装载音源")
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: allowedTypes,
                      allowsMultipleSelection: true) { result in
            handleImport(result)
        }
        .sheet(item: $editing) { source in
            editSheet(source)
        }
        .onAppear { applySources() }
    }

    // MARK: 源卡片
    private func sourceCard(_ source: LXCustomSource) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(source.isEnabled ? NT.brand : NT.ink3.opacity(0.5))
                .frame(width: 9, height: 9)
                .accessibilityLabel(source.isEnabled ? "已启用" : "已停用")

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.ntSub.weight(.semibold))
                        .foregroundColor(NT.ink)
                        .lineLimit(1)
                    if source.isURLSource {
                        Text("URL")
                            .font(.ntCap2.weight(.semibold))
                            .foregroundColor(NT.brand)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(NT.brandSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                HStack(spacing: 6) {
                    Text("v\(source.version)").font(.ntCap2).foregroundColor(NT.ink3)
                    Text(source.isEnabled ? "已启用" : "已停用")
                        .font(.ntCap2).foregroundColor(source.isEnabled ? NT.ink2 : NT.ink3)
                }
            }

            Spacer(minLength: 2)

            // 刷新：v2.4 对所有源都提供入口（本地源给出明确提示），
            // 加旋转状态 + 结果反馈，避免「点了没反应」
            Button {
                Task { await refresh(source) }
            } label: {
                if refreshingID == source.id {
                    ProgressView().frame(width: 18, height: 18)
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundColor(source.isURLSource ? NT.brand : NT.ink3)
                }
            }
            .buttonStyle(.plain)
            .disabled(refreshingID != nil)
            .frame(width: NT.touchMin, height: NT.touchMin)
            .accessibilityLabel("刷新 \(source.name)")
            // 编辑
            Button {
                editName = source.name
                editURL = source.sourceURL ?? ""
                editing = source
            } label: {
                Image(systemName: "pencil").foregroundColor(NT.ink2)
            }
            .buttonStyle(.plain)
            .frame(width: NT.touchMin, height: NT.touchMin)
            .accessibilityLabel("编辑 \(source.name)")

            // 删除
            Button(role: .destructive) {
                store.remove(source)
                applySources()
            } label: {
                Image(systemName: "trash").foregroundColor(NT.playing)
            }
            .buttonStyle(.plain)
            .frame(width: NT.touchMin, height: NT.touchMin)
            .accessibilityLabel("删除 \(source.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .ntCard()
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                store.toggle(source)
                applySources()
            } label: {
                Label(source.isEnabled ? "停用" : "启用",
                      systemImage: source.isEnabled ? "pause.circle" : "play.circle")
            }
            .tint(NT.brand)
        }
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 5) {
            Image(systemName: "lightbulb").font(.ntCap2).foregroundColor(NT.amber)
            Text(text).font(.ntCap2).foregroundColor(NT.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 编辑弹窗
    private func editSheet(_ source: LXCustomSource) -> some View {
        NavigationStack {
            Form {
                Section("音源信息") {
                    TextField("名称", text: $editName)
                    TextField("脚本 URL（可绑定一次）", text: $editURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Text("脚本长度 \(source.script.count) 字符 · 导入于 \(dateString(source.importedAt))")
                        .font(.ntCap2).foregroundColor(NT.ink3)
                } header: {
                    Text("脚本详情")
                } footer: {
                    Text("绑定 URL 后即可使用刷新按钮更新到新版本；留空则清除绑定。")
                }
            }
            .navigationTitle("编辑音源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editing = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.update(source, name: editName, boundURL: editURL)
                        editing = nil
                        applySources()
                        actionMessage = "音源信息已保存并重新装载"
                    }
                }
            }
        }
    }

    // MARK: 操作
    private func importFromURL() async {
        errorMessage = nil
        isImporting = true
        defer { isImporting = false }
        do {
            _ = try await store.add(fromURL: urlText)
            urlText = ""
            applySources()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refresh(_ source: LXCustomSource) async {
        errorMessage = nil
        actionMessage = nil
        guard source.isURLSource else {
            actionMessage = "「\(source.name)」是本地导入的源，未绑定脚本 URL；点编辑按钮绑定一次 URL 后即可刷新"
            return
        }
        refreshingID = source.id
        defer { refreshingID = nil }
        do {
            try await store.refresh(source)
            // 刷新后强制重载运行时，确保新脚本立刻生效，而不是只更新了卡片文字
            applySources()
            let updated = store.sources.first { $0.id == source.id }
            actionMessage = "「\(updated?.name ?? source.name)」已刷新到 v\(updated?.version ?? source.version)，并已重新装载"
        } catch {
            actionMessage = "刷新失败：\(error.localizedDescription)"
            errorMessage = actionMessage
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var items: [(name: String, text: String)] = []
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    items.append((name: url.lastPathComponent, text: text))
                }
            }
            guard !items.isEmpty else {
                errorMessage = "无法读取所选 .js 文件（请确认是 UTF-8 文本）"
                return
            }
            let invalid = items.filter { !CustomSourceStore.looksLikeLXScript($0.text) }
            if !invalid.isEmpty {
                errorMessage = "有 \(invalid.count) 个文件不像音源脚本，已跳过"
            }
            let valid = items.filter { CustomSourceStore.looksLikeLXScript($0.text) }
            _ = store.add(localTexts: valid)
            applySources()
        case .failure(let error):
            errorMessage = error.localizedDescription
        }
    }

    /// 把最新已启用脚本推给运行时（纯值跨并发边界），并把装载结果同步回 UI
    private func applySources() {
        AppServices.shared.reloadCustomSources(store.enabledScripts(),
                                               autoSwitch: settings.autoSwitchSource)
        let runtime = AppServices.shared.lxRuntime
        loadedCount = runtime.loadedSourceNames.count
        loadedOK = runtime.hasLoadedScripts
        diagnostics = runtime.loadDiagnostics
        let keys = runtime.declaredQualitys.keys.sorted()
        declaredPlatforms = keys.isEmpty ? "" : keys.joined(separator: " / ")
    }

    private func dateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f.string(from: date)
    }
}

#endif
