import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

/// Video Library grid with unified sort & filter bar, search & technical filter pills (C-Log3 / 10-bit),
/// codec/FPS/duration/C-Log3 metadata badges, and smooth single-flight Hover Scrub preview.
/// Reuses `LibraryFilterBar`, `MediaStarRatingRow`, and `MediaEmptyStateView`.
struct VideoLibraryView: View {
    private enum Layout {
        static let secondaryBarHorizontalPadding: CGFloat = 14
        static let secondaryBarVerticalPadding: CGFloat = 6
        static let searchFieldWidth: CGFloat = 210
        static let gridSpacing: CGFloat = 12
        static let gridPadding: CGFloat = 16
        static let gridMaxOffset: Double = 60
    }

    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        VStack(spacing: 0) {
            LibraryFilterBar(
                sortOption: workspace.videoSortOption,
                sortDirection: workspace.videoSortDirection,
                onSelectSortOption: { workspace.selectVideoSortOption($0) },
                onToggleSortDirection: { workspace.toggleVideoSortDirection() },
                minimumRating: $workspace.minimumRating,
                ratingComparisonMode: $workspace.ratingComparisonMode,
                availabilityFilter: $workspace.availabilityFilter,
                thumbnailSize: $workspace.thumbnailSize,
                totalCount: workspace.videos.count,
                filteredCount: workspace.displayedVideos.count,
                selectedCount: workspace.selectedVideoIDs.count,
                missingCount: workspace.missingVideoCount,
                isRelinking: workspace.isRelinkingMissingMedia,
                itemNounPlural: "Clips",
                sizeIconSystemName: "film",
                onDeleteSelected: { workspace.requestDeleteSelectedVideos() },
                onRelinkMissing: { workspace.requestBatchRelink() }
            )

            if !workspace.videos.isEmpty {
                Divider().background(Color(white: 0.1))
                secondarySearchAndTechFilterBar
            }

            Divider().background(Color(white: 0.1))

            if workspace.videos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "film.stack",
                    title: "No Video Clips Imported",
                    subtitle: "Import MP4, MOV, or Canon EOS R6 V 10-bit 4:2:2 Canon Log 3 clips to begin.",
                    actionTitle: "Import Clips or Folder…",
                    actionSystemImage: "folder.badge.plus",
                    isProminent: true,
                    action: { workspace.requestImport() }
                )
            } else if workspace.displayedVideos.isEmpty {
                MediaEmptyStateView(
                    systemImage: "line.3.horizontal.decrease.circle",
                    title: "No matching items",
                    subtitle: "Adjust availability, rating, search text, or C-Log3 / 10-bit filters.",
                    actionTitle: "Reset Filters",
                    actionSystemImage: nil,
                    isProminent: false,
                    action: {
                        workspace.resetVideoFilters()
                    }
                )
            } else {
                gridContent
            }
        }
        .background(DevelopTheme.canvasBackground)
    }

    private var secondarySearchAndTechFilterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
                TextField("Search clips, camera, codec…", text: $workspace.searchText)
                    .textFieldStyle(.plain)
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                if !workspace.searchText.isEmpty {
                    Button {
                        workspace.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: Layout.searchFieldWidth)
            .background(DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(4)

            filterPill(
                title: "Log",
                isActive: workspace.filterOnlyCLog3,
                activeColor: .orange
            ) {
                workspace.filterOnlyCLog3.toggle()
            }

            filterPill(
                title: "10-bit+",
                isActive: workspace.filterOnly10Bit,
                activeColor: DevelopTheme.accent
            ) {
                workspace.filterOnly10Bit.toggle()
            }

            Spacer()

            Text("\(workspace.displayedVideos.count) clip\(workspace.displayedVideos.count == 1 ? "" : "s")")
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
        }
        .padding(.horizontal, Layout.secondaryBarHorizontalPadding)
        .padding(.vertical, Layout.secondaryBarVerticalPadding)
        .background(DevelopTheme.panelBackground)
    }

    private func filterPill(
        title: String,
        isActive: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.black : DevelopTheme.labelSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(isActive ? activeColor : Color(white: 0.20))
                .cornerRadius(4)
        }
        .buttonStyle(.plain)
    }

    private var gridContent: some View {
        let cellSize = workspace.thumbnailSize
        let spacing: CGFloat = cellSize < 120 ? 8 : Layout.gridSpacing
        let columns = [GridItem(.adaptive(minimum: cellSize, maximum: cellSize + Layout.gridMaxOffset), spacing: spacing)]
        let displayed = workspace.displayedVideos

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: spacing) {
                    ForEach(displayed) { clip in
                        VideoLibraryCard(
                            clip: clip,
                            cellSize: cellSize,
                            hoverScrubService: workspace.hoverScrubService,
                            isSelected: workspace.selectedVideoIDs.contains(clip.id),
                            isActive: workspace.activeVideoID == clip.id,
                            onSelect: { cmd, shift in
                                workspace.selectVideo(clip, commandDown: cmd, shiftDown: shift)
                            },
                            onDoubleClick: {
                                workspace.openInDevelop(clip)
                            },
                            onSetRating: { rating in
                                workspace.setRating(rating, for: clip)
                            },
                            hasCopiedGrade: workspace.copiedGrade != nil,
                            onCopyGrade: {
                                workspace.copyGrade(from: clip)
                            },
                            onPasteGrade: { targets in
                                workspace.pasteGrade(to: targets)
                            },
                            contextTargets: {
                                workspace.contextTargets(for: clip)
                            },
                            onRemoveFromLibrary: { targets in
                                workspace.removeVideosFromLibrary(targets)
                            },
                            onRequestMoveToTrash: { targets in
                                workspace.requestDeleteVideos(targets)
                            },
                            onLocateOriginal: { target in
                                workspace.relocateMissingVideo(target)
                            }
                        )
                        .id(clip.id)
                    }
                }
                .padding(cellSize < 120 ? 12 : Layout.gridPadding)
            }
            .overlay(
                LibraryPinchZoomMonitor(
                    thumbnailSize: $workspace.thumbnailSize,
                    isEnabled: true
                )
            )
            .onChange(of: workspace.videoSortOption) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
            .onChange(of: workspace.videoSortDirection) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
            .onChange(of: workspace.ratingComparisonMode) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
            .onChange(of: workspace.minimumRating) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
            .onChange(of: workspace.availabilityFilter) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
            .onChange(of: workspace.activeVideoID) { _, _ in
                scrollActiveClipIntoView(proxy: proxy, in: workspace.displayedVideos)
            }
        }
    }

    private func scrollActiveClipIntoView(proxy: ScrollViewProxy, in displayed: [VideoItem]) {
        guard let activeID = workspace.activeVideoID,
              displayed.contains(where: { $0.id == activeID }) else {
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(activeID, anchor: .center)
        }
    }
}

