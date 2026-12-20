import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

private struct TransitionBinItem: Identifiable {
    let entry: CloudEffectCatalogEntry
    let source: TimelineTransitionSource

    var id: String {
        "\(source.rawValue):\(entry.id)"
    }

    var dragPayload: String {
        if source == .cloud && BuiltInTransitionsLibrary.isBuiltIn(entry.id) {
            return "veyo-transition:cloud:\(entry.id)"
        }
        return "veyo-transition:\(entry.id)"
    }
}

/// Transitions resource bin shown inside the left sidebar when `Edit` -> `转场` tab is active.
/// Merges the 8 built-in Veyo transitions with Google Drive cloud transitions from `CloudEffectsCacheManager`.
struct VideoTransitionsBinView: View {
    private enum Layout {
        static let headerHeight: CGFloat = 34
        static let padding: CGFloat = 10
        static let cardSpacing: CGFloat = 8
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var cloudEffects: CloudEffectsCacheManager
    let onOpenCloudVault: () -> Void

    @State private var selectedCategory: String = "全部"
    @State private var searchText: String = ""

    private func adaptiveColumnCount(for width: CGFloat) -> Int {
        if width >= 500 {
            return 4
        } else if width >= 360 {
            return 3
        } else {
            return 2
        }
    }

    private var allItems: [TransitionBinItem] {
        let builtInItems = BuiltInTransitionsLibrary.entries.map {
            TransitionBinItem(entry: $0, source: .builtIn)
        }
        let cloudTransitions = cloudEffects.catalog.items
            .filter { $0.kind == .transition }
            .map { TransitionBinItem(entry: $0, source: .cloud) }

        if selectedCategory == "云端" {
            return cloudTransitions
        }

        var combined = builtInItems
        let builtInIDs = Set(builtInItems.map(\.entry.id))
        for item in cloudTransitions where !builtInIDs.contains(item.entry.id) {
            combined.append(item)
        }
        return combined
    }

    private var filteredItems: [TransitionBinItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allItems.filter { item in
            if selectedCategory != "全部" && selectedCategory != "云端" {
                if item.entry.category != selectedCategory {
                    return false
                }
            }
            if query.isEmpty { return true }
            return item.entry.name.lowercased().contains(query)
                || item.entry.category.lowercased().contains(query)
                || item.entry.id.lowercased().contains(query)
                || item.entry.summary.lowercased().contains(query)
        }
    }

    private var cloudTransitionCount: Int {
        cloudEffects.catalog.items.filter { $0.kind == .transition }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)
            searchAndFilterBar
            Divider().background(DevelopTheme.divider)

            if filteredItems.isEmpty {
                emptyState
            } else {
                GeometryReader { proxy in
                    let columnCount = adaptiveColumnCount(for: proxy.size.width)
                    let columns = Array(
                        repeating: GridItem(.flexible(), spacing: Layout.cardSpacing),
                        count: columnCount
                    )
                    ScrollView(.vertical) {
                        LazyVGrid(columns: columns, spacing: Layout.cardSpacing) {
                            ForEach(filteredItems) { item in
                                TransitionBinCard(
                                    item: item,
                                    installState: item.source == .cloud
                                        ? cloudEffects.installState(for: item.entry)
                                        : .installed(version: item.entry.version),
                                    onDownloadOrUpdate: {
                                        Task { await cloudEffects.downloadOrUpdate(item.entry) }
                                    },
                                    onDragStarted: {
                                        workspace.draggingTransitionEntry = item.entry
                                    },
                                    onApplyToActiveSeam: {
                                        applyToActiveSeam(item)
                                    }
                                )
                            }
                        }
                        .padding(Layout.padding)
                    }
                }
            }

