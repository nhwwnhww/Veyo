import AppKit
import EditEngine
import SwiftUI

struct ColorMixerSection: View {
    @Binding var settings: EditSettings
    @Binding var activeTab: ColorMixerTab
    @Binding var selectedSwatchID: UUID?
    @Binding var isEyedropperActive: Bool
    @Binding var isEditorFocused: Bool
    @Binding var visualizeRange: Bool
    @Binding var isOptionVisualizingRange: Bool
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    @State private var isGridExpanded: Bool = true
    @State private var showSubRanges: Bool = false

    private var selectedSwatchIndex: Int? {
        guard let id = selectedSwatchID else {
            return settings.pointColorSwatches.isEmpty ? nil : 0
        }
        if let idx = settings.pointColorSwatches.firstIndex(where: { $0.id == id }) {
            return idx
        }
        return settings.pointColorSwatches.isEmpty ? nil : 0
    }

    private var selectedSwatch: PointColorSwatch? {
        guard let idx = selectedSwatchIndex,
              settings.pointColorSwatches.indices.contains(idx) else {
            return nil
        }
        return settings.pointColorSwatches[idx]
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    dualTabSwitcher

                    if activeTab == .mixer {
                        MixerHSLTabView(
                            hsl: $settings.hsl,
                            onEditingChanged: onEditingChanged
                        )
                    } else {
                        pointColorBody
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
                .opacity(settings.colorMixerEnabled ? 1.0 : 0.55)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
        .onChange(of: settings.pointColorSwatches) { _, swatches in
            if swatches.isEmpty {
                selectedSwatchID = nil
                visualizeRange = false
                isOptionVisualizingRange = false
                isEditorFocused = false
            } else if let sid = selectedSwatchID, !swatches.contains(where: { $0.id == sid }) {
                selectedSwatchID = swatches.first?.id
            } else if selectedSwatchID == nil {
                selectedSwatchID = swatches.first?.id
            }
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                onEditingChanged(true)
                settings.colorMixerEnabled.toggle()
                onEditingChanged(false)
            } label: {
                Image(systemName: settings.colorMixerEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        settings.colorMixerEnabled
                            ? (settings.hasActiveColorMixerAdjustment ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                            : DevelopTheme.labelMuted
                    )
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.colorMixerEnabled ? "Disable Color Mixer (Compare Before/After)" : "Enable Color Mixer")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Color Mixer")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("Reset") {
                isEyedropperActive = false
                visualizeRange = false
                isOptionVisualizingRange = false
                isEditorFocused = false
                selectedSwatchID = nil
                onEditingChanged(true)
                settings.hsl = HSLAdjustments()
                settings.pointColorSwatches = []
                settings.colorMixerEnabled = true
                onEditingChanged(false)
            }
            .buttonStyle(.plain)
            .font(DevelopTheme.smallActionFont)
            .foregroundStyle(settings.isColorMixerModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
            .disabled(!settings.isColorMixerModified)
            .help("Reset Mixer & Point Color Adjustments")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DevelopTheme.sectionHeaderBackground)
    }

    // MARK: - Top Tab Switcher

    private var dualTabSwitcher: some View {
        HStack {
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ForEach(ColorMixerTab.allCases) { tab in
                    let active = (activeTab == tab)
                    Button {
                        if tab != .pointColor {
                            isEyedropperActive = false
                            visualizeRange = false
                            isOptionVisualizingRange = false
                            isEditorFocused = false
                        }
                        activeTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .background(active ? Color.white.opacity(0.14) : DevelopTheme.wellBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(DevelopTheme.wellBackground)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)
            )
            Spacer(minLength: 0)
        }
    }

    // MARK: - Point Color Tab

    private var pointColorBody: some View {
        let swatch = selectedSwatch
        let hasSwatch = swatch != nil

        return VStack(alignment: .leading, spacing: 8) {
            samplerToolbar

            if isGridExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let idx = selectedSwatchIndex,
                       settings.pointColorSwatches.indices.contains(idx) {
                        HStack(spacing: 8) {
                            PointColorHueSatGrid(
                                swatch: swatchBinding(at: idx),
                                onEditingChanged: { editing in
                                    isEditorFocused = true
                                    onEditingChanged(editing)
                                }
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: 146)

                            PointColorLuminanceBar(
                                luminanceShift: shiftBinding(at: idx, keyPath: \.luminanceShift),
                                hue: settings.pointColorSwatches[idx].sourceHue,
                                saturation: settings.pointColorSwatches[idx].sourceSaturation,
                                onEditingChanged: { editing in
                                    isEditorFocused = true
                                    onEditingChanged(editing)
                                }
                            )
                            .frame(width: 20, height: 146)
                        }

                        if let currentSwatch = selectedSwatch {
                            splitComparisonBar(for: currentSwatch)
                        }
                    } else {
                        emptyColorFieldState
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                ParameterSlider(
                    title: "Hue Shift",
                    value: selectedShiftBinding(\.hueShift),
                    range: -100...100,
                    defaultValue: 0,
                    step: 1,
                    decimals: 0,
                    showPlusSign: true,
                    onEditingChanged: { editing in
                        if editing { isEditorFocused = true }
                        onEditingChanged(editing)
                    }
                )

                ParameterSlider(
                    title: "Saturation Shift",
                    value: selectedShiftBinding(\.saturationShift),
                    range: -100...100,
                    defaultValue: 0,
                    step: 1,
                    decimals: 0,
                    showPlusSign: true,
                    onEditingChanged: { editing in
                        if editing { isEditorFocused = true }
                        onEditingChanged(editing)
                    }
                )

                ParameterSlider(
                    title: "Luminance Shift",
                    value: selectedShiftBinding(\.luminanceShift),
                    range: -100...100,
                    defaultValue: 0,
                    step: 1,
                    decimals: 0,
                    showPlusSign: true,
                    onEditingChanged: { editing in
                        if editing { isEditorFocused = true }
                        onEditingChanged(editing)
                    }
                )
            }
            .disabled(!hasSwatch)
            .opacity(hasSwatch ? 1.0 : 0.45)

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    ParameterSlider(
                        title: "Range",
                        value: selectedRangeBinding(),
                        range: 0...100,
                        defaultValue: 50,
                        step: 1,
                        decimals: 0,
                        onOptionDragStateChanged: { optionHeld in
                            isOptionVisualizingRange = optionHeld && hasSwatch
                        },
                        onEditingChanged: { editing in
                            if editing { isEditorFocused = true }
                            if !editing { isOptionVisualizingRange = false }
                            onEditingChanged(editing)
                        }
                    )
                    .disabled(!hasSwatch)
                    .opacity(hasSwatch ? 1.0 : 0.45)

                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showSubRanges.toggle()
                        }
                    } label: {
                        Image(systemName: showSubRanges ? "chevron.down" : "chevron.left")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .frame(width: 16, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showSubRanges ? "Hide Hue / Saturation / Luminance Ranges" : "Expand Hue / Saturation / Luminance Ranges")
                }

                if showSubRanges, let idx = selectedSwatchIndex, settings.pointColorSwatches.indices.contains(idx) {
                    VStack(alignment: .leading, spacing: 7) {
                        PointColorRangeBar(
                            title: "Hue Range",
                            axisRange: axisRangeBinding(at: idx, keyPath: \.hueRange),
                            defaultRange: .defaultHue,
                            kind: .hue(centerHue: settings.pointColorSwatches[idx].sourceHue),
                            anchorFraction: 0.5,
                            onOptionVisualizingChanged: { active in
                                isOptionVisualizingRange = active
                            },
                            onEditingChanged: { editing in
                                isEditorFocused = true
                                onEditingChanged(editing)
                            }
                        )

                        PointColorRangeBar(
                            title: "Saturation Range",
                            axisRange: axisRangeBinding(at: idx, keyPath: \.saturationRange),
                            defaultRange: PointColorAxisRange.defaultSaturation(
                                for: settings.pointColorSwatches[idx].sourceSaturation
                            ),
                            kind: .saturation(
                                hue: settings.pointColorSwatches[idx].sourceHue,
                                luminance: settings.pointColorSwatches[idx].sourceLuminance
                            ),
                            anchorFraction: settings.pointColorSwatches[idx].sourceSaturation,
                            onOptionVisualizingChanged: { active in
                                isOptionVisualizingRange = active
                            },
                            onEditingChanged: { editing in
                                isEditorFocused = true
                                onEditingChanged(editing)
                            }
                        )

                        PointColorRangeBar(
                            title: "Luminance Range",
                            axisRange: axisRangeBinding(at: idx, keyPath: \.luminanceRange),
                            defaultRange: PointColorAxisRange.defaultLuminance(
                                for: settings.pointColorSwatches[idx].sourceLuminance
                            ),
                            kind: .luminance(
                                hue: settings.pointColorSwatches[idx].sourceHue,
                                saturation: settings.pointColorSwatches[idx].sourceSaturation
                            ),
                            anchorFraction: settings.pointColorSwatches[idx].sourceLuminance,
                            onOptionVisualizingChanged: { active in
                                isOptionVisualizingRange = active
                            },
                            onEditingChanged: { editing in
                                isEditorFocused = true
                                onEditingChanged(editing)
                            }
                        )
                    }
                    .padding(.top, 2)
                }

                Toggle(isOn: $visualizeRange) {
                    Text("Visualize Range")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(hasSwatch ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                }
                .toggleStyle(.checkbox)
                .disabled(!hasSwatch)
                .help("Highlight selected color range in preview while showing unaffected pixels in grayscale (or hold Option while dragging Range)")
            }
        }
    }

