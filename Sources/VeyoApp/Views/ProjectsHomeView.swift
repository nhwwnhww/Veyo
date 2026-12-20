import AppKit
import DevelopPanels
import EditEngine
import SwiftUI

struct ProjectsHomeView: View {
    @ObservedObject var appState: AppState

    @State private var searchText: String = ""
    @State private var selectedFilter: ProjectFilter = .all
    @State private var isNewProjectSheetPresented: Bool = false
    @State private var selectedProjectPaths: Set<String> = []
    @State private var selectionAnchorPath: String? = nil
    @State private var isBatchRemoveConfirmationPresented: Bool = false
    @FocusState private var isSearchFieldFocused: Bool

    enum ProjectFilter: String, CaseIterable, Identifiable {
        case all = "全部相册"
        case handoff = "已从手机接力"

        var id: String { rawValue }
    }

    private var filteredProjects: [RecentProjectRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.recentProjects.filter { project in
            if selectedFilter == .handoff && project.lastMobileHandoff == nil {
                return false
            }
            if query.isEmpty { return true }
            if project.name.lowercased().contains(query) { return true }
            if project.path.lowercased().contains(query) { return true }
            if let mobileName = project.lastMobileHandoff?.projectName.lowercased(),
               mobileName.contains(query) {
                return true
            }
            if let sourceDevice = project.lastMobileHandoff?.sourceDeviceName?.lowercased(),
               sourceDevice.contains(query) {
                return true
            }
            if let sourcePlatform = project.lastMobileHandoff?.sourcePlatform?.displayName.lowercased(),
               sourcePlatform.contains(query) {
                return true
            }
            return false
        }
    }

    private var selectedProjects: [RecentProjectRecord] {
        filteredProjects.filter { selectedProjectPaths.contains($0.path) }
    }

    private var handoffProjectCount: Int {
        appState.recentProjects.filter { $0.lastMobileHandoff != nil }.count
    }

