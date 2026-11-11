import Foundation

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all        = "全部"
    case nas        = "群晖"
    case thirdParty = "第三方"
    var id: String { rawValue }
}

@MainActor
final class LibraryStore: ObservableObject {

    @Published private(set) var tracks: [Track] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var health: [SourceID: SourceHealth] = [:]
    @Published private(set) var bannerMessage: String?
    @Published var filter: LibraryFilter = .all
    @Published var searchText: String = ""
    @Published private(set) var searchResults: [Track] = []

    var displayed: [Track] {
        let base: [Track]
        switch filter {
        case .all:        base = tracks
        case .nas:        base = tracks.filter { $0.sourceID.isOwned }
        case .thirdParty: base = tracks.filter { $0.sourceID.isThirdParty }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(q) ||
            $0.artist.lowercased().contains(q) ||
            ($0.album?.lowercased().contains(q) ?? false)
        }
    }

    var nasCount: Int { tracks.filter { $0.sourceID.isOwned }.count }
    var thirdPartyCount: Int { tracks.filter { $0.sourceID.isThirdParty }.count }

    // MARK: - 载入
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        var collected: [Track] = []
        for source in AppServices.shared.registry.allSources {
            if let batch = try? await source.fetchLibrary() {
                collected.append(contentsOf: batch)
            }
        }
        tracks = collected.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
        AppServices.shared.updateLocalIndex(tracks)
        await refreshHealth()
    }

    func refresh() async { await load() }

    func refreshHealth() async {
        await AppServices.shared.refreshHealth()
        health = AppServices.shared.registry.health
        bannerMessage = AppServices.shared.registry.globalBannerMessage
    }

    /// 统一搜索：跨源聚合 + 归一化去重，群晖版本优先
    /// - Parameter sources: 搜索页选中的平台；空数组表示「全源聚合」（查询全部已注册源）
    func unifiedSearch(_ query: String, sources: [SourceID] = []) async {
        let chosen = sources.isEmpty ? Array(AppServices.shared.registry.sources.keys) : sources
        searchResults = (try? await AppServices.shared.metadata.search(query: query, in: chosen)) ?? []
    }

    /// 归档到群晖后增量刷新，避免整库重扫
    func refreshDownloadsFolder() async {
        let folder = AppServices.shared.synologyClient.config.downloadFolder
        guard let added = try? await AppServices.shared.synologyLibrary.refresh(folder: folder) else { return }
        let existing = Set(tracks.map { $0.id })
        let fresh = added.filter { !existing.contains($0.id) }
        guard !fresh.isEmpty else { return }
        tracks.append(contentsOf: fresh)
        tracks.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        AppServices.shared.updateLocalIndex(tracks)
    }
}