    // MARK: - Sampler Toolbar & Swatch Chips

    private var samplerToolbar: some View {
        let atLimit = settings.pointColorSwatches.count >= PointColorSwatch.maxSwatches && !isEyedropperActive

        return HStack(spacing: 6) {
            Button {
                isEyedropperActive.toggle()
            } label: {
                Image(systemName: "eyedropper")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(
                        isEyedropperActive
                            ? Color.white
                            : (atLimit ? DevelopTheme.labelMuted : DevelopTheme.labelPrimary)
                    )
                    .frame(width: 24, height: 22)
                    .background(isEyedropperActive ? DevelopTheme.accent : DevelopTheme.wellBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(isEyedropperActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)
            .disabled(atLimit)
            .help(
                atLimit
                    ? "Maximum \(PointColorSwatch.maxSwatches) Point Color samples reached"
                    : (isEyedropperActive ? "Click canvas to sample color (Esc to cancel)" : "Activate Point Color Eyedropper")
            )

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(settings.pointColorSwatches) { swatch in
                        swatchChip(swatch)
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(height: 22)

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isGridExpanded.toggle()
                }
            } label: {
                Image(systemName: isGridExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                    .frame(width: 16, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isGridExpanded ? "Collapse 2D Color Grid" : "Expand 2D Color Grid")
        }
    }

    private func swatchChip(_ swatch: PointColorSwatch) -> some View {
        let isSelected = selectedSwatch?.id == swatch.id
        let origColor = Color(.displayP3, red: swatch.sourceR, green: swatch.sourceG, blue: swatch.sourceB)
        let shifted = swatch.shiftedDisplayRGB()
        let shiftedColor = Color(.displayP3, red: shifted.r, green: shifted.g, blue: shifted.b)

        return ZStack {
            RoundedRectangle(cornerRadius: 3.5)
                .fill(origColor)

            if swatch.hasActiveShift {
                Path { path in
                    path.move(to: CGPoint(x: 18, y: 5))
                    path.addLine(to: CGPoint(x: 18, y: 18))
                    path.addLine(to: CGPoint(x: 5, y: 18))
                    path.closeSubpath()
                }
                .fill(shiftedColor)
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(RoundedRectangle(cornerRadius: 3.5))
        .overlay(
            RoundedRectangle(cornerRadius: 3.5)
                .stroke(
                    isSelected ? Color.white : DevelopTheme.border,
                    lineWidth: isSelected ? 1.5 : 0.75
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedSwatchID = swatch.id
            isEditorFocused = true
            resetSwatchShifts(id: swatch.id)
        }
        .onTapGesture(count: 1) {
            selectedSwatchID = swatch.id
            isEditorFocused = true
        }
        .contextMenu {
            Button("Reset Shifts") {
                resetSwatchShifts(id: swatch.id)
            }
            .disabled(!swatch.hasActiveShift)

            Button("Reset Range") {
                resetSwatchRanges(id: swatch.id)
            }

            Divider()

            Button("Delete Sample", role: .destructive) {
                deleteSwatch(id: swatch.id)
            }
        }
        .help("Click to edit • Double-click to reset shifts • Right-click or Delete to remove")
    }

    private var emptyColorFieldState: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(DevelopTheme.wellBackground)
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)

                Text("Use the Point Color eyedropper to add a sample.")
                    .font(.system(size: 11))
                    .foregroundStyle(DevelopTheme.labelMuted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 146)

            RoundedRectangle(cornerRadius: 3)
                .fill(DevelopTheme.wellBackground.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(DevelopTheme.border.opacity(0.6), lineWidth: 0.75)
                )
                .frame(width: 20, height: 146)
        }
    }

    private func splitComparisonBar(for swatch: PointColorSwatch) -> some View {
        let origColor = Color(.displayP3, red: swatch.sourceR, green: swatch.sourceG, blue: swatch.sourceB)
        let shifted = swatch.shiftedDisplayRGB()
        let shiftedColor = Color(.displayP3, red: shifted.r, green: shifted.g, blue: shifted.b)

        return HStack(spacing: 0) {
            origColor
            shiftedColor
        }
        .frame(height: 13)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(DevelopTheme.border, lineWidth: 0.75)
        )
        .help("Left: Original sampled color • Right: Shifted target color")
    }

    // MARK: - Bindings & Mutations

    private func swatchBinding(at index: Int) -> Binding<PointColorSwatch> {
        Binding(
            get: { settings.pointColorSwatches[index] },
            set: { newValue in
                guard settings.pointColorSwatches.indices.contains(index) else { return }
                settings.pointColorSwatches[index] = newValue
            }
        )
    }

    private func shiftBinding(at index: Int, keyPath: WritableKeyPath<PointColorSwatch, Double>) -> Binding<Double> {
        Binding(
            get: {
                guard settings.pointColorSwatches.indices.contains(index) else { return 0 }
                return settings.pointColorSwatches[index][keyPath: keyPath]
            },
            set: { newValue in
                guard settings.pointColorSwatches.indices.contains(index) else { return }
                settings.pointColorSwatches[index][keyPath: keyPath] = min(100.0, max(-100.0, newValue))
            }
        )
    }

    private func selectedShiftBinding(_ keyPath: WritableKeyPath<PointColorSwatch, Double>) -> Binding<Double> {
        Binding(
            get: {
                guard let idx = selectedSwatchIndex, settings.pointColorSwatches.indices.contains(idx) else { return 0 }
                return settings.pointColorSwatches[idx][keyPath: keyPath]
            },
            set: { newValue in
                guard let idx = selectedSwatchIndex, settings.pointColorSwatches.indices.contains(idx) else { return }
                settings.pointColorSwatches[idx][keyPath: keyPath] = min(100.0, max(-100.0, newValue))
            }
        )
    }

    private func selectedRangeBinding() -> Binding<Double> {
        Binding(
            get: {
                guard let idx = selectedSwatchIndex, settings.pointColorSwatches.indices.contains(idx) else { return 50 }
                return settings.pointColorSwatches[idx].range
            },
            set: { newValue in
                guard let idx = selectedSwatchIndex, settings.pointColorSwatches.indices.contains(idx) else { return }
                settings.pointColorSwatches[idx].range = min(100.0, max(0.0, newValue))
            }
        )
    }

    private func axisRangeBinding(
        at index: Int,
        keyPath: WritableKeyPath<PointColorSwatch, PointColorAxisRange>
    ) -> Binding<PointColorAxisRange> {
        Binding(
            get: {
                guard settings.pointColorSwatches.indices.contains(index) else { return .defaultHue }
                return settings.pointColorSwatches[index][keyPath: keyPath]
            },
            set: { newValue in
                guard settings.pointColorSwatches.indices.contains(index) else { return }
                settings.pointColorSwatches[index][keyPath: keyPath] = newValue
            }
        )
    }

    private func resetSwatchShifts(id: UUID) {
        guard let idx = settings.pointColorSwatches.firstIndex(where: { $0.id == id }) else { return }
        onEditingChanged(true)
        settings.pointColorSwatches[idx].resetShifts()
        onEditingChanged(false)
    }

    private func resetSwatchRanges(id: UUID) {
        guard let idx = settings.pointColorSwatches.firstIndex(where: { $0.id == id }) else { return }
        onEditingChanged(true)
        settings.pointColorSwatches[idx].resetRanges()
        onEditingChanged(false)
    }

    private func deleteSwatch(id: UUID) {
        guard let idx = settings.pointColorSwatches.firstIndex(where: { $0.id == id }) else { return }
        onEditingChanged(true)
        settings.pointColorSwatches.remove(at: idx)
        if settings.pointColorSwatches.isEmpty {
            selectedSwatchID = nil
            visualizeRange = false
            isOptionVisualizingRange = false
        } else {
            let nextIdx = min(idx, settings.pointColorSwatches.count - 1)
            selectedSwatchID = settings.pointColorSwatches[nextIdx].id
        }
        onEditingChanged(false)
    }
}

// MARK: - 2D Hue × Saturation Color Grid

private struct PointColorHueSatGrid: View {
    @Binding var swatch: PointColorSwatch
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging = false
    @State private var dragStartHueShift: Double = 0
    @State private var dragStartSatShift: Double = 0
    @State private var lastTranslation: CGSize = .zero
    @State private var accumDeltaHue: Double = 0
    @State private var accumDeltaSat: Double = 0

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)

            ZStack {
                Canvas { ctx, size in
                    let cols = 36
                    let rows = 24
                    let cw = size.width / CGFloat(cols)
                    let ch = size.height / CGFloat(rows)
                    let l = min(0.78, max(0.32, swatch.sourceLuminance))

                    for ix in 0..<cols {
                        let u = (Double(ix) + 0.5) / Double(cols)
                        let hueOffset = (u - 0.5) * 120.0
                        var cellHue = (swatch.sourceHue + hueOffset).truncatingRemainder(dividingBy: 360.0)
                        if cellHue < 0 { cellHue += 360.0 }

                        for iy in 0..<rows {
                            let v = 1.0 - (Double(iy) + 0.5) / Double(rows)
                            let rgb = PointColorMath.hslToRGB(h: cellHue, s: v, l: l)
                            let rect = CGRect(
                                x: CGFloat(ix) * cw,
                                y: CGFloat(iy) * ch,
                                width: ceil(cw) + 0.5,
                                height: ceil(ch) + 0.5
                            )
                            ctx.fill(
                                Path(rect),
                                with: .color(Color(.displayP3, red: rgb.r, green: rgb.g, blue: rgb.b))
                            )
                        }
                    }

                    let anchorPt = CGPoint(
                        x: size.width * 0.5,
                        y: min(max(7, (1.0 - swatch.sourceSaturation) * size.height), size.height - 7)
                    )
                    let shiftedHSL = PointColorMath.applyShift(
                        pixelHSL: (swatch.sourceHue, swatch.sourceSaturation, swatch.sourceLuminance),
                        swatch: swatch,
                        weight: 1.0
                    )
                    let targetX = min(
                        max(7, (0.5 + (swatch.hueShift / 100.0) * 0.45) * size.width),
                        size.width - 7
                    )
                    let targetY = min(
                        max(7, (1.0 - shiftedHSL.s) * size.height),
                        size.height - 7
                    )
                    let targetPt = CGPoint(x: targetX, y: targetY)

                    // Connector line
                    var line = Path()
                    line.move(to: anchorPt)
                    line.addLine(to: targetPt)
                    ctx.stroke(line, with: .color(.black.opacity(0.45)), lineWidth: 2.0)
                    ctx.stroke(line, with: .color(.white.opacity(0.92)), lineWidth: 1.0)

                    // Original sampled anchor dot (hollow ring)
                    let anchorRect = CGRect(x: anchorPt.x - 4.0, y: anchorPt.y - 4.0, width: 8, height: 8)
                    ctx.stroke(Path(ellipseIn: anchorRect), with: .color(.black.opacity(0.6)), lineWidth: 2.2)
                    ctx.stroke(Path(ellipseIn: anchorRect), with: .color(.white), lineWidth: 1.2)

                    // Target control dot
                    let shiftedRGB = PointColorMath.hslToRGB(h: shiftedHSL.h, s: shiftedHSL.s, l: shiftedHSL.l)
                    let targetRect = CGRect(x: targetPt.x - 5.5, y: targetPt.y - 5.5, width: 11, height: 11)
                    ctx.fill(
                        Path(ellipseIn: targetRect),
                        with: .color(Color(.displayP3, red: shiftedRGB.r, green: shiftedRGB.g, blue: shiftedRGB.b))
                    )
                    ctx.stroke(Path(ellipseIn: targetRect), with: .color(.black.opacity(0.65)), lineWidth: 2.4)
                    ctx.stroke(Path(ellipseIn: targetRect), with: .color(.white), lineWidth: 1.4)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onEditingChanged(true)
                swatch.hueShift = 0
                swatch.saturationShift = 0
                onEditingChanged(false)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            dragStartHueShift = swatch.hueShift
                            dragStartSatShift = swatch.saturationShift
                            lastTranslation = .zero
                            accumDeltaHue = 0
                            accumDeltaSat = 0
                            onEditingChanged(true)
                        }
                        let dx = value.translation.width - lastTranslation.width
                        let dy = value.translation.height - lastTranslation.height
                        lastTranslation = value.translation
                        let fineFactor: Double = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1.0
                        accumDeltaHue += (Double(dx) / (Double(w) * 0.45)) * 100.0 * fineFactor
                        accumDeltaSat -= (Double(dy) / (Double(h) * 0.45)) * 100.0 * fineFactor
                        swatch.hueShift = min(100.0, max(-100.0, (dragStartHueShift + accumDeltaHue).rounded()))
                        swatch.saturationShift = min(100.0, max(-100.0, (dragStartSatShift + accumDeltaSat).rounded()))
                    }
                    .onEnded { _ in
                        if isDragging {
                            isDragging = false
                            onEditingChanged(false)
                        }
                    }
            )
            .help("Drag to adjust Hue & Saturation Shift (Option for fine control, double-click to reset)")
        }
    }
}

