import AppKit
import EditEngine
import SwiftUI

/// Inline right-sidebar Liquify inspector mounted directly inside `DevelopPanel`
/// alongside Edit (Basic), Crop, and Mask — no modal sheet required.
struct LiquifySection: View {
    @Binding var liquify: PhotoLiquifySettings
    @Binding var activeTab: LiquifyPanelTab
    @Binding var activeTool: PhotoLiquifyToolKind
    @Binding var brushRadius: Double
    @Binding var brushStrength: Double
    @Binding var selectedFaceID: UUID?
    @Binding var selectedBodyID: UUID?
    let detectedFaces: [PhotoLiquifyDetectedFace]
    let detectedBodies: [PhotoLiquifyDetectedBody]
    let isDetectingAnchors: Bool
    let canUndoStroke: Bool
    let canRedoStroke: Bool
    let onUndoStroke: () -> Void
    let onRedoStroke: () -> Void
    let onClearStrokes: () -> Void
    let onResetAll: () -> Void
    let onFocusSelectedFace: () -> Void
    let onFocusSelectedBody: () -> Void
    let onResetCanvasZoom: () -> Void
    let onEditingChanged: (Bool) -> Void

    private var selectedFaceIndex: Int? {
        if let id = selectedFaceID,
           let idx = liquify.faceAdjustments.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return liquify.faceAdjustments.isEmpty ? nil : 0
    }

