import AppKit
import DevelopPanels
import EditEngine
import SwiftUI
import VideoEngine

private enum VideoColorWorkbenchLayout {
    static let leftDrawerRange: ClosedRange<Double> = 180...340
    static let defaultLeftDrawerWidth: Double = 228
    static let deckHeightRange: ClosedRange<Double> = 228...460
    static let defaultDeckHeight: Double = 296
    static let timelineHeightRange: ClosedRange<Double> = 160...420
    static let defaultTimelineHeight: Double = 210
    static let statusBarHeight: CGFloat = 26
}

/// DaVinci Resolve-style desktop Color Grading Workbench for `VideoDevelopTab.color`:
/// - Upper Area: Collapsible Left Drawer (`Clips` / `Presets`) + Large 10-bit Monitor + Slim Transport Bar
/// - Lower Area: Wide 3-Column Grading Deck (`Primary` | `Curves / HSL / Mask` | `Scopes` with Floating Window pop-out),
///   toggleable with the full V1/A1 Timeline via the bottom status bar.
struct VideoColorWorkbenchView<ViewportContent: View>: View {
    private enum LeftDrawerTab: String, CaseIterable, Identifiable {
        case clips = "Clips"
        case presets = "Presets"
        var id: String { rawValue }
    }

    private enum PrimarySubTab: String, CaseIterable, Identifiable {
        case wheels = "Wheels"
        case basic = "Basic"
        var id: String { rawValue }
    }

    private enum SecondaryTab: String, CaseIterable, Identifiable {
        case curves = "Curves"
        case hsl = "HSL"
        case mask = "Mask"
        var id: String { rawValue }

        var bypassStage: VideoPipelineBypassFlags {
            switch self {
            case .curves: .curves
            case .hsl: .hsl
            case .mask: .mask
            }
        }
    }

    @ObservedObject var workspace: VideoWorkspaceState
    let areSidebarsHidden: Bool
    let isFullscreenPreview: Bool
    @ViewBuilder let viewportContent: () -> ViewportContent

    @AppStorage("Veyo.VideoColor.showLeftDrawer") private var showLeftDrawer: Bool = true
    @AppStorage("Veyo.VideoColor.leftDrawerWidth") private var leftDrawerWidth: Double = VideoColorWorkbenchLayout.defaultLeftDrawerWidth
    @AppStorage("Veyo.VideoColor.deckHeight") private var deckHeight: Double = VideoColorWorkbenchLayout.defaultDeckHeight
    @AppStorage("Veyo.VideoColor.timelineHeight") private var timelineHeight: Double = VideoColorWorkbenchLayout.defaultTimelineHeight
    @AppStorage("Veyo.VideoColor.primaryRatio") private var primaryRatio: Double = 0.38
    @AppStorage("Veyo.VideoColor.scopesRatio") private var scopesRatio: Double = 0.26

    @State private var leftDrawerTab: LeftDrawerTab = .clips
    @State private var primarySubTab: PrimarySubTab = .wheels
    @State private var secondaryTab: SecondaryTab = .curves
    @State private var showTimelineBottom: Bool = false
    @StateObject private var floatingScopes = FloatingScopesWindowController()

    private var clampedLeftDrawerWidth: CGFloat {
        CGFloat(min(max(leftDrawerWidth, VideoColorWorkbenchLayout.leftDrawerRange.lowerBound), VideoColorWorkbenchLayout.leftDrawerRange.upperBound))
    }

    private var clampedDeckHeight: CGFloat {
        CGFloat(min(max(deckHeight, VideoColorWorkbenchLayout.deckHeightRange.lowerBound), VideoColorWorkbenchLayout.deckHeightRange.upperBound))
    }

    private var clampedTimelineHeight: CGFloat {
        CGFloat(min(max(timelineHeight, VideoColorWorkbenchLayout.timelineHeightRange.lowerBound), VideoColorWorkbenchLayout.timelineHeightRange.upperBound))
    }

    private var activeTimelineClip: TimelineClip? {
        workspace.activeTimelineClip
    }

    private var activeSourceClip: VideoItem? {
        if let timelineClip = activeTimelineClip,
           let src = workspace.sourceVideo(for: timelineClip) {
            return src
        }
        return workspace.activeVideo
    }

    private var activeGrade: VideoGradeSettings {
        activeTimelineClip?.grade ?? activeSourceClip?.grade ?? .default
    }

    var body: some View {
        VStack(spacing: 0) {
            // Upper Monitoring Area (Optional Left Drawer + Large Monitor + Slim Transport Bar)
            HStack(spacing: 0) {
                if showLeftDrawer && !areSidebarsHidden && !isFullscreenPreview {
                    leftDrawerView
                        .frame(width: clampedLeftDrawerWidth)

                    ResizableDivider(
                        axis: .horizontal,
                        value: $leftDrawerWidth,
                        range: VideoColorWorkbenchLayout.leftDrawerRange,
                        invertDelta: false
                    )
                }

                VStack(spacing: 0) {
                    viewportContent()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if !isFullscreenPreview {
                        Divider().background(DevelopTheme.divider)
                        VideoMonitorTransportBar(workspace: workspace)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Lower Wide 3-Column Grading Deck OR Full Timeline
            if !isFullscreenPreview && !areSidebarsHidden {
                if showTimelineBottom {
                    ResizableDivider(
                        axis: .vertical,
                        value: $timelineHeight,
                        range: VideoColorWorkbenchLayout.timelineHeightRange,
                        invertDelta: true
                    )
                    VideoTimelineView(workspace: workspace)
                        .frame(height: clampedTimelineHeight)
                } else {
                    ResizableDivider(
                        axis: .vertical,
                        value: $deckHeight,
                        range: VideoColorWorkbenchLayout.deckHeightRange,
                        invertDelta: true
                    )
                    wideGradingDeck
                        .frame(height: clampedDeckHeight)
                }

                Divider().background(DevelopTheme.divider)
                bottomStatusBar
            }
        }
        .background(isFullscreenPreview ? Color.black : DevelopTheme.canvasBackground)
        .onDisappear {
            floatingScopes.close()
        }
    }

    // MARK: - Upper Left Drawer (Clips / Presets)

    private var leftDrawerView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(LeftDrawerTab.allCases) { tab in
                        let isSelected = leftDrawerTab == tab
                        Button {
                            leftDrawerTab = tab
                        } label: {
                            Text(tab == .clips ? "镜头 (Clips)" : "预设 (Presets)")
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(isSelected ? DevelopTheme.accent : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 5))

                Spacer(minLength: 2)

                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showLeftDrawer = false
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 11))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起左侧抽屉")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)

            ScrollView(.vertical) {
                switch leftDrawerTab {
                case .clips:
                    colorClipsListView
                case .presets:
                    VideoLookPresetsSectionView(workspace: workspace)
                }
            }
        }
        .background(DevelopTheme.panelBackground)
    }