// MARK: - Vertical Luminance Shift Bar

private struct PointColorLuminanceBar: View {
    @Binding var luminanceShift: Double
    let hue: Double
    let saturation: Double
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging = false
    @State private var dragStartShift: Double = 0
    @State private var lastY: CGFloat = 0
    @State private var accumDelta: Double = 0

    var body: some View {
        GeometryReader { geo in
            let h = max(1, geo.size.height)
            let topColor = PointColorMath.hslToRGB(h: hue, s: saturation, l: 0.92)
            let midColor = PointColorMath.hslToRGB(h: hue, s: saturation, l: 0.50)
            let botColor = PointColorMath.hslToRGB(h: hue, s: saturation, l: 0.08)

            let frac = 0.5 - (luminanceShift / 200.0)
            let handleY = min(max(5, CGFloat(frac) * h), h - 5)

            ZStack {
                LinearGradient(
                    colors: [
                        Color(.displayP3, red: topColor.r, green: topColor.g, blue: topColor.b),
                        Color(.displayP3, red: midColor.r, green: midColor.g, blue: midColor.b),
                        Color(.displayP3, red: botColor.r, green: botColor.g, blue: botColor.b),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(height: 1)
                    .position(x: geo.size.width * 0.5, y: h * 0.5)

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.white)
                    .frame(width: geo.size.width - 2, height: 5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(Color.black.opacity(0.7), lineWidth: 0.75)
                    )
                    .position(x: geo.size.width * 0.5, y: handleY)
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(DevelopTheme.border, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onEditingChanged(true)
                luminanceShift = 0
                onEditingChanged(false)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            dragStartShift = luminanceShift
                            lastY = 0
                            accumDelta = 0
                            onEditingChanged(true)
                        }
                        let dy = value.translation.height - lastY
                        lastY = value.translation.height
                        let fineFactor: Double = NSEvent.modifierFlags.contains(.option) ? 0.25 : 1.0
                        accumDelta -= (Double(dy) / Double(h)) * 200.0 * fineFactor
                        luminanceShift = min(100.0, max(-100.0, (dragStartShift + accumDelta).rounded()))
                    }
                    .onEnded { _ in
                        if isDragging {
                            isDragging = false
                            onEditingChanged(false)
                        }
                    }
            )
            .help("Drag vertically to adjust Luminance Shift (Option for fine control, double-click to reset)")
        }
    }
}

