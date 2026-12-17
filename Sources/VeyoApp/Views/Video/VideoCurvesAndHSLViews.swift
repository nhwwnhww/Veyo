import DevelopPanels
import EditEngine
import SwiftUI

/// 4-channel Monotone Cubic Spline Curves editor (`Luma | R | G | B`) for Video Color workbench.
/// Curves are evaluated locally for smooth preview and baked on change to a 256×1 `.rgba16Float`
/// 1D LUT texture in `VideoMetalRenderer` (zero CPU overhead during playback).
struct VideoCurvesSectionView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    let curves: VideoCurvesSettings
    var isDeckMode: Bool = false

    @State private var selectedChannel: VideoCurveChannel = .luma
    @State private var activePointIndex: Int?
    @State private var lastTapIndex: Int?
    @State private var lastTapTime: Date = .distantPast

    private let hitRadius: CGFloat = 11
    private let minPointSpacing: Double = 0.02
    private let canvasInset: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: isDeckMode ? 6 : 10) {
            if !isDeckMode {
                HStack(spacing: 6) {
                    Text("Curves")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)

                    Spacer()

                    if !curves.isIdentity {
                        Button("Reset All") {
                            activePointIndex = nil
                            workspace.resetActiveCurves()
                        }
                        .font(DevelopTheme.smallActionFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(DevelopTheme.accent)
                    }
                }
            }

            HStack(spacing: 4) {
                ForEach(VideoCurveChannel.allCases) { channel in
                    let isSelected = selectedChannel == channel
                    let isMod = curves.isChannelModified(channel)
                    Button {
                        selectedChannel = channel
                        activePointIndex = nil
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(color(for: channel))
                                .frame(width: 6, height: 6)
                            Text(channel.displayName)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                                .lineLimit(1)
                            if isMod {
                                Circle()
                                    .fill(DevelopTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(isSelected ? Color(white: 0.24) : DevelopTheme.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isSelected ? color(for: channel).opacity(0.85) : DevelopTheme.border, lineWidth: 1)
                        )
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    activePointIndex = nil
                    workspace.resetActiveCurves(channel: selectedChannel)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(curves.isChannelModified(selectedChannel) ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)
                        .frame(width: 22, height: 22)
                        .background(DevelopTheme.fieldBackground)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(!curves.isChannelModified(selectedChannel))
                .help("Reset \(selectedChannel.displayName) Curve")

                if isDeckMode && !curves.isIdentity {
                    Button("Reset") {
                        activePointIndex = nil
                        workspace.resetActiveCurves()
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(DevelopTheme.accent)
                    .padding(.horizontal, 4)
                    .help("Reset All Curves")
                }
            }

            curveCanvasBox

            HStack {
                if let idx = activePointIndex,
                   curves[selectedChannel].indices.contains(idx) {
                    let pt = curves[selectedChannel][idx]
                    Text("In \(Int((pt.x * 100).rounded()))% · Out \(Int((pt.y * 100).rounded()))%")
                        .font(DevelopTheme.valueFont)
                        .foregroundStyle(DevelopTheme.labelSecondary)
                } else {
                    Text("Click to add · Drag · Double-click point to remove")
                        .font(.system(size: 9.5))
                        .foregroundStyle(DevelopTheme.labelMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
            }
        }
        .padding(isDeckMode ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: isDeckMode ? .infinity : nil, alignment: .topLeading)
    }

    @ViewBuilder
    private var curveCanvasBox: some View {
        let plot = GeometryReader { geo in
            let inset = canvasInset
            let plotSize = CGSize(
                width: max(1, geo.size.width - inset * 2),
                height: max(1, geo.size.height - inset * 2)
            )
            Canvas { context, _ in
                context.translateBy(x: inset, y: inset)
                drawGrid(in: &context, size: plotSize)
                drawReferenceCurves(in: &context, size: plotSize)
                drawSplineCurve(
                    points: curves[selectedChannel],
                    color: color(for: selectedChannel),
                    lineWidth: 1.75,
                    in: &context,
                    size: plotSize
                )
                drawControlPoints(points: curves[selectedChannel], in: &context, size: plotSize)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let adjusted = CGPoint(
                            x: value.location.x - inset,
                            y: value.location.y - inset
                        )
                        let adjustedStart = CGPoint(
                            x: value.startLocation.x - inset,
                            y: value.startLocation.y - inset
                        )
                        handleDragChanged(location: adjusted, startLocation: adjustedStart, size: plotSize)
                    }
                    .onEnded { value in
                        handleDragEnded(value, size: plotSize)
                    }
            )
        }
        .background(DevelopTheme.wellBackground)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(DevelopTheme.border, lineWidth: 1)
        )

        if isDeckMode {
            plot
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(minHeight: 110)
        } else {
            plot
                .aspectRatio(0.95, contentMode: .fit)
                .frame(minHeight: 220)
        }
    }

    private func color(for channel: VideoCurveChannel) -> Color {
        switch channel {
        case .luma: .white
        case .red: Color(red: 1.0, green: 0.35, blue: 0.35)
        case .green: Color(red: 0.35, green: 0.92, blue: 0.45)
        case .blue: Color(red: 0.40, green: 0.65, blue: 1.0)
        }
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        var gridPath = Path()
        for step in 1...3 {
            let frac = CGFloat(step) / 4.0
            gridPath.move(to: CGPoint(x: size.width * frac, y: 0))
            gridPath.addLine(to: CGPoint(x: size.width * frac, y: size.height))
            gridPath.move(to: CGPoint(x: 0, y: size.height * frac))
            gridPath.addLine(to: CGPoint(x: size.width, y: size.height * frac))
        }
        context.stroke(gridPath, with: .color(Color.white.opacity(0.08)), lineWidth: 0.75)

        var diagPath = Path()
        diagPath.move(to: CGPoint(x: 0, y: size.height))
        diagPath.addLine(to: CGPoint(x: size.width, y: 0))
        context.stroke(
            diagPath,
            with: .color(Color.white.opacity(0.16)),
            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
        )
    }

    private func drawReferenceCurves(in context: inout GraphicsContext, size: CGSize) {
        for channel in VideoCurveChannel.allCases where channel != selectedChannel {
            if curves.isChannelModified(channel) {
                drawSplineCurve(
                    points: curves[channel],
                    color: color(for: channel).opacity(0.32),
                    lineWidth: 1.0,
                    in: &context,
                    size: size
                )
            }
        }
    }

    private func drawSplineCurve(
        points: [VideoCurvePoint],
        color: Color,
        lineWidth: CGFloat,
        in context: inout GraphicsContext,
        size: CGSize
    ) {
        let steps = 96
        var path = Path()
        for s in 0...steps {
            let x = Double(s) / Double(steps)
            let y = VideoCurvesSettings.evaluateMonotoneSpline(points: points, at: x)
            let pt = CGPoint(x: CGFloat(x) * size.width, y: (1.0 - CGFloat(y)) * size.height)
            if s == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        context.stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    private func drawControlPoints(points: [VideoCurvePoint], in context: inout GraphicsContext, size: CGSize) {
        for (idx, pt) in points.enumerated() {
            let center = CGPoint(x: CGFloat(pt.x) * size.width, y: (1.0 - CGFloat(pt.y)) * size.height)
            let isSelected = idx == activePointIndex
            let radius: CGFloat = isSelected ? 5.0 : 4.0
            let circle = Path(ellipseIn: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            context.fill(circle, with: .color(isSelected ? DevelopTheme.accent : color(for: selectedChannel)))
            context.stroke(circle, with: .color(.black.opacity(0.85)), lineWidth: 1.25)
        }
    }

    private func handleDragChanged(location: CGPoint, startLocation: CGPoint, size: CGSize) {
        let pts = curves[selectedChannel]
        let nx = min(max(Double(location.x / max(size.width, 1)), 0), 1)
        let ny = min(max(1.0 - Double(location.y / max(size.height, 1)), 0), 1)

        if activePointIndex == nil {
            if let hitIdx = nearestPointIndex(to: startLocation, in: pts, size: size) {
                activePointIndex = hitIdx
            } else {
                var inserted = pts
                inserted.append(VideoCurvePoint(x: nx, y: ny))
                let normalized = VideoCurvesSettings.normalizedPoints(inserted)
                if let newIdx = normalized.firstIndex(where: { abs($0.x - nx) < 0.015 }) {
                    activePointIndex = newIdx
                }
                updateChannel(normalized)
                return
            }
        }

        guard let idx = activePointIndex, pts.indices.contains(idx) else { return }
        var updated = pts
        if idx == 0 {
            updated[0] = VideoCurvePoint(x: 0, y: ny)
        } else if idx == updated.count - 1 {
            updated[updated.count - 1] = VideoCurvePoint(x: 1, y: ny)
        } else {
            let minX = updated[idx - 1].x + minPointSpacing
            let maxX = updated[idx + 1].x - minPointSpacing
            let clampedX = min(max(nx, minX), max(minX, maxX))
            updated[idx] = VideoCurvePoint(x: clampedX, y: ny)
        }
        updateChannel(updated)
    }

    private func handleDragEnded(_ value: DragGesture.Value, size: CGSize) {
        let moved = hypot(value.translation.width, value.translation.height)
        if moved < 3.5, let idx = activePointIndex {
            let now = Date()
            if lastTapIndex == idx && now.timeIntervalSince(lastTapTime) < 0.35 {
                let pts = curves[selectedChannel]
                if idx > 0 && idx < pts.count - 1 {
                    var trimmed = pts
                    trimmed.remove(at: idx)
                    updateChannel(trimmed)
                    activePointIndex = nil
                    lastTapIndex = nil
                    return
                }
            }
            lastTapIndex = idx
            lastTapTime = now
        }
        activePointIndex = nil
    }

    private func nearestPointIndex(
        to location: CGPoint,
        in points: [VideoCurvePoint],
        size: CGSize
    ) -> Int? {
        var bestIdx: Int?
        var bestDist = hitRadius
        for (idx, pt) in points.enumerated() {
            let p = CGPoint(x: CGFloat(pt.x) * size.width, y: (1.0 - CGFloat(pt.y)) * size.height)
            let d = hypot(p.x - location.x, p.y - location.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func updateChannel(_ points: [VideoCurvePoint]) {
        let ch = selectedChannel
        workspace.updateActiveTimelineGrade { grade in
            grade.curves[ch] = points
        }
    }
}

/// 8-band HSL secondary color editor (`Red`..`Magenta`) for Video Color workbench.
struct VideoHSLSectionView: View {
    @ObservedObject var workspace: VideoWorkspaceState
    let hsl: VideoHSLSettings
    var isDeckMode: Bool = false

    @State private var selectedBand: VideoHSLColorBand = .red

    var body: some View {
        VStack(alignment: .leading, spacing: isDeckMode ? 7 : 10) {
            if !isDeckMode {
                HStack(spacing: 6) {
                    Text("HSL Secondary")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)

                    Spacer()

                    if !hsl.isDefault {
                        Button("Reset All") {
                            workspace.resetActiveHSL()
                        }
                        .font(DevelopTheme.smallActionFont)
                        .buttonStyle(.borderless)
                        .foregroundStyle(DevelopTheme.accent)
                    }
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 4)], spacing: 4) {
                ForEach(VideoHSLColorBand.allCases) { band in
                    let isSelected = selectedBand == band
                    let isMod = !hsl[band].isZero
                    Button {
                        selectedBand = band
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(swatchColor(for: band))
                                .frame(width: 7, height: 7)
                            Text(band.displayName)
                                .font(.system(size: 9.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? .white : DevelopTheme.labelSecondary)
                                .lineLimit(1)
                            if isMod {
                                Circle()
                                    .fill(DevelopTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .background(isSelected ? Color(white: 0.24) : DevelopTheme.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(isSelected ? swatchColor(for: band).opacity(0.9) : DevelopTheme.border, lineWidth: 1)
                        )
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Text("\(selectedBand.displayName) Range")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(DevelopTheme.labelSecondary)
                Spacer()
                if !hsl[selectedBand].isZero {
                    Button("Reset \(selectedBand.displayName)") {
                        workspace.resetActiveHSL(band: selectedBand)
                    }
                    .font(.system(size: 10))
                    .buttonStyle(.borderless)
                }
                if isDeckMode && !hsl.isDefault {
                    Button("Reset All") {
                        workspace.resetActiveHSL()
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.borderless)
                    .foregroundStyle(DevelopTheme.accent)
                }
            }

            ParameterSlider(
                title: "Hue",
                value: bandBinding(\.hue),
                range: VideoHSLChannelAdjustment.range,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onReset: {
                    let b = selectedBand
                    workspace.updateActiveTimelineGrade { $0.hsl[b].hue = 0 }
                },
                onEditingChanged: { _ in }
            )

            ParameterSlider(
                title: "Saturation",
                value: bandBinding(\.saturation),
                range: VideoHSLChannelAdjustment.range,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onReset: {
                    let b = selectedBand
                    workspace.updateActiveTimelineGrade { $0.hsl[b].saturation = 0 }
                },
                onEditingChanged: { _ in }
            )

            ParameterSlider(
                title: "Luminance",
                value: bandBinding(\.luminance),
                range: VideoHSLChannelAdjustment.range,
                defaultValue: 0,
                step: 1,
                decimals: 0,
                showPlusSign: true,
                onReset: {
                    let b = selectedBand
                    workspace.updateActiveTimelineGrade { $0.hsl[b].luminance = 0 }
                },
                onEditingChanged: { _ in }
            )
        }
        .padding(12)
    }

    private func bandBinding(_ keyPath: WritableKeyPath<VideoHSLChannelAdjustment, Double>) -> Binding<Double> {
        let band = selectedBand
        return Binding(
            get: { hsl[band][keyPath: keyPath] },
            set: { newVal in
                workspace.updateActiveTimelineGrade { $0.hsl[band][keyPath: keyPath] = newVal }
            }
        )
    }

    private func swatchColor(for band: VideoHSLColorBand) -> Color {
        switch band {
        case .red: Color(red: 0.95, green: 0.25, blue: 0.25)
        case .orange: Color(red: 0.98, green: 0.56, blue: 0.18)
        case .yellow: Color(red: 0.95, green: 0.85, blue: 0.20)
        case .green: Color(red: 0.28, green: 0.85, blue: 0.38)
        case .aqua: Color(red: 0.20, green: 0.82, blue: 0.82)
        case .blue: Color(red: 0.28, green: 0.52, blue: 0.98)
        case .purple: Color(red: 0.62, green: 0.36, blue: 0.95)
        case .magenta: Color(red: 0.92, green: 0.30, blue: 0.78)
        }
    }
}
