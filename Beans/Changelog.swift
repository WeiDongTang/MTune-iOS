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

    /// 更新日志从 GitHub Releases 读取；网络不可用时继续显示内置历史记录。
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
            id: "3.3.9",
            version: "3.3.9",
            title: "MTune",
            features: [
                "批量下载改为应用内后台队列：关闭批量下载页面仍继续下载，进度可在下载管理里查看",
                "下载管理新增「正在下载 / 下载完成」分段，排队中、下载中、失败与中断任务统一展示并支持重试",
                "下载完成的歌曲点击直接播放本地文件，支持「播放全部」离线连播、真实时长与离线封面"
            ],
            fixes: [
                "关闭批量下载页面会触发 cancel() 中断整批下载；改为由单例队列持有，页面销毁不影响",
                "单曲下载时页面浮层与歌曲行内的进度条改为「《歌名》下载中」文字提示，真实进度收敛到下载管理（两处数据源独立，不影响下载管理里的进度条）",
                "已下载歌曲无法直接播放、离线不可听：Song 新增 localFileURL，loadCurrent 最前面短路到 file://，并阻断跨平台回退"
            ]
        ),
        VersionLog(
            id: "3.3.8",
            version: "3.3.8",
            title: "MTune",
            features: [
                "CI 双轨发布：固定最新版入口之外，每次构建另存不可变版本存档，历史发行版不再被覆盖",
                "新增锁屏 / 车载歌词四档：关闭 / 锁屏通知歌词 / 车载歌词 / 通知+车载，可在播放设置里切换",
                "NAS 曲库首次打开自动执行轻量通道探测，连接诊断立即显示真实通道，无需手动点刷新"
            ],
            fixes: [
                "修复每次构建用 --clobber 覆盖 mtune-unsigned-latest 里的 IPA，导致历史发行版无法找回",
                "修复 App 内有歌词但锁屏 / 蓝牙设备没有歌词输出：歌词提升到共享层并按播放进度逐行驱动（iOS 系统不开放逐字歌词，用通知 / 车机元数据替代）",
                "修复首次打开 NAS 曲库需手动点刷新才执行通道探测；顺带修掉 connect(forceRefresh:) 参数未生效的死参数"
            ]
        ),
        VersionLog(
            id: "3.3.7",
            version: "3.3.7",
            title: "MTune",
            features: [
                "播放 NAS 歌曲时，Apple Music 与唱片模式的大播放页也能正常显示封面"
            ],
            fixes: [
                "修复 v3.3.6 遗留问题：只有经典封面风格显示 NAS 封面，切到 Apple Music 或唱片模式后大封面空白",
                "根因是三种播放器风格各自独立计算封面 URL，v3.3.6 只补齐了经典封面的取值链；现将两个独立视图统一为 customCovers → nasArtworkURL → coverURL",
                "仅改两个视图的封面取值，NAS 播放层、歌词、曲库、后端与在线歌曲封面逻辑均不变"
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
                "修复 v3.3.5 遗留问题：锁屏、通知栏、底部播放条已有 NAS 封面，唯独播放页大封面空白",
                "根因是播放页大封面取值多了一道 nasItem 门槛，且叠加视图复用时异步图片加载器偶发漏触发；现统一取值并让本地封面同步直读",
                "改动仅作用于本地封面文件，在线歌曲封面显示逻辑不变"
            ]
        ),
        VersionLog(
            id: "3.3.5",
            version: "3.3.5",
            title: "MTune",
            features: [
                "NAS 歌曲在播放页 / 锁屏 / mini 条显示封面：按服务鉴权下载后落本地缓存，绕开通用图片链路无法携带鉴权头的限制",
                "NAS 歌曲支持歌词：优先读取歌曲同目录的 .lrc / .ttml / .vtt（兼容语言标签、UTF-8 / UTF-16 / GB18030 编码），也可读目录封面",
                "飞牛原生 /lyric/list 歌词、OpenSubsonic getLyricsBySongId 结构化歌词接入；本地缺失时自动按「歌名+艺人」查在线歌词兜底"
            ],
            fixes: [
                "修复播放 NAS 歌曲时封面与歌词全空：此前 asSong() 封面为 nil，且歌词按网易云曲库 ID 查询必然落空",
                "对照 primuse 核对接口：群晖 Audio Station 无歌词 CGI，改走 SYNO.FileStation.Download 读同目录 sidecar；封面补目录 sidecar 兜底",
                "VTT / TTML 时间轴自动转成 LRC；歌词用独立 nas: 缓存键，不与在线平台歌词缓存混淆"
            ]
        ),
        VersionLog(
            id: "3.3.4",
            version: "3.3.4",
            title: "MTune",
            features: [
                "NAS 曲库入口调整：主页 / 精选 / 歌单三个页面，长按标题弹出的平台菜单里新增「NAS 曲库」入口，点击直达完整曲库页",
                "入口常显：未配置时显示「NAS 曲库 · 去连接」，打开曲库页内自带「连接你的 NAS」引导与连接设置按钮",
                "移除「歌单」页原 NAS 曲库板块卡片，老用户已保存的板块顺序自动清理；「我的 → NAS 连接」设置入口保留"
            ],
            fixes: [
                "入口只作跳转、不参与平台切换，不改动在线平台枚举与后端启用平台下发链路",
                "统一由全局呈现器打开曲库页，修复长按菜单点击后偶发无响应的弹窗时序问题"
            ]
        ),
        VersionLog(
            id: "3.3.3",
            version: "3.3.3",
            title: "MTune",
            features: [
                "NAS 曲库新增「文件夹 / 全部歌曲」分段浏览：按 NAS 里的真实目录逐级进入，可整目录播放，搜索时自动平铺结果",
                "曲目补齐封面与完整信息：封面按各服务鉴权加载并缓存，行内展示码率 / 编码 / 容器 / 采样率 / 流派 / 年份等",
                "曲库页大列表改为分页增量渲染，缓存解码移出主线程，冷启动进入 NAS 曲库更快"
            ],
            fixes: [
                "修复「群晖 NAS 无法播放并提示正在查找其它平台的同一歌曲」：NAS 曲目不再落入在线平台解析与跨平台回退链",
                "按 primuse 重做 NAS 播放层：自管鉴权头与 Range、CUE 整轨自动转码、会话失效自动重登、错误体给出可读原因",
                "修复 iOS 17 上进入 NAS 曲库页白屏 / 卡顿；会话错误码补齐 107 / 150（换网络后常见）"
            ]
        ),
        VersionLog(
            id: "3.3.2",
            version: "3.3.2",
            title: "MTune",
            features: [
                "管理后台重做：支持深色 / 浅色双主题一键切换，宽屏自适应铺满、移动端友好",
                "设备列表展示完整设备码并支持一键复制，可从设备行直接跳转授予专属 ID / 授权下载",
                "后台公告、下载授权、专属 ID、汽水配置等功能体验优化"
            ],
            fixes: [
                "修复「后台发布公告后 App 无任何显示」：App 端补齐公告接收，公告可在启动弹窗与首页横幅展示",
                "公告支持启用 / 关闭双向生效，关闭后 App 自动撤下横幅；后端离线不误弹、不误清",
                "修复后台页面宽屏右侧大片留白与设备码被截断导致无法授予专属 ID"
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
                "修复「登录 NAS 成功后找不到歌曲、无法播放」：完整曲库页此前已实现但从未挂到任何入口，本版正式接入",
                "曲库为空时按服务类型给出可操作提示（改音乐根目录 / 切换通道 / 检查套件权限），不再只显示一句话",
                "首次启动向导页第一页图标换成 MTune 自有音符图标，移除原开源项目的卡通形象",
                "从曲库页打开连接设置并保存后自动回到曲库页刷新结果，不再「一关了之」"
            ]
        ),
        VersionLog(
            id: "3.3.0",
            version: "3.3.0",
            title: "MTune",
            features: [
                "升级到 3.3.0，App 全面统一命名为 MTune，图标、产物与下载目录同步更新",
                "新增可选的自建后端：Docker 一键部署，配深色科技风管理后台与汽水音乐解析",
                "设备、反馈、公告、下载授权、专属 ID 等能力接入同一域名，凭证只在服务端配置",
                "后端没部署好也照常用：离线无感、异常数据不会锁死下载或误判设备",
                "依开源项目真实协议修复群晖 402 权限与飞牛鉴权，NAS 连接更稳（不涉及新增来源类型）",
                "未签名 IPA 直发 GitHub Releases，下载安装更方便"
            ],
            fixes: [
                "下载完成不再自动弹出分享面板，文件统一登记到「我的 → 下载管理」中查看 / 分享 / 删除 / 清空",
                "修复关闭分享后文件被删除、导致下载管理里找不到歌曲的根因",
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
                "全新单音符 App 图标：深蓝紫底 + 霓虹渐变，现代简约",
                "设置搜索框移到「我的」标题正下方，位置更顺手",
                "问题反馈如实标注去向：需连接自建后端，当前不连任何服务器"
            ],
            fixes: [
                "根治搜索页整页周期性上下飘动（静态骨架 + 禁用布局动画事务）",
                "设置展开菜单不再从上往下飘出，改为即时显示",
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
                "「我的」页平铺全部设置项，取消右上角设置图标",
                "新增《自建后端开发指南》：接口契约与云控参数全表"
            ],
            fixes: [
                "修复群晖 Audio Station 402 被误报为「登录失败」，给出权限说明与降级建议",
                "修复从「我的」切换到搜索页时整页上下抖动",
                "NAS 地址支持裸 IP（自动补 http://）"
            ]
        ),
        VersionLog(
            id: "3.0.0",
            version: "3.0.0",
            title: "MTune",
            features: [
                "基于开源项目重构，最低支持 iOS 16",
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
