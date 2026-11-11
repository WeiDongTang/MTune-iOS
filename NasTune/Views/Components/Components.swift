import SwiftUI
import MediaPlayer

// MARK: - 来源角标
/// 群晖 = 实心浅底「NAS」；第三方 = 虚线描边「源·平台名」。
/// 不依赖颜色区分来源（色觉障碍 / 灰度截图下仍可分辨）。
struct SourcePill: View {
    let source: SourceID

    var body: some View {
        Text(source.isOwned ? "NAS" : "源·\(source.displayName)")
            .font(.ntCap2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(source.isOwned ? NT.surface2 : Color.clear)
            .foregroundColor(source.isOwned ? NT.ink : NT.ink2)
            .overlay(
                RoundedRectangle(cornerRadius: NT.pillRadius, style: .continuous)
                    .stroke(NT.ink3.opacity(0.8),
                            style: StrokeStyle(lineWidth: 1,
                                               dash: source.isOwned ? [] : [3, 2]))
            )
            .clipShape(RoundedRectangle(cornerRadius: NT.pillRadius, style: .continuous))
            .accessibilityLabel("来源：\(source.displayName)")
    }
}

// MARK: - 能力 / 状态胶囊
/// 能力状态一律靠线型、透明度、删除线、图标、文案表达，不用红绿。
enum ChipStyle {
    case solid      // 已下载 / 已完成
    case dashed     // 未下载 / 仅在线
    case dim        // 失效
    case amber      // 唯一警示色
    case playing    // 红色：只表示「此刻正在播放」
    case brand      // 选中态（品牌靛蓝）
}

struct StatusChip: View {
    let text: String
    var style: ChipStyle = .solid
    var strikethrough: Bool = false

    var body: some View {
        Text(text)
            .font(.ntCap2.weight(.medium))
            .lineLimit(1)
            .strikethrough(strikethrough, color: NT.ink3)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background)
            .foregroundColor(foreground)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(border, lineWidth: style == .dashed || style == .dim ? 1 : 0)
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .opacity(style == .dim ? 0.55 : 1)
    }

    private var background: Color {
        switch style {
        case .solid:    return NT.surface2
        case .dashed:   return Color.clear
        case .dim:      return Color.clear
        case .amber:    return NT.amberSoft
        case .playing:  return NT.playing.opacity(0.18)
        case .brand:    return NT.brandSoft
        }
    }

    private var foreground: Color {
        switch style {
        case .solid:    return NT.ink
        case .dashed:   return NT.ink2
        case .dim:      return NT.ink3
        case .amber:    return NT.amber
        case .playing:  return NT.playing
        case .brand:    return NT.brand
        }
    }

    private var border: Color {
        switch style {
        case .dashed, .dim: return NT.ink3.opacity(0.7)
        case .brand:        return NT.brandSolid
        case .amber:        return NT.amber.opacity(0.5)
        default:            return Color.clear
        }
    }
}

// MARK: - 非阻塞全局横幅（第三方全挂但群晖正常，绝不弹窗、不中断播放）
struct StatusBanner: View {
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(NT.amber)
                .font(.caption)
            Text(message)
                .font(.ntCap)
                .foregroundColor(NT.ink)
                .lineLimit(2)
            Spacer(minLength: 6)
            if let title = actionTitle, let action = action {
                Button(title) { action() }
                    .font(.ntCap.weight(.semibold))
                    .foregroundColor(NT.brand)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(NT.amberSoft)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(NT.amber.opacity(0.35), lineWidth: 0.5))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 空状态（自建，替代 iOS 17 才有的 ContentUnavailableView）
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let detail: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(NT.surface2).frame(width: 72, height: 72)
                Image(systemName: systemImage)
                    .font(.system(size: 28, weight: .light))
                    .foregroundColor(NT.ink3)
            }
            Text(title).font(.ntTitle).foregroundColor(NT.ink)
            Text(detail)
                .font(.ntCap)
                .foregroundColor(NT.ink3)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 32)
            if let title = actionTitle, let action = action {
                Button(title) { action() }
                    .font(.ntSub.weight(.semibold))
                    .foregroundColor(NT.brand)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(NT.brandSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 28)
    }
}

// MARK: - 封面
struct ArtworkView: View {
    let url: URL?
    var size: CGFloat = NT.artwork
    var corner: CGFloat = 8
    var circular: Bool = false

