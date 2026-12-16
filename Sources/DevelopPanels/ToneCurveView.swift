import AppKit
import EditEngine
import SwiftUI

private enum ParametricRegion: CaseIterable {
    case shadows, darks, lights, highlights
}

struct ToneCurveSection: View {
    @Binding var toneCurve: ToneCurve
    @Binding var activeMode: ToneCurveMode
    @Binding var isTATActive: Bool
    let tatHoverLuminance: Double?
    @Binding var selectedPointIndex: Int?
    @Binding var isEditorFocused: Bool
    let histogram: Histogram?
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ToneCurveEditorView(
                        toneCurve: $toneCurve,
                        activeMode: $activeMode,
                        isTATActive: $isTATActive,
                        tatHoverLuminance: tatHoverLuminance,
                        selectedPointIndex: $selectedPointIndex,
                        isEditorFocused: $isEditorFocused,
                        histogram: histogram,
                        onEditingChanged: onEditingChanged
                    )
                    .opacity(toneCurve.isEnabled ? 1.0 : 0.55)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                onEditingChanged(true)
                toneCurve.isEnabled.toggle()
                onEditingChanged(false)
            } label: {
                Image(systemName: toneCurve.isEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        toneCurve.isEnabled
                            ? (toneCurve.hasActiveEffect ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                            : DevelopTheme.labelMuted
                    )
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(toneCurve.isEnabled ? "Disable Tone Curve (Compare Before/After)" : "Enable Tone Curve")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Tone Curve")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("Reset") {
                onEditingChanged(true)
                toneCurve = .linear
                selectedPointIndex = nil
                onEditingChanged(false)
            }
            .buttonStyle(.plain)
            .font(DevelopTheme.smallActionFont)
            .foregroundStyle(toneCurve.isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
            .disabled(!toneCurve.isModified)
            .help("Reset Entire Tone Curve")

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
}

struct ToneCurveEditorView: View {
    @Binding var toneCurve: ToneCurve
    @Binding var activeMode: ToneCurveMode
    @Binding var isTATActive: Bool
    let tatHoverLuminance: Double?
    @Binding var selectedPointIndex: Int?
    @Binding var isEditorFocused: Bool
    let histogram: Histogram?
    let onEditingChanged: (Bool) -> Void

    @State private var isDraggingPoint = false
    @State private var dragStartPoint: CurvePoint? = nil
    @State private var dragLastTranslation: CGSize = .zero
    @State private var dragAccumulatedDelta: CGPoint = .zero
    @State private var isPendingDeleteDrag = false

    @State private var isDraggingParametric = false
    @State private var parametricDragX: Double = 0.5
    @State private var parametricDragLastY: CGFloat = 0
    @State private var hoveredParametricRegion: ParametricRegion? = nil

    @State private var lastPointTapIndex: Int? = nil
    @State private var lastPointTapDate: Date = .distantPast
    @State private var lastModeTap: ToneCurveMode? = nil
    @State private var lastModeTapDate: Date = .distantPast

    @State private var inputText: String = ""
    @State private var outputText: String = ""
    @FocusState private var focusedField: CoordField?

    private enum CoordField: Hashable {
        case input, output
    }

    private let hitRadius: CGFloat = 11
    private let minPointSpacing: Double = 0.015
    private let dragOutDeleteMargin: CGFloat = 28

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            adjustModeBar

            curveCanvas

            if activeMode == .parametric {
                parametricControls
            } else {
                pointCurveControls
            }
        }
        .onChange(of: activeMode) { _, _ in
            selectedPointIndex = nil
            syncCoordFieldsFromSelection()
        }
        .onChange(of: selectedPointIndex) { _, _ in
            syncCoordFieldsFromSelection()
        }
        .onChange(of: toneCurve) { _, _ in
            if let ch = activeMode.pointChannel,
               let idx = selectedPointIndex,
               !toneCurve[ch].indices.contains(idx) {
                selectedPointIndex = nil
            }
            if focusedField == nil {
                syncCoordFieldsFromSelection()
            }
        }
        .onAppear {
            syncCoordFieldsFromSelection()
        }
    }

    // MARK: - Adjust Mode Bar

    private var adjustModeBar: some View {
        HStack(spacing: 6) {
            // Leftmost standalone Targeted Adjustment Tool button
            Button {
                isTATActive.toggle()
                isEditorFocused = true
            } label: {
                TATTargetIcon(isActive: isTATActive)
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(isTATActive ? DevelopTheme.accent.opacity(0.24) : DevelopTheme.wellBackground)
                    )
                    .overlay(
                        Circle()
                            .stroke(isTATActive ? DevelopTheme.accent : DevelopTheme.border, lineWidth: isTATActive ? 1.5 : 0.9)
                    )
            }
            .buttonStyle(.plain)
            .help("Targeted Adjustment Tool — Drag up/down on image (Esc to exit)")

            Text("Adjust:")
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                ForEach(ToneCurveMode.allCases) { mode in
                    modeButton(for: mode)
                }
            }
        }
    }

    private func modeButton(for mode: ToneCurveMode) -> some View {
        let isSelected = activeMode == mode
        let isModified = toneCurve.isModeModified(mode)

        return VStack(spacing: 2) {
            Button {
                let now = Date()
                if lastModeTap == mode && now.timeIntervalSince(lastModeTapDate) < 0.35 {
                    lastModeTap = nil
                    lastModeTapDate = .distantPast
                    resetMode(mode)
                } else {
                    lastModeTap = mode
                    lastModeTapDate = now
                    activeMode = mode
                    selectedPointIndex = nil
                    isEditorFocused = true
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(DevelopTheme.wellBackground)
                        .frame(width: 22, height: 22)

                    if mode == .parametric {
                        ParametricCurveIcon(color: isSelected ? .white : DevelopTheme.labelSecondary)
                            .frame(width: 12, height: 12)
                    } else {
                        Circle()
                            .fill(channelColor(for: mode))
                            .frame(width: 11, height: 11)
                            .overlay(
                                Circle()
                                    .stroke(Color.black.opacity(0.45), lineWidth: 0.75)
                            )
                    }

                    Circle()
                        .stroke(
                            isSelected ? Color.white.opacity(0.95) : DevelopTheme.border,
                            lineWidth: isSelected ? 1.6 : 0.9
                        )
                        .frame(width: 22, height: 22)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("\(mode.displayName) Curve (Double-click or Right-click to reset)")
            .contextMenu {
                Button("Reset \(mode.displayName)") {
                    resetMode(mode)
                }
                .disabled(!isModified)

                Divider()

                Button("Reset All Tone Curve") {
                    onEditingChanged(true)
                    toneCurve = .linear
                    selectedPointIndex = nil
                    onEditingChanged(false)
                }
                .disabled(!toneCurve.isModified)
            }

            Circle()
                .fill(isModified ? DevelopTheme.accent : Color.clear)
                .frame(width: 3, height: 3)
        }
    }

    private func resetMode(_ mode: ToneCurveMode) {
        guard toneCurve.isModeModified(mode) else { return }
        onEditingChanged(true)
        toneCurve.resetMode(mode)
        if activeMode == mode {
            selectedPointIndex = nil
        }
        onEditingChanged(false)
    }

    // MARK: - Curve Canvas

    private var curveCanvas: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { context, canvasSize in
                drawChannelGuidanceGradient(in: &context, size: canvasSize)
                drawBackgroundHistogram(in: &context, size: canvasSize)
                drawGridAndDiagonal(in: &context, size: canvasSize)

                if activeMode == .parametric {
                    drawParametricSplitGuides(in: &context, size: canvasSize)
                    drawParametricEnvelope(in: &context, size: canvasSize)
                    drawParametricCurve(in: &context, size: canvasSize)
                } else {
                    drawGhostCurves(in: &context, size: canvasSize)
                    drawActivePointCurve(in: &context, size: canvasSize)
                    drawControlPoints(in: &context, size: canvasSize)
                }

                drawTATHoverIndicator(in: &context, size: canvasSize)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        isEditorFocused = true
                        if activeMode == .parametric {
                            handleParametricDragChanged(gesture, size: size)
                        } else {
                            handlePointDragChanged(gesture, size: size)
                        }
                    }
                    .onEnded { gesture in
                        if activeMode == .parametric {
                            handleParametricDragEnded()
                        } else {
                            handlePointDragEnded(gesture, size: size)
                        }
                    }
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .background(DevelopTheme.wellBackground)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(
                    isEditorFocused ? DevelopTheme.accent.opacity(0.65) : DevelopTheme.border,
                    lineWidth: 1
                )
        )
    }

    // MARK: - Point Curve Canvas Gestures

    private var activeChannel: ToneCurveChannel {
        activeMode.pointChannel ?? .rgb
    }

    private var activePoints: [CurvePoint] {
        toneCurve[activeChannel]
    }

    private func normalizedPoint(from location: CGPoint, size: CGSize) -> CurvePoint {
        let x = min(max(Double(location.x / max(size.width, 1)), 0), 1)
        let y = min(max(1.0 - Double(location.y / max(size.height, 1)), 0), 1)
        return CurvePoint(x: x, y: y)
    }

    private func viewPoint(for point: CurvePoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: CGFloat(point.x) * size.width,
            y: CGFloat(1.0 - point.y) * size.height
        )
    }

    private func nearestPointIndex(to location: CGPoint, size: CGSize) -> Int? {
        var bestIndex: Int?
        var bestDist = hitRadius
        for (i, pt) in activePoints.enumerated() {
            let vp = viewPoint(for: pt, size: size)
            let d = hypot(vp.x - location.x, vp.y - location.y)
            if d <= bestDist {
                bestDist = d
                bestIndex = i
            }
        }
        return bestIndex
    }

    private func isOutsideCanvas(_ location: CGPoint, size: CGSize) -> Bool {
        location.x < -dragOutDeleteMargin
            || location.x > size.width + dragOutDeleteMargin
            || location.y < -dragOutDeleteMargin
            || location.y > size.height + dragOutDeleteMargin
    }

    private func handlePointDragChanged(_ gesture: DragGesture.Value, size: CGSize) {
        let ch = activeChannel
        if !isDraggingPoint {
            let moved = hypot(gesture.translation.width, gesture.translation.height)
            if let hitIdx = nearestPointIndex(to: gesture.startLocation, size: size) {
                selectedPointIndex = hitIdx
                if moved < 1.5 {
                    return
                }
                isDraggingPoint = true
                dragStartPoint = toneCurve[ch][hitIdx]
                dragLastTranslation = gesture.translation
                dragAccumulatedDelta = .zero
                isPendingDeleteDrag = false
                onEditingChanged(true)
            } else {
                if moved < 1.5 {
                    return
                }
                isDraggingPoint = true
                onEditingChanged(true)
                let newPt = normalizedPoint(from: gesture.startLocation, size: size)
                let insertedIdx = insertClampedPoint(newPt, in: ch)
                selectedPointIndex = insertedIdx
                dragStartPoint = toneCurve[ch][insertedIdx]
                dragLastTranslation = gesture.translation
                dragAccumulatedDelta = .zero
                isPendingDeleteDrag = false
            }
        }

        guard isDraggingPoint,
              let idx = selectedPointIndex,
              toneCurve[ch].indices.contains(idx),
              let startPt = dragStartPoint else {
            return
        }

        let isInterior = idx > 0 && idx < toneCurve[ch].count - 1 && toneCurve[ch].count > 2
        isPendingDeleteDrag = isInterior && isOutsideCanvas(gesture.location, size: size)

        let stepDX = gesture.translation.width - dragLastTranslation.width
        let stepDY = gesture.translation.height - dragLastTranslation.height
        dragLastTranslation = gesture.translation

        let isFine = NSEvent.modifierFlags.contains(.option)
        let sensitivity: CGFloat = isFine ? 0.2 : 1.0
        dragAccumulatedDelta.x += stepDX * sensitivity
        dragAccumulatedDelta.y += stepDY * sensitivity

        let targetX = startPt.x + Double(dragAccumulatedDelta.x / max(size.width, 1))
        let targetY = startPt.y - Double(dragAccumulatedDelta.y / max(size.height, 1))
        updatePoint(at: idx, to: CurvePoint(x: targetX, y: targetY), in: ch)
        syncCoordFieldsFromSelection()
    }

    private func handlePointDragEnded(_ gesture: DragGesture.Value, size: CGSize) {
        let ch = activeChannel
        let moved = hypot(gesture.translation.width, gesture.translation.height)

        if isDraggingPoint {
            if let idx = selectedPointIndex, toneCurve[ch].indices.contains(idx) {
                let isInterior = idx > 0 && idx < toneCurve[ch].count - 1 && toneCurve[ch].count > 2
                if isInterior && isOutsideCanvas(gesture.location, size: size) {
                    var pts = toneCurve[ch]
                    pts.remove(at: idx)
                    toneCurve[ch] = pts
                    selectedPointIndex = nil
                }
            }
            isDraggingPoint = false
            isPendingDeleteDrag = false
            dragStartPoint = nil
            dragLastTranslation = .zero
            dragAccumulatedDelta = .zero
            syncCoordFieldsFromSelection()
            onEditingChanged(false)
            return
        }

        guard moved < 2.5 else { return }

        if let hitIdx = nearestPointIndex(to: gesture.location, size: size) {
            let now = Date()
            if lastPointTapIndex == hitIdx && now.timeIntervalSince(lastPointTapDate) < 0.35 {
                lastPointTapIndex = nil
                lastPointTapDate = .distantPast
                handleDoubleClickPoint(at: hitIdx, in: ch)
            } else {
                selectedPointIndex = hitIdx
                lastPointTapIndex = hitIdx
                lastPointTapDate = now
            }
        } else {
            let newPt = normalizedPoint(from: gesture.location, size: size)
            onEditingChanged(true)
            selectedPointIndex = insertClampedPoint(newPt, in: ch)
            onEditingChanged(false)
            lastPointTapIndex = nil
            lastPointTapDate = .distantPast
        }
        syncCoordFieldsFromSelection()
    }

    private func handleDoubleClickPoint(at hitIdx: Int, in channel: ToneCurveChannel) {
        var pts = toneCurve[channel]
        guard pts.indices.contains(hitIdx) else { return }
        if hitIdx == 0 {
            onEditingChanged(true)
            pts[0] = CurvePoint(x: 0, y: 0)
            toneCurve[channel] = pts
            onEditingChanged(false)
        } else if hitIdx == pts.count - 1 {
            onEditingChanged(true)
            pts[pts.count - 1] = CurvePoint(x: 1, y: 1)
            toneCurve[channel] = pts
            onEditingChanged(false)
        } else if pts.count > 2 {
            onEditingChanged(true)
            pts.remove(at: hitIdx)
            toneCurve[channel] = pts
            selectedPointIndex = nil
            onEditingChanged(false)
        }
    }

    private func insertClampedPoint(_ point: CurvePoint, in channel: ToneCurveChannel) -> Int {
        var pts = toneCurve[channel]
        if pts.isEmpty {
            pts = ToneCurve.linearPoints
        }
        let clampedX = min(max(point.x, 0), 1)
        let clampedY = min(max(point.y, 0), 1)

        let insertIdx = pts.firstIndex(where: { $0.x > clampedX }) ?? pts.count
        var finalX = clampedX
        if insertIdx > 0 {
            finalX = max(finalX, pts[insertIdx - 1].x + minPointSpacing)
        }
        if insertIdx < pts.count {
            finalX = min(finalX, pts[insertIdx].x - minPointSpacing)
        }
        if insertIdx > 0 && insertIdx < pts.count && pts[insertIdx].x - pts[insertIdx - 1].x < minPointSpacing * 2 {
            finalX = (pts[insertIdx - 1].x + pts[insertIdx].x) * 0.5
        }
        let inserted = CurvePoint(x: min(max(finalX, 0), 1), y: clampedY)
        pts.insert(inserted, at: insertIdx)
        pts.sort { $0.x < $1.x }
        toneCurve[channel] = pts
        return pts.firstIndex(of: inserted) ?? min(insertIdx, pts.count - 1)
    }

    private func updatePoint(at index: Int, to target: CurvePoint, in channel: ToneCurveChannel) {
        var pts = toneCurve[channel]
        guard pts.indices.contains(index) else { return }
        let minX: Double = index == 0 ? 0.0 : pts[index - 1].x + minPointSpacing
        let maxX: Double = index == pts.count - 1 ? 1.0 : pts[index + 1].x - minPointSpacing
        let clampedX = min(max(target.x, minX), max(minX, maxX))
        let clampedY = min(max(target.y, 0.0), 1.0)
        pts[index] = CurvePoint(x: clampedX, y: clampedY)
        toneCurve[channel] = pts
    }

    // MARK: - Parametric Canvas Drag

    private func handleParametricDragChanged(_ gesture: DragGesture.Value, size: CGSize) {
        if !isDraggingParametric {
            let moved = hypot(gesture.translation.width, gesture.translation.height)
            guard moved >= 1.5 else { return }
            isDraggingParametric = true
            parametricDragX = min(1.0, max(0.0, Double(gesture.startLocation.x / max(size.width, 1))))
            parametricDragLastY = gesture.translation.height
            onEditingChanged(true)
        }

        let deltaY = gesture.translation.height - parametricDragLastY
        parametricDragLastY = gesture.translation.height
        let isFine = NSEvent.modifierFlags.contains(.option)
        let scale = isFine ? 0.25 : 0.85

        let w = ToneCurveLUT.parametricBasisWeights(at: parametricDragX, parametric: toneCurve.parametric)
        let maxW = max(w.shadows, w.darks, w.lights, w.highlights)
        guard maxW > 1e-4 else { return }

        let amount = Double(-deltaY) * scale
        var p = toneCurve.parametric
        if w.shadows / maxW >= 0.15 {
            p.shadows = clamp100(p.shadows + amount * (w.shadows / maxW))
        }
        if w.darks / maxW >= 0.15 {
            p.darks = clamp100(p.darks + amount * (w.darks / maxW))
        }
        if w.lights / maxW >= 0.15 {
            p.lights = clamp100(p.lights + amount * (w.lights / maxW))
        }
        if w.highlights / maxW >= 0.15 {
            p.highlights = clamp100(p.highlights + amount * (w.highlights / maxW))
        }
        toneCurve.parametric = p
    }

    private func handleParametricDragEnded() {
        if isDraggingParametric {
            isDraggingParametric = false
            onEditingChanged(false)
        }
    }

    private func clamp100(_ v: Double) -> Double {
        min(100.0, max(-100.0, v)).rounded()
    }

    // MARK: - Canvas Drawing

    private func drawChannelGuidanceGradient(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let gradient: Gradient?
        switch activeMode {
        case .parametric, .rgb:
            gradient = nil
        case .red:
            gradient = Gradient(colors: [
                Color(red: 0.92, green: 0.22, blue: 0.22).opacity(0.18),
                Color.clear,
                Color(red: 0.15, green: 0.78, blue: 0.84).opacity(0.18),
            ])
        case .green:
            gradient = Gradient(colors: [
                Color(red: 0.22, green: 0.86, blue: 0.36).opacity(0.16),
                Color.clear,
                Color(red: 0.86, green: 0.22, blue: 0.78).opacity(0.16),
            ])
        case .blue:
            gradient = Gradient(colors: [
                Color(red: 0.24, green: 0.48, blue: 0.96).opacity(0.18),
                Color.clear,
                Color(red: 0.92, green: 0.84, blue: 0.18).opacity(0.16),
            ])
        }
        if let gradient {
            context.fill(
                Path(rect),
                with: .linearGradient(
                    gradient,
                    startPoint: .zero,
                    endPoint: CGPoint(x: size.width, y: size.height)
                )
            )
        }
    }

    private func drawBackgroundHistogram(in context: inout GraphicsContext, size: CGSize) {
        guard let histogram else { return }
        let bins: [Float]
        let fillColor: Color
        switch activeMode {
        case .parametric, .rgb:
            bins = histogram.luminance
            fillColor = Color.white.opacity(0.11)
        case .red:
            bins = histogram.red
            fillColor = Color(red: 1.0, green: 0.35, blue: 0.35).opacity(0.16)
        case .green:
            bins = histogram.green
            fillColor = Color(red: 0.35, green: 0.90, blue: 0.45).opacity(0.15)
        case .blue:
            bins = histogram.blue
            fillColor = Color(red: 0.38, green: 0.62, blue: 1.0).opacity(0.17)
        }
        guard bins.count >= 2 else { return }

        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for i in 0..<bins.count {
            let x = (CGFloat(i) / CGFloat(bins.count - 1)) * size.width
            let v = CGFloat(min(max(bins[i], 0), 1))
            let y = size.height - v * (size.height * 0.9)
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(fillColor))
    }

    private func drawGridAndDiagonal(in context: inout GraphicsContext, size: CGSize) {
        for i in 1...3 {
            let f = CGFloat(i) / 4.0
            var h = Path()
            h.move(to: CGPoint(x: 0, y: size.height * f))
            h.addLine(to: CGPoint(x: size.width, y: size.height * f))
            context.stroke(h, with: .color(.white.opacity(0.09)), lineWidth: 1)

            var v = Path()
            v.move(to: CGPoint(x: size.width * f, y: 0))
            v.addLine(to: CGPoint(x: size.width * f, y: size.height))
            context.stroke(v, with: .color(.white.opacity(0.09)), lineWidth: 1)
        }

        var diag = Path()
        diag.move(to: CGPoint(x: 0, y: size.height))
        diag.addLine(to: CGPoint(x: size.width, y: 0))
        context.stroke(
            diag,
            with: .color(.white.opacity(0.16)),
            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
        )
    }

    private func drawParametricSplitGuides(in context: inout GraphicsContext, size: CGSize) {
        let splits = toneCurve.parametric.clampedSplits()
        for xNorm in [splits.shadow, splits.midtone, splits.highlight] {
            let x = CGFloat(xNorm) * size.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(
                line,
                with: .color(.white.opacity(0.14)),
                style: StrokeStyle(lineWidth: 1, dash: [2, 3])
            )
        }
    }

    private func drawParametricEnvelope(in context: inout GraphicsContext, size: CGSize) {
        guard let region = hoveredParametricRegion else { return }
        let samples = 64
        var upper: [CGPoint] = []
        var lower: [CGPoint] = []
        upper.reserveCapacity(samples + 1)
        lower.reserveCapacity(samples + 1)

        var maxParams = toneCurve.parametric
        var minParams = toneCurve.parametric
        switch region {
        case .shadows:
            maxParams.shadows = 100
            minParams.shadows = -100
        case .darks:
            maxParams.darks = 100
            minParams.darks = -100
        case .lights:
            maxParams.lights = 100
            minParams.lights = -100
        case .highlights:
            maxParams.highlights = 100
            minParams.highlights = -100
        }

        let xs = (0...samples).map { Double($0) / Double(samples) }
        let yMax = ToneCurveLUT.evaluateParametricCurve(maxParams, at: xs)
        let yMin = ToneCurveLUT.evaluateParametricCurve(minParams, at: xs)

        for i in 0...samples {
            let x = CGFloat(xs[i]) * size.width
            upper.append(CGPoint(x: x, y: CGFloat(1.0 - yMax[i]) * size.height))
            lower.append(CGPoint(x: x, y: CGFloat(1.0 - yMin[i]) * size.height))
        }

        var band = Path()
        band.move(to: upper[0])
        for pt in upper.dropFirst() {
            band.addLine(to: pt)
        }
        for pt in lower.reversed() {
            band.addLine(to: pt)
        }
        band.closeSubpath()
        context.fill(band, with: .color(Color.white.opacity(0.08)))
    }

    private func drawParametricCurve(in context: inout GraphicsContext, size: CGSize) {
        let samples = 128
        let xs = (0...samples).map { Double($0) / Double(samples) }
        let ys = ToneCurveLUT.evaluateParametricCurve(toneCurve.parametric, at: xs)

        var path = Path()
        for i in 0...samples {
            let pt = CGPoint(x: CGFloat(xs[i]) * size.width, y: CGFloat(1.0 - ys[i]) * size.height)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        context.stroke(path, with: .color(Color.white.opacity(0.92)), lineWidth: 1.85)
    }

    private func drawGhostCurves(in context: inout GraphicsContext, size: CGSize) {
        for channel in ToneCurveChannel.allCases where channel != activeChannel {
            guard toneCurve.isChannelModified(channel) else { continue }
            drawSplineCurve(
                points: toneCurve[channel],
                color: channelColor(for: channel).opacity(0.25),
                lineWidth: 1.15,
                in: &context,
                size: size
            )
        }
    }

    private func drawActivePointCurve(in context: inout GraphicsContext, size: CGSize) {
        var pts = activePoints
        if isPendingDeleteDrag, let idx = selectedPointIndex, pts.indices.contains(idx), pts.count > 2 {
            pts.remove(at: idx)
        }
        drawSplineCurve(
            points: pts,
            color: channelColor(for: activeChannel).opacity(0.94),
            lineWidth: 1.85,
            in: &context,
            size: size
        )
    }

    private func drawSplineCurve(
        points: [CurvePoint],
        color: Color,
        lineWidth: CGFloat,
        in context: inout GraphicsContext,
        size: CGSize
    ) {
        let samples = 128
        let xs = (0...samples).map { Double($0) / Double(samples) }
        let ys = ToneCurveLUT.evaluateCurve(points, at: xs)
        var path = Path()
        for i in 0...samples {
            let pt = CGPoint(x: CGFloat(xs[i]) * size.width, y: CGFloat(1.0 - ys[i]) * size.height)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        context.stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    private func drawControlPoints(in context: inout GraphicsContext, size: CGSize) {
        let strokeColor = channelColor(for: activeChannel)
        for (idx, pt) in activePoints.enumerated() {
            if isPendingDeleteDrag && idx == selectedPointIndex {
                continue
            }
            let center = viewPoint(for: pt, size: size)
            let isSelected = idx == selectedPointIndex
            let r: CGFloat = isSelected ? 4.8 : 3.6
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            if isSelected {
                let outer = rect.insetBy(dx: -2.5, dy: -2.5)
                context.stroke(Path(ellipseIn: outer), with: .color(.white.opacity(0.75)), lineWidth: 1.1)
                context.fill(Path(ellipseIn: rect), with: .color(strokeColor))
                context.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.8)), lineWidth: 1.2)
            } else {
                context.fill(Path(ellipseIn: rect), with: .color(strokeColor))
                context.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.8)), lineWidth: 1.15)
            }
        }
    }

    private func drawTATHoverIndicator(in context: inout GraphicsContext, size: CGSize) {
        guard isTATActive, let lum = tatHoverLuminance else { return }
        let clampedX = min(1.0, max(0.0, lum))
        let yVal: Double
        if activeMode == .parametric {
            yVal = ToneCurveLUT.evaluateParametricCurve(toneCurve.parametric, at: [clampedX]).first ?? clampedX
        } else {
            yVal = ToneCurveLUT.evaluateCurve(activePoints, at: [clampedX]).first ?? clampedX
        }

        let xPx = CGFloat(clampedX) * size.width
        let yPx = CGFloat(1.0 - yVal) * size.height

        var vLine = Path()
        vLine.move(to: CGPoint(x: xPx, y: 0))
        vLine.addLine(to: CGPoint(x: xPx, y: size.height))
        context.stroke(vLine, with: .color(DevelopTheme.accent.opacity(0.42)), lineWidth: 1)

        let ringRect = CGRect(x: xPx - 5.5, y: yPx - 5.5, width: 11, height: 11)
        context.stroke(Path(ellipseIn: ringRect), with: .color(DevelopTheme.accent), lineWidth: 1.6)
    }

    // MARK: - Parametric Bottom Controls

    private var parametricControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            ParametricSplitBar(
                parametric: $toneCurve.parametric,
                onEditingChanged: onEditingChanged
            )

            ParameterSlider(
                title: "Highlights",
                value: $toneCurve.parametric.highlights,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )
            .onHover { hovering in
                hoveredParametricRegion = hovering ? .highlights : (hoveredParametricRegion == .highlights ? nil : hoveredParametricRegion)
            }

            ParameterSlider(
                title: "Lights",
                value: $toneCurve.parametric.lights,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )
            .onHover { hovering in
                hoveredParametricRegion = hovering ? .lights : (hoveredParametricRegion == .lights ? nil : hoveredParametricRegion)
            }

            ParameterSlider(
                title: "Darks",
                value: $toneCurve.parametric.darks,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )
            .onHover { hovering in
                hoveredParametricRegion = hovering ? .darks : (hoveredParametricRegion == .darks ? nil : hoveredParametricRegion)
            }

            ParameterSlider(
                title: "Shadows",
                value: $toneCurve.parametric.shadows,
                range: -100...100,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onEditingChanged: onEditingChanged
            )
            .onHover { hovering in
                hoveredParametricRegion = hovering ? .shadows : (hoveredParametricRegion == .shadows ? nil : hoveredParametricRegion)
            }
        }
    }

    // MARK: - Point Curve Bottom Controls

    private var pointCurveControls: some View {
        let isRGBMode = (activeMode == .rgb)
        let currentPreset = PointCurvePreset.detect(for: activePoints)
        let hasSelected = selectedPointIndex.flatMap { activePoints.indices.contains($0) ? $0 : nil } != nil

        return VStack(alignment: .leading, spacing: 7) {
            ParameterSlider(
                title: "Refine Saturation",
                value: $toneCurve.refineSaturation,
                range: 0...100,
                defaultValue: 100,
                step: 1,
                decimals: 0,
                onEditingChanged: onEditingChanged
            )
            .disabled(!isRGBMode)
            .opacity(isRGBMode ? 1.0 : 0.38)

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Text("Input:")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    TextField("—", text: $inputText)
                        .textFieldStyle(.plain)
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(hasSelected ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .input)
                        .disabled(!hasSelected)
                        .frame(width: 38)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.fieldBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(focusedField == .input ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                        )
                        .onSubmit {
                            commitCoordEdit(isInput: true)
                        }
                        .onChange(of: focusedField) { oldField, newField in
                            if oldField == .input && newField != .input {
                                commitCoordEdit(isInput: true)
                            }
                        }
                }

                Spacer()

                HStack(spacing: 4) {
                    Text("Output:")
                        .font(DevelopTheme.labelFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                    TextField("—", text: $outputText)
                        .textFieldStyle(.plain)
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(hasSelected ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .output)
                        .disabled(!hasSelected)
                        .frame(width: 38)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(DevelopTheme.fieldBackground)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(focusedField == .output ? DevelopTheme.accent : DevelopTheme.border, lineWidth: 1)
                        )
                        .onSubmit {
                            commitCoordEdit(isInput: false)
                        }
                        .onChange(of: focusedField) { oldField, newField in
                            if oldField == .output && newField != .output {
                                commitCoordEdit(isInput: false)
                            }
                        }
                }
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
                .padding(.vertical, 1)

            HStack(spacing: 8) {
                Text("Point Curve:")
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)

                Spacer()

                Menu {
                    ForEach(PointCurvePreset.selectablePresets) { preset in
                        Button {
                            applyPointPreset(preset)
                        } label: {
                            HStack {
                                Text(preset.rawValue)
                                if currentPreset == preset {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(currentPreset.rawValue)
                            .font(DevelopTheme.labelFont)
                            .foregroundStyle(DevelopTheme.labelPrimary)
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(DevelopTheme.fieldBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(DevelopTheme.border, lineWidth: 0.9)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private func applyPointPreset(_ preset: PointCurvePreset) {
        let ch = activeChannel
        onEditingChanged(true)
        toneCurve[ch] = preset.points
        selectedPointIndex = nil
        onEditingChanged(false)
    }

    private func syncCoordFieldsFromSelection() {
        guard activeMode != .parametric,
              let idx = selectedPointIndex,
              activePoints.indices.contains(idx) else {
            inputText = ""
            outputText = ""
            return
        }
        let pt = activePoints[idx]
        inputText = "\(Int((pt.x * 255.0).rounded()))"
        outputText = "\(Int((pt.y * 255.0).rounded()))"
    }

    private func commitCoordEdit(isInput: Bool) {
        guard activeMode != .parametric,
              let idx = selectedPointIndex,
              activePoints.indices.contains(idx) else {
            syncCoordFieldsFromSelection()
            return
        }

        let ch = activeChannel
        let raw = (isInput ? inputText : outputText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedInt = Int(raw) else {
            syncCoordFieldsFromSelection()
            return
        }
        let clamped255 = min(255, max(0, parsedInt))
        let val = Double(clamped255) / 255.0
        var target = activePoints[idx]
        if isInput {
            if idx == 0 || idx == activePoints.count - 1 {
                // Endpoints keep x=0 or x=1
                syncCoordFieldsFromSelection()
                return
            }
            target.x = val
        } else {
            target.y = val
        }

        onEditingChanged(true)
        updatePoint(at: idx, to: target, in: ch)
        onEditingChanged(false)
        syncCoordFieldsFromSelection()
    }

    // MARK: - Colors

    private func channelColor(for mode: ToneCurveMode) -> Color {
        switch mode {
        case .parametric, .rgb: .white
        case .red: Color(red: 0.95, green: 0.28, blue: 0.28)
        case .green: Color(red: 0.30, green: 0.88, blue: 0.42)
        case .blue: Color(red: 0.34, green: 0.60, blue: 0.98)
        }
    }

    private func channelColor(for channel: ToneCurveChannel) -> Color {
        switch channel {
        case .rgb: .white
        case .red: Color(red: 0.95, green: 0.28, blue: 0.28)
        case .green: Color(red: 0.30, green: 0.88, blue: 0.42)
        case .blue: Color(red: 0.34, green: 0.60, blue: 0.98)
        }
    }
}

// MARK: - Parametric Split Bar

private struct ParametricSplitBar: View {
    @Binding var parametric: ParametricCurveSettings
    let onEditingChanged: (Bool) -> Void

    @State private var activeHandle: Int? = nil
    @State private var dragStartSplit: Double = 0
    @State private var dragLastTranslationX: CGFloat = 0
    @State private var dragAccumulatedX: CGFloat = 0
    @State private var lastTapHandle: Int? = nil
    @State private var lastTapDate: Date = .distantPast

    private let minGap = 0.08
    private let outerMargin = 0.05

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let splits = parametric.clampedSplits()
            let positions = [splits.shadow, splits.midtone, splits.highlight]

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.08), Color(white: 0.50), Color(white: 0.92)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(DevelopTheme.border, lineWidth: 0.75)
                    )

                ForEach(0..<3, id: \.self) { idx in
                    let x = CGFloat(positions[idx]) * w
                    SplitHandleTriangle()
                        .fill(activeHandle == idx ? DevelopTheme.accent : DevelopTheme.sliderThumb)
                        .overlay(
                            SplitHandleTriangle()
                                .stroke(Color.black.opacity(0.65), lineWidth: 0.75)
                        )
                        .frame(width: 9, height: 8)
                        .position(x: x, y: 11)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if activeHandle == nil {
                            let hit = nearestHandle(toX: gesture.startLocation.x, width: w, positions: positions)
                            activeHandle = hit
                            dragStartSplit = positions[hit]
                            dragLastTranslationX = 0
                            dragAccumulatedX = 0
                            onEditingChanged(true)
                        }
                        guard let idx = activeHandle else { return }
                        let stepDX = gesture.translation.width - dragLastTranslationX
                        dragLastTranslationX = gesture.translation.width
                        let isFine = NSEvent.modifierFlags.contains(.option)
                        dragAccumulatedX += stepDX * (isFine ? 0.2 : 1.0)
                        let nextVal = dragStartSplit + Double(dragAccumulatedX / w)
                        updateSplit(at: idx, to: nextVal)
                    }
                    .onEnded { gesture in
                        let moved = hypot(gesture.translation.width, gesture.translation.height)
                        let endedHandle = activeHandle
                        activeHandle = nil
                        onEditingChanged(false)

                        if moved < 2.5, let idx = endedHandle {
                            let now = Date()
                            if lastTapHandle == idx && now.timeIntervalSince(lastTapDate) < 0.35 {
                                lastTapHandle = nil
                                lastTapDate = .distantPast
                                resetSplit(at: idx)
                            } else {
                                lastTapHandle = idx
                                lastTapDate = now
                            }
                        }
                    }
            )
        }
        .frame(height: 17)
    }

    private func nearestHandle(toX x: CGFloat, width: CGFloat, positions: [Double]) -> Int {
        var bestIdx = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, pos) in positions.enumerated() {
            let hx = CGFloat(pos) * width
            let d = abs(hx - x)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    private func updateSplit(at index: Int, to raw: Double) {
        let splits = parametric.clampedSplits()
        var next = parametric
        switch index {
        case 0:
            next.shadowSplit = min(max(raw, outerMargin), splits.midtone - minGap)
        case 1:
            next.midtoneSplit = min(max(raw, splits.shadow + minGap), splits.highlight - minGap)
        default:
            next.highlightSplit = min(max(raw, splits.midtone + minGap), 1.0 - outerMargin)
        }
        parametric = next
    }

    private func resetSplit(at index: Int) {
        onEditingChanged(true)
        let splits = parametric.clampedSplits()
        var next = parametric
        switch index {
        case 0:
            next.shadowSplit = min(0.25, splits.midtone - minGap)
        case 1:
            next.midtoneSplit = min(max(0.50, splits.shadow + minGap), splits.highlight - minGap)
        default:
            next.highlightSplit = max(0.75, splits.midtone + minGap)
        }
        parametric = next
        onEditingChanged(false)
    }
}

private struct SplitHandleTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Custom Vector Icons

private struct TATTargetIcon: View {
    let isActive: Bool

    var body: some View {
        let color: Color = isActive ? DevelopTheme.accent : DevelopTheme.labelPrimary
        ZStack {
            Circle()
                .stroke(color, lineWidth: 1.25)
                .frame(width: 12, height: 12)
            Circle()
                .stroke(color, lineWidth: 1.25)
                .frame(width: 5.5, height: 5.5)
        }
    }
}

private struct ParametricCurveIcon: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 1, y: size.height - 1))
            path.addCurve(
                to: CGPoint(x: size.width - 1, y: 1),
                control1: CGPoint(x: size.width * 0.45, y: size.height - 1),
                control2: CGPoint(x: size.width * 0.55, y: 1)
            )
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }
}
