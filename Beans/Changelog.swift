import SwiftUI

// MARK: - 版本更新日志（设置页与首次更新弹窗使用）

struct VersionLog: Identifiable {
    let id: String
    let version: String
    let title: String
    let notices: [String]
    let features: [String]
    let fixes: [String]
    let imageURL: URL?
    let textColorHex: String?

    init(id: String, version: String, title: String, notices: [String] = [], features: [String], fixes: [String], imageURL: URL? = nil, textColorHex: String? = nil) {
        self.id = id
        self.version = version
        self.title = title
        self.notices = notices
        self.features = features
        self.fixes = fixes
        self.imageURL = imageURL
        self.textColorHex = textColorHex
    }
}

enum ChangelogStore {
    static let lastSeenKey = "beans.lastSeenVersion"

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    static var lastSeenVersion: String {
        UserDefaults.standard.string(forKey: lastSeenKey) ?? ""
    }

    static func markSeen() {
        UserDefaults.standard.set(currentVersion, forKey: lastSeenKey)
        UserDefaults.standard.synchronize()
    }

    static var shouldShowWhatsNew: Bool {
        lastSeenVersion != currentVersion
    }

    static var latest: VersionLog? { logs.first }

    /// 更新说明优先尝试远程日志；远程源不可用时显示内置历史记录（仅含功能更新与修复）。
    static func fetchRemoteLatest() async -> VersionLog? {
        guard let remote = try? await UpdateChecker.fetchLatest() else { return nil }
        return versionLog(from: remote)
    }

    static func fetchRemoteHistory() async -> [VersionLog] {
        guard let remoteLogs = try? await UpdateChecker.fetchHistory() else { return [] }
        return remoteLogs.map { versionLog(from: $0) }
    }

    private static func versionLog(from remote: UpdateChecker.ReleaseInfo) -> VersionLog {
        let notes = remote.body
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return VersionLog(
            id: "server-\(remote.version)",
            version: remote.version,
            title: remote.name,
            features: notes,
            fixes: [],
            imageURL: remote.notesImageURL,
            textColorHex: remote.notesTextColorHex
        )
    }