    var body: some View {
        Group {
            if circular {
                contentView
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                contentView
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }

    private var contentView: some View {
        Group {
            if let url = url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFill()
                    case .failure:            placeholder
                    case .empty:              placeholder
                    @unknown default:         placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .background(NT.surface2)
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [NT.surface2, NT.surface],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note")
                .font(.system(size: size * 0.36, weight: .light))
                .foregroundColor(NT.ink3)
        }
    }
}

// MARK: - 曲目行
struct TrackRowView: View {
    let track: Track
    var downloadState: DownloadState? = nil
    var showChevron: Bool = false
    var onDownload: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artworkURL, size: 46)
            VStack(alignment: .leading, spacing: 5) {
                Text(track.title)
                    .font(.ntSub.weight(.semibold))
                    .foregroundColor(NT.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    SourcePill(source: track.sourceID)
                    Text(track.artist)
                        .font(.ntCap2)
                        .foregroundColor(NT.ink3)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let state = downloadState {
                StatusChip(text: Self.label(for: state),
                           style: Self.style(for: state))
            }
            if let onDownload = onDownload {
                Button {
                    onDownload()
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 20))
                        .foregroundColor(NT.ink2)
                }
                .buttonStyle(.plain)
                .frame(width: NT.touchMin, height: NT.touchMin)
                .accessibilityLabel("下载 \(track.title)")
            }
            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(NT.ink3)
            }
        }
        .contentShape(Rectangle())
        .frame(minHeight: NT.touchMin)
        .padding(.vertical, 4)
    }

    static func label(for state: DownloadState) -> String {
        switch state {
        case .notDownloaded:  return "未下载"
        case .queued:         return "排队中"
        case .downloading:    return "下载中"
        case .paused:         return "已暂停"
        case .finished:       return "已下载"
        case .failed:         return "失败"
        case .archivedToNAS:  return "已归档 NAS"
        }
    }

    static func style(for state: DownloadState) -> ChipStyle {
        switch state {
        case .notDownloaded:  return .dashed
        case .queued, .downloading, .paused: return .brand
        case .finished, .archivedToNAS:      return .solid
        case .failed:         return .amber
        }
    }
}

// MARK: - 横条 mini-player（v2.4：可点开 / 上滑展开 / 左右滑切歌 / 可拖动）
/// 交互全部收敛在本视图内部：外层只负责定位，不再叠加 tap / drag，
/// 否则外层手势会吞掉内部的「播放 / 下一首」按钮（用户反馈「按钮点了没用」）。
struct MiniPlayerView: View {
    @EnvironmentObject var player: PlayerEngine
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                ArtworkView(url: player.current?.artworkURL, size: 40, corner: 7)
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.current?.title ?? "未在播放")
                        .font(.ntSub.weight(.semibold))
                        .foregroundColor(NT.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        if let source = player.current?.sourceID {
                            SourcePill(source: source)
                        }
                        Text(player.current?.artist ?? "")
                            .font(.ntCap2)
                            .foregroundColor(NT.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                // .borderless 保证在 List / sheet 环境里按钮优先响应，不被父级手势吞掉
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 17))
                        .foregroundColor(NT.ink)
                }
                .buttonStyle(.borderless)
                .frame(width: NT.touchMin, height: NT.touchMin)
                .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16))
                        .foregroundColor(NT.ink2)
                }
                .buttonStyle(.borderless)
                .frame(width: NT.touchMin, height: NT.touchMin)
                .accessibilityLabel("下一首")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // 红色仅用于「此刻正在播放」的进度
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(NT.hairline)
                    Rectangle().fill(NT.playing)
                        .frame(width: geo.size.width * CGFloat(player.progress))
                }
            }
            .frame(height: 2)
        }
        .background(NT.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(NT.hairline, lineWidth: 0.5))
        // 卡片空白区点击 → 打开全屏播放器（按钮区域仍由按钮自己响应）
        .contentShape(Rectangle())
        .onTapGesture { player.isNowPlayingPresented = true }
        // 拖动跟手；松手后上滑展开播放器、左右滑切歌
        .gesture(
            DragGesture(minimumDistance: 14)
                .updating($drag) { value, state, _ in state = value.translation }
                .onEnded { value in
                    if value.translation.height < -50 {
                        player.isNowPlayingPresented = true
                    } else if value.translation.width < -55 {
                        player.next()
                    } else if value.translation.width > 55 {
                        player.previous()
                    }
                }
        )
        .offset(y: drag.height)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: drag.height)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("正在播放 \(player.current?.title ?? "")，点开全屏播放器")
    }
}

// MARK: - AirPlay 路由按钮（UIViewRepresentable，iOS 16 可用）
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsVolumeSlider = false
        // 动态色：浅色主题下用深灰、深色主题下用白色，保证始终可见
        view.tintColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.75)
                : UIColor.black.withAlphaComponent(0.62)
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
