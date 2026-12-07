import SwiftUI

// MARK: - 榜单详情视图
// 从 DiscoverView.swift 拆出：QQ 峰尖榜详情（QQTopListDetailView / QQPlaylistSongsSheet）、
// 每日推荐全部歌曲（DailySongsSheet）、排行榜详情（TopListDetailView）、酷狗排行榜详情
// （KugouTopListDetailView）及榜单头部 / 平台角标等辅助组件。

// MARK: - QQ 峰尖榜详情

struct QQTopListDetailView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var theme: ThemeStore

    let topList: QQTopInfo
    @State private var tracks: [Song] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var showBatchDownload = false
    @State private var resolvedTrackCount: Int?
    @State private var resolvedPlayCount: Int?
    @State private var resolvedDescription: String?
    @State private var resolvedCoverURL: URL?
    @AppStorage(BeansBackendSettings.downloadUnlockKey) private var downloadFeatureUnlocked = false

    init(topList: QQTopInfo) {
        self.topList = topList
        let cached = DetailSongsCache.shared.cachedSongs(for: "qq-top-\(topList.id)")
        _tracks = State(initialValue: cached?.songs ?? [])
        _loading = State(initialValue: cached?.songs.isEmpty ?? true)
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                Group {
                if loading {
                    BeansDetailSongsLoadingState(coverSize: 88, rowCount: 10, showsRank: false)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            header
                            ForEach(Array(filteredTracks.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(
                                    song: song,
                                    showCover: true,
                                    suppressNativeCleanRowGlass: true,
                                    coverSize: 46,
                                    fixedRowHeight: 64,
                                    playbackContext: filteredTracks,
                                    playbackIndex: index
                                ) {
                                    player.play(songs: filteredTracks, startAt: index)
                                }
                                .padding(.horizontal, beansDetailContentInset)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 118)
                    }
                    .beansScrollIndicatorsHidden()
                }
            }
            }
            .navigationTitle(beansChartName(topList.name))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索榜单歌曲", "Search chart songs"))
            .beansDetailProfileToolbar()
        .task { await load() }
        .sheet(isPresented: $showBatchDownload) {
            BatchDownloadSheet(songs: filteredTracks, title: "下载排行榜")
                .environmentObject(theme)
        }
    }

    private var header: some View {
        ChartDetailHeader(
            title: topList.name,
            provider: .qq,
            coverURL: resolvedCoverURL ?? topList.coverURL ?? tracks.first?.coverURL,
            trackCount: resolvedTrackCount ?? topList.trackCount ?? tracks.count,
            playCount: resolvedPlayCount ?? topList.playCount,
            chartDescription: resolvedDescription ?? topList.chartDescription,
            filteredCount: filteredTracks.count,
            downloadEnabled: downloadFeatureUnlocked,
            onPlay: {
                BeansHaptics.tap()
                player.play(songs: filteredTracks, startAt: 0)
            },
            onDownload: {
                BeansHaptics.tap()
                showBatchDownload = true
            }
        )
    }

    private var filteredTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "qq-top-\(topList.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            tracks = cached.songs
            loading = false
            errorMessage = nil
            if cache.isFresh(cached), !BeansNetworkStatus.shared.isReachable {
                return
            }
        } else {
            loading = true
            errorMessage = nil
        }
        do {
            let detail = try await QQMusicAPI.shared.topListDetail(topid: topList.id, limit: 100)
            if !detail.songs.isEmpty {
                tracks = detail.songs
                cache.save(detail.songs, for: cacheKey)
            }
            resolvedTrackCount = detail.trackCount
            resolvedPlayCount = detail.playCount
            resolvedDescription = detail.chartDescription
            resolvedCoverURL = detail.coverURL
            loading = false
        } catch {
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                BeansLogger.shared.log(
                    "QQ 排行榜详情后台刷新失败，继续使用缓存 topID=\(topList.id) error=\(error.localizedDescription)",
                    level: .warn
                )
            }
            loading = false
        }
    }
}

// MARK: - QQ 歌单内歌曲

