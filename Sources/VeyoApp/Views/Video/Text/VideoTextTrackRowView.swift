import DevelopPanels
import EditEngine
import SwiftUI

// MARK: - Track Header (76pt wide, aligned with VideoTimelineView.Layout.trackHeaderWidth)

/// Standalone `T1` header matching `VideoTimelineView`'s 76pt track-header column.
public struct VideoTextTrackHeaderView: View {
    public let trackState: TextOverlayTrackState
    public let height: CGFloat
    public let onToggleVisibility: () -> Void
    public let onToggleLock: () -> Void

    public init(
        trackState: TextOverlayTrackState,
        height: CGFloat = 34,
        onToggleVisibility: @escaping () -> Void,
        onToggleLock: @escaping () -> Void
    ) {
        self.trackState = trackState
        self.height = height
        self.onToggleVisibility = onToggleVisibility
        self.onToggleLock = onToggleLock
    }

    public var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 0.62, green: 0.40, blue: 0.96))
                .frame(width: 3, height: min(20, max(12, height - 10)))

            Text("T1")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(trackState.isVisible ? DevelopTheme.labelPrimary : DevelopTheme.labelMuted)

            Spacer(minLength: 2)

            Button(action: onToggleVisibility) {
                Image(systemName: trackState.isVisible ? "eye.fill" : "eye.slash")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(trackState.isVisible ? DevelopTheme.labelSecondary : Color.orange)
                    .frame(width: 17, height: 17)
                    .background(Color(white: 0.21))
                    .cornerRadius(3)
            }
            .buttonStyle(.plain)
            .help(trackState.isVisible ? "隐藏文字轨 T1" : "显示文字轨 T1")

            Button(action: onToggleLock) {
                Image(systemName: trackState.isLocked ? "lock.fill" : "lock.open")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(trackState.isLocked ? .black : DevelopTheme.labelSecondary)
                    .frame(width: 17, height: 17)
                    .background(trackState.isLocked ? Color.amberLock : Color(white: 0.21))
                    .cornerRadius(3)
            }
            .buttonStyle(.plain)
            .help(trackState.isLocked ? "解锁文字轨 T1" : "锁定文字轨 T1")
        }
        .padding(.horizontal, 6)
        .frame(width: 76, height: height)
        .background(Color(white: 0.14))
    }
}

private extension Color {
    static let amberLock = Color(red: 0.96, green: 0.72, blue: 0.22)
    static let textClipFill = Color(red: 0.42, green: 0.24, blue: 0.72)
    static let textClipFillSelected = Color(red: 0.56, green: 0.34, blue: 0.92)
    static let textClipBorder = Color(red: 0.74, green: 0.56, blue: 1.0)
    static let textClipAmberAccent = Color(red: 0.96, green: 0.74, blue: 0.32)
}

// MARK: - Track Lane (Clip Capsules + Move / Trim / Snap / Delete)

/// Scrollable lane strip displaying `T1` purple/amber text capsule segments.
public struct VideoTextTrackLaneView: View {
    private enum DragMode {
        case move
        case trimLeft
        case trimRight
    }

    private enum Layout {
        static let handleWidth: CGFloat = 8
        static let minClipWidth: CGFloat = 24
        static let snapThresholdPoints: CGFloat = 8
    }

    public let trackState: TextOverlayTrackState
    public let selectedClipID: UUID?
    public let pixelsPerSecond: CGFloat
    public let playheadSeconds: Double
    public let contentWidth: CGFloat
    public let height: CGFloat
    public let onSelect: (UUID?) -> Void
    public let onUpdateClip: (TextOverlayClip, Bool) -> Void
    public let onDeleteClip: (UUID) -> Void

    @State private var activeDragClipID: UUID?
    @State private var dragStartClip: TextOverlayClip?
    @State private var dragMode: DragMode?
    @State private var snapGuideSeconds: Double?
    @FocusState private var isLaneFocused: Bool

    public init(
        trackState: TextOverlayTrackState,
        selectedClipID: UUID?,
        pixelsPerSecond: CGFloat,
        playheadSeconds: Double,
        contentWidth: CGFloat,
        height: CGFloat = 34,
        onSelect: @escaping (UUID?) -> Void,
        onUpdateClip: @escaping (TextOverlayClip, Bool) -> Void,
        onDeleteClip: @escaping (UUID) -> Void
    ) {
        self.trackState = trackState
        self.selectedClipID = selectedClipID
        self.pixelsPerSecond = pixelsPerSecond
        self.playheadSeconds = playheadSeconds
        self.contentWidth = contentWidth
        self.height = height
        self.onSelect = onSelect
        self.onUpdateClip = onUpdateClip
        self.onDeleteClip = onDeleteClip
    }

    private var safePPS: CGFloat {
        max(1, pixelsPerSecond)
    }