    static let logs: [VersionLog] = [
        VersionLog(
            id: "2.1.1",
            version: "2.1.1",
            title: "MTune",
            features: [
                "NAS 媒体库页面重构：文件夹 / 全部歌曲分段与连接状态固定在顶部，下拉刷新只滚动内容列表",
                "连接状态收为一行紧凑胶囊，点击可查看完整连接详情（通道、诊断、最近错误）",
                "底部标签栏图标统一按固定大小缩放，各标签视觉大小保持一致"
            ],
            fixes: [
                "修复底部标签栏 NAS 图标与其他图标大小明显不一致",
                "修复 NAS 页面下拉刷新时头部控件跟随滚动"
            ]
        ),
        VersionLog(
            id: "2.1.0",
            version: "2.1.0",
            title: "MTune",
            features: [
                "NAS 媒体库改为底部常驻「NAS」标签，一键直达，无需再长按标题进入",
                "NAS 标签仅在已配置 NAS 连接时显示，未配置时自动隐藏",
                "「我的」→「底部栏显示」新增 NAS 标签开关，可手动控制显隐"
            ],
            fixes: []
        ),
        VersionLog(
            id: "2.0.0",
            version: "2.0.0",
            title: "MTune",
            features: [
                "代码架构重构：拆分超大视图文件，功能与 v3.3.12 完全一致"
            ],
            fixes: []
        ),
        VersionLog(
            id: "3.3.12",
            version: "3.3.12",
            title: "MTune",
            features: [
                "通过链接添加的第三方音源支持更新：在音源列表点「更新」即可重新获取，也可一键「全部更新」",
                "更新时保留音源的启用状态、排序位置和自定义名称；远程新增的音源会自动加入，本地已有的不会丢失",
                "再次导入同一个链接会直接更新已添加的音源，不再产生重复条目",
                "编辑音源时可查看或补填来源链接，音源列表也会显示来源，方便识别哪些能更新"
            ],
            fixes: [
                "修复通过链接添加第三方音源后无法更新"
            ]
        ),
        VersionLog(
            id: "3.3.11",
            version: "3.3.11",
            title: "MTune",
            features: [
                "播放已下载歌曲支持显示歌词，断网也能看，并保留翻译歌词与逐字滚动效果",
                "下载歌曲时自动保存歌词；升级前已下载的歌曲在有网络时会自动补全，之后离线也能看",
                "下载管理新增「补全歌词」与「重新匹配歌词」，可纠正自动匹配不准的歌词",
                "支持读取音频文件内嵌歌词；已下载歌曲的锁屏通知歌词与车载歌词同步生效"
            ],
            fixes: [
                "修复播放已下载歌曲没有歌词"
            ]
        ),
        VersionLog(
            id: "3.3.10",
            version: "3.3.10",
            title: "MTune",
            features: [
                "下载管理「下载完成」列表：点击歌曲右侧「⋯」按钮弹出操作菜单，点击歌曲其它区域直接播放",
                "「正在下载」与「下载完成」的歌曲都支持左滑操作：下载完成可左滑分享或删除，正在下载可左滑移除，失败或中断的任务可左滑重试"
            ],
            fixes: [
                "修复点击「⋯」按钮会直接播放歌曲、需要长按才会弹出菜单的问题",
                "更新日志精简为 App 功能更新与问题修复"
            ]
        ),
        VersionLog(
            id: "3.3.9",
            version: "3.3.9",
            title: "MTune",
            features: [
                "批量下载改为后台队列：关闭批量下载页面仍继续下载，可在下载管理里查看进度",
                "下载管理新增「正在下载 / 下载完成」分段，排队中、下载中、失败与中断任务统一展示并支持重试",
                "下载完成的歌曲点击即可离线播放，支持「播放全部」连续播放、显示真实时长与离线封面",
                "单曲下载时页面上的进度提示改为「《歌名》下载中」文字，详细进度到下载管理查看"
            ],
            fixes: [
                "修复关闭批量下载页面会中断整批下载",
                "修复已下载歌曲无法直接播放、离线不可听"
            ]
        ),
        VersionLog(
            id: "3.3.8",
            version: "3.3.8",
            title: "MTune",
            features: [
                "播放设置新增「锁屏 / 车载歌词」四档：关闭 / 锁屏通知歌词 / 车载歌词 / 通知+车载",
                "NAS 曲库首次打开自动检测连接通道，无需手动点刷新"
            ],
            fixes: [
                "修复 App 内显示歌词但锁屏与蓝牙设备没有歌词输出",
                "修复首次打开 NAS 曲库需手动点刷新才能看到连接通道"
            ]
        ),
        VersionLog(
            id: "3.3.7",
            version: "3.3.7",
            title: "MTune",
            features: [
                "播放 NAS 歌曲时，Apple Music 与唱片模式的大播放页也能显示封面"
            ],
            fixes: [
                "修复只有经典封面模式显示 NAS 封面，切换到 Apple Music / 唱片模式后大封面空白"
            ]
        ),
        VersionLog(
            id: "3.3.6",
            version: "3.3.6",
            title: "MTune",
            features: [
                "播放 NAS 歌曲时，播放页大封面与锁屏 / 通知栏 / 底部播放条一致显示封面"
            ],
            fixes: [
                "修复锁屏、通知栏、底部播放条已有 NAS 封面，唯独播放页大封面空白"
            ]
        ),
        VersionLog(
            id: "3.3.5",
            version: "3.3.5",
            title: "MTune",
            features: [
                "NAS 歌曲在播放页、锁屏与底部播放条显示封面",
                "NAS 歌曲支持歌词：优先读取歌曲文件夹里的常见歌词格式，也可读取目录封面",
                "飞牛与通用协议的在线歌词接入；本地没有歌词时自动按歌名与艺人在线查找"
            ],
            fixes: [
                "修复播放 NAS 歌曲时封面与歌词全空",
                "常见字幕格式自动转换为可显示的歌词时间轴"
            ]
        ),
        VersionLog(
            id: "3.3.4",
            version: "3.3.4",
            title: "MTune",
            features: [
                "NAS 曲库入口调整：主页 / 精选 / 歌单三个页面，长按标题弹出的平台菜单里新增「NAS 曲库」入口，点击直达完整曲库页",
                "入口常显：未配置时显示「NAS 曲库 · 去连接」，曲库页内自带「连接你的 NAS」引导与连接设置按钮",
                "移除「歌单」页原 NAS 曲库板块卡片；「我的 → NAS 连接」设置入口保留"
            ],
            fixes: [
                "修复长按菜单点击「NAS 曲库」后偶发无响应"
            ]
        ),
        VersionLog(
            id: "3.3.3",
            version: "3.3.3",
            title: "MTune",
            features: [
                "NAS 曲库新增「文件夹 / 全部歌曲」分段浏览，可按真实目录逐级进入、整目录播放，搜索时自动平铺结果",
                "曲目显示封面与完整信息（码率、编码、容器、采样率、流派、年份等）",
                "曲库页大列表加载更快、滚动更流畅",
                "NAS 播放稳定性提升：支持整轨分轨播放、断线自动重连，失败时给出可读原因"
            ],
            fixes: [
                "修复群晖 NAS 歌曲无法播放并提示「正在查找其它平台的同一歌曲」",
                "修复 iOS 17 上进入 NAS 曲库页白屏或卡顿"
            ]
        ),
        VersionLog(
            id: "3.3.2",
            version: "3.3.2",
            title: "MTune",
            features: [
                "App 内新增公告展示：启动弹窗与首页横幅均可显示后台发布的公告"
            ],
            fixes: [
                "修复后台发布公告后 App 无任何显示",
                "公告关闭后 App 自动撤下横幅；后端离线时不误弹、不误清"
            ]
        ),
        VersionLog(
            id: "3.3.1",
            version: "3.3.1",
            title: "MTune",
            features: [
                "「歌单」页新增「NAS 曲库」分区，显示连接状态、通道与曲目数，点进去即可浏览并播放 NAS 里的歌曲",
                "曲库页新增常驻可折叠「连接诊断」：服务类型、脱敏地址、当前通道、扫描范围、读取首数、耗时与原始错误",
                "分区位置跟随音乐库板块排序，老用户已保存的顺序不受影响"
            ],
            fixes: [
                "修复登录 NAS 成功后找不到歌曲、无法播放",
                "曲库为空时按服务类型给出可操作提示",
                "首次启动向导页图标更换为 MTune 自有音符图标",
                "从曲库页打开连接设置并保存后自动回到曲库页刷新结果"
            ]
        ),
        VersionLog(
            id: "3.3.0",
            version: "3.3.0",
            title: "MTune",
            features: [
                "App 全面统一命名为 MTune，图标与下载目录同步更新",
                "新增可选的自建后端与汽水音乐解析",
                "设备、反馈、公告、下载授权与专属 ID 统一接入自建后端",
                "后端未部署时 App 照常可用",
                "群晖与飞牛 NAS 连接更稳定"
            ],
            fixes: [
                "下载完成不再自动弹出分享面板，文件统一登记到「我的 → 下载管理」中查看 / 分享 / 删除 / 清空",
                "修复关闭分享后文件被删除、导致下载管理里找不到歌曲",
                "删除「我的 → 问题反馈」下方多余的注释小字",
                "修复后端异常数据可能把下载权限锁死或把设备误判为拉黑的问题"
            ]
        ),
        VersionLog(
            id: "3.2.0",
            version: "3.2.0",
            title: "MTune",
            features: [
                "新增「下载管理」：查看、分享、删除已下载歌曲，支持一键清空",
                "全新单音符 App 图标：深蓝紫底 + 霓虹渐变",
                "设置搜索框移到「我的」标题正下方",
                "「问题反馈」标注反馈去向与所需服务"
            ],
            fixes: [
                "修复搜索页整页周期性上下飘动",
                "设置展开菜单改为即时显示，不再从上往下飘出",
                "去掉「我的功能」里重复且点击无效的账号登录，补上账号面板弹层",
                "统一免责声明 / 备份与恢复图标对齐，以及 NAS 连接横线样式"
            ]
        ),
        VersionLog(
            id: "3.1.0",
            version: "3.1.0",
            title: "MTune",
            features: [
                "新增飞牛 NAS 原生音乐接入与 OpenSubsonic / Subsonic 通用协议",
                "「NAS 连接」支持群晖 / 飞牛 / 通用协议三种服务类型切换",
                "全新现代简约扁平化 App 图标（音符 + 声波）",
                "「我的」页平铺全部设置项，取消右上角设置图标"
            ],
            fixes: [
                "修复群晖 Audio Station 402 被误报为「登录失败」，给出权限说明与降级建议",
                "修复从「我的」切换到搜索页时整页上下抖动",
                "NAS 地址支持直接填写 IP"
            ]
        ),
        VersionLog(
            id: "3.0.0",
            version: "3.0.0",
            title: "MTune",
            features: [
                "最低支持 iOS 16",
                "支持群晖 NAS（Audio Station / WebDAV / File Station）与第三方音源",
                "支持下载、CarPlay、iPad 大屏与深色主题"
            ],
            fixes: [
                "清理第三方社交入口、彩蛋与在线后端依赖",
                "修复首页与搜索页首次打开时的周期性上下抖动"
            ]
        )
    ]
}

