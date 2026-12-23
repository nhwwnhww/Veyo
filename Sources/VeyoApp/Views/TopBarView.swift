import DevelopPanels
import EditEngine
import SwiftUI

struct TopBarView: View {
    @ObservedObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 16) {
            // Left: Projects Home, Photo | Video Toggle, Counts & Toast
            HStack(spacing: 10) {
                Button {
                    appState.openProjectsHome()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("相册")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.surfaceSlate)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("返回相册主页 (Cmd+Shift+P)")

                // Global Plan-A Mode Switch (Photo | Video)
                HStack(spacing: 2) {
                    ForEach(MediaMode.allCases) { mode in
                        let isSelected = appState.mediaMode == mode
                        Button {
                            appState.setMediaMode(mode)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode == .photo ? "photo" : "film")
                                    .font(.system(size: 10, weight: .medium))
                                Text(mode.displayName)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            }
                            .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(isSelected ? DevelopTheme.accentSoft : Color.clear)
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Switch to \(mode.displayName) Mode")
                    }
                }
                .padding(2)
                .background(DevelopTheme.canvasBackground)
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
                )
                .fixedSize()

                mediaCountBadge

                if let status = appState.statusMessage {
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(4)
                        .lineLimit(1)
                        .transition(.opacity)
                }
            }
            .frame(minWidth: 260, alignment: .leading)

            Spacer()

            // Center: Library | Develop module switch
            HStack(spacing: 2) {
                ForEach(AppModule.allCases) { module in
                    let isSelected = appState.activeModule == module
                    Button {
                        appState.setModule(module)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: module == .library ? "square.grid.2x2" : "slider.horizontal.3")
                                .font(.system(size: 11, weight: .medium))
                            Text(module.rawValue)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        }
                        .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(isSelected ? DevelopTheme.accentSoft : Color.clear)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help(module == .library ? "Library (G)" : "Develop (D)")
                }
            }
            .padding(2)
            .background(DevelopTheme.canvasBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
            )
            .cornerRadius(7)

            Spacer()

            // Right: Mobile Handoff Badge, Data Folder, Import & Export
            HStack(spacing: 8) {
                if let handoff = appState.lastMobileHandoff {
                    let sourceIcon = handoff.sourcePlatform?.symbolName ?? "iphone.and.arrow.forward"
                    let sourcePlatformName = handoff.sourcePlatform?.displayName
                    let sourceSummary: String = {
                        if let device = handoff.sourceDeviceName, !device.isEmpty {
                            if let platform = sourcePlatformName {
                                return "\(device) · \(platform)"
                            }
                            return device
                        }
                        if let platform = sourcePlatformName {
                            return "\(platform) 同步 · \(handoff.totalUpdatedCount)"
                        }
                        return "手机接力 · \(handoff.totalUpdatedCount)"
                    }()
                    Menu {
                        if let device = handoff.sourceDeviceName, !device.isEmpty {
                            if let platform = sourcePlatformName {
                                Text("来源设备：\(device)（\(platform)）")
                            } else {
                                Text("来源设备：\(device)")
                            }
                        } else if let platform = sourcePlatformName {
                            Text("来源平台：\(platform)")
                        }
                        Text("来源相册：\(handoff.projectName)")
                        Text("同步时间：\(handoff.importedAt.formatted(date: .abbreviated, time: .shortened))")
                        Text("已应用：照片 \(handoff.updatedPhotoCount)/\(handoff.matchedPhotoCount) · 视频 \(handoff.updatedVideoCount)/\(handoff.matchedVideoCount)")
                        if handoff.unmatchedCount > 0 {
                            Text("未匹配：\(handoff.unmatchedCount) 项")
                        }
                        Divider()
                        Button("局域网双向同步…") {
                            appState.isLANSyncSheetPresented = true
                        }
                        Button("再次导入接力包…") {
                            appState.importHandoffPackViaPanel()
                        }
                        Button("返回相册主页") {
                            appState.openProjectsHome()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: sourceIcon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(sourceSummary)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .foregroundColor(Color(red: 0.56, green: 0.92, blue: 0.68))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(red: 0.16, green: 0.34, blue: 0.22).opacity(0.85))
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color(red: 0.34, green: 0.72, blue: 0.46).opacity(0.45), lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("最近同步：\(sourceSummary) · \(handoff.projectName)（已更新 \(handoff.totalUpdatedCount) 项）")
                }

                if let workspaceDir = appState.workspaceDirectory {
                    Menu {
                        Button("返回相册主页") {
                            appState.openProjectsHome()
                        }
                        Button("局域网双向同步…") {
                            appState.isLANSyncSheetPresented = true
                        }
                        Button("导入手机接力包…") {
                            appState.importHandoffPackViaPanel()
                        }
                        Divider()
                        Button("Reveal in Finder") {
                            appState.revealWorkspaceDirectoryInFinder()
                        }
                        Button("Change Data Folder…") {
                            appState.chooseWorkspaceDirectoryViaPanel()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 10))
                            Text(workspaceDir.lastPathComponent)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundColor(DevelopTheme.labelSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.surfaceSlate.opacity(0.75))
                        .cornerRadius(5)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("\(BrandIdentity.displayName) Data Folder: \(workspaceDir.path)")
                }

                if appState.devRestartService.isAvailable {
                    devRebuildButton
                }

                Button {
                    appState.openAssetHub(tab: .effects)
                } label: {
                    Label("资源中心", systemImage: "square.stack.3d.up")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.surfaceSlate)
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("打开统一资源中心（音乐库 / 云端特效与 LUTs / 预设库）")

                Button {
                    openWindow(id: SecondaryDisplayStore.windowID)
                } label: {
                    Image(systemName: "display.2")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.surfaceSlate)
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("打开第二显示屏 / 监看副屏 (⌥⌘2)")

                Button {
                    openWindow(id: KeyboardShortcutStore.windowID)
                } label: {
                    Image(systemName: "keyboard")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.surfaceSlate)
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .help("打开操作指南与快捷键自定义窗口 (⌘/)")

                if appState.mediaMode == .photo || appState.activeModule == .library {
                    Button {
                        appState.importViaPanel()
                    } label: {
                        Label("Import…", systemImage: "square.and.arrow.down")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.surfaceSlate)
                            .foregroundColor(DevelopTheme.labelPrimary)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help("Import Media or Folder (Cmd+O)")
                }

                if appState.mediaMode == .photo {
                    let exportDisabled = appState.exportTargets.isEmpty
                    Button {
                        appState.isExportSheetPresented = true
                    } label: {
                        Label("Export…", systemImage: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(exportDisabled ? DevelopTheme.surfaceSlate.opacity(0.6) : DevelopTheme.accent)
                            .foregroundColor(exportDisabled ? DevelopTheme.labelMuted : DevelopTheme.accentForeground)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(exportDisabled)
                    .help("Export Selected Photos (Cmd+Shift+E)")
                }
            }
            .frame(minWidth: 260, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(DevelopTheme.panelBackground)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(DevelopTheme.surfaceSlate),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private var mediaCountBadge: some View {
        switch appState.mediaMode {
        case .photo:
            if !appState.photos.isEmpty {
                Text("\(appState.photos.count) photo\(appState.photos.count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(DevelopTheme.labelSecondary.opacity(0.75))
                    .padding(.leading, 2)
                    .fixedSize()
            }
        case .video:
            let count = appState.videoWorkspace.videos.count
            if count > 0 {
                Text("\(count) clip\(count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(DevelopTheme.labelSecondary.opacity(0.75))
                    .padding(.leading, 2)
                    .fixedSize()
            }
        }
    }

    private var devRebuildButton: some View {
        let isBuilding = appState.devRestartService.isBuilding
        let hasFailure = appState.devRestartService.hasFailure
        let helpText: String = {
            if isBuilding {
                return "Building latest changes..."
            }
            if hasFailure {
                return "Last build failed — click to retry (⌃⌥⌘R)"
            }
            return "Rebuild & Restart with latest code (⌃⌥⌘R)"
        }()

        return Button {
            appState.triggerDevRebuildAndRestart()
        } label: {
            ZStack(alignment: .topTrailing) {
                Group {
                    if isBuilding {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.65)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: 24, height: 22)

                if hasFailure && !isBuilding {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                        .overlay(
                            Circle()
                                .stroke(Color(white: 0.17), lineWidth: 1)
                        )
                        .offset(x: 1, y: -1)
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
            .background(Color(white: 0.22))
            .cornerRadius(5)
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(hasFailure && !isBuilding ? Color.red.opacity(0.65) : Color(white: 0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isBuilding)
        .help(helpText)
        .contextMenu {
            if hasFailure {
                Button("View Last Build Error…") {
                    appState.isDevRestartErrorSheetPresented = true
                }
            }
            Button("Rebuild & Restart") {
                appState.triggerDevRebuildAndRestart()
            }
            .disabled(isBuilding)
        }
    }
}
