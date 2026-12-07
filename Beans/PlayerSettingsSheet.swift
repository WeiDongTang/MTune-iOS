import SwiftUI
import UIKit

// MARK: - 播放器设置组件
// 从 PlayerView.swift 拆出：播放器设置面板（PlayerSettingsSheet）及其辅助视图
// （LegacyLayoutSlider / CompactSettingGroup / PlayerSettingsLiquidGlass）与官方歌单选择
// （OfficialPlaylistPickerSheet）。

// MARK: - 播放器设置（更多菜单 → 播放器设置：全局播放行为与播放器风格入口）

struct PlayerSettingsSheet: View {
    @EnvironmentObject private var theme: ThemeStore
    @EnvironmentObject private var player: PlayerManager
    private let onDismiss: (() -> Void)?
    // Shared values remain available to the existing settings helpers; style-specific controls are rendered by the layout editor.
    @AppStorage("beans.playerBreath") private var breath = 0.6
    @AppStorage("beans.playerDustMode") private var playerDustModeRaw = BeansPlayerDustMode.off.rawValue
    @AppStorage("beans.playerDustDensity") private var playerDustDensity = 1.0
    @AppStorage("beans.playerDustSize") private var playerDustSize = 1.0
    @AppStorage("beans.playerControlsUseCoverColor") private var controlsUseCoverColor = true
    @AppStorage("beans.playerMainIconColorHex") private var playerMainIconColorHex = ""
    @AppStorage("beans.playerSecondaryIconColorHex") private var playerSecondaryIconColorHex = ""
    @AppStorage("beans.playerPrimaryButtonColorHex") private var playerPrimaryButtonColorHex = ""
    @AppStorage("beans.progressBarStyle") private var progressBarStyle = 0
    @AppStorage("beans.progressAccentHex") private var progressAccentHex = ""
    @AppStorage("beans.playback.autoSkipOnFailure") private var autoSkipOnFailure = true
    @AppStorage("beans.lyricGlow") private var glowLevel = 1
    @AppStorage("beans.lyricColor") private var currentColorRaw = "accent"
    @AppStorage("beans.lyricDimColor") private var dimColorRaw = "dim"
    @AppStorage("beans.lyricGradStart") private var gradStartRaw = ""
    @AppStorage("beans.lyricGradEnd") private var gradEndRaw = ""
    @AppStorage("beans.lyricGradMode") private var gradMode = 0
    @Binding private var layoutMode: Bool
    @AppStorage("beans.playerLayoutSelectedPart") private var layoutPartRaw = PlayerLayoutPart.progress.rawValue
    @AppStorage("beans.lyricAlignRaw") private var lyricAlignRaw = "center"
    @AppStorage("beans.lyricOffsetX") private var lyricOffsetX = 0.0
    @AppStorage("beans.lyricAnchorY") private var lyricAnchorY = 0.0
    @AppStorage("beans.circularCover") private var circularCover = true
    @AppStorage("beans.circularCoverSpin") private var circularCoverSpin = true
    @AppStorage("beans.djVisual") private var djVisualEnabled = false
    @AppStorage("beans.djVisualIntensity") private var djVisualIntensity = 0.8
    @AppStorage("beans.lyricGlowColorRaw") private var glowColorRaw = ""
    @AppStorage("beans.swipeSwitchSong") private var swipeSwitchSong = true
    @AppStorage("beans.lyricBlurStart") private var lyricBlurStart = 1
    @AppStorage("beans.lyricBlurAmount") private var lyricBlurAmount = 1.1
    @AppStorage("beans.lyricTilt") private var lyricTilt = 0
    @AppStorage("beans.lyricTiltY") private var lyricTiltY = 0
    @AppStorage("beans.lyricOffset") private var lyricOffset = 0.0
    @AppStorage("beans.lyricBackground.image") private var lyricBackgroundImagePath = ""
    @AppStorage("beans.lyricBackground.blur") private var lyricBackgroundBlur = 12.0
    @AppStorage("beans.lyricBackground.syncCover") private var lyricBackgroundSyncCover = false
    @AppStorage("beans.audio.mixothers.v1") private var mixesWithOthers = false
    @AppStorage("beans.nowPlaying.enabled.v1") private var nowPlayingEnabled = true
    @AppStorage("beans.playerButtonStyle") private var playerButtonStyleRaw = BeansPlayerButtonStyle.glass.rawValue
    @AppStorage("beans.albumTitleColorHex") private var albumTitleColorHex = ""
    @AppStorage("beans.albumArtistColorHex") private var albumArtistColorHex = ""
    @AppStorage("beans.albumPreviewLyricColorHex") private var albumPreviewLyricColorHex = ""
    @AppStorage("beans.albumPreviewDimColorHex") private var albumPreviewDimColorHex = ""
    @AppStorage("beans.albumTextGradient") private var albumTextGradient = false
    @AppStorage("beans.albumTextGlow") private var albumTextGlow = false
    @AppStorage("beans.albumTextGlowIntensity") private var albumTextGlowIntensity = 1.0
    @AppStorage("beans.coverPlayerStyle") private var coverPlayerStyleRaw = BeansCoverPlayerStyle.appleMusic.rawValue
    @AppStorage("beans.appleMusic.showLyricPreview") private var appleShowLyricPreview = true
    @Environment(\.dismiss) private var dismiss
    @AppStorage("beans.playerSettings.playbackExpanded") private var playbackExpanded = false
    @AppStorage("beans.playerSettings.lyricEffectExpanded") private var lyricEffectExpanded = false
    @AppStorage("beans.playerSettings.coverExpanded") private var coverExpanded = true
    @AppStorage("beans.playerSettings.appleMusicExpanded") private var appleMusicExpanded = false
    @State private var showLyricBackgroundPicker = false