            Divider().background(DevelopTheme.divider)
            footerBar
        }
        .background(DevelopTheme.panelBackground)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("转场")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)

            Text("\(filteredItems.count)")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)

            Spacer(minLength: 4)

            Button {
                onOpenCloudVault()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 10, weight: .semibold))
                    Text("管理云端库…")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(DevelopTheme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(DevelopTheme.accent.opacity(0.12))
                .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .help("打开 Google Drive 云端特效与转场库")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.headerHeight)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private var searchAndFilterBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
                TextField("搜索转场…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(BuiltInTransitionsLibrary.filterCategories, id: \.self) { category in
                        let isSelected = selectedCategory == category
                        let labelText = (category == "云端" && cloudTransitionCount > 0)
                            ? "云端 (\(cloudTransitionCount))"
                            : category
                        Button {
                            selectedCategory = category
                        } label: {
                            Text(labelText)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(isSelected ? DevelopTheme.accent : Color(white: 0.17))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, Layout.padding)
        .padding(.vertical, 7)
        .background(Color(white: 0.145))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: selectedCategory == "云端" ? "icloud.slash" : "sparkles")
                .font(.system(size: 24))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text(selectedCategory == "云端" ? "暂未同步云端转场" : "未找到匹配转场")
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
            if selectedCategory == "云端" {
                Button("打开云端特效库…") {
                    onOpenCloudVault()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else if !searchText.isEmpty {
                Button("清除搜索") {
                    searchText = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("拖至 V1 片段接缝，或双击套用")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: 24)
        .background(Color(white: 0.12))
    }

    private func applyToActiveSeam(_ item: TransitionBinItem) {
        let clips = workspace.timeline.v1Clips
        guard clips.count >= 2 else {
            workspace.onStatusToast?("时间线至少需要 2 段相邻视频才能添加转场")
            return
        }
        if let activeID = workspace.activeTimelineClip?.id,
           let idx = clips.firstIndex(where: { $0.id == activeID }),
           idx + 1 < clips.count {
            workspace.applyTransition(effectID: item.entry.id, toClipID: activeID, preferredSource: item.source)
        } else {
            workspace.applyTransition(effectID: item.entry.id, toClipID: clips[clips.count - 2].id, preferredSource: item.source)
        }
    }
}

private struct TransitionBinCard: View {
    let item: TransitionBinItem
    let installState: CloudEffectInstallState
    let onDownloadOrUpdate: () -> Void
    let onDragStarted: () -> Void
    let onApplyToActiveSeam: () -> Void

    @State private var isHovering = false
    @State private var previewTriggerToken: Int = 0

    private var isCloudUndownloaded: Bool {
        if item.source == .cloud {
            if case .notDownloaded = installState { return true }
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                TransitionPreviewThumbnailView(
                    effectID: item.entry.id,
                    parameters: BuiltInTransitionsLibrary.defaultParameters(for: item.entry),
                    symbolName: BuiltInTransitionsLibrary.symbolName(for: item.entry.id),
                    isCloudUndownloaded: isCloudUndownloaded,
                    cornerRadius: 4,
                    triggerPlayToken: previewTriggerToken
                )
                .frame(height: 68)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border.opacity(0.65), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )

                statusBadge
                    .padding(4)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.entry.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(String(format: "%.2fs", item.entry.defaultDurationSec))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Spacer()
                    Text(item.entry.category)
                        .font(.system(size: 8.5))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .lineLimit(1)
                }
            }
        }
        .padding(5)
        .background(Color(white: isHovering ? 0.19 : 0.16))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(isHovering ? DevelopTheme.accent.opacity(0.7) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(5)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .help(item.entry.summary)
        .onTapGesture(count: 2) {
            if isCloudUndownloaded {
                onDownloadOrUpdate()
            } else {
                onApplyToActiveSeam()
            }
        }
        .onTapGesture(count: 1) {
            if isCloudUndownloaded {
                onDownloadOrUpdate()
            } else {
                previewTriggerToken &+= 1
            }
        }
        .draggable(item.dragPayload) {
            HStack(spacing: 6) {
                Image(systemName: BuiltInTransitionsLibrary.symbolName(for: item.entry.id))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text(item.entry.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                Text(String(format: "%.2fs", item.entry.defaultDurationSec))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color(white: 0.14).opacity(0.95))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(DevelopTheme.accent, lineWidth: 1)
            )
            .cornerRadius(5)
            .onAppear {
                onDragStarted()
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if item.source == .builtIn {
            Text("内置")
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.45))
                .cornerRadius(3)
        } else {
            switch installState {
            case .notDownloaded:
                Button {
                    onDownloadOrUpdate()
                } label: {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(DevelopTheme.accent.opacity(0.85))
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("下载并缓存此云端转场")

            case .downloading(let progress):
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(DevelopTheme.accent.opacity(0.85))
                    .cornerRadius(3)

            case .updateAvailable:
                Button {
                    onDownloadOrUpdate()
                } label: {
                    Text("↑ 更新")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange)
                        .cornerRadius(3)
                }
                .buttonStyle(.plain)
                .help("点击更新至最新版本")

            case .installed:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.accent)
                    .background(Circle().fill(Color.black.opacity(0.55)))

            case .incompatibleEngine(let required):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.orange)
                    .help("需要引擎 v\(required)")
            }
        }
    }
}