// MARK: - 更新说明弹窗

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var remoteLog: VersionLog?
    @State private var isLoading = true

    var body: some View {
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: ThemeStore.shared.backgroundSyncAll ? ThemeStore.shared.customBackground : nil)
                ScrollView {
                    if let log = remoteLog {
                        VersionLogCard(log: log)
                            .padding(16)
                    } else if isLoading {
                        ProgressView()
                            .tint(Color.beansAmber)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else if let log = ChangelogStore.latest {
                        VersionLogCard(log: log)
                            .padding(16)
                    }
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle("更新说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始使用") {
                        ChangelogStore.markSeen()
                        dismiss()
                    }
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansAmber)
                }
            }
        }
        .modifier(BeansSheetModifier(detents: [.medium, .large]))
        .task {
            remoteLog = await ChangelogStore.fetchRemoteLatest()
            isLoading = false
        }
        .onDisappear {
            ChangelogStore.markSeen()
        }
    }
}

struct ChangelogListView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var remoteLogs: [VersionLog] = []
    @State private var isLoading = true

    var body: some View {
        let remoteVersions = Set(remoteLogs.map(\.version))
        BeansNavigationStack {
            ZStack {
                GlassBackdrop(customColor: ThemeStore.shared.backgroundSyncAll ? ThemeStore.shared.customBackground : nil)
                ScrollView {
                    if isLoading {
                        ProgressView()
                            .tint(Color.beansAmber)
                            .frame(maxWidth: .infinity, minHeight: 160)
                    } else {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(remoteLogs) { log in
                                VersionLogCard(log: log)
                            }
                            ForEach(ChangelogStore.logs.filter { log in
                                !remoteVersions.contains(log.version)
                            }) { log in
                                VersionLogCard(log: log)
                            }
                        }
                        .padding(16)
                    }
                }
                .beansScrollIndicatorsHidden()
            }
            .navigationTitle("更新日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .modifier(BeansSheetModifier(detents: [.medium, .large]))
        .task {
            remoteLogs = await ChangelogStore.fetchRemoteHistory()
            isLoading = false
        }
    }
}

