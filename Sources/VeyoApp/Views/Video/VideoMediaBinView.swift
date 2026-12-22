import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Left-side Media Bin in Video Develop `Edit` mode.
/// Synchronized with Video Library sort/filter state with narrow-sidebar compact controls.
struct VideoMediaBinView: View {
    private enum Layout {
        static let headerHeight: CGFloat = 34
        static let filterBarHeight: CGFloat = 30
        static let batchBarHeight: CGFloat = 30
        static let footerHeight: CGFloat = 28
        static let cardSpacing: CGFloat = 8
        static let padding: CGFloat = 10
        static let minCardWidth: Double = 100
        static let maxCardWidth: Double = 320
        static let zoomStep: Double = 30
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var cloudEffects: CloudEffectsCacheManager
    let onOpenCloudVault: () -> Void

    @AppStorage("veyo.edit.mediaBinCardMinWidth") private var cardMinWidth: Double = 180

    var body: some View {
        VStack(spacing: 0) {
            binTabBar
            Divider().background(DevelopTheme.divider)

            switch workspace.editBinTab {
            case .media:
                mediaBinBody
            case .transitions:
                VideoTransitionsBinView(
                    workspace: workspace,
                    cloudEffects: cloudEffects,
                    onOpenCloudVault: onOpenCloudVault
                )
            case .text:
                VideoTextLibraryView { preset in
                    workspace.addTextPreset(preset)
                }
            case .templates:
                VideoSmartTemplatesBinView(workspace: workspace)
            }
        }
        .background(DevelopTheme.panelBackground)
        .onChange(of: workspace.displayedVideos.map(\.id)) { _, _ in
            workspace.pruneMediaBinSelectionToDisplayed()
        }
    }

    private var binTabBar: some View {
        HStack(spacing: 2) {
            ForEach(VideoDevelopEditBinTab.allCases) { tab in
                let isSelected = workspace.editBinTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        workspace.editBinTab = tab
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tabIconName(for: tab))
                            .font(.system(size: 10, weight: .semibold))
                        Text(tab.displayName)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                    }
                    .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(isSelected ? DevelopTheme.accent : Color.clear)
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color(white: 0.13))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(6)
        .padding(.horizontal, Layout.padding)
        .padding(.vertical, 6)
        .background(Color(white: 0.115))
    }

    private func tabIconName(for tab: VideoDevelopEditBinTab) -> String {
        switch tab {
        case .media: "film.stack"
        case .transitions: "sparkles"
        case .text: "character.textbox"
        case .templates: "wand.and.stars"
        }
    }

