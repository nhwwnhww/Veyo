import DevelopPanels
import EditEngine
import SwiftUI

/// Collapsible Look Presets library & inline Smart Auto-Grade workflow inside Video Develop `Color` mode.
/// Switching into Smart Grade mode replaces the full panel with a top-to-bottom 2-layer workflow:
/// Scene Detection (with manual override) -> Step 1 Primary Auto-Balance -> Step 2 Film Look.
struct VideoLookPresetsSectionView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    @AppStorage("veyo.video.lookPresetIntensity") private var intensity: Double = 1.0
    @AppStorage("veyo.video.lookPresetPreserveBalance") private var preserveBalance: Bool = true

    // Presets library state
    @State private var isAddingPreset = false
    @State private var newPresetName = ""
    @State private var renamingPresetID: UUID?
    @State private var renameDraft = ""
    @State private var hoveredPresetID: UUID?

    // Inline Smart Auto-Grade workflow state
    @State private var isSmartMode = false
    @State private var enableBalance = true
    @State private var balanceIntensity: Double = 1.0
    @State private var selectedSmartPresetID: UUID? = nil
    @State private var lookIntensity: Double = 0.70
    @State private var showAllBuiltInLooks = false
    @State private var isComparingOriginal = false
    @State private var syncedAnalysisKey: String? = nil

    private static let smartSessionPreviewToken = UUID(uuidString: "B0100001-0000-4000-8000-000000000099") ?? UUID()

    private var activeClipTargetID: UUID? {
        (workspace.activeTimelineClip ?? workspace.playingTimelineClip)?.id ?? workspace.activeVideo?.id
    }

    private var currentSmartAnalysis: VideoSmartGradeAnalysis? {
        guard let analysis = workspace.smartGradeAnalysis,
              let targetID = activeClipTargetID,
              analysis.clipID == targetID else {
            return nil
        }
        return analysis
    }

    private var selectedSmartPreset: VideoLookPreset? {
        guard let id = selectedSmartPresetID else { return nil }
        return workspace.lookPresets.first(where: { $0.id == id })
            ?? VideoLookPresetStore.builtInPresets.first(where: { $0.id == id })
    }

    var body: some View {
        Group {
            if isSmartMode {
                smartGradeWorkspaceView
            } else {
                presetsLibraryView
            }
        }
        .padding(12)
        .onChange(of: currentSmartAnalysis) { _, newAnalysis in
            guard isSmartMode, let newAnalysis else { return }
            let key = "\(newAnalysis.clipID.uuidString)-\(newAnalysis.sceneTag.rawValue)"
            if syncedAnalysisKey != key {
                syncedAnalysisKey = key
                if let top = newAnalysis.proposals.first {
                    selectedSmartPresetID = top.presetID
                    lookIntensity = top.recommendedIntensity
                } else {
                    selectedSmartPresetID = nil
                }
            }
            pushLiveSmartPreview()
        }
        .onChange(of: activeClipTargetID) { _, newClipID in
            guard isSmartMode else { return }
            syncedAnalysisKey = nil
            if newClipID != nil {
                workspace.analyzeActiveClipForSmartGrade()
            } else {
                workspace.endLookPresetPreview()
            }
        }
        .onChange(of: enableBalance) { _, _ in pushLiveSmartPreview() }
        .onChange(of: balanceIntensity) { _, _ in pushLiveSmartPreview() }
        .onChange(of: selectedSmartPresetID) { _, _ in pushLiveSmartPreview() }
        .onChange(of: lookIntensity) { _, _ in pushLiveSmartPreview() }
        .onChange(of: isComparingOriginal) { _, _ in pushLiveSmartPreview() }
        .onDisappear {
            hoveredPresetID = nil
            isComparingOriginal = false
            workspace.endLookPresetPreview()
        }
    }

    // MARK: - Mode 1: Standard Look Presets Library

    private var presetsLibraryView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Look Presets")
                    .font(DevelopTheme.sectionHeaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)

                Spacer()

                Button {
                    enterSmartMode()
                } label: {
                    Label("智能调色", systemImage: "wand.and.stars")
                        .font(DevelopTheme.smallActionFont)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(activeClipTargetID == nil)
                .help("进入智能调色向导（场景识别 · 一级平衡 · 胶片风格）")

                Button {
                    newPresetName = "Look \(workspace.lookPresets.filter { !$0.isBuiltIn }.count + 1)"
                    isAddingPreset = true
                } label: {
                    Image(systemName: "plus")
                        .font(DevelopTheme.smallActionFont)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("将当前调色保存为自定义预设")
            }

            if isAddingPreset {
                HStack(spacing: 5) {
                    TextField("Preset name", text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit {
                            commitSavePreset()
                        }

                    Button("Save") {
                        commitSavePreset()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Cancel") {
                        isAddingPreset = false
                    }
                    .controlSize(.small)
                }
            }

            // Look blend controls: Intensity (0%–100%) + Preserve Exposure & WB toggle
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("Intensity")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)

                    Slider(value: $intensity, in: 0.0...1.0, step: 0.05)
                        .controlSize(.mini)

                    Text("\(Int((intensity * 100.0).rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .frame(width: 34, alignment: .trailing)
                        .onTapGesture(count: 2) {
                            intensity = 1.0
                        }
                        .help("双击重置为 100%")
                }

                Toggle(isOn: $preserveBalance) {
                    Text("保留当前曝光与白平衡")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help("开启后套用预设时不会覆盖当前片段已调好的 Exposure / Temperature / Tint")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(DevelopTheme.fieldBackground.opacity(0.65))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(5)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 5)], spacing: 5) {
                ForEach(workspace.lookPresets) { preset in
                    if renamingPresetID == preset.id {
                        HStack(spacing: 4) {
                            TextField("Name", text: $renameDraft)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.mini)
                                .onSubmit {
                                    commitRename(preset.id)
                                }
                            Button {
                                commitRename(preset.id)
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(4)
                        .background(DevelopTheme.fieldBackground)
                        .cornerRadius(4)
                    } else {
                        presetCard(for: preset)
                    }
                }
            }
        }
    }

    // MARK: - Mode 2: Full-Panel Smart Auto-Grade Workflow

    private var smartGradeWorkspaceView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top bar: Back to Presets | Title | Re-analyze
            HStack(spacing: 6) {
                Button {
                    exitSmartMode(discardPreview: true)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text("预设库")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                HStack(spacing: 4) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DevelopTheme.accent)
                    Text("智能调色")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                }

                Spacer()

                Button {
                    syncedAnalysisKey = nil
                    workspace.analyzeActiveClipForSmartGrade()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(workspace.isAnalyzingSmartGrade || activeClipTargetID == nil)
                .help("重新抽取关键帧分析")
            }

            if workspace.isAnalyzingSmartGrade {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在抽取关键帧并分析光影与场景…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
                .background(DevelopTheme.fieldBackground.opacity(0.45))
                .cornerRadius(6)
            } else if let analysis = currentSmartAnalysis {
                // Section 0: Scene detection & manual override
                smartSceneOverrideCard(analysis: analysis)

                // Section 1: Step 1 · Primary Auto-Balance
                smartStep1BalanceCard(analysis: analysis)

                // Section 2: Step 2 · Film Look Filter
                smartStep2FilmLookCard(analysis: analysis)

                // Footer: Press-and-hold Before/After + Cancel + Apply
                smartFooterBar(analysis: analysis)
            } else {
                VStack(spacing: 8) {
                    Text("当前没有可分析的视频片段")
                        .font(.system(size: 10.5))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    Button("开始分析") {
                        workspace.analyzeActiveClipForSmartGrade()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(activeClipTargetID == nil)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            }
        }
    }

    @ViewBuilder
    private func smartSceneOverrideCard(analysis: VideoSmartGradeAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("场景识别")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)

                Text(analysis.sceneTag == analysis.detectedSceneTag ? "AI 识别" : "已手动切换")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(analysis.sceneTag == analysis.detectedSceneTag ? DevelopTheme.accent : Color.orange)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background((analysis.sceneTag == analysis.detectedSceneTag ? DevelopTheme.accent : Color.orange).opacity(0.15))
                    .cornerRadius(3)

                Spacer()

                if analysis.sceneTag != analysis.detectedSceneTag {
                    Button("恢复 AI") {
                        workspace.reevaluateSmartGrade(sceneOverride: nil)
                    }
                    .font(.system(size: 9.5))
                    .buttonStyle(.borderless)
                    .foregroundStyle(DevelopTheme.accent)
                }
            }

            // 4x2 manual scene selector grid
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4),
                spacing: 4
            ) {
                ForEach(VideoSmartSceneTag.allCases) { tag in
                    let isSelected = analysis.sceneTag == tag
                    let isAI = analysis.detectedSceneTag == tag
                    Button {
                        workspace.reevaluateSmartGrade(sceneOverride: tag == analysis.detectedSceneTag ? nil : tag)
                    } label: {
                        HStack(spacing: 2.5) {
                            if isAI {
                                Circle()
                                    .fill(isSelected ? Color.white : DevelopTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                            Text(tag.shortName)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .foregroundStyle(isSelected ? Color.white : DevelopTheme.labelPrimary)
                        .background(isSelected ? DevelopTheme.accent : DevelopTheme.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                        )
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help(isAI ? "\(tag.displayName)（AI 自动识别）" : "手动切换为「\(tag.displayName)」并重算推荐")
                }
            }

            // Compact tonal diagnosis line
            HStack(spacing: 4) {
                ForEach(analysis.diagnosisTags, id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 9))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(DevelopTheme.fieldBackground)
                        .cornerRadius(3)
                }
                Spacer(minLength: 0)
            }

            if let warning = analysis.lightingVarianceWarning {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.orange)
                        .padding(.top, 1)
                    Text(warning)
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color.orange.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(8)
        .background(DevelopTheme.fieldBackground.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(6)
    }

    @ViewBuilder
    private func smartStep1BalanceCard(analysis: VideoSmartGradeAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                stepBadge("1")

                VStack(alignment: .leading, spacing: 1) {
                    Text("一级自动平衡")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Text("先光后色 · 展开动态范围与暗部去偏")
                        .font(.system(size: 9))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }

                Spacer()

                Toggle("", isOn: $enableBalance)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            // Transparent parameter summary chips
            HStack(spacing: 4) {
                ForEach(analysis.balanceSummaryTags, id: \.self) { item in
                    Text(item)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(enableBalance ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary.opacity(0.6))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.fieldBackground)
                        .cornerRadius(3)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Text("平衡强度")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Slider(value: $balanceIntensity, in: 0.0...1.0, step: 0.05)
                    .controlSize(.mini)
                    .disabled(!enableBalance)

                Text("\(Int((balanceIntensity * 100.0).rounded()))%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(enableBalance ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                    .frame(width: 34, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        if enableBalance { balanceIntensity = 1.0 }
                    }
            }
            .opacity(enableBalance ? 1.0 : 0.45)
        }
        .padding(8)
        .background(DevelopTheme.fieldBackground.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(enableBalance ? DevelopTheme.accent.opacity(0.45) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(6)
    }

    @ViewBuilder
    private func smartStep2FilmLookCard(analysis: VideoSmartGradeAnalysis) -> some View {
        let recommendedIDs = Set(analysis.proposals.compactMap(\.presetID))
        let extraBuiltIns = VideoLookPresetStore.builtInPresets.filter { !recommendedIDs.contains($0.id) }

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                stepBadge("2")

                VStack(alignment: .leading, spacing: 1) {
                    Text("胶片风格滤镜")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Text("叠加在一级平衡之上，互不覆盖")
                        .font(.system(size: 9))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }

                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                // Option 0: No film look (Balance only)
                let isNoneSelected = selectedSmartPresetID == nil
                Button {
                    selectedSmartPresetID = nil
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isNoneSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 10))
                            .foregroundStyle(isNoneSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                        Text("无风格（仅保留一级平衡）")
                            .font(.system(size: 10.5, weight: isNoneSelected ? .semibold : .regular))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isNoneSelected ? DevelopTheme.accent.opacity(0.14) : DevelopTheme.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5)
                            .stroke(isNoneSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isNoneSelected ? 1.2 : 1)
                    )
                    .cornerRadius(4.5)
                }
                .buttonStyle(.plain)

                // Top 3 recommended looks for current scene
                ForEach(Array(analysis.proposals.enumerated()), id: \.element.id) { index, proposal in
                    let isSelected = selectedSmartPresetID == proposal.presetID
                    let recPct = Int((proposal.recommendedIntensity * 100.0).rounded())

                    Button {
                        selectedSmartPresetID = proposal.presetID
                        lookIntensity = proposal.recommendedIntensity
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                swatchDots(hexes: proposal.swatchHexes)

                                Text(proposal.title)
                                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(DevelopTheme.labelPrimary)
                                    .lineLimit(1)

                                if index == 0 {
                                    Text("推荐")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(DevelopTheme.accent)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(DevelopTheme.accent.opacity(0.16))
                                        .cornerRadius(3)
                                }

                                Spacer(minLength: 4)

                                Text("建议 \(recPct)%")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(DevelopTheme.labelSecondary)
                            }

                            Text(proposal.subtitle)
                                .font(.system(size: 9))
                                .foregroundStyle(DevelopTheme.labelSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isSelected ? DevelopTheme.accent.opacity(0.14) : DevelopTheme.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5)
                                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 1.2 : 1)
                        )
                        .cornerRadius(4.5)
                    }
                    .buttonStyle(.plain)
                }

                // Expandable extra built-in looks
                if !extraBuiltIns.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showAllBuiltInLooks.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showAllBuiltInLooks ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text(showAllBuiltInLooks ? "收起其他胶片" : "展开其他内置胶片 (\(extraBuiltIns.count))")
                                .font(.system(size: 9.5))
                        }
                        .foregroundStyle(DevelopTheme.labelSecondary)
                        .padding(.top, 2)
                    }
                    .buttonStyle(.plain)

                    if showAllBuiltInLooks {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 4)], spacing: 4) {
                            ForEach(extraBuiltIns) { preset in
                                let isSelected = selectedSmartPresetID == preset.id
                                Button {
                                    selectedSmartPresetID = preset.id
                                    lookIntensity = 0.70
                                } label: {
                                    HStack(spacing: 4) {
                                        presetSwatchView(for: preset)
                                        Text(preset.name)
                                            .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                            .foregroundStyle(DevelopTheme.labelPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4.5)
                                    .background(isSelected ? DevelopTheme.accent.opacity(0.14) : DevelopTheme.fieldBackground)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 1.2 : 1)
                                    )
                                    .cornerRadius(4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Independent Film Look intensity slider
            HStack(spacing: 6) {
                Text("风格强度")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Slider(value: $lookIntensity, in: 0.0...1.0, step: 0.05)
                    .controlSize(.mini)
                    .disabled(selectedSmartPresetID == nil)

                Text("\(Int((lookIntensity * 100.0).rounded()))%")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(selectedSmartPresetID != nil ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                    .frame(width: 34, alignment: .trailing)
                    .onTapGesture(count: 2) {
                        if selectedSmartPresetID != nil { lookIntensity = 0.70 }
                    }
            }
            .opacity(selectedSmartPresetID != nil ? 1.0 : 0.45)
        }
        .padding(8)
        .background(DevelopTheme.fieldBackground.opacity(0.45))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(selectedSmartPresetID != nil ? DevelopTheme.accent.opacity(0.45) : DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(6)
    }

    @ViewBuilder
    private func smartFooterBar(analysis: VideoSmartGradeAnalysis) -> some View {
        HStack(spacing: 6) {
            // Press-and-hold Before/After compare button
            HStack(spacing: 4) {
                Image(systemName: isComparingOriginal ? "eye.slash" : "eye")
                    .font(.system(size: 10))
                Text(isComparingOriginal ? "原片" : "按住对比")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(isComparingOriginal ? Color.white : DevelopTheme.labelPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isComparingOriginal ? Color.orange : DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 4.5)
                    .stroke(isComparingOriginal ? Color.orange : DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(4.5)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !isComparingOriginal {
                            isComparingOriginal = true
                        }
                    }
                    .onEnded { _ in
                        isComparingOriginal = false
                    }
            )
            .help("按住查看未调色原片，松开恢复实时预览")

            Spacer()

            Button("取消") {
                exitSmartMode(discardPreview: true)
            }
            .controlSize(.small)

            Button("应用") {
                commitSmartGrade(analysis: analysis)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!enableBalance && selectedSmartPresetID == nil)
        }
    }

    @ViewBuilder
    private func stepBadge(_ number: String) -> some View {
        Text(number)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(Color.white)
            .frame(width: 16, height: 16)
            .background(DevelopTheme.accent)
            .clipShape(Circle())
    }

    // MARK: - Smart Mode Lifecycle & Live Preview

    private func enterSmartMode() {
        isAddingPreset = false
        renamingPresetID = nil
        hoveredPresetID = nil
        enableBalance = true
        balanceIntensity = 1.0
        showAllBuiltInLooks = false
        isComparingOriginal = false
        isSmartMode = true

        if let existing = currentSmartAnalysis {
            let key = "\(existing.clipID.uuidString)-\(existing.sceneTag.rawValue)"
            syncedAnalysisKey = key
            if let top = existing.proposals.first {
                selectedSmartPresetID = top.presetID
                lookIntensity = top.recommendedIntensity
            } else {
                selectedSmartPresetID = nil
            }
            pushLiveSmartPreview()
        } else {
            syncedAnalysisKey = nil
            workspace.analyzeActiveClipForSmartGrade()
        }
    }

    private func exitSmartMode(discardPreview: Bool) {
        isComparingOriginal = false
        isSmartMode = false
        if discardPreview {
            workspace.endLookPresetPreview()
        }
    }

    private func pushLiveSmartPreview() {
        guard isSmartMode, let analysis = currentSmartAnalysis else { return }
        if isComparingOriginal {
            workspace.previewSmartGrade(analysis.baseGrade, token: Self.smartSessionPreviewToken)
            return
        }
        let composed = VideoSmartGradePredictor.composeGrade(
            analysis: analysis,
            enableBalance: enableBalance,
            balanceIntensity: balanceIntensity,
            selectedPreset: selectedSmartPreset,
            lookIntensity: lookIntensity
        )
        workspace.previewSmartGrade(composed, token: Self.smartSessionPreviewToken)
    }

    private func commitSmartGrade(analysis: VideoSmartGradeAnalysis) {
        let composed = VideoSmartGradePredictor.composeGrade(
            analysis: analysis,
            enableBalance: enableBalance,
            balanceIntensity: balanceIntensity,
            selectedPreset: selectedSmartPreset,
            lookIntensity: lookIntensity
        )
        let label: String
        if let preset = selectedSmartPreset {
            let pct = Int((lookIntensity * 100.0).rounded())
            label = enableBalance ? "一级平衡 + \(preset.name) \(pct)%" : "\(preset.name) \(pct)%"
        } else {
            label = "一级自动平衡"
        }
        workspace.applySmartGrade(composed, label: label)
        exitSmartMode(discardPreview: false)
    }

    // MARK: - Preset Cards

    @ViewBuilder
    private func presetCard(for preset: VideoLookPreset) -> some View {
        let isHovered = hoveredPresetID == preset.id
        Button {
            workspace.applyLookPreset(
                preset,
                intensity: intensity,
                preserveBalance: preserveBalance
            )
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    presetSwatchView(for: preset)

                    Text(preset.name)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 2)
                }

                if let category = preset.category, !category.isEmpty {
                    Text(category)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(isHovered ? DevelopTheme.accent : DevelopTheme.labelSecondary.opacity(0.85))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isHovered ? DevelopTheme.fieldBackground.opacity(0.95) : DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(isHovered ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isHovered ? 1.2 : 1)
            )
            .cornerRadius(5)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredPresetID = preset.id
                workspace.previewLookPreset(
                    preset,
                    intensity: intensity,
                    preserveBalance: preserveBalance
                )
            } else {
                if hoveredPresetID == preset.id {
                    hoveredPresetID = nil
                }
                workspace.endLookPresetPreview(for: preset.id)
            }
        }
        .contextMenu {
            Button("Apply Look (\(Int((intensity * 100.0).rounded()))%)") {
                workspace.applyLookPreset(
                    preset,
                    intensity: intensity,
                    preserveBalance: preserveBalance
                )
            }
            if intensity < 0.99 {
                Button("Apply Look at 100%") {
                    workspace.applyLookPreset(
                        preset,
                        intensity: 1.0,
                        preserveBalance: preserveBalance
                    )
                }
            }
            if !preset.isBuiltIn {
                Divider()
                Button("Rename") {
                    renameDraft = preset.name
                    renamingPresetID = preset.id
                }
                Button("Delete Preset", role: .destructive) {
                    workspace.deleteLookPreset(id: preset.id)
                }
            }
        }
        .help(helpText(for: preset))
    }

    @ViewBuilder
    private func presetSwatchView(for preset: VideoLookPreset) -> some View {
        if let hexes = preset.swatchHexes, !hexes.isEmpty {
            swatchDots(hexes: hexes)
        } else {
            Image(systemName: preset.isBuiltIn ? "sparkles" : "slider.horizontal.3")
                .font(.system(size: 9.5))
                .foregroundStyle(preset.isBuiltIn ? Color.orange : DevelopTheme.accent)
        }
    }

    @ViewBuilder
    private func swatchDots(hexes: [String]) -> some View {
        HStack(spacing: -2.5) {
            ForEach(Array(hexes.prefix(3).enumerated()), id: \.offset) { _, hex in
                Circle()
                    .fill(Self.color(fromHex: hex))
                    .frame(width: 7.5, height: 7.5)
                    .overlay(
                        Circle()
                            .stroke(Color.black.opacity(0.35), lineWidth: 0.6)
                    )
            }
        }
    }

    private func helpText(for preset: VideoLookPreset) -> String {
        if let summary = preset.summary, !summary.isEmpty {
            return "\(summary)（悬停实时预览 · 点击应用）"
        }
        return preset.isBuiltIn
            ? "Built-in Look · 悬停实时预览，点击应用"
            : "User Preset · 悬停实时预览，右键可重命名/删除"
    }

    private static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return .gray
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private func commitSavePreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        workspace.saveCurrentGradeAsPreset(name: trimmed)
        isAddingPreset = false
    }

    private func commitRename(_ id: UUID) {
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        renamingPresetID = nil
        guard !trimmed.isEmpty else { return }
        workspace.renameLookPreset(id: id, newName: trimmed)
    }
}
