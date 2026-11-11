import SwiftUI

// MARK: - Design Tokens (v2.1)
// 规则：红色只表示「此刻正在播放」；能力状态一律用中性灰阶 + 线型 + 文案表达，不靠颜色。
// 全部使用 iOS 15/16 可用 API，避免 iOS 17 专属能力。

enum NT {
    // 背景层级（深色 OLED 路线）
    static let canvas      = Color(red: 0.039, green: 0.043, blue: 0.051)   // #0A0A0C
    static let surface     = Color(red: 0.086, green: 0.090, blue: 0.102)   // #16171A
    static let surface2    = Color(red: 0.129, green: 0.133, blue: 0.149)   // #212226
    static let hairline     = Color.white.opacity(0.10)
    static let line2        = Color.white.opacity(0.06)

    // 文字
    static let ink          = Color.white.opacity(0.94)
    static let ink2         = Color.white.opacity(0.62)
    static let ink3         = Color.white.opacity(0.38)

    // 品牌与语义
    static let brand        = Color(red: 0.357, green: 0.357, blue: 0.839)  // 靛蓝 #5B5BD6
    static let brandSoft    = Color(red: 0.357, green: 0.357, blue: 0.839).opacity(0.18)
    static let brandSolid   = Color(red: 0.357, green: 0.357, blue: 0.839).opacity(0.75)
    static let playing      = Color(red: 0.898, green: 0.282, blue: 0.302)  // 红：仅播放态
    static let amber        = Color(red: 0.945, green: 0.678, blue: 0.220)  // 唯一警示色
    static let amberSoft    = Color(red: 0.945, green: 0.678, blue: 0.220).opacity(0.16)

    // 尺寸
    static let cardRadius: CGFloat   = 14
    static let pillRadius: CGFloat   = 9
    static let touchMin: CGFloat      = 44
    static let artwork: CGFloat       = 52
    static let miniPlayerH: CGFloat   = 58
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
}
