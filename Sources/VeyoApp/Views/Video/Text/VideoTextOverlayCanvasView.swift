import DevelopPanels
import EditEngine
import SwiftUI

/// Direct-manipulation "Video PS Canvas" overlay placed over `VideoMetalViewportView`.
/// Pass `isInteractive: false` while Crop editing is active so gestures never conflict.
public struct VideoTextOverlayCanvasView: View {
    private enum Layout {
        static let coordinateSpaceName = "videoTextCanvasSpace"
        static let handleSize: CGFloat = 10
        static let handleHitSize: CGFloat = 22
        static let rotateStemLength: CGFloat = 24
        static let centerSnapThreshold: Double = 0.015
        static let angleSnapThreshold: Double = 3.0
        static let accentColor = Color(red: 0.68, green: 0.48, blue: 1.0)
    }

    private struct MoveDragAnchor {
        let clip: TextOverlayClip
        let startLocation: CGPoint
    }

    private struct ScaleDragAnchor {
        let clip: TextOverlayClip
        let center: CGPoint
        let startDistance: CGFloat
    }

    private struct RotateDragAnchor {
        let clip: TextOverlayClip
        let center: CGPoint
        let startAngleDegrees: Double
    }

    public let trackState: TextOverlayTrackState
    public let currentTime: Double
    public let selectedClipID: UUID?
    public let isInteractive: Bool
    public let videoDisplayRect: CGRect?
    public let videoAspectRatio: CGFloat
    public let onSelect: (UUID?) -> Void
    public let onUpdateClip: (TextOverlayClip, Bool) -> Void

    @State private var editingClipID: UUID?
    @State private var draftText: String = ""
    @State private var moveAnchor: MoveDragAnchor?
    @State private var scaleAnchor: ScaleDragAnchor?
    @State private var rotateAnchor: RotateDragAnchor?
    @State private var showCenterXGuide = false
    @State private var showCenterYGuide = false
    @State private var activeRotationReadout: Double?
    @FocusState private var isInlineEditorFocused: Bool

    public init(
        trackState: TextOverlayTrackState,
        currentTime: Double,
        selectedClipID: UUID?,
        isInteractive: Bool = true,
        videoDisplayRect: CGRect? = nil,
        videoAspectRatio: CGFloat = 16.0 / 9.0,
        onSelect: @escaping (UUID?) -> Void,
        onUpdateClip: @escaping (TextOverlayClip, Bool) -> Void
    ) {
        self.trackState = trackState
        self.currentTime = currentTime
        self.selectedClipID = selectedClipID
        self.isInteractive = isInteractive
        self.videoDisplayRect = videoDisplayRect
        self.videoAspectRatio = videoAspectRatio
        self.onSelect = onSelect
        self.onUpdateClip = onUpdateClip
    }

    private var canInteract: Bool {
        isInteractive && !trackState.isLocked
    }

