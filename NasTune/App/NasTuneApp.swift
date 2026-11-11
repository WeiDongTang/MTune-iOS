import SwiftUI
import UIKit

@main
struct NasTuneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @StateObject private var library = LibraryStore()
    @StateObject private var player = PlayerEngine()
    @StateObject private var settings = SettingsStore()
    @StateObject private var downloads = DownloadManager()
    @StateObject private var network = NetworkMonitor()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(settings)
                .environmentObject(downloads)
                .environmentObject(network)
            // 注意：不要在 WindowGroup 再写死 .preferredColorScheme(.dark)。
            // 主题统一由 RootView 依据 settings.themeMode 驱动（.system / .dark / .light），
            // 否则会覆盖设置项，导致「主题模式切换没有效果」。
        }
    }
}
