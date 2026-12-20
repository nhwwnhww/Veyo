import Foundation
import XCTest
@testable import EditEngine

final class TextOverlayTests: XCTestCase {
    func testStyleAndClipCodableRoundTrip() throws {
        var style = TextOverlayStyle(
            presetID: "custom",
            fontName: "SongtiSC-Bold",
            fontSizeRatio: 0.06,
            alignment: .leading,
            letterSpacing: 2.5,
            lineSpacing: 6.0,
            textColorHex: "#FFE066",
            strokeColorHex: "#000000",
            strokeWidth: 3.0,
            shadowEnabled: true,
            shadowOpacity: 0.75,
            shadowRadius: 8.0,
            backgroundColorHex: "#101214",
            backgroundOpacity: 0.6,
            backgroundCornerRadius: 12.0,
            backgroundPadding: 14.0,
            fadeInSeconds: 0.2,
            fadeOutSeconds: 0.3
        )
        let clip = TextOverlayClip(
            text: "光影之间",
            secondaryText: "Between Light and Shadow",
            timelineStartSeconds: 1.5,
            durationSeconds: 4.0,
            normalizedX: 0.35,
            normalizedY: 0.78,
            scale: 1.25,
            rotationDegrees: -12.5,
            opacity: 0.9,
            style: style
        )

        let data = try JSONEncoder().encode(clip)
        let decoded = try JSONDecoder().decode(TextOverlayClip.self, from: data)
        XCTAssertEqual(decoded, clip)

        // Ensure default style equality after round-trip
        style = .default
        let styleData = try JSONEncoder().encode(style)
        let decodedStyle = try JSONDecoder().decode(TextOverlayStyle.self, from: styleData)
        XCTAssertEqual(decodedStyle, .default)
    }

    func testPartialJSONDefaultsAndClamping() throws {
        let minimalJSON = Data("{\"text\":\"你好\"}".utf8)
        let decoded = try JSONDecoder().decode(TextOverlayClip.self, from: minimalJSON)
        XCTAssertEqual(decoded.text, "你好")
        XCTAssertNil(decoded.secondaryText)
        XCTAssertEqual(decoded.timelineStartSeconds, 0)
        XCTAssertEqual(decoded.durationSeconds, TextOverlayClip.defaultDurationSeconds)
        XCTAssertEqual(decoded.normalizedX, 0.5)
        XCTAssertEqual(decoded.normalizedY, 0.82)
        XCTAssertEqual(decoded.scale, 1.0)
        XCTAssertEqual(decoded.rotationDegrees, 0.0)
        XCTAssertEqual(decoded.opacity, 1.0)
        XCTAssertEqual(decoded.style, .default)

        let clamped = TextOverlayClip(
            text: "Clamp",
            timelineStartSeconds: -5.0,
            durationSeconds: 0.01,
            normalizedX: 2.0,
            normalizedY: -1.0,
            scale: 12.0,
            rotationDegrees: 240.0,
            opacity: 1.8
        )
        XCTAssertEqual(clamped.timelineStartSeconds, 0.0)
        XCTAssertEqual(clamped.durationSeconds, TextOverlayClip.minimumDurationSeconds)
        XCTAssertEqual(clamped.normalizedX, 1.0)
        XCTAssertEqual(clamped.normalizedY, 0.0)
        XCTAssertEqual(clamped.scale, TextOverlayClip.scaleRange.upperBound)
        XCTAssertEqual(clamped.rotationDegrees, TextOverlayClip.rotationRange.upperBound)
        XCTAssertEqual(clamped.opacity, 1.0)
    }