    private var selectedBodyIndex: Int? {
        if let id = selectedBodyID,
           let idx = liquify.bodyAdjustments.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return liquify.bodyAdjustments.isEmpty ? nil : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            statusBadgesRow
            tabSelector

            Divider().background(DevelopTheme.divider)

            switch activeTab {
            case .manual:
                manualControls
            case .face:
                aiFaceControls
            case .body:
                aiBodyControls
            }

            Divider().background(DevelopTheme.divider)

            backgroundProtectionCard
        }
        .padding(10)
    }

    // MARK: - Header & Status

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "wand.and.rays")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text("液化")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
            }

            Spacer()

            Toggle(isOn: Binding(
                get: { liquify.isEnabled },
                set: { newVal in
                    onEditingChanged(true)
                    liquify.isEnabled = newVal
                    onEditingChanged(false)
                }
            )) {
                Text("启用")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(DevelopTheme.accent)

            Button("重置") {
                onResetAll()
            }
            .buttonStyle(.plain)
            .font(DevelopTheme.smallActionFont)
            .foregroundStyle((liquify.isDefault && liquify.strokes.isEmpty) ? DevelopTheme.labelMuted : DevelopTheme.accent)
            .disabled(liquify.isDefault && liquify.strokes.isEmpty)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(DevelopTheme.wellBackground)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private var statusBadgesRow: some View {
        if isDetectingAnchors {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("正在识别人脸、人体骨架与人像保护蒙版…")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DevelopTheme.wellBackground.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        } else if !detectedFaces.isEmpty || !detectedBodies.isEmpty {
            HStack(spacing: 6) {
                if !detectedFaces.isEmpty {
                    Label("\(detectedFaces.count) 张人脸", systemImage: "face.smiling")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(DevelopTheme.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(DevelopTheme.accent.opacity(0.14))
                        .clipShape(Capsule())
                }
                if !detectedBodies.isEmpty {
                    Label("\(detectedBodies.count) 位人体", systemImage: "figure.stand")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.cyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.cyan.opacity(0.14))
                        .clipShape(Capsule())
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var tabSelector: some View {
        HStack(spacing: 4) {
            ForEach(LiquifyPanelTab.allCases) { tab in
                let isSelected = activeTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        activeTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(isSelected ? DevelopTheme.accent : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Tab 1: Manual Liquify Brush

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(PhotoLiquifyToolKind.allCases) { tool in
                    let isSelected = activeTool == tool
                    Button {
                        activeTool = tool
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.iconName)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tool.title)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                        .background(isSelected ? DevelopTheme.accent : DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border.opacity(0.7), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            ParameterSlider(
                title: "画笔大小",
                value: Binding(
                    get: { brushRadius * 100.0 },
                    set: { brushRadius = min(0.30, max(0.02, $0 / 100.0)) }
                ),
                range: 2...30,
                defaultValue: 10,
                step: 0.5,
                decimals: 0,
                unitSuffix: "%",
                onEditingChanged: { _ in }
            )

            ParameterSlider(
                title: "画笔力度",
                value: Binding(
                    get: { brushStrength * 100.0 },
                    set: { brushStrength = min(1.0, max(0.05, $0 / 100.0)) }
                ),
                range: 5...100,
                defaultValue: 55,
                step: 1,
                decimals: 0,
                unitSuffix: "%",
                onEditingChanged: { _ in }
            )

            HStack(spacing: 6) {
                Button {
                    onUndoStroke()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 10))
                        Text("撤销笔画")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(canUndoStroke ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canUndoStroke)

                Button {
                    onRedoStroke()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 10))
                        Text("重做")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(canRedoStroke ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canRedoStroke)
            }

            if !liquify.strokes.isEmpty {
                Button {
                    onClearStrokes()
                } label: {
                    Text("清空手动画笔 (\(liquify.strokes.count))")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.95, green: 0.45, blue: 0.45))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(DevelopTheme.wellBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.red.opacity(0.35), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }

            Text("直接在主画布上拖拽即可实时液化，按 [ / ] 快速调大小，按 \\ 对比原图。")
                .font(.system(size: 10))
                .foregroundStyle(DevelopTheme.labelMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Tab 2: AI Auto Face

    private var aiFaceControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if liquify.faceAdjustments.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 20))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text(isDetectingAnchors ? "正在检测画面中的人脸特征点…" : "未检测到可美型的人脸")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(DevelopTheme.wellBackground.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                if liquify.faceAdjustments.count > 1 {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("选择人脸（点击头像或画布选框）")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DevelopTheme.labelSecondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(Array(liquify.faceAdjustments.enumerated()), id: \.element.id) { idx, face in
                                    let isSelected = (selectedFaceID ?? liquify.faceAdjustments.first?.id) == face.id
                                    let avatar = detectedFaces.first(where: { $0.id == face.id })?.avatarJPEGData
                                    Button {
                                        selectedFaceID = face.id
                                    } label: {
                                        VStack(spacing: 3) {
                                            if let avatar, let nsImg = NSImage(data: avatar) {
                                                Image(nsImage: nsImg)
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 36, height: 36)
                                                    .clipShape(Circle())
                                                    .overlay(
                                                        Circle().stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 2 : 1)
                                                    )
                                            } else {
                                                Circle()
                                                    .fill(DevelopTheme.wellBackground)
                                                    .frame(width: 36, height: 36)
                                                    .overlay(
                                                        Text("#\(idx + 1)")
                                                            .font(.system(size: 10, weight: .semibold))
                                                            .foregroundStyle(DevelopTheme.labelPrimary)
                                                    )
                                                    .overlay(
                                                        Circle().stroke(isSelected ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isSelected ? 2 : 1)
                                                    )
                                            }
                                            Text("人脸 \(idx + 1)")
                                                .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(isSelected ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if let idx = selectedFaceIndex {
                    HStack(spacing: 6) {
                        Button {
                            onFocusSelectedFace()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("聚焦到画布微调")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(DevelopTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.accent.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.accent.opacity(0.45), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("快速放大并居中定位到当前选中的人脸，方便精细微调")

                        Button {
                            onResetCanvasZoom()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 9.5, weight: .medium))
                                Text("全景")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("还原画布至全景视图 (Fit)")
                    }

                    let binding = $liquify.faceAdjustments[idx]
                    ParameterSlider(title: "瘦脸", value: binding.slimFace, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    ParameterSlider(title: "瘦下颌", value: binding.jawline, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    ParameterSlider(title: "大眼", value: binding.eyeEnlarge, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    ParameterSlider(title: "瘦鼻", value: binding.slimNose, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    ParameterSlider(title: "小脸", value: binding.smallFace, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)

                    Button {
                        onEditingChanged(true)
                        liquify.faceAdjustments[idx].resetSliders()
                        onEditingChanged(false)
                    } label: {
                        Text("重置当前人脸参数")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(liquify.faceAdjustments[idx].isDefault ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(liquify.faceAdjustments[idx].isDefault)
                }
            }
        }
    }

    // MARK: - Tab 3: AI Auto Body

    private var aiBodyControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if liquify.bodyAdjustments.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "figure.stand")
                        .font(.system(size: 20))
                        .foregroundStyle(DevelopTheme.labelMuted)
                    Text(isDetectingAnchors ? "正在检测人体骨架关节点…" : "未检测到可美型的人体骨架")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(DevelopTheme.wellBackground.opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                if liquify.bodyAdjustments.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(Array(liquify.bodyAdjustments.enumerated()), id: \.element.id) { idx, bodyAdj in
                                let isSelected = (selectedBodyID ?? liquify.bodyAdjustments.first?.id) == bodyAdj.id
                                Button {
                                    selectedBodyID = bodyAdj.id
                                } label: {
                                    Text("人物 \(idx + 1)")
                                        .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background(isSelected ? Color.cyan : DevelopTheme.wellBackground)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let idx = selectedBodyIndex {
                    HStack(spacing: 6) {
                        Button {
                            onFocusSelectedBody()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "scope")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text("聚焦到画布微调")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(Color.cyan)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Color.cyan.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.cyan.opacity(0.45), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("快速放大并居中定位到当前选中的人物")

                        Button {
                            onResetCanvasZoom()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 9.5, weight: .medium))
                                Text("全景")
                                    .font(.system(size: 10.5, weight: .medium))
                            }
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help("还原画布至全景视图 (Fit)")
                    }

                    let binding = $liquify.bodyAdjustments[idx]
                    ParameterSlider(title: "收腰", value: binding.slimWaist, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    ParameterSlider(title: "小头", value: binding.smallHead, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)

                    if binding.wrappedValue.hasLegs {
                        ParameterSlider(title: "瘦腿", value: binding.slimLegs, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                        ParameterSlider(title: "拉长腿", value: binding.elongateLegs, range: 0...100, defaultValue: 0, step: 1, decimals: 0, onEditingChanged: onEditingChanged)
                    } else {
                        Text("当前人物画面未包含完整下肢，已自动隐藏瘦腿/长腿滑块。")
                            .font(.system(size: 10))
                            .foregroundStyle(DevelopTheme.labelMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        onEditingChanged(true)
                        liquify.bodyAdjustments[idx].resetSliders()
                        onEditingChanged(false)
                    } label: {
                        Text("重置当前美体参数")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(liquify.bodyAdjustments[idx].isDefault ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(DevelopTheme.border.opacity(0.75), lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(liquify.bodyAdjustments[idx].isDefault)
                }
            }
        }
    }

    // MARK: - Background Straight-Line Protection (Clean Switch Card)

    private var backgroundProtectionCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.accent)
                Text("背景防畸变保护")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelPrimary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { liquify.protectBackground },
                    set: { newVal in
                        onEditingChanged(true)
                        liquify.protectBackground = newVal
                        onEditingChanged(false)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(DevelopTheme.accent)
            }

            Text("开启后利用端侧人像分割蒙版抑制背景门框、栏杆与地平线变形。")
                .font(.system(size: 9.5))
                .foregroundStyle(DevelopTheme.labelMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(DevelopTheme.wellBackground.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .stroke(DevelopTheme.border.opacity(0.65), lineWidth: 0.75)
        )
    }
}