private struct VideoLibraryCard: View {
    private enum Layout {
        static let aspectRatio: CGFloat = 16.0 / 9.0
        static let scrubBucketCount: Int = 16
        static let cardCornerRadius: CGFloat = 6
        static let badgeCornerRadius: CGFloat = 3
        static let scrubHairlineWidth: CGFloat = 1.5
        static let scrubProgressHeight: CGFloat = 2.5
    }

    @ObservedObject var clip: VideoItem
    let cellSize: Double
    let hoverScrubService: VideoHoverScrubService
    let isSelected: Bool

    private var isCompact: Bool { cellSize < 135 }
    private var isUltraCompact: Bool { cellSize < 105 }
    let isActive: Bool
    let onSelect: (Bool, Bool) -> Void
    let onDoubleClick: () -> Void
    let onSetRating: (Int) -> Void
    let hasCopiedGrade: Bool
    let onCopyGrade: () -> Void
    let onPasteGrade: ([VideoItem]) -> Void
    let contextTargets: () -> [VideoItem]
    let onRemoveFromLibrary: ([VideoItem]) -> Void
    let onRequestMoveToTrash: ([VideoItem]) -> Void
    let onLocateOriginal: (VideoItem) -> Void

    @State private var isHovering = false
    @State private var hoverFraction: Double = 0
    @State private var scrubImage: CGImage?
    @State private var scrubTask: Task<Void, Never>?
    @State private var lastRequestedBucket: Int = -1