    private var colorClipsListView: some View {
        let timelineClips = workspace.timeline.v1Clips
        return LazyVStack(spacing: 6) {
            if !timelineClips.isEmpty {
                ForEach(Array(timelineClips.enumerated()), id: \.element.id) { index, clip in
                    let source = workspace.sourceVideo(for: clip)
                    let isActive = workspace.activeTimelineClip?.id == clip.id
                    colorClipCard(
                        index: index + 1,
                        title: source?.filename ?? "Clip \(index + 1)",
                        duration: clip.durationSeconds,
                        thumbnail: source?.thumbnail,
                        logBadge: clip.grade.inputSpace.logBadgeText ?? source?.metadata?.logProfileHint.badgeText,
                        isGraded: !clip.grade.isDefault,
                        isActive: isActive
                    ) {
                        workspace.selectTimelineClip(clip.id, commandDown: false, shiftDown: false)
                    }
                }
            } else {
                let items = workspace.displayedVideos.isEmpty ? workspace.sortedVideos : workspace.displayedVideos
                ForEach(Array(items.enumerated()), id: \.element.id) { index, video in
                    let isActive = workspace.activeVideoID == video.id
                    colorClipCard(
                        index: index + 1,
                        title: video.filename,
                        duration: video.metadata?.durationSeconds ?? 0,
                        thumbnail: video.thumbnail,
                        logBadge: video.grade.inputSpace.logBadgeText ?? video.metadata?.logProfileHint.badgeText,
                        isGraded: !video.grade.isDefault,
                        isActive: isActive
                    ) {
                        workspace.selectVideo(video, commandDown: false, shiftDown: false)
                    }
                }
            }
        }
        .padding(8)
    }

