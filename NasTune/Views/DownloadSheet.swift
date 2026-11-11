import SwiftUI
import Foundation

// MARK: - 下载 sheet：音质档位按源动态 + 保存位置二选一 + 版权确认
struct DownloadSheet: View {
    let track: Track

    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var downloads: DownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var quality: MusicQuality = .flac
    @State private var destination: DownloadDestination = .appSandbox
    @State private var confirmed = false

    private var qualities: [MusicQuality] { MusicQuality.supported(for: track.sourceID) }
    private var needsConfirmation: Bool { track.sourceID.isThirdParty }
    private var canStart: Bool {
        !needsConfirmation || confirmed || downloads.rightsConfirmed
    }

    var body: some View {
        NavigationStack {
            List {
                Section("曲目") {
                    HStack(spacing: 10) {
                        ArtworkView(url: track.artworkURL, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title)
                                .font(.ntSub.weight(.semibold))
                                .foregroundColor(NT.ink)
                            Text(track.artist)
                                .font(.ntCap2)
                                .foregroundColor(NT.ink3)
                        }
                        Spacer()
                        SourcePill(source: track.sourceID)
                    }
                }

                Section {
                    ForEach(qualities) { q in
                        Button { quality = q } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    Circle()
                                        .stroke(quality == q ? NT.brandSolid : NT.ink3,
                                                lineWidth: 1.5)
                                        .frame(width: 15, height: 15)
                                    if quality == q {
                                        Circle().fill(NT.brand).frame(width: 8, height: 8)
                                    }
                                }
                                Text(q.label)
                                    .font(.ntSub)
                                    .foregroundColor(NT.ink)
                                Spacer()
                                Text(String(format: "%.1f MB", q.approxMB))
                                    .font(.ntCap2)
                                    .foregroundColor(NT.ink3)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 8)
                            .background(quality == q ? NT.brandSoft : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(quality == q ? .isSelected : [])
                    }
                } header: {
                    Text("音质 · 按该源可用档动态渲染")
                } footer: {
                    Text("自研 JSC 运行时不受洛雪移动端 4 档白名单限制，脚本声明的档位均可传入。")
                }

                Section {
                    locationRow(.synologyNAS)
                    locationRow(.appSandbox)
                } header: {
                    Text("保存位置")
                } footer: {
                    Text("回写群晖用官方 SYNO.FileStation.Upload / WebDAV PUT；overwrite=false，重名不覆盖。上传后 App 自建索引立即可见，Audio Station 需手动重建索引。")
                }

                if needsConfirmation {
                    Section("版权确认") {
                        Toggle("我确认有权保存该内容，仅作个人使用", isOn: $confirmed)
                        Text("第三方内容持久化到自有设备/NAS 存在版权风险，禁止对外分享或再分发。App Store 版彻底移除该能力。")
                            .font(.ntCap2)
                            .foregroundColor(NT.ink3)
                    }
                }

                Section {
                    Button {
                        if needsConfirmation {
                            downloads.rightsConfirmed = true
                            settings.thirdPartyDownloadConfirmed = true
                        }
                        let chosenQuality = quality
                        let chosenDestination = destination
                        // 记住本次选择，下次打开下载弹窗 / 重启 App 后仍是这个音质和落点
                        settings.defaultQuality = chosenQuality
                        settings.defaultDestination = chosenDestination
                        Task {
                            await downloads.start(track: track,
                                                  quality: chosenQuality,
                                                  destination: chosenDestination)
                        }
                        dismiss()
                    } label: {
                        Text("开始下载 · \(String(format: "%.1f", quality.approxMB)) MB")
                            .font(.ntSub.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .disabled(!canStart)
                    .foregroundColor(canStart ? NT.canvas : NT.ink3)
                    .listRowBackground(canStart ? NT.ink : NT.surface2)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("下载歌曲")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            if qualities.contains(settings.defaultQuality) {
                quality = settings.defaultQuality
            } else {
                quality = qualities.first ?? .flac
            }
            destination = settings.defaultDestination
            confirmed = downloads.rightsConfirmed
        }
        .onChange(of: quality) { value in
            if qualities.contains(value) { settings.defaultQuality = value }
        }
        .onChange(of: destination) { value in
            settings.defaultDestination = value
        }
    }

    private func locationRow(_ item: DownloadDestination) -> some View {
        Button { destination = item } label: {
            HStack(spacing: 10) {
                Image(systemName: item == .synologyNAS ? "externaldrive.fill" : "internaldrive.fill")
                    .foregroundColor(NT.brand)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.label)
                        .font(.ntSub.weight(.semibold))
                        .foregroundColor(NT.ink)
                    Text(item == .synologyNAS
                         ? "\(settings.downloadFolder) · 独立可写账号"
                         : "App 沙盒 Documents/Downloads")
                        .font(.ntCap2)
                        .foregroundColor(NT.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if destination == item {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(NT.brand)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(destination == item ? NT.brandSoft : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(destination == item ? NT.brandSolid : Color.clear, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(destination == item ? .isSelected : [])
    }
}
