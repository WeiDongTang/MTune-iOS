import SwiftUI
import Foundation
import Combine
import UIKit

// MARK: ⑤ 全屏 Now Playing（借鉴圆形唱片 + 模糊取色 + 红进度条 + 底部功能行）
// v2.2：全部文字/控件改用 NT 动态色，浅色模式下不再出现「白字压浅底」。
struct NowPlayingView: View {
    @EnvironmentObject var player: PlayerEngine
    @State private var showDownloadSheet = false

    var body: some View {
        ZStack {
            ambientBackground
            NowPlayingContent(showDownloadSheet: $showDownloadSheet,
                              discSize: 236, isSheet: true)
        }
        .sheet(isPresented: $showDownloadSheet) {
            if let track = player.current { DownloadSheet(track: track) }
        }
    }

    /// 封面放大模糊作为氛围背景（等效「取色模糊」，无需额外取色算法）
    private var ambientBackground: some View {
        ZStack {
            NT.canvas
            if let url = player.current?.artworkURL {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                            .blur(radius: 70)
                            .opacity(0.32)
                    }
                }
            }
            LinearGradient(colors: [Color.clear, NT.canvas.opacity(0.92)],
                           startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 共用主体（iPhone sheet 与 iPad Detail 栏复用）
struct NowPlayingContent: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var downloads: DownloadManager
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var showDownloadSheet: Bool
    let discSize: CGFloat
    let isSheet: Bool

    @State private var rotating = false
    @State private var copiedMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            if isSheet {
                Capsule()
                    .fill(NT.ink3)
                    .frame(width: 34, height: 4)
                    .padding(.top, 9)
                    .padding(.bottom, 4)
            }

            HStack {
                if isSheet {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(NT.ink)
                    }
                    .frame(width: NT.touchMin, height: NT.touchMin)
                    .accessibilityLabel("收起播放器")
                } else {
                    Text("正在播放")
                        .font(.ntCap.weight(.semibold))
                        .foregroundColor(NT.ink2)
                }
                Spacer()
                if let source = player.current?.sourceID {
                    SourcePill(source: source)
                }
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 10)

            // 圆形唱片：封面缺失 / 非方图由 ArtworkView 的占位与 scaledToFill 兜底
            ArtworkView(url: player.current?.artworkURL,
                        size: discSize, circular: true)
                .overlay(Circle().stroke(NT.hairline, lineWidth: 1))
                .shadow(color: NT.ink3.opacity(0.35), radius: 24, x: 0, y: 12)
                .rotationEffect(.degrees(rotating ? 360 : 0))
                .animation(reduceMotion ? nil :
                            Animation.linear(duration: 24).repeatForever(autoreverses: false),
                           value: rotating)
                .onAppear { rotating = player.isPlaying && !reduceMotion }
                .onChange(of: player.isPlaying) { value in
                    rotating = value && !reduceMotion
                }

            Spacer(minLength: 12)