    var body: some View {
        VStack(spacing: 0) {
            thumbnailArea
                .aspectRatio(Layout.aspectRatio, contentMode: .fit)
                .clipped()

            footerArea
        }
        .cornerRadius(Layout.cardCornerRadius)
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cardCornerRadius)
                .stroke(
                    isActive ? DevelopTheme.accent : (isSelected ? DevelopTheme.labelSecondary.opacity(0.65) : DevelopTheme.surfaceSlate),
                    lineWidth: isActive ? 2.5 : (isSelected ? 1.5 : 1)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            onSelect(flags.contains(.command), flags.contains(.shift))
        }
        .onDisappear {
            stopHoverScrub()
        }
        .contextMenu {
            let targets = contextTargets()
            Button("Open in Develop") {
                onDoubleClick()
            }
            Divider()
            Button("复制调色 (⇧⌘C)") {
                onCopyGrade()
            }
            Button(targets.count > 1 ? "批量粘贴调色到 \(targets.count) 个片段 (⇧⌘V)" : "粘贴调色 (⇧⌘V)") {
                onPasteGrade(targets)
            }
            .disabled(!hasCopiedGrade)
            Divider()
            MediaContextMenuContent(
                item: clip,
                contextTargets: contextTargets,
                onLocateOriginal: onLocateOriginal,
                onRemoveFromLibrary: onRemoveFromLibrary,
                onRequestMoveToTrash: onRequestMoveToTrash
            )
        }
    }

    private var thumbnailArea: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let activeImage = scrubImage ?? clip.thumbnail
            let duration = clip.metadata?.durationSeconds ?? 0
            let canScrub = !clip.isMissing && duration.isFinite && duration > 0

            ZStack {
                Color(white: 0.18)

                if let cgImage = activeImage {
                    Image(decorative: cgImage, scale: 1.0, orientation: .up)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: height)
                        .clipped()
                        .opacity(clip.isMissing ? 0.55 : 1.0)
                } else if clip.isMissing {
                    VStack(spacing: 4) {
                        Image(systemName: "questionmark.folder")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Original Missing")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.7))
                    }
                } else if clip.loadError != nil {
                    VStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                        Text("Unreadable Clip")
                            .font(.system(size: 10))
                            .foregroundColor(Color(white: 0.6))
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                }

                // Hover scrub hairline & progress bar
                if isHovering && canScrub {
                    let lineX = CGFloat(hoverFraction) * width
                    Rectangle()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: Layout.scrubHairlineWidth, height: height)
                        .shadow(color: .black.opacity(0.75), radius: 1, x: 0, y: 0)
                        .position(x: lineX, y: height / 2)
                        .allowsHitTesting(false)

                    VStack {
                        Spacer()
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.5))
                                .frame(height: Layout.scrubProgressHeight)
                            Rectangle()
                                .fill(DevelopTheme.accent)
                                .frame(width: lineX, height: Layout.scrubProgressHeight)
                        }
                    }
                    .allowsHitTesting(false)
                }

                // Top-right badges
                VStack {
                    HStack(spacing: 4) {
                        Spacer()

                        if clip.isMissing {
                            Button {
                                onLocateOriginal(clip)
                            } label: {
                                Label("Missing", systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.orange)
                                    .cornerRadius(Layout.badgeCornerRadius)
                            }
                            .buttonStyle(.plain)
                            .help("Click to relink missing clip (\(clip.url.path))")
                        }
                        if clip.isEdited {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.65))
                                .cornerRadius(4)
                        }
                        if let logBadge = logBadgeInfo {
                            Text(logBadge.text)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(logBadge.confirmed ? .black : .orange)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(logBadge.confirmed ? Color.orange : Color.black.opacity(0.75))
                                .overlay(
                                    RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                                        .stroke(Color.orange.opacity(logBadge.confirmed ? 0 : 0.8), lineWidth: 1)
                                )
                                .cornerRadius(Layout.badgeCornerRadius)
                        }
                    }
                    .padding(6)

                    Spacer()

                    // Bottom scrub timecode & duration pill
                    HStack {
                        if isHovering && canScrub {
                            let fps = clip.metadata?.nominalFrameRate ?? VideoPlayerController.defaultFrameRate
                            Text(VideoMetadataDisplay.smpteTimecode(seconds: hoverFraction * duration, fps: fps))
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.78))
                                .cornerRadius(Layout.badgeCornerRadius)
                        }

                        Spacer()

                        if let meta = clip.metadata {
                            Text(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.72))
                                .cornerRadius(Layout.badgeCornerRadius)
                        }
                    }
                    .padding(6)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    guard canScrub else { return }
                    let fraction = min(max(Double(location.x / width), 0.0), 1.0)
                    updateHoverScrub(fraction: fraction, durationSeconds: duration)
                case .ended:
                    stopHoverScrub()
                }
            }
        }
    }

    private var footerArea: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(clip.filename)
                    .font(.system(size: isCompact ? 10 : 11, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                if isUltraCompact {
                    if clip.rating > 0 {
                        HStack(spacing: 1) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8))
                            Text("\(clip.rating)")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundColor(.yellow)
                    }
                } else {
                    MediaStarRatingRow(rating: clip.rating, onSetRating: onSetRating)
                }
            }

            if !isCompact {
                if let meta = clip.metadata {
                    HStack(spacing: 5) {
                        Text(VideoMetadataDisplay.codecSummary(meta))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(DevelopTheme.labelPrimary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color(white: 0.22))
                            .cornerRadius(3)
                            .lineLimit(1)

                        Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                            .font(.system(size: 9.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(DevelopTheme.labelSecondary)
                            .lineLimit(1)

                        Spacer(minLength: 2)

                        Text("\(meta.pixelWidth)×\(meta.pixelHeight)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(DevelopTheme.labelMuted)
                            .lineLimit(1)
                    }
                } else {
                    Text("Analyzing stream…")
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.45))
                }
            }
        }
        .padding(.horizontal, isCompact ? 5 : 8)
        .padding(.vertical, isCompact ? 4 : 6)
        .background(DevelopTheme.panelBackground)
    }

    private var logBadgeInfo: (text: String, confirmed: Bool)? {
        if let badge = clip.grade.inputSpace.logBadgeText {
            return (badge, true)
        }
        guard let hint = clip.metadata?.logProfileHint, hint != .none else { return nil }
        switch hint {
        case .none:
            return nil
        case .canonLog3Probable:
            return ("C-Log3?", false)
        case .canonLog3Confirmed:
            return ("C-Log3", true)
        case .appleLogConfirmed:
            return ("Apple Log", true)
        }
    }

    private func updateHoverScrub(fraction: Double, durationSeconds: Double) {
        isHovering = true
        hoverFraction = fraction

        let bucket = min(
            Layout.scrubBucketCount - 1,
            max(0, Int(fraction * Double(Layout.scrubBucketCount)))
        )
        guard bucket != lastRequestedBucket else { return }

        lastRequestedBucket = bucket
        scrubTask?.cancel()
        let clipID = clip.id
        let clipURL = clip.url
        let normalizedCenter = (Double(bucket) + 0.5) / Double(Layout.scrubBucketCount)

        scrubTask = Task {
            let image = await hoverScrubService.scrubFrame(
                for: clipID,
                url: clipURL,
                durationSeconds: durationSeconds,
                normalizedPosition: normalizedCenter
            )
            guard !Task.isCancelled, isHovering else { return }
            if let image {
                scrubImage = image
            }
        }
    }

    private func stopHoverScrub() {
        scrubTask?.cancel()
        scrubTask = nil
        isHovering = false
        scrubImage = nil
        lastRequestedBucket = -1
        let clipID = clip.id
        Task {
            await hoverScrubService.cancelScrub(for: clipID)
        }
    }
}
