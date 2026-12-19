import AppKit
import SwiftUI

/// Single shared local `.scrollWheel` monitor and hover-cursor coordinator for all trackpad-scrubbable sliders.
/// Ensures O(1) monitor overhead and zero `NSCursor.push/pop` stack imbalance across stacked sliders.
@MainActor
public final class TrackpadScrubRouter {
    public static let shared = TrackpadScrubRouter()

    private let hosts = NSHashTable<TrackpadScrubHostView>.weakObjects()
    private let scrollExclusionViews = NSHashTable<NSView>.weakObjects()
    private weak var activeScrubHost: TrackpadScrubHostView?
    private weak var activeCursorHost: TrackpadScrubHostView?
    nonisolated(unsafe) private var scrollMonitor: Any?

    private init() {}

    deinit {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
    }

    /// Ends any in-flight trackpad scrub session cleanly (e.g. before starting a mouse drag)
    /// so `onEditingChanged(true/false)` undo boundaries stay strictly balanced.
    public func endActiveScrubIfNeeded() {
        guard let active = activeScrubHost else { return }
        activeScrubHost = nil
        active.endScrubSessionIfNeeded()
    }

    /// Registers a view region (such as a horizontally scrollable timeline) where
    /// two-finger `.scrollWheel` events must never be hijacked by slider scrubbing.
    public func registerScrollExclusion(_ view: NSView) {
        if !scrollExclusionViews.contains(view) {
            scrollExclusionViews.add(view)
        }
    }

    public func unregisterScrollExclusion(_ view: NSView) {
        scrollExclusionViews.remove(view)
    }

    private func isPointInScrollExclusion(in window: NSWindow, windowLocation: NSPoint) -> Bool {
        for view in scrollExclusionViews.allObjects {
            guard view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
            let localPt = view.convert(windowLocation, from: nil)
            let activeRect = view.visibleRect
            if !activeRect.isEmpty && view.bounds.contains(localPt) && activeRect.contains(localPt) {
                return true
            }
        }
        return false
    }

    func register(_ host: TrackpadScrubHostView) {
        if !hosts.contains(host) {
            hosts.add(host)
        }
        installMonitorIfNeeded()
    }

    func unregister(_ host: TrackpadScrubHostView) {
        if activeScrubHost === host {
            activeScrubHost = nil
        }
        if activeCursorHost === host {
            activeCursorHost = nil
            NSCursor.arrow.set()
        }
        hosts.remove(host)
        removeMonitorIfEmpty()
    }

    func hostDidBeginScrub(_ host: TrackpadScrubHostView) {
        if let previous = activeScrubHost, previous !== host {
            activeScrubHost = nil
            previous.endScrubSessionIfNeeded()
        }
        activeScrubHost = host
    }

    func hostDidEndScrub(_ host: TrackpadScrubHostView) {
        if activeScrubHost === host {
            activeScrubHost = nil
        }
    }

    func hostDidEnterCursor(_ host: TrackpadScrubHostView) {
        guard host.isEffectiveActive, host.window != nil, !host.isHiddenOrHasHiddenAncestor else { return }
        activeCursorHost = host
        NSCursor.resizeLeftRight.set()
    }

    func hostDidExitCursor(_ host: TrackpadScrubHostView) {
        if activeCursorHost === host {
            activeCursorHost = nil
            NSCursor.arrow.set()
        }
    }

    func hostDidDeactivate(_ host: TrackpadScrubHostView) {
        if activeScrubHost === host {
            activeScrubHost = nil
        }
        host.endScrubSessionIfNeeded()
        if activeCursorHost === host {
            activeCursorHost = nil
            NSCursor.arrow.set()
        }
    }

    func hostDidActivate(_ host: TrackpadScrubHostView) {
        if host.isMouseInsideVisibleRect {
            hostDidEnterCursor(host)
        }
    }