    init(layoutMode: Binding<Bool>, onDismiss: (() -> Void)? = nil) {
        self._layoutMode = layoutMode
        self.onDismiss = onDismiss
    }

    private var selectedCoverPlayerStyle: BeansCoverPlayerStyle {
        BeansCoverPlayerStyle.resolved(rawValue: coverPlayerStyleRaw)
    }

    private var classicPlayerFeaturesAvailable: Bool {
        true
    }

    private var tiltYText: String {
        if lyricTiltY == 0 { return "关闭" }
        return lyricTiltY > 0 ? "右倾 \(lyricTiltY)°" : "左倾 \(-lyricTiltY)°"
    }

    /// 预设按钮：点击应用渐变起止色 + 发光强度
    private func presetButton(_ preset: LyricPreset) -> some View {
        Button {
            gradStartRaw = preset.start
            gradEndRaw = preset.end
            glowLevel = preset.glow
            gradMode = 1
            BeansHaptics.select()
        } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LinearGradient(
                        colors: [(Color(hex: preset.start) ?? Color.beansAmber), (Color(hex: preset.end) ?? Color.beansComment)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ))
                    .frame(height: 26)
                Text(preset.name)
                    .font(BeansFont.appFont(10, .medium))
                    .foregroundStyle(Color.beansLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background { BeansSurface(shape: RoundedRectangle(cornerRadius: 12, style: .continuous)) }
        }
        .buttonStyle(.plain)
    }