struct QQPlaylistSongsSheet: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var theme: ThemeStore

    let playlist: Playlist
    @State private var tracks: [Song] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""

    var body: some View {
        let _ = theme.accent
        ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                Group {
                if loading {
                    BeansDetailSongsLoadingState(coverSize: 88, rowCount: 10, showsRank: false)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                GlassButton(title: "播放全部", systemName: "play.fill", prominent: true, expandsHorizontally: true) {
                                    guard !filteredTracks.isEmpty else { return }
                                    BeansHaptics.tap()
                                    player.play(songs: filteredTracks, startAt: 0)
                                }
                            }
                            .listRowBackground(Color.clear)
                            .padding(.vertical, 8)
                        }
                        Section {
                            ForEach(Array(filteredTracks.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(song: song, glassRow: true) {
                                    player.play(songs: filteredTracks, startAt: index)
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                            }
                        }
                    }
                    .beansScrollContentBackgroundHidden()
                    .listStyle(.plain)
                }
            }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索歌单内歌曲", "Search playlist songs"))
            .beansDetailProfileToolbar()
        .task { await load() }
    }

    private var filteredTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        loading = true
        errorMessage = nil
        do {
            tracks = try await QQMusicAPI.shared.playlistSongs(listID: playlist.id)
            loading = false
        } catch {
            errorMessage = error.localizedDescription
            loading = false
        }
    }
}

// MARK: - 每日推荐全部歌曲

struct DailySongsSheet: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var auth: AuthStore
    @EnvironmentObject private var theme: ThemeStore

    let songs: [Song]
    let source: SearchProvider
    var onRefreshed: (([Song]) -> Void)? = nil
    @State private var searchText = ""
    @State private var displayedSongs: [Song]
    @State private var isRefreshing = false
    @State private var refreshError: String?
    @State private var showBatchDownload = false
    @AppStorage(BeansBackendSettings.downloadUnlockKey) private var downloadFeatureUnlocked = false

    init(songs: [Song], source: SearchProvider, onRefreshed: (([Song]) -> Void)? = nil) {
        self.songs = songs
        self.source = source
        self.onRefreshed = onRefreshed
        _displayedSongs = State(initialValue: songs)
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                Group {
                if displayedSongs.isEmpty {
                    EmptyStateView(icon: "sparkles", text: "今日推荐加载中，请稍后重试")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let refreshError {
                                Text(refreshError)
                                    .font(BeansFont.appFont(12, .medium))
                                    .foregroundStyle(.red)
                                    .padding(.horizontal, beansDetailContentInset)
                                    .padding(.bottom, 8)
                            }
                            dailyHeader
                            ForEach(Array(filteredSongs.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(
                                    song: song,
                                    showCover: true,
                                    suppressNativeCleanRowGlass: true,
                                    coverSize: 46,
                                    fixedRowHeight: 64,
                                    playbackContext: filteredSongs,
                                    playbackIndex: index
                                ) {
                                    BeansHaptics.tap()
                                    player.play(songs: filteredSongs, startAt: index)
                                }
                                .padding(.horizontal, beansDetailContentInset)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 118)
                    }
                    .beansScrollIndicatorsHidden()
                    .refreshable {
                        await refreshDailySongs()
                    }
                }
            }
            }
            .navigationTitle("今日推荐")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索每日推荐", "Search daily recommendations"))
            .beansDetailProfileToolbar()
            .task {
                await refreshDailySongs()
            }
            .sheet(isPresented: $showBatchDownload) {
                BatchDownloadSheet(songs: filteredSongs, title: "下载每日推荐")
                    .environmentObject(theme)
            }
    }

    private var dailyHeader: some View {
        ChartDetailHeader(
            title: "今日推荐",
            provider: source,
            coverURL: displayedSongs.first?.coverURL,
            trackCount: filteredSongs.count,
            playCount: nil,
            chartDescription: dailyRecommendationDescription,
            filteredCount: filteredSongs.count,
            downloadEnabled: downloadFeatureUnlocked,
            downloadAccessibilityLabel: "批量下载每日推荐",
            onPlay: {
                guard !filteredSongs.isEmpty else { return }
                BeansHaptics.tap()
                player.play(songs: filteredSongs, startAt: 0)
            },
            onDownload: {
                BeansHaptics.tap()
                showBatchDownload = true
            }
        )
    }

    private var dailyRecommendationDescription: String {
        switch source {
        case .netease:
            return beansLocalized(
                "根据你的听歌偏好，每天为你整理一组推荐歌曲。",
                "A fresh set of songs is curated for you every day based on your listening preferences."
            )
        case .qq:
            return beansLocalized(
                "根据你的音乐口味，为你推荐适合今天聆听的歌曲。",
                "Songs selected for today based on your music taste."
            )
        case .kugou:
            return beansLocalized(
                "为你整理的每日推荐歌曲，随时发现新的喜欢。",
                "Daily recommendations picked to help you discover your next favorite songs."
            )
        case .qishui:
            return beansLocalized(
                "汽水音乐暂不提供每日推荐。",
                "Qishui daily recommendations are unavailable."
            )
        case .bilibili:
            return beansLocalized(
                "来自哔哩哔哩音乐榜单的热门视频音轨。",
                "Popular video audio from Bilibili's music ranking."
            )
        }
    }

    private var filteredSongs: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return displayedSongs }
        return displayedSongs.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func refreshDailySongs() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        refreshError = nil
        defer { isRefreshing = false }

        do {
            let refreshed: [Song]
            switch source {
            case .netease:
                refreshed = try await NetEaseAPI.shared.dailyRecommend()
            case .qq:
                refreshed = try await QQMusicAPI.shared.recommendSongs(limit: 30)
            case .kugou:
                if let songs = try? await KugouMusicAPI.shared.everydayRecommend(limit: 30), !songs.isEmpty {
                    refreshed = songs
                } else {
                    refreshed = try await KugouMusicAPI.shared.searchSongs(keyword: "热门歌曲", limit: 30)
                }
            case .qishui:
                refreshed = []
            case .bilibili:
                refreshed = try await BilibiliAPI.shared.recommendedSongs(limit: 30)
            }
            guard !refreshed.isEmpty else { throw BeansDailyRecommendError.empty }
            displayedSongs = refreshed
            onRefreshed?(refreshed)
        } catch {
            refreshError = "刷新失败：\(error.localizedDescription)"
        }
    }
}

