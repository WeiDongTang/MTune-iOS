import SwiftUI

// MARK: - 通用 Sheet 背景修饰符
// 从 DiscoverView.swift 拆出：BeansProfileSheetBackground 被「我的」「歌单」「搜索」等多个页面复用，
// 属于跨模块共享组件，独立成文件避免耦合到榜单详情所在的 DiscoverView。

struct BeansProfileSheetBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.presentationBackground(.clear)
        } else {
            content
        }
    }
}
