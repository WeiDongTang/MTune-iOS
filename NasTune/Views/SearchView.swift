import SwiftUI

enum SearchHistory {
    static let key = "nt.search.history"
    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func save(_ items: [String]) { UserDefaults.standard.set(items, forKey: key) }
}

// MARK: ② 统一搜索：音源 chips + 历史胶囊 + 跨源去重分组
struct SearchView: View {
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var settings: SettingsStore
    @State private var query = ""
    @State private var results: [Track] = []
    @State private var isSearching = false
    @State private var history: [String] = SearchHistory.load()
    @State private var enabledSources: Set<SourceID> = []
    @State private var downloadTarget: Track?

    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private var owned: [Track] { results.filter { $0.sourceID.isOwned } }
    private var thirdParty: [Track] { results.filter { $0.sourceID.isThirdParty } }

    var body: some View {
        List {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(title: "全源聚合", id: nil)
                        ForEach(SourceID.allCases.filter { $0.isThirdParty }, id: \.self) { sid in
                            chip(title: sid.displayName, id: sid)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            } header: {
                Text("音源 · 选中态用品牌色，不用红色")
            }

            if !history.isEmpty {
                Section {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(history, id: \.self) { word in
                            Button {
                                query = word
                                Task { await performSearch() }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "clock").font(.caption2)
                                    Text(word).font(.ntCap).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(NT.surface2)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                } header: {
                    HStack {
                        Text("历史搜索")
                        Spacer()
                        Button("清空") {
                            history = []
                            SearchHistory.save([])
                        }
                        .font(.ntCap2)
                    }
                }
            }

            if !results.isEmpty {
                if !owned.isEmpty {
                    Section {
                        ForEach(owned) { track in
                            resultRow(track, badge: "优选 · 已下载可离线")
                        }
                    } header: { Text("群晖自有 · 优先") }
                }
                Section {
                    if thirdParty.isEmpty {
                        Text("未配置第三方元数据 Provider（App 只提供聚合框架，不内置平台实现）")
                            .font(.ntCap2)
                            .foregroundColor(NT.ink3)
                    } else {
                        ForEach(thirdParty) { track in
                            resultRow(track, badge: "未下载 · 可选音质")
                        }
                    }
                } header: { Text("第三方音源") }
            } else if !query.isEmpty && !isSearching {
                Section {
                    EmptyStateView(systemImage: "magnifyingglass",
                                   title: "没有找到「\(query)」",
                                   detail: "群晖自有库已检索。第三方曲库需要自行配置元数据 Provider。")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $query, prompt: "搜索歌曲 / 歌手 / 专辑")
        .onSubmit(of: .search) { Task { await performSearch() } }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isSearching { ProgressView() }
            }
        }
        .sheet(item: $downloadTarget) { track in
            DownloadSheet(track: track)
        }
    }

    private func chip(title: String, id: SourceID?) -> some View {
        let selected: Bool = {
            if let id = id { return enabledSources.contains(id) }
            return enabledSources.isEmpty
        }()
        return Button {
            if let id = id {
                if enabledSources.contains(id) { enabledSources.remove(id) }
                else { enabledSources.insert(id) }
            } else {
                enabledSources = []
            }
        } label: {
            Text(title)
                .font(.ntCap.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? NT.brandSoft : NT.surface2)
                .foregroundColor(selected ? NT.brand : NT.ink2)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(selected ? NT.brandSolid : Color.clear, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func resultRow(_ track: Track, badge: String) -> some View {
        TrackRowView(track: track,
                     downloadState: nil,
                     onDownload: { downloadTarget = track })
            .contentShape(Rectangle())
            .onTapGesture { player.play(track: track, in: results) }
            .overlay(alignment: .bottomTrailing) {
                StatusChip(text: badge, style: track.sourceID.isOwned ? .solid : .dashed)
                    .padding(.trailing, 46)
                    .padding(.bottom, 2)
            }
    }

    private func performSearch() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }

        var list = history.filter { $0 != q }
        list.insert(q, at: 0)
        history = Array(list.prefix(12))
        SearchHistory.save(history)

        // MetadataProvider 做跨源聚合 + 归一化去重；未注册的平台 Provider 返回空
        await library.unifiedSearch(q)
        results = library.searchResults
    }
}