private enum BeansDailyRecommendError: LocalizedError {
    case empty

    var errorDescription: String? {
        "当前账号没有返回新的每日推荐内容"
    }
}

private struct ChartPlatformBadge: View {
    let provider: SearchProvider
    var creatorName: String? = nil
    var creatorAvatarURL: URL? = nil

    private var imageName: String {
        switch provider {
        case .netease: return "BrandNetease"
        case .qq: return "BrandQQ"
        case .kugou: return "BrandKugou"
        case .qishui: return "BrandQishui"
        case .bilibili: return "BrandBilibili"
        default: return ""
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            if let creatorAvatarURL {
                CoverImage(url: creatorAvatarURL, size: 22, cornerRadius: 11)
            } else if !imageName.isEmpty {
                Image(imageName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .clipShape(Circle())
            }
            Text(creatorName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? creatorName!
                : beansPlatformName(provider))
                .font(BeansFont.appFont(14, .medium))
                .foregroundStyle(Color.beansComment)
                .lineLimit(1)
        }
    }
}

private struct ChartDetailHeader: View {
    let title: String
    let provider: SearchProvider
    let coverURL: URL?
    let trackCount: Int
    let playCount: Int?
    let chartDescription: String?
    let filteredCount: Int
    let downloadEnabled: Bool
    var creatorName: String? = nil
    var creatorAvatarURL: URL? = nil
    var downloadAccessibilityLabel = "批量下载排行榜"
    let onPlay: () -> Void
    let onDownload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                CoverImage(url: coverURL, size: 120, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 8) {
                    Text(beansChartName(title))
                        .font(BeansFont.appFont(18, .bold))
                        .foregroundStyle(Color.beansLabel)
                        .lineLimit(3)
                    ChartPlatformBadge(
                        provider: provider,
                        creatorName: creatorName,
                        creatorAvatarURL: creatorAvatarURL
                    )
                    Text(beansChartStatsText(trackCount: trackCount, playCount: playCount))
                        .font(BeansFont.appFont(13, .medium))
                        .foregroundStyle(Color.beansComment)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }

            if let chartDescription,
               !chartDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(beansCleanChartDescription(chartDescription))
                    .font(BeansFont.appFont(14))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if filteredCount > 0 {
                Button(action: onPlay) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                        Text("播放全部（\(filteredCount)）")
                    }
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        LinearGradient(
                            colors: [Color.beansAmber, Color.beansAmber.opacity(0.78)],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: Capsule()
                    )
                    .shadow(color: Color.beansAmber.opacity(0.26), radius: 6, y: 2)
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.97))

                if downloadEnabled, filteredCount > 1 {
                    HStack {
                        Spacer()
                        Button(action: onDownload) {
                            Label("批量下载", systemImage: "arrow.down.to.line.compact")
                                .font(BeansFont.appFont(12, .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(downloadAccessibilityLabel)
                        .help("批量下载")
                    }
                }
            }
        }
        .padding(.horizontal, beansDetailContentInset)
        .padding(.bottom, 14)
    }
}

private let beansDetailContentInset: CGFloat = 22