    func testHexColorParsingAndFormatting() {
        let short = TextOverlayStyle.parseHexColor("#F80")
        XCTAssertNotNil(short)
        XCTAssertEqual(short?.r ?? -1, 1.0, accuracy: 0.001)
        XCTAssertEqual(short?.g ?? -1, 0x88 / 255.0, accuracy: 0.001)
        XCTAssertEqual(short?.b ?? -1, 0.0, accuracy: 0.001)

        let full = TextOverlayStyle.parseHexColor("#0ABAB5")
        XCTAssertNotNil(full)
        XCTAssertEqual(TextOverlayStyle.hexString(r: full!.r, g: full!.g, b: full!.b), "#0ABAB5")

        let rgba = TextOverlayStyle.parseHexColor("FFFFFF80")
        XCTAssertEqual(rgba?.a ?? -1, 0x80 / 255.0, accuracy: 0.001)

        XCTAssertNil(TextOverlayStyle.parseHexColor("invalid"))
        XCTAssertNil(TextOverlayStyle.parseHexColor("#12345"))
    }

    func testIsActiveAndEffectiveOpacityBoundaries() {
        let style = TextOverlayStyle(fadeInSeconds: 0.5, fadeOutSeconds: 0.5)
        let clip = TextOverlayClip(
            text: "Fade Test",
            timelineStartSeconds: 2.0,
            durationSeconds: 3.0,
            opacity: 0.8,
            style: style
        )

        XCTAssertFalse(clip.isActive(at: 1.999))
        XCTAssertEqual(clip.effectiveOpacity(at: 1.999), 0.0, accuracy: 0.0001)

        XCTAssertTrue(clip.isActive(at: 2.0))
        XCTAssertEqual(clip.effectiveOpacity(at: 2.0), 0.0, accuracy: 0.0001)

        // Halfway through fade in (0.25 / 0.5 = 0.5) * 0.8 = 0.4
        XCTAssertEqual(clip.effectiveOpacity(at: 2.25), 0.4, accuracy: 0.001)
        // Middle steady region
        XCTAssertEqual(clip.effectiveOpacity(at: 3.5), 0.8, accuracy: 0.001)
        // Halfway through fade out
        XCTAssertEqual(clip.effectiveOpacity(at: 4.75), 0.4, accuracy: 0.001)

        // End boundary is exclusive
        XCTAssertFalse(clip.isActive(at: 5.0))
        XCTAssertEqual(clip.effectiveOpacity(at: 5.0), 0.0, accuracy: 0.0001)
        XCTAssertFalse(clip.isActive(at: .nan))

        // Zero fade yields full opacity at exact start
        let crisp = TextOverlayClip(
            text: "Crisp",
            timelineStartSeconds: 1.0,
            durationSeconds: 2.0,
            opacity: 0.9,
            style: TextOverlayStyle(fadeInSeconds: 0, fadeOutSeconds: 0)
        )
        XCTAssertEqual(crisp.effectiveOpacity(at: 1.0), 0.9, accuracy: 0.0001)
        XCTAssertEqual(crisp.effectiveOpacity(at: 2.99), 0.9, accuracy: 0.0001)

        // Overlapping fade-in + fade-out > duration scales proportionally
        let overlap = TextOverlayClip(
            text: "Overlap",
            timelineStartSeconds: 0.0,
            durationSeconds: 1.0,
            opacity: 1.0,
            style: TextOverlayStyle(fadeInSeconds: 1.0, fadeOutSeconds: 1.0)
        )
        XCTAssertEqual(overlap.effectiveOpacity(at: 0.5), 1.0, accuracy: 0.001)
        XCTAssertEqual(overlap.effectiveOpacity(at: 0.25), 0.5, accuracy: 0.001)
        XCTAssertEqual(overlap.effectiveOpacity(at: 0.75), 0.5, accuracy: 0.001)
    }

    func testBuiltInPresets() {
        let presets = TextStylePreset.builtInPresets
        XCTAssertGreaterThanOrEqual(presets.count, 6)
        let ids = Set(presets.map(\.id))
        XCTAssertEqual(ids.count, presets.count)

        let centerTitle = TextStylePreset.preset(id: "center_title")
        XCTAssertNotNil(centerTitle)
        XCTAssertEqual(centerTitle?.defaultNormalizedY, 0.5)

        let bilingual = TextStylePreset.preset(id: "bilingual_subtitle")
        XCTAssertNotNil(bilingual?.sampleSecondaryText)
    }

