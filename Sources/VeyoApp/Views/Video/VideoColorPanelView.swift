import DevelopPanels
import EditEngine
import Foundation
import SwiftUI
import VideoEngine

/// Right-side Video Inspector split by `VideoDevelopTab`:
/// - `.edit`: Color Management (CST) + 3D LUT (.cube) + Clip Info
/// - `.color`: Primary Wheels (Lift/Gamma/Gain) + Basic sliders
struct VideoColorPanelView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    let mode: VideoDevelopTab

    var body: some View {
        if let timelineClip = workspace.activeTimelineClip {
            VideoColorInspectorContent(
                workspace: workspace,
                mode: mode,
                timelineClip: timelineClip,
                sourceClip: workspace.sourceVideo(for: timelineClip)
            )
        } else if let activeClip = workspace.activeVideo {
            VideoColorInspectorContent(
                workspace: workspace,
                mode: mode,
                timelineClip: nil,
                sourceClip: activeClip
            )
        } else {
            VStack(spacing: 8) {
                Spacer()
                Text("No Clip Selected")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DevelopTheme.panelBackground)
        }
    }
}

private struct VideoColorInspectorContent: View {
    private enum Layout {
        static let intensityScale: Double = 100.0
        static let intensityStep: Double = 1.0
        static let bypassEpsilon: Double = 0.0001
        static let cornerRadius: CGFloat = 5
        static let badgeCornerRadius: CGFloat = 4
        static let bannerPadding: CGFloat = 8
        static let rowSpacing: CGFloat = 8
        static let labelWidth: CGFloat = 88
    }

    @ObservedObject var workspace: VideoWorkspaceState
    let mode: VideoDevelopTab
    let timelineClip: TimelineClip?
    let sourceClip: VideoItem?

    @State private var colorManagementExpanded = true
    @State private var shotMatchExpanded = true
    @State private var primaryWheelsExpanded = true
    @State private var basicExpanded = true
    @State private var effectsExpanded = true
    @State private var denoiseExpanded = true
    @State private var lutExpanded = true
    @State private var cropExpanded = true
    @State private var clipInfoExpanded = true
    @State private var intensityBeforeBypass: Double?

    private var activeGrade: VideoGradeSettings {
        timelineClip?.grade ?? sourceClip?.grade ?? .default
    }

    private var activeCrop: VideoCropSettings {
        timelineClip?.crop ?? .full
    }