    /// 当前行高亮色：色盘选色写入 hex，关闭面板后依然生效
    private var currentColor: Binding<Color> {
        Binding(
            get: {
                if currentColorRaw.hasPrefix("#"), let c = Color(hex: currentColorRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                currentColorRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 未播放歌词颜色：同上
    private var dimColor: Binding<Color> {
        Binding(
            get: {
                if dimColorRaw.hasPrefix("#"), let c = Color(hex: dimColorRaw) { return c }
                return Color.beansComment
            },
            set: { newValue in
                dimColorRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 歌词发光颜色：留空时跟随当前行颜色 / 封面取色
    private var glowColor: Binding<Color> {
        Binding(
            get: {
                if glowColorRaw.hasPrefix("#"), let c = Color(hex: glowColorRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                glowColorRaw = "#" + UIColor(newValue).hexString
            }
        )
    }

    /// 进度条单独颜色：留空时跟随播放控件颜色
    private var progressAccentColor: Binding<Color> {
        Binding(
            get: {
                if progressAccentHex.hasPrefix("#"), let c = Color(hex: progressAccentHex) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                progressAccentHex = "#" + UIColor(newValue).hexString
            }
        )
    }

    private var playerMainIconColor: Binding<Color> {
        Binding(
            get: {
                if playerMainIconColorHex.hasPrefix("#"), let c = Color(hex: playerMainIconColorHex) { return c }
                return Color.beansLabel
            },
            set: { playerMainIconColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var playerSecondaryIconColor: Binding<Color> {
        Binding(
            get: {
                if playerSecondaryIconColorHex.hasPrefix("#"), let c = Color(hex: playerSecondaryIconColorHex) { return c }
                return Color.beansComment
            },
            set: { playerSecondaryIconColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var playerPrimaryButtonColor: Binding<Color> {
        Binding(
            get: {
                if playerPrimaryButtonColorHex.hasPrefix("#"), let c = Color(hex: playerPrimaryButtonColorHex) { return c }
                return Color.beansAmber
            },
            set: { playerPrimaryButtonColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumTitleColor: Binding<Color> {
        Binding(
            get: {
                if albumTitleColorHex.hasPrefix("#"), let c = Color(hex: albumTitleColorHex) { return c }
                return Color.beansLabel
            },
            set: { albumTitleColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumArtistColor: Binding<Color> {
        Binding(
            get: {
                if albumArtistColorHex.hasPrefix("#"), let c = Color(hex: albumArtistColorHex) { return c }
                return Color.beansComment
            },
            set: { albumArtistColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumPreviewLyricColor: Binding<Color> {
        Binding(
            get: {
                if albumPreviewLyricColorHex.hasPrefix("#"), let c = Color(hex: albumPreviewLyricColorHex) { return c }
                return Color.beansLabel
            },
            set: { albumPreviewLyricColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var albumPreviewDimColor: Binding<Color> {
        Binding(
            get: {
                if albumPreviewDimColorHex.hasPrefix("#"), let c = Color(hex: albumPreviewDimColorHex) { return c }
                return Color.beansComment
            },
            set: { albumPreviewDimColorHex = "#" + UIColor($0).hexString }
        )
    }

    private var coverPlayerStyleSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("播放器风格")
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
            ForEach(BeansCoverPlayerStyle.availableCases) { style in
                let selected = selectedCoverPlayerStyle == style
                Button {
                    coverPlayerStyleRaw = style.rawValue
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: style.icon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selected ? .white : Color.beansAmber)
                            .frame(width: 32, height: 32)
                            .background(selected ? Color.beansAmber : Color.beansAmber.opacity(0.12), in: Circle())
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(style.title))
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Text(LocalizedStringKey(style.subtitle))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity)
                    .background(
                        selected ? Color.beansAmber.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansComment.opacity(0.10), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 渐变起始色：空值时自动用主题强调色
    private var gradStart: Binding<Color> {
        Binding(
            get: {
                if gradStartRaw.hasPrefix("#"), let c = Color(hex: gradStartRaw) { return c }
                return Color.beansAmber
            },
            set: { newValue in
                gradStartRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    /// 渐变结束色：空值时自动用主题次色
    private var gradEnd: Binding<Color> {
        Binding(
            get: {
                if gradEndRaw.hasPrefix("#"), let c = Color(hex: gradEndRaw) { return c }
                return Color.beansComment
            },
            set: { newValue in
                gradEndRaw = "#" + UIColor(newValue).hexString
                gradMode = 1
            }
        )
    }

    var body: some View {
        let _ = theme.accent
        BeansNavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    layoutCard
                    coverCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background {
                GlassBackdrop(customColor: theme.backgroundSyncAll ? theme.customBackground : nil)
            }
            .navigationTitle("播放器设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showLyricBackgroundPicker) {
            WallpaperPhotoPicker { data in
                if let path = LyricBackgroundStore.save(data) {
                    lyricBackgroundImagePath = path
                    BeansHaptics.success()
                    ToastCenter.shared.show("歌词背景已应用")
                } else {
                    ToastCenter.shared.show("歌词背景保存失败")
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            if let path = LyricBackgroundStore.restoreFromBackup(), lyricBackgroundImagePath != path {
                lyricBackgroundImagePath = path
            }
        }
    }

    // MARK: - 设置卡片（液态玻璃圆角分组，紧凑排版）

    /// 设置卡片容器：液态玻璃圆角卡片
    private func settingCard<Content: View>(_ title: String, isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let isExpanded {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88, blendDuration: 0.06)) {
                        isExpanded.wrappedValue.toggle()
                    }
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        Text(LocalizedStringKey(title))
                            .font(BeansFont.appFont(13, .bold))
                            .foregroundStyle(Color.beansLabel)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.beansComment)
                            .rotationEffect(.degrees(isExpanded.wrappedValue ? 0 : -90))
                            .frame(width: 24, height: 24)
                    }
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlassPressButtonStyle(scale: 0.98))

                if isExpanded.wrappedValue {
                    content()
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .top)),
                            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .top))
                        ))
                }
            } else {
                Text(LocalizedStringKey(title))
                    .font(BeansFont.appFont(14, .bold))
                    .foregroundStyle(Color.beansLabel)
                content()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                PlayerSettingsLiquidGlass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
    }

    /// 开关行（标题 + 可选的短说明）
    private func settingToggle(_ title: String, isOn: Binding<Bool>, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(LocalizedStringKey(title), isOn: isOn)
                .tint(Color.beansAmber)
                .font(BeansFont.appFont(14))
            if let caption {
                Text(LocalizedStringKey(caption))
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
        }
    }

    /// 滑块行（标题 + 数值内联显示）
    private func settingSlider<L: View>(_ title: String, valueText: String, @ViewBuilder slider: () -> L) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(LocalizedStringKey(title))
                    .font(BeansFont.appFont(13))
                    .foregroundStyle(Color.beansLabel)
                Spacer()
                Text(beansLocalizedSettingValue(valueText))
                    .font(BeansFont.appFont(12, .semibold))
                    .foregroundStyle(Color.beansAmber)
            }
            slider()
                .frame(minHeight: 32)
                .contentShape(Rectangle())
                .allowsHitTesting(true)
        }
    }

    /// 播放器按钮样式选择
    private var playerButtonStyleSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("播放器按钮样式")
                        .font(BeansFont.appFont(13, .semibold))
                        .foregroundStyle(Color.beansLabel)
                    Text("只换按钮外观，不改变播放逻辑")
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Image(systemName: "circle.grid.2x2")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.beansAmber)
                    .frame(width: 30, height: 30)
                    .background(Color.beansAmber.opacity(0.12), in: Circle())
            }
            ForEach(BeansPlayerButtonStyle.allCases) { style in
                let selected = playerButtonStyleRaw == style.rawValue
                Button {
                    playerButtonStyleRaw = style.rawValue
                    BeansHaptics.select()
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(selected ? Color.beansAmber : Color.primary.opacity(0.06))
                                .frame(width: 32, height: 32)
                            Image(systemName: style.previewIcon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : Color.beansLabel)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LocalizedStringKey(style.title))
                                .font(BeansFont.appFont(13, .semibold))
                                .foregroundStyle(Color.beansLabel)
                            Text(LocalizedStringKey(style.subtitle))
                                .font(BeansFont.appFont(11))
                                .foregroundStyle(Color.beansComment)
                                .lineLimit(1)
                        }
                        Spacer()
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.beansAmber)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        selected ? Color.beansAmber.opacity(0.12) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(selected ? Color.beansAmber.opacity(0.42) : Color.beansComment.opacity(0.10), lineWidth: 0.8)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var appleMusicCard: some View {
        settingCard("Apple Music 样式", isExpanded: $appleMusicExpanded) {
            Toggle("显示封面页歌词预览", isOn: $appleShowLyricPreview)
                .font(BeansFont.appFont(13, .medium))
                .tint(Color.beansAmber)
        }
    }

    /// 进度条样式四宫格图标选择
    private var progressStyleGrid: some View {
        let styles: [(Int, String, String)] = [
            (0, "流光", "rays"),
            (1, "辉光", "sun.max"),
            (2, "极光", "sparkles"),
            (3, "波浪", "waveform"),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(styles, id: \.0) { idx, name, icon in
                Button {
                    progressBarStyle = idx
                    BeansHaptics.select()
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: icon)
                            .font(.system(size: 15, weight: .medium))
                        Text(name)
                            .font(BeansFont.appFont(11, .medium))
                    }
                    .foregroundStyle(progressBarStyle == idx ? Color.beansAmber : Color.beansLabel)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        (progressBarStyle == idx ? Color.beansAmber.opacity(0.16) : Color.primary.opacity(0.05)),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(progressBarStyle == idx ? Color.beansAmber.opacity(0.5) : .clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// 歌词效果卡片：模糊 / 发光 / 渐变预设 / 配色
    private var lyricEffectCard: some View {
        settingCard("歌词效果", isExpanded: $lyricEffectExpanded) {
            settingSlider("模糊起始距离", valueText: "\(lyricBlurStart) 行") {
                Slider(value: Binding(get: { Double(lyricBlurStart) }, set: { lyricBlurStart = Int($0) }), in: 0...4, step: 1)
                    .tint(Color.beansAmber)
            }
            settingSlider("模糊强度", valueText: lyricBlurAmount < 0.05 ? "关闭" : String(format: "%.1f", lyricBlurAmount)) {
                Slider(value: $lyricBlurAmount, in: 0...6, step: 0.1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("3D 倾斜", valueText: lyricTilt == 0 ? "关闭" : "\(lyricTilt)°") {
                Slider(value: Binding(get: { Double(lyricTilt) }, set: { lyricTilt = Int($0) }), in: 0...45, step: 1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("左右倾斜", valueText: tiltYText) {
                Slider(value: Binding(get: { Double(lyricTiltY) }, set: { lyricTiltY = Int($0) }), in: -45...45, step: 1)
                    .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingSlider("歌词发光", valueText: glowName(glowLevel)) {
                Slider(
                    value: Binding(get: { Double(glowLevel) }, set: { glowLevel = Int($0) }),
                    in: 0...5,
                    step: 1
                )
                .tint(Color.beansAmber)
            }
            Divider().opacity(0.5)
            settingToggle("保持自定义配色", isOn: Binding(get: { gradMode == 1 }, set: { gradMode = $0 ? 1 : 0 }),
                          caption: "关闭时自动跟随歌曲封面取色调整")
            ColorPicker("当前行颜色", selection: currentColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("未播放行颜色", selection: dimColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("歌词发光颜色", selection: glowColor, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            Divider().opacity(0.5)
            ColorPicker("渐变起始色", selection: gradStart, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            ColorPicker("渐变结束色", selection: gradEnd, supportsOpacity: false)
                .font(BeansFont.appFont(14))
            Divider().opacity(0.5)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("歌词界面背景")
                        .font(BeansFont.appFont(13))
                        .foregroundStyle(Color.beansLabel)
                    Text(LocalizedStringKey(lyricBackgroundImagePath.isEmpty ? "未设置" : "已使用自定义图片"))
                        .font(BeansFont.appFont(12))
                        .foregroundStyle(Color.beansComment)
                }
                Spacer()
                Button {
                    showLyricBackgroundPicker = true
                    BeansHaptics.tap()
                } label: {
                    Text("上传")
                        .font(BeansFont.appFont(12, .semibold))
                        .foregroundStyle(Color.beansAmber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background { BeansSurface(shape: Capsule()) }
                }
                .buttonStyle(.plain)
                if !lyricBackgroundImagePath.isEmpty {
                    Button {
                        LyricBackgroundStore.clear()
                        lyricBackgroundImagePath = ""
                        BeansHaptics.select()
                    } label: {
                        Text("清除")
                            .font(BeansFont.appFont(12, .semibold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background { BeansSurface(shape: Capsule()) }
                    }
                    .buttonStyle(.plain)
                }
            }
            if !lyricBackgroundImagePath.isEmpty {
                settingSlider("背景模糊", valueText: "\(Int(lyricBackgroundBlur))") {
                    Slider(value: $lyricBackgroundBlur, in: 0...30, step: 1)
                        .tint(Color.beansAmber)
                }
                settingToggle("同步到封面页背景", isOn: $lyricBackgroundSyncCover,
                              caption: "开启后播放器封面界面也使用这张自定义背景")
            }
            HStack {
                Button("恢复默认颜色") {
                    currentColorRaw = ""
                    dimColorRaw = ""
                    glowColorRaw = ""
                    gradMode = 0
                    BeansHaptics.select()
                }
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansAmber)
                Spacer()
                Button("恢复默认渐变") {
                    gradStartRaw = ""
                    gradEndRaw = ""
                    gradMode = 0
                    BeansHaptics.select()
                }
                .font(BeansFont.appFont(13))
                .foregroundStyle(Color.beansAmber)
            }
        }
    }

    /// 布局卡片：播放器自定义布局 / 指示线 / 歌词对齐
    private var layoutCard: some View {
        settingCard("自定义布局") {
            Button {
                layoutMode = true
                BeansHaptics.select()
                if let onDismiss {
                    onDismiss()
                } else {
                    dismiss()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                    Text("打开播放器布局编辑器")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                }
                .font(BeansFont.appFont(13, .semibold))
                .foregroundStyle(Color.beansLabel)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(GlassPressButtonStyle(scale: 0.98))
        }
    }

    /// 封面卡片：播放器风格选择
    private var coverCard: some View {
        settingCard("封面", isExpanded: $coverExpanded) {
            coverPlayerStyleSelector
        }
    }

    private var dustModeSelector: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text("背景浮尘")
                    .font(BeansFont.appFont(13, .semibold))
                    .foregroundStyle(Color.beansLabel)
                Text("关闭可隐藏播放页小白点，动态轻雪只在播放时运动")
                    .font(BeansFont.appFont(12))
                    .foregroundStyle(Color.beansComment)
            }
            HStack(spacing: 8) {
                ForEach(BeansPlayerDustMode.allCases) { mode in
                    let selected = playerDustModeRaw == mode.rawValue
                    Button {
                        playerDustModeRaw = mode.rawValue
                        BeansHaptics.select()
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 14, weight: .semibold))
                            Text(LocalizedStringKey(mode.title))
                                .font(BeansFont.appFont(11, .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .foregroundStyle(selected ? Color.white : Color.beansLabel)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            selected ? Color.beansAmber : Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func glowName(_ level: Int) -> String {
        switch level {
        case 0: return "关闭"
        case 1: return "柔和"
        case 2: return "标准"
        case 3: return "强烈"
        case 4: return "明亮"
        default: return "极亮"
        }
    }
}

struct LegacyLayoutSlider: UIViewRepresentable {
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let step: CGFloat
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(value: $value, range: range, step: step)
    }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider(frame: .zero)
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.minimumTrackTintColor = UIColor(Color.beansAmber)
        slider.maximumTrackTintColor = UIColor(Color.beansAmber.opacity(0.24))
        slider.accessibilityLabel = accessibilityLabel
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        update(slider)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.value = $value
        context.coordinator.range = range
        context.coordinator.step = step
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.accessibilityLabel = accessibilityLabel
        update(slider)
    }

    private func update(_ slider: UISlider) {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        let snapped: CGFloat
        if step > 0 {
            snapped = range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step
        } else {
            snapped = clamped
        }
        slider.setValue(Float(min(max(snapped, range.lowerBound), range.upperBound)), animated: false)
    }

    final class Coordinator: NSObject {
        var value: Binding<CGFloat>
        var range: ClosedRange<CGFloat>
        var step: CGFloat

        init(value: Binding<CGFloat>, range: ClosedRange<CGFloat>, step: CGFloat) {
            self.value = value
            self.range = range
            self.step = step
        }

        @objc func valueChanged(_ sender: UISlider) {
            let raw = CGFloat(sender.value)
            let clamped = min(max(raw, range.lowerBound), range.upperBound)
            let snapped: CGFloat
            if step > 0 {
                snapped = range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step
            } else {
                snapped = clamped
            }
            value.wrappedValue = min(max(snapped, range.lowerBound), range.upperBound)
        }
    }
}

private struct CompactSettingGroup<Content: View>: View {
    @AppStorage("beans.uiStyle") private var uiStyleRaw = BeansUIStyle.liquid.rawValue
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(uiStyleRaw == BeansUIStyle.nativeClean.rawValue ? 0.025 : 0.035))
        }
    }
}

private struct PlayerSettingsLiquidGlass<S: Shape>: View {
    let shape: S

    var body: some View {
        BeansGlass(shape: shape)
    }

}

// MARK: - 下载文件分享（Identifiable 包装，供 sheet(item:) 使用）

private struct OfficialPlaylistPickerSheet: View {
    let source: SongSource
    let mode: PlayerView.OfficialPlaylistMode
    let playlists: [Playlist]
    let onSelect: (Playlist) -> Void
    let onCreate: (String) -> Void
    let onDelete: (Playlist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showCreate = false
    @State private var newName = ""

    private var title: String {
        mode == .save ? "选择官方歌单" : "选择要取消的歌单"
    }

    var body: some View {
        BeansNavigationStack {
            List {
                Section {
                    ForEach(playlists) { playlist in
                        Button {
                            onSelect(playlist)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: playlist.isNetEaseLikedPlaylist ? "heart.fill" : "music.note.list")
                                    .foregroundStyle(playlist.isNetEaseLikedPlaylist ? Color.beansAmber : Color.beansLabel)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .foregroundStyle(Color.beansLabel)
                                    if playlist.trackCount > 0 {
                                        Text("\(playlist.trackCount) 首歌曲")
                                            .font(BeansFont.appFont(11))
                                            .foregroundStyle(Color.beansComment)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.beansComment)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if mode == .save && !playlist.isNetEaseLikedPlaylist {
                                Button(role: .destructive) {
                                    onDelete(playlist)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    Text(source == .netease ? "网易云音乐" : "酷狗音乐")
                } footer: {
                    if source == .kugou {
                        Text(
                            (mode == .save ? "选择后歌曲会保存到该官方歌单。" : "选择后只会取消该官方歌单中的歌曲。")
                            + "\n\n保存或取消官方歌单后，因酷狗客户端本身的刷新限制，请完全退出官方客户端后重新打开，以刷新歌单。"
                        )
                    } else {
                        Text(mode == .save ? "选择后歌曲会保存到该官方歌单。" : "选择后只会取消该官方歌单中的歌曲。")
                    }
                }
            }
            .beansScrollContentBackgroundHidden()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        newName = ""
                        showCreate = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(mode != .save)
                    .opacity(mode == .save ? 1 : 0)
                    .accessibilityLabel("新建官方歌单")
                }
            }
        }
        .alert("新建官方歌单", isPresented: $showCreate) {
            TextField("歌单名称", text: $newName)
            Button("创建") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                onCreate(name)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("创建后可以继续选择它保存歌曲。")
        }
        .modifier(BeansSheetModifier(detents: [.medium, .large], dragIndicator: true))
    }
}

