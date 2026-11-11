import SwiftUI
import UIKit

// MARK: - Design Tokens (v2.2)
// 规则：红色只表示「此刻正在播放」；能力状态一律用中性灰阶 + 线型 + 文案表达，不靠颜色。
// v2.2：全部颜色改为「动态色」——用 UIColor(dynamicProvider:) 把深/浅两套色板封装进同一个
//       Color 值，随 .preferredColorScheme 自动解析。这样「设置 → 主题模式」能真正切换，
//       且所有 NT.xxx 调用点（10 个视图文件）无需改动一行。
// 全部使用 iOS 15/16 可用 API（Color(uiColor:) / UIColor 动态 provider），避免 iOS 17 专属能力。

enum NT {

    // MARK: 动态色构造
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> UIColor {
        UIColor(red: r, green: g, blue: b, alpha: a)
    }

    /// 把深色 / 浅色两份 UIColor 封成一个会随 traitCollection 自动解析的 SwiftUI Color。
    /// 注意：返回值仍是 static let 常量，但内部是动态色，切换主题时无需重建视图层级。
    private static func adaptive(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }

    // MARK: 背景层级
    // 深色走 OLED 路线（#0A0A0C / #16171A / #212226）；浅色走系统分组灰 + 白卡片。
    static let canvas = adaptive(
        dark:  rgb(0.039, 0.043, 0.051),                 // #0A0A0C
        light: rgb(0.949, 0.949, 0.969))                // #F2F2F7
    static let surface = adaptive(
        dark:  rgb(0.086, 0.090, 0.102),                // #16171A
        light: rgb(1.000, 1.000, 1.000))                // #FFFFFF
    static let surface2 = adaptive(
        dark:  rgb(0.129, 0.133, 0.149),                // #212226
        light: rgb(0.912, 0.912, 0.933))                // #E9E9EE
    static let hairline = adaptive(
        dark:  rgb(1, 1, 1, 0.10),
        light: rgb(0, 0, 0, 0.12))
    static let line2 = adaptive(
        dark:  rgb(1, 1, 1, 0.06),
        light: rgb(0, 0, 0, 0.06))

    // MARK: 文字
    static let ink = adaptive(
        dark:  rgb(1, 1, 1, 0.94),
        light: rgb(0, 0, 0, 0.88))
    static let ink2 = adaptive(
        dark:  rgb(1, 1, 1, 0.62),
        light: rgb(0, 0, 0, 0.56))
    static let ink3 = adaptive(
        dark:  rgb(1, 1, 1, 0.38),
        light: rgb(0, 0, 0, 0.38))

    // MARK: 品牌与语义
    // 品牌靛蓝在浅色下略微加深，保证白底上的对比度 ≥ 4.5:1。
    static let brand = adaptive(
        dark:  rgb(0.357, 0.357, 0.839),                // #5B5BD6
        light: rgb(0.286, 0.286, 0.722))                // #4949B8
    static let brandSoft = adaptive(
        dark:  rgb(0.357, 0.357, 0.839, 0.18),
        light: rgb(0.286, 0.286, 0.722, 0.12))
    static let brandSolid = adaptive(
        dark:  rgb(0.357, 0.357, 0.839, 0.75),
        light: rgb(0.286, 0.286, 0.722, 0.80))
    static let playing = adaptive(
        dark:  rgb(0.898, 0.282, 0.302),                // 红：仅播放态
        light: rgb(0.831, 0.216, 0.239))
    static let amber = adaptive(
        dark:  rgb(0.945, 0.678, 0.220),                // 唯一警示色
        light: rgb(0.706, 0.424, 0.020))                // 浅色下加深以保证可读
    static let amberSoft = adaptive(
        dark:  rgb(0.945, 0.678, 0.220, 0.16),
        light: rgb(0.706, 0.424, 0.020, 0.12))

    // MARK: 尺寸（与主题无关）
    static let cardRadius: CGFloat   = 14
    static let pillRadius: CGFloat   = 9
    static let touchMin: CGFloat      = 44
    static let artwork: CGFloat       = 52
    static let miniPlayerH: CGFloat   = 58
    static let tabBarH: CGFloat       = 49   // iPhone 竖屏 UITabBar 标准高度
    static let sidebarW: CGFloat     = 260
    static let contentW: CGFloat      = 380
}

// MARK: - 字体刻度（Dynamic Type 优先）
extension Font {
    static let ntLarge  = Font.largeTitle.weight(.bold)
    static let ntTitle  = Font.title3.weight(.bold)
    static let ntBody   = Font.body
    static let ntSub    = Font.subheadline
    static let ntCap    = Font.caption
    static let ntCap2   = Font.caption2
}

// MARK: - 通用修饰
struct NTCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(NT.surface)
            .clipShape(RoundedRectangle(cornerRadius: NT.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: NT.cardRadius, style: .continuous)
                    .stroke(NT.hairline, lineWidth: 0.5)
            )
    }
}

extension View {
    func ntCard() -> some View { modifier(NTCard()) }

    /// 让列表 / 根背景跟随主题（替代散落各处的 Color 硬编码）。
    func ntCanvasBackground() -> some View {
        background(NT.canvas.ignoresSafeArea())
    }

    /// 给 TabView 内每个页面留出与悬浮 mini-player 等高的底部占位，
    /// 避免列表最后一行被卡片盖住。传 0 时不占空间。
    @ViewBuilder
    func ntBottomSpacing(_ height: CGFloat) -> some View {
        if height > 0 {
            safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: height)
            }
        } else {
            self
        }
    }
}
