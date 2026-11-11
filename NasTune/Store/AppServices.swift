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
        let client = SynologyClient(
            config: SynologyConfig(),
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
        // 第三方：只负责 ID + 音质 → 播放直链；元数据由可插拔 Provider 提供
        let runtime = LXRuntime(apiKeyProvider: {
            KeychainStore.shared.readString(service: "cn.nastune.lx", account: "apikey")
        })
        for sid in [SourceID.netease, .qq, .kugou, .kuwo, .migu] {
            let source = LXSource(
                sourceID: sid,
                runtime: runtime,
                scriptProvider: { LXScriptSource.current() }
            )
            registry.register(source)
        }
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

    /// 扫描完成后喂给本地索引，供统一搜索聚合去重
    func updateLocalIndex(_ tracks: [Track]) {
        nasMetadata.setCache(tracks)
    }

    /// 全局健康刷新（第三方全挂时 UI 出非阻塞横幅）
    func refreshHealth() async {
        await registry.refreshHealth()
    }
}
