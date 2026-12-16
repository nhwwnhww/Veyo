import Foundation

/// Framework-agnostic mirror of `NSEvent.Phase` for deterministic unit testing in `DevelopPanels`.
public struct TrackpadScrollPhase: OptionSet, Sendable, Equatable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let began = TrackpadScrollPhase(rawValue: 1 << 0)
    public static let stationary = TrackpadScrollPhase(rawValue: 1 << 1)
    public static let changed = TrackpadScrollPhase(rawValue: 1 << 2)
    public static let ended = TrackpadScrollPhase(rawValue: 1 << 3)
    public static let cancelled = TrackpadScrollPhase(rawValue: 1 << 4)
    public static let mayBegin = TrackpadScrollPhase(rawValue: 1 << 5)
}

/// Pure data snapshot of a single AppKit `.scrollWheel` event consumed by `TrackpadScrubEngine`.
public struct TrackpadScrollSample: Sendable, Equatable {
    public let scrollingDeltaX: Double
    public let scrollingDeltaY: Double
    public let hasPreciseScrollingDeltas: Bool
    public let isDirectionInvertedFromDevice: Bool
    public let phase: TrackpadScrollPhase
    public let momentumPhase: TrackpadScrollPhase
    public let isOptionPressed: Bool

    public init(
        scrollingDeltaX: Double,
        scrollingDeltaY: Double,
        hasPreciseScrollingDeltas: Bool,
        isDirectionInvertedFromDevice: Bool = true,
        phase: TrackpadScrollPhase = [],
        momentumPhase: TrackpadScrollPhase = [],
        isOptionPressed: Bool = false
    ) {
        self.scrollingDeltaX = scrollingDeltaX
        self.scrollingDeltaY = scrollingDeltaY
        self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
        self.isDirectionInvertedFromDevice = isDirectionInvertedFromDevice
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.isOptionPressed = isOptionPressed
    }
}

/// Configuration parameters describing the target slider scale, bounds, step, and scrub sensitivity.
public struct TrackpadScrubConfig: Sendable, Equatable {
    public let range: ClosedRange<Double>
    public let step: Double
    public let scale: SliderScale
    public let fullRangePoints: Double
    public let fineSensitivityMultiplier: Double
    public let horizontalDominanceRatio: Double

    public init(
        range: ClosedRange<Double>,
        step: Double = 0,
        scale: SliderScale = .linear,
        fullRangePoints: Double = 300.0,
        fineSensitivityMultiplier: Double = 0.2,
        horizontalDominanceRatio: Double = 1.2
    ) {
        self.range = range
        self.step = step
        self.scale = scale
        self.fullRangePoints = fullRangePoints
        self.fineSensitivityMultiplier = fineSensitivityMultiplier
        self.horizontalDominanceRatio = horizontalDominanceRatio
    }
}

/// Result of processing one `TrackpadScrollSample` against `TrackpadScrubEngine`.
public struct TrackpadScrubOutput: Sendable, Equatable {
    public let shouldConsumeEvent: Bool
    public let beganEditing: Bool
    public let endedEditing: Bool
    public let newValue: Double?
    public let shouldArmWatchdog: Bool

    public static let passthrough = TrackpadScrubOutput(
        shouldConsumeEvent: false,
        beganEditing: false,
        endedEditing: false,
        newValue: nil,
        shouldArmWatchdog: false
    )
}

/// Deterministic state machine and math engine for two-finger trackpad horizontal slider scrubbing.
public struct TrackpadScrubEngine: Sendable {
    private enum GestureLock: Sendable {
        case idle
        case undecided
        case scrubbing
        case passthroughVertical
    }

    private var lock: GestureLock = .idle
    public private(set) var isEditing: Bool = false
    private var accumulatedFraction: Double = 0
    private var lastGestureWasScrubbing: Bool = false

    public init() {}

    /// Converts AppKit `scrollingDeltaX` into a physical finger-direction delta so swiping
    /// physically right is always positive regardless of macOS Natural Scrolling preference.
    public static func physicalDeltaX(
        scrollingDeltaX: Double,
        isDirectionInvertedFromDevice: Bool
    ) -> Double {
        guard scrollingDeltaX.isFinite else { return 0 }
        return isDirectionInvertedFromDevice ? scrollingDeltaX : -scrollingDeltaX
    }

    /// Returns `true` only when horizontal motion strictly dominates vertical motion by `ratio`.
    public static func isHorizontallyDominant(
        deltaX: Double,
        deltaY: Double,
        ratio: Double = 1.2
    ) -> Bool {
        guard deltaX.isFinite, deltaY.isFinite, ratio.isFinite, ratio > 0 else { return false }
        let absX = abs(deltaX)
        let absY = abs(deltaY)
        return absX > 0 && absX > absY * ratio
    }

