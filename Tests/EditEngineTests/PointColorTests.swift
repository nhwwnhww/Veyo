import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class PointColorTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PointColorTests-\(UUID().uuidString)", isDirectory: true)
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

    private func makePerceptualP3PixelCIImage(_ pixels: [(Double, Double, Double)]) throws -> CIImage {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        var linPixels: [(Float, Float, Float, Float)] = []
        for px in pixels {
            let ci = CIImage(color: CIColor(red: px.0, green: px.1, blue: px.2, alpha: 1.0, colorSpace: p3)!)
                .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
            var buf = [UInt16](repeating: 0, count: 4)
            RenderContext.shared.ciContext.render(
                ci,
                toBitmap: &buf,
                rowBytes: 8,
                bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                format: .RGBAh,
                colorSpace: extLinearP3
            )
            linPixels.append((
                Float(Float16(bitPattern: buf[0])),
                Float(Float16(bitPattern: buf[1])),
                Float(Float16(bitPattern: buf[2])),
                1.0
            ))
        }
        return try makeExtendedLinearP3CIImage(pixels: linPixels)
    }

    private func write16BitDisplayP3PNG(
        to url: URL,
        patches: [(UInt16, UInt16, UInt16)],
        patchSize: Int = 16
    ) throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let w = patches.count * patchSize
        let h = patchSize
        var rawBytes = [UInt16](repeating: 0xFFFF, count: w * h * 4)
        for y in 0..<h {
            for (pIdx, px) in patches.enumerated() {
                for xOff in 0..<patchSize {
                    let x = pIdx * patchSize + xOff
                    let base = (y * w + x) * 4
                    rawBytes[base] = px.0
                    rawBytes[base + 1] = px.1
                    rawBytes[base + 2] = px.2
                    rawBytes[base + 3] = 0xFFFF
                }
            }
        }
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &rawBytes,
            width: w,
            height: h,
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

    // MARK: - 1. Circular Hue Distance & 0°/360° Boundary Wrap

    func testCircularHueWrapAndDistanceAcrossZero() throws {
        XCTAssertEqual(PointColorMath.circularHueDistanceDegrees(355.0, 5.0), 10.0, accuracy: 1e-6)
        XCTAssertEqual(PointColorMath.circularHueDistanceDegrees(5.0, 355.0), 10.0, accuracy: 1e-6)
        XCTAssertEqual(PointColorMath.signedHueDeltaDegrees(from: 355.0, to: 5.0), 10.0, accuracy: 1e-6)
        XCTAssertEqual(PointColorMath.signedHueDeltaDegrees(from: 5.0, to: 355.0), -10.0, accuracy: 1e-6)

        // Swatch sampled near red/crimson at 355° should match 5° red seamlessly inside the core
        let crimsonRGB = PointColorMath.hslToRGB(h: 355.0, s: 0.78, l: 0.50)
        var swatch = PointColorSwatch(fromRGB: crimsonRGB.r, g: crimsonRGB.g, b: crimsonRGB.b)
        swatch.hueShift = 50.0 // +30° -> wraps 355° to 25°

        let crossBoundaryWeight = PointColorMath.evaluateWeight(
            pixelHSL: (h: 5.0, s: 0.78, l: 0.50),
            swatch: swatch
        )
        XCTAssertEqual(crossBoundaryWeight, 1.0, accuracy: 1e-4)

        let shifted = PointColorMath.applyShift(
            pixelHSL: (h: 355.0, s: 0.78, l: 0.50),
            swatch: swatch,
            weight: 1.0
        )
        XCTAssertEqual(shifted.h, 25.0, accuracy: 0.2)

        // Check GPU kernel respects 0°/360° wrap identically
        let warmRed = PointColorMath.hslToRGB(h: 5.0, s: 0.78, l: 0.50)
        let img = try makePerceptualP3PixelCIImage([(warmRed.r, warmRed.g, warmRed.b)])
        let processed = PointColorProcessor.apply(to: img, swatches: [swatch], applyShifts: true)
        let outPixels = try readExtendedLinearP3Pixels(processed, count: 1)
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var rgba = [UInt8](repeating: 0, count: 4)
        RenderContext.shared.ciContext.render(
            processed,
            toBitmap: &rgba,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: p3
        )
        let outHSL = PointColorMath.rgbToHSL(
            r: Double(rgba[0]) / 255.0,
            g: Double(rgba[1]) / 255.0,
            b: Double(rgba[2]) / 255.0
        )
        XCTAssertTrue(outPixels[0].r.isFinite && outPixels[0].g.isFinite && outPixels[0].b.isFinite)
        XCTAssertEqual(outHSL.h, 35.0, accuracy: 3.0)
    }

    // MARK: - 2. 3D Smooth Mask Falloff & Range Isolation

    func testSmoothMaskFalloffAndAxisRangeIsolation() throws {
        let purple = PointColorMath.hslToRGB(h: 280.0, s: 0.75, l: 0.50)
        var swatch = PointColorSwatch(fromRGB: purple.r, g: purple.g, b: purple.b)

        // Exact sample sits at weight 1.0
        XCTAssertEqual(PointColorMath.evaluateWeight(pixelHSL: (280.0, 0.75, 0.50), swatch: swatch), 1.0, accuracy: 1e-6)

        // Sweep hue away from 280° and verify smooth monotonic roll-off without jumps
        var prevW = 1.0
        for step in 1...60 {
            let h = 280.0 + Double(step)
            let w = PointColorMath.evaluateWeight(pixelHSL: (h, 0.75, 0.50), swatch: swatch)
            XCTAssertLessThanOrEqual(w, prevW + 1e-6)
            XCTAssertLessThan(prevW - w, 0.12, "Mask falloff should remain smooth without harsh banding jumps")
            prevW = w
        }
        XCTAssertEqual(prevW, 0.0, accuracy: 1e-6)

        // Narrowing master Range = 0 drops an off-center hue (305°) while Range = 100 captures it strongly
        let offHue = (h: 305.0, s: 0.75, l: 0.50)
        swatch.range = 0.0
        let narrowW = PointColorMath.evaluateWeight(pixelHSL: offHue, swatch: swatch)
        swatch.range = 100.0
        let wideW = PointColorMath.evaluateWeight(pixelHSL: offHue, swatch: swatch)
        XCTAssertEqual(narrowW, 0.0, accuracy: 1e-6)
        XCTAssertGreaterThan(wideW, 0.7)

        // Per-axis luminance isolation excludes darker shadow at same hue & saturation
        swatch.range = 50.0
        swatch.luminanceRange = PointColorAxisRange(
            lowerFeather: 0.42,
            lowerCore: 0.46,
            upperCore: 0.54,
            upperFeather: 0.58
        )
        let matchingLumW = PointColorMath.evaluateWeight(pixelHSL: (280.0, 0.75, 0.50), swatch: swatch)
        let darkShadowW = PointColorMath.evaluateWeight(pixelHSL: (280.0, 0.75, 0.25), swatch: swatch)
        XCTAssertEqual(matchingLumW, 1.0, accuracy: 1e-6)
        XCTAssertEqual(darkShadowW, 0.0, accuracy: 1e-6)
    }

    // MARK: - 3. Legacy HSL JSON Decode & Sync Compatibility

    func testLegacyHSLCompatibilityAndSyncOptions() throws {
        let legacyJSON = """
        {
          "version": 1,
          "hsl": {
            "green": { "hue": -24.0, "saturation": 18.0, "luminance": -6.0 }
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(EditSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.colorMixerEnabled)
        XCTAssertTrue(decoded.pointColorSwatches.isEmpty)
        XCTAssertEqual(decoded.hsl[.green].hue, -24.0, accuracy: 1e-6)
        XCTAssertEqual(decoded.hsl[.green].saturation, 18.0, accuracy: 1e-6)
        XCTAssertEqual(decoded.hsl[.green].luminance, -6.0, accuracy: 1e-6)

        // Built-in presets remain untouched
        for preset in PresetLibrary.builtIn {
            XCTAssertTrue(preset.settings.colorMixerEnabled)
            XCTAssertTrue(preset.settings.pointColorSwatches.isEmpty)
        }

        // Syncing Color Mixer copies colorMixerEnabled, hsl, and pointColorSwatches together
        var src = EditSettings.default
        src.colorMixerEnabled = true
        src.hsl[.blue] = HSLAdjustment(hue: 12, saturation: -15, luminance: 8)
        src.pointColorSwatches = [PointColorSwatch(fromRGB: 0.65, g: 0.22, b: 0.78)]
        src.pointColorSwatches[0].hueShift = 35

        let sync = EditSettingsSyncOptions(
            whiteBalance: false,
            basicTone: false,
            toneCurve: false,
            hsl: true,
            colorGrading: false,
            detail: false,
            opticsAndEffects: false
        )
        let synced = sync.applying(from: src, to: .default)
        XCTAssertEqual(synced.hsl, src.hsl)
        XCTAssertEqual(synced.pointColorSwatches, src.pointColorSwatches)
        XCTAssertEqual(synced.colorMixerEnabled, src.colorMixerEnabled)
    }

    // MARK: - 4. Eye Switch Bypass, HDR Headroom & Export Isolation of Visualize Range

    func testEyeSwitchBypassHDRAndVisualizeRangeExportIsolation() async throws {
        let dir = try makeTempDir()
        let imgURL = dir.appendingPathComponent("two_patch.png")
        let exportFolder = dir.appendingPathComponent("export", isDirectory: true)

        // Patch 0: Purple (target), Patch 1: Pure Green (distant / unaffected)
        try write16BitDisplayP3PNG(
            to: imgURL,
            patches: [
                (45000, 14000, 52000),
                (10000, 48000, 14000),
            ],
            patchSize: 24
        )

        let source = try RawImageSource(url: imgURL)
        let pipeline = EditPipeline(source: source)

        var swatch = PointColorSwatch(
            fromRGB: 45000.0 / 65535.0,
            g: 14000.0 / 65535.0,
            b: 52000.0 / 65535.0
        )
        swatch.hueShift = -70.0
        swatch.saturationShift = 25.0

        var settings = EditSettings.default
        settings.hsl[.green] = HSLAdjustment(hue: 25, saturation: -30, luminance: 10)
        settings.pointColorSwatches = [swatch]

        // 1) Color Mixer eye switch OFF bypasses BOTH HSL and Point Color completely
        var bypassedSettings = settings
        bypassedSettings.colorMixerEnabled = false
        let baseRendered = try pipeline.renderForDisplay(.default, quality: .full)
        let bypassedRendered = try pipeline.renderForDisplay(bypassedSettings, quality: .full)
        let baseP3 = RenderContext.shared.makeCGImage(baseRendered, colorSpace: RenderContext.shared.displayColorSpace)
        let bypassP3 = RenderContext.shared.makeCGImage(bypassedRendered, colorSpace: RenderContext.shared.displayColorSpace)
        let bCG = try XCTUnwrap(baseP3)
        let pCG = try XCTUnwrap(bypassP3)
        let bPx = try readPixelRGBA8(from: bCG, x: 12, y: 12)
        let pPx = try readPixelRGBA8(from: pCG, x: 12, y: 12)
        let bGreen = try readPixelRGBA8(from: bCG, x: 36, y: 12)
        let pGreen = try readPixelRGBA8(from: pCG, x: 36, y: 12)
        XCTAssertLessThanOrEqual(abs(Int(bPx.0) - Int(pPx.0)), 1)
        XCTAssertLessThanOrEqual(abs(Int(bGreen.1) - Int(pGreen.1)), 1)

        // 2) Visualize Range renders unaffected green patch neutral grayscale while purple stays colored
        var pointColorOnly = EditSettings.default
        pointColorOnly.pointColorSwatches = [swatch]
        let vizCI = try pipeline.renderForDisplay(
            pointColorOnly,
            quality: .full,
            overlays: CanvasOverlayOptions(visualizePointColorSwatch: swatch)
        )
        let vizCG = try XCTUnwrap(
            RenderContext.shared.makeCGImage(vizCI, colorSpace: RenderContext.shared.displayColorSpace)
        )
        let vizPurple = try readPixelRGBA8(from: vizCG, x: 12, y: 12)
        let vizGreen = try readPixelRGBA8(from: vizCG, x: 36, y: 12)
        XCTAssertGreaterThan(abs(Int(vizPurple.0) - Int(vizPurple.1)) + abs(Int(vizPurple.2) - Int(vizPurple.1)), 30,
                             "Selected swatch color should remain chromatic under Visualize Range")
        XCTAssertLessThanOrEqual(abs(Int(vizGreen.0) - Int(vizGreen.1)), 2,
                                 "Unaffected green patch should render grayscale under Visualize Range")
        XCTAssertLessThanOrEqual(abs(Int(vizGreen.1) - Int(vizGreen.2)), 2,
                                 "Unaffected green patch should render grayscale under Visualize Range")

        // 3) Exporter MUST ignore Visualize Range and match normal preview render
        let normalCI = try pipeline.renderForDisplay(pointColorOnly, quality: .full)
        let normalCG = try XCTUnwrap(
            RenderContext.shared.makeCGImage(normalCI, colorSpace: RenderContext.shared.displayColorSpace)
        )
        var exportOpts = ExportOptions()
        exportOpts.format = .png
        exportOpts.colorSpace = .displayP3
        let exportedURL = try await Exporter.export(
            source: source,
            pipeline: pipeline,
            settings: pointColorOnly,
            options: exportOpts,
            toFolder: exportFolder
        )
        let exportedData = try Data(contentsOf: exportedURL)
        let exportedSrc = try XCTUnwrap(CGImageSourceCreateWithData(exportedData as CFData, nil))
        let exportedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(exportedSrc, 0, nil))

        for (px, py) in [(12, 12), (36, 12)] {
            let n = try readPixelRGBA8(from: normalCG, x: px, y: py)
            let e = try readPixelRGBA8(from: exportedCG, x: px, y: py)
            XCTAssertLessThanOrEqual(abs(Int(n.0) - Int(e.0)), 1)
            XCTAssertLessThanOrEqual(abs(Int(n.1) - Int(e.1)), 1)
            XCTAssertLessThanOrEqual(abs(Int(n.2) - Int(e.2)), 1)
        }

        // 4) HDR > 1.0 extended headroom preservation
        let hdrImg = try makeExtendedLinearP3CIImage(pixels: [
            (2.4, 0.6, 2.2, 1.0),
            (0.4, 2.5, 0.5, 1.0),
        ])
        let hdrProcessed = PointColorProcessor.apply(to: hdrImg, swatches: [swatch], applyShifts: true)
        let hdrOut = try readExtendedLinearP3Pixels(hdrProcessed, count: 2)
        XCTAssertTrue(hdrOut[0].r.isFinite && hdrOut[0].g.isFinite && hdrOut[0].b.isFinite)
        XCTAssertGreaterThan(max(hdrOut[0].r, hdrOut[0].g, hdrOut[0].b), 1.5, "HDR peak headroom should be preserved")
        XCTAssertGreaterThan(hdrOut[1].g, 2.4)
    }

    private func readPixelRGBA8(from image: CGImage, x: Int, y: Int) throws -> (UInt8, UInt8, UInt8, UInt8) {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &px,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: p3,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: -CGFloat(x), y: -CGFloat(image.height - 1 - y), width: CGFloat(image.width), height: CGFloat(image.height)))
        return (px[0], px[1], px[2], px[3])
    }
}