    func testTrackStateCRUDAndLockVisibility() {
        var track = TextOverlayTrackState()
        XCTAssertTrue(track.isEmpty)
        XCTAssertTrue(track.isVisible)
        XCTAssertFalse(track.isLocked)

        let late = TextOverlayClip(text: "Late", timelineStartSeconds: 5.0, durationSeconds: 2.0)
        let early = TextOverlayClip(text: "Early", timelineStartSeconds: 1.0, durationSeconds: 3.0)
        XCTAssertTrue(track.addClip(late))
        XCTAssertTrue(track.addClip(early))
        XCTAssertEqual(track.clips.map(\.text), ["Early", "Late"])
        XCTAssertEqual(track.totalDurationSeconds, 7.0, accuracy: 0.001)

        // Active lookup & visibility toggle
        XCTAssertEqual(track.activeClips(at: 2.0).map(\.text), ["Early"])
        track.toggleVisibility()
        XCTAssertFalse(track.isVisible)
        XCTAssertTrue(track.activeClips(at: 2.0).isEmpty)
        track.toggleVisibility()
        XCTAssertEqual(track.topActiveClip(at: 2.0)?.id, early.id)

        // Update clip and confirm re-sorting
        var moved = early
        moved.timelineStartSeconds = 10.0
        XCTAssertTrue(track.updateClip(moved))
        XCTAssertEqual(track.clips.map(\.text), ["Late", "Early"])

        // Lock prevents add/update/mutate/remove
        track.toggleLock()
        XCTAssertTrue(track.isLocked)
        XCTAssertFalse(track.addClip(TextOverlayClip(text: "Blocked", timelineStartSeconds: 0.0)))
        XCTAssertFalse(track.removeClip(id: late.id))
        XCTAssertFalse(track.mutateClip(id: late.id) { $0.text = "Mutated" })
        XCTAssertEqual(track.clip(id: late.id)?.text, "Late")

        // Unlock allows removal
        track.toggleLock()
        XCTAssertTrue(track.removeClip(id: late.id))
        XCTAssertEqual(track.clips.count, 1)
    }

    func testSequenceBackwardCompatibilityAndTransitionIndependence() throws {
        // Legacy sequence JSON without `textTrack` must decode cleanly with an empty text track.
        let legacyJSON = Data("{\"tracks\":[]}".utf8)
        let decodedLegacy = try JSONDecoder().decode(VideoTimelineSequence.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.textTrack.isEmpty)
        XCTAssertTrue(decodedLegacy.textTrack.isVisible)

        // Independent T1 clip must not alter V1 transition overlap offsets.
        let transition = TimelineTransition(
            effectID: "cross_dissolve",
            name: "叠化",
            durationSeconds: 0.5
        )
        let c1 = TimelineClip(sourceVideoID: UUID(), trimStartSeconds: 0, trimEndSeconds: 4.0, outgoingTransition: transition)
        let c2 = TimelineClip(sourceVideoID: UUID(), trimStartSeconds: 0, trimEndSeconds: 4.0)
        var seq = VideoTimelineSequence()
        seq.v1Clips = [c1, c2]
        let expectedStartC2 = seq.v1Clips[1].timelineStartSeconds
        XCTAssertEqual(expectedStartC2, 3.5, accuracy: 0.001)

        seq.textTrack.addClip(TextOverlayClip(text: "Title", timelineStartSeconds: 1.0, durationSeconds: 10.0))
        seq.recomputeOffsets()
        XCTAssertEqual(seq.v1Clips[1].timelineStartSeconds, expectedStartC2, accuracy: 0.001)
        XCTAssertEqual(seq.textTrack.clips[0].timelineStartSeconds, 1.0, accuracy: 0.001)
        XCTAssertEqual(seq.totalDurationSeconds, 11.0, accuracy: 0.001)
    }
}
