import DevelopPanels
import EditEngine
import SwiftUI

/// macOS On-Device Beat-Sync Inspector Sheet (aligned with Veyo Mobile's Accelerate Beat-Sync).
struct VideoBeatSyncSheetView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    @Environment(\.dismiss) private var dismiss

    @State private var markerFilter: MarkerFilter = .all

    private enum MarkerFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case peaks = "高潮点"
        case downbeats = "重拍"

        var id: String { rawValue }
    }

    private var activeClip: AudioClip? {
        workspace.activeBeatSyncAudioClip
    }

    private var analysis: WorkspaceAudioBeatAnalysis? {
        activeClip?.beatAnalysis
    }

    private var filteredMarkers: [WorkspaceBeatMarker] {
        guard let markers = analysis?.markers else { return [] }
        switch markerFilter {
        case .all:
            return markers
        case .peaks:
            return markers.filter { $0.kind == .peak }
        case .downbeats:
            return markers.filter { $0.kind == .downbeat }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().background(DevelopTheme.divider)

            if let clip = activeClip {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        trackSummaryCard(clip: clip)
                        if let analysis {
                            entrySuggestionsSection(clip: clip, analysis: analysis)
                            modeSelectionSection
                            parameterControlsSection
                            markersEditorSection(analysis: analysis)
                        } else if workspace.isAnalyzingBeats {
                            analyzingPlaceholder
                        } else {
                            emptyAnalysisPlaceholder
                        }
                    }
                    .padding(16)
                }
            } else {
                noAudioPlaceholder
            }

            Divider().background(DevelopTheme.divider)
            footerBar
        }
        .frame(width: 540, height: 640)
        .background(DevelopTheme.panelBackground)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "metronome.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DevelopTheme.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text("端侧视频节拍卡点")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Text("Apple Accelerate 离线 FFT 频谱通量 + 高潮点检测")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }

            Spacer()

            if activeClip != nil {
                Button {
                    workspace.analyzeBeatsForActiveAudio(force: true)
                } label: {
                    HStack(spacing: 4) {
                        if workspace.isAnalyzingBeats {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        Text(workspace.isAnalyzingBeats ? "分析中…" : "重新识别")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(workspace.isAnalyzingBeats)
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .frame(width: 24, height: 24)
                    .background(DevelopTheme.sectionHeaderBackground)
                    .cornerRadius(5)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(white: 0.13))
    }

    // MARK: - Track Summary Card

    private func trackSummaryCard(clip: AudioClip) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(red: 0.11, green: 0.38, blue: 0.24).opacity(0.9))
                    .frame(width: 40, height: 40)
                Image(systemName: "waveform")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color(red: 0.45, green: 0.90, blue: 0.62))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(clip.filename)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    Text("时长 \(WorkspaceMusicFormatters.durationText(clip.sourceDuration))")
                    Text("·")
                    Text("当前进曲 \(WorkspaceMusicFormatters.durationText(clip.trimStart))")
                    Text("·")
                    Text("V1 共 \(workspace.timeline.v1Clips.count) 镜")
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(DevelopTheme.labelMuted)
            }

            Spacer()

            if let analysis {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(Int(analysis.bpm.rounded())) BPM")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DevelopTheme.accent)
                        .cornerRadius(5)

                    Text("\(analysis.beatCount) 拍 · \(analysis.peakCount) 高潮")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
            }
        }
        .padding(12)
        .background(Color(white: 0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )
        .cornerRadius(8)
    }

    // MARK: - Smart Entry Suggestions

    private func entrySuggestionsSection(clip: AudioClip, analysis: WorkspaceAudioBeatAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("智能进曲点")

            HStack(spacing: 8) {
                ForEach(analysis.recommendedEntries) { entry in
                    let isActive = abs(clip.trimStart - entry.timeSeconds) < 0.25 && clip.startTime < 0.05
                    Button {
                        workspace.setBeatSyncAudioEntryPoint(entry.timeSeconds)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: entry.id == "main_drop" ? "bolt.fill" : "play.circle.fill")
                                .font(.system(size: 10))
                            Text(entry.label)
                                .font(.system(size: 11, weight: .semibold))
                            Text(WorkspaceMusicFormatters.durationText(entry.timeSeconds))
                                .font(.system(size: 10, design: .monospaced))
                                .opacity(0.8)
                        }
                        .foregroundStyle(isActive ? .white : DevelopTheme.labelPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isActive ? DevelopTheme.accent : Color(white: 0.18))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                        )
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Mode Selector

    private var modeSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("卡点节奏模式")

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(WorkspaceBeatSyncMode.allCases) { mode in
                    let isSelected = workspace.beatSyncConfig.mode == mode
                    Button {
                        workspace.beatSyncConfig.mode = mode
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: mode.iconName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : DevelopTheme.accent)
                                .frame(width: 26, height: 26)
                                .background(isSelected ? DevelopTheme.accent : DevelopTheme.accent.opacity(0.14))
                                .cornerRadius(6)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(DevelopTheme.labelPrimary)
                                Text(mode.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(DevelopTheme.labelMuted)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .background(isSelected ? DevelopTheme.accent.opacity(0.18) : Color(white: 0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 1.5 : 1)
                        )
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Parameter Controls

    private var parameterControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("切点参数微调")

            VStack(spacing: 10) {
                if workspace.beatSyncConfig.mode == .beats || workspace.beatSyncConfig.mode == .buildUp {
                    HStack {
                        Text(workspace.beatSyncConfig.mode == .buildUp ? "高潮段切镜密度" : "每 N 拍切换镜头")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach([1, 2, 4, 8], id: \.self) { step in
                                let active = workspace.beatSyncConfig.beatStep == step
                                Button {
                                    workspace.beatSyncConfig.beatStep = step
                                } label: {
                                    Text("\(step) 拍")
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(active ? .white : DevelopTheme.labelPrimary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(active ? DevelopTheme.accent : Color(white: 0.20))
                                        .cornerRadius(5)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if workspace.beatSyncConfig.mode == .peaks {
                    sliderRow(
                        title: "高潮灵敏度",
                        valueText: "\(Int((workspace.beatSyncConfig.peakSensitivity * 100).rounded()))%",
                        value: $workspace.beatSyncConfig.peakSensitivity,
                        range: 0.20...0.95,
                        step: 0.05
                    )
                }

                if workspace.beatSyncConfig.mode != .markersOnly {
                    sliderRow(
                        title: "切点提前 / 滞后偏移",
                        valueText: String(format: "%+.0f ms", workspace.beatSyncConfig.offsetMilliseconds),
                        value: $workspace.beatSyncConfig.offsetMilliseconds,
                        range: -120...120,
                        step: 5
                    )

                    sliderRow(
                        title: "最短单镜时长",
                        valueText: String(format: "%.2f s", workspace.beatSyncConfig.minClipDurationSeconds),
                        value: $workspace.beatSyncConfig.minClipDurationSeconds,
                        range: 0.25...2.00,
                        step: 0.05
                    )
                }
            }
            .padding(12)
            .background(Color(white: 0.14))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(DevelopTheme.border, lineWidth: 1)
            )
            .cornerRadius(8)
        }
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                Text(valueText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
                .tint(DevelopTheme.accent)
        }
    }

    // MARK: - Interactive Markers Editor

    private func markersEditorSection(analysis: WorkspaceAudioBeatAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("鼓点与高潮点清单（点击可启停）")
                Spacer()
                Picker("", selection: $markerFilter) {
                    ForEach(MarkerFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 175)
                .controlSize(.small)
            }

            let shown = Array(filteredMarkers.prefix(120))
            if shown.isEmpty {
                Text("当前筛选下没有鼓点标记")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 16)
                    .background(Color(white: 0.13))
                    .cornerRadius(7)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
                    ForEach(shown) { marker in
                        Button {
                            workspace.toggleBeatMarker(id: marker.id)
                        } label: {
                            HStack(spacing: 5) {
                                markerIcon(for: marker.kind)
                                Text(formatSeconds(marker.timeSeconds))
                                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                Spacer(minLength: 2)
                                Text(marker.kind.displayName)
                                    .font(.system(size: 9))
                                    .opacity(0.75)
                            }
                            .foregroundStyle(marker.isEnabled ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(marker.isEnabled ? Color(white: 0.19) : Color(white: 0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(
                                        marker.isEnabled
                                            ? (marker.kind == .peak ? Color.orange.opacity(0.75) : DevelopTheme.border)
                                            : Color.white.opacity(0.06),
                                        lineWidth: 1
                                    )
                            )
                            .cornerRadius(5)
                            .opacity(marker.isEnabled ? 1.0 : 0.45)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func markerIcon(for kind: WorkspaceBeatKind) -> some View {
        switch kind {
        case .peak:
            Image(systemName: "diamond.fill")
                .font(.system(size: 8))
                .foregroundStyle(.orange)
        case .downbeat:
            Circle()
                .fill(DevelopTheme.accent)
                .frame(width: 6, height: 6)
        case .beat:
            Circle()
                .fill(Color.white.opacity(0.65))
                .frame(width: 5, height: 5)
        }
    }

    // MARK: - Placeholders

    private var analyzingPlaceholder: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text("正在使用 Apple Accelerate 分析音频频谱与高潮点…")
                .font(.system(size: 12))
                .foregroundStyle(DevelopTheme.labelSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var emptyAnalysisPlaceholder: some View {
        VStack(spacing: 10) {
            Text("尚未识别当前音轨节拍")
                .font(.system(size: 12))
                .foregroundStyle(DevelopTheme.labelSecondary)
            Button("开始识别节拍") {
                workspace.analyzeBeatsForActiveAudio(force: true)
            }
            .buttonStyle(.borderedProminent)
            .tint(DevelopTheme.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var noAudioPlaceholder: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "music.note")
                .font(.system(size: 28))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("请先向时间线添加一首背景音乐（BGM）")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(DevelopTheme.labelSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack {
            Text("非破坏性裁剪：对齐后随时可按 ⌘Z 撤销")
                .font(.system(size: 10.5))
                .foregroundStyle(DevelopTheme.labelMuted)

            Spacer()

            Button("取消") {
                dismiss()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(DevelopTheme.labelSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(DevelopTheme.sectionHeaderBackground)
            .cornerRadius(6)

            Button {
                workspace.applyBeatSync()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: workspace.beatSyncConfig.mode == .markersOnly ? "pin.fill" : "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                    Text(workspace.beatSyncConfig.mode == .markersOnly ? "保留音轨打点" : "一键对齐时间线")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(analysis != nil && !workspace.isAnalyzingBeats ? DevelopTheme.accent : Color(white: 0.25))
                .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .disabled(analysis == nil || workspace.isAnalyzingBeats)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(white: 0.13))
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(DevelopTheme.labelSecondary)
    }

    private func formatSeconds(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let m = Int(clamped) / 60
        let s = clamped - Double(m * 60)
        return String(format: "%d:%04.1f", m, s)
    }
}
