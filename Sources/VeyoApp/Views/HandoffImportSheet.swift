import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

struct HandoffImportSheet: View {
    enum ImportMode: String, CaseIterable, Identifiable {
        case cloneNewProject
        case mergeCurrentProject

        var id: String { rawValue }
        var title: String {
            switch self {
            case .cloneNewProject: return "一键克隆为新 Mac 相册"
            case .mergeCurrentProject: return "合并到当前相册"
            }
        }
    }

    @ObservedObject var appState: AppState
    @State private var mode: ImportMode = .cloneNewProject
    @State private var didInitializeMode: Bool = false
    @State private var cloneProjectName: String = ""
    @State private var cloneParentDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    @State private var pullMissingFromLAN: Bool = false
    @State private var selectedPolicy: HandoffMergePolicy = .newestWins
    @State private var showUnmatchedList: Bool = false
    @State private var showMissingCloneList: Bool = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let pack = appState.pendingHandoffPack, let report = appState.pendingHandoffReport {
                headerSection(pack: pack, report: report)

                if appState.hasValidWorkspaceDirectory {
                    Picker("", selection: $mode) {
                        ForEach(ImportMode.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(appState.isCloningHandoffProject)
                }

                if mode == .cloneNewProject || !appState.hasValidWorkspaceDirectory {
                    cloneModeSection(pack: pack, report: report)
                    noticesSection(report)
                    cloneFooterButtons(pack: pack)
                } else {
                    summaryCards(report)
                    noticesSection(report)
                    policySection
                    mergeFooterButtons(report)
                }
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
        .frame(width: 560)
        .background(DevelopTheme.canvasBackground)
        .onAppear {
            initializeStateIfNeeded()
        }
        .onChange(of: appState.pendingHandoffPack?.projectID) { _, _ in
            didInitializeMode = false
            initializeStateIfNeeded()
        }
    }

    private func initializeStateIfNeeded() {
        guard !didInitializeMode, let pack = appState.pendingHandoffPack else { return }
        didInitializeMode = true
        cloneProjectName = pack.projectName
        cloneParentDirectory = appState.defaultNewProjectParentDirectory()
        if !appState.hasValidWorkspaceDirectory {
            mode = .cloneNewProject
        } else if let report = appState.pendingHandoffReport, report.totalMatchedCount > 0 {
            mode = .mergeCurrentProject
        } else {
            mode = .cloneNewProject
        }
    }

    private var isSourcePeerOnline: Bool {
        guard let peerID = appState.pendingHandoffSourcePeerID else { return false }
        return appState.lanSync.discoveredPeers.contains { $0.id == peerID }
    }

    private func headerSection(pack: VeyoHandoffPack, report: HandoffPreviewReport) -> some View {
        let sourceIcon = appState.pendingHandoffSourcePlatform?.symbolName ?? "iphone.and.arrow.forward"
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: sourceIcon)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(DevelopTheme.accent)
                .frame(width: 40, height: 40)
                .background(DevelopTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(mode == .cloneNewProject || !appState.hasValidWorkspaceDirectory ? "一键克隆相册到 Mac" : "导入接力同步包")
                        .font(.title3.weight(.semibold))
                    if let peerName = appState.pendingHandoffSourcePeerName {
                        Text(peerName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DevelopTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DevelopTheme.accent.opacity(0.14), in: Capsule())
                    } else {
                        Text(".veyopack")
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(DevelopTheme.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DevelopTheme.accent.opacity(0.14), in: Capsule())
                    }
                    if let platform = appState.pendingHandoffSourcePlatform {
                        Text(platform.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                }
                Text("来源相册：\(pack.projectName) · \(pack.items.count) 个素材 · 导出于 \(Self.dateFormatter.string(from: report.exportedAt))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: - One-Click Clone Mode

    private func cloneModeSection(pack: VeyoHandoffPack, report: HandoffPreviewReport) -> some View {
        let photoCount = pack.items.filter { $0.assetType == "photo" }.count
        let videoCount = pack.items.filter { $0.assetType == "video" }.count
        let editedCount = pack.items.filter { $0.isEdited || $0.rating > 0 }.count

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                statTile(title: "手机照片", value: "\(photoCount)", icon: "photo", highlight: photoCount > 0)
                statTile(title: "手机视频", value: "\(videoCount)", icon: "film", highlight: videoCount > 0)
                statTile(title: "已调色 / 评星", value: "\(editedCount)", icon: "slider.horizontal.3", highlight: editedCount > 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text("Mac 相册名")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)
                    TextField("输入新相册名称", text: $cloneProjectName)
                        .textFieldStyle(.roundedBorder)
                        .disabled(appState.isCloningHandoffProject)
                }

                HStack(spacing: 10) {
                    Text("保存位置")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 72, alignment: .leading)
                    Text(cloneParentDirectory.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("选择位置…") {
                        chooseCloneParentDirectory()
                    }
                    .controlSize(.small)
                    .disabled(appState.isCloningHandoffProject)
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )

            externalVolumeScanCard(pack: pack)

            if let progress = appState.handoffCloneProgressText ?? appState.lanSync.syncProgressText {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progress)
                        .font(.caption)
                        .foregroundStyle(DevelopTheme.accent)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func externalVolumeScanCard(pack: VeyoHandoffPack) -> some View {
        let scan = appState.handoffVolumeScanResult
        let matchedCount = scan?.matchedCount ?? 0
        let totalCount = scan?.totalCount ?? pack.items.count
        let missingNames = scan?.missingFilenames ?? []
        let allMatched = totalCount > 0 && matchedCount == totalCount

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if appState.isScanningHandoffVolumes {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在自动扫描已插入的外接 U 盘 / SSD 原片…")
                        .font(.caption.weight(.semibold))
                } else if matchedCount > 0 {
                    Image(systemName: allMatched ? "checkmark.circle.fill" : "externaldrive.fill.badge.checkmark")
                        .foregroundStyle(allMatched ? .green : DevelopTheme.accent)
                    Text("外接盘已自动匹配 \(matchedCount) / \(totalCount) 个原片（零拷贝直连）")
                        .font(.caption.weight(.semibold))
                } else {
                    Image(systemName: "externaldrive.badge.questionmark")
                        .foregroundStyle(.orange)
                    Text("暂未在外接盘中匹配到原片")
                        .font(.caption.weight(.semibold))
                }
                Spacer()
            }

            if let scan, !appState.isScanningHandoffVolumes {
                if !scan.matchedVolumeNames.isEmpty {
                    Text("命中卷：\(scan.matchedVolumeNames.joined(separator: "、"))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if !scan.scannedVolumeNames.isEmpty {
                    Text("已扫描外接卷：\(scan.scannedVolumeNames.joined(separator: "、"))，未发现同名原片。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("当前未检测到已挂载的外接 U 盘 / SSD。插入 U 盘后会自动重新扫描，或手动指定原片目录。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if !missingNames.isEmpty {
                    DisclosureGroup(isExpanded: $showMissingCloneList) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(missingNames, id: \.self) { name in
                                    Text("• \(name)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                        }
                        .frame(maxHeight: 72)
                    } label: {
                        Text("查看 \(missingNames.count) 个未在 U 盘找到的文件")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if isSourcePeerOnline {
                        Toggle(isOn: $pullMissingFromLAN) {
                            Text("同时通过局域网从手机拉取剩余 \(missingNames.count) 个未匹配原片")
                                .font(.caption)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(appState.isCloningHandoffProject)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    appState.scanExternalVolumesForPendingHandoff()
                } label: {
                    Label("重新扫描 U 盘", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isScanningHandoffVolumes || appState.isCloningHandoffProject)

                Button {
                    appState.pickAdditionalFolderForHandoffClone()
                } label: {
                    Label("手动选原片目录…", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(appState.isScanningHandoffVolumes || appState.isCloningHandoffProject)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (allMatched ? Color.green.opacity(0.08) : DevelopTheme.accent.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(allMatched ? Color.green.opacity(0.32) : DevelopTheme.accent.opacity(0.28), lineWidth: 1)
        )
    }

    private func cloneFooterButtons(pack: VeyoHandoffPack) -> some View {
        let matchedURLs = appState.handoffVolumeScanResult?.matchedFileURLs ?? []
        let matchedCount = appState.handoffVolumeScanResult?.matchedCount ?? 0
        let buttonTitle: String = {
            if appState.isCloningHandoffProject {
                return "正在克隆相册…"
            }
            if matchedCount > 0 {
                return "一键克隆到 Mac（直连 \(matchedCount) 个原片）"
            }
            return "创建空相册并等待补齐原片"
        }()

        return HStack {
            Spacer()
            Button("取消") {
                appState.dismissHandoffImportSheet()
            }
            .keyboardShortcut(.cancelAction)
            .disabled(appState.isCloningHandoffProject)

            Button(buttonTitle) {
                appState.cloneMobileProjectToMac(
                    projectName: cloneProjectName.isEmpty ? pack.projectName : cloneProjectName,
                    parentDirectory: cloneParentDirectory,
                    matchedMediaURLs: matchedURLs,
                    pullMissingFromLAN: pullMissingFromLAN && isSourcePeerOnline
                )
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .tint(DevelopTheme.accent)
            .disabled(appState.isScanningHandoffVolumes || appState.isCloningHandoffProject)
        }
        .padding(.top, 4)
    }

    private func chooseCloneParentDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择新 Mac 相册的存放文件夹"
        panel.prompt = "选择此目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = cloneParentDirectory
        if panel.runModal() == .OK, let url = panel.url {
            cloneParentDirectory = url.standardizedFileURL
        }
    }

    // MARK: - Merge Current Project Mode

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
                            appState.autoLinkUnmatchedHandoffFilesFromExternalVolumes()
                        } label: {
                            Label("自动扫 U 盘 Link", systemImage: "externaldrive.badge.plus")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(appState.isScanningHandoffVolumes)

                        Button {
                            appState.autoLinkUnmatchedHandoffFilesFromFolder()
                        } label: {
                            Label("选目录 / SD 卡…", systemImage: "folder.badge.plus")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.bordered)

                        if appState.pendingHandoffSourcePeerID != nil {
                            Button {
                                appState.pullUnmatchedOriginalsFromLANPeer(starredOnly: true)
                            } label: {
                                Label("拉取 ≥3★", systemImage: "wifi")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                            .disabled(appState.lanSync.isSyncing)

                            Button {
                                appState.pullUnmatchedOriginalsFromLANPeer(starredOnly: false)
                            } label: {
                                Label("拉取全部", systemImage: "arrow.down.circle")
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
                Text("当前桌面 Catalog 中尚未匹配到原片。可切换到上方「一键克隆为新 Mac 相册」，或点击「自动扫 U 盘 Link」补齐原片。")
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

    private func mergeFooterButtons(_ report: HandoffPreviewReport) -> some View {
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
