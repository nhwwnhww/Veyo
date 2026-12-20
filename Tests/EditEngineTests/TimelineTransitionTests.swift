import EditEngine
import Foundation
import XCTest

final class TimelineTransitionTests: XCTestCase {
    func testOverlapRecomputeOffsetsReducesTotalDuration() {
        let srcID = UUID()
        let transition = TimelineTransition(
            effectID: "blur_left",
            name: "向左模糊",
            durationSeconds: 0.50,
            easing: .easeInOut,
            parameters: ["intensity": 0.7]
        )
        let c1 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 4.0, outgoingTransition: transition)
        let c2 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 4.0)
        let c3 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 4.0, outgoingTransition: transition)

        var seq = VideoTimelineSequence()
        seq.v1Clips = [c1, c2, c3]

        XCTAssertEqual(seq.v1Clips[0].timelineStartSeconds, 0.0, accuracy: 0.0001)
        XCTAssertEqual(seq.v1Clips[1].timelineStartSeconds, 3.5, accuracy: 0.0001)
        XCTAssertEqual(seq.v1Clips[2].timelineStartSeconds, 7.5, accuracy: 0.0001)
        XCTAssertEqual(seq.totalDurationSeconds, 11.5, accuracy: 0.0001)

        // Last clip must never keep an outgoing transition
        XCTAssertNil(seq.v1Clips[2].outgoingTransition)
    }

    func testMaxOverlapSafetyClampingPreventsAdjacentOverlap() {
        let srcID = UUID()
        let longTrans = TimelineTransition(effectID: "cross_dissolve", name: "叠化", durationSeconds: 2.00)
        let c1 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 1.0, outgoingTransition: longTrans)
        let c2 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 2.0, outgoingTransition: longTrans)
        let c3 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 1.0)

        var seq = VideoTimelineSequence()
        seq.v1Clips = [c1, c2, c3]

        // 0.45 * min(1.0, 2.0) = 0.45
        XCTAssertEqual(seq.effectiveTransitionDuration(afterClipAt: 0), 0.45, accuracy: 0.0001)
        // 0.45 * min(2.0, 1.0) = 0.45
        XCTAssertEqual(seq.effectiveTransitionDuration(afterClipAt: 1), 0.45, accuracy: 0.0001)

        let win0 = seq.transitionWindow(afterClipAt: 0)
        let win1 = seq.transitionWindow(afterClipAt: 1)
        XCTAssertNotNil(win0)
        XCTAssertNotNil(win1)
        if let win0, let win1 {
            XCTAssertLessThanOrEqual(win0.end, win1.start)
        }
    }

    func testActiveTransitionQueryAndRawProgress() {
        let srcID = UUID()
        let trans = TimelineTransition(effectID: "zoom_out", name: "推远", durationSeconds: 0.60)
        let c1 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 3.0, outgoingTransition: trans)
        let c2 = TimelineClip(sourceVideoID: srcID, trimStartSeconds: 0, trimEndSeconds: 3.0)

        var seq = VideoTimelineSequence()
        seq.v1Clips = [c1, c2]

        XCTAssertNil(seq.activeTransition(at: 1.0))
        XCTAssertNil(seq.activeTransition(at: 3.5))

        let mid = seq.activeTransition(at: 2.7)
        XCTAssertNotNil(mid)
        XCTAssertEqual(mid?.transition.effectID, "zoom_out")
        XCTAssertEqual(mid?.rawProgress ?? -1, 0.5, accuracy: 0.001)
    }

    func testBackwardCompatibilityDecodingLegacyTimelineClip() throws {
        let sourceID = UUID()
        let clipID = UUID()
        let legacyJSON = """
        {
          "id": "\(clipID.uuidString)",
          "sourceVideoID": "\(sourceID.uuidString)",
          "timelineStartSeconds": 0.0,
          "trimStartSeconds": 1.0,
          "trimEndSeconds": 5.0,
          "hasAudio": true,
          "isAudioMuted": false
        }
        """
        let data = Data(legacyJSON.utf8)
        let decoded = try JSONDecoder().decode(TimelineClip.self, from: data)
        XCTAssertEqual(decoded.id, clipID)
        XCTAssertEqual(decoded.sourceVideoID, sourceID)
        XCTAssertEqual(decoded.durationSeconds, 4.0, accuracy: 0.0001)
        XCTAssertNil(decoded.outgoingTransition)
    }
}