    private func installMonitorIfNeeded() {
        guard scrollMonitor == nil, hosts.count > 0 else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return self.handleScrollWheel(event)
        }
    }

    private func removeMonitorIfEmpty() {
        guard hosts.count == 0, let monitor = scrollMonitor else { return }
        NSEvent.removeMonitor(monitor)
        scrollMonitor = nil
    }

    private func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        // Never interfere while a mouse drag is in progress or while editing text.
        guard NSEvent.pressedMouseButtons == 0 else { return event }
        if let responder = event.window?.firstResponder, responder is NSText {
            return event
        }
        guard let eventWindow = event.window else { return event }

        // Never hijack scrollWheel events when the cursor is over a registered timeline/scroll region.
        if isPointInScrollExclusion(in: eventWindow, windowLocation: event.locationInWindow) {
            endActiveScrubIfNeeded()
            return event
        }

        let sample = Self.makeSample(from: event)

        // Route directly to the active scrubbing host until gesture ends so slight finger drift
        // doesn't hop to a neighbor slider mid-drag. If a new gesture begins outside the host,
        // immediately release the previous host so it never steals unrelated swipes.
        if let active = activeScrubHost {
            let isNewGestureStart = sample.phase.contains(.began) || sample.phase.contains(.mayBegin)
            let stillValid = active.window === eventWindow &&
                active.isEffectiveActive &&
                !active.isHiddenOrHasHiddenAncestor &&
                (!isNewGestureStart || active.containsWindowPointInVisibleRect(event.locationInWindow))
            if stillValid {
                let consumed = active.handleScrollSample(sample)
                return consumed ? nil : event
            } else {
                activeScrubHost = nil
                active.endScrubSessionIfNeeded()
            }
        }

        // Only precise trackpad events should hijack hover hit-testing.
        guard sample.hasPreciseScrollingDeltas else { return event }

        let targetHost = resolveHoveredHost(in: eventWindow, windowLocation: event.locationInWindow)
        guard let targetHost else { return event }

        let consumed = targetHost.handleScrollSample(sample)
        return consumed ? nil : event
    }

    private func resolveHoveredHost(in window: NSWindow, windowLocation: NSPoint) -> TrackpadScrubHostView? {
        if let cursorHost = activeCursorHost,
           cursorHost.window === window,
           cursorHost.isEffectiveActive,
           !cursorHost.isHiddenOrHasHiddenAncestor,
           cursorHost.containsWindowPointInVisibleRect(windowLocation) {
            return cursorHost
        }

        for candidate in hosts.allObjects {
            if candidate.window === window,
               candidate.isEffectiveActive,
               !candidate.isHiddenOrHasHiddenAncestor,
               candidate.containsWindowPointInVisibleRect(windowLocation) {
                return candidate
            }
        }
        return nil
    }

    private static func makeSample(from event: NSEvent) -> TrackpadScrollSample {
        TrackpadScrollSample(
            scrollingDeltaX: Double(event.scrollingDeltaX),
            scrollingDeltaY: Double(event.scrollingDeltaY),
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            isDirectionInvertedFromDevice: event.isDirectionInvertedFromDevice,
            phase: convertPhase(event.phase),
            momentumPhase: convertPhase(event.momentumPhase),
            isOptionPressed: event.modifierFlags.contains(.option)
        )
    }

    private static func convertPhase(_ phase: NSEvent.Phase) -> TrackpadScrollPhase {
        var mapped: TrackpadScrollPhase = []
        if phase.contains(.began) { mapped.insert(.began) }
        if phase.contains(.stationary) { mapped.insert(.stationary) }
        if phase.contains(.changed) { mapped.insert(.changed) }
        if phase.contains(.ended) { mapped.insert(.ended) }
        if phase.contains(.cancelled) { mapped.insert(.cancelled) }
        if phase.contains(.mayBegin) { mapped.insert(.mayBegin) }
        return mapped
    }
}

/// Transparent AppKit overlay/underlay host view supplying reliable `.resizeLeftRight` cursor rects
/// and routing trackpad deltas through `TrackpadScrubEngine` while passing clicks/drags straight through.
@MainActor
final class TrackpadScrubHostView: NSView {
    var getValue: () -> Double = { 0 }
    var setValue: (Double) -> Void = { _ in }
    var config = TrackpadScrubConfig(range: 0...1)
    var onEditingChanged: (Bool) -> Void = { _ in }

    var isEffectiveActive: Bool = true {
        didSet {
            guard oldValue != isEffectiveActive else { return }
            refreshCursorRects()
            if !isEffectiveActive {
                TrackpadScrubRouter.shared.hostDidDeactivate(self)
            } else {
                TrackpadScrubRouter.shared.hostDidActivate(self)
            }
        }
    }

    private var engine = TrackpadScrubEngine()
    private var watchdogTask: Task<Void, Never>?
    private var trackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    var isMouseInsideVisibleRect: Bool {
        guard let window, window.isVisible else { return false }
        return containsWindowPointInVisibleRect(window.mouseLocationOutsideOfEventStream)
    }