    private var snapThresholdSeconds: Double {
        Double(Layout.snapThresholdPoints / safePPS)
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(white: 0.115))
                .overlay(
                    Rectangle()
                        .fill(Color(red: 0.52, green: 0.32, blue: 0.85).opacity(0.06))
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    isLaneFocused = true
                    onSelect(nil)
                }

            ForEach(trackState.clips) { clip in
                textClipCapsule(for: clip)
            }

            if let snapGuideSeconds {
                let x = CGFloat(max(0, snapGuideSeconds)) * safePPS
                Rectangle()
                    .fill(Color.textClipAmberAccent)
                    .frame(width: 1.5, height: height)
                    .offset(x: x)
                    .allowsHitTesting(false)
            }

            if trackState.isLocked {
                Color.black.opacity(0.22)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: max(1, contentWidth), height: height, alignment: .topLeading)
        .clipped()
        .opacity(trackState.isVisible ? 1.0 : 0.45)
        .focusable()
        .focused($isLaneFocused)
        .onKeyPress(.delete) {
            handleDeleteKey()
        }
        .onKeyPress(.deleteForward) {
            handleDeleteKey()
        }
    }

    private func handleDeleteKey() -> KeyPress.Result {
        guard !trackState.isLocked, let selectedClipID else {
            return .ignored
        }
        onDeleteClip(selectedClipID)
        return .handled
    }

    @ViewBuilder
    private func textClipCapsule(for clip: TextOverlayClip) -> some View {
        let isSelected = selectedClipID == clip.id
        let x = CGFloat(max(0, clip.timelineStartSeconds)) * safePPS
        let w = max(Layout.minClipWidth, CGFloat(clip.durationSeconds) * safePPS)
        let capsuleHeight = max(20, height - 6)

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.textClipFillSelected : Color.textClipFill)
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.textClipAmberAccent.opacity(isSelected ? 0.24 : 0.14),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isSelected ? Color.textClipAmberAccent : Color.textClipBorder.opacity(0.55),
                            lineWidth: isSelected ? 1.6 : 0.9
                        )
                )

            HStack(spacing: 4) {
                Text("T")
                    .font(.system(size: 8.5, weight: .black, design: .monospaced))
                    .foregroundStyle(.black.opacity(0.85))
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1)
                    .background(Color.textClipAmberAccent.opacity(0.92))
                    .cornerRadius(3)

                Text(clip.summaryText)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 2)
            }
            .padding(.horizontal, Layout.handleWidth + 2)
            .allowsHitTesting(false)

            if !trackState.isLocked {
                // Left trim handle
                HStack {
                    trimHandle(isLeft: true, isSelected: isSelected)
                        .gesture(clipDragGesture(for: clip, mode: .trimLeft))
                    Spacer(minLength: 0)
                    trimHandle(isLeft: false, isSelected: isSelected)
                        .gesture(clipDragGesture(for: clip, mode: .trimRight))
                }
            }
        }
        .frame(width: w, height: capsuleHeight)
        .offset(x: x, y: (height - capsuleHeight) * 0.5)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture {
            isLaneFocused = true
            onSelect(clip.id)
        }
        .gesture(
            clipDragGesture(for: clip, mode: .move),
            including: trackState.isLocked ? .none : .all
        )
        .contextMenu {
            if !trackState.isLocked {
                Button("选中文字") {
                    onSelect(clip.id)
                }
                Divider()
                Button("删除文字", role: .destructive) {
                    onDeleteClip(clip.id)
                }
            }
        }
        .help("\(clip.summaryText) (\(String(format: "%.2fs", clip.timelineStartSeconds)) – \(String(format: "%.2fs", clip.timelineEndSeconds)))")
    }

    private func trimHandle(isLeft: Bool, isSelected: Bool) -> some View {
        ZStack {
            Color.white.opacity(0.001)
            RoundedRectangle(cornerRadius: 1)
                .fill(isSelected ? Color.textClipAmberAccent : Color.white.opacity(0.42))
                .frame(width: 2.5, height: max(10, height - 18))
                .padding(isLeft ? .leading : .trailing, 2)
        }
        .frame(width: Layout.handleWidth, height: max(20, height - 6))
        .contentShape(Rectangle())
    }

    private func clipDragGesture(for clip: TextOverlayClip, mode: DragMode) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { value in
                guard !trackState.isLocked else { return }
                if activeDragClipID != clip.id {
                    activeDragClipID = clip.id
                    dragStartClip = clip
                    dragMode = mode
                    onSelect(clip.id)
                    isLaneFocused = true
                }
                guard let anchor = dragStartClip, let currentMode = dragMode else { return }
                let (updated, snapped) = computeUpdatedClip(
                    from: anchor,
                    mode: currentMode,
                    translationX: value.translation.width
                )
                snapGuideSeconds = snapped
                onUpdateClip(updated, false)
            }
            .onEnded { value in
                guard !trackState.isLocked else { return }
                let anchor = dragStartClip ?? clip
                let currentMode = dragMode ?? mode
                let (updated, _) = computeUpdatedClip(
                    from: anchor,
                    mode: currentMode,
                    translationX: value.translation.width
                )
                activeDragClipID = nil
                dragStartClip = nil
                dragMode = nil
                snapGuideSeconds = nil
                onUpdateClip(updated, true)
            }
    }

    private func computeUpdatedClip(
        from anchor: TextOverlayClip,
        mode: DragMode,
        translationX: CGFloat
    ) -> (TextOverlayClip, Double?) {
        let deltaSeconds = Double(translationX / safePPS)
        var updated = anchor
        var snappedTime: Double?

        switch mode {
        case .move:
            var newStart = max(0.0, anchor.timelineStartSeconds + deltaSeconds)
            let newEnd = newStart + anchor.durationSeconds
            if abs(newStart - playheadSeconds) <= snapThresholdSeconds {
                newStart = max(0.0, playheadSeconds)
                snappedTime = newStart
            } else if abs(newEnd - playheadSeconds) <= snapThresholdSeconds {
                newStart = max(0.0, playheadSeconds - anchor.durationSeconds)
                snappedTime = playheadSeconds
            } else if abs(newStart) <= snapThresholdSeconds {
                newStart = 0.0
                snappedTime = 0.0
            }
            updated.timelineStartSeconds = newStart

        case .trimLeft:
            let fixedEnd = anchor.timelineEndSeconds
            let maxStart = fixedEnd - TextOverlayClip.minimumDurationSeconds
            var newStart = min(max(0.0, anchor.timelineStartSeconds + deltaSeconds), maxStart)
            if abs(newStart - playheadSeconds) <= snapThresholdSeconds,
               playheadSeconds >= 0,
               playheadSeconds <= maxStart {
                newStart = playheadSeconds
                snappedTime = playheadSeconds
            } else if abs(newStart) <= snapThresholdSeconds {
                newStart = 0.0
                snappedTime = 0.0
            }
            updated.timelineStartSeconds = newStart
            updated.durationSeconds = max(TextOverlayClip.minimumDurationSeconds, fixedEnd - newStart)

        case .trimRight:
            let minEnd = anchor.timelineStartSeconds + TextOverlayClip.minimumDurationSeconds
            var newEnd = max(minEnd, anchor.timelineEndSeconds + deltaSeconds)
            if abs(newEnd - playheadSeconds) <= snapThresholdSeconds,
               playheadSeconds >= minEnd {
                newEnd = playheadSeconds
                snappedTime = playheadSeconds
            }
            updated.durationSeconds = max(TextOverlayClip.minimumDurationSeconds, newEnd - anchor.timelineStartSeconds)
        }

        return (updated, snappedTime)
    }
}