    public mutating func process(
        _ sample: TrackpadScrollSample,
        currentValue: Double,
        config: TrackpadScrubConfig
    ) -> TrackpadScrubOutput {
        guard sample.hasPreciseScrollingDeltas else {
            return .passthrough
        }

        // Ignore all momentum events so values stop moving immediately on finger lift.
        if !sample.momentumPhase.isEmpty {
            if isEditing {
                isEditing = false
                lock = .idle
                let momentumEnded = sample.momentumPhase.contains(.ended) || sample.momentumPhase.contains(.cancelled)
                lastGestureWasScrubbing = !momentumEnded
                return TrackpadScrubOutput(
                    shouldConsumeEvent: true,
                    beganEditing: false,
                    endedEditing: true,
                    newValue: nil,
                    shouldArmWatchdog: false
                )
            }
            if lastGestureWasScrubbing {
                if sample.momentumPhase.contains(.ended) || sample.momentumPhase.contains(.cancelled) {
                    lastGestureWasScrubbing = false
                }
                return TrackpadScrubOutput(
                    shouldConsumeEvent: true,
                    beganEditing: false,
                    endedEditing: false,
                    newValue: nil,
                    shouldArmWatchdog: false
                )
            }
            return .passthrough
        }

        var didBeginEditing = false
        var didEndPreviousSession = false

        if sample.phase.contains(.began) || sample.phase.contains(.mayBegin) {
            lastGestureWasScrubbing = false
            if isEditing {
                isEditing = false
                didEndPreviousSession = true
            }
            lock = .undecided
            if sample.scrollingDeltaX == 0 && sample.scrollingDeltaY == 0 {
                return TrackpadScrubOutput(
                    shouldConsumeEvent: false,
                    beganEditing: false,
                    endedEditing: didEndPreviousSession,
                    newValue: nil,
                    shouldArmWatchdog: false
                )
            }
        }

        if sample.phase.contains(.ended) || sample.phase.contains(.cancelled) {
            let wasScrubbing = (lock == .scrubbing || isEditing)
            let wasEditing = isEditing || didEndPreviousSession
            isEditing = false
            lock = .idle
            lastGestureWasScrubbing = wasScrubbing
            return TrackpadScrubOutput(
                shouldConsumeEvent: wasScrubbing,
                beganEditing: false,
                endedEditing: wasEditing,
                newValue: nil,
                shouldArmWatchdog: false
            )
        }

        if lock == .passthroughVertical {
            return .passthrough
        }

        if lock == .idle || lock == .undecided {
            if sample.scrollingDeltaX == 0 && sample.scrollingDeltaY == 0 {
                return TrackpadScrubOutput(
                    shouldConsumeEvent: false,
                    beganEditing: false,
                    endedEditing: didEndPreviousSession,
                    newValue: nil,
                    shouldArmWatchdog: false
                )
            }

            if Self.isHorizontallyDominant(
                deltaX: sample.scrollingDeltaX,
                deltaY: sample.scrollingDeltaY,
                ratio: config.horizontalDominanceRatio
            ) {
                lock = .scrubbing
                isEditing = true
                didBeginEditing = true
                lastGestureWasScrubbing = true
                accumulatedFraction = config.scale.fraction(for: currentValue, in: config.range)
            } else {
                lock = .passthroughVertical
                lastGestureWasScrubbing = false
                return TrackpadScrubOutput(
                    shouldConsumeEvent: false,
                    beganEditing: false,
                    endedEditing: didEndPreviousSession,
                    newValue: nil,
                    shouldArmWatchdog: false
                )
            }
        }

        // Locked to horizontal scrubbing.
        let physDX = Self.physicalDeltaX(
            scrollingDeltaX: sample.scrollingDeltaX,
            isDirectionInvertedFromDevice: sample.isDirectionInvertedFromDevice
        )
        let sensitivity = sample.isOptionPressed ? config.fineSensitivityMultiplier : 1.0
        let sweepPoints = max(config.fullRangePoints, 1.0)
        let deltaFrac = (physDX / sweepPoints) * sensitivity
        accumulatedFraction = min(max(accumulatedFraction + deltaFrac, 0.0), 1.0)

        let raw = config.scale.value(for: accumulatedFraction, in: config.range)
        let nextVal = snapped(raw, in: config.range, step: config.step)

        return TrackpadScrubOutput(
            shouldConsumeEvent: true,
            beganEditing: didBeginEditing,
            endedEditing: didEndPreviousSession,
            newValue: nextVal,
            shouldArmWatchdog: true
        )
    }

    /// Terminates an open editing session on timeout (150ms idle), view teardown, or mouse drag handoff.
    public mutating func endEditingIfNeeded() -> Bool {
        lock = .idle
        lastGestureWasScrubbing = false
        guard isEditing else { return false }
        isEditing = false
        return true
    }

    private func snapped(_ raw: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let clamped = min(max(raw, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let quantized = (clamped / step).rounded() * step
        return min(max(quantized, range.lowerBound), range.upperBound)
    }
}