    public var body: some View {
        GeometryReader { geo in
            let displayRect = videoDisplayRect ?? VideoViewportGeometry.aspectFitRect(
                in: geo.size,
                aspectRatio: videoAspectRatio
            )
            let activeClips = trackState.activeClips(at: currentTime)

            ZStack(alignment: .topLeading) {
                if canInteract {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            commitInlineEditIfNeeded()
                            onSelect(nil)
                        }
                }

                // Active T1 text overlays clipped to the actual video frame rect.
                ZStack(alignment: .topLeading) {
                    ForEach(activeClips) { clip in
                        let isSelected = (clip.id == selectedClipID) && canInteract
                        let isEditing = (clip.id == editingClipID) && canInteract
                        let center = CGPoint(
                            x: CGFloat(clip.normalizedX) * displayRect.width,
                            y: CGFloat(clip.normalizedY) * displayRect.height
                        )
                        let globalCenter = CGPoint(
                            x: displayRect.minX + center.x,
                            y: displayRect.minY + center.y
                        )
                        let effectiveOpacity = clip.effectiveOpacity(at: currentTime)

                        renderedClipView(
                            clip: clip,
                            displayRect: displayRect,
                            globalCenter: globalCenter,
                            isSelected: isSelected,
                            isEditing: isEditing,
                            effectiveOpacity: effectiveOpacity
                        )
                        .position(center)
                    }
                }
                .frame(width: max(1, displayRect.width), height: max(1, displayRect.height))
                .clipped()
                .offset(x: displayRect.minX, y: displayRect.minY)

                // Center alignment snap guides.
                if showCenterXGuide {
                    dashedGuideLine(
                        from: CGPoint(x: displayRect.midX, y: displayRect.minY),
                        to: CGPoint(x: displayRect.midX, y: displayRect.maxY)
                    )
                }
                if showCenterYGuide {
                    dashedGuideLine(
                        from: CGPoint(x: displayRect.minX, y: displayRect.midY),
                        to: CGPoint(x: displayRect.maxX, y: displayRect.midY)
                    )
                }

                // Rotation degree readout badge while dragging the rotate handle.
                if let activeRotationReadout,
                   let selectedClip = activeClips.first(where: { $0.id == selectedClipID }) {
                    let badgePos = CGPoint(
                        x: displayRect.minX + CGFloat(selectedClip.normalizedX) * displayRect.width,
                        y: max(displayRect.minY + 18, displayRect.minY + CGFloat(selectedClip.normalizedY) * displayRect.height - 54)
                    )
                    Text(String(format: "%.0f°", activeRotationReadout))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.78))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Layout.accentColor, lineWidth: 1)
                        )
                        .cornerRadius(4)
                        .position(badgePos)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: Layout.coordinateSpaceName)
        }
        .allowsHitTesting(canInteract)
        .onChange(of: selectedClipID) { _, newID in
            if editingClipID != nil && editingClipID != newID {
                commitInlineEditIfNeeded()
            }
        }
        .onChange(of: canInteract) { _, interactive in
            if !interactive {
                commitInlineEditIfNeeded()
                showCenterXGuide = false
                showCenterYGuide = false
                activeRotationReadout = nil
            }
        }
        .onKeyPress(.escape) {
            guard editingClipID != nil else { return .ignored }
            commitInlineEditIfNeeded()
            return .handled
        }
    }

    @ViewBuilder
    private func renderedClipView(
        clip: TextOverlayClip,
        displayRect: CGRect,
        globalCenter: CGPoint,
        isSelected: Bool,
        isEditing: Bool,
        effectiveOpacity: Double
    ) -> some View {
        let baseContent = Group {
            if isEditing {
                inlineEditorView(for: clip, displayRect: displayRect)
            } else {
                TextOverlayStyledContentView(
                    text: clip.text,
                    secondaryText: clip.secondaryText,
                    style: clip.style,
                    canvasHeight: displayRect.height,
                    maxWidth: displayRect.width * 0.90
                )
            }
        }
        .opacity(isEditing ? 1.0 : effectiveOpacity)

        baseContent
            .padding(6)
            .overlay {
                if isSelected && !isEditing {
                    selectionChrome(
                        clip: clip,
                        globalCenter: globalCenter
                    )
                }
            }
            .scaleEffect(CGFloat(clip.scale))
            .rotationEffect(.degrees(clip.rotationDegrees))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard canInteract else { return }
                onSelect(clip.id)
                draftText = clip.text
                editingClipID = clip.id
                isInlineEditorFocused = true
            }
            .onTapGesture {
                guard canInteract else { return }
                if editingClipID != nil && editingClipID != clip.id {
                    commitInlineEditIfNeeded()
                }
                onSelect(clip.id)
            }
            .gesture(
                moveGesture(for: clip, displayRect: displayRect),
                including: (canInteract && !isEditing) ? .all : .none
            )
    }

    private func inlineEditorView(for clip: TextOverlayClip, displayRect: CGRect) -> some View {
        let fontSize = CGFloat(clip.style.resolvedFontSize(forCanvasHeight: Double(max(1, displayRect.height))))
        return TextField("输入文字", text: $draftText, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(Color(textOverlayHex: clip.style.textColorHex, fallback: .white))
            .multilineTextAlignment(textAlignment(for: clip.style.alignment))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 120, maxWidth: displayRect.width * 0.85)
            .background(Color.black.opacity(0.62))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Layout.accentColor, lineWidth: 1.5)
            )
            .cornerRadius(5)
            .focused($isInlineEditorFocused)
            .onSubmit {
                commitInlineEditIfNeeded()
            }
            .onChange(of: draftText) { _, newValue in
                guard editingClipID == clip.id else { return }
                var updated = clip
                updated.text = newValue
                onUpdateClip(updated, false)
            }
    }

    private func selectionChrome(
        clip: TextOverlayClip,
        globalCenter: CGPoint
    ) -> some View {
        let inverseScale = 1.0 / max(0.2, CGFloat(clip.scale))

        return ZStack {
            Rectangle()
                .stroke(Layout.accentColor, style: StrokeStyle(lineWidth: 1.2 * inverseScale))

            // 4 corner scale handles
            GeometryReader { boxGeo in
                let w = boxGeo.size.width
                let h = boxGeo.size.height

                cornerHandle(inverseScale: inverseScale)
                    .position(x: 0, y: 0)
                    .gesture(scaleGesture(for: clip, globalCenter: globalCenter))

                cornerHandle(inverseScale: inverseScale)
                    .position(x: w, y: 0)
                    .gesture(scaleGesture(for: clip, globalCenter: globalCenter))

                cornerHandle(inverseScale: inverseScale)
                    .position(x: 0, y: h)
                    .gesture(scaleGesture(for: clip, globalCenter: globalCenter))

                cornerHandle(inverseScale: inverseScale)
                    .position(x: w, y: h)
                    .gesture(scaleGesture(for: clip, globalCenter: globalCenter))

                // Top rotation stem + circular handle
                let stemLen = Layout.rotateStemLength * inverseScale
                Path { path in
                    path.move(to: CGPoint(x: w * 0.5, y: 0))
                    path.addLine(to: CGPoint(x: w * 0.5, y: -stemLen))
                }
                .stroke(Layout.accentColor, lineWidth: 1.2 * inverseScale)
                .allowsHitTesting(false)

                Circle()
                    .fill(Color.white)
                    .overlay(
                        Circle()
                            .stroke(Layout.accentColor, lineWidth: 1.8 * inverseScale)
                    )
                    .frame(width: (Layout.handleSize + 2) * inverseScale, height: (Layout.handleSize + 2) * inverseScale)
                    .frame(width: Layout.handleHitSize * inverseScale, height: Layout.handleHitSize * inverseScale)
                    .contentShape(Rectangle())
                    .position(x: w * 0.5, y: -stemLen)
                    .gesture(rotateGesture(for: clip, globalCenter: globalCenter))
            }
        }
    }

    private func cornerHandle(inverseScale: CGFloat) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(
                Circle()
                    .stroke(Layout.accentColor, lineWidth: 1.6 * inverseScale)
            )
            .frame(width: Layout.handleSize * inverseScale, height: Layout.handleSize * inverseScale)
            .frame(width: Layout.handleHitSize * inverseScale, height: Layout.handleHitSize * inverseScale)
            .contentShape(Rectangle())
    }

    private func dashedGuideLine(from start: CGPoint, to end: CGPoint) -> some View {
        Path { path in
            path.move(to: start)
            path.addLine(to: end)
        }
        .stroke(
            Layout.accentColor.opacity(0.9),
            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
        )
        .allowsHitTesting(false)
    }

    // MARK: - Direct Manipulation Gestures

    private func moveGesture(for clip: TextOverlayClip, displayRect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Layout.coordinateSpaceName))
            .onChanged { value in
                guard canInteract else { return }
                if moveAnchor == nil {
                    moveAnchor = MoveDragAnchor(clip: clip, startLocation: value.startLocation)
                    onSelect(clip.id)
                }
                guard let anchor = moveAnchor else { return }
                let dx = Double((value.location.x - anchor.startLocation.x) / max(1, displayRect.width))
                let dy = Double((value.location.y - anchor.startLocation.y) / max(1, displayRect.height))
                var newX = min(max(0.0, anchor.clip.normalizedX + dx), 1.0)
                var newY = min(max(0.0, anchor.clip.normalizedY + dy), 1.0)

                if abs(newX - 0.5) <= Layout.centerSnapThreshold {
                    newX = 0.5
                    showCenterXGuide = true
                } else {
                    showCenterXGuide = false
                }

                if abs(newY - 0.5) <= Layout.centerSnapThreshold {
                    newY = 0.5
                    showCenterYGuide = true
                } else {
                    showCenterYGuide = false
                }

                var updated = anchor.clip
                updated.normalizedX = newX
                updated.normalizedY = newY
                onUpdateClip(updated, false)
            }
            .onEnded { value in
                guard let anchor = moveAnchor else { return }
                let dx = Double((value.location.x - anchor.startLocation.x) / max(1, displayRect.width))
                let dy = Double((value.location.y - anchor.startLocation.y) / max(1, displayRect.height))
                var newX = min(max(0.0, anchor.clip.normalizedX + dx), 1.0)
                var newY = min(max(0.0, anchor.clip.normalizedY + dy), 1.0)
                if abs(newX - 0.5) <= Layout.centerSnapThreshold { newX = 0.5 }
                if abs(newY - 0.5) <= Layout.centerSnapThreshold { newY = 0.5 }

                var updated = anchor.clip
                updated.normalizedX = newX
                updated.normalizedY = newY
                moveAnchor = nil
                showCenterXGuide = false
                showCenterYGuide = false
                onUpdateClip(updated, true)
            }
    }

    private func scaleGesture(for clip: TextOverlayClip, globalCenter: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.coordinateSpaceName))
            .onChanged { value in
                guard canInteract else { return }
                if scaleAnchor == nil {
                    let startDist = max(8.0, hypot(value.startLocation.x - globalCenter.x, value.startLocation.y - globalCenter.y))
                    scaleAnchor = ScaleDragAnchor(clip: clip, center: globalCenter, startDistance: startDist)
                }
                guard let anchor = scaleAnchor else { return }
                let currentDist = hypot(value.location.x - anchor.center.x, value.location.y - anchor.center.y)
                let factor = Double(currentDist / max(8.0, anchor.startDistance))
                let newScale = min(
                    max(TextOverlayClip.scaleRange.lowerBound, anchor.clip.scale * factor),
                    TextOverlayClip.scaleRange.upperBound
                )
                var updated = anchor.clip
                updated.scale = newScale
                onUpdateClip(updated, false)
            }
            .onEnded { value in
                guard let anchor = scaleAnchor else { return }
                let currentDist = hypot(value.location.x - anchor.center.x, value.location.y - anchor.center.y)
                let factor = Double(currentDist / max(8.0, anchor.startDistance))
                var updated = anchor.clip
                updated.scale = min(
                    max(TextOverlayClip.scaleRange.lowerBound, anchor.clip.scale * factor),
                    TextOverlayClip.scaleRange.upperBound
                )
                scaleAnchor = nil
                onUpdateClip(updated, true)
            }
    }

    private func rotateGesture(for clip: TextOverlayClip, globalCenter: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.coordinateSpaceName))
            .onChanged { value in
                guard canInteract else { return }
                if rotateAnchor == nil {
                    let startAngle = atan2(
                        Double(value.startLocation.y - globalCenter.y),
                        Double(value.startLocation.x - globalCenter.x)
                    ) * 180.0 / .pi
                    rotateAnchor = RotateDragAnchor(clip: clip, center: globalCenter, startAngleDegrees: startAngle)
                }
                guard let anchor = rotateAnchor else { return }
                let angle = snappedRotationDegrees(for: value.location, anchor: anchor)
                activeRotationReadout = angle
                var updated = anchor.clip
                updated.rotationDegrees = angle
                onUpdateClip(updated, false)
            }
            .onEnded { value in
                guard let anchor = rotateAnchor else { return }
                let angle = snappedRotationDegrees(for: value.location, anchor: anchor)
                var updated = anchor.clip
                updated.rotationDegrees = angle
                rotateAnchor = nil
                activeRotationReadout = nil
                onUpdateClip(updated, true)
            }
    }

    private func snappedRotationDegrees(for location: CGPoint, anchor: RotateDragAnchor) -> Double {
        let currentAngle = atan2(
            Double(location.y - anchor.center.y),
            Double(location.x - anchor.center.x)
        ) * 180.0 / .pi
        var delta = currentAngle - anchor.startAngleDegrees
        while delta > 180 { delta -= 360 }
        while delta < -180 { delta += 360 }

        var candidate = anchor.clip.rotationDegrees + delta
        while candidate > 180 { candidate -= 360 }
        while candidate < -180 { candidate += 360 }

        for target in [-180.0, -90.0, 0.0, 90.0, 180.0] {
            if abs(candidate - target) <= Layout.angleSnapThreshold {
                return target == -180.0 ? 180.0 : target
            }
        }
        return min(max(TextOverlayClip.rotationRange.lowerBound, candidate), TextOverlayClip.rotationRange.upperBound)
    }

    private func commitInlineEditIfNeeded() {
        guard let editingClipID else { return }
        if let clip = trackState.clip(id: editingClipID) {
            var updated = clip
            updated.text = draftText
            onUpdateClip(updated, true)
        }
        self.editingClipID = nil
        isInlineEditorFocused = false
    }

    private func textAlignment(for alignment: TextOverlayAlignment) -> TextAlignment {
        switch alignment {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}