private struct VersionLogCard: View {
    let log: VersionLog

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("v\(log.version)")
                    .font(BeansFont.appFont(16, .bold))
                    .foregroundStyle(Color.beansAmber)
                Text(log.title)
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(textColor)
            }
            if let imageURL = log.imageURL {
                AsyncImage(url: imageURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    } else if phase.error != nil {
                        EmptyView()
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if !log.notices.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(log.notices, id: \.self) { notice in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.top, 1)
                            Text(notice)
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [Color.orange, Color.red.opacity(0.88)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            if !log.features.isEmpty {
                logSection(title: "新增功能", icon: "plus.circle.fill", items: log.features)
            }
            if !log.fixes.isEmpty {
                Divider().overlay(Color.beansComment.opacity(0.15))
                logSection(title: "问题修复", icon: "checkmark.circle.fill", items: log.fixes)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .beansCardShadow(radius: 9, y: 3)
    }

    private func logSection(title: String, icon: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(title))
                .font(BeansFont.appFont(14, .bold))
                .foregroundStyle(Color.beansAmber)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.top, 2)
                    Text(LocalizedStringKey(item))
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(textColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var textColor: Color {
        if let raw = log.textColorHex, let color = Color(hex: raw) { return color }
        return Color.beansLabel
    }
}
