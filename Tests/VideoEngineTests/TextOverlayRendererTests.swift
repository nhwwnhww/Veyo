import CoreGraphics
import CoreImage
import EditEngine
import Foundation
import XCTest
@testable import VideoEngine

final class TextOverlayRendererTests: XCTestCase {
    private let ciContext = CIContext()

    private func alphaStats(of image: CIImage, size: CGSize) -> (topSum: Double, bottomSum: Double) {
        let width = Int(size.width)
        let height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        ciContext.render(
            image,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(origin: .zero, size: size),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        // CIContext renders into bitmap with row 0 at top of the image.
        var topSum = 0.0
        var bottomSum = 0.0
        let midY = height / 2
        for y in 0..<height {
            let rowOffset = y * width * 4
            var rowAlpha = 0.0
            for x in 0..<width {
                rowAlpha += Double(pixels[rowOffset + x * 4 + 3])
            }
            if y < midY {
                topSum += rowAlpha
            } else {
                bottomSum += rowAlpha
            }
        }
        return (topSum, bottomSum)
    }

    func testReturnsNilWhenHiddenEmptyOrOutOfRange() {
        let renderer = TextOverlayRenderer()
        let size = CGSize(width: 640, height: 360)

        XCTAssertNil(renderer.renderOverlay(clips: [], at: 0.5, renderSize: size))

        let clip = TextOverlayClip(text: "Hello", timelineStartSeconds: 1.0, durationSeconds: 2.0)
        XCTAssertNil(renderer.renderOverlay(clips: [clip], at: 0.5, renderSize: size))
        XCTAssertNil(renderer.renderOverlay(clips: [clip], at: 3.0, renderSize: size))
        XCTAssertNil(renderer.renderOverlay(clips: [clip], at: 1.5, renderSize: size, isTrackVisible: false))
    }

    func testRendersExactSizeAndCompositePreservesBaseExtent() {
        let renderer = TextOverlayRenderer()
        let size = CGSize(width: 640, height: 360)
        let bilingualPreset = TextStylePreset.preset(id: "bilingual_subtitle")!
        let clip = bilingualPreset.makeClip(at: 0.0, durationSeconds: 4.0)

        let overlay = renderer.renderOverlay(clips: [clip], at: 1.5, renderSize: size)
        XCTAssertNotNil(overlay)
        XCTAssertEqual(overlay?.extent.size.width ?? 0, size.width, accuracy: 0.5)
        XCTAssertEqual(overlay?.extent.size.height ?? 0, size.height, accuracy: 0.5)

        let baseRect = CGRect(x: 10, y: 20, width: size.width, height: size.height)
        let base = CIImage(color: .black).cropped(to: baseRect)
        let composited = renderer.composite(over: base, clips: [clip], at: 1.5)
        XCTAssertEqual(composited.extent, baseRect)

        // Reuse cached sprite across another frame
        let secondFrame = renderer.renderOverlay(clips: [clip], at: 2.0, renderSize: size)
        XCTAssertNotNil(secondFrame)
    }

    func testYAxisFlipPlacesTopAndBottomTextCorrectly() {
        let renderer = TextOverlayRenderer()
        let size = CGSize(width: 320, height: 180)
        let style = TextOverlayStyle(
            fontSizeRatio: 0.10,
            strokeColorHex: "#000000",
            strokeWidth: 2.0,
            backgroundColorHex: "#FFFFFF",
            backgroundOpacity: 1.0,
            backgroundPadding: 8,
            fadeInSeconds: 0,
            fadeOutSeconds: 0
        )

        let topClip = TextOverlayClip(
            text: "TOP",
            timelineStartSeconds: 0,
            durationSeconds: 3,
            normalizedX: 0.5,
            normalizedY: 0.2,
            style: style
        )
        let bottomClip = TextOverlayClip(
            text: "BOT",
            timelineStartSeconds: 0,
            durationSeconds: 3,
            normalizedX: 0.5,
            normalizedY: 0.85,
            style: style
        )

        guard let topOverlay = renderer.renderOverlay(clips: [topClip], at: 1.0, renderSize: size),
              let bottomOverlay = renderer.renderOverlay(clips: [bottomClip], at: 1.0, renderSize: size) else {
            XCTFail("Expected non-nil overlays")
            return
        }

        let topStats = alphaStats(of: topOverlay, size: size)
        let bottomStats = alphaStats(of: bottomOverlay, size: size)

        XCTAssertGreaterThan(topStats.topSum, topStats.bottomSum * 5.0, "topOverlay top=\(topStats.topSum) bottom=\(topStats.bottomSum)")
        XCTAssertGreaterThan(bottomStats.bottomSum, bottomStats.topSum * 5.0, "bottomOverlay top=\(bottomStats.topSum) bottom=\(bottomStats.bottomSum)")
        XCTAssertGreaterThan(topStats.topSum, 100.0)
        XCTAssertGreaterThan(bottomStats.bottomSum, 100.0)
    }
}
