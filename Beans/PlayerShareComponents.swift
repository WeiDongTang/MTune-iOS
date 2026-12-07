import SwiftUI
import UIKit

// MARK: - 系统分享共享组件
// 从 PlayerView.swift 拆出：ShareFileItem 与 ShareSheet 被下载管理、本地音乐、日志、根视图等
// 多个文件复用，属于跨模块共享组件，独立成文件避免耦合到 7000+ 行的 PlayerView。

struct ShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

/// 原生系统分享面板（UIActivityViewController 封装，直接调系统自带分享）
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad 弹出需要 popover 锚点，否则会崩溃
        if let popover = controller.popoverPresentationController {
            popover.sourceView = controller.view
            popover.permittedArrowDirections = []
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
