import SwiftUI
import Foundation

// MARK: - 已下载歌曲记录

/// 一条已下载歌曲的展示记录。`fileName` 即主键，目录扫描与登记索引会合并，
/// 因此旧版本 / 批量下载遗留的文件也能被管理页看到。
struct DownloadedTrack: Identifiable, Hashable, Codable {
    var fileName: String
    var title: String
    var artist: String
    var quality: String
    var addedAt: TimeInterval
    var fileSize: Int64

    var id: String { fileName }

    var fileURL: URL {
        Self.downloadsDirectory.appendingPathComponent(fileName)
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    /// 与 DownloadManager / BatchDownloadManager 使用的目录保持完全一致。
    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NasTuneDownloads", isDirectory: true)
    }

    var formattedSize: String {
        let bytes = Double(max(fileSize, 0))
        if bytes >= 1024 * 1024 * 1024 { return String(format: "%.2f GB", bytes / 1024 / 1024 / 1024) }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", bytes / 1024 / 1024) }
        if bytes >= 1024 { return String(format: "%.0f KB", bytes / 1024) }
        return "\(fileSize) B"
    }

    var formattedDate: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: Date(timeIntervalSince1970: addedAt))
    }
}

// MARK: - 下载库（持久化索引 + 目录扫描）

@MainActor
final class DownloadLibraryStore: ObservableObject {
    static let shared = DownloadLibraryStore()

    @Published private(set) var items: [DownloadedTrack] = []

    let downloadsDirectory: URL
    private let indexURL: URL
    private let audioExtensions: Set<String> = [
        "mp3", "flac", "m4a", "aac", "wav", "ogg", "aiff", "aif", "alac", "ape", "wma", "opus"
    ]

    private init() {
        let dir = DownloadedTrack.downloadsDirectory
        downloadsDirectory = dir
        indexURL = dir.appendingPathComponent("index.json", isDirectory: false)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 音频文件不应占用用户的 iCloud 备份配额
        var mutableURL = dir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
        refresh()
    }

    var totalSize: Int64 { items.reduce(0) { $0 + max($1.fileSize, 0) } }

    var formattedTotalSize: String {
        let bytes = Double(max(totalSize, 0))
        if bytes >= 1024 * 1024 * 1024 { return String(format: "%.2f GB", bytes / 1024 / 1024 / 1024) }
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", bytes / 1024 / 1024) }
        return String(format: "%.0f KB", bytes / 1024)
    }

    /// 下载成功后登记更准确的歌名 / 艺人 / 音质，并刷新列表。
    func register(url: URL, song: Song, quality: DownloadQuality) {
        let fileManager = FileManager.default
        var name = url.lastPathComponent
        guard !name.isEmpty else { return }
        // 调用方若指定了管理目录以外的位置，复制一份进来以便统一管理。
        let standardizedDir = downloadsDirectory.standardizedFileURL.path
        if url.deletingLastPathComponent().standardizedFileURL.path != standardizedDir,
           fileManager.fileExists(atPath: url.path) {
            let dest = uniqueDestination(for: name)
            do {
                try fileManager.copyItem(at: url, to: dest)
                name = dest.lastPathComponent
            } catch { return }
        }
        let attrs = try? fileManager.attributesOfItem(atPath: downloadsDirectory.appendingPathComponent(name).path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let track = DownloadedTrack(
            fileName: name,
            title: song.name,
            artist: song.artists,
            quality: quality.displayName,
            addedAt: Date().timeIntervalSince1970,
            fileSize: size
        )
        var index = loadIndex()
        index.removeAll { $0.fileName == name }
        index.append(track)
        writeIndex(index)
        refresh()
    }

    /// 目录扫描 + 索引合并：索引里有元数据就用索引，没有则从文件名推断。
    func refresh() {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: downloadsDirectory.path)) ?? []
        let indexed = Dictionary(loadIndex().map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [DownloadedTrack] = []

        for name in names where audioExtensions.contains((name as NSString).pathExtension.lowercased()) {
            let url = downloadsDirectory.appendingPathComponent(name)
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let created = (attrs?[.creationDate] as? Date)?.timeIntervalSince1970
                ?? (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970
                ?? Date().timeIntervalSince1970

            if var record = indexed[name] {
                record.fileSize = size
                if record.addedAt <= 0 { record.addedAt = created }
                result.append(record)
            } else {
                let stem = (name as NSString).deletingPathExtension
                let parts = stem.components(separatedBy: " - ")
                let title = parts.first?.isEmpty == false ? parts.first! : stem
                let artist = parts.dropFirst().joined(separator: " - ")
                result.append(DownloadedTrack(
                    fileName: name,
                    title: title,
                    artist: artist,
                    quality: (name as NSString).pathExtension.uppercased(),
                    addedAt: created,
                    fileSize: size
                ))
            }
        }

        result.sort { $0.addedAt > $1.addedAt }
        items = result
        writeIndex(result)
    }

    func delete(_ track: DownloadedTrack) {
        try? FileManager.default.removeItem(at: track.fileURL)
        refresh()
    }

    func deleteAll() {
        for track in items {
            try? FileManager.default.removeItem(at: track.fileURL)
        }
        items = []
        writeIndex([])
    }

    private func uniqueDestination(for name: String) -> URL {
        let fileManager = FileManager.default
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = downloadsDirectory.appendingPathComponent(name)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let suffix = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = downloadsDirectory.appendingPathComponent(suffix)
            index += 1
        }
        return candidate
    }