private func beansChartStatsText(trackCount: Int, playCount: Int?) -> String {
    var parts = [beansLocalized("\(trackCount) 首", "\(trackCount) songs")]
    if let playCount, playCount > 0 {
        parts.append(beansLocalized("\(beansCompactChartNumber(playCount)) 次播放", "\(beansCompactChartNumber(playCount)) plays"))
    }
    return parts.joined(separator: " · ")
}

private func beansCompactChartNumber(_ value: Int) -> String {
    let number = Double(max(0, value))
    let divisor: Double
    let suffix: String
    switch number {
    case 1_000_000_000...:
        divisor = 1_000_000_000
        suffix = "B"
    case 1_000_000...:
        divisor = 1_000_000
        suffix = "M"
    case 1_000...:
        divisor = 1_000
        suffix = "K"
    default:
        return String(value)
    }
    let text = String(format: "%.1f", number / divisor)
    return "\(text.hasSuffix(".0") ? String(text.dropLast(2)) : text)\(suffix)"
}

private func beansCleanChartDescription(_ value: String) -> String {
    value
        .replacingOccurrences(of: "<br>", with: " ", options: .caseInsensitive)
        .replacingOccurrences(of: "<br/>", with: " ", options: .caseInsensitive)
        .replacingOccurrences(of: "<br />", with: " ", options: .caseInsensitive)
        .replacingOccurrences(of: "\\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - 排行榜详情

struct TopListDetailView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var auth: AuthStore

    let topList: TopList
    @State private var tracks: [Song] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var showBatchDownload = false
    @State private var resolvedPlaylistInfo: Playlist?
    @AppStorage(BeansBackendSettings.downloadUnlockKey) private var downloadFeatureUnlocked = false

    init(topList: TopList) {
        self.topList = topList
        let cached = DetailSongsCache.shared.cachedSongs(for: "netease-top-\(topList.id)")
        _tracks = State(initialValue: cached?.songs ?? [])
        _loading = State(initialValue: cached?.songs.isEmpty ?? true)
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                Group {
                if loading {
                    BeansDetailSongsLoadingState(coverSize: 88, rowCount: 10, showsRank: false)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            header
                            ForEach(Array(filteredTracks.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(
                                    song: song,
                                    showCover: true,
                                    suppressNativeCleanRowGlass: true,
                                    coverSize: 46,
                                    fixedRowHeight: 64,
                                    playbackContext: filteredTracks,
                                    playbackIndex: index
                                ) {
                                    player.play(songs: filteredTracks, startAt: index)
                                }
                                .padding(.horizontal, beansDetailContentInset)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 118)
                    }
                    .beansScrollIndicatorsHidden()
                }
            }
            }
            .navigationTitle(beansChartName(topList.name))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索榜单歌曲", "Search chart songs"))
            .beansDetailProfileToolbar()
        .task { await load() }
        .sheet(isPresented: $showBatchDownload) {
            BatchDownloadSheet(songs: filteredTracks, title: "下载排行榜")
                .environmentObject(theme)
        }
    }

    private var header: some View {
        ChartDetailHeader(
            title: topList.name,
            provider: .netease,
            coverURL: resolvedPlaylistInfo?.coverURL ?? topList.coverURL,
            trackCount: resolvedPlaylistInfo?.trackCount ?? topList.trackCount ?? tracks.count,
            playCount: resolvedPlaylistInfo?.playCount ?? topList.playCount,
            chartDescription: resolvedPlaylistInfo?.playlistDescription ?? topList.chartDescription,
            filteredCount: filteredTracks.count,
            downloadEnabled: downloadFeatureUnlocked,
            creatorName: resolvedPlaylistInfo?.creatorName ?? topList.creatorName,
            // Keep the avatar URL from the first chart snapshot stable while
            // the richer playlist metadata arrives. Replacing it mid-render
            // makes the native cover loader briefly show an empty frame.
            creatorAvatarURL: topList.creatorAvatarURL ?? resolvedPlaylistInfo?.creatorAvatarURL,
            onPlay: {
                BeansHaptics.tap()
                player.play(songs: filteredTracks, startAt: 0)
            },
            onDownload: {
                BeansHaptics.tap()
                showBatchDownload = true
            }
        )
    }

    private var filteredTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "netease-top-\(topList.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            tracks = cached.songs
            loading = false
            errorMessage = nil
            if cache.isFresh(cached), !BeansNetworkStatus.shared.isReachable {
                return
            }
        } else {
            loading = true
            errorMessage = nil
        }
        do {
            let songs = try await NetEaseAPI.shared.playlistTracks(id: topList.id)
            if !songs.isEmpty {
                tracks = songs
                cache.save(songs, for: cacheKey)
            }
            resolvedPlaylistInfo = try? await NetEaseAPI.shared.playlistInfo(id: topList.id)
            loading = false
        } catch {
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                BeansLogger.shared.log(
                    "网易云排行榜详情后台刷新失败，继续使用缓存 id=\(topList.id) error=\(error.localizedDescription)",
                    level: .warn
                )
            }
            loading = false
        }
    }
}

