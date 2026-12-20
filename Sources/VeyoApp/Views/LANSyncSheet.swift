import DevelopPanels
import EditEngine
import SwiftUI

struct LANSyncSheet: View {
    @ObservedObject var appState: AppState
    @ObservedObject var lanSync: LANSyncManager

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            if let progress = lanSync.syncProgressText {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(progress)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                    Spacer()
                }
                .padding(10)
                .background(DevelopTheme.accent.opacity(0.14))
                .cornerRadius(8)
            }

            if let error = lanSync.lastErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundColor(DevelopTheme.labelPrimary)
                    Spacer()
                }
                .padding(10)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }

            if let status = lanSync.lastStatusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundColor(DevelopTheme.labelPrimary)
                    Spacer()
                }
                .padding(10)
                .background(Color.green.opacity(0.12))
                .cornerRadius(8)
            }

            if lanSync.discoveredPeers.isEmpty {
                emptyPeersView
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(lanSync.discoveredPeers) { peer in
                            peerCard(peer)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 220, maxHeight: 380)
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(lanSync.isListening ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(lanSync.isListening
                         ? "局域网广播已开启：\(lanSync.deviceName)"
                         : "局域网服务初始化中…")
                        .font(.system(size: 11))
                        .foregroundColor(DevelopTheme.labelSecondary)
                }

                Spacer()

                Button {
                    lanSync.refreshPeers()
                } label: {
                    Label("刷新设备", systemImage: "arrow.clockwise")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .disabled(lanSync.isSyncing)

                Button("关闭") {
                    appState.isLANSyncSheetPresented = false
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 600)
        .background(DevelopTheme.panelBackground)
        .onAppear {
            lanSync.refreshPeers()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DevelopTheme.accent.opacity(0.16))
                    .frame(width: 40, height: 40)
                Image(systemName: "wifi")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(DevelopTheme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("局域网双向同步 (Veyo LAN Sync v3)")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("同 Wi-Fi 下自动发现 iPhone、Windows 与 Mac，支持字段级无冲突合并相册索引、星级调色与预设。")
                    .font(.system(size: 12))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }
            Spacer()
        }
    }

    private var emptyPeersView: some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 32, weight: .light))
                .foregroundColor(DevelopTheme.labelSecondary.opacity(0.7))
            Text("暂未发现局域网内的其他 Veyo 设备")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(DevelopTheme.labelPrimary)
            Text("请确保 iPhone、Windows 台式机或 Mac 连在同一个 Wi-Fi（或个人热点），并打开 Veyo 的「局域网同步」功能。")
                .font(.system(size: 11))
                .foregroundColor(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(DevelopTheme.surfaceSlate.opacity(0.4))
        .cornerRadius(10)
    }

    private func peerCard(_ peer: LANSyncPeer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: peer.platform.symbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(platformColor(for: peer.platform))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(peer.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelPrimary)
                        Text(peer.platform.displayName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(platformColor(for: peer.platform))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(platformColor(for: peer.platform).opacity(0.16), in: Capsule())
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(peer.connectionState == .reconnecting ? Color.orange : Color.green)
                            .frame(width: 6, height: 6)
                        Text("\(peer.projects.count) 个相册 · \(peer.connectionState == .reconnecting ? "重连中…" : "已在线")")
                            .font(.system(size: 11))
                            .foregroundColor(peer.connectionState == .reconnecting ? .orange : DevelopTheme.labelSecondary)
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        Task { await lanSync.syncPresetsWithPeer(peer) }
                    } label: {
                        Label("同步预设", systemImage: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(lanSync.isSyncing)

                    if appState.hasValidWorkspaceDirectory {
                        Button {
                            Task { await lanSync.pushCurrentProjectToPeer(peer) }
                        } label: {
                            Label("推送当前相册到 \(peer.platform.displayName)", systemImage: "arrow.up.circle")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(lanSync.isSyncing)
                    }
                }
            }

            if peer.projects.isEmpty {
                Text("对方暂无可同步相册")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelSecondary)
            } else {
                VStack(spacing: 6) {
                    ForEach(peer.projects) { project in
                        let isLinked = isLinkedProject(project)
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(project.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(DevelopTheme.labelPrimary)
                                    if isLinked {
                                        Text("已绑定当前相册")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundColor(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                    }
                                }
                                Text("\(project.photoCount) 照片 · \(project.videoCount) 视频 · \(project.ratedCount) 已评星 · \(project.editedCount) 已调色")
                                    .font(.system(size: 11))
                                    .foregroundColor(DevelopTheme.labelSecondary)
                            }
                            Spacer()
                            if isLinked {
                                Button {
                                    Task { await lanSync.bidirectionalSyncWithPeer(peer, project: project) }
                                } label: {
                                    Label("一键双向同步", systemImage: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(.green)
                                .disabled(lanSync.isSyncing)

                                Button {
                                    Task { await lanSync.pullProjectFromPeer(peer, project: project) }
                                } label: {
                                    Text("导入选项")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.bordered)
                                .disabled(lanSync.isSyncing)
                            } else {
                                Button {
                                    Task { await lanSync.pullProjectFromPeer(peer, project: project) }
                                } label: {
                                    Label("克隆 / 拉取到 Mac", systemImage: "arrow.down.circle.fill")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(DevelopTheme.accent)
                                .disabled(lanSync.isSyncing)
                            }
                        }
                        .padding(10)
                        .background(DevelopTheme.canvasBackground.opacity(0.6))
                        .cornerRadius(8)
                    }
                }
            }
        }
        .padding(14)
        .background(DevelopTheme.surfaceSlate.opacity(0.65))
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func platformColor(for platform: LANSyncPlatform) -> Color {
        switch platform {
        case .windows: return .cyan
        case .iOS: return .green
        case .macOS: return DevelopTheme.accent
        }
    }

    private func isLinkedProject(_ project: LANSyncProjectSummary) -> Bool {
        guard appState.hasValidWorkspaceDirectory else { return false }
        if let localSyncID = appState.albumSyncID, localSyncID == project.effectiveAlbumSyncID {
            return true
        }
        if appState.linkedMobileProjectID == project.id || appState.linkedMobileProjectID == project.albumSyncID {
            return true
        }
        if let dirName = appState.workspaceDirectory?.lastPathComponent,
           dirName.caseInsensitiveCompare(project.name) == .orderedSame {
            return true
        }
        return false
    }
}
