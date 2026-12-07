import SwiftUI
import UIKit

// MARK: - 歌词组件
// 从 PlayerView.swift 拆出：歌词居中/逐行高亮显示（LyricsSection）、视口中心偏好键
// （LyricCenterPreferenceKey）、歌词渐变预设（LyricPreset）。均为独立顶层类型。

struct LyricCenterPreferenceKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]

    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

// MARK: - 歌词（居中显示 + 逐行高亮 + 自动滚动 + 点击跳转）

struct LyricsSection: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var clock: PlaybackClock
    let lyrics: [LyricLine]
    let accent: Color
    let secondary: Color
    var gradientStart: Color? = nil
    var gradientEnd: Color? = nil
    var baseFontSize: CGFloat = 17
    var lineSpacing: CGFloat = 24
    var glowRadius: CGFloat = 9
    /// 显示歌词翻译（当前行下方小字）
    var showTranslation: Bool = false
    /// 歌词对齐样式（居中 / 居左）
    var alignment: HorizontalAlignment = .center
    /// 歌词水平偏移
    var offsetX: CGFloat = 0
    /// 当前行在视口中的垂直锚点
    var anchor: UnitPoint = .center
    /// 自定义发光颜色（nil 时跟随当前行颜色 / 封面取色）
    var glowColorOverride: Color? = nil
    /// 歌词模糊控制：距当前行几行后开始模糊 + 模糊强度（0 = 完全关闭模糊）
    var blurStart: CGFloat = 1
    var blurAmount: CGFloat = 1.1
    /// 歌词 3D 倾斜角度（绕 X 轴，顶部向后倒，0 = 关闭）
    var tilt: CGFloat = 0
    /// 歌词左右倾斜角度（绕 Y 轴，负值向左、正值向右，0 = 关闭）
    var tiltY: CGFloat = 0
    /// 歌词进度偏移（秒）：正数提前、负数延后
    var lyricOffset: CGFloat = 0
    let onTapLine: (LyricLine) -> Void

    /// 长按歌词进入多选复制模式（可多选 / 全选复制）
    @State private var selectionMode = false
    @State private var selected: Set<Int> = []
    /// 用户手动滚动时暂停自动跟随，停手后延迟恢复。
    @State private var isUserScrolling = false
    @GestureState private var lyricDragActive = false
    @State private var resumeScrollTask: Task<Void, Never>?
    /// 歌词手动滚动时，以视口中心最近的一行作为视觉焦点。
    @State private var focusedIndex: Int?
    /// 单击选中的歌词；双击或右侧按钮才执行跳转。
    @State private var selectedLyricIndex: Int?
    @State private var lyricTapTask: Task<Void, Never>?
    @State private var viewportHeight: CGFloat = 0

    /// 二分查找当前行（歌词按时间升序），避免逐行扫描降低 CPU
    private var currentIndex: Int? {
        guard !lyrics.isEmpty else { return nil }
        var low = 0
        var high = lyrics.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if lyrics[mid].time <= LyricTiming.effectiveProgress(clock.progress, userOffset: Double(lyricOffset)) {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: lineSpacing) {
                    ForEach(Array(lyrics.enumerated()), id: \.element.id) { index, line in
                        lyricRow(index: index, line: line, proxy: proxy)
                            .background {
                                GeometryReader { rowGeometry in
                                    Color.clear.preference(
                                        key: LyricCenterPreferenceKey.self,
                                        value: [index: rowGeometry.frame(in: .named("beansLyricsViewport")).midY]
                                    )
                                }
                            }
                            .contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) {
                                if selectionMode {
                                    Image(systemName: selected.contains(index) ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(selected.contains(index) ? accent : secondary.opacity(0.55))
                                        .padding(.trailing, 10)
                                        .padding(.top, 2)
                                        .transition(.scale.combined(with: .opacity))
                                }
                            }
                            .onTapGesture {
                                if selectionMode {
                                    withAnimation(.easeInOut(duration: 0.2)) { toggleSelect(index) }
                                } else {
                                    scheduleLyricSelection(index, proxy: proxy)
                                }
                            }
                            .simultaneousGesture(
                                TapGesture(count: 2)
                                    .onEnded {
                                        guard !selectionMode else { return }
                                        lyricTapTask?.cancel()
                                        playLyric(index: index, line: line, proxy: proxy)
                                    }
                            )
                            .onLongPressGesture(minimumDuration: 0.35) {
                                lyricTapTask?.cancel()
                                resumeScrollTask?.cancel()
                                isUserScrolling = false
                                selectedLyricIndex = nil
                                BeansHaptics.medium()
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    if !selectionMode {
                                        selectionMode = true
                                        selected = [index]
                                    } else {
                                        toggleSelect(index)
                                    }
                                }
                            }
                            .id(index)
                    }
                }
                .padding(.top, 210)
                .padding(.bottom, 210)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity)
            .offset(x: offsetX)
            .coordinateSpace(name: "beansLyricsViewport")
            .beansScrollIndicatorsHidden()
            .rotation3DEffect(.degrees(Double(tilt)), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            .rotation3DEffect(.degrees(Double(tiltY)), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.5)
            // 上下渐隐遮罩：歌词接近顶部或底部时自然淡出。
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.10),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
            .overlay(alignment: .top) {
                if selectionMode {
                    selectionBar
                        .padding(.top, 4)
                        .contentShape(Rectangle())
                        .allowsHitTesting(true)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay {
                GeometryReader { viewportGeometry in
                    Color.clear
                        .onAppear { viewportHeight = viewportGeometry.size.height }
                        .onChange(of: viewportGeometry.size.height) { newHeight in
                            viewportHeight = newHeight
                        }
                }
            }
            .onPreferenceChange(LyricCenterPreferenceKey.self) { positions in
                guard viewportHeight > 0, !positions.isEmpty else { return }
                let centerY = viewportHeight / 2
                let nextFocusedIndex = positions.min {
                    abs($0.value - centerY) < abs($1.value - centerY)
                }?.key
                focusedIndex = nextFocusedIndex
                if isUserScrolling {
                    selectedLyricIndex = nextFocusedIndex
                    if !lyricDragActive { scheduleLyricResume(proxy) }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 4)
                    .updating($lyricDragActive) { _, active, _ in active = true }
                    .onChanged { _ in
                        guard !selectionMode else { return }
                        lyricTapTask?.cancel()
                        isUserScrolling = true
                        resumeScrollTask?.cancel()
                    }
                    .onEnded { _ in
                        resumeScrollTask?.cancel()
                        let selectedIndex = focusedIndex
                        if let selectedIndex {
                            selectedLyricIndex = selectedIndex
                            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.38)) {
                                proxy.scrollTo(selectedIndex, anchor: .center)
                            }
                        }
                        if !selectionMode { scheduleLyricResume(proxy) }
                    }
            )
            .onAppear {
                // 延迟到布局稳定后再定位当前行，避免从封面页调整进度后切回歌词错位
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    scrollToCurrent(proxy)
                }
            }
            .onChange(of: lyricDragActive) { active in
                if !active, isUserScrolling, !selectionMode { scheduleLyricResume(proxy) }
            }
            .onChange(of: lyrics.first?.id) { _ in
                lyricTapTask?.cancel()
                resumeScrollTask?.cancel()
                isUserScrolling = false
                selectedLyricIndex = nil
                focusedIndex = nil
                scrollToCurrent(proxy)
            }
            .onChange(of: currentIndex) { newIndex in
                guard let newIndex, !isUserScrolling else { return }
                selectedLyricIndex = nil
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(newIndex, anchor: anchor)
                }
            }
            .onChange(of: player.seekRevision) { _ in
                guard !isUserScrolling, let newIndex = currentIndex else { return }
                DispatchQueue.main.async {
                    withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.3)) {
                        proxy.scrollTo(newIndex, anchor: anchor)
                    }
                }
            }
            .onDisappear {
                lyricTapTask?.cancel()
                resumeScrollTask?.cancel()
                isUserScrolling = false
                selectedLyricIndex = nil
                focusedIndex = nil
            }
        }
    }

    /// Apple Music 风格渐隐：当前行最大最亮，已播放行与未播放行按距离逐层变暗变淡
    private func lyricRow(index: Int, line: LyricLine, proxy: ScrollViewProxy) -> some View {
        let playbackIndex = currentIndex ?? 0
        // 手动滚动时，以视口中心行为清晰度焦点；颜色和渐变仍只跟随实际播放行。
        // 这样拖动歌词不会暂停播放，也不会让整页歌词一起变糊。
        let visualIndex = isUserScrolling ? (focusedIndex ?? currentIndex) : (selectedLyricIndex ?? currentIndex)
        let isCurrent = currentIndex != nil && index == playbackIndex
        let isFocused = index == visualIndex
        let isPlayed = (currentIndex ?? -1) >= 0 && index < playbackIndex
        let distance = abs(index - (visualIndex ?? playbackIndex))
        let opacity: Double = isFocused
            ? 1.0
            : (isPlayed ? 0.28 : 0.62) - Double(min(distance, 4)) * 0.05
        let size = isFocused ? baseFontSize + 4 : baseFontSize - CGFloat(min(distance, 2)) * 1.5
        // 歌词行模糊：当前行与邻近行保持清晰，距离越远才越柔和（避免只剩一行清晰显得突兀）
        // 模糊起始距离与强度由用户控制（0 强度 = 完全关闭模糊）
        let blurRadius: CGFloat = isFocused ? 0 : min(CGFloat(max(distance - Int(blurStart), 0)) * blurAmount, 7.0)

        // 当前行用渐变（封面色或自定义），光晕跟随渐变起始色
        let lineStyle: AnyShapeStyle
        if isCurrent, let gradientStart, let gradientEnd {
            lineStyle = AnyShapeStyle(LinearGradient(colors: [gradientStart, gradientEnd], startPoint: .top, endPoint: .bottom))
        } else {
            lineStyle = AnyShapeStyle(isCurrent ? accent : secondary)
        }
        let glowColor = glowColorOverride ?? (gradientStart ?? accent)

        let lineFont: Font = BeansFont.appFont(size)
        // 翻译行只展示在当前视觉焦点行下方。
        let translationText = (isCurrent && showTranslation) ? line.translation : nil

        return VStack(alignment: alignment == .leading ? .leading : .center, spacing: 3) {
            Text(line.text.isEmpty ? " " : line.text)
                .font(lineFont)
                .foregroundStyle(lineStyle)
                .opacity(max(opacity, 0.15))
                // 双层光晕：内层亮、外层宽，发光更明显
                .shadow(
                    color: isCurrent ? glowColor.opacity(glowRadius > 0 ? 0.9 : 0) : .clear,
                    radius: isCurrent ? glowRadius * 0.45 : 0
                )
                .shadow(
                    color: isCurrent ? glowColor.opacity(glowRadius > 0 ? 0.55 : 0) : .clear,
                    radius: isCurrent ? glowRadius : 0
                )
                .blur(radius: blurRadius)
                .scaleEffect(isFocused ? 1.05 : 1, anchor: .leading)
                .multilineTextAlignment(alignment == .leading ? .leading : .center)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
            if let translationText, !translationText.isEmpty {
                Text(translationText)
                    .font(BeansFont.appFont(size * 0.68, .regular))
                    .foregroundStyle(secondary.opacity(isCurrent ? 0.9 : 0.45))
                    .multilineTextAlignment(alignment == .leading ? .leading : .center)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .blur(radius: blurRadius * 0.5)
                    .opacity(max(opacity, 0.2))
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        .padding(.horizontal, alignment == .leading ? 40 : 36)
        .overlay(alignment: .trailing) {
            if selectedLyricIndex == index || (isUserScrolling && isFocused) {
                HStack(spacing: 6) {
                    Text(beansTimeString(line.time))
                        .font(BeansFont.appFont(11, .semibold, .monospaced))
                        .foregroundStyle(secondary.opacity(0.82))
                    Button {
                        lyricTapTask?.cancel()
                        playLyric(index: index, line: line, proxy: proxy)
                    } label: {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(accent)
                            .frame(width: 24, height: 24)
                            .background(accent.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.trailing, alignment == .leading ? 34 : 28)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: visualIndex)
    }

    private func scheduleLyricResume(_ proxy: ScrollViewProxy) {
        resumeScrollTask?.cancel()
        resumeScrollTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) }
            catch { return }
            guard !Task.isCancelled, !lyricDragActive, !selectionMode else { return }
            lyricTapTask?.cancel()
            isUserScrolling = false
            selectedLyricIndex = nil
            focusedIndex = nil
            withAnimation(.easeInOut(duration: 0.3)) { scrollToCurrent(proxy) }
        }
    }

    private func scheduleLyricSelection(_ index: Int, proxy: ScrollViewProxy) {
        lyricTapTask?.cancel()
        lyricTapTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                selectedLyricIndex = index
                isUserScrolling = true
            }
            scheduleLyricResume(proxy)
            BeansHaptics.tap()
        }
    }

    private func playLyric(index: Int, line: LyricLine, proxy: ScrollViewProxy) {
        selectedLyricIndex = nil
        resumeScrollTask?.cancel()
        isUserScrolling = false
        focusedIndex = nil
        BeansHaptics.tap()
        onTapLine(line)
        DispatchQueue.main.async {
            withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.3)) {
                proxy.scrollTo(index, anchor: anchor)
            }
        }
    }

    private func toggleSelect(_ index: Int) {
        if selected.contains(index) {
            selected.remove(index)
        } else {
            selected.insert(index)
        }
    }

    private func copySelected() {
        let text = selected.sorted()
            .compactMap { idx -> String? in
                lyrics.indices.contains(idx) ? lyrics[idx].text : nil
            }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
        BeansHaptics.success()
        withAnimation(.easeInOut(duration: 0.2)) {
            selectionMode = false
            selected = []
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 16) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { selected = Set(lyrics.indices) }
            } label: {
                Text("全选")
                    .font(BeansFont.appFont(13, .medium))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            Button {
                copySelected()
            } label: {
                Text(selected.isEmpty ? "复制" : "复制 (\(selected.count))")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectionMode = false
                    selected = []
                }
            } label: {
                Text("取消")
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(secondary)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.8)
                }
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        guard let currentIndex else { return }
        proxy.scrollTo(currentIndex, anchor: anchor)
    }
}

// MARK: - 歌词渐变预设（一键组合：渐变起止色 + 发光强度）

struct LyricPreset {
    let name: String
    let start: String
    let end: String
    let glow: Int

    static let all: [LyricPreset] = [
        LyricPreset(name: "晨曦金", start: "#FFD08A", end: "#FF7A3D", glow: 2),
        LyricPreset(name: "冰蓝极光", start: "#8FD8FF", end: "#5B6BFF", glow: 2),
        LyricPreset(name: "霓虹紫", start: "#E8A2FF", end: "#8A2BE2", glow: 3),
        LyricPreset(name: "草莓奶昔", start: "#FF9AB5", end: "#FF5E8A", glow: 1),
        LyricPreset(name: "鎏金夜曲", start: "#F5D98B", end: "#C9A227", glow: 2),
        LyricPreset(name: "薄荷气泡", start: "#A8F0D4", end: "#2BC48D", glow: 2),
    ]
}