// MARK: - 酷狗排行榜详情

struct KugouTopListDetailView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss

    let topList: KugouTopInfo
    @State private var tracks: [Song] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var showBatchDownload = false
    @AppStorage(BeansBackendSettings.downloadUnlockKey) private var downloadFeatureUnlocked = false

    init(topList: KugouTopInfo) {
        self.topList = topList
        let cached = DetailSongsCache.shared.cachedSongs(for: "kugou-top-\(topList.id)")
        _tracks = State(initialValue: cached?.songs ?? [])
        _loading = State(initialValue: cached?.songs.isEmpty ?? true)
    }

    var body: some View {
        let _ = theme.accent
        ZStack {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
                Group {
                if loading {
                    BeansDetailSongsLoadingState(coverSize: 88, rowCount: 10, showsRank: false)
                } else if let errorMessage {
                    ErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                } else if tracks.isEmpty {
                    EmptyStateView(icon: "music.note.list", text: beansLocalized("该排行榜暂无歌曲", "This chart has no songs yet"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            header
                            ForEach(Array(filteredTracks.enumerated()), id: \.element.identityKey) { index, song in
                                SongCell(
                                    song: song,
                                    showCover: true,
                                    suppressNativeCleanRowGlass: true,
                                    coverSize: 46,
                                    fixedRowHeight: 64,
                                    playbackContext: filteredTracks,
                                    playbackIndex: index
                                ) {
                                    player.play(songs: filteredTracks, startAt: index)
                                }
                                .padding(.horizontal, beansDetailContentInset)
                            }
                        }
                        .padding(.top, 12)
                        .padding(.bottom, 118)
                    }
                    .beansScrollIndicatorsHidden()
                }
            }
            }
            .navigationTitle(beansChartName(topList.name))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: beansLocalized("搜索榜单歌曲", "Search chart songs"))
            .beansDetailProfileToolbar()
        .task { await load() }
        .sheet(isPresented: $showBatchDownload) {
            BatchDownloadSheet(songs: filteredTracks, title: "下载排行榜")
                .environmentObject(theme)
        }
    }

    private var header: some View {
        ChartDetailHeader(
            title: topList.name,
            provider: .kugou,
            coverURL: topList.coverURL,
            trackCount: topList.trackCount ?? tracks.count,
            playCount: topList.playCount,
            chartDescription: topList.chartDescription,
            filteredCount: filteredTracks.count,
            downloadEnabled: downloadFeatureUnlocked,
            onPlay: {
                BeansHaptics.tap()
                player.play(songs: filteredTracks, startAt: 0)
            },
            onDownload: {
                BeansHaptics.tap()
                showBatchDownload = true
            }
        )
    }

    private var filteredTracks: [Song] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return tracks }
        return tracks.filter { song in
            song.name.lowercased().contains(kw)
                || song.artists.lowercased().contains(kw)
                || song.album.lowercased().contains(kw)
        }
    }

    @MainActor
    private func load() async {
        let cache = DetailSongsCache.shared
        let cacheKey = "kugou-top-\(topList.id)"
        if let cached = cache.cachedSongs(for: cacheKey) {
            tracks = cached.songs
            loading = false
            errorMessage = nil
            if cache.isFresh(cached), !BeansNetworkStatus.shared.isReachable {
                return
            }
        } else {
            loading = true
            errorMessage = nil
        }
        do {
            let songs = try await KugouMusicAPI.shared.rankSongs(rankID: topList.id)
            if !songs.isEmpty {
                tracks = songs
                cache.save(songs, for: cacheKey)
            }
            loading = false
        } catch {
            if tracks.isEmpty {
                errorMessage = error.localizedDescription
            } else {
                BeansLogger.shared.log(
                    "酷狗排行榜详情后台刷新失败，继续使用缓存 id=\(topList.id) error=\(error.localizedDescription)",
                    level: .warn
                )
            }
            loading = false
        }
    }
}

