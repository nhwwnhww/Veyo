import CoreGraphics
import CoreImage
import ImageIO
import Metal
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class P2WideGamutTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P2WideGamutTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeExtendedLinearP3CIImage(pixels: [(Float, Float, Float, Float)]) throws -> CIImage {
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var halfData = Data(count: pixels.count * 8)
        halfData.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt16.self) else { return }
            for (i, px) in pixels.enumerated() {
                let base = i * 4
                ptr[base] = Float16(px.0).bitPattern
                ptr[base + 1] = Float16(px.1).bitPattern
                ptr[base + 2] = Float16(px.2).bitPattern
                ptr[base + 3] = Float16(px.3).bitPattern
            }
        }
        return CIImage(
            bitmapData: halfData,
            bytesPerRow: pixels.count * 8,
            size: CGSize(width: pixels.count, height: 1),
            format: .RGBAh,
            colorSpace: extLinearP3
        )
    }

    private func readExtendedLinearP3Pixels(
        _ image: CIImage,
        count: Int
    ) throws -> [(r: Float, g: Float, b: Float, a: Float)] {
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var halfOut = [UInt16](repeating: 0, count: count * 4)
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &halfOut,
            rowBytes: count * 8,
            bounds: CGRect(x: 0, y: 0, width: count, height: 1),
            format: .RGBAh,
            colorSpace: extLinearP3
        )
        return (0..<count).map { i in
            let base = i * 4
            return (
                Float(Float16(bitPattern: halfOut[base])),
                Float(Float16(bitPattern: halfOut[base + 1])),
                Float(Float16(bitPattern: halfOut[base + 2])),
                Float(Float16(bitPattern: halfOut[base + 3]))
            )
        }
    }

    private func write16BitDisplayP3PNG(
        to url: URL,
        pixels: [(UInt16, UInt16, UInt16)]
    ) throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let w = pixels.count
        var rawBytes = [UInt16](repeating: 0xFFFF, count: w * 4)
        for (i, px) in pixels.enumerated() {
            rawBytes[i * 4] = px.0
            rawBytes[i * 4 + 1] = px.1
            rawBytes[i * 4 + 2] = px.2
            rawBytes[i * 4 + 3] = 0xFFFF
        }
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &rawBytes,
            width: w,
            height: 1,
            bitsPerComponent: 16,
            bytesPerRow: w * 8,
            space: p3,
            bitmapInfo: bitmapInfo
        ))
        let cg = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ))
        CGImageDestinationAddImage(dest, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    // MARK: - 1. Wide-Gamut Display P3 Preservation Through Tone Curve + HSL

    func testWideGamutDisplayP3PreservedThroughToneCurveAndHSL() throws {
        // Pure saturated Display P3 red & green (both sit outside the sRGB gamut triangle;
        // sRGB clamping would raise red.g to >= 0.03 and green.r to >= 0.14).
        let inputCI = try makeExtendedLinearP3CIImage(pixels: [
            (0.85, 0.00, 0.00, 1.0), // Pure Display P3 red
            (0.00, 0.85, 0.00, 1.0), // Pure Display P3 green
            (0.00, 0.00, 0.85, 1.0), // Pure Display P3 blue
        ])

        var settings = EditSettings.default
        settings.contrast = 20
        settings.whites = 10
        settings.blacks = -5
        settings.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.0),
            CurvePoint(x: 0.25, y: 0.22),
            CurvePoint(x: 0.75, y: 0.78),
            CurvePoint(x: 1.0, y: 1.0),
        ])
        let lutData = try XCTUnwrap(ToneCurveLUT.buildCombined1DLUTData(settings: settings))
        let toned = WideGamutToneProcessor.apply(to: inputCI, lutData: lutData)

        // Mild HSL adjustment on aqua band (must not clamp untouched red/green/blue primaries back to sRGB)
        var hsl = HSLAdjustments()
        hsl[.aqua] = HSLAdjustment(hue: 8, saturation: 12, luminance: 4)
        let graded = AnalyticHSLProcessor.apply(to: toned, hsl: hsl)

        let out = try readExtendedLinearP3Pixels(graded, count: 3)
        for px in out {
            XCTAssertTrue(px.r.isFinite && px.g.isFinite && px.b.isFinite && px.a.isFinite)
        }

        // Red remains strictly outside sRGB: G & B remain near zero while R stays strong
        XCTAssertGreaterThan(out[0].r, 0.75)
        XCTAssertLessThan(abs(out[0].g), 0.002, "Display P3 pure red must not be clamped to sRGB (G leaked to \(out[0].g))")
        XCTAssertLessThan(abs(out[0].b), 0.002)

        // Green remains strictly outside sRGB: R & B remain near zero while G stays strong
        XCTAssertGreaterThan(out[1].g, 0.75)
        XCTAssertLessThan(abs(out[1].r), 0.002, "Display P3 pure green must not be clamped to sRGB (R leaked to \(out[1].r))")
        XCTAssertLessThan(abs(out[1].b), 0.002)

        // Mild green HSL hue/sat nudge preserves wide-gamut separation without collapsing into sRGB
        var mildGreenHSL = HSLAdjustments()
        mildGreenHSL[.green] = HSLAdjustment(hue: 0, saturation: -10, luminance: 5)
        let nudged = AnalyticHSLProcessor.apply(to: toned, hsl: mildGreenHSL)
        let nudgedOut = try readExtendedLinearP3Pixels(nudged, count: 3)
        XCTAssertGreaterThan(nudgedOut[1].g, 0.70)
        XCTAssertLessThan(nudgedOut[1].r, 0.08, "Mild HSL adjustment on P3 green must stay outside sRGB boundary")

        // End-to-end 16-bit Display P3 PNG through full EditPipeline
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("p3_wide.png")
        try write16BitDisplayP3PNG(to: url, pixels: [
            (65535, 0, 0),
            (0, 65535, 0),
            (0, 0, 65535),
        ])
        let source = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: source)
        settings.hsl = hsl
        let rendered = try pipeline.renderForDisplay(settings, quality: .full)
        let pipeOut = try readExtendedLinearP3Pixels(rendered, count: 3)
        XCTAssertGreaterThan(pipeOut[0].r, 0.85)
        XCTAssertLessThan(pipeOut[0].g, 0.02, "End-to-end EditPipeline must preserve Display P3 red without sRGB clamping")
        XCTAssertGreaterThan(pipeOut[1].g, 0.85)
        XCTAssertLessThan(pipeOut[1].r, 0.02, "End-to-end EditPipeline must preserve Display P3 green without sRGB clamping")
    }

    // MARK: - 2. Extended Highlight Headroom (> 1.0) Preservation & Recovery

    func testExtendedHighlightHeadroomPreservedAcrossFilmicToneHSLAndRecovery() throws {
        // Test linear inputs spanning neutral [0, 0.5, 1.0, 1.5, 2.2], out-of-P3 negative channel,
        // and two distinct HDR warm highlight intensities (> 1.0) to verify tonal separation.
        let inputCI = try makeExtendedLinearP3CIImage(pixels: [
            (0.0, 0.0, 0.0, 1.0),
            (0.5, 0.5, 0.5, 1.0),
            (1.0, 1.0, 1.0, 1.0),
            (1.5, 1.5, 1.5, 1.0),
            (2.2, 2.2, 2.2, 1.0),
            (-0.08, 0.6, 0.2, 1.0),
            (1.8, 1.2, 0.6, 1.0),
            (2.7, 1.8, 0.9, 1.0),
        ])

        // 1. Canon Standard Filmic Curve must keep 0.0 -> 0.0, 1.0 -> 1.0, preserve > 1.0 headroom & ordering
        let filmic = RawImageSource.applyCanonStandardFilmicCurve(inputCI)
        let filmicPx = try readExtendedLinearP3Pixels(filmic, count: 8)
        for px in filmicPx {
            XCTAssertTrue(px.r.isFinite && px.g.isFinite && px.b.isFinite && px.a.isFinite)
        }
        XCTAssertEqual(filmicPx[0].r, 0.0, accuracy: 1e-3)
        XCTAssertEqual(filmicPx[1].r, 0.562, accuracy: 0.015, "Midtone 0.5 should retain natural filmic lift (~0.562)")
        XCTAssertEqual(filmicPx[2].r, 1.0, accuracy: 2e-3)
        XCTAssertGreaterThan(filmicPx[3].r, 1.15, "CanonFilmic must NOT clip 1.5 down to 1.0")
        XCTAssertGreaterThan(filmicPx[4].r, filmicPx[3].r + 0.15, "CanonFilmic must preserve separation between 1.5 and 2.2")
        XCTAssertLessThan(filmicPx[5].r, 0.0, "Negative out-of-P3 channel must remain negative & finite")

        // 2. WideGamutToneProcessor (Contrast + Whites) + AnalyticHSLProcessor (warm orange nudge)
        var settings = EditSettings.default
        settings.contrast = 25
        settings.whites = 15
        let toneLUT = try XCTUnwrap(ToneCurveLUT.buildCombined1DLUTData(settings: settings))
        let toned = WideGamutToneProcessor.apply(to: filmic, lutData: toneLUT)

        var hsl = HSLAdjustments()
        hsl[.orange] = HSLAdjustment(hue: 5, saturation: 15, luminance: -10)
        let graded = AnalyticHSLProcessor.apply(to: toned, hsl: hsl)
        let gradedPx = try readExtendedLinearP3Pixels(graded, count: 8)
        for px in gradedPx {
            XCTAssertTrue(px.r.isFinite && px.g.isFinite && px.b.isFinite && px.a.isFinite)
        }
        XCTAssertGreaterThan(gradedPx[3].r, 1.05, "Tone + HSL must not clip > 1.0 headroom")
        XCTAssertGreaterThan(gradedPx[4].r, gradedPx[3].r + 0.10, "Tone + HSL must preserve separation above 1.0")
        XCTAssertGreaterThan(
            gradedPx[7].r,
            gradedPx[6].r + 0.20,
            "AnalyticHSL must scale HDR highlights proportionally without hard clipping"
        )

        // 3. Highlight Recovery & Negative Exposure recover > 1.0 pixels downward into display range without hard clipping
        var recSettings = EditSettings.default
        recSettings.highlights = -100
        let recLUT = try XCTUnwrap(ToneCurveLUT.buildCombined1DLUTData(settings: recSettings))
        let recoveredOnly = WideGamutToneProcessor.apply(
            to: filmic,
            lutData: recLUT,
            highlightRecovery: 1.0
        )
        let recoveredPx = try readExtendedLinearP3Pixels(recoveredOnly, count: 8)
        XCTAssertGreaterThan(recoveredPx[4].r, recoveredPx[3].r, "Highlight recovery must keep 2.2 > 1.5 ordering")
        XCTAssertLessThan(recoveredPx[3].r, filmicPx[3].r, "Highlights -100 must compress 1.5 downward, not blow it upward")

        let negExp = recoveredOnly.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.0])
        let negExpPx = try readExtendedLinearP3Pixels(negExp, count: 8)
        XCTAssertLessThan(negExpPx[3].r, 1.0)
        XCTAssertGreaterThan(negExpPx[3].r, 0.35)
        XCTAssertGreaterThan(negExpPx[4].r, negExpPx[3].r + 0.05)
    }

    // MARK: - 3. ClippingOverlayRenderer & HistogramCalculator Display P3 Alignment

    func testClippingOverlayAndHistogramAlignToDisplayP3() throws {
        let srgbCS = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let p3CS = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))

        // sRGB pure red (1, 0, 0) lies strictly inside Display P3 (P3 R ~ 0.917 < 1.0)
        // so it must NOT trigger P3 clipping or saturate bin 255 in Display P3 histogram.
        let srgbRedCI = CIImage(
            color: CIColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0, colorSpace: srgbCS)!
        ).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let srgbHist = HistogramCalculator.compute(srgbRedCI)
        XCTAssertEqual(srgbHist.red[255], 0.0, accuracy: 1e-4, "sRGB red must not hit Display P3 bin 255")
        XCTAssertFalse(srgbHist.highlightsClipped)

        // Display P3 pure red (1, 0, 0) saturates Display P3 Red bin 255
        let p3RedCI = CIImage(
            color: CIColor(red: 1.0, green: 0.0, blue: 0.0, alpha: 1.0, colorSpace: p3CS)!
        ).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let p3Hist = HistogramCalculator.compute(p3RedCI)
        XCTAssertEqual(p3Hist.red[255], 1.0, accuracy: 1e-4)

        // ClippingOverlayRenderer aligned to Display P3:
        // Strip: x=0 P3 0.90 white (unclipped), x=1 sRGB pure red (inside P3 -> NOT highlight clipped),
        //        x=2 extended linear 1.5 (clipped -> red warning), x=3 Display P3 black (clipped -> blue warning)
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var srgbRedRGBA = [UInt16](repeating: 0, count: 4)
        RenderContext.shared.ciContext.render(
            srgbRedCI,
            toBitmap: &srgbRedRGBA,
            rowBytes: 8,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBAh,
            colorSpace: extLinearP3
        )
        let srgbR = Float(Float16(bitPattern: srgbRedRGBA[0]))
        let srgbG = Float(Float16(bitPattern: srgbRedRGBA[1]))
        let srgbB = Float(Float16(bitPattern: srgbRedRGBA[2]))

        let testStrip = try makeExtendedLinearP3CIImage(pixels: [
            (0.75, 0.75, 0.75, 1.0),
            (srgbR, srgbG, srgbB, 1.0),
            (1.50, 1.50, 1.50, 1.0),
            (0.00, 0.00, 0.00, 1.0),
        ])
        let overlaid = ClippingOverlayRenderer.apply(
            to: testStrip,
            showHighlights: true,
            showShadows: true,
            displayColorSpace: p3CS
        )

        var outRGBA = [UInt8](repeating: 0, count: 4 * 4)
        RenderContext.shared.displayCIContext.render(
            overlaid,
            toBitmap: &outRGBA,
            rowBytes: 4 * 4,
            bounds: CGRect(x: 0, y: 0, width: 4, height: 1),
            format: .RGBA8,
            colorSpace: p3CS
        )

        // x=0: unclipped light gray stays neutral
        XCTAssertLessThanOrEqual(abs(Int(outRGBA[0]) - Int(outRGBA[1])), 3)
        // x=1: sRGB red stays green ~ 51 (0.20 * 255) instead of highlight-clipped red (g ~ 31) and b > 20
        XCTAssertGreaterThan(Int(outRGBA[4 + 1]), 42, "sRGB red must not trigger Display P3 highlight clipping")
        // x=2: 1.5 extended white triggers red highlight clipping warning
        XCTAssertGreaterThan(Int(outRGBA[8]) - Int(outRGBA[8 + 2]), 100)
        // x=3: pure black triggers blue shadow clipping warning
        XCTAssertGreaterThan(Int(outRGBA[12 + 2]) - Int(outRGBA[12]), 120)
    }
}
