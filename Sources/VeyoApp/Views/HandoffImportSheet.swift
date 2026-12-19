import DevelopPanels
import EditEngine
import SwiftUI

struct HandoffImportSheet: View {
    @ObservedObject var appState: AppState
    @State private var selectedPolicy: HandoffMergePolicy = .fillUneditedOnly
    @State private var showUnmatchedList: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let report = appState.pendingHandoffReport {
                headerSection(report)
                summaryCards(report)
                noticesSection(report)
                policySection
                footerButtons(report)
            } else {
                Text("未加载有效的手机接力包。")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("关闭") {
                        appState.dismissHandoffImportSheet()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(22)
        .frame(width: 540)
        .background(DevelopTheme.canvasBackground)
    }

    private func headerSection(_ report: HandoffPreviewReport) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(DevelopTheme.accent)
                .frame(width: 40, height: 40)
                .background(DevelopTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("导入手机接力包")
                        .font(.title3.weight(.semibold))
                    Text(".veyopack")
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(DevelopTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.accent.opacity(0.14), in: Capsule())
                }
                Text("项目：\(report.projectName) · 导出于 \(Self.dateFormatter.string(from: report.exportedAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func summaryCards(_ report: HandoffPreviewReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                statTile(
                    title: "已匹配照片",
                    value: "\(report.matchedPhotos.count)",
                    icon: "photo",
                    highlight: !report.matchedPhotos.isEmpty
                )
                statTile(
                    title: "已匹配视频",
                    value: "\(report.matchedVideos.count)",
                    icon: "film",
                    highlight: !report.matchedVideos.isEmpty
                )
                statTile(
                    title: "未找到/跳过",
                    value: "\(report.unmatchedFilenames.count + report.ambiguousFilenames.count)",
                    icon: "questionmark.circle",
                    highlight: false
                )
            }

            if !report.unmatchedFilenames.isEmpty || !report.ambiguousFilenames.isEmpty {
                DisclosureGroup(
                    isExpanded: $showUnmatchedList,
                    content: {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(report.unmatchedFilenames, id: \.self) { name in
                                    Text("• \(name)（当前桌面目录未导入此原片）")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(report.ambiguousFilenames, id: \.self) { name in
                                    Text("• \(name)（存在多个同名文件且体积无法唯一匹配，已安全跳过）")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.orange)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                        }
                        .frame(maxHeight: 90)
                    },
                    label: {
                        Text("查看 \(report.unmatchedFilenames.count + report.ambiguousFilenames.count) 个未匹配文件明细")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                )
            }

            if !report.unmatchedFilenames.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("自动补齐未匹配原片（无需手动重复导入）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        Button {
                            appState.autoLinkUnmatchedHandoffFilesFromFolder()
                        } label: {
                            Label("选本地目录 / SD 卡自动 Link…", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)

                        if appState.pendingHandoffSourcePeerID != nil {
                            Button {
                                appState.pullUnmatchedOriginalsFromLANPeer(starredOnly: true)
                            } label: {
                                Label("拉取 ≥3★ 精选原片", systemImage: "wifi")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .disabled(appState.lanSync.isSyncing)

                            Button {
                                appState.pullUnmatchedOriginalsFromLANPeer(starredOnly: false)
                            } label: {
                                Label("拉取全部原片", systemImage: "arrow.down.circle")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .disabled(appState.lanSync.isSyncing)
                        }
                    }

                    if let progress = appState.lanSync.syncProgressText {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(progress)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DevelopTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(DevelopTheme.accent.opacity(0.28), lineWidth: 1)
                )
            }

            if report.totalMatchedCount == 0 {
                Text("当前桌面 Catalog 中尚未匹配到原片。可直接点击上方「自动 Link」或「从手机拉取原片」，匹配完成后即可一键导入全部调色与星标。")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func statTile(title: String, value: String, icon: String, highlight: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(highlight ? DevelopTheme.accent : .secondary)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(highlight ? .primary : .secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func noticesSection(_ report: HandoffPreviewReport) -> some View {
        let notices: [String] = {
            var list: [String] = []
            if report.photosWithMasksCount > 0 {
                list.append("\(report.photosWithMasksCount) 张照片在手机端包含局部蒙版（v1 暂不自动同步蒙版笔画，全局调色与星标将正常导入）。")
            }
            if report.videosWithLookPresetCount > 0 {
                list.append("\(report.videosWithLookPresetCount) 段视频在手机端使用了自定义 LUT / Look 预设，导入后可在桌面端重新挂载本地 .cube 文件。")
            }
            if report.videosWithCLog2FallbackCount > 0 {
                list.append("\(report.videosWithCLog2FallbackCount) 段视频使用了 C-Log2，桌面端将暂映射为 Canon Log 3 / Cinema Gamut。")
            }
            return list
        }()

        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(notices, id: \.self) { note in
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 1)
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var policySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("合并策略")
                .font(.subheadline.weight(.semibold))

            VStack(spacing: 6) {
                ForEach(HandoffMergePolicy.allCases) { policy in
                    let isSelected = (selectedPolicy == policy)
                    Button {
                        selectedPolicy = policy
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(isSelected ? DevelopTheme.accent : .secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(policy.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(policy.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? DevelopTheme.accent.opacity(0.12) : Color.white.opacity(0.03),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isSelected ? DevelopTheme.accent : Color.white.opacity(0.08), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func footerButtons(_ report: HandoffPreviewReport) -> some View {
        HStack {
            Spacer()
            Button("取消") {
                appState.dismissHandoffImportSheet()
            }
            .keyboardShortcut(.cancelAction)

            Button("导入 \(report.totalMatchedCount) 个匹配素材") {
                appState.applyPendingHandoffPack(policy: selectedPolicy)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .tint(DevelopTheme.accent)
            .disabled(report.totalMatchedCount == 0)
        }
        .padding(.top, 4)
    }
}
