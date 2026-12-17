import EditEngine
import SwiftUI

struct MaskingSection: View {
    @Binding var masks: [MaskLayer]
    @Binding var selectedMaskID: UUID?
    @Binding var hoveredMaskID: UUID?
    @Binding var showMaskOverlay: Bool
    @Binding var brushSettings: MaskBrushSettings
    @Binding var isBoxSelectActive: Bool
    let isGeneratingMask: Bool
    let onCreateMask: (MaskKind) -> Void
    let onMasksMutated: (String) -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var editingMaskID: UUID?
    @State private var renameBuffer: String = ""

    private var activeMaskBinding: Binding<MaskLayer>? {
        guard let targetID = selectedMaskID ?? masks.first?.id,
              masks.contains(where: { $0.id == targetID }) else {
            return nil
        }
        return Binding<MaskLayer>(
            get: {
                masks.first(where: { $0.id == targetID }) ?? MaskLayer(
                    id: targetID,
                    name: "Mask",
                    kind: .subject,
                    maskCacheKey: ""
                )
            },
            set: { updated in
                guard let idx = masks.firstIndex(where: { $0.id == targetID }) else { return }
                masks[idx] = updated
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            createAndOverlayHeader

            if isBoxSelectActive {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DevelopTheme.accent)
                    Text("在画布上拖拽框选物体")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Spacer()
                    Button("取消") {
                        isBoxSelectActive = false
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(DevelopTheme.accent.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(DevelopTheme.accent.opacity(0.55), lineWidth: 0.75)
                )
            }

            if masks.isEmpty {
                emptyState
            } else {
                maskList
            }

            if let maskBinding = activeMaskBinding {
                Divider().background(DevelopTheme.divider)
                brushToolsSection
                Divider().background(DevelopTheme.divider)
                selectedMaskControls(mask: maskBinding)
            }
        }
        .padding(10)
    }

    private var createAndOverlayHeader: some View {
        HStack(spacing: 8) {
            Menu {
                Button {
                    onCreateMask(.objectBox)
                } label: {
                    Label("智能框选 (Box Select)", systemImage: MaskKind.objectBox.systemImageName)
                }

                Button {
                    onCreateMask(.brush)
                } label: {
                    Label("画笔蒙版 (Brush)", systemImage: MaskKind.brush.systemImageName)
                }

                Divider()

                Button {
                    onCreateMask(.subject)
                } label: {
                    Label("Select Subject", systemImage: MaskKind.subject.systemImageName)
                }

                Button {
                    onCreateMask(.background)
                } label: {
                    Label("Select Background", systemImage: MaskKind.background.systemImageName)
                }

                Button {
                    onCreateMask(.people)
                } label: {
                    Label("Select People", systemImage: MaskKind.people.systemImageName)
                }

                Divider()

                Button {
                    onCreateMask(.sky)
                } label: {
                    Label("Select Sky", systemImage: MaskKind.sky.systemImageName)
                }
            } label: {
                HStack(spacing: 5) {
                    if isGeneratingMask {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(isGeneratingMask ? "Generating…" : "Create Mask")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .padding(.horizontal, 8)
                .background(DevelopTheme.accent)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .menuStyle(.borderlessButton)
            .disabled(isGeneratingMask)

            Button {
                showMaskOverlay.toggle()
            } label: {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(showMaskOverlay ? .white : DevelopTheme.labelSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(showMaskOverlay ? Color(red: 0.78, green: 0.16, blue: 0.18) : DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(showMaskOverlay ? Color.red.opacity(0.8) : DevelopTheme.border, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .disabled(masks.isEmpty)
            .help("Show / Hide Red Mask Overlay (O) – also shown on hover")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "circle.dotted.circle")
                .font(.system(size: 22))
                .foregroundStyle(DevelopTheme.labelMuted)
            Text("No Masks Created")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(DevelopTheme.labelSecondary)
            Text("Use + Create Mask to paint a Brush mask or isolate Subject, Background, People, or Sky.")
                .font(.system(size: 10))
                .foregroundStyle(DevelopTheme.labelMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(DevelopTheme.wellBackground.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var maskList: some View {
        VStack(spacing: 4) {
            ForEach(masks) { mask in
                maskRow(mask)
            }
        }
    }

    private var brushToolsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    brushSettings.isActive.toggle()
                    if brushSettings.isActive {
                        showMaskOverlay = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "paintbrush.pointed.fill")
                            .font(.system(size: 10.5))
                        Text(brushSettings.isActive ? "正在画笔涂抹（点击完成）" : "画笔微调蒙版")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(brushSettings.isActive ? DevelopTheme.accentForeground : DevelopTheme.labelPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(brushSettings.isActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(brushSettings.isActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .help("在画布上手动添加或擦除当前选中蒙版区域（支持 AI 蒙版二次精修）")
            }

            if brushSettings.isActive {
                // Mode: + Add / - Erase
                HStack(spacing: 4) {
                    ForEach(MaskBrushMode.allCases) { mode in
                        let selected = (brushSettings.mode == mode)
                        Button {
                            brushSettings.mode = mode
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(selected ? .white : DevelopTheme.labelSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    selected
                                        ? (mode == .add ? DevelopTheme.accent.opacity(0.85) : Color(red: 0.80, green: 0.22, blue: 0.24))
                                        : DevelopTheme.wellBackground
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Style: Fine Brush vs Auto Mask Edge-Snapping
                HStack(spacing: 4) {
                    ForEach(MaskBrushStyle.allCases) { style in
                        let selected = (brushSettings.style == style)
                        Button {
                            brushSettings.style = style
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: style == .autoMask ? "wand.and.rays" : "scribble.variable")
                                    .font(.system(size: 9.5))
                                Text(style.title)
                                    .font(.system(size: 10.5, weight: selected ? .semibold : .medium))
                            }
                            .foregroundStyle(selected ? DevelopTheme.accentForeground : DevelopTheme.labelSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(selected ? DevelopTheme.accentSoft : DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(selected ? DevelopTheme.accent.opacity(0.75) : DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(style == .autoMask ? "自动检测色彩与明度边界，涂抹时吸附边缘不溢出" : "平滑柔边画笔自由涂抹")
                    }
                }

                ParameterSlider(
                    title: "画笔大小",
                    value: Binding(
                        get: { brushSettings.size * 100.0 },
                        set: { brushSettings.size = min(0.30, max(0.01, $0 / 100.0)) }
                    ),
                    range: 1...30,
                    defaultValue: 8,
                    step: 0.5,
                    decimals: 1,
                    unitSuffix: "%",
                    onEditingChanged: { _ in }
                )

                ParameterSlider(
                    title: "画笔羽化",
                    value: $brushSettings.feather,
                    range: 0...100,
                    defaultValue: 50,
                    step: 1,
                    decimals: 0,
                    unitSuffix: "%",
                    onEditingChanged: { _ in }
                )

                ParameterSlider(
                    title: "流量",
                    value: $brushSettings.flow,
                    range: 10...100,
                    defaultValue: 80,
                    step: 1,
                    decimals: 0,
                    unitSuffix: "%",
                    onEditingChanged: { _ in }
                )
            }
        }
    }

    private func maskRow(_ mask: MaskLayer) -> some View {
        let isSelected = (selectedMaskID ?? masks.first?.id) == mask.id
        let isHovered = hoveredMaskID == mask.id

        return HStack(spacing: 6) {
            Button {
                guard let idx = masks.firstIndex(where: { $0.id == mask.id }) else { return }
                masks[idx].isEnabled.toggle()
                onMasksMutated(masks[idx].isEnabled ? "Show Mask: \(mask.name)" : "Hide Mask: \(mask.name)")
            } label: {
                Image(systemName: mask.isEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(mask.isEnabled ? DevelopTheme.accent : DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help(mask.isEnabled ? "Hide Mask" : "Show Mask")

            Image(systemName: mask.kind.systemImageName)
                .font(.system(size: 11))
                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                .frame(width: 14)

            if editingMaskID == mask.id {
                TextField("Mask Name", text: $renameBuffer)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(DevelopTheme.fieldBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .onSubmit {
                        commitRename(for: mask.id)
                    }
                    .onExitCommand {
                        editingMaskID = nil
                    }
            } else {
                Text(mask.name)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(mask.isEnabled ? (isSelected ? .white : DevelopTheme.labelPrimary) : DevelopTheme.labelMuted)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture(count: 2) {
                        editingMaskID = mask.id
                        renameBuffer = mask.name
                    }
                    .onTapGesture(count: 1) {
                        selectedMaskID = mask.id
                    }
            }

            Button {
                guard let idx = masks.firstIndex(where: { $0.id == mask.id }) else { return }
                masks[idx].isInverted.toggle()
                selectedMaskID = mask.id
                onMasksMutated("Invert Mask: \(mask.name)")
            } label: {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.system(size: 11))
                    .foregroundStyle(mask.isInverted ? DevelopTheme.accent : DevelopTheme.labelSecondary)
                    .padding(3)
                    .background(mask.isInverted ? DevelopTheme.accent.opacity(0.18) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .help("Invert Mask")

            Button {
                editingMaskID = mask.id
                renameBuffer = mask.name
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help("Rename Mask")

            Button {
                deleteMask(id: mask.id, name: mask.name)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5))
                    .foregroundStyle(DevelopTheme.labelMuted)
            }
            .buttonStyle(.plain)
            .help("Delete Mask")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(isSelected ? Color.white.opacity(0.13) : (isHovered ? Color.white.opacity(0.06) : DevelopTheme.wellBackground.opacity(0.75)))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(isSelected ? DevelopTheme.accent.opacity(0.75) : DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedMaskID = mask.id
        }
        .onHover { hovering in
            if hovering {
                hoveredMaskID = mask.id
            } else if hoveredMaskID == mask.id {
                hoveredMaskID = nil
            }
        }
    }

    @ViewBuilder
    private func selectedMaskControls(mask: Binding<MaskLayer>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Mask: \(mask.wrappedValue.name)")
                    .font(DevelopTheme.subheaderFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .lineLimit(1)
                Spacer()
                Button("Reset") {
                    onEditingChanged(true)
                    mask.wrappedValue.adjustments = .default
                    onEditingChanged(false)
                }
                .buttonStyle(.plain)
                .font(DevelopTheme.smallActionFont)
                .foregroundStyle(mask.wrappedValue.adjustments.isDefault ? DevelopTheme.labelMuted : DevelopTheme.accent)
                .disabled(mask.wrappedValue.adjustments.isDefault)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(DevelopTheme.wellBackground)
                .clipShape(RoundedRectangle(cornerRadius: 3))
            }

            ParameterSlider(
                title: "Feather",
                value: mask.feather,
                range: 0...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Opacity",
                value: mask.opacity,
                range: 0...100,
                defaultValue: 100,
                step: 1,
                decimals: 0,
                unitSuffix: "%",
                onEditingChanged: onEditingChanged
            )

            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
                .padding(.vertical, 2)

            Text("Local Adjustments")
                .font(DevelopTheme.subheaderFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            ParameterSlider(
                title: "Temp",
                value: mask.adjustments.temperature,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.25, green: 0.55, blue: 1.0),
                        Color(red: 0.75, green: 0.76, blue: 0.75),
                        Color(red: 1.0, green: 0.72, blue: 0.22)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Tint",
                value: mask.adjustments.tint,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                trackGradient: LinearGradient(
                    colors: [
                        Color(red: 0.20, green: 0.76, blue: 0.42),
                        Color(red: 0.74, green: 0.76, blue: 0.74),
                        Color(red: 0.84, green: 0.28, blue: 0.78)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Exposure",
                value: mask.adjustments.exposure,
                range: -4...4,
                defaultValue: 0,
                step: 0.01,
                decimals: 2,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(title: "Contrast", value: mask.adjustments.contrast, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Highlights", value: mask.adjustments.highlights, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Shadows", value: mask.adjustments.shadows, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Whites", value: mask.adjustments.whites, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Blacks", value: mask.adjustments.blacks, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Texture", value: mask.adjustments.texture, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Clarity", value: mask.adjustments.clarity, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Dehaze", value: mask.adjustments.dehaze, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Vibrance", value: mask.adjustments.vibrance, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
            ParameterSlider(title: "Saturation", value: mask.adjustments.saturation, range: -100...100, defaultValue: 0, step: 1, decimals: 0, showPlusSign: true, onEditingChanged: onEditingChanged)
        }
    }

    private func commitRename(for id: UUID) {
        editingMaskID = nil
        let trimmed = renameBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = masks.firstIndex(where: { $0.id == id }),
              masks[idx].name != trimmed else {
            return
        }
        masks[idx].name = trimmed
        onMasksMutated("Rename Mask: \(trimmed)")
    }

    private func deleteMask(id: UUID, name: String) {
        guard let idx = masks.firstIndex(where: { $0.id == id }) else { return }
        if hoveredMaskID == id { hoveredMaskID = nil }
        if editingMaskID == id { editingMaskID = nil }
        masks.remove(at: idx)
        if selectedMaskID == id {
            selectedMaskID = masks.isEmpty ? nil : masks[min(idx, masks.count - 1)].id
        }
        if masks.isEmpty {
            brushSettings.isActive = false
        }
        onMasksMutated("Delete Mask: \(name)")
    }
}
