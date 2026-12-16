import DevelopPanels
import XCTest

final class TrackpadScrubEngineTests: XCTestCase {
    func testHorizontalVsVerticalDominanceAndAxisLock() {
        var engine = TrackpadScrubEngine()
        let config = TrackpadScrubConfig(range: -5.0...5.0, step: 0.01)

        // 1. Non-precise legacy mouse wheel must pass through untouched.
        let mouseWheel = TrackpadScrollSample(
            scrollingDeltaX: 15,
            scrollingDeltaY: 0,
            hasPreciseScrollingDeltas: false
        )
        let mouseOut = engine.process(mouseWheel, currentValue: 0, config: config)
        XCTAssertEqual(mouseOut, .passthrough)
        XCTAssertFalse(engine.isEditing)

        // 2. Diagonal / vertical-dominant scroll (|dx| <= |dy| * 1.2) locks passthroughVertical.
        let beginVertical = TrackpadScrollSample(
            scrollingDeltaX: 5,
            scrollingDeltaY: 5,
            hasPreciseScrollingDeltas: true,
            phase: .began
        )
        let vOut1 = engine.process(beginVertical, currentValue: 0, config: config)
        XCTAssertFalse(vOut1.shouldConsumeEvent)
        XCTAssertFalse(vOut1.beganEditing)
        XCTAssertNil(vOut1.newValue)

        // Even if horizontal jitter exceeds vertical mid-gesture, locked vertical scroll still passes through.
        let midJitter = TrackpadScrollSample(
            scrollingDeltaX: 18,
            scrollingDeltaY: 2,
            hasPreciseScrollingDeltas: true,
            phase: .changed
        )
        let vOut2 = engine.process(midJitter, currentValue: 0, config: config)
        XCTAssertFalse(vOut2.shouldConsumeEvent)
        XCTAssertNil(vOut2.newValue)
        XCTAssertFalse(engine.isEditing)

        let endVertical = TrackpadScrollSample(
            scrollingDeltaX: 0,
            scrollingDeltaY: 0,
            hasPreciseScrollingDeltas: true,
            phase: .ended
        )
        let vOut3 = engine.process(endVertical, currentValue: 0, config: config)
        XCTAssertFalse(vOut3.shouldConsumeEvent)
        XCTAssertFalse(vOut3.endedEditing)

        // 3. Horizontal-dominant swipe (13 > 10 * 1.2) locks scrubbing and consumes event.
        let beginHoriz = TrackpadScrollSample(
            scrollingDeltaX: 0,
            scrollingDeltaY: 0,
            hasPreciseScrollingDeltas: true,
            phase: .began
        )
        let hBegin = engine.process(beginHoriz, currentValue: 0, config: config)
        XCTAssertFalse(hBegin.shouldConsumeEvent)

        let swipeHoriz = TrackpadScrollSample(
            scrollingDeltaX: 13,
            scrollingDeltaY: 10,
            hasPreciseScrollingDeltas: true,
            phase: .changed
        )
        let hMove = engine.process(swipeHoriz, currentValue: 0, config: config)
        XCTAssertTrue(hMove.shouldConsumeEvent)
        XCTAssertTrue(hMove.beganEditing)
        XCTAssertFalse(hMove.endedEditing)
        XCTAssertGreaterThan(hMove.newValue ?? -99, 0)
        XCTAssertTrue(engine.isEditing)

        // Once locked horizontally, slight vertical wobble does not break scrubbing.
        let midWobble = TrackpadScrollSample(
            scrollingDeltaX: 5,
            scrollingDeltaY: 12,
            hasPreciseScrollingDeltas: true,
            phase: .changed
        )
        let hWobble = engine.process(midWobble, currentValue: hMove.newValue ?? 0, config: config)
        XCTAssertTrue(hWobble.shouldConsumeEvent)
        XCTAssertFalse(hWobble.beganEditing)
        XCTAssertGreaterThan(hWobble.newValue ?? -99, hMove.newValue ?? 0)
    }