    func containsWindowPointInVisibleRect(_ windowPoint: NSPoint) -> Bool {
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return false }
        let localPt = convert(windowPoint, from: nil)
        let activeRect = visibleRect
        return !activeRect.isEmpty && bounds.contains(localPt) && activeRect.contains(localPt)
    }

    func refreshCursorRects() {
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        let rect = visibleRect
        if isEffectiveActive && !isHiddenOrHasHiddenAncestor && !rect.isEmpty {
            addCursorRect(rect, cursor: .resizeLeftRight)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isEffectiveActive && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty {
            NSCursor.resizeLeftRight.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        refreshCursorRects()
    }

    override func mouseEntered(with event: NSEvent) {
        TrackpadScrubRouter.shared.hostDidEnterCursor(self)
    }

    override func mouseExited(with event: NSEvent) {
        TrackpadScrubRouter.shared.hostDidExitCursor(self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshCursorRects()
    }

    override func layout() {
        super.layout()
        refreshCursorRects()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            TrackpadScrubRouter.shared.register(self)
            refreshCursorRects()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            endScrubSessionIfNeeded()
            TrackpadScrubRouter.shared.unregister(self)
            window?.invalidateCursorRects(for: self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func handleScrollSample(_ sample: TrackpadScrollSample) -> Bool {
        let output = engine.process(sample, currentValue: getValue(), config: config)

        if output.beganEditing {
            TrackpadScrubRouter.shared.hostDidBeginScrub(self)
            onEditingChanged(true)
        }

        if let nextValue = output.newValue, nextValue != getValue() {
            setValue(nextValue)
        }

        if output.shouldArmWatchdog {
            armWatchdog()
        }

        if output.endedEditing {
            watchdogTask?.cancel()
            watchdogTask = nil
            TrackpadScrubRouter.shared.hostDidEndScrub(self)
            onEditingChanged(false)
        } else if !engine.isEditing && !output.shouldArmWatchdog {
            TrackpadScrubRouter.shared.hostDidEndScrub(self)
        }

        return output.shouldConsumeEvent
    }

    func endScrubSessionIfNeeded() {
        watchdogTask?.cancel()
        watchdogTask = nil
        if engine.endEditingIfNeeded() {
            TrackpadScrubRouter.shared.hostDidEndScrub(self)
            onEditingChanged(false)
        } else {
            TrackpadScrubRouter.shared.hostDidEndScrub(self)
        }
    }

    private func armWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.endScrubSessionIfNeeded()
        }
    }
}

private struct TrackpadScrubBridgeRepresentable: NSViewRepresentable {
    let getValue: () -> Double
    let setValue: (Double) -> Void
    let config: TrackpadScrubConfig
    let isActive: Bool
    let onEditingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> TrackpadScrubHostView {
        let view = TrackpadScrubHostView(frame: .zero)
        sync(view)
        return view
    }

    func updateNSView(_ nsView: TrackpadScrubHostView, context: Context) {
        sync(nsView)
        nsView.refreshCursorRects()
    }

    static func dismantleNSView(_ nsView: TrackpadScrubHostView, coordinator: ()) {
        nsView.endScrubSessionIfNeeded()
        TrackpadScrubRouter.shared.unregister(nsView)
    }

    private func sync(_ view: TrackpadScrubHostView) {
        view.getValue = getValue
        view.setValue = setValue
        view.config = config
        view.onEditingChanged = onEditingChanged
        view.isEffectiveActive = isActive
    }
}

public struct TrackpadHorizontalScrubModifier: ViewModifier {
    @Environment(\.isEnabled) private var envIsEnabled

    @Binding private var value: Double
    private let config: TrackpadScrubConfig
    private let isActive: Bool
    private let onEditingChanged: (Bool) -> Void

    public init(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 0,
        scale: SliderScale = .linear,
        fullRangePoints: Double = 300.0,
        fineSensitivityMultiplier: Double = 0.2,
        isActive: Bool = true,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self._value = value
        self.config = TrackpadScrubConfig(
            range: range,
            step: step,
            scale: scale,
            fullRangePoints: fullRangePoints,
            fineSensitivityMultiplier: fineSensitivityMultiplier
        )
        self.isActive = isActive
        self.onEditingChanged = onEditingChanged
    }

    public func body(content: Content) -> some View {
        let effectiveActive = envIsEnabled && isActive
        content
            .background(
                TrackpadScrubBridgeRepresentable(
                    getValue: { value },
                    setValue: { value = $0 },
                    config: config,
                    isActive: effectiveActive,
                    onEditingChanged: onEditingChanged
                )
            )
    }
}

public extension View {
    /// Adds hover horizontal resize cursor feedback (`NSCursor.resizeLeftRight`) and two-finger
    /// horizontal trackpad scrubbing without blocking vertical `ScrollView` scrolling or momentum.
    func trackpadHorizontalScrub(
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double = 0,
        scale: SliderScale = .linear,
        fullRangePoints: Double = 300.0,
        fineSensitivityMultiplier: Double = 0.2,
        isActive: Bool = true,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        modifier(
            TrackpadHorizontalScrubModifier(
                value: value,
                range: range,
                step: step,
                scale: scale,
                fullRangePoints: fullRangePoints,
                fineSensitivityMultiplier: fineSensitivityMultiplier,
                isActive: isActive,
                onEditingChanged: onEditingChanged
            )
        )
    }
}