    private func colorClipCard(
        index: Int,
        title: String,
        duration: Double,
        thumbnail: CGImage?,
        logBadge: String?,
        isGraded: Bool,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    DevelopTheme.wellBackground
                    if let thumbnail {
                        Image(decorative: thumbnail, scale: 1.0, orientation: .up)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 13))
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                }
                .frame(width: 68, height: 42)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(alignment: .topLeading) {
                    Text(String(format: "%02d", index))
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.68))
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                        .padding(2)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 10.5, weight: isActive ? .semibold : .medium))
                            .foregroundStyle(isActive ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if isGraded {
                            Circle()
                                .fill(DevelopTheme.accent)
                                .frame(width: 5, height: 5)
                        }
                    }

                    HStack(spacing: 5) {
                        Text(VideoMetadataDisplay.shortDuration(duration))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)

                        if let logBadge {
                            Text(logBadge)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(DevelopTheme.accentForeground)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(DevelopTheme.accent.opacity(0.88))
                                .clipShape(RoundedRectangle(cornerRadius: 2.5))
                        }
                    }
                }

                Spacer(minLength: 2)
            }
            .padding(6)
            .background(isActive ? DevelopTheme.surfaceSlate : DevelopTheme.fieldBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border.opacity(0.75), lineWidth: isActive ? 1.2 : 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Lower Wide 3-Column Color Grading Deck (Interactive Resizable Columns)

    private var wideGradingDeck: some View {
        GeometryReader { geo in
            let dividerTotalW: Double = 12.0 // two 6pt ResizableDividers
            let usableW = max(620.0, Double(geo.size.width) - dividerTotalW)
            let minPrimary = min(240.0, usableW * 0.28)
            let minSecondary = min(210.0, usableW * 0.26)
            let minScopes = min(170.0, usableW * 0.20)

            let rawScopesW = min(max(scopesRatio * usableW, minScopes), usableW - minPrimary - minSecondary)
            let maxPrimary = max(minPrimary, usableW - rawScopesW - minSecondary)
            let primaryW = min(max(primaryRatio * usableW, minPrimary), maxPrimary)
            let maxScopes = max(minScopes, usableW - primaryW - minSecondary)
            let scopesW = min(max(scopesRatio * usableW, minScopes), maxScopes)
            let secondaryW = max(minSecondary, usableW - primaryW - scopesW)

            let primaryWidthBinding = Binding<Double>(
                get: { primaryW },
                set: { newW in
                    let clamped = min(max(newW, minPrimary), maxPrimary)
                    primaryRatio = clamped / usableW
                }
            )

            let scopesWidthBinding = Binding<Double>(
                get: { scopesW },
                set: { newW in
                    let clamped = min(max(newW, minScopes), maxScopes)
                    scopesRatio = clamped / usableW
                }
            )

            HStack(spacing: 0) {
                primaryColumnView
                    .frame(width: CGFloat(primaryW))

                ResizableDivider(
                    axis: .horizontal,
                    value: primaryWidthBinding,
                    range: minPrimary...maxPrimary,
                    invertDelta: false
                )

                secondaryColumnView
                    .frame(width: CGFloat(secondaryW))

                ResizableDivider(
                    axis: .horizontal,
                    value: scopesWidthBinding,
                    range: minScopes...maxScopes,
                    invertDelta: true
                )

                scopesColumnView
                    .frame(width: CGFloat(scopesW))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }

    // MARK: - Column 1: PRIMARY (Large 3-Way Wheels | Basic Sliders)

    private var primaryColumnView: some View {
        let isBypassed = activeGrade.pipelineBypass.contains(.primary)
        let isModified = activeGrade.primary.areWheelsModified || activeGrade.primary.isBasicModified

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("PRIMARY")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(isBypassed ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)

                    if isModified {
                        Circle()
                            .fill(DevelopTheme.accent)
                            .frame(width: 5, height: 5)
                    }
                }

                Spacer()

                HStack(spacing: 2) {
                    ForEach(PrimarySubTab.allCases) { tab in
                        let isSelected = primarySubTab == tab
                        Button {
                            primarySubTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(isSelected ? DevelopTheme.accent : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4.5))

                Button {
                    workspace.togglePipelineStageBypass(.primary)
                } label: {
                    Image(systemName: isBypassed ? "eye.slash" : "eye")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isBypassed ? DevelopTheme.labelMuted : DevelopTheme.accent)
                        .frame(width: 22, height: 20)
                }
                .buttonStyle(.plain)
                .help(isBypassed ? "启用 Primary 调色" : "旁路 Primary 调色")

                Button("Reset") {
                    if primarySubTab == .wheels {
                        workspace.resetActiveWheels()
                    } else {
                        workspace.resetActiveBasic()
                    }
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
                .disabled(!isModified)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)

            Group {
                switch primarySubTab {
                case .wheels:
                    GeometryReader { wheelGeo in
                        let widthBased = floor((wheelGeo.size.width - 48) / 3.0)
                        let heightBased = floor(wheelGeo.size.height - 64)
                        let adaptiveDiameter = min(116, max(54, min(widthBased, heightBased)))
                        VStack {
                            Spacer(minLength: 4)
                            HStack(spacing: adaptiveDiameter < 72 ? 6 : 12) {
                                DaVinciColorWheelControl(
                                    title: "Lift",
                                    value: wheelBinding(\.lift),
                                    wheelDiameter: adaptiveDiameter
                                )
                                DaVinciColorWheelControl(
                                    title: "Gamma",
                                    value: wheelBinding(\.gamma),
                                    wheelDiameter: adaptiveDiameter
                                )
                                DaVinciColorWheelControl(
                                    title: "Gain",
                                    value: wheelBinding(\.gain),
                                    wheelDiameter: adaptiveDiameter
                                )
                            }
                            .padding(.horizontal, adaptiveDiameter < 72 ? 6 : 12)
                            Spacer(minLength: 4)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                case .basic:
                    GeometryReader { basicGeo in
                        let useTwoColumns = basicGeo.size.width >= 310
                        ScrollView(.vertical) {
                            Group {
                                if useTwoColumns {
                                    HStack(alignment: .top, spacing: 14) {
                                        primaryToneSliders
                                        primaryColorSliders
                                    }
                                } else {
                                    VStack(spacing: 7) {
                                        primaryToneSliders
                                        primaryColorSliders
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }
            .opacity(isBypassed ? 0.45 : 1.0)
        }
        .background(DevelopTheme.panelBackground)
    }

    private var primaryToneSliders: some View {
        VStack(spacing: 7) {
            ParameterSlider(
                title: "Exposure",
                value: basicBinding(\.exposure),
                range: PrimaryGradeSettings.exposureRange,
                defaultValue: 0,
                step: 0.05,
                decimals: 2,
                unitSuffix: " EV",
                onReset: { resetBasicField(\.exposure) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Contrast",
                value: basicBinding(\.contrast),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.contrast) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Highlights",
                value: basicBinding(\.highlights),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.highlights) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Shadows",
                value: basicBinding(\.shadows),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.shadows) },
                onEditingChanged: { _ in }
            )
        }
    }

    private var primaryColorSliders: some View {
        VStack(spacing: 7) {
            ParameterSlider(
                title: "Temp",
                value: basicBinding(\.temperature),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.temperature) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Tint",
                value: basicBinding(\.tint),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.tint) },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "Saturation",
                value: basicBinding(\.saturation),
                range: PrimaryGradeSettings.percentRange,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { resetBasicField(\.saturation) },
                onEditingChanged: { _ in }
            )
        }
    }

    // MARK: - Column 2: Secondary Grading (Curves | HSL | Mask)

    private var secondaryColumnView: some View {
        let activeStage = secondaryTab.bypassStage
        let isBypassed = activeGrade.pipelineBypass.contains(activeStage)

        return VStack(spacing: 0) {
            HStack(spacing: 14) {
                ForEach(SecondaryTab.allCases) { tab in
                    let isSelected = secondaryTab == tab
                    let stageBypassed = activeGrade.pipelineBypass.contains(tab.bypassStage)
                    let stageModified = isSecondaryStageModified(tab)

                    Button {
                        secondaryTab = tab
                    } label: {
                        VStack(spacing: 4) {
                            HStack(spacing: 4) {
                                Text(tab.rawValue)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(
                                        isSelected
                                            ? DevelopTheme.labelPrimary
                                            : (stageBypassed ? DevelopTheme.labelMuted : DevelopTheme.labelSecondary)
                                    )
                                    .strikethrough(stageBypassed && !isSelected)

                                if stageModified {
                                    Circle()
                                        .fill(stageBypassed ? DevelopTheme.labelMuted : DevelopTheme.accent)
                                        .frame(width: 4.5, height: 4.5)
                                }
                            }

                            Rectangle()
                                .fill(isSelected ? DevelopTheme.accent : Color.clear)
                                .frame(height: 2)
                        }
                        .padding(.top, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    workspace.togglePipelineStageBypass(activeStage)
                } label: {
                    Image(systemName: isBypassed ? "eye.slash" : "eye")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(isBypassed ? DevelopTheme.labelMuted : DevelopTheme.accent)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help(isBypassed ? "启用 \(secondaryTab.rawValue)" : "旁路 \(secondaryTab.rawValue)")
            }
            .padding(.horizontal, 12)
            .background(DevelopTheme.sectionHeaderBackground)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)

            Group {
                switch secondaryTab {
                case .curves:
                    VideoCurvesSectionView(
                        workspace: workspace,
                        curves: activeGrade.curves,
                        isDeckMode: true
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .hsl:
                    ScrollView(.vertical) {
                        VideoHSLSectionView(
                            workspace: workspace,
                            hsl: activeGrade.hsl,
                            isDeckMode: true
                        )
                    }
                case .mask:
                    ScrollView(.vertical) {
                        secondaryMaskPlaceholder(isBypassed: isBypassed)
                    }
                }
            }
            .opacity(isBypassed ? 0.45 : 1.0)
        }
        .background(DevelopTheme.panelBackground)
    }

    private func isSecondaryStageModified(_ tab: SecondaryTab) -> Bool {
        switch tab {
        case .curves: return !activeGrade.curves.isIdentity
        case .hsl: return !activeGrade.hsl.isDefault
        case .mask: return false
        }
    }

    private func secondaryMaskPlaceholder(isBypassed: Bool) -> some View {
        VStack(spacing: 8) {
            Spacer(minLength: 28)
            Image(systemName: "circle.dashed.inset.filled")
                .font(.system(size: 24))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("Local Masking")
                .font(DevelopTheme.sectionHeaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text("Power windows & AI subject tracking are planned for the next release.")
                .font(.system(size: 11))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            if isBypassed {
                Text("Mask Stage Bypassed")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Spacer(minLength: 28)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
    }

    // MARK: - Column 3: SCOPES (Docked or Popped Out to Floating Window)

    private var scopesColumnView: some View {
        Group {
            if floatingScopes.isOpen {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 22))
                        .foregroundStyle(DevelopTheme.accent)
                    Text("示波器已在独立悬浮窗中运行")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Button("收回至工作台") {
                        floatingScopes.close()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DevelopTheme.wellBackground)
            } else {
                VideoWaveformView(
                    workspace: workspace,
                    isDeckMode: true,
                    isPoppedOut: false,
                    onTogglePopOut: {
                        floatingScopes.open(workspace: workspace)
                    }
                )
            }
        }
    }

    // MARK: - Bottom Status & Mode Bar

    private var bottomStatusBar: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    showTimelineBottom.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: showTimelineBottom ? "slider.horizontal.below.square.filled.and.square" : "timeline.selection")
                        .font(.system(size: 10, weight: .semibold))
                    Text(showTimelineBottom ? "返回调色台 (Grading Deck)" : "切换时间线 (Timeline)")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(showTimelineBottom ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(showTimelineBottom ? DevelopTheme.accent : DevelopTheme.surfaceSlate)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    showLeftDrawer.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 10))
                    Text(showLeftDrawer ? "隐藏镜头/预设" : "显示镜头/预设")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(DevelopTheme.labelSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            Button {
                floatingScopes.toggle(workspace: workspace)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 10))
                    Text(floatingScopes.isOpen ? "收回示波器" : "独立示波器窗口")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundStyle(floatingScopes.isOpen ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(floatingScopes.isOpen ? DevelopTheme.accent.opacity(0.8) : DevelopTheme.border, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            Spacer()

            if let clip = activeSourceClip {
                HStack(spacing: 6) {
                    Text(clip.filename)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let meta = clip.metadata {
                        Text("·")
                            .foregroundStyle(DevelopTheme.labelMuted)
                        Text("\(meta.pixelWidth)×\(meta.pixelHeight)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)
                        Text("·")
                            .foregroundStyle(DevelopTheme.labelMuted)
                        Text(VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }

                    Text("·")
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text("\(activeGrade.inputSpace.displayName) → \(activeGrade.outputSpace.displayName)")
                        .font(.system(size: 10))
                        .foregroundStyle(DevelopTheme.accent)
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: VideoColorWorkbenchLayout.statusBarHeight)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    // MARK: - Bindings

    private func wheelBinding(_ keyPath: WritableKeyPath<PrimaryGradeSettings, ColorWheelValue>) -> Binding<ColorWheelValue> {
        Binding(
            get: { activeGrade.primary[keyPath: keyPath] },
            set: { newValue in
                workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = newValue }
            }
        )
    }

    private func basicBinding(_ keyPath: WritableKeyPath<PrimaryGradeSettings, Double>) -> Binding<Double> {
        Binding(
            get: { activeGrade.primary[keyPath: keyPath] },
            set: { newValue in
                workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = newValue }
            }
        )
    }

    private func resetBasicField(_ keyPath: WritableKeyPath<PrimaryGradeSettings, Double>) {
        workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = 0 }
    }
}

// MARK: - Slim Monitor Transport Bar (Directly Beneath Video Monitor in Color Mode)

private struct VideoMonitorTransportBar: View {
    @ObservedObject var workspace: VideoWorkspaceState

    var body: some View {
        if let player = workspace.playerController {
            VideoMonitorTransportContent(workspace: workspace, player: player)
        } else {
            HStack {
                Spacer()
                Text("Ready")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(height: 32)
            .background(DevelopTheme.panelBackground)
        }
    }
}

private struct VideoMonitorTransportContent: View {
    @ObservedObject var workspace: VideoWorkspaceState
    @ObservedObject var player: VideoPlayerController

    @AppStorage("Veyo.VideoColor.scopeTransportToClip") private var scopeToActiveClip: Bool = false
    @State private var isScrubbing = false
    @State private var scrubSeconds: Double = 0
    @State private var zoomScale: Double = 1.0
    @State private var viewportOffsetSeconds: Double = 0.0
    @State private var scrollScrubFinishTask: Task<Void, Never>?

    private var timelineClips: [TimelineClip] {
        workspace.timeline.v1Clips
    }

    private var activeClip: TimelineClip? {
        workspace.activeTimelineClip ?? workspace.playingTimelineClip
    }

    private var activeClipIndex: Int? {
        guard let activeID = activeClip?.id else { return nil }
        return timelineClips.firstIndex(where: { $0.id == activeID })
    }

    private var isSingleClipScopeActive: Bool {
        scopeToActiveClip && timelineClips.count > 1 && activeClip != nil
    }

    private var effectiveDuration: Double {
        max(0.001, max(workspace.timeline.totalDurationSeconds, player.durationSeconds))
    }

    private var scopeStartSeconds: Double {
        if isSingleClipScopeActive, let clip = activeClip {
            return clip.timelineStartSeconds
        }
        return 0
    }

    private var scopeDurationSeconds: Double {
        if isSingleClipScopeActive, let clip = activeClip {
            return max(0.001, clip.durationSeconds)
        }
        return effectiveDuration
    }

    private var maxZoomScale: Double {
        let rawFPS = player.nominalFrameRate
        let fps = (rawFPS.isFinite && rawFPS >= 12.0) ? rawFPS : 30.0
        let minVisibleSeconds = max(0.25, 10.0 / fps)
        let dynamicMax = scopeDurationSeconds / minVisibleSeconds
        return min(60.0, max(8.0, dynamicMax))
    }

    private var clampedZoom: Double {
        min(max(zoomScale, 1.0), maxZoomScale)
    }

    private var isZoomed: Bool {
        clampedZoom > 1.01
    }

    private var visibleDurationSeconds: Double {
        max(0.001, scopeDurationSeconds / clampedZoom)
    }

    private var clampedViewportOffset: Double {
        let maxOffset = max(0, scopeDurationSeconds - visibleDurationSeconds)
        return min(max(viewportOffsetSeconds, 0), maxOffset)
    }

    private var visibleStartSeconds: Double {
        scopeStartSeconds + clampedViewportOffset
    }

    private var visibleEndSeconds: Double {
        visibleStartSeconds + visibleDurationSeconds
    }

    private var rawSequenceSeconds: Double {
        let raw = isScrubbing ? scrubSeconds : player.currentTimeSeconds
        return min(max(raw, 0), effectiveDuration)
    }

    private var displayedCurrentSeconds: Double {
        if isSingleClipScopeActive, let clip = activeClip {
            return min(max(rawSequenceSeconds - clip.timelineStartSeconds, 0), max(0.001, clip.durationSeconds))
        }
        return rawSequenceSeconds
    }

    private var displayedTotalSeconds: Double {
        if isSingleClipScopeActive, let clip = activeClip {
            return max(0.001, clip.durationSeconds)
        }
        return effectiveDuration
    }

    var body: some View {
        HStack(spacing: 10) {
            // Transport Controls
            HStack(spacing: 4) {
                transportButton("backward.fill", active: player.playbackRate < 0, help: "Shuttle Reverse (J)") {
                    player.handle(.shuttleReverse)
                }
                transportButton("backward.frame.fill", active: false, help: "Step Back 1 Frame (←)") {
                    player.handle(.stepFrame(-1))
                }
                Button {
                    player.handle(.togglePlayPause)
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(player.isPlaying ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                        .frame(width: 28, height: 22)
                        .background(player.isPlaying ? DevelopTheme.accent : DevelopTheme.surfaceSlate)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("Play / Pause (Space)")
                transportButton("forward.frame.fill", active: false, help: "Step Forward 1 Frame (→)") {
                    player.handle(.stepFrame(1))
                }
                transportButton("forward.fill", active: player.playbackRate > 1.0, help: "Shuttle Forward (L)") {
                    player.handle(.shuttleForward)
                }
            }

            // Full-Sequence vs Single-Clip Scope Toggle (when multiple clips exist)
            if timelineClips.count > 1 {
                HStack(spacing: 2) {
                    scopePill(title: "全片", isSelected: !scopeToActiveClip) {
                        scopeToActiveClip = false
                    }
                    scopePill(title: "单镜", isSelected: scopeToActiveClip) {
                        scopeToActiveClip = true
                    }
                }
                .padding(2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 4.5))
                .help(scopeToActiveClip ? "当前仅显示选中镜头区间（点击切换全片分段）" : "当前显示全片镜头分段（点击聚焦当前镜头）")
            }

            // Interactive Zoomable & Pannable Segmented Scrubber Bar
            GeometryReader { geo in
                let width = max(1, geo.size.width)

                ZStack(alignment: .leading) {
                    if isSingleClipScopeActive, let clip = activeClip {
                        singleClipScopedTrack(clip: clip, index: (activeClipIndex ?? 0) + 1, width: width)
                    } else if !timelineClips.isEmpty {
                        segmentedSequenceTrack(width: width)
                    } else {
                        fallbackCapsuleTrack(width: width)
                    }

                    if isZoomed {
                        miniViewportBar(width: width)
                    }
                }
                .frame(width: width, height: 26, alignment: .leading)
                .clipped()
                .frame(width: width, height: 36, alignment: .center)
                .contentShape(Rectangle())
                .background(
                    ScrubberTrackpadGestureBridge(
                        isZoomed: { isZoomed },
                        onMagnify: { delta, anchorFraction in
                            applyZoom(magnificationDelta: delta, anchorFraction: anchorFraction)
                        },
                        onHorizontalScroll: { deltaX, trackWidth, isEnded in
                            applyHorizontalScroll(deltaX: deltaX, trackWidth: trackWidth, isEnded: isEnded)
                        }
                    )
                )
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleScrub(atX: value.location.x, width: width, isEnded: false)
                        }
                        .onEnded { value in
                            handleScrub(atX: value.location.x, width: width, isEnded: true)
                        }
                )
            }
            .frame(height: 36)
            .frame(maxWidth: .infinity)

            // Zoom Indicator Pill (appears when zoomed > 1x; click to fit all)
            if isZoomed {
                Button {
                    resetZoom()
                } label: {
                    Text(String(format: "%.1fx", clampedZoom))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(DevelopTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(DevelopTheme.accent.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(DevelopTheme.accent.opacity(0.5), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("双指捏合缩放时间条，点击恢复 1.0x 全局预览")
            }

            // Timecode + Loop + Mute
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    if isSingleClipScopeActive, let idx = activeClipIndex {
                        Text(String(format: "#%02d", idx + 1))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(DevelopTheme.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(DevelopTheme.accent.opacity(0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    Text(VideoMetadataDisplay.smpteTimecode(seconds: displayedCurrentSeconds, fps: player.nominalFrameRate))
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(player.isPlaying ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                    Text("/")
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text(VideoMetadataDisplay.smpteTimecode(seconds: displayedTotalSeconds, fps: player.nominalFrameRate))
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }

                transportButton("repeat", active: player.isLoopEnabled, help: "循环播放") {
                    player.handle(.toggleLoop)
                }

                transportButton(
                    player.isMuted || player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    active: player.isMuted,
                    help: player.isMuted ? "取消静音" : "静音"
                ) {
                    player.toggleMute()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(DevelopTheme.panelBackground)
        .onChange(of: scopeToActiveClip) { _, _ in
            zoomScale = 1.0
            viewportOffsetSeconds = 0.0
        }
        .onChange(of: workspace.activeTimelineClipID) { _, newClipID in
            guard let newClipID else { return }
            if isSingleClipScopeActive {
                zoomScale = 1.0
                viewportOffsetSeconds = 0.0
            } else if isZoomed,
                      let clip = timelineClips.first(where: { $0.id == newClipID }) {
                ensureTimeVisible(clip.timelineStartSeconds)
            }
        }
    }

    // MARK: - Segmented & Scoped Tracks

    @ViewBuilder
    private func segmentedSequenceTrack(width: CGFloat) -> some View {
        let visStart = visibleStartSeconds
        let visEnd = visibleEndSeconds
        let visDur = visibleDurationSeconds
        let activeID = activeClip?.id
        let gap: CGFloat = timelineClips.count > 1 ? 2.5 : 0
        let barHeight: CGFloat = isZoomed ? 15 : 16
        let verticalOffset: CGFloat = isZoomed ? -2 : 0

        ZStack(alignment: .leading) {
            ForEach(Array(timelineClips.enumerated()), id: \.element.id) { index, clip in
                let clipVisStart = max(clip.timelineStartSeconds, visStart)
                let clipVisEnd = min(clip.timelineEndSeconds, visEnd)
                if clipVisEnd > clipVisStart {
                    let startFrac = (clipVisStart - visStart) / visDur
                    let endFrac = (clipVisEnd - visStart) / visDur
                    let rawSegX = CGFloat(startFrac) * width
                    let rawSegW = CGFloat(endFrac - startFrac) * width
                    let touchesTrueStart = clip.timelineStartSeconds >= visStart - 0.0001
                    let touchesTrueEnd = clip.timelineEndSeconds <= visEnd + 0.0001
                    let insetLeft: CGFloat = (index > 0 && touchesTrueStart) ? gap * 0.5 : 0
                    let insetRight: CGFloat = (index < timelineClips.count - 1 && touchesTrueEnd) ? gap * 0.5 : 0
                    let segX = rawSegX + insetLeft
                    let segW = max(3, rawSegW - insetLeft - insetRight)
                    let isActive = (clip.id == activeID)

                    let clipProgress: CGFloat = {
                        let visibleSpan = clipVisEnd - clipVisStart
                        guard visibleSpan > 0 else { return 0 }
                        if rawSequenceSeconds <= clipVisStart { return 0 }
                        if rawSequenceSeconds >= clipVisEnd { return 1 }
                        return CGFloat((rawSequenceSeconds - clipVisStart) / visibleSpan)
                    }()

                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3.5)
                            .fill(isActive ? DevelopTheme.accent.opacity(0.16) : DevelopTheme.surfaceSlate.opacity(0.82))

                        if clipProgress > 0 {
                            RoundedRectangle(cornerRadius: 3.5)
                                .fill(isActive ? DevelopTheme.accent.opacity(0.45) : DevelopTheme.accent.opacity(0.22))
                                .frame(width: max(2, segW * clipProgress))
                        }

                        if segW >= 24 {
                            Text(String(format: "%02d", index + 1))
                                .font(.system(size: 8.5, weight: isActive ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(isActive ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                                .padding(.leading, 5)
                        }
                    }
                    .frame(width: segW, height: barHeight, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 3.5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3.5)
                            .stroke(
                                isActive ? DevelopTheme.accent : DevelopTheme.border.opacity(0.75),
                                lineWidth: isActive ? 1.3 : 0.7
                            )
                    )
                    .offset(x: segX, y: verticalOffset)
                }
            }

            if isZoomed {
                fineTickMarksOverlay(width: width, barHeight: barHeight, verticalOffset: verticalOffset)
            }

            if rawSequenceSeconds >= visStart && rawSequenceSeconds <= visEnd {
                let playheadX = CGFloat((rawSequenceSeconds - visStart) / visDur) * width
                playheadIndicator(atX: playheadX, trackWidth: width, verticalOffset: verticalOffset)
            }
        }
        .frame(width: width, height: 26, alignment: .leading)
    }

    @ViewBuilder
    private func singleClipScopedTrack(clip: TimelineClip, index: Int, width: CGFloat) -> some View {
        let visStart = visibleStartSeconds
        let visEnd = visibleEndSeconds
        let visDur = visibleDurationSeconds
        let barHeight: CGFloat = isZoomed ? 15 : 16
        let verticalOffset: CGFloat = isZoomed ? -2 : 0
        let localProgress = CGFloat(min(max((rawSequenceSeconds - visStart) / visDur, 0), 1))

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3.5)
                .fill(DevelopTheme.accent.opacity(0.16))
                .frame(width: width, height: barHeight)
                .offset(y: verticalOffset)

            if rawSequenceSeconds > visStart {
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(DevelopTheme.accent.opacity(0.48))
                    .frame(width: max(2, width * localProgress), height: barHeight)
                    .offset(y: verticalOffset)
            }

            Text(String(format: "镜头 %02d", index))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelPrimary.opacity(0.9))
                .padding(.leading, 6)
                .offset(y: verticalOffset)

            if isZoomed {
                fineTickMarksOverlay(width: width, barHeight: barHeight, verticalOffset: verticalOffset)
            }

            RoundedRectangle(cornerRadius: 3.5)
                .stroke(DevelopTheme.accent, lineWidth: 1.3)
                .frame(width: width, height: barHeight)
                .offset(y: verticalOffset)

            if rawSequenceSeconds >= visStart && rawSequenceSeconds <= visEnd {
                let playheadX = CGFloat((rawSequenceSeconds - visStart) / visDur) * width
                playheadIndicator(atX: playheadX, trackWidth: width, verticalOffset: verticalOffset)
            }
        }
        .frame(width: width, height: 26, alignment: .leading)
    }

    @ViewBuilder
    private func fallbackCapsuleTrack(width: CGFloat) -> some View {
        let visStart = visibleStartSeconds
        let visDur = visibleDurationSeconds
        let progress = CGFloat(min(max((rawSequenceSeconds - visStart) / visDur, 0), 1))

        ZStack(alignment: .leading) {
            Capsule()
                .fill(DevelopTheme.surfaceSlate)
                .frame(width: width, height: 4)

            Capsule()
                .fill(DevelopTheme.accent)
                .frame(width: max(4, width * progress), height: 4)

            Circle()
                .fill(DevelopTheme.labelPrimary)
                .frame(width: 10, height: 10)
                .shadow(color: Color.black.opacity(0.45), radius: 1.5)
                .offset(x: max(0, min(width - 10, width * progress - 5)))
        }
        .frame(width: width, height: 26, alignment: .leading)
    }

    @ViewBuilder
    private func fineTickMarksOverlay(width: CGFloat, barHeight: CGFloat, verticalOffset: CGFloat) -> some View {
        let visStart = visibleStartSeconds
        let visEnd = visibleEndSeconds
        let visDur = visibleDurationSeconds
        let pixelsPerSec = Double(width) / max(0.001, visDur)
        let rawFPS = player.nominalFrameRate
        let fps = (rawFPS.isFinite && rawFPS >= 12.0) ? rawFPS : 30.0

        let (minorStep, majorStep): (Double, Double) = {
            if pixelsPerSec >= 380 {
                return (1.0 / fps, 0.25)
            } else if pixelsPerSec >= 150 {
                return (0.1, 0.5)
            } else if pixelsPerSec >= 55 {
                return (0.5, 1.0)
            } else {
                return (1.0, 5.0)
            }
        }()

        Canvas { context, size in
            guard minorStep > 0 else { return }
            let firstIdx = Int(ceil(visStart / minorStep))
            let lastIdx = Int(floor(visEnd / minorStep))
            guard lastIdx >= firstIdx, lastIdx - firstIdx <= 300 else { return }

            for idx in firstIdx...lastIdx {
                let t = Double(idx) * minorStep
                let x = CGFloat((t - visStart) / visDur) * size.width
                let isMajor = abs(t.truncatingRemainder(dividingBy: majorStep)) < minorStep * 0.25
                    || abs(majorStep - abs(t.truncatingRemainder(dividingBy: majorStep))) < minorStep * 0.25
                let tickH: CGFloat = isMajor ? 5.0 : 2.5
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x, y: size.height - tickH))
                context.stroke(
                    path,
                    with: .color(Color.white.opacity(isMajor ? 0.34 : 0.16)),
                    lineWidth: isMajor ? 0.9 : 0.6
                )
            }
        }
        .frame(width: width, height: barHeight)
        .offset(y: verticalOffset)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func miniViewportBar(width: CGFloat) -> some View {
        let thumbW = max(18, width * CGFloat(visibleDurationSeconds / scopeDurationSeconds))
        let maxThumbX = max(0, width - thumbW)
        let frac = (scopeDurationSeconds > visibleDurationSeconds)
            ? clampedViewportOffset / (scopeDurationSeconds - visibleDurationSeconds)
            : 0
        let thumbX = maxThumbX * CGFloat(min(max(frac, 0), 1))

        ZStack(alignment: .leading) {
            Capsule()
                .fill(DevelopTheme.wellBackground.opacity(0.9))
                .frame(width: width, height: 2.5)

            Capsule()
                .fill(DevelopTheme.accent.opacity(0.75))
                .frame(width: thumbW, height: 2.5)
                .offset(x: thumbX)
        }
        .frame(width: width, height: 26, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func playheadIndicator(atX x: CGFloat, trackWidth: CGFloat, verticalOffset: CGFloat) -> some View {
        let clampedX = max(3, min(trackWidth - 3, x))
        ZStack(alignment: .top) {
            Rectangle()
                .fill(Color.white)
                .frame(width: 2, height: 20)
                .shadow(color: Color.black.opacity(0.65), radius: 1.5)

            Circle()
                .fill(Color.white)
                .frame(width: 6, height: 6)
                .shadow(color: Color.black.opacity(0.5), radius: 1)
                .offset(y: -2)
        }
        .offset(x: clampedX - 3, y: verticalOffset)
        .allowsHitTesting(false)
    }

    // MARK: - Zoom, Pan & Scrub Actions

    private func applyZoom(magnificationDelta: Double, anchorFraction: Double) {
        let oldZoom = clampedZoom
        let factor = exp(magnificationDelta * 1.15)
        let rawNewZoom = oldZoom * factor
        let newZoom: Double = rawNewZoom < 1.03 ? 1.0 : min(maxZoomScale, rawNewZoom)

        if newZoom <= 1.0001 {
            zoomScale = 1.0
            viewportOffsetSeconds = 0.0
            return
        }

        let oldVisibleDur = scopeDurationSeconds / oldZoom
        let oldOffset = min(max(viewportOffsetSeconds, 0), max(0, scopeDurationSeconds - oldVisibleDur))
        let anchorTimeInScope = oldOffset + anchorFraction * oldVisibleDur

        let newVisibleDur = scopeDurationSeconds / newZoom
        let maxNewOffset = max(0, scopeDurationSeconds - newVisibleDur)
        let newOffset = min(max(anchorTimeInScope - anchorFraction * newVisibleDur, 0), maxNewOffset)

        zoomScale = newZoom
        viewportOffsetSeconds = newOffset
    }

    private func applyHorizontalScroll(deltaX: Double, trackWidth: Double, isEnded: Bool) -> Bool {
        let secondsPerPoint = visibleDurationSeconds / max(1.0, trackWidth)
        // Natural two-finger swipe left (deltaX < 0) advances forward in time (+seconds)
        let deltaSeconds = -deltaX * secondsPerPoint * 1.25
        guard deltaSeconds.isFinite else { return false }

        if isZoomed {
            let maxOffset = max(0, scopeDurationSeconds - visibleDurationSeconds)
            let nextOffset = min(max(clampedViewportOffset + deltaSeconds, 0), maxOffset)
            viewportOffsetSeconds = nextOffset
        }

        let scopeEnd = scopeStartSeconds + scopeDurationSeconds
        let maxPlayhead = isSingleClipScopeActive ? max(scopeStartSeconds, scopeEnd - 0.001) : effectiveDuration
        let baseTime = isScrubbing ? scrubSeconds : player.currentTimeSeconds
        let targetSec = min(max(baseTime + deltaSeconds, scopeStartSeconds), maxPlayhead)

        if !isSingleClipScopeActive,
           let hitClip = timelineClips.first(where: { targetSec >= $0.timelineStartSeconds && targetSec < $0.timelineEndSeconds })
            ?? timelineClips.last,
           workspace.activeTimelineClipID != hitClip.id {
            workspace.selectTimelineClip(
                hitClip.id,
                commandDown: false,
                shiftDown: false,
                seekToClipIfOutside: false
            )
        }

        scrubSeconds = targetSec
        isScrubbing = !isEnded
        player.seek(toSeconds: targetSec, exact: isEnded)

        scrollScrubFinishTask?.cancel()
        if isEnded {
            scrollScrubFinishTask = nil
        } else {
            let finalTarget = targetSec
            scrollScrubFinishTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                isScrubbing = false
                player.seek(toSeconds: finalTarget, exact: true)
            }
        }
        return true
    }

    private func resetZoom() {
        withAnimation(.easeOut(duration: 0.16)) {
            zoomScale = 1.0
            viewportOffsetSeconds = 0.0
        }
    }

    private func ensureTimeVisible(_ timeSeconds: Double) {
        let rel = timeSeconds - scopeStartSeconds
        if rel < clampedViewportOffset || rel > clampedViewportOffset + visibleDurationSeconds {
            let maxOffset = max(0, scopeDurationSeconds - visibleDurationSeconds)
            let desired = rel - visibleDurationSeconds * 0.15
            viewportOffsetSeconds = min(max(desired, 0), maxOffset)
        }
    }

    private func handleScrub(atX x: CGFloat, width: CGFloat, isEnded: Bool) {
        // Gentle edge auto-pan when scrubbing close to viewport borders while zoomed in
        if isZoomed && !isEnded {
            let maxOffset = max(0, scopeDurationSeconds - visibleDurationSeconds)
            if x < 12 && clampedViewportOffset > 0 {
                viewportOffsetSeconds = max(0, clampedViewportOffset - visibleDurationSeconds * 0.035)
            } else if x > width - 12 && clampedViewportOffset < maxOffset {
                viewportOffsetSeconds = min(maxOffset, clampedViewportOffset + visibleDurationSeconds * 0.035)
            }
        }

        let frac = Double(min(max(x / width, 0), 1))
        let rawTarget = visibleStartSeconds + frac * visibleDurationSeconds
        let targetSec: Double

        if isSingleClipScopeActive, let clip = activeClip {
            let maxClipSec = max(clip.timelineStartSeconds, clip.timelineEndSeconds - 0.001)
            targetSec = min(maxClipSec, max(clip.timelineStartSeconds, rawTarget))
        } else {
            targetSec = min(max(rawTarget, 0), effectiveDuration)
            if let hitClip = timelineClips.first(where: { targetSec >= $0.timelineStartSeconds && targetSec < $0.timelineEndSeconds })
                ?? timelineClips.last,
               workspace.activeTimelineClipID != hitClip.id {
                workspace.selectTimelineClip(
                    hitClip.id,
                    commandDown: false,
                    shiftDown: false,
                    seekToClipIfOutside: false
                )
            }
        }

        scrubSeconds = targetSec
        isScrubbing = !isEnded
        player.seek(toSeconds: targetSec, exact: isEnded)
    }

    private func scopePill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(isSelected ? DevelopTheme.accent : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 3.5))
        }
        .buttonStyle(.plain)
    }

    private func transportButton(
        _ systemName: String,
        active: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                .frame(width: 22, height: 22)
                .background(active ? DevelopTheme.accent : DevelopTheme.wellBackground.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Native Trackpad Pinch-to-Zoom & Two-Finger Pan Bridge for Scrubber Bar

private struct ScrubberTrackpadGestureBridge: NSViewRepresentable {
    let isZoomed: () -> Bool
    let onMagnify: (Double, Double) -> Void
    let onHorizontalScroll: (Double, Double, Bool) -> Bool

    func makeNSView(context: Context) -> ScrubberTrackpadHostView {
        let view = ScrubberTrackpadHostView(frame: .zero)
        sync(view)
        return view
    }

    func updateNSView(_ nsView: ScrubberTrackpadHostView, context: Context) {
        sync(nsView)
    }

    static func dismantleNSView(_ nsView: ScrubberTrackpadHostView, coordinator: ()) {
        nsView.removeEventMonitor()
    }

    private func sync(_ view: ScrubberTrackpadHostView) {
        view.isZoomed = isZoomed
        view.onMagnify = onMagnify
        view.onHorizontalScroll = onHorizontalScroll
    }
}

@MainActor
private final class ScrubberTrackpadHostView: NSView {
    var isZoomed: () -> Bool = { false }
    var onMagnify: (Double, Double) -> Void = { _, _ in }
    var onHorizontalScroll: (Double, Double, Bool) -> Bool = { _, _, _ in false }

    nonisolated(unsafe) private var eventMonitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installEventMonitorIfNeeded()
        } else {
            removeEventMonitor()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeEventMonitor()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }

    private func installEventMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return self.handleEvent(event)
        }
    }

    func removeEventMonitor() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func handleEvent(_ event: NSEvent) -> NSEvent? {
        guard let hostWindow = self.window,
              event.window === hostWindow,
              !self.isHiddenOrHasHiddenAncestor,
              !self.visibleRect.isEmpty else {
            return event
        }

        let localPoint = self.convert(event.locationInWindow, from: nil)
        guard self.visibleRect.contains(localPoint) else {
            return event
        }

        let trackWidth = max(1.0, Double(self.bounds.width))
        let anchorFraction = min(max(Double(localPoint.x) / trackWidth, 0.0), 1.0)

        switch event.type {
        case .magnify:
            let delta = Double(event.magnification)
            if abs(delta) > 0.0001 {
                onMagnify(delta, anchorFraction)
            }
            return nil

        case .scrollWheel:
            if event.modifierFlags.contains(.option) {
                let rawDelta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
                    ? Double(event.scrollingDeltaY)
                    : Double(event.scrollingDeltaX)
                let scaleFactor = event.hasPreciseScrollingDeltas ? 0.008 : 0.06
                if abs(rawDelta) > 0.001 {
                    onMagnify(rawDelta * scaleFactor, anchorFraction)
                }
                return nil
            }

            let precise = event.hasPreciseScrollingDeltas
            let rawDX = Double(event.scrollingDeltaX)
            let rawDY = Double(event.scrollingDeltaY)
            let isEnded = event.phase.contains(.ended)
                || event.phase.contains(.cancelled)
                || event.momentumPhase.contains(.ended)
                || event.momentumPhase.contains(.cancelled)

            let effectiveDX: Double
            if abs(rawDX) > 0.01 && (!precise || abs(rawDX) >= abs(rawDY) * 0.35) {
                effectiveDX = precise ? rawDX : rawDX * 16.0
            } else if !precise && abs(rawDY) > 0.01 {
                // Support standard vertical mouse wheel as horizontal scrub/pan while hovering the bar
                effectiveDX = rawDY * 16.0
            } else if isEnded {
                effectiveDX = 0
            } else {
                return event
            }

            let consumed = onHorizontalScroll(effectiveDX, trackWidth, isEnded)
            return consumed ? nil : event

        default:
            return event
        }
    }
}
