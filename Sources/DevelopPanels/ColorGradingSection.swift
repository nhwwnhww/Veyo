import AppKit
import EditEngine
import SwiftUI

struct ColorGradingSection: View {
    @Binding var colorGrading: ColorGradingSettings
    @Binding var isExpanded: Bool
    let onEditingChanged: (Bool) -> Void

    @State private var viewMode: ColorGradingViewMode = .threeWay
    @State private var showFineSliders: Bool = true
    @State private var lastModeTap: ColorGradingViewMode? = nil
    @State private var lastModeTapDate: Date = .distantPast

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    adjustViewBar

                    if viewMode == .threeWay {
                        threeWayLayout
                    } else if let zone = viewMode.singleZone {
                        singleWheelLayout(for: zone)
                    }

                    Rectangle()
                        .fill(DevelopTheme.divider)
                        .frame(height: 1)
                        .padding(.top, 2)

                    ParameterSlider(
                        title: "Blending",
                        value: $colorGrading.blending,
                        range: 0...100,
                        defaultValue: 50,
                        step: 1,
                        decimals: 0,
                        onEditingChanged: onEditingChanged
                    )

                    ParameterSlider(
                        title: "Balance",
                        value: $colorGrading.balance,
                        range: -100...100,
                        defaultValue: 0,
                        step: 1,
                        decimals: 0,
                        showPlusSign: true,
                        onEditingChanged: onEditingChanged
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(DevelopTheme.panelBackground)
                .opacity(colorGrading.isEnabled ? 1.0 : 0.55)
            }