    private let columns = [
        GridItem(.adaptive(minimum: 310, maximum: 420), spacing: 18)
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Divider()
                .background(DevelopTheme.surfaceSlate)

            toolbarRow

            if !selectedProjects.isEmpty {
                selectionActionBar
            }

            if filteredProjects.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(filteredProjects) { project in
                            ProjectCardView(
                                project: project,
                                coverImage: appState.projectCoverThumbnails[project.path],
                                isCurrentWorkspace: appState.workspaceDirectory?.standardizedFileURL.path == project.path,
                                isSelected: selectedProjectPaths.contains(project.path),
                                onSelect: {
                                    isSearchFieldFocused = false
                                    handleProjectClick(project)
                                },
                                onOpen: {
                                    isSearchFieldFocused = false
                                    selectedProjectPaths = [project.path]
                                    selectionAnchorPath = project.path
                                    appState.openRecentProject(project)
                                },
                                onImportHandoff: {
                                    appState.importHandoffPackIntoRecentProject(project)
                                },
                                onRevealInFinder: {
                                    appState.revealRecentProjectInFinder(project)
                                },
                                onRemove: {
                                    selectedProjectPaths.remove(project.path)
                                    if selectionAnchorPath == project.path {
                                        selectionAnchorPath = nil
                                    }
                                    appState.removeRecentProject(project)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            isSearchFieldFocused = false
                            clearSelection()
                        }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DevelopTheme.canvasBackground)
        .background(keyboardShortcutsLayer)
        .onAppear {
            appState.refreshRecentProjectsMetadata()
        }
        .onChange(of: filteredProjects.map(\.path)) { _, visiblePaths in
            let visibleSet = Set(visiblePaths)
            let pruned = selectedProjectPaths.intersection(visibleSet)
            if pruned != selectedProjectPaths {
                selectedProjectPaths = pruned
            }
            if let anchor = selectionAnchorPath, !visibleSet.contains(anchor) {
                selectionAnchorPath = nil
            }
        }
        .sheet(isPresented: $isNewProjectSheetPresented) {
            NewProjectSheet(appState: appState)
        }
        .alert(
            selectedProjects.count == 1
                ? "从最近列表移除「\(selectedProjects[0].name)」？"
                : "从最近列表移除 \(selectedProjects.count) 个相册？",
            isPresented: $isBatchRemoveConfirmationPresented
        ) {
            Button("取消", role: .cancel) {}
            Button("确认移除", role: .destructive) {
                removeSelectedProjects()
            }
        } message: {
            Text("仅会从 Veyo 的最近相册列表中移除，不会删除本地相册文件夹或原始素材文件。")
        }
    }

    @ViewBuilder
    private var keyboardShortcutsLayer: some View {
        if !isSearchFieldFocused && !isNewProjectSheetPresented {
            ZStack {
                Button("") {
                    selectAllVisibleProjects()
                }
                .keyboardShortcut("a", modifiers: .command)
                .disabled(filteredProjects.isEmpty)

                Button("") {
                    clearSelection()
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(selectedProjects.isEmpty)

                Button("") {
                    if selectedProjects.count == 1, !selectedProjects[0].isMissingDirectory {
                        appState.openRecentProject(selectedProjects[0])
                    }
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(selectedProjects.count != 1 || selectedProjects.first?.isMissingDirectory == true)

                Button("") {
                    if !selectedProjects.isEmpty {
                        isBatchRemoveConfirmationPresented = true
                    }
                }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(selectedProjects.isEmpty)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    private func handleProjectClick(_ project: RecentProjectRecord) {
        let modifiers = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.shift) {
            let visiblePaths = filteredProjects.map(\.path)
            guard let clickedIndex = visiblePaths.firstIndex(of: project.path) else {
                selectedProjectPaths = [project.path]
                selectionAnchorPath = project.path
                return
            }
            let anchorIndex: Int = {
                if let anchor = selectionAnchorPath,
                   let idx = visiblePaths.firstIndex(of: anchor) {
                    return idx
                }
                if let firstSelected = visiblePaths.firstIndex(where: { selectedProjectPaths.contains($0) }) {
                    return firstSelected
                }
                return clickedIndex
            }()
            let lower = min(anchorIndex, clickedIndex)
            let upper = max(anchorIndex, clickedIndex)
            let rangePaths = Set(visiblePaths[lower...upper])
            if modifiers.contains(.command) {
                selectedProjectPaths.formUnion(rangePaths)
            } else {
                selectedProjectPaths = rangePaths
            }
            if selectionAnchorPath == nil {
                selectionAnchorPath = visiblePaths[anchorIndex]
            }
        } else if modifiers.contains(.command) {
            if selectedProjectPaths.contains(project.path) {
                selectedProjectPaths.remove(project.path)
            } else {
                selectedProjectPaths.insert(project.path)
            }
            selectionAnchorPath = project.path
        } else {
            selectedProjectPaths = [project.path]
            selectionAnchorPath = project.path
        }
    }

    private func selectAllVisibleProjects() {
        let visiblePaths = filteredProjects.map(\.path)
        selectedProjectPaths = Set(visiblePaths)
        if selectionAnchorPath == nil {
            selectionAnchorPath = visiblePaths.first
        }
    }

    private func clearSelection() {
        selectedProjectPaths.removeAll()
        selectionAnchorPath = nil
    }

    private func removeSelectedProjects() {
        let targets = selectedProjects
        guard !targets.isEmpty else { return }
        for project in targets {
            appState.removeRecentProject(project)
        }
        clearSelection()
        appState.showToast("已从最近列表移除 \(targets.count) 个相册")
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(BrandIdentity.displayName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(DevelopTheme.labelPrimary)
                    Text("相册主页")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(DevelopTheme.labelSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.surfaceSlate)
                        .clipShape(Capsule())
                }
                Text("管理本地相册目录，快速切换最近相册，并查看 Veyo Mobile 手机接力导入状态")
                    .font(.system(size: 12))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }

            Spacer()

            if let status = appState.statusMessage {
                Text(status)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.surfaceSlate)
                    .cornerRadius(6)
                    .lineLimit(1)
            }

            HStack(spacing: 10) {
                if appState.hasValidWorkspaceDirectory, let currentDir = appState.workspaceDirectory {
                    Button {
                        appState.closeProjectsHomeIfPossible()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.uturn.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("返回「\(currentDir.lastPathComponent)」")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    appState.isCloudEffectsSheetPresented = true
                } label: {
                    Label("云端特效库", systemImage: "icloud.and.arrow.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("打开 Google Drive 云端特效与转场库")

                Button {
                    appState.isLANSyncSheetPresented = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "wifi")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(appState.lanSync.discoveredPeers.isEmpty ? DevelopTheme.labelPrimary : .green)
                        Text(appState.lanSync.discoveredPeers.isEmpty
                             ? "局域网同步"
                             : "局域网同步 (\(appState.lanSync.discoveredPeers.count))")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(DevelopTheme.labelPrimary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        appState.lanSync.discoveredPeers.isEmpty
                            ? DevelopTheme.surfaceSlate
                            : Color.green.opacity(0.18)
                    )
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("同一 Wi-Fi 下自动发现 iPhone 并双向同步相册")

                Button {
                    appState.importHandoffPackViaPanel()
                } label: {
                    Label("导入手机接力包…", systemImage: "iphone.and.arrow.forward")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .help("选择从 Veyo Mobile AirDrop 传来的 .veyopack 文件 (Cmd+Shift+I)")

                Button {
                    appState.openExistingProjectViaPanel()
                } label: {
                    Label("打开已有目录…", systemImage: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Button {
                    isNewProjectSheetPresented = true
                } label: {
                    Label("新建相册", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(DevelopTheme.accentForeground)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(DevelopTheme.accent)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 18)
        .background(DevelopTheme.panelBackground)
    }

    private var toolbarRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                ForEach(ProjectFilter.allCases) { filter in
                    let isSelected = selectedFilter == filter
                    let count = filter == .all ? appState.recentProjects.count : handoffProjectCount
                    Button {
                        selectedFilter = filter
                    } label: {
                        HStack(spacing: 5) {
                            if filter == .handoff {
                                Image(systemName: "iphone.and.arrow.forward")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            Text(filter.rawValue)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            Text("\(count)")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundColor(isSelected ? DevelopTheme.accentForeground.opacity(0.85) : DevelopTheme.labelMuted)
                        }
                        .foregroundColor(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(isSelected ? DevelopTheme.accentSoft : DevelopTheme.panelBackground)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(isSelected ? DevelopTheme.accent.opacity(0.55) : DevelopTheme.surfaceSlate, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if selectedProjects.isEmpty && !filteredProjects.isEmpty {
                Text("单击选择 · 双击打开 · ⇧ 连选 · ⌘ 多选")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                    .lineLimit(1)
                    .padding(.leading, 6)
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                TextField("搜索相册名称、路径或手机相册名…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(DevelopTheme.labelPrimary)
                    .frame(width: 240)
                    .focused($isSearchFieldFocused)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(DevelopTheme.labelMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.panelBackground)
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
            )

            Button {
                appState.refreshRecentProjectsMetadata()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)
                    .padding(7)
                    .background(DevelopTheme.panelBackground)
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("刷新所有相册的素材数量与手机接力状态")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private var selectionActionBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(DevelopTheme.accent)
                Text("已选择 \(selectedProjects.count) 个相册")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("双击打开 · ⇧ 连选 · ⌘ 多选")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
            }

            Spacer()

            if selectedProjects.count == 1, let single = selectedProjects.first {
                Button {
                    appState.openRecentProject(single)
                } label: {
                    Label("打开相册", systemImage: "folder.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.surfaceSlate)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .disabled(single.isMissingDirectory)
            }

            if selectedProjects.count < filteredProjects.count {
                Button("全选 (\(filteredProjects.count))") {
                    selectAllVisibleProjects()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(DevelopTheme.labelSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(DevelopTheme.surfaceSlate.opacity(0.65))
                .cornerRadius(6)
                .buttonStyle(.plain)
            }

            Button {
                isBatchRemoveConfirmationPresented = true
            } label: {
                Label("批量移除 (\(selectedProjects.count))", systemImage: "trash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.82))
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .help("从最近相册列表中批量移除所选相册（不会删除本地文件）")

            Button("取消选择") {
                clearSelection()
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(DevelopTheme.labelSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(DevelopTheme.surfaceSlate.opacity(0.45))
            .cornerRadius(6)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(DevelopTheme.panelBackground)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(DevelopTheme.accent.opacity(0.45), lineWidth: 1)
        )
        .padding(.horizontal, 28)
        .padding(.bottom, 6)
    }

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: selectedFilter == .handoff ? "iphone.and.arrow.forward" : "folder.badge.plus")
                .font(.system(size: 38, weight: .light))
                .foregroundColor(DevelopTheme.labelMuted)

            Text(emptyTitle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(DevelopTheme.labelPrimary)

            Text(emptySubtitle)
                .font(.system(size: 13))
                .foregroundColor(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 12) {
                if selectedFilter == .handoff || !searchText.isEmpty {
                    Button("显示全部相册") {
                        selectedFilter = .all
                        searchText = ""
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button("新建相册") {
                        isNewProjectSheetPresented = true
                    }
                    .buttonStyle(.borderedProminent)

                    Button("打开已有目录…") {
                        appState.openExistingProjectViaPanel()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有匹配「\(searchText)」的相册"
        }
        if selectedFilter == .handoff {
            return "还没有已导入手机接力包的相册"
        }
        return "还没有最近打开的相册"
    }

    private var emptySubtitle: String {
        if selectedFilter == .handoff {
            return "在 iPhone 上用 Veyo Mobile 导出 .veyopack 并 AirDrop 到 Mac 后，双击或拖入任意相册即可同步星标与调色。"
        }
        return "每个 Veyo 相册对应一个本地数据目录（零拷贝保存 catalog.json、缩略图缓存和调色参数）。新建或打开一个目录即可开始。"
    }
}

private struct ProjectCardView: View {
    let project: RecentProjectRecord
    let coverImage: CGImage?
    let isCurrentWorkspace: Bool
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpen: () -> Void
    let onImportHandoff: () -> Void
    let onRevealInFinder: () -> Void
    let onRemove: () -> Void

    @State private var isHovering: Bool = false

    private var cardBorderColor: Color {
        if isSelected {
            return DevelopTheme.accent
        }
        if isCurrentWorkspace {
            return DevelopTheme.accent.opacity(0.45)
        }
        return isHovering ? DevelopTheme.labelMuted.opacity(0.55) : DevelopTheme.surfaceSlate
    }

    private var cardBorderWidth: CGFloat {
        if isSelected { return 2 }
        if isCurrentWorkspace { return 1.25 }
        return 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            coverArea

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelPrimary)
                            .lineLimit(1)

                        Text(abbreviatedPath(project.path))
                            .font(.system(size: 11))
                            .foregroundColor(DevelopTheme.labelMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    Menu {
                        Button("打开相册") {
                            onOpen()
                        }
                        .disabled(project.isMissingDirectory)

                        Button("导入手机接力包到此相册…") {
                            onImportHandoff()
                        }
                        .disabled(project.isMissingDirectory)

                        Divider()

                        Button("在访达中显示") {
                            onRevealInFinder()
                        }
                        .disabled(project.isMissingDirectory)

                        Button("从最近列表移除", role: .destructive) {
                            onRemove()
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(DevelopTheme.labelSecondary)
                            .frame(width: 26, height: 26)
                            .background(DevelopTheme.surfaceSlate.opacity(0.6))
                            .cornerRadius(6)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                statsRow

                handoffStatusBox
            }
            .padding(14)
        }
        .background(
            ZStack {
                DevelopTheme.panelBackground
                if isSelected {
                    DevelopTheme.accent.opacity(0.08)
                }
            }
        )
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(cardBorderColor, lineWidth: cardBorderWidth)
        )
        .shadow(
            color: isSelected ? DevelopTheme.accent.opacity(0.22) : .clear,
            radius: isSelected ? 8 : 0,
            x: 0,
            y: 2
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !project.isMissingDirectory {
                onOpen()
            }
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var coverArea: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let coverImage {
                    Image(decorative: coverImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                DevelopTheme.surfaceSlate.opacity(0.85),
                                DevelopTheme.canvasBackground
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        VStack(spacing: 6) {
                            Image(systemName: project.isMissingDirectory ? "exclamationmark.triangle" : "photo.on.rectangle.angled")
                                .font(.system(size: 26, weight: .light))
                                .foregroundColor(project.isMissingDirectory ? .orange : DevelopTheme.labelMuted)
                            if project.totalMediaCount == 0 && !project.isMissingDirectory {
                                Text("空相册")
                                    .font(.system(size: 11))
                                    .foregroundColor(DevelopTheme.labelMuted)
                            }
                        }
                    }
                }
            }
            .frame(height: 158)
            .frame(maxWidth: .infinity)
            .clipped()

            HStack(spacing: 6) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(DevelopTheme.accent)
                        .background(Circle().fill(Color.black.opacity(0.55)).padding(1))
                }

                if isCurrentWorkspace {
                    Text("当前打开")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(DevelopTheme.accentForeground)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DevelopTheme.accent.opacity(0.92))
                        .clipShape(Capsule())
                }

                if project.isMissingDirectory {
                    Label("目录不存在", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.9))
                        .clipShape(Capsule())
                }

                Spacer()

                Text(relativeDateString(project.lastOpenedAt))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
            }
            .padding(10)
        }
    }

    private var statsRow: some View {
        HStack(spacing: 12) {
            statPill(icon: "photo", value: "\(project.photoCount)", label: "照片")
            statPill(icon: "film", value: "\(project.videoCount)", label: "视频")
            statPill(icon: "star.fill", value: "\(project.ratedCount)", label: "星标")
            statPill(icon: "slider.horizontal.3", value: "\(project.editedCount)", label: "已调色")
            Spacer(minLength: 0)
        }
    }

    private func statPill(icon: String, value: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundColor(DevelopTheme.labelMuted)
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(DevelopTheme.labelPrimary)
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(DevelopTheme.labelSecondary)
        }
    }

    @ViewBuilder
    private var handoffStatusBox: some View {
        if let handoff = project.lastMobileHandoff {
            let sourceIcon = handoff.sourcePlatform?.symbolName ?? "checkmark.circle.fill"
            let sourceTitle: String = {
                if let device = handoff.sourceDeviceName, !device.isEmpty {
                    return "同步自 \(device)"
                }
                if let platform = handoff.sourcePlatform {
                    return "已从 \(platform.displayName) 同步 · \(handoff.projectName)"
                }
                return "已导入手机接力 · \(handoff.projectName)"
            }()
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: sourceIcon)
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(red: 0.42, green: 0.88, blue: 0.56))
                    Text(sourceTitle)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(red: 0.72, green: 0.96, blue: 0.79))
                        .lineLimit(1)
                    if let platform = handoff.sourcePlatform {
                        Text(platform.displayName)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.72, green: 0.96, blue: 0.79))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(red: 0.34, green: 0.72, blue: 0.46).opacity(0.28), in: Capsule())
                    }
                    Spacer(minLength: 4)
                    Text(relativeDateString(handoff.importedAt))
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(red: 0.58, green: 0.85, blue: 0.66))
                }

                HStack(spacing: 8) {
                    Text("更新 照片 \(handoff.updatedPhotoCount)/\(handoff.matchedPhotoCount) · 视频 \(handoff.updatedVideoCount)/\(handoff.matchedVideoCount)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(DevelopTheme.labelPrimary.opacity(0.9))

                    if handoff.unmatchedCount > 0 {
                        Text("未匹配 \(handoff.unmatchedCount)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(.orange)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(red: 0.14, green: 0.28, blue: 0.19).opacity(0.65))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(red: 0.34, green: 0.72, blue: 0.46).opacity(0.4), lineWidth: 1)
            )
        } else {
            HStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                Text("尚未导入手机接力包")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                Spacer(minLength: 4)
                Button("导入…") {
                    onImportHandoff()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(DevelopTheme.accent)
                .buttonStyle(.plain)
                .disabled(project.isMissingDirectory)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(DevelopTheme.canvasBackground.opacity(0.7))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(DevelopTheme.surfaceSlate.opacity(0.8), lineWidth: 1)
            )
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private func relativeDateString(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

private struct NewProjectSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var projectName: String = ""
    @State private var parentDirectory: URL = NewProjectSheet.defaultParentDirectory()
    @State private var errorMessage: String?
    @FocusState private var isNameFieldFocused: Bool

    private static let todayDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private var todayDateString: String {
        Self.todayDateFormatter.string(from: Date())
    }

    private static func defaultParentDirectory() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        return pictures ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private var sanitizedName: String {
        projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var targetPreviewPath: String {
        let folder = sanitizedName.isEmpty ? "新相册" : sanitizedName
        return parentDirectory.appendingPathComponent(folder, isDirectory: true).path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("新建 Veyo 相册")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(DevelopTheme.labelPrimary)
                Text("将创建独立的相册数据目录，用于零拷贝保存图库索引、缩略图缓存、调色参数与手机接力记录。")
                    .font(.system(size: 12))
                    .foregroundColor(DevelopTheme.labelSecondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("相册名称")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)
                TextField("例如：塔斯马尼亚公路行 2026", text: $projectName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFieldFocused)

                HStack(spacing: 6) {
                    Button {
                        insertTodayDateAtCursor()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(DevelopTheme.accent)
                            Text("今日日期")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(DevelopTheme.labelPrimary)
                            Text(todayDateString)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(DevelopTheme.labelSecondary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(DevelopTheme.surfaceSlate.opacity(0.65))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(DevelopTheme.accent.opacity(0.35), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("在当前光标位置插入今日日期（\(todayDateString)）")

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("存放位置")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(DevelopTheme.labelSecondary)
                HStack(spacing: 8) {
                    Text(parentDirectory.path)
                        .font(.system(size: 12))
                        .foregroundColor(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(DevelopTheme.canvasBackground)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(DevelopTheme.surfaceSlate, lineWidth: 1)
                        )

                    Button("选择位置…") {
                        chooseParentDirectory()
                    }
                    .buttonStyle(.bordered)
                }

                Text("将创建：\(targetPreviewPath)")
                    .font(.system(size: 11))
                    .foregroundColor(DevelopTheme.labelMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundColor(.red)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("创建并打开") {
                    createProject()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(sanitizedName.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(DevelopTheme.panelBackground)
        .onAppear {
            if let currentParent = appState.workspaceDirectory?.deletingLastPathComponent() {
                parentDirectory = currentParent
            }
            isNameFieldFocused = true
        }
    }

    private func insertTodayDateAtCursor() {
        let dateText = todayDateString
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
           editor.string == projectName {
            let range = editor.selectedRange()
            editor.insertText(dateText, replacementRange: range)
            projectName = editor.string
            return
        }
        projectName += dateText
        isNameFieldFocused = true
    }

    private func chooseParentDirectory() {
        let panel = NSOpenPanel()
        panel.title = "选择新相册存放位置"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = parentDirectory
        if panel.runModal() == .OK, let url = panel.url {
            parentDirectory = url
        }
    }

    private func createProject() {
        guard !sanitizedName.isEmpty else { return }
        if appState.createNewProject(name: sanitizedName, parentDirectory: parentDirectory) {
            dismiss()
        } else {
            errorMessage = "创建相册目录失败，请检查名称或磁盘权限。"
        }
    }
}