    func testMomentumEventsAreFilteredAndNeverMutateValue() {
        var engine = TrackpadScrubEngine()
        let config = TrackpadScrubConfig(range: -100.0...100.0, step: 1.0)
        var current = 0.0

        let activeOut = engine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 30,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                phase: .began
            ),
            currentValue: current,
            config: config
        )
        XCTAssertTrue(activeOut.beganEditing)
        current = tryUnwrapDouble(activeOut.newValue)
        XCTAssertEqual(current, 20.0, accuracy: 0.01)

        let endedOut = engine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 0,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                phase: .ended
            ),
            currentValue: current,
            config: config
        )
        XCTAssertTrue(endedOut.endedEditing)
        XCTAssertNil(endedOut.newValue)
        XCTAssertFalse(engine.isEditing)

        // Trailing momentum events after finger lift must NEVER move value.
        for momPhase: TrackpadScrollPhase in [.began, .changed, .changed, .ended] {
            let momOut = engine.process(
                TrackpadScrollSample(
                    scrollingDeltaX: 40,
                    scrollingDeltaY: 0,
                    hasPreciseScrollingDeltas: true,
                    momentumPhase: momPhase
                ),
                currentValue: current,
                config: config
            )
            XCTAssertNil(momOut.newValue)
            XCTAssertFalse(momOut.beganEditing)
            XCTAssertFalse(momOut.endedEditing)
        }
        XCTAssertEqual(current, 20.0, accuracy: 1e-6)

        // Pure vertical scroll momentum passes through untouched.
        let vMom = engine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 0,
                scrollingDeltaY: 25,
                hasPreciseScrollingDeltas: true,
                momentumPhase: .changed
            ),
            currentValue: current,
            config: config
        )
        XCTAssertFalse(vMom.shouldConsumeEvent)
        XCTAssertNil(vMom.newValue)

        // Unexpected momentum mid-scrub immediately ends editing without mutating value.
        _ = engine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 15,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                phase: .began
            ),
            currentValue: current,
            config: config
        )
        XCTAssertTrue(engine.isEditing)
        let interruptMom = engine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 30,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                momentumPhase: .began
            ),
            currentValue: current,
            config: config
        )
        XCTAssertTrue(interruptMom.endedEditing)
        XCTAssertNil(interruptMom.newValue)
        XCTAssertFalse(engine.isEditing)
    }

    func testNaturalAndClassicScrollingDirectionConsistency() {
        let config = TrackpadScrubConfig(range: -50.0...50.0, step: 0.5)

        // Natural scrolling ON: physical finger swipe right produces scrollingDeltaX > 0.
        var naturalEngine = TrackpadScrubEngine()
        let natRight = naturalEngine.process(
            TrackpadScrollSample(
                scrollingDeltaX: 30,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                isDirectionInvertedFromDevice: true,
                phase: .began
            ),
            currentValue: 0,
            config: config
        )
        XCTAssertGreaterThan(natRight.newValue ?? 0, 0)

        let natLeft = naturalEngine.process(
            TrackpadScrollSample(
                scrollingDeltaX: -60,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                isDirectionInvertedFromDevice: true,
                phase: .changed
            ),
            currentValue: natRight.newValue ?? 0,
            config: config
        )
        XCTAssertLessThan(natLeft.newValue ?? 0, 0)

        // Classic scrolling (Natural OFF): physical finger swipe right produces scrollingDeltaX < 0,
        // so value must still increase identically.
        var classicEngine = TrackpadScrubEngine()
        let clsRight = classicEngine.process(
            TrackpadScrollSample(
                scrollingDeltaX: -30,
                scrollingDeltaY: 0,
                hasPreciseScrollingDeltas: true,
                isDirectionInvertedFromDevice: false,
                phase: .began
            ),
            currentValue: 0,
            config: config
        )
        XCTAssertEqual(clsRight.newValue ?? 0, natRight.newValue ?? -1, accuracy: 1e-6)
    }

    func testAdaptiveRangeSensitivityOptionFineModeAndLogarithmicScale() {
        // 300pt sweep = 100% span for both Exposure (-5...5) and Contrast (-100...100).
        var expEngine = TrackpadScrubEngine()
        let expConfig = TrackpadScrubConfig(range: -5.0...5.0, step: 0.01, fullRangePoints: 300.0)
        let expHalf = expEngine.process(
            TrackpadScrollSample(scrollingDeltaX: 150, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began),
            currentValue: 0.0,
            config: expConfig
        )
        XCTAssertEqual(expHalf.newValue ?? 0, 5.0, accuracy: 0.01)

        var conEngine = TrackpadScrubEngine()
        let conConfig = TrackpadScrubConfig(range: -100.0...100.0, step: 1.0, fullRangePoints: 300.0)
        let conQuarter = conEngine.process(
            TrackpadScrollSample(scrollingDeltaX: 75, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began),
            currentValue: 0.0,
            config: conConfig
        )
        // 75 / 300 = 0.25 of 200 span = +50
        XCTAssertEqual(conQuarter.newValue ?? 0, 50.0, accuracy: 0.01)

        // Option (⌥) 0.2x fine sensitivity with sub-step accumulation (Contrast step = 1, each 1pt tick = +0.133).
        var fineEngine = TrackpadScrubEngine()
        var currentCon = 0.0
        for i in 0..<15 {
            let phase: TrackpadScrollPhase = (i == 0) ? .began : .changed
            let out = fineEngine.process(
                TrackpadScrollSample(
                    scrollingDeltaX: 1.0,
                    scrollingDeltaY: 0,
                    hasPreciseScrollingDeltas: true,
                    phase: phase,
                    isOptionPressed: true
                ),
                currentValue: currentCon,
                config: conConfig
            )
            if let v = out.newValue {
                currentCon = v
            }
        }
        // 15pt * 0.2 = 3pt equivalent -> (3 / 300) * 200 = +2.0 Contrast.
        XCTAssertEqual(currentCon, 2.0, accuracy: 0.01)

        // Logarithmic scale (Temp 2000...50000): uniform fractional sweeps stay smooth.
        var tempEngine = TrackpadScrubEngine()
        let tempConfig = TrackpadScrubConfig(
            range: 2000.0...50000.0,
            step: 10.0,
            scale: .logarithmic,
            fullRangePoints: 300.0
        )
        let tempMid = tempEngine.process(
            TrackpadScrollSample(scrollingDeltaX: 150, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began),
            currentValue: 2000.0,
            config: tempConfig
        )
        // Geometric mean of 2000 and 50000 is 10000.
        XCTAssertEqual(tempMid.newValue ?? 0, 10000.0, accuracy: 15.0)
    }

    func testClampingAndEditingLifecycleBoundaries() {
        var engine = TrackpadScrubEngine()
        let config = TrackpadScrubConfig(range: -5.0...5.0, step: 0.01, fullRangePoints: 300.0)

        let tick1 = engine.process(
            TrackpadScrollSample(scrollingDeltaX: 5000, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began),
            currentValue: 2.0,
            config: config
        )
        XCTAssertTrue(tick1.beganEditing)
        XCTAssertFalse(tick1.endedEditing)
        XCTAssertEqual(tick1.newValue ?? -99, 5.0, accuracy: 1e-6)

        let tick2 = engine.process(
            TrackpadScrollSample(scrollingDeltaX: -9000, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .changed),
            currentValue: 5.0,
            config: config
        )
        XCTAssertFalse(tick2.beganEditing, "Subsequent ticks must never emit duplicate beganEditing")
        XCTAssertFalse(tick2.endedEditing)
        XCTAssertEqual(tick2.newValue ?? 99, -5.0, accuracy: 1e-6)

        let cancelOut = engine.process(
            TrackpadScrollSample(scrollingDeltaX: 0, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .cancelled),
            currentValue: -5.0,
            config: config
        )
        XCTAssertTrue(cancelOut.endedEditing)
        XCTAssertFalse(engine.isEditing)
        XCTAssertFalse(engine.endEditingIfNeeded(), "Must not double-fire endedEditing after cancelled")

        // Watchdog / disappear fallback must emit endedEditing once when active.
        _ = engine.process(
            TrackpadScrollSample(scrollingDeltaX: 20, scrollingDeltaY: 0, hasPreciseScrollingDeltas: true, phase: .began),
            currentValue: 0.0,
            config: config
        )
        XCTAssertTrue(engine.endEditingIfNeeded())
        XCTAssertFalse(engine.endEditingIfNeeded())
    }

    private func tryUnwrapDouble(_ value: Double?, file: StaticString = #filePath, line: UInt = #line) -> Double {
        guard let value else {
            XCTFail("Expected non-nil Double", file: file, line: line)
            return 0
        }
        return value
    }
}