            Rectangle()
                .fill(DevelopTheme.divider)
                .frame(height: 1)
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            Button {
                onEditingChanged(true)
                colorGrading.isEnabled.toggle()
                onEditingChanged(false)
            } label: {
                Image(systemName: colorGrading.isEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(
                        colorGrading.isEnabled
                            ? (colorGrading.hasActiveEffect ? DevelopTheme.accent : DevelopTheme.labelPrimary)
                            : DevelopTheme.labelMuted
                    )
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(colorGrading.isEnabled ? "Disable Color Grading (Compare Before/After)" : "Enable Color Grading")

            Button {
                withAnimation(.easeInOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Text("Color Grading")
                        .font(DevelopTheme.sectionHeaderFont)
                        .foregroundStyle(DevelopTheme.labelPrimary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("Reset") {
                onEditingChanged(true)
                colorGrading = .default
                onEditingChanged(false)
            }
            .buttonStyle(.plain)
            .font(DevelopTheme.smallActionFont)
            .foregroundStyle(colorGrading.isModified ? DevelopTheme.accent : DevelopTheme.labelMuted)
            .disabled(!colorGrading.isModified)
            .help("Reset Entire Color Grading")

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

    // MARK: - Adjust Switcher Row

    private var adjustViewBar: some View {
        HStack(spacing: 6) {
            Text("Adjust:")
                .font(DevelopTheme.labelFont)
                .foregroundStyle(DevelopTheme.labelSecondary)

            Spacer(minLength: 2)

            HStack(spacing: 6) {
                modeIconButton(.threeWay)

                Rectangle()
                    .fill(DevelopTheme.border)
                    .frame(width: 1, height: 16)
                    .padding(.bottom, 5)

                modeIconButton(.shadows)
                modeIconButton(.midtones)
                modeIconButton(.highlights)

                Rectangle()
                    .fill(DevelopTheme.border)
                    .frame(width: 1, height: 16)
                    .padding(.bottom, 5)

                modeIconButton(.global)
            }
        }
    }

    private func modeIconButton(_ mode: ColorGradingViewMode) -> some View {
        let isSelected = viewMode == mode
        let zone = mode.singleZone
        let isModified = zone.map { colorGrading[$0].hasAdjustment } ?? false

        return VStack(spacing: 2.5) {
            Button {
                let now = Date()
                if let zone, lastModeTap == mode && now.timeIntervalSince(lastModeTapDate) < 0.35 {
                    lastModeTap = nil
                    lastModeTapDate = .distantPast
                    resetZone(zone)
                } else {
                    lastModeTap = mode
                    lastModeTapDate = now
                    viewMode = mode
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(DevelopTheme.wellBackground)
                        .frame(width: 22, height: 22)

                    switch mode {
                    case .threeWay:
                        ThreeWayTriangleIcon(isSelected: isSelected)
                            .frame(width: 12, height: 12)
                    case .shadows:
                        Circle()
                            .fill(Color(white: 0.16))
                            .frame(width: 11, height: 11)
                            .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.75))
                    case .midtones:
                        Circle()
                            .fill(Color(white: 0.48))
                            .frame(width: 11, height: 11)
                    case .highlights:
                        Circle()
                            .fill(Color(white: 0.82))
                            .frame(width: 11, height: 11)
                    case .global:
                        GlobalHalfCircleIcon()
                            .frame(width: 11, height: 11)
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
            .help(
                zone.map { "\($0.displayName) Wheel (Double-click or Right-click to reset)" }
                    ?? "3-Way Color Wheels View"
            )
            .contextMenu {
                if let zone {
                    Button("Reset \(zone.displayName)") {
                        resetZone(zone)
                    }
                    .disabled(!colorGrading[zone].hasAdjustment && colorGrading[zone].isEnabled)

                    Divider()
                }

                Button("Reset All Color Grading") {
                    onEditingChanged(true)
                    colorGrading = .default
                    onEditingChanged(false)
                }
                .disabled(!colorGrading.isModified)
            }

            Circle()
                .fill(isModified ? DevelopTheme.accent : Color.clear)
                .frame(width: 3.5, height: 3.5)
        }
    }

    private func resetZone(_ zone: ColorGradingZone) {
        guard !colorGrading[zone].isDefault else { return }
        onEditingChanged(true)
        colorGrading.resetZone(zone)
        onEditingChanged(false)
    }

    // MARK: - 3-Way & Single Wheel Layouts

    private var threeWayLayout: some View {
        VStack(spacing: 10) {
            wheelBlock(zone: .midtones, diameter: 106, showZoneHeader: true)

            HStack(alignment: .top, spacing: 8) {
                wheelBlock(zone: .shadows, diameter: 106, showZoneHeader: true)
                    .frame(maxWidth: .infinity)
                wheelBlock(zone: .highlights, diameter: 106, showZoneHeader: true)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 2)
    }

    private func singleWheelLayout(for zone: ColorGradingZone) -> some View {
        let binding = wheelBinding(for: zone)
        return VStack(spacing: 9) {
            wheelBlock(zone: zone, diameter: 152, showZoneHeader: true)

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showFineSliders.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(DevelopTheme.labelSecondary)
                            .rotationEffect(.degrees(showFineSliders ? 90 : 0))
                        Text("Hue / Saturation")
                            .font(DevelopTheme.subheaderFont)
                            .foregroundStyle(DevelopTheme.labelSecondary)
                        Spacer()
                        Text(String(format: "H %.0f°  S %.0f", binding.wrappedValue.hue, binding.wrappedValue.saturation))
                            .font(DevelopTheme.valueFont)
                            .foregroundStyle(DevelopTheme.labelMuted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if showFineSliders {
                    ParameterSlider(
                        title: "Hue",
                        value: Binding(
                            get: { binding.wrappedValue.hue },
                            set: { binding.wrappedValue.hue = $0 }
                        ),
                        range: 0...360,
                        defaultValue: 0,
                        step: 1,
                        decimals: 0,
                        unitSuffix: "°",
                        trackGradient: hueSliderGradient,
                        onEditingChanged: onEditingChanged
                    )

                    ParameterSlider(
                        title: "Saturation",
                        value: Binding(
                            get: { binding.wrappedValue.saturation },
                            set: { binding.wrappedValue.saturation = $0 }
                        ),
                        range: 0...100,
                        defaultValue: 0,
                        step: 1,
                        decimals: 0,
                        trackGradient: saturationSliderGradient(forHue: binding.wrappedValue.hue),
                        onEditingChanged: onEditingChanged
                    )
                }
            }
            .padding(.top, 2)
        }
        .padding(.top, 2)
    }

    private func wheelBlock(zone: ColorGradingZone, diameter: CGFloat, showZoneHeader: Bool) -> some View {
        let binding = wheelBinding(for: zone)
        return VStack(spacing: 5) {
            if showZoneHeader {
                Text(zone.displayName)
                    .font(DevelopTheme.labelFont)
                    .foregroundStyle(DevelopTheme.labelSecondary)
            }

            ColorGradingWheelView(
                zone: zone,
                wheel: binding,
                discDiameter: diameter,
                onEditingChanged: onEditingChanged
            )
        }
    }

    private func wheelBinding(for zone: ColorGradingZone) -> Binding<ColorWheelSettings> {
        Binding(
            get: { colorGrading[zone] },
            set: { colorGrading[zone] = $0 }
        )
    }

    private var hueSliderGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(hue: 0.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 1.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 2.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 3.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 4.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 5.0 / 6.0, saturation: 0.85, brightness: 0.90),
                Color(hue: 1.0, saturation: 0.85, brightness: 0.90),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private func saturationSliderGradient(forHue hueDeg: Double) -> LinearGradient {
        let h = ((hueDeg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0) / 360.0
        return LinearGradient(
            colors: [
                Color(white: 0.45),
                Color(hue: h, saturation: 0.90, brightness: 0.92),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

// MARK: - Interactive Color Wheel + Compact Luminance Slider

private struct ColorGradingWheelView: View {
    let zone: ColorGradingZone
    @Binding var wheel: ColorWheelSettings
    let discDiameter: CGFloat
    let onEditingChanged: (Bool) -> Void

    @State private var dragMode: WheelDragMode = .none
    @State private var dragStartWheel: ColorWheelSettings? = nil
    @State private var dragLockedHueDeg: Double = 0
    @State private var dragLastTranslation: CGSize = .zero
    @State private var dragAccumulatedVec: CGPoint = .zero
    @State private var dragAccumulatedAngleDeg: Double = 0
    @State private var lastCenterTapDate: Date = .distantPast

    private enum WheelDragMode {
        case none
        case disc
        case outerHueRing
    }

    private var ringPadding: CGFloat { 11 }
    private var totalDiameter: CGFloat { discDiameter + ringPadding * 2 }

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                wheelDiscCanvas
                    .frame(width: totalDiameter, height: totalDiameter)
                    .contentShape(Circle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { gesture in
                                handleWheelDragChanged(gesture)
                            }
                            .onEnded { gesture in
                                handleWheelDragEnded(gesture)
                            }
                    )
                    .contextMenu {
                        Button("Reset \(zone.displayName)") {
                            guard !wheel.isDefault else { return }
                            onEditingChanged(true)
                            wheel = .default
                            onEditingChanged(false)
                        }
                        .disabled(wheel.isDefault)

                        Button("Reset Luminance") {
                            guard abs(wheel.luminance) > 1e-4 else { return }
                            onEditingChanged(true)
                            wheel.luminance = 0
                            onEditingChanged(false)
                        }
                        .disabled(abs(wheel.luminance) <= 1e-4)
                    }
            }
            .opacity(wheel.isEnabled ? 1.0 : 0.42)

            CompactLuminanceSlider(
                zoneName: zone.displayName,
                luminance: $wheel.luminance,
                isWheelEnabled: $wheel.isEnabled,
                width: discDiameter + 6,
                onEditingChanged: onEditingChanged
            )
        }
    }

    private var wheelDiscCanvas: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let radius = discDiameter * 0.5
            let discRect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: discDiameter,
                height: discDiameter
            )

            // 1. Hue angular gradient (0° Red at 3 o'clock, counter-clockwise in Y-down)
            // SwiftUI AngularGradient sweeps clockwise from 3 o'clock:
            // 0°=Red(0), 60°=Magenta(300), 120°=Blue(240), 180°=Cyan(180), 240°=Green(120), 300°=Yellow(60)
            let hueStops: [Gradient.Stop] = [
                .init(color: Color(hue: 0.0, saturation: 0.78, brightness: 0.78), location: 0.0 / 6.0),
                .init(color: Color(hue: 5.0 / 6.0, saturation: 0.78, brightness: 0.78), location: 1.0 / 6.0),
                .init(color: Color(hue: 4.0 / 6.0, saturation: 0.78, brightness: 0.78), location: 2.0 / 6.0),
                .init(color: Color(hue: 3.0 / 6.0, saturation: 0.78, brightness: 0.78), location: 3.0 / 6.0),
                .init(color: Color(hue: 2.0 / 6.0, saturation: 0.78, brightness: 0.78), location: 4.0 / 6.0),
                .init(color: Color(hue: 1.0 / 6.0, saturation: 0.78, brightness: 0.78), location: 5.0 / 6.0),
                .init(color: Color(hue: 0.0, saturation: 0.78, brightness: 0.78), location: 1.0),
            ]
            let discPath = Path(ellipseIn: discRect)
            context.fill(
                discPath,
                with: .conicGradient(Gradient(stops: hueStops), center: center, angle: .zero)
            )

            // 2. Neutral gray center radial fade (desaturates smoothly toward center)
            let neutralCenter = Color(white: 0.34)
            context.fill(
                discPath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: neutralCenter.opacity(1.0), location: 0.0),
                        .init(color: neutralCenter.opacity(0.86), location: 0.30),
                        .init(color: neutralCenter.opacity(0.42), location: 0.65),
                        .init(color: neutralCenter.opacity(0.0), location: 1.0),
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: radius
                )
            )

            // Rim shadow/border
            context.stroke(discPath, with: .color(Color.black.opacity(0.65)), lineWidth: 1.2)

            // Center reference dot
            let centerDot = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
            context.fill(Path(ellipseIn: centerDot), with: .color(.white.opacity(0.32)))

            // 3. Outer hue ring dot
            let hueRad = wheel.hue * Double.pi / 180.0
            let dirX = CGFloat(cos(hueRad))
            let dirY = CGFloat(-sin(hueRad))
            let outerR = radius + 6.5
            let outerPt = CGPoint(x: center.x + dirX * outerR, y: center.y + dirY * outerR)
            let outerDotRect = CGRect(x: outerPt.x - 3.5, y: outerPt.y - 3.5, width: 7, height: 7)
            let outerDotColor: Color = wheel.saturation > 0.5
                ? Color(hue: wheel.hue / 360.0, saturation: 0.85, brightness: 0.92)
                : Color(white: 0.36)
            context.fill(Path(ellipseIn: outerDotRect), with: .color(outerDotColor))
            context.stroke(Path(ellipseIn: outerDotRect), with: .color(.black.opacity(0.7)), lineWidth: 0.85)

            // 4. Inner draggable handle & tether line
            let satFrac = CGFloat(min(1.0, max(0.0, wheel.saturation / 100.0)))
            let handlePt = CGPoint(
                x: center.x + dirX * (satFrac * radius),
                y: center.y + dirY * (satFrac * radius)
            )

            if satFrac > 0.01 {
                var tether = Path()
                tether.move(to: center)
                tether.addLine(to: handlePt)
                context.stroke(tether, with: .color(.white.opacity(0.45)), lineWidth: 1.0)
            }

            let reticleR: CGFloat = 5.5
            let reticleRect = CGRect(
                x: handlePt.x - reticleR,
                y: handlePt.y - reticleR,
                width: reticleR * 2,
                height: reticleR * 2
            )
            let fillHueColor = wheel.saturation > 0.5
                ? Color(hue: wheel.hue / 360.0, saturation: 0.85, brightness: 0.95)
                : Color(white: 0.55)
            context.fill(Path(ellipseIn: reticleRect), with: .color(fillHueColor.opacity(0.28)))
            context.stroke(Path(ellipseIn: reticleRect), with: .color(.black.opacity(0.85)), lineWidth: 2.0)
            context.stroke(Path(ellipseIn: reticleRect), with: .color(.white.opacity(0.92)), lineWidth: 1.1)

            let innerDot = CGRect(x: handlePt.x - 1.5, y: handlePt.y - 1.5, width: 3, height: 3)
            context.fill(Path(ellipseIn: innerDot), with: .color(.black.opacity(0.85)))
        }
    }

    // MARK: - Wheel Drag Logic

    private func handleWheelDragChanged(_ gesture: DragGesture.Value) {
        let center = CGPoint(x: totalDiameter * 0.5, y: totalDiameter * 0.5)
        let radius = discDiameter * 0.5

        if dragMode == .none {
            let startDX = gesture.startLocation.x - center.x
            let startDY = gesture.startLocation.y - center.y
            let startDist = hypot(startDX, startDY)

            let hueRad = wheel.hue * Double.pi / 180.0
            let outerR = radius + 6.5
            let outerPt = CGPoint(
                x: center.x + CGFloat(cos(hueRad)) * outerR,
                y: center.y + CGFloat(-sin(hueRad)) * outerR
            )
            let distToOuter = hypot(gesture.startLocation.x - outerPt.x, gesture.startLocation.y - outerPt.y)

            dragStartWheel = wheel
            dragLastTranslation = .zero

            let currentRad = wheel.hue * Double.pi / 180.0
            let currentR = CGFloat(wheel.saturation / 100.0) * radius
            dragAccumulatedVec = CGPoint(
                x: currentR * CGFloat(cos(currentRad)),
                y: currentR * CGFloat(-sin(currentRad))
            )
            dragAccumulatedAngleDeg = wheel.hue

            if distToOuter <= 12 || startDist > radius + 2 {
                dragMode = .outerHueRing
            } else {
                dragMode = .disc
            }
            if wheel.saturation > 0.5 {
                dragLockedHueDeg = wheel.hue
            } else {
                dragLockedHueDeg = angleDegrees(dx: startDX, dy: startDY)
            }
            onEditingChanged(true)
        }

        let moved = hypot(gesture.translation.width, gesture.translation.height)
        guard moved >= 1.0, let startW = dragStartWheel else { return }

        let stepDX = gesture.translation.width - dragLastTranslation.width
        let stepDY = gesture.translation.height - dragLastTranslation.height
        dragLastTranslation = gesture.translation

        let flags = NSEvent.modifierFlags
        let isFine = flags.contains(.option)
        let lockHue = flags.contains(.shift)
        let sensitivity: CGFloat = isFine ? 0.2 : 1.0

        switch dragMode {
        case .outerHueRing:
            let curVec = CGPoint(
                x: gesture.location.x - center.x,
                y: gesture.location.y - center.y
            )
            let prevVec = CGPoint(
                x: curVec.x - stepDX,
                y: curVec.y - stepDY
            )
            if hypot(curVec.x, curVec.y) > 4 && hypot(prevVec.x, prevVec.y) > 4 {
                let a1 = angleDegrees(dx: prevVec.x, dy: prevVec.y)
                let a2 = angleDegrees(dx: curVec.x, dy: curVec.y)
                var deltaA = a2 - a1
                if deltaA > 180 { deltaA -= 360 }
                if deltaA < -180 { deltaA += 360 }
                dragAccumulatedAngleDeg += deltaA * Double(sensitivity)
                wheel.hue = wrapHue(dragAccumulatedAngleDeg)
                wheel.saturation = startW.saturation
            }

        case .disc:
            dragAccumulatedVec.x += stepDX * sensitivity
            dragAccumulatedVec.y += stepDY * sensitivity

            // If user clicked away from center on a stationary/initial drag without fine mode, snap toward pointer
            if !isFine && hypot(dragAccumulatedVec.x, dragAccumulatedVec.y) < 1 && moved > 2 {
                dragAccumulatedVec = CGPoint(
                    x: gesture.location.x - center.x,
                    y: gesture.location.y - center.y
                )
            }

            if lockHue {
                let lockedRad = dragLockedHueDeg * Double.pi / 180.0
                let ux = CGFloat(cos(lockedRad))
                let uy = CGFloat(-sin(lockedRad))
                let proj = max(0, min(radius, dragAccumulatedVec.x * ux + dragAccumulatedVec.y * uy))
                wheel.hue = wrapHue(dragLockedHueDeg)
                wheel.saturation = Double(proj / max(radius, 1)) * 100.0
            } else {
                let dist = min(radius, hypot(dragAccumulatedVec.x, dragAccumulatedVec.y))
                let sat = Double(dist / max(radius, 1)) * 100.0
                if sat > 0.25 {
                    let deg = angleDegrees(dx: dragAccumulatedVec.x, dy: dragAccumulatedVec.y)
                    wheel.hue = deg
                    dragLockedHueDeg = deg
                }
                wheel.saturation = sat
            }

        case .none:
            break
        }
    }

    private func handleWheelDragEnded(_ gesture: DragGesture.Value) {
        let moved = hypot(gesture.translation.width, gesture.translation.height)
        let center = CGPoint(x: totalDiameter * 0.5, y: totalDiameter * 0.5)
        let radius = discDiameter * 0.5

        if moved < 2.5 {
            let startDist = hypot(gesture.startLocation.x - center.x, gesture.startLocation.y - center.y)
            let now = Date()
            if startDist <= max(16, radius * 0.38) {
                if now.timeIntervalSince(lastCenterTapDate) < 0.35 {
                    lastCenterTapDate = .distantPast
                    wheel = .default
                } else {
                    lastCenterTapDate = now
                }
            } else if dragMode == .disc && startDist <= radius {
                let dx = gesture.location.x - center.x
                let dy = gesture.location.y - center.y
                wheel.hue = angleDegrees(dx: dx, dy: dy)
                wheel.saturation = min(100.0, Double(hypot(dx, dy) / max(radius, 1)) * 100.0)
            }
        }

        dragMode = .none
        dragStartWheel = nil
        dragLastTranslation = .zero
        onEditingChanged(false)
    }

    private func angleDegrees(dx: CGFloat, dy: CGFloat) -> Double {
        let deg = atan2(Double(-dy), Double(dx)) * 180.0 / Double.pi
        return wrapHue(deg)
    }

    private func wrapHue(_ deg: Double) -> Double {
        let m = deg.truncatingRemainder(dividingBy: 360.0)
        return m < 0 ? m + 360.0 : m
    }
}

// MARK: - Compact Luminance Slider with Top-Right Eye Toggle / Press-Hold Preview

private struct CompactLuminanceSlider: View {
    let zoneName: String
    @Binding var luminance: Double
    @Binding var isWheelEnabled: Bool
    let width: CGFloat
    let onEditingChanged: (Bool) -> Void

    @State private var isDragging = false
    @State private var dragStartFraction: Double = 0.5
    @State private var dragLastX: CGFloat = 0
    @State private var dragAccumFraction: Double = 0
    @State private var lastTapDate: Date = .distantPast

    @State private var isEyePressing = false
    @State private var isTempBypassing = false
    @State private var eyeOriginalEnabled = true
    @State private var eyeHoldTimer: DispatchWorkItem? = nil

    private let range: ClosedRange<Double> = -100...100

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Text(String(format: "%+.0f", abs(luminance) < 0.5 ? 0.0 : luminance))
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(abs(luminance) < 0.5 ? DevelopTheme.labelMuted : DevelopTheme.labelSecondary)
                    .opacity(abs(luminance) < 0.5 && !isDragging ? 0.0 : 1.0)

                Spacer(minLength: 2)

                Image(systemName: isWheelEnabled ? "eye" : "eye.slash")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(isWheelEnabled ? DevelopTheme.labelSecondary : DevelopTheme.labelMuted)
                    .frame(width: 15, height: 12)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { _ in
                                guard !isEyePressing else { return }
                                isEyePressing = true
                                eyeOriginalEnabled = isWheelEnabled
                                let work = DispatchWorkItem {
                                    isTempBypassing = true
                                    isWheelEnabled = !eyeOriginalEnabled
                                }
                                eyeHoldTimer = work
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
                            }
                            .onEnded { _ in
                                eyeHoldTimer?.cancel()
                                eyeHoldTimer = nil
                                if isTempBypassing {
                                    isWheelEnabled = eyeOriginalEnabled
                                } else {
                                    onEditingChanged(true)
                                    isWheelEnabled.toggle()
                                    onEditingChanged(false)
                                }
                                isTempBypassing = false
                                isEyePressing = false
                            }
                    )
                    .help("Click to toggle \(zoneName) wheel, or hold to temporarily preview without it")
            }
            .frame(width: width)

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let thumbSize: CGFloat = 9
                let usable = max(w - thumbSize, 1)
                let frac = (min(max(luminance, range.lowerBound), range.upperBound) + 100.0) / 200.0
                let thumbX = thumbSize * 0.5 + CGFloat(frac) * usable
                let midX = thumbSize * 0.5 + 0.5 * usable

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.14), Color(white: 0.34), Color(white: 0.60)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 3.5)
                        .overlay(
                            Capsule().stroke(Color.black.opacity(0.45), lineWidth: 0.5)
                        )

