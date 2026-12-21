import SwiftUI

// MARK: - 播放缓存列表管理页（v2.1.1）
/// 「我的」→「缓存管理」进入：按 NAS / 在线分段查看已缓存歌曲，
/// 支持左滑删除单条、点击行直接播放缓存文件（localFileURL 走离线播放链路）。
struct NASCacheListView: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case nas = "NAS"
        case online = "在线"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .nas
    @State private var nasEntries: [NASMediaCache.CacheEntry] = []
    @State private var onlineEntries: [NASMediaCache.CacheEntry] = []
    @State private var usageText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("范围", selection: $tab) {
                        ForEach(Tab.allCases) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                let entries = tab == .nas ? nasEntries : onlineEntries
                Section {
                    if entries.isEmpty {
                        Text("暂无缓存歌曲")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 18)
                    } else {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                        .onDelete { offsets in
                            let targets = offsets.map { entries[$0] }
                            for entry in targets {
                                NASMediaCache.shared.removeEntry(entry)
                            }
                            reload()
                        }
                    }
                } header: {
                    Text(tab == .nas ? "共 \(nasEntries.count) 首" : "共 \(onlineEntries.count) 首")
                } footer: {
                    Text(usageText)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("缓存列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(role: .destructive) {
                        NASMediaCache.shared.clearAll()
                        reload()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("清空全部缓存")
                }
            }
            .onAppear(perform: reload)
        }
    }

    private func row(_ entry: NASMediaCache.CacheEntry) -> some View {
        Button {
            play(entry)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color.beansAmber)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.title).font(.body).lineLimit(1)
                    Text(entry.artist)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(Self.sizeText(entry.sizeBytes))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(Self.dateText(entry.addedAt))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 点击播放：用缓存文件重建 Song（localFileURL），走现有离线播放链路。
    private func play(_ entry: NASMediaCache.CacheEntry) {
        guard let domain = NASMediaCache.Domain(rawValue: entry.domain) else { return }
        let file = cachedFileURL(for: entry, domain: domain)
        let song = Song(
            id: NASMediaCache.stableSongID(from: entry.identifier),
            name: entry.title,
            artists: entry.artist,
            album: entry.album,
            coverURL: nil,
            duration: entry.duration,
            source: SongSource(rawValue: entry.sourceRaw) ?? .netease,
            fee: entry.fee,
            localFileURL: file
        )
        player.play(songs: [song], startAt: 0)
    }

    private func cachedFileURL(for entry: NASMediaCache.CacheEntry, domain: NASMediaCache.Domain) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches
            .appendingPathComponent("NASMedia", isDirectory: true)
            .appendingPathComponent(domain.rawValue, isDirectory: true)
            .appendingPathComponent(NASMediaCache.cacheKey(entry.identifier) + "." + entry.ext)
    }

    private func reload() {
        nasEntries = NASMediaCache.shared.entries(for: .nas)
        onlineEntries = NASMediaCache.shared.entries(for: .online)
        let usage = NASMediaCache.shared.totalUsage()
        usageText = Self.sizeText(usage.bytes) + " · 共 \(usage.count) 首"
    }

    private static func sizeText(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
        if mb < 0.1 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", mb)
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
