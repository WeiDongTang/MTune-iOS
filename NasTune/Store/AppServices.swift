import Foundation

// MARK: - 组合根（Composition Root）
/// 集中装配所有无状态服务。Store（ObservableObject）由 SwiftUI 的 @StateObject 创建，
/// 统一从这里取依赖，避免各处重复 new 出不同实例导致队列/缓存不一致。
/// AppStore target 通过编译条件 NASTUNE_APPSTORE 彻底移除第三方音源模块（非远程开关）。
final class AppServices {

    static let shared = AppServices()

    let synologyClient: SynologyClient
    let synologyLibrary: SynologyLibrary
    let nasMetadata: SynologyMetadataSource
    let registry: SourceRegistry
    let metadata: MetadataProvider
    let resolver: PlaybackResolver
    let downloadResolver: DownloadResolver

    #if !NASTUNE_APPSTORE
    let lxRuntime: LXRuntime
    #endif

    private init() {
        // 显式赋值，避免依赖带默认值的成员构造器参数推断
        var initialConfig = SynologyConfig()
        initialConfig.transportMode = SynologyTransportMode(
            rawValue: UserDefaults.standard.string(forKey: "nt.nas.transport") ?? ""
        ) ?? .auto
        let client = SynologyClient(
            config: initialConfig,
            credential: { KeychainStore.shared.readNASPassword() }
        )
        let library = SynologyLibrary(client: client)
        let metadataProvider = MetadataProvider()
        let registry = SourceRegistry()
        let resolver = PlaybackResolver(registry: registry, metadata: metadataProvider)

        // 群晖：File Station 自建索引 + WebDAV 播放流（主链路）
        let nasSource = SynologySource(client: client, library: library)
        registry.register(nasSource)

        // 群晖本地元数据 Provider：统一搜索时自有版本优先
        let nasMeta = SynologyMetadataSource(library: library)
        metadataProvider.register(nasMeta)

        #if !NASTUNE_APPSTORE
        // 第三方：只负责 ID + 音质 → 播放直链；元数据由可插拔 Provider 提供。
        // 所有平台源共享一个 LXRuntime，运行时内部装载多个自定义源脚本并按策略换源。
        // 运行时不注入任何 API Key：真实音源脚本把卡密写在脚本内部，
        // 请求时自己带 X-API-Key 头（已在真实服务端实测有效）。
        let runtime = LXRuntime()
        for sid in [SourceID.netease, .qq, .kugou, .kuwo, .migu] {
            let source = LXSource(
                sourceID: sid,
                runtime: runtime,
                autoSwitchProvider: {
                    UserDefaults.standard.object(forKey: "nt.source.autoSwitch") as? Bool ?? true
                }
            )
            registry.register(source)
        }
        // 在线搜索：官方自定义源协议不提供搜索，由可配置 Provider 补齐。
        // 搜索结果只含元数据，播放链接仍由上面的音源脚本运行时解析。
        for sid in [SourceID.netease, .qq, .kugou, .kuwo, .migu] {
            metadataProvider.register(OnlineSearchProvider(sourceID: sid))
        }

        // 启动时从磁盘快照预装载（导入过音源即可直接播放，无需先进入设置页）
        runtime.reload(scripts: CustomSourceStore.diskEnabledScripts(),
                       autoSwitch: UserDefaults.standard.object(forKey: "nt.source.autoSwitch") as? Bool ?? true)
        self.lxRuntime = runtime
        #endif

        self.synologyClient = client
        self.synologyLibrary = library
        self.nasMetadata = nasMeta
        self.registry = registry
        self.metadata = metadataProvider
        self.resolver = resolver
        self.downloadResolver = DownloadResolver(resolver: resolver)
    }

    /// 设置页保存连接信息后刷新客户端（会清空 _sid 与 API 探测缓存）
    func applyConfiguration(_ config: SynologyConfig) {
        synologyClient.update(config: config)
    }

    #if !NASTUNE_APPSTORE
    /// 自定义源管理页增删改/启用后调用：把最新已启用脚本重新装载进运行时。
    /// 参数均为纯值，可安全跨并发边界传递。
    func reloadCustomSources(_ scripts: [(id: String, name: String, script: String)],
                             autoSwitch: Bool) {
        lxRuntime.reload(scripts: scripts, autoSwitch: autoSwitch)
    }
    #endif

    /// 扫描完成后喂给本地索引，供统一搜索聚合去重
    func updateLocalIndex(_ tracks: [Track]) {
        nasMetadata.setCache(tracks)
    }

    /// 全局健康刷新（第三方全挂时 UI 出非阻塞横幅）
    func refreshHealth() async {
        await registry.refreshHealth()
    }
}