    @ViewBuilder
    private var mediaBinBody: some View {
        headerBar
        Divider().background(DevelopTheme.divider)

        if !workspace.videos.isEmpty {
            compactFilterBar
            Divider().background(DevelopTheme.divider)
        }

        if workspace.videos.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "film.stack")
                    .font(.system(size: 24))
                    .foregroundStyle(DevelopTheme.labelMuted)
                Text("No Media Imported")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Button("Import…") {
                    workspace.requestImport()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { proxy in
                let spacing = Layout.cardSpacing
                let availableWidth = max(1, proxy.size.width - Layout.padding * 2)
                let clampedMinWidth = CGFloat(min(max(cardMinWidth, Layout.minCardWidth), Layout.maxCardWidth))
                let rawColumns = Int(floor((availableWidth + spacing) / (clampedMinWidth + spacing)))
                let columnCount = max(1, min(rawColumns, 4))
                let actualCardWidth = (availableWidth - spacing * CGFloat(columnCount - 1)) / CGFloat(columnCount)
                let gridColumns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)
                let selectedIDs = workspace.mediaBinSelectedVideoIDs
                let isMultiSelectActive = selectedIDs.count > 1
                let multiSelectPayload = "veyo-clips:" + selectedIDs.map(\.uuidString).joined(separator: ",")

                VStack(spacing: 0) {
                    if workspace.displayedVideos.isEmpty {
                        MediaEmptyStateView(
                            systemImage: "line.3.horizontal.decrease.circle",
                            title: "No matching items",
                            subtitle: "",
                            actionTitle: "Reset Filters",
                            actionSystemImage: nil,
                            isProminent: false,
                            action: {
                                workspace.resetVideoFilters()
                            }
                        )
                    } else {
                        ScrollView(.vertical) {
                            LazyVGrid(columns: gridColumns, spacing: spacing) {
                                ForEach(workspace.displayedVideos) { clip in
                                    let orderIndex = isMultiSelectActive
                                        ? selectedIDs.firstIndex(of: clip.id).map { $0 + 1 }
                                        : nil
                                    let isSelected = selectedIDs.contains(clip.id)
                                        || (selectedIDs.isEmpty && workspace.activeVideoID == clip.id)
                                    let dragPayload = (isMultiSelectActive && selectedIDs.contains(clip.id))
                                        ? multiSelectPayload
                                        : clip.id.uuidString

                                    MediaBinClipCard(
                                        clip: clip,
                                        hoverScrubService: workspace.hoverScrubService,
                                        cardWidth: actualCardWidth,
                                        isSelected: isSelected,
                                        selectionOrderNumber: orderIndex,
                                        isOnTimeline: workspace.timeline.v1Clips.contains(where: { $0.sourceVideoID == clip.id }),
                                        dragPayload: dragPayload,
                                        onSelect: { cmd, shift in
                                            workspace.selectMediaBinVideo(clip, commandDown: cmd, shiftDown: shift)
                                        },
                                        onAppendToTimeline: {
                                            workspace.appendVideoToTimeline(clip)
                                        }
                                    )
                                }
                            }
                            .padding(Layout.padding)
                        }
                    }

                    if isMultiSelectActive {
                        Divider().background(DevelopTheme.divider)
                        multiSelectBatchBar(count: selectedIDs.count)
                    }

                    Divider().background(DevelopTheme.divider)
                    mediaBinFooterBar(columnCount: columnCount)
                }
            }
        }
    }

    private func multiSelectBatchBar(count: Int) -> some View {
        HStack(spacing: 6) {
            Text("已选 \(count) 项")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(DevelopTheme.labelPrimary)
                .lineLimit(1)
                .fixedSize()

            Spacer(minLength: 4)

            Button {
                workspace.appendSelectedMediaBinVideosToTimeline()
            } label: {
                Text("全部加入 V1")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DevelopTheme.accent)
                    .cornerRadius(4)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("按勾选顺序将已选素材全部追加到 V1 时间轴")

            Button {
                workspace.clearMediaBinMultiSelection()
            } label: {
                Text("取消选择")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("取消多选 (Esc)")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.batchBarHeight)
        .background(DevelopTheme.accent.opacity(0.12))
    }

    private func mediaBinFooterBar(columnCount: Int) -> some View {
        HStack(spacing: 6) {
            Text("\(columnCount)列")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)
                .fixedSize()

            Spacer(minLength: 6)

            Button {
                cardMinWidth = max(Layout.minCardWidth, cardMinWidth - Layout.zoomStep)
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .buttonStyle(.plain)
            .help("缩小缩略图")

            Slider(value: $cardMinWidth, in: Layout.minCardWidth...Layout.maxCardWidth)
                .controlSize(.mini)
                .frame(minWidth: 64, maxWidth: 112)
                .help("缩放缩略图网格")

            Button {
                cardMinWidth = min(Layout.maxCardWidth, cardMinWidth + Layout.zoomStep)
            } label: {
                Image(systemName: "square.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .buttonStyle(.plain)
            .help("放大缩略图")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.footerHeight)
        .background(Color(white: 0.12))
    }

    private var headerBar: some View {
        let shown = workspace.displayedVideos.count
        let total = workspace.videos.count
        let countText = shown == total ? "\(total)" : "\(shown)/\(total)"

        return HStack(spacing: 6) {
            Text("Media Bin")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)
                .lineLimit(1)

            Text(countText)
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelMuted)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(3)
                .fixedSize()

            Spacer(minLength: 4)

            Menu {
                ForEach(PhotoSortOption.allCases) { option in
                    Button {
                        workspace.selectVideoSortOption(option)
                    } label: {
                        if workspace.videoSortOption == option {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(workspace.videoSortOption.displayName)
                        .font(.system(size: 10.5, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                }
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(DevelopTheme.fieldBackground)
                .cornerRadius(4)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Sort Clips (\(workspace.videoSortOption.displayName))")

            CompactToolbarToggleButton(helpText: workspace.videoSortDirection.displayName) {
                workspace.toggleVideoSortDirection()
            } label: {
                Image(systemName: workspace.videoSortDirection.symbolName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }

            Button {
                workspace.requestImport()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .buttonStyle(.plain)
            .help("Import Video Clips")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.headerHeight)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    private var compactFilterBar: some View {
        HStack(spacing: 6) {
            LibrarySegmentedControl(
                options: MediaAvailabilityFilter.allCases,
                selection: workspace.availabilityFilter,
                title: \.compactName,
                horizontalPadding: 6,
                verticalPadding: 2,
                fontSize: 10
            ) {
                workspace.availabilityFilter = $0
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    workspace.toggleRatingComparisonMode()
                } label: {
                    Label(
                        "Match: \(workspace.ratingComparisonMode.symbol) (\(workspace.ratingComparisonMode == .atLeast ? "At least" : "Exactly"))",
                        systemImage: "arrow.left.arrow.right"
                    )
                }

                Divider()

                Button {
                    workspace.minimumRating = 0
                } label: {
                    if workspace.minimumRating == 0 {
                        Label("Any Rating", systemImage: "checkmark")
                    } else {
                        Text("Any Rating")
                    }
                }

                ForEach(1...5, id: \.self) { stars in
                    Button {
                        workspace.minimumRating = stars
                    } label: {
                        let labelText = "\(workspace.ratingComparisonMode.symbol) \(String(repeating: "★", count: stars))"
                        if workspace.minimumRating == stars {
                            Label(labelText, systemImage: "checkmark")
                        } else {
                            Text(labelText)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: workspace.minimumRating > 0 ? "star.fill" : "star")
                        .font(.system(size: 9.5))
                        .foregroundStyle(workspace.minimumRating > 0 ? Color.yellow : DevelopTheme.labelSecondary)
                    Text(workspace.minimumRating > 0
                         ? "\(workspace.ratingComparisonMode.symbol)\(workspace.minimumRating)"
                         : "All")
                        .font(.system(size: 10, weight: workspace.minimumRating > 0 ? .semibold : .regular))
                        .foregroundStyle(workspace.minimumRating > 0 ? .white : DevelopTheme.labelSecondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(white: 0.18))
                .cornerRadius(4)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Filter by Rating (\(workspace.ratingComparisonMode.tooltip))")
        }
        .padding(.horizontal, Layout.padding)
        .frame(height: Layout.filterBarHeight)
        .background(Color(white: 0.145))
    }
}

private struct MediaBinClipCard: View {
    private enum Layout {
        static let aspectRatio: CGFloat = 16.0 / 9.0
        static let scrubBucketCount: Int = 16
        static let cornerRadius: CGFloat = 5
    }

    private enum CardDensity {
        case large
        case medium
        case compact
    }

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .none
        fmt.timeStyle = .short
        return fmt
    }()

    @ObservedObject var clip: VideoItem
    let hoverScrubService: VideoHoverScrubService
    let cardWidth: CGFloat
    let isSelected: Bool
    let selectionOrderNumber: Int?
    let isOnTimeline: Bool
    let dragPayload: String
    let onSelect: (_ commandDown: Bool, _ shiftDown: Bool) -> Void
    let onAppendToTimeline: () -> Void

    @State private var isHovering = false
    @State private var isCardHovering = false
    @State private var hoverFraction: Double = 0
    @State private var scrubImage: CGImage?
    @State private var scrubTask: Task<Void, Never>?
    @State private var lastRequestedBucket: Int = -1

    private var density: CardDensity {
        if cardWidth >= 210 {
            return .large
        } else if cardWidth >= 135 {
            return .medium
        } else {
            return .compact
        }
    }

    private var cardPadding: CGFloat {
        switch density {
        case .large: 6
        case .medium: 5
        case .compact: 4
        }
    }

    private var cardTooltipText: String {
        var parts: [String] = [clip.filename]
        if let meta = clip.metadata {
            parts.append(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
            parts.append(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
        }
        parts.append(Self.timeFormatter.string(from: clip.metadata?.captureDate ?? clip.importedAt))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: density == .compact ? 3 : 5) {
            ZStack {
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let displayImage = (isHovering ? scrubImage : nil) ?? clip.thumbnail
                    ZStack {
                        Color.black
                        if let displayImage {
                            Image(decorative: displayImage, scale: 1.0, orientation: .up)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        } else {
                            Image(systemName: "film")
                                .font(.system(size: density == .compact ? 14 : 18))
                                .foregroundStyle(DevelopTheme.labelMuted)
                        }

                        if isHovering {
                            Rectangle()
                                .fill(Color.orange)
                                .frame(width: 1.5, height: geo.size.height)
                                .position(x: CGFloat(hoverFraction) * width, y: geo.size.height * 0.5)
                                .allowsHitTesting(false)
                        }
                    }
                    .onContinuousHover { phase in
                        handleHover(phase, width: width)
                    }
                }
                .aspectRatio(Layout.aspectRatio, contentMode: .fit)
                .clipped()

                // Top overlays: selection order badge (left) and floating + button (right, medium/compact hover)
                VStack {
                    HStack(alignment: .top, spacing: 4) {
                        if let orderNumber = selectionOrderNumber {
                            Text("\(orderNumber)")
                                .font(.system(size: density == .compact ? 9 : 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, orderNumber >= 10 ? 4 : 0)
                                .frame(minWidth: density == .compact ? 15 : 17, minHeight: density == .compact ? 15 : 17)
                                .background(DevelopTheme.accent)
                                .clipShape(Capsule())
                                .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                                .allowsHitTesting(false)
                        }

                        Spacer(minLength: 4)

                        if density != .large && isCardHovering {
                            Button {
                                onAppendToTimeline()
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: density == .compact ? 9 : 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: density == .compact ? 18 : 20, height: density == .compact ? 18 : 20)
                                    .background(Color.black.opacity(0.75))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                                    )
                                    .cornerRadius(4)
                            }
                            .buttonStyle(.plain)
                            .help("Append to V1 Timeline")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(density == .compact ? 3 : 4)

                // Bottom overlays: duration, Log badge, on-timeline checkmark
                VStack {
                    Spacer(minLength: 0)
                    HStack(spacing: density == .compact ? 2 : 4) {
                        if let meta = clip.metadata {
                            Text(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
                                .font(.system(size: density == .compact ? 8.5 : 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, density == .compact ? 3 : 4)
                                .padding(.vertical, density == .compact ? 1 : 1.5)
                                .background(Color.black.opacity(0.75))
                                .cornerRadius(3)
                        }

                        if let logBadge = clip.grade.inputSpace.logBadgeText ?? clip.metadata?.logProfileHint.badgeText {
                            Text(logBadge)
                                .font(.system(size: density == .compact ? 7.5 : 8.5, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, density == .compact ? 3 : 4)
                                .padding(.vertical, density == .compact ? 1 : 1.5)
                                .background(Color.orange)
                                .cornerRadius(3)
                        }

                        Spacer(minLength: 0)

                        if isOnTimeline {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: density == .compact ? 10 : 11))
                                .foregroundStyle(DevelopTheme.accent)
                                .background(Circle().fill(Color.black.opacity(0.6)))
                        }
                    }
                }
                .padding(density == .compact ? 3 : 4)
                .allowsHitTesting(false)
            }
            .cornerRadius(4)

            cardMetadataRow
        }
        .padding(cardPadding)
        .background(Color(white: 0.16))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 1.5 : 1)
        )
        .cornerRadius(Layout.cornerRadius)
        .contentShape(Rectangle())
        .help(cardTooltipText)
        .onHover { hovering in
            isCardHovering = hovering
        }
        .onTapGesture(count: 2) {
            onAppendToTimeline()
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            onSelect(flags.contains(.command), flags.contains(.shift))
        }
        .onDrag {
            NSItemProvider(object: dragPayload as NSString)
        }
        .onDisappear {
            stopHoverScrub()
        }
    }

    @ViewBuilder
    private var cardMetadataRow: some View {
        switch density {
        case .large:
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(clip.filename)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 4) {
                        Text(Self.timeFormatter.string(from: clip.metadata?.captureDate ?? clip.importedAt))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)
                        if let meta = clip.metadata {
                            Text("·")
                                .foregroundStyle(DevelopTheme.labelMuted)
                            Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    onAppendToTimeline()
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .font(.system(size: 12))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .buttonStyle(.plain)
                .help("Append to V1 Timeline")
            }

        case .medium:
            VStack(alignment: .leading, spacing: 2) {
                Text(clip.filename)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let meta = clip.metadata {
                    Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .lineLimit(1)
                }
            }

        case .compact:
            Text(clip.filename)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(DevelopTheme.labelPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func handleHover(_ phase: HoverPhase, width: CGFloat) {
        switch phase {
        case .active(let location):
            let fraction = min(max(Double(location.x / width), 0), 1)
            isHovering = true
            hoverFraction = fraction
            guard !clip.isMissing,
                  let duration = clip.metadata?.durationSeconds,
                  duration.isFinite, duration > 0 else { return }
            let bucket = min(Layout.scrubBucketCount - 1, max(0, Int(fraction * Double(Layout.scrubBucketCount))))
            guard bucket != lastRequestedBucket else { return }
            lastRequestedBucket = bucket
            scrubTask?.cancel()
            let clipID = clip.id
            let clipURL = clip.url
            scrubTask = Task {
                let frame = await hoverScrubService.scrubFrame(
                    for: clipID,
                    url: clipURL,
                    durationSeconds: duration,
                    normalizedPosition: fraction
                )
                guard !Task.isCancelled else { return }
                if let frame {
                    self.scrubImage = frame
                }
            }
        case .ended:
            stopHoverScrub()
        }
    }

    private func stopHoverScrub() {
        isHovering = false
        lastRequestedBucket = -1
        scrubTask?.cancel()
        scrubTask = nil
        scrubImage = nil
        let clipID = clip.id
        Task {
            await hoverScrubService.cancelScrub(for: clipID)
        }
    }
}