// MARK: - Expandable 4-Knot Axis Range Bar (Hue / Saturation / Luminance Range)

private struct PointColorRangeBar: View {
    enum Kind {
        case hue(centerHue: Double)
        case saturation(hue: Double, luminance: Double)
        case luminance(hue: Double, saturation: Double)
    }

    enum DragHandle {
        case lowerFeather, lowerCore, upperCore, upperFeather, coreWindow
    }

    let title: String
    @Binding var axisRange: PointColorAxisRange
    let defaultRange: PointColorAxisRange
    let kind: Kind
    let anchorFraction: Double
    let onOptionVisualizingChanged: (Bool) -> Void
    let onEditingChanged: (Bool) -> Void

    @State private var activeHandle: DragHandle? = nil
    @State private var startRange: PointColorAxisRange = .defaultHue
    @State private var lastTranslationX: CGFloat = 0
    @State private var accumDelta: Double = 0
    @State private var optionVisualizing = false

    private var isModified: Bool {
        abs(axisRange.lowerFeather - defaultRange.lowerFeather) > 1e-3 ||
        abs(axisRange.lowerCore - defaultRange.lowerCore) > 1e-3 ||
        abs(axisRange.upperCore - defaultRange.upperCore) > 1e-3 ||
        abs(axisRange.upperFeather - defaultRange.upperFeather) > 1e-3
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(isModified ? DevelopTheme.labelPrimary : DevelopTheme.labelSecondary)
                    .onTapGesture(count: 2) {
                        resetToDefault()
                    }

                Spacer()

                if isModified {
                    Button("Reset") {
                        resetToDefault()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(DevelopTheme.accent)
                }
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = geo.size.height
                let lfX = CGFloat(axisRange.lowerFeather) * w
                let lcX = CGFloat(axisRange.lowerCore) * w
                let ucX = CGFloat(axisRange.upperCore) * w
                let ufX = CGFloat(axisRange.upperFeather) * w
                let anchorX = CGFloat(min(1, max(0, anchorFraction))) * w

                ZStack(alignment: .leading) {
                    trackGradient
                        .opacity(0.88)

                    // Dimmed outside feather region
                    Rectangle()
                        .fill(Color.black.opacity(0.62))
                        .frame(width: max(0, lfX), height: h)
                        .position(x: lfX * 0.5, y: h * 0.5)

                    Rectangle()
                        .fill(Color.black.opacity(0.62))
                        .frame(width: max(0, w - ufX), height: h)
                        .position(x: ufX + (w - ufX) * 0.5, y: h * 0.5)

                    // Feather wings tint
                    Rectangle()
                        .fill(Color.black.opacity(0.28))
                        .frame(width: max(0, lcX - lfX), height: h)
                        .position(x: (lfX + lcX) * 0.5, y: h * 0.5)

                    Rectangle()
                        .fill(Color.black.opacity(0.28))
                        .frame(width: max(0, ufX - ucX), height: h)
                        .position(x: (ucX + ufX) * 0.5, y: h * 0.5)

                    // Sampled anchor marker
                    Rectangle()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: 1, height: h)
                        .position(x: anchorX, y: h * 0.5)

                    // Core frame border
                    Rectangle()
                        .stroke(Color.white.opacity(0.95), lineWidth: 1.2)
                        .frame(width: max(2, ucX - lcX), height: h - 2)
                        .position(x: (lcX + ucX) * 0.5, y: h * 0.5)

                    // Feather outer markers
                    handleBar(x: lfX, width: w, height: h, isCore: false)
                    handleBar(x: ufX, width: w, height: h, isCore: false)
                    handleBar(x: lcX, width: w, height: h, isCore: true)
                    handleBar(x: ucX, width: w, height: h, isCore: true)
                }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(DevelopTheme.border, lineWidth: 0.75)
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    resetToDefault()
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if activeHandle == nil {
                                startRange = axisRange
                                activeHandle = pickHandle(atX: value.startLocation.x, width: w, range: axisRange)
                                lastTranslationX = 0
                                accumDelta = 0
                                onEditingChanged(true)
                            }
                            let isOpt = NSEvent.modifierFlags.contains(.option)
                            if isOpt != optionVisualizing {
                                optionVisualizing = isOpt
                                onOptionVisualizingChanged(isOpt)
                            }
                            let dx = value.translation.width - lastTranslationX
                            lastTranslationX = value.translation.width
                            let fine: Double = isOpt ? 0.25 : 1.0
                            accumDelta += (Double(dx) / Double(w)) * fine
                            if let handle = activeHandle {
                                axisRange = updatedRange(from: startRange, handle: handle, delta: accumDelta)
                            }
                        }
                        .onEnded { _ in
                            activeHandle = nil
                            if optionVisualizing {
                                optionVisualizing = false
                                onOptionVisualizingChanged(false)
                            }
                            onEditingChanged(false)
                        }
                )
            }
            .frame(height: 16)
            .help("Drag handles to shape core/feather • Drag middle to shift • Hold Option to visualize range • Double-click to reset")
        }
    }

    private func handleBar(x: CGFloat, width: CGFloat, height: CGFloat, isCore: Bool) -> some View {
        let halfW: CGFloat = isCore ? 1.25 : 0.75
        let clampedX = min(max(halfW, x), max(halfW, width - halfW))
        return Rectangle()
            .fill(isCore ? Color.white : Color.white.opacity(0.65))
            .frame(width: halfW * 2, height: isCore ? height : height * 0.72)
            .shadow(color: .black.opacity(0.6), radius: 0.5)
            .position(x: clampedX, y: height * 0.5)
    }

    private func pickHandle(atX x: CGFloat, width: CGFloat, range: PointColorAxisRange) -> DragHandle {
        let lfX = CGFloat(range.lowerFeather) * width
        let lcX = CGFloat(range.lowerCore) * width
        let ucX = CGFloat(range.upperCore) * width
        let ufX = CGFloat(range.upperFeather) * width

        let candidates: [(DragHandle, CGFloat)] = [
            (.lowerCore, abs(x - lcX)),
            (.upperCore, abs(x - ucX)),
            (.lowerFeather, abs(x - lfX)),
            (.upperFeather, abs(x - ufX)),
        ]
        if let best = candidates.min(by: { $0.1 < $1.1 }), best.1 <= 9 {
            return best.0
        }
        if x > lcX && x < ucX {
            return .coreWindow
        }
        return x < lcX ? .lowerFeather : .upperFeather
    }

    private func updatedRange(
        from base: PointColorAxisRange,
        handle: DragHandle,
        delta: Double
    ) -> PointColorAxisRange {
        let minCoreWidth = 0.02
        switch handle {
        case .lowerFeather:
            let lf = min(max(0.0, base.lowerFeather + delta), base.lowerCore)
            return PointColorAxisRange(lowerFeather: lf, lowerCore: base.lowerCore, upperCore: base.upperCore, upperFeather: base.upperFeather)
        case .lowerCore:
            let lc = min(max(0.0, base.lowerCore + delta), base.upperCore - minCoreWidth)
            let lf = min(base.lowerFeather, lc)
            return PointColorAxisRange(lowerFeather: lf, lowerCore: lc, upperCore: base.upperCore, upperFeather: base.upperFeather)
        case .upperCore:
            let uc = max(min(1.0, base.upperCore + delta), base.lowerCore + minCoreWidth)
            let uf = max(base.upperFeather, uc)
            return PointColorAxisRange(lowerFeather: base.lowerFeather, lowerCore: base.lowerCore, upperCore: uc, upperFeather: uf)
        case .upperFeather:
            let uf = max(min(1.0, base.upperFeather + delta), base.upperCore)
            return PointColorAxisRange(lowerFeather: base.lowerFeather, lowerCore: base.lowerCore, upperCore: base.upperCore, upperFeather: uf)
        case .coreWindow:
            let minShift = -base.lowerFeather
            let maxShift = 1.0 - base.upperFeather
            let d = min(maxShift, max(minShift, delta))
            return PointColorAxisRange(
                lowerFeather: base.lowerFeather + d,
                lowerCore: base.lowerCore + d,
                upperCore: base.upperCore + d,
                upperFeather: base.upperFeather + d
            )
        }
    }

    private func resetToDefault() {
        onEditingChanged(true)
        axisRange = defaultRange
        onEditingChanged(false)
    }

    private var trackGradient: LinearGradient {
        switch kind {
        case .hue(let centerHue):
            let stops: [Color] = (0...12).map { step in
                let offset = (Double(step) / 12.0 - 0.5) * 360.0
                var h = (centerHue + offset).truncatingRemainder(dividingBy: 360.0)
                if h < 0 { h += 360.0 }
                let rgb = PointColorMath.hslToRGB(h: h, s: 0.85, l: 0.55)
                return Color(.displayP3, red: rgb.r, green: rgb.g, blue: rgb.b)
            }
            return LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing)

        case .saturation(let hue, let lum):
            let l = min(0.75, max(0.30, lum))
            let low = PointColorMath.hslToRGB(h: hue, s: 0.0, l: l)
            let mid = PointColorMath.hslToRGB(h: hue, s: 0.5, l: l)
            let high = PointColorMath.hslToRGB(h: hue, s: 1.0, l: l)
            return LinearGradient(
                colors: [
                    Color(.displayP3, red: low.r, green: low.g, blue: low.b),
                    Color(.displayP3, red: mid.r, green: mid.g, blue: mid.b),
                    Color(.displayP3, red: high.r, green: high.g, blue: high.b),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )

        case .luminance(let hue, let sat):
            let mid = PointColorMath.hslToRGB(h: hue, s: sat, l: 0.50)
            return LinearGradient(
                colors: [
                    Color.black,
                    Color(.displayP3, red: mid.r, green: mid.g, blue: mid.b),
                    Color.white,
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}
