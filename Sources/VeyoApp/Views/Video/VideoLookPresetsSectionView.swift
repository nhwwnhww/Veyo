import DevelopPanels
import EditEngine
import SwiftUI

/// Collapsible Look Presets & Smart Auto-Grade library inside Video Develop `Color` mode.
/// Presets are stored as JSON files under `~/Library/Application Support/Veyo/VideoPresets/`
/// and preserve each clip's Input/Output CST (and optionally exposure/WB) when applied.
struct VideoLookPresetsSectionView: View {
    @ObservedObject var workspace: VideoWorkspaceState

    @AppStorage("veyo.video.lookPresetIntensity") private var intensity: Double = 1.0
    @AppStorage("veyo.video.lookPresetPreserveBalance") private var preserveBalance: Bool = true

    @State private var isAddingPreset = false
    @State private var newPresetName = ""
    @State private var renamingPresetID: UUID?
    @State private var renameDraft = ""
    @State private var hoveredPresetID: UUID?
    @State private var hoveredSmartID: UUID?

    private static let balancePreviewToken = UUID(uuidString: "B0100001-0000-4000-8000-000000000001") ?? UUID()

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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Smart Auto-Grade V1 section
            smartGradeSection

            HStack(spacing: 6) {
                Text("Look Presets")
                    .font(DevelopTheme.sectionHeaderFont)
                    .foregroundStyle(DevelopTheme.labelPrimary)

                Spacer()

                Button {
                    newPresetName = "Look \(workspace.lookPresets.filter { !$0.isBuiltIn }.count + 1)"
                    isAddingPreset = true
                } label: {
                    Label("Save Preset", systemImage: "plus")
                        .font(DevelopTheme.smallActionFont)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
        .padding(12)
        .onDisappear {
            hoveredPresetID = nil
            hoveredSmartID = nil
            workspace.endLookPresetPreview()
        }
    }

    // MARK: - Smart Auto-Grade UI

    private var smartGradeSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)

                Text("智能调色预测")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)

                Spacer()

                if workspace.isAnalyzingSmartGrade {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("分析关键帧…")
                            .font(.system(size: 10))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                } else {
                    Button {
                        workspace.analyzeActiveClipForSmartGrade()
                    } label: {
                        Text(currentSmartAnalysis == nil ? "分析当前片段" : "重新分析")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(activeClipTargetID == nil)
                }
            }

            if let analysis = currentSmartAnalysis {
                // Diagnosis tags row
                HStack(spacing: 4) {
                    ForEach(analysis.diagnosisTags, id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DevelopTheme.accent.opacity(0.16))
                            .cornerRadius(3.5)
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

                // Layer 1: Primary Technical Normalization button (with hover preview)
                let isBalanceHovered = hoveredSmartID == Self.balancePreviewToken
                Button {
                    workspace.applySmartGrade(analysis.balanceGrade, label: "一级自动平衡")
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "dial.medium")
                            .font(.system(size: 10))
                            .foregroundStyle(DevelopTheme.accent)
                        Text("应用一级自动平衡")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelPrimary)
                        Spacer()
                        Text("先光后色")
                            .font(.system(size: 9))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isBalanceHovered ? DevelopTheme.fieldBackground.opacity(0.95) : DevelopTheme.fieldBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5)
                            .stroke(isBalanceHovered ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isBalanceHovered ? 1.2 : 1)
                    )
                    .cornerRadius(4.5)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hoveredSmartID = Self.balancePreviewToken
                        workspace.previewSmartGrade(analysis.balanceGrade, token: Self.balancePreviewToken)
                    } else {
                        if hoveredSmartID == Self.balancePreviewToken {
                            hoveredSmartID = nil
                        }
                        workspace.endLookPresetPreview(for: Self.balancePreviewToken)
                    }
                }
                .help("仅校正动态范围、暗部色偏与氛围白平衡（悬停实时预览 · 点击应用）")

                // Layer 2: Top scene-matched Look proposals (Balance + Look @ recommended intensity)
                if !analysis.proposals.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(analysis.proposals) { proposal in
                            smartProposalRow(for: proposal)
                        }
                    }
                }
            } else {
                Text("抽取代表关键帧，结合 CST 示波器指标与场景识别，自动推荐平衡参数与匹配风格。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(DevelopTheme.fieldBackground.opacity(0.5))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(6)
    }

    @ViewBuilder
    private func smartProposalRow(for proposal: VideoSmartGradeProposal) -> some View {
        let isHovered = hoveredSmartID == proposal.id
        let pct = Int((proposal.recommendedIntensity * 100.0).rounded())

        Button {
            workspace.applySmartGrade(proposal.grade, label: "\(proposal.title) \(pct)%")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    swatchDots(hexes: proposal.swatchHexes)

                    Text(proposal.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text("\(pct)%")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(isHovered ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                }

                Text(proposal.subtitle)
                    .font(.system(size: 9))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isHovered ? DevelopTheme.fieldBackground.opacity(0.95) : DevelopTheme.fieldBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 4.5)
                    .stroke(isHovered ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isHovered ? 1.2 : 1)
            )
            .cornerRadius(4.5)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredSmartID = proposal.id
                workspace.previewSmartGrade(proposal.grade, token: proposal.id)
            } else {
                if hoveredSmartID == proposal.id {
                    hoveredSmartID = nil
                }
                workspace.endLookPresetPreview(for: proposal.id)
            }
        }
        .help("\(proposal.title) · \(proposal.subtitle)（悬停实时预览 · 点击应用）")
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
