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
        static let cardSpacing: CGFloat = 8
        static let padding: CGFloat = 10
    }

    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var cloudEffects: CloudEffectsCacheManager
    let onOpenCloudVault: () -> Void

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
            }
        }
        .background(DevelopTheme.panelBackground)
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
        case .text: "textformat"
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
        } else if workspace.displayedVideos.isEmpty {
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
                LazyVStack(spacing: Layout.cardSpacing) {
                    ForEach(workspace.displayedVideos) { clip in
                        MediaBinClipCard(
                            clip: clip,
                            hoverScrubService: workspace.hoverScrubService,
                            isActive: workspace.activeVideoID == clip.id,
                            isOnTimeline: workspace.timeline.v1Clips.contains(where: { $0.sourceVideoID == clip.id }),
                            onSelect: {
                                workspace.selectVideo(clip)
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

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateStyle = .none
        fmt.timeStyle = .short
        return fmt
    }()

    @ObservedObject var clip: VideoItem
    let hoverScrubService: VideoHoverScrubService
    let isActive: Bool
    let isOnTimeline: Bool
    let onSelect: () -> Void
    let onAppendToTimeline: () -> Void

    @State private var isHovering = false
    @State private var hoverFraction: Double = 0
    @State private var scrubImage: CGImage?
    @State private var scrubTask: Task<Void, Never>?
    @State private var lastRequestedBucket: Int = -1

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomLeading) {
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
                                .font(.system(size: 18))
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

                HStack(spacing: 4) {
                    if let meta = clip.metadata {
                        Text(VideoMetadataDisplay.shortDuration(meta.durationSeconds))
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.75))
                            .cornerRadius(3)
                    }

                    if let logBadge = clip.grade.inputSpace.logBadgeText ?? clip.metadata?.logProfileHint.badgeText {
                        Text(logBadge)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.orange)
                            .cornerRadius(3)
                    }

                    Spacer()

                    if isOnTimeline {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(DevelopTheme.accent)
                            .background(Circle().fill(Color.black.opacity(0.6)))
                    }
                }
                .padding(4)
                .allowsHitTesting(false)
            }
            .cornerRadius(4)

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
        }
        .padding(6)
        .background(Color(white: 0.16))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isActive ? 1.5 : 1)
        )
        .cornerRadius(Layout.cornerRadius)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onAppendToTimeline()
        }
        .onTapGesture {
            onSelect()
        }
        .onDrag {
            NSItemProvider(object: clip.id.uuidString as NSString)
        }
        .onDisappear {
            stopHoverScrub()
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