    private var activeClipKey: UUID? {
        timelineClip?.id ?? sourceClip?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            if mode == .color {
                colorTabBar
            }

            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    switch mode {
                    case .edit:
                        colorManagementSection
                        lutSection
                        cropSection
                        clipInfoSection
                    case .color:
                        switch workspace.activeColorTab {
                        case .primary:
                            shotMatchSection
                            primaryWheelsSection
                            basicSection
                            effectsSection
                            denoiseSection
                        case .curves:
                            VideoCurvesSectionView(
                                workspace: workspace,
                                curves: activeGrade.curves
                            )
                        case .hsl:
                            VideoHSLSectionView(
                                workspace: workspace,
                                hsl: activeGrade.hsl
                            )
                        case .mask:
                            colorMaskPlaceholderView
                        case .presets:
                            VideoLookPresetsSectionView(workspace: workspace)
                        }
                    case .export:
                        EmptyView()
                    }
                }
            }
        }
        .background(DevelopTheme.panelBackground)
        .onChange(of: activeClipKey) { _, _ in
            intensityBeforeBypass = nil
        }
    }

    private var colorTabBar: some View {
        HStack(spacing: 3) {
            ForEach(VideoColorTab.allCases) { tab in
                colorTabPill(for: tab)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.115))
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundStyle(DevelopTheme.divider),
            alignment: .bottom
        )
    }

    private func colorTabPill(for tab: VideoColorTab) -> some View {
        let isSelected = workspace.activeColorTab == tab
        let bypassStage = tab.bypassStage
        let isBypassed = bypassStage.map { activeGrade.pipelineBypass.contains($0) } ?? false

        return HStack(spacing: 3) {
            if let stage = bypassStage {
                Button {
                    workspace.togglePipelineStageBypass(stage)
                } label: {
                    Circle()
                        .fill(
                            isBypassed
                                ? Color(white: 0.32)
                                : (stage == .mask ? Color.gray.opacity(0.65) : Color.orange)
                        )
                        .frame(width: 6.5, height: 6.5)
                        .frame(width: 11, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isBypassed ? "Enable \(tab.displayName)" : "Bypass \(tab.displayName)")
            }

            Button {
                workspace.activeColorTab = tab
            } label: {
                Text(tab.displayName)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(
                        isSelected
                            ? .white
                            : (isBypassed ? DevelopTheme.labelMuted : DevelopTheme.labelSecondary)
                    )
                    .strikethrough(isBypassed && !isSelected)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .background(
            isSelected
                ? DevelopTheme.accent.opacity(0.28)
                : Color(white: 0.15)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                .stroke(
                    isSelected ? DevelopTheme.accent : DevelopTheme.border.opacity(0.65),
                    lineWidth: isSelected ? 1.1 : 0.8
                )
        )
        .cornerRadius(Layout.badgeCornerRadius)
    }

    private var colorMaskPlaceholderView: some View {
        let isMaskBypassed = activeGrade.pipelineBypass.contains(.mask)
        return VStack(spacing: 10) {
            Spacer(minLength: 36)
            Image(systemName: "circle.dashed.inset.filled")
                .font(.system(size: 28))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("Local Masking")
                .font(DevelopTheme.sectionHeaderFont)
                .foregroundStyle(DevelopTheme.labelPrimary)
            Text("Power windows & AI subject masks are reserved for the next release.")
                .font(.system(size: 11))
                .foregroundStyle(DevelopTheme.labelSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            if isMaskBypassed {
                Text("Mask Stage Bypassed")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.14))
                    .cornerRadius(4)
            }
            Spacer(minLength: 36)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
    }

    // MARK: - Shot Match (Multi-Camera / Multi-Clip Color Matching)

    private var shotMatchTargetCount: Int {
        guard let refID = workspace.shotMatchReference?.clipID else { return 0 }
        if !workspace.selectedTimelineClipIDs.isEmpty {
            return workspace.timeline.v1Clips.filter {
                workspace.selectedTimelineClipIDs.contains($0.id) && $0.id != refID
            }.count
        }
        if let activeID = activeClipKey, activeID != refID {
            return 1
        }
        return 0
    }

    private var shotMatchSection: some View {
        PanelSection(
            title: "Shot Match · 镜头匹配",
            isExpanded: $shotMatchExpanded,
            isModified: workspace.shotMatchReference != nil,
            onReset: { workspace.clearShotMatchReference() }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if let ref = workspace.shotMatchReference {
                    HStack(spacing: 8) {
                        if let thumb = ref.thumbnail {
                            Image(decorative: thumb, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 44, height: 28)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(DevelopTheme.accent.opacity(0.6), lineWidth: 1)
                                )
                        } else {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(DevelopTheme.wellBackground)
                                .frame(width: 44, height: 28)
                                .overlay(
                                    Image(systemName: "film")
                                        .font(.system(size: 11))
                                        .foregroundStyle(DevelopTheme.labelMuted)
                                )
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text("参考镜头")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(DevelopTheme.accent)
                            Text(ref.clipName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(DevelopTheme.labelPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 4)

                        Button {
                            workspace.setActiveClipAsShotMatchReference()
                        } label: {
                            Text("更新")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(workspace.isRunningShotMatch)
                        .help("以当前镜头替换参考镜头")
                    }
                    .padding(6)
                    .background(DevelopTheme.wellBackground)
                    .cornerRadius(Layout.cornerRadius)
                    .overlay(
                        RoundedRectangle(cornerRadius: Layout.cornerRadius)
                            .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                    )

                    HStack(spacing: 6) {
                        Text("匹配强度")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .frame(width: 50, alignment: .leading)
                        Slider(value: $workspace.shotMatchStrength, in: 0.1...1.0, step: 0.05)
                            .controlSize(.mini)
                        Text("\(Int((workspace.shotMatchStrength * 100).rounded()))%")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    Toggle(isOn: $workspace.shotMatchCopyCreativeLook) {
                        Text("同步参考镜头的 LUT / 曲线 / HSL")
                            .font(.system(size: 10.5))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                    let targetCount = shotMatchTargetCount
                    Button {
                        workspace.matchSelectedClipsToShotMatchReference()
                    } label: {
                        HStack(spacing: 6) {
                            if workspace.isRunningShotMatch {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.72)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 11))
                            }
                            Text(
                                targetCount > 1
                                    ? "批量匹配已选 \(targetCount) 个镜头"
                                    : (targetCount == 1 ? "一键匹配当前镜头" : "请切换到其他目标镜头")
                            )
                            .font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(workspace.isRunningShotMatch || targetCount == 0)

                    if let summary = workspace.lastShotMatchSummary {
                        Text(summary)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                } else {
                    Text("将已调好色的主镜头设为参考，即可一键对齐其他机位或 B-Roll 的曝光、白平衡与反差。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        workspace.setActiveClipAsShotMatchReference()
                    } label: {
                        HStack(spacing: 6) {
                            if workspace.isRunningShotMatch {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.72)
                            } else {
                                Image(systemName: "eyedropper.halffull")
                                    .font(.system(size: 11))
                            }
                            Text("将当前镜头设为参考镜头")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(workspace.isRunningShotMatch || activeClipKey == nil)
                }
            }
        }
    }

    // MARK: - Color Management

    private var isColorManagementModified: Bool {
        let g = activeGrade
        let d = VideoGradeSettings.default
        return g.inputSpace != d.inputSpace ||
            g.outputSpace != d.outputSpace ||
            g.toneMapping != d.toneMapping
    }

    private var colorManagementSection: some View {
        PanelSection(
            title: "Color Management",
            isExpanded: $colorManagementExpanded,
            isModified: isColorManagementModified,
            onReset: { workspace.resetActiveColorManagement() }
        ) {
            if let hint = sourceClip?.metadata?.logProfileHint,
               (hint == .canonLog3Probable || hint == .appleLogConfirmed),
               !activeGrade.inputSpace.isLog {
                logSuggestionBanner(for: hint)
            }

            inspectorRow("Input Space") {
                Picker("", selection: Binding(
                    get: { activeGrade.inputSpace },
                    set: { newSpace in
                        workspace.updateActiveTimelineGrade { $0.inputSpace = newSpace }
                    }
                )) {
                    ForEach(VideoInputColorSpace.allCases) { space in
                        Text(space.displayName).tag(space)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            inspectorRow("Output Space") {
                Picker("", selection: Binding(
                    get: { activeGrade.outputSpace },
                    set: { newSpace in
                        workspace.updateActiveTimelineGrade { $0.outputSpace = newSpace }
                    }
                )) {
                    ForEach(VideoOutputColorSpace.allCases) { space in
                        Text(space.displayName).tag(space)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            let rollOffApplicable = activeGrade.inputSpace.isLog &&
                !(activeGrade.lut != nil && activeGrade.lutPlacement == .cameraInput)

            HStack(spacing: Layout.rowSpacing) {
                Text("Highlight Roll-Off")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(rollOffApplicable ? DevelopTheme.labelSecondary : DevelopTheme.labelMuted)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { activeGrade.toneMapping == .softRollOff },
                    set: { enabled in
                        workspace.updateActiveTimelineGrade { $0.toneMapping = enabled ? .softRollOff : .none }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .disabled(!rollOffApplicable)
            }
            .help(
                rollOffApplicable
                    ? "Smooth C2 highlight shoulder above 75% linear for Log inputs"
                    : "Applies when decoding a Log input color space through the CST"
            )
        }
    }

    private func logSuggestionBanner(for hint: LogProfileHint) -> some View {
        let isAppleLog = (hint == .appleLogConfirmed)
        return HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(isAppleLog ? "Apple Log Detected" : "C-Log3 Detected")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Text(isAppleLog ? "10-bit BT.2020 Apple Log profile" : "10-bit 4:2:2 Canon profile")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            Spacer(minLength: 4)
            Button("Apply") {
                workspace.applySuggestedCanonLog3Input()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.mini)
        }
        .padding(Layout.bannerPadding)
        .background(Color.orange.opacity(0.12))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cornerRadius)
                .stroke(Color.orange.opacity(0.38), lineWidth: 1)
        )
        .cornerRadius(Layout.cornerRadius)
    }

    // MARK: - Primary Wheels (3-Way Lift / Gamma / Gain)

    private var primaryWheelsSection: some View {
        PanelSection(
            title: "Primary Wheels",
            isExpanded: $primaryWheelsExpanded,
            isModified: activeGrade.primary.areWheelsModified,
            onReset: { workspace.resetActiveWheels() }
        ) {
            HStack(spacing: 6) {
                DaVinciColorWheelControl(
                    title: "Lift",
                    value: wheelBinding(\.lift)
                )
                DaVinciColorWheelControl(
                    title: "Gamma",
                    value: wheelBinding(\.gamma)
                )
                DaVinciColorWheelControl(
                    title: "Gain",
                    value: wheelBinding(\.gain)
                )
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func wheelBinding(_ keyPath: WritableKeyPath<PrimaryGradeSettings, ColorWheelValue>) -> Binding<ColorWheelValue> {
        Binding(
            get: { activeGrade.primary[keyPath: keyPath] },
            set: { newValue in
                workspace.updateActiveTimelineGrade { $0.primary[keyPath: keyPath] = newValue }
            }
        )
    }

    // MARK: - Basic Primary Grading

    private var basicSection: some View {
        PanelSection(
            title: "Basic",
            isExpanded: $basicExpanded,
            isModified: activeGrade.primary.isBasicModified,
            onReset: { workspace.resetActiveBasic() }
        ) {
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

    // MARK: - Atmospheric Effects (Black Mist Bloom / Grain / Vignette)

    private var effectsSection: some View {
        PanelSection(
            title: "氛围特效",
            isExpanded: $effectsExpanded,
            isModified: !activeGrade.effects.isDefault,
            onReset: {
                workspace.updateActiveTimelineGrade { $0.effects.reset() }
            }
        ) {
            ParameterSlider(
                title: "黑柔高光",
                value: Binding(
                    get: { activeGrade.effects.bloom },
                    set: { val in workspace.updateActiveTimelineGrade { $0.effects.bloom = val } }
                ),
                range: 0...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { workspace.updateActiveTimelineGrade { $0.effects.bloom = 0 } },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "胶片颗粒",
                value: Binding(
                    get: { activeGrade.effects.grain },
                    set: { val in workspace.updateActiveTimelineGrade { $0.effects.grain = val } }
                ),
                range: 0...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { workspace.updateActiveTimelineGrade { $0.effects.grain = 0 } },
                onEditingChanged: { _ in }
            )
            ParameterSlider(
                title: "暗角 / 防暗角",
                value: Binding(
                    get: { activeGrade.effects.vignette },
                    set: { val in workspace.updateActiveTimelineGrade { $0.effects.vignette = val } }
                ),
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onReset: { workspace.updateActiveTimelineGrade { $0.effects.vignette = 0 } },
                onEditingChanged: { _ in }
            )
        }
    }

    private var denoiseSection: some View {
        let denoise = activeGrade.denoise
        let slotStatus = VideoAIDenoiseModelRegistry.shared.slotStatus
        return PanelSection(
            title: "AI 降噪 · Video Denoise",
            isExpanded: $denoiseExpanded,
            isModified: denoise.hasActiveEffect,
            onReset: {
                workspace.updateActiveTimelineGrade { $0.denoise = .default }
                workspace.videoNoiseAnalysis = nil
            }
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        workspace.updateActiveTimelineGrade { g in
                            g.denoise.isEnabled.toggle()
                            if g.denoise.isEnabled && g.denoise.strength < 0.5 {
                                g.denoise.strength = 35.0
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: denoise.isEnabled ? "sparkles" : "sparkle")
                                .font(.system(size: 10))
                            Text(denoise.isEnabled ? "AI 降噪已开启" : "开启 AI 降噪")
                                .font(DevelopTheme.smallActionFont)
                        }
                        .foregroundStyle(denoise.isEnabled ? Color.white : DevelopTheme.labelPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(denoise.isEnabled ? DevelopTheme.accent : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(denoise.isEnabled ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        workspace.analyzeActiveVideoNoise()
                    } label: {
                        HStack(spacing: 4) {
                            if workspace.isAnalyzingVideoNoise {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.65)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 10))
                            }
                            Text(workspace.isAnalyzingVideoNoise ? "评估中…" : "AI 帧噪点评估")
                                .font(DevelopTheme.smallActionFont)
                        }
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(DevelopTheme.border, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(workspace.isAnalyzingVideoNoise)
                }

                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.system(size: 9.5))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text(slotStatus.isReady ? slotStatus.badgeText : "GPU 实时空域 + 时域防闪烁 · CoreML 槽位就绪")
                        .font(.system(size: 10))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .lineLimit(1)
                }

                if let analysis = workspace.videoNoiseAnalysis {
                    HStack(spacing: 6) {
                        Text("噪点等级：\(analysis.severityLabel)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DevelopTheme.accent)
                        Spacer()
                        Text(String(format: "亮度 %.0f · 彩噪 %.0f", analysis.lumaNoiseScore, analysis.chromaNoiseScore))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                }

                ParameterSlider(
                    title: "空域降噪",
                    value: Binding(
                        get: { denoise.strength },
                        set: { val in
                            workspace.updateActiveTimelineGrade { g in
                                g.denoise.strength = val
                                if val > 0.5 && !g.denoise.isEnabled { g.denoise.isEnabled = true }
                            }
                        }
                    ),
                    range: 0...100,
                    defaultValue: 0,
                    step: 1,
                    decimals: 0,
                    onReset: { workspace.updateActiveTimelineGrade { $0.denoise.strength = 0 } },
                    onEditingChanged: { _ in }
                )
                ParameterSlider(
                    title: "时域防闪烁",
                    value: Binding(
                        get: { denoise.temporalStrength },
                        set: { val in workspace.updateActiveTimelineGrade { $0.denoise.temporalStrength = val } }
                    ),
                    range: 0...100,
                    defaultValue: 50,
                    step: 1,
                    decimals: 0,
                    onReset: { workspace.updateActiveTimelineGrade { $0.denoise.temporalStrength = 50 } },
                    onEditingChanged: { _ in }
                )
                ParameterSlider(
                    title: "彩噪抑制",
                    value: Binding(
                        get: { denoise.chromaStrength },
                        set: { val in workspace.updateActiveTimelineGrade { $0.denoise.chromaStrength = val } }
                    ),
                    range: 0...100,
                    defaultValue: 50,
                    step: 1,
                    decimals: 0,
                    onReset: { workspace.updateActiveTimelineGrade { $0.denoise.chromaStrength = 50 } },
                    onEditingChanged: { _ in }
                )
                ParameterSlider(
                    title: "细节保留",
                    value: Binding(
                        get: { denoise.detailPreservation },
                        set: { val in workspace.updateActiveTimelineGrade { $0.denoise.detailPreservation = val } }
                    ),
                    range: 0...100,
                    defaultValue: 65,
                    step: 1,
                    decimals: 0,
                    onReset: { workspace.updateActiveTimelineGrade { $0.denoise.detailPreservation = 65 } },
                    onEditingChanged: { _ in }
                )
            }
        }
    }

    // MARK: - 3D LUT (.cube)

    private var lutSection: some View {
        PanelSection(
            title: "3D LUT (.cube)",
            isExpanded: $lutExpanded,
            isModified: activeGrade.lut != nil,
            onReset: {
                intensityBeforeBypass = nil
                workspace.clearActiveLUT()
            }
        ) {
            HStack(spacing: 6) {
                Button {
                    workspace.chooseLUTViaPanel()
                } label: {
                    Label(
                        activeGrade.lut == nil ? "Load .cube LUT…" : "Replace .cube…",
                        systemImage: "cube"
                    )
                    .font(DevelopTheme.smallActionFont)
                    .frame(maxWidth: .infinity)
                }
                .controlSize(.small)

                if activeGrade.lut != nil {
                    let isBypassed = activeGrade.lutIntensity <= Layout.bypassEpsilon
                    Button {
                        toggleLUTBypass(currentlyBypassed: isBypassed)
                    } label: {
                        Text(isBypassed ? "Bypassed" : "Bypass")
                            .font(DevelopTheme.smallActionFont)
                            .foregroundStyle(isBypassed ? Color.black : DevelopTheme.labelPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(isBypassed ? Color.orange : DevelopTheme.sectionHeaderBackground)
                            .cornerRadius(Layout.badgeCornerRadius)
                    }
                    .buttonStyle(.plain)
                    .help("Bypass 3D LUT without unloading")
                }
            }

            if let lut = activeGrade.lut {
                HStack(spacing: 6) {
                    Image(systemName: "cube.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(DevelopTheme.accent)
                    Text(lut.displayName)
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        intensityBeforeBypass = nil
                        workspace.clearActiveLUT()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear 3D LUT")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(DevelopTheme.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                        .stroke(DevelopTheme.border, lineWidth: 1)
                )
                .cornerRadius(Layout.badgeCornerRadius)

                inspectorRow("Placement") {
                    Picker("", selection: Binding(
                        get: { activeGrade.lutPlacement },
                        set: { newPlacement in
                            workspace.updateActiveTimelineGrade { $0.lutPlacement = newPlacement }
                        }
                    )) {
                        ForEach(LUTPlacement.allCases) { placement in
                            Text(placement.displayName).tag(placement)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                inspectorRow("Interpolation") {
                    Picker("", selection: Binding(
                        get: { activeGrade.lutInterpolation },
                        set: { newInterp in
                            workspace.updateActiveTimelineGrade { $0.lutInterpolation = newInterp }
                        }
                    )) {
                        ForEach(LUTInterpolation.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }

                ParameterSlider(
                    title: "Intensity",
                    value: Binding(
                        get: { activeGrade.lutIntensity * Layout.intensityScale },
                        set: { newPercent in
                            let normalized = min(
                                max(newPercent / Layout.intensityScale, VideoGradeSettings.lutIntensityRange.lowerBound),
                                VideoGradeSettings.lutIntensityRange.upperBound
                            )
                            if normalized > Layout.bypassEpsilon {
                                intensityBeforeBypass = nil
                            }
                            workspace.updateActiveTimelineGrade { $0.lutIntensity = normalized }
                        }
                    ),
                    range: 0...Layout.intensityScale,
                    defaultValue: VideoGradeSettings.defaultLUTIntensity * Layout.intensityScale,
                    step: Layout.intensityStep,
                    decimals: 0,
                    unitSuffix: "%",
                    onReset: {
                        intensityBeforeBypass = nil
                        workspace.updateActiveTimelineGrade {
                            $0.lutIntensity = VideoGradeSettings.defaultLUTIntensity
                        }
                    },
                    onEditingChanged: { _ in }
                )
            }

            if let lutError = workspace.lutErrorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                    Text(lutError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if activeGrade.lut != nil {
                        Button("Clear") {
                            intensityBeforeBypass = nil
                            workspace.clearActiveLUT()
                        }
                        .font(DevelopTheme.smallActionFont)
                        .buttonStyle(.borderless)
                    }
                }
                .padding(Layout.bannerPadding)
                .background(Color.red.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: Layout.cornerRadius)
                        .stroke(Color.red.opacity(0.45), lineWidth: 1)
                )
                .cornerRadius(Layout.cornerRadius)
            }
        }
    }

    private func toggleLUTBypass(currentlyBypassed: Bool) {
        if currentlyBypassed {
            let restored = intensityBeforeBypass ?? VideoGradeSettings.defaultLUTIntensity
            let target = restored > Layout.bypassEpsilon ? restored : VideoGradeSettings.defaultLUTIntensity
            intensityBeforeBypass = nil
            workspace.updateActiveTimelineGrade { $0.lutIntensity = target }
        } else {
            intensityBeforeBypass = activeGrade.lutIntensity
            workspace.updateActiveTimelineGrade { $0.lutIntensity = 0.0 }
        }
    }

    // MARK: - Crop

    private var cropSection: some View {
        PanelSection(
            title: "Crop",
            isExpanded: $cropExpanded,
            isModified: !activeCrop.isDefault,
            onReset: { workspace.resetActiveTimelineCrop() }
        ) {
            HStack(spacing: 6) {
                Button {
                    workspace.toggleCropEditing()
                } label: {
                    Label(
                        workspace.isEditingCrop ? "Done Cropping" : "Edit Crop (C)",
                        systemImage: "crop"
                    )
                    .font(DevelopTheme.smallActionFont)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.borderedProminent)
                .tint(workspace.isEditingCrop ? Color.orange : DevelopTheme.accent)
                .controlSize(.small)

                Button("Reset") {
                    workspace.resetActiveTimelineCrop()
                }
                .font(DevelopTheme.smallActionFont)
                .controlSize(.small)
                .disabled(activeCrop.isDefault)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 5)], spacing: 5) {
                ForEach(VideoCropAspectRatio.allCases) { preset in
                    let isSelected = activeCrop.aspectPreset == preset
                    Button {
                        workspace.applyCropAspectPreset(preset)
                    } label: {
                        Text(preset.displayName)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(isSelected ? DevelopTheme.accent : DevelopTheme.fieldBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: Layout.badgeCornerRadius)
                                    .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                            )
                            .cornerRadius(Layout.badgeCornerRadius)
                    }
                    .buttonStyle(.plain)
                }
            }

            ParameterSlider(
                title: "Left",
                value: cropEdgeBinding(
                    get: { activeCrop.leftInset * 100.0 },
                    set: { pct, commit in
                        let newLeft = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.rightInset - VideoCropSettings.minimumExtent))
                        let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - newLeft - activeCrop.rightInset)
                        let updated = VideoCropSettings(
                            minX: newLeft,
                            minY: activeCrop.minY,
                            width: newWidth,
                            height: activeCrop.height,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newWidth = max(VideoCropSettings.minimumExtent, activeCrop.minX + activeCrop.width)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: 0, minY: activeCrop.minY, width: newWidth, height: activeCrop.height, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Right",
                value: cropEdgeBinding(
                    get: { activeCrop.rightInset * 100.0 },
                    set: { pct, commit in
                        let newRight = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.leftInset - VideoCropSettings.minimumExtent))
                        let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.leftInset - newRight)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: activeCrop.minY,
                            width: newWidth,
                            height: activeCrop.height,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newWidth = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.minX)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: activeCrop.minY, width: newWidth, height: activeCrop.height, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Top",
                value: cropEdgeBinding(
                    get: { activeCrop.topInset * 100.0 },
                    set: { pct, commit in
                        let newTop = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.bottomInset - VideoCropSettings.minimumExtent))
                        let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - newTop - activeCrop.bottomInset)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: newTop,
                            width: activeCrop.width,
                            height: newHeight,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newHeight = max(VideoCropSettings.minimumExtent, activeCrop.minY + activeCrop.height)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: 0, width: activeCrop.width, height: newHeight, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )

            ParameterSlider(
                title: "Bottom",
                value: cropEdgeBinding(
                    get: { activeCrop.bottomInset * 100.0 },
                    set: { pct, commit in
                        let newBottom = min(max(pct / 100.0, 0), max(0, 1.0 - activeCrop.topInset - VideoCropSettings.minimumExtent))
                        let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.topInset - newBottom)
                        let updated = VideoCropSettings(
                            minX: activeCrop.minX,
                            minY: activeCrop.minY,
                            width: activeCrop.width,
                            height: newHeight,
                            aspectPreset: .free
                        )
                        workspace.updateActiveTimelineCrop(updated, commitUndo: commit)
                    }
                ),
                range: 0...45,
                defaultValue: 0,
                step: 0.5,
                decimals: 1,
                unitSuffix: "%",
                onReset: {
                    let newHeight = max(VideoCropSettings.minimumExtent, 1.0 - activeCrop.minY)
                    workspace.updateActiveTimelineCrop(
                        VideoCropSettings(minX: activeCrop.minX, minY: activeCrop.minY, width: activeCrop.width, height: newHeight, aspectPreset: .free),
                        commitUndo: true
                    )
                },
                onEditingChanged: { editing in
                    if !editing {
                        workspace.updateActiveTimelineCrop(activeCrop, commitUndo: true)
                    }
                }
            )
        }
    }

    private func cropEdgeBinding(
        get: @escaping () -> Double,
        set: @escaping (Double, Bool) -> Void
    ) -> Binding<Double> {
        Binding(
            get: get,
            set: { set($0, false) }
        )
    }

    // MARK: - Clip Info

    private var clipInfoSection: some View {
        PanelSection(
            title: "Clip Info",
            isExpanded: $clipInfoExpanded
        ) {
            infoRow("File", value: sourceClip?.filename ?? "—")

            if let meta = sourceClip?.metadata {
                infoRow("Resolution", value: "\(meta.pixelWidth) × \(meta.pixelHeight)")
                infoRow("Codec", value: VideoMetadataDisplay.codecSummary(meta))
                infoRow("Frame Rate", value: VideoMetadataDisplay.fpsLabel(meta.nominalFrameRate))
                infoRow("Duration", value: VideoMetadataDisplay.shortDuration(meta.durationSeconds))

                if let camera = VideoMetadataDisplay.cameraLabel(meta) {
                    infoRow("Camera", value: camera)
                }
                if let logLabel = meta.logProfileHint.badgeText {
                    infoRow("Log Profile", value: logLabel)
                }
                if let colorTag = VideoMetadataDisplay.colorTagSummary(meta) {
                    infoRow("Color Tags", value: colorTag)
                }
                if let bytes = meta.fileSizeBytes {
                    infoRow("Size", value: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                }
            } else {
                Text("Reading clip metadata…")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
        }
    }

    private func inspectorRow<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: Layout.rowSpacing) {
            Text(title)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .frame(width: Layout.labelWidth, alignment: .leading)
                .lineLimit(1)
            content()
        }
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Layout.rowSpacing) {
            Text(title)
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)
                .frame(width: Layout.labelWidth, alignment: .leading)
            Spacer(minLength: 4)
            Text(value)
                .font(DevelopTheme.valueFont)
                .foregroundStyle(DevelopTheme.labelPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

struct DaVinciColorWheelControl: View {
    private enum Layout {
        static let defaultWheelDiameter: CGFloat = 74
        static let puckDiameter: CGFloat = 10
        static let masterTrackHeight: CGFloat = 14
        static let masterThumbWidth: CGFloat = 8
        static let masterThumbHeight: CGFloat = 12
    }

    let title: String
    @Binding var value: ColorWheelValue
    var wheelDiameter: CGFloat = Layout.defaultWheelDiameter

    var body: some View {
        VStack(spacing: 5) {
            Text(title)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(value.isZero ? DevelopTheme.labelSecondary : DevelopTheme.labelPrimary)

            wheelDisc
            masterSlider

            Text(String(format: "%+.2f", value.master))
                .font(DevelopTheme.valueFont)
                .foregroundStyle(abs(value.master) > 0.001 ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity)
    }

    private var wheelDisc: some View {
        let radius = wheelDiameter * 0.5
        let puckTravelRadius = radius - Layout.puckDiameter * 0.5 - 2
        let offset = value.wheelOffset
        let puckX = CGFloat(offset.x) * puckTravelRadius
        let puckY = CGFloat(offset.y) * puckTravelRadius

        return ZStack {
            Circle()
                .fill(
                    AngularGradient(
                        gradient: Gradient(colors: [
                            Color(red: 1, green: 0, blue: 0),
                            Color(red: 1, green: 1, blue: 0),
                            Color(red: 0, green: 1, blue: 0),
                            Color(red: 0, green: 1, blue: 1),
                            Color(red: 0, green: 0, blue: 1),
                            Color(red: 1, green: 0, blue: 1),
                            Color(red: 1, green: 0, blue: 0)
                        ]),
                        center: .center
                    )
                )
                .overlay(
                    RadialGradient(
                        gradient: Gradient(colors: [
                            Color.white.opacity(0.92),
                            Color.white.opacity(0.35),
                            Color.clear
                        ]),
                        center: .center,
                        startRadius: 0,
                        endRadius: radius
                    )
                )
                .overlay(Color.black.opacity(0.18))
                .clipShape(Circle())

            Path { path in
                path.move(to: CGPoint(x: radius, y: 4))
                path.addLine(to: CGPoint(x: radius, y: wheelDiameter - 4))
                path.move(to: CGPoint(x: 4, y: radius))
                path.addLine(to: CGPoint(x: wheelDiameter - 4, y: radius))
            }
            .stroke(Color.black.opacity(0.28), lineWidth: 0.75)

            Circle()
                .strokeBorder(DevelopTheme.border, lineWidth: 1)

            Circle()
                .fill(Color.white)
                .frame(width: Layout.puckDiameter, height: Layout.puckDiameter)
                .overlay(Circle().stroke(Color.black.opacity(0.85), lineWidth: 1.5))
                .shadow(color: Color.black.opacity(0.5), radius: 1.5)
                .offset(x: puckX, y: puckY)
        }
        .frame(width: wheelDiameter, height: wheelDiameter)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    let dx = (drag.location.x - radius) / max(puckTravelRadius, 1)
                    let dy = (drag.location.y - radius) / max(puckTravelRadius, 1)
                    var updated = value
                    updated.setWheelOffset(x: dx, y: dy)
                    value = updated
                }
        )
        .onTapGesture(count: 2) {
            var updated = value
            updated.resetRGB()
            value = updated
        }
        .help("Drag to adjust \(title) tint; double-click to reset RGB")
    }

    private var masterSlider: some View {
        let masterBinding = Binding<Double>(
            get: { value.master },
            set: { newMaster in
                let clamped = min(
                    max(newMaster, ColorWheelValue.valueRange.lowerBound),
                    ColorWheelValue.valueRange.upperBound
                )
                var updated = value
                updated.master = clamped
                value = updated
            }
        )

        return GeometryReader { geo in
            let trackW = max(geo.size.width, 1)
            let normalized = (value.master - ColorWheelValue.valueRange.lowerBound) /
                (ColorWheelValue.valueRange.upperBound - ColorWheelValue.valueRange.lowerBound)
            let clampedNorm = min(max(normalized, 0), 1)
            let thumbX = clampedNorm * (trackW - Layout.masterThumbWidth)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.10), Color(white: 0.42), Color(white: 0.85)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 5)

                Rectangle()
                    .fill(Color.white.opacity(0.5))
                    .frame(width: 1, height: 8)
                    .position(x: trackW * 0.5, y: Layout.masterTrackHeight * 0.5)

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(white: 0.92))
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.black.opacity(0.75), lineWidth: 1)
                    )
                    .frame(width: Layout.masterThumbWidth, height: Layout.masterThumbHeight)
                    .offset(x: thumbX)
            }
            .frame(height: Layout.masterTrackHeight)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        TrackpadScrubRouter.shared.endActiveScrubIfNeeded()
                        let frac = min(max(drag.location.x / trackW, 0), 1)
                        let newMaster = ColorWheelValue.valueRange.lowerBound +
                            frac * (ColorWheelValue.valueRange.upperBound - ColorWheelValue.valueRange.lowerBound)
                        var updated = value
                        updated.master = abs(newMaster) < 0.025 ? 0 : newMaster
                        value = updated
                    }
            )
            .onTapGesture(count: 2) {
                var updated = value
                updated.master = 0
                value = updated
            }
        }
        .frame(width: wheelDiameter, height: Layout.masterTrackHeight)
        .trackpadHorizontalScrub(
            value: masterBinding,
            in: ColorWheelValue.valueRange,
            step: 0.01,
            fullRangePoints: 260.0
        )
        .help("\(title) master luminance; double-click to reset")
    }
}

/// Shared video metadata formatting helpers used across `VideoLibraryView`, `VideoDevelopView`,
/// `VideoColorPanelView`, and `VideoClipsStripView`.
enum VideoMetadataDisplay {
    private static let secondsPerMinute = 60
    private static let secondsPerHour = 3600

    static func codecSummary(_ meta: VideoAssetMetadata) -> String {
        var parts = [meta.codecDisplayName]
        if let bitDepth = meta.bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if let chroma = meta.chromaSubsampling {
            parts.append(chroma.rawValue)
        }
        return parts.joined(separator: " ")
    }

    static func fpsLabel(_ fps: Double) -> String {
        guard fps.isFinite, fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    static func shortDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let totalSeconds = Int(seconds.rounded(.down))
        let hours = totalSeconds / secondsPerHour
        let minutes = (totalSeconds % secondsPerHour) / secondsPerMinute
        let secs = totalSeconds % secondsPerMinute
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    @MainActor
    static func smpteTimecode(seconds: Double, fps: Double) -> String {
        let safeFPS = (fps.isFinite && fps > 0) ? fps : VideoPlayerController.defaultFrameRate
        let nominalFPS = max(1, Int(safeFPS.rounded()))
        let clampedSeconds = (seconds.isFinite && seconds >= 0) ? seconds : 0
        let totalFrames = max(0, Int((clampedSeconds * safeFPS).rounded(.down)))
        let frames = totalFrames % nominalFPS
        let totalWholeSeconds = totalFrames / nominalFPS
        let secs = totalWholeSeconds % secondsPerMinute
        let mins = (totalWholeSeconds / secondsPerMinute) % secondsPerMinute
        let hours = totalWholeSeconds / secondsPerHour
        return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
    }

    static func cameraLabel(_ meta: VideoAssetMetadata) -> String? {
        let components = [meta.cameraMake, meta.cameraModel]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: " ")
    }

    static func colorTagSummary(_ meta: VideoAssetMetadata) -> String? {
        let components = [meta.colorPrimaries, meta.transferFunction, meta.ycbcrMatrix]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return components.isEmpty ? nil : components.joined(separator: " / ")
    }
}
