import SwiftUI

// MARK: - 音乐库 Tab 的「NAS 曲库」板块（v3.3.1）
/// 只展示状态摘要，点击进入完整曲库页 NASView。
/// 用 sheet 模态呈现：NASView 自带 NavigationStack，模态可避免与音乐库导航栈嵌套。
/// sheet 显式注入 player（NASView 依赖 @EnvironmentObject PlayerManager）。
struct NASLibrarySection: View {
    @ObservedObject private var nas = NASService.shared
    @EnvironmentObject private var player: PlayerManager
    @State private var showLibrary = false

    private var isConfigured: Bool { nas.connection.isValid }

    private var statusText: String {
        if !isConfigured { return "尚未连接" }
        if nas.isLoading { return "正在扫描曲库…" }
        if let err = nas.lastError { return err }
        if nas.isConnected { return "已连接 · \(nas.items.count) 首" }
        return "已配置，尚未扫描"
    }

    private var statusDetail: String {
        if !isConfigured {
            return "支持群晖、飞牛 NAS 与 OpenSubsonic 通用协议"
        }
        let provider = nas.connection.provider.shortTitle
        if let err = nas.lastError { return "\(provider) · \(err)" }
        return "\(provider) · \(nas.activeChannel.rawValue)"
    }

    private var statusOK: Bool { isConfigured && nas.isConnected && nas.lastError == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "NAS 曲库", trailing: isConfigured ? "查看全部" : "去连接") {
                BeansHaptics.tap()
                showLibrary = true
            }

            Button {
                BeansHaptics.tap()
                showLibrary = true
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.beansAmber.opacity(0.16))
                            .frame(width: 44, height: 44)
                        Image(systemName: isConfigured ? "externaldrive.connected.to.line.below" : "externaldrive.badge.plus")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.beansAmber)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusOK ? Color.green : (nas.lastError == nil ? Color.orange : Color.red))
                                .frame(width: 7, height: 7)
                            Text(statusText)
                                .font(BeansFont.appFont(14, .semibold))
                                .foregroundStyle(Color.beansLabel)
                                .lineLimit(2)
                        }
                        Text(statusDetail)
                            .font(BeansFont.appFont(12))
                            .foregroundStyle(Color.beansComment)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.beansComment.opacity(0.6))
                }
                .padding(14)
                .background {
                    BeansGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .beansCardShadow(radius: 8, y: 3)
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showLibrary) {
            NASView()
                .environmentObject(player)
        }
    }
}