                    Rectangle()
                        .fill(Color.white.opacity(0.4))
                        .frame(width: 1, height: 7)
                        .offset(x: midX - 0.5)

                    Circle()
                        .fill(DevelopTheme.sliderThumb)
                        .frame(width: thumbSize, height: thumbSize)
                        .overlay(
                            Circle().stroke(Color.black.opacity(0.55), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.55), radius: 1, x: 0, y: 0.5)
                        .offset(x: thumbX - thumbSize * 0.5)
                }
                .frame(height: geo.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            if !isDragging {
                                TrackpadScrubRouter.shared.endActiveScrubIfNeeded()
                                isDragging = true
                                dragStartFraction = (min(max(luminance, -100), 100) + 100.0) / 200.0
                                dragLastX = 0
                                dragAccumFraction = 0
                                onEditingChanged(true)

                                let clickFrac = Double((gesture.startLocation.x - thumbSize * 0.5) / usable)
                                if abs(clickFrac - dragStartFraction) > 0.04 && abs(gesture.translation.width) < 1.5 {
                                    let clamped = min(max(clickFrac, 0), 1)
                                    dragStartFraction = clamped
                                    luminance = ((clamped * 200.0) - 100.0).rounded()
                                    return
                                }
                            }

                            let dx = gesture.translation.width - dragLastX
                            dragLastX = gesture.translation.width
                            let isFine = NSEvent.modifierFlags.contains(.option)
                            dragAccumFraction += (Double(dx) / Double(usable)) * (isFine ? 0.2 : 1.0)
                            let targetFrac = min(max(dragStartFraction + dragAccumFraction, 0), 1)
                            let nextVal = ((targetFrac * 200.0) - 100.0).rounded()
                            if nextVal != luminance {
                                luminance = nextVal
                            }
                        }
                        .onEnded { gesture in
                            if isDragging {
                                isDragging = false
                                onEditingChanged(false)
                            }
                            if abs(gesture.translation.width) < 3 && abs(gesture.translation.height) < 3 {
                                let now = Date()
                                if now.timeIntervalSince(lastTapDate) < 0.35 {
                                    lastTapDate = .distantPast
                                    onEditingChanged(true)
                                    luminance = 0
                                    onEditingChanged(false)
                                } else {
                                    lastTapDate = now
                                }
                            }
                        }
                )
            }
            .frame(width: width, height: 12)
            .trackpadHorizontalScrub(
                value: $luminance,
                in: range,
                step: 1,
                scale: .linear,
                fullRangePoints: 240.0,
                fineSensitivityMultiplier: 0.2,
                isActive: !isDragging,
                onEditingChanged: onEditingChanged
            )
            .help("\(zoneName) Luminance (-100 to +100, double-click to reset)")
        }
    }
}

// MARK: - Switcher Icons

private struct ThreeWayTriangleIcon: View {
    let isSelected: Bool

    var body: some View {
        let strokeColor: Color = isSelected ? .white : DevelopTheme.labelSecondary
        ZStack {
            Circle()
                .stroke(strokeColor, lineWidth: 1.1)
                .frame(width: 4.5, height: 4.5)
                .offset(y: -3.0)
            Circle()
                .stroke(strokeColor, lineWidth: 1.1)
                .frame(width: 4.5, height: 4.5)
                .offset(x: -3.2, y: 2.5)
            Circle()
                .stroke(strokeColor, lineWidth: 1.1)
                .frame(width: 4.5, height: 4.5)
                .offset(x: 3.2, y: 2.5)
        }
    }
}

private struct GlobalHalfCircleIcon: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color(white: 0.22))
            HalfCircleShape()
                .fill(Color(white: 0.85))
            Circle()
                .stroke(Color.white.opacity(0.35), lineWidth: 0.65)
        }
    }
}

private struct HalfCircleShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: min(rect.width, rect.height) * 0.5,
            startAngle: .degrees(-90),
            endAngle: .degrees(90),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}
