import SwiftUI

// MARK: - 混合播放队列（两类源混排，但不假装能力相同）
struct QueueView: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.dismiss) private var dismiss
    var embedded: Bool = false

    var body: some View {
        List {
            if let current = player.current {
                Section {
                    HStack(spacing: 10) {
                        ArtworkView(url: current.artworkURL, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(current.title)
                                .font(.ntSub.weight(.semibold))
                                .foregroundColor(NT.ink)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                SourcePill(source: current.sourceID)
                                StatusChip(text: "正在播放", style: .playing)
                            }
                        }
                        Spacer()
                    }
                } header: { Text("当前") }
            }

            Section {
                ForEach(player.queue.indices, id: \.self) { index in
                    let track = player.queue[index]
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(NT.ink3)
                            .frame(width: 20)
                        TrackRowView(track: track, downloadState: nil,
                                     showChevron: false)
                        if index == player.currentIndex {
                            StatusChip(text: "播放中", style: .playing)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { player.jump(to: index) }
                }
                .onMove { source, destination in
                    player.move(from: source, to: destination)
                }
                .onDelete { offsets in
                    player.remove(at: offsets)
                }
            } header: {
                Text("队列 · \(player.queue.count) 首 · 来源可混排，能力按各自标签")
            }

            if player.queue.isEmpty {
                Section {
                    EmptyStateView(systemImage: "list.bullet",
                                   title: "队列为空",
                                   detail: "从资料库或搜索结果点选歌曲即可开始播放。")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("播放队列")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { EditButton() }
            if !embedded {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