// MARK: - Combined Standalone Row

/// Combined `T1` header + track lane for drop-in usage above `V1` inside `VideoTimelineView`.
public struct VideoTextTrackRowView: View {
    public let trackState: TextOverlayTrackState
    public let selectedClipID: UUID?
    public let pixelsPerSecond: CGFloat
    public let playheadSeconds: Double
    public let contentWidth: CGFloat
    public let height: CGFloat
    public let onSelect: (UUID?) -> Void
    public let onUpdateClip: (TextOverlayClip, Bool) -> Void
    public let onDeleteClip: (UUID) -> Void
    public let onToggleVisibility: () -> Void
    public let onToggleLock: () -> Void

    public init(
        trackState: TextOverlayTrackState,
        selectedClipID: UUID?,
        pixelsPerSecond: CGFloat,
        playheadSeconds: Double,
        contentWidth: CGFloat,
        height: CGFloat = 34,
        onSelect: @escaping (UUID?) -> Void,
        onUpdateClip: @escaping (TextOverlayClip, Bool) -> Void,
        onDeleteClip: @escaping (UUID) -> Void,
        onToggleVisibility: @escaping () -> Void,
        onToggleLock: @escaping () -> Void
    ) {
        self.trackState = trackState
        self.selectedClipID = selectedClipID
        self.pixelsPerSecond = pixelsPerSecond
        self.playheadSeconds = playheadSeconds
        self.contentWidth = contentWidth
        self.height = height
        self.onSelect = onSelect
        self.onUpdateClip = onUpdateClip
        self.onDeleteClip = onDeleteClip
        self.onToggleVisibility = onToggleVisibility
        self.onToggleLock = onToggleLock
    }

    public var body: some View {
        HStack(spacing: 0) {
            VideoTextTrackHeaderView(
                trackState: trackState,
                height: height,
                onToggleVisibility: onToggleVisibility,
                onToggleLock: onToggleLock
            )
            Divider().background(DevelopTheme.divider)
            VideoTextTrackLaneView(
                trackState: trackState,
                selectedClipID: selectedClipID,
                pixelsPerSecond: pixelsPerSecond,
                playheadSeconds: playheadSeconds,
                contentWidth: contentWidth,
                height: height,
                onSelect: onSelect,
                onUpdateClip: onUpdateClip,
                onDeleteClip: onDeleteClip
            )
        }
        .frame(height: height)
    }
}