            Text(player.current?.title ?? "未在播放")
                .font(.title2.weight(.bold))
                .foregroundColor(NT.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(player.current?.artist ?? "")
                .font(.ntSub)
                .foregroundColor(NT.ink2)
                .lineLimit(1)

            // 胶囊行：来源 / 音质（可点开下载 sheet）/ 倍速 / 下载状态
            HStack(spacing: 6) {
                if let source = player.current?.sourceID {
                    StatusChip(text: "来源 · \(source.displayName)", style: .solid)
                }
                Button { showDownloadSheet = true } label: {
                    StatusChip(text: "\(player.quality.label) ⌄", style: .brand)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择下载音质")
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button {
                            player.setRate(rate)
                        } label: {
                            if player.playbackRate == rate {
                                Label(rateLabel(rate), systemImage: "checkmark")
                            } else {
                                Text(rateLabel(rate))
                            }
                        }
                    }
                } label: {
                    StatusChip(text: rateLabel(player.playbackRate), style: .brand)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("选择播放倍速")
                StatusChip(text: downloadLabel,
                           style: downloadLabel == "未下载" ? .dashed : .solid)
            }
            .padding(.top, 12)

            // 红色只用于「此刻正在播放」的进度
            VStack(spacing: 5) {
                Slider(value: Binding(
                    get: { player.currentTime },
                    set: { player.seek(to: $0) }
                ), in: 0...max(1, player.duration))
                .tint(NT.playing)
                HStack {
                    Text(timeString(player.currentTime))
                    Spacer()
                    Text(timeString(player.duration))
                }
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(NT.ink2)
            }
            .padding(.horizontal, 26)
            .padding(.top, 14)

            // 播控
            HStack(spacing: 34) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill").font(.title2)
                }
                .accessibilityLabel("上一首")
                Button { player.toggle() } label: {
                    ZStack {
                        // 圆形主按钮：用 ink 作底、canvas 作图标色，深浅两套下都保持反差
                        Circle().fill(NT.ink).frame(width: 64, height: 64)
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24))
                            .foregroundColor(NT.canvas)
                    }
                }
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.title2)
                }
                .accessibilityLabel("下一首")
            }
            .foregroundColor(NT.ink)
            .padding(.vertical, 16)

            // 底部功能行：v2.4 全部改为有实际动作（此前菜单三项 / 红心 / 倍速都是空壳）
            HStack(spacing: 0) {
                Menu {
                    Button {
                        UIPasteboard.general.string = trackInfoText
                        copiedMessage = "已复制曲目信息"
                    } label: {
                        Label("复制曲目信息", systemImage: "doc.on.doc")
                    }
                    if player.current?.sourceID.isOwned == true {
                        Button {
                            NotificationCenter.default.post(name: .ntOpenSearch, object: nil)
                        } label: {
                            Label("搜索同名曲目", systemImage: "magnifyingglass")
                        }
                    }
                    Button {
                        player.isQueuePresented = true
                    } label: {
                        Label("查看播放队列", systemImage: "list.bullet")
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17))
                }
                .accessibilityLabel("更多操作")
                Spacer()
                Button {
                    if let id = player.current?.id { settings.toggleFavorite(id) }
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundColor(isFavorite ? NT.playing : NT.ink)
                }
                .accessibilityLabel(isFavorite ? "取消收藏" : "收藏")
                Spacer()
                Button { showDownloadSheet = true } label: {
                    Image(systemName: "arrow.down.circle")
                        .padding(5)
                        .background(NT.surface2)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                }
                .accessibilityLabel("下载当前歌曲")
                Spacer()
                Button { cycleQuality() } label: {
                    Image(systemName: "waveform")
                }
                .accessibilityLabel("循环切换播放音质")
                Spacer()
                AirPlayButton().frame(width: 30, height: 30)
                Spacer()
                Button { player.isQueuePresented = true } label: {
                    Image(systemName: "list.bullet")
                }
                .accessibilityLabel("播放队列")
            }
            .font(.system(size: 17))
            .foregroundColor(NT.ink)
            .padding(.horizontal, 26)
            .padding(.top, 6)

            // 非阻塞状态反馈：解析中 / 自动换源 / 降音质 / 失败重试
            resolutionFeedback
                .padding(.top, 10)
                .padding(.bottom, isSheet ? 22 : 16)

            if let copiedMessage = copiedMessage {
                Text(copiedMessage)
                    .font(.ntCap2)
                    .foregroundColor(NT.brand)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            self.copiedMessage = nil
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var resolutionFeedback: some View {
        switch player.resolution {
        case .resolving:
            toast("正在解析播放链接…")
        case .fallback(let source, let reason):
            toast("已自动切至 \(source.displayName) · \(reason)")
        case .downgraded(let quality):
            toast("已降至 \(quality.label)")
        case .failed(let message):
            HStack(spacing: 10) {
                toast(message)
                Button("重试") { player.retryCurrent() }
                    .font(.ntCap2.weight(.semibold))
                    .foregroundColor(NT.amber)
            }
        default:
            EmptyView()
        }
    }

    private func toast(_ text: String) -> some View {
        Text(text)
            .font(.ntCap2)
            .foregroundColor(NT.ink)
            .lineLimit(2)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(NT.surface2)
            .overlay(RoundedRectangle(cornerRadius: 9)
                .stroke(NT.hairline, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 9))
    }

    private var isFavorite: Bool {
        guard let id = player.current?.id else { return false }
        return settings.isFavorite(id)
    }

    private var trackInfoText: String {
        guard let t = player.current else { return "" }
        return "\(t.title) - \(t.artist)\n专辑：\(t.album ?? "未知")\n来源：\(t.sourceID.displayName)\n音质：\(player.quality.label)"
    }

    private func rateLabel(_ rate: Double) -> String {
        String(format: "%g", rate) + "x"
    }

    /// 按该源可用档位循环切换播放音质（替代此前粗暴的 flac ↔ 320k 二选一）
    private func cycleQuality() {
        let list = MusicQuality.supported(for: player.current?.sourceID ?? .netease)
        guard !list.isEmpty else { return }
        if let idx = list.firstIndex(of: player.quality) {
            player.setQuality(list[(idx + 1) % list.count])
        } else {
            player.setQuality(list[0])
        }
    }

    private var downloadLabel: String {
        guard let id = player.current?.id else { return "未下载" }
        if let state = downloads.tasks.first(where: { $0.trackID == id })?.state {
            return TrackRowView.label(for: state)
        }
        return "未下载"
    }

    private func timeString(_ value: TimeInterval) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let total = Int(value)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

// MARK: - iPad Detail 栏常驻 Now Playing
struct PadNowPlayingPanel: View {
    @EnvironmentObject var player: PlayerEngine
    @State private var showDownloadSheet = false

    var body: some View {
        NowPlayingContent(showDownloadSheet: $showDownloadSheet,
                          discSize: 208, isSheet: false)
            .padding(.horizontal, 28)
            .sheet(isPresented: $showDownloadSheet) {
                if let track = player.current { DownloadSheet(track: track) }
            }
    }
}