    private func loadIndex() -> [DownloadedTrack] {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([DownloadedTrack].self, from: data) else { return [] }
        return list
    }

    private func writeIndex(_ list: [DownloadedTrack]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}

// MARK: - 下载管理页

struct DownloadLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = DownloadLibraryStore.shared
    @State private var shareItem: ShareFileItem?
    @State private var showDeleteAllConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if store.items.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            summaryBar
                            ForEach(store.items) { track in
                                trackRow(track)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 40)
                    }
                    .beansScrollIndicatorsHidden()
                }
            }
            .navigationTitle("下载管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !store.items.isEmpty {
                        Button("全部删除", role: .destructive) {
                            showDeleteAllConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog("删除全部已下载歌曲？", isPresented: $showDeleteAllConfirm, titleVisibility: .visible) {
                Button("删除全部", role: .destructive) {
                    store.deleteAll()
                    BeansHaptics.success()
                    ToastCenter.shared.show("已清空下载")
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此操作会从本机移除所有已下载音频文件，无法撤销。")
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .onAppear { store.refresh() }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.beansComment.opacity(0.6))
            Text("还没有下载的歌曲")
                .font(BeansFont.appFont(17, .semibold))
                .foregroundStyle(Color.beansLabel)
            Text("在歌曲列表或播放页下载后，文件会出现在这里，可随时分享或删除。")
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansComment)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summaryBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "internaldrive")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
            Text("共 \(store.items.count) 首")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            Spacer()
            Text("占用 \(store.formattedTotalSize)")
                .font(BeansFont.appFont(12))
                .foregroundStyle(Color.beansComment)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private func trackRow(_ track: DownloadedTrack) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "music.note")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.beansAmber)
                .frame(width: 34, height: 34)
                .background(Color.beansGlassFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(BeansFont.appFont(14, .semibold))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                Text(track.artist.isEmpty ? track.fileName : track.artist)
                    .font(BeansFont.appFont(11))
                    .foregroundStyle(Color.beansComment)
                    .lineLimit(1)
                Text("\(track.quality) · \(track.formattedSize) · \(track.formattedDate)")
                    .font(BeansFont.appFont(10.5))
                    .foregroundStyle(Color.beansComment.opacity(0.8))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    shareItem = ShareFileItem(url: track.fileURL)
                    BeansHaptics.tap()
                } label: {
                    Label("分享", systemImage: "square.and.arrow.up")
                }
                Button(role: .destructive) {
                    store.delete(track)
                    BeansHaptics.success()
                    ToastCenter.shared.show("已删除")
                } label: {
                    Label("删除", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 19))
                    .foregroundStyle(Color.beansComment)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(12)
        .background {
            BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}
