import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class ColorGradingTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ColorGradingTests-\(UUID().uuidString)", isDirectory: true)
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

    // MARK: - 1. Legacy JSON Compatibility & Model Round-Trip

    func testLegacyJSONCompatibilityAndModelRoundTrip() throws {
        let legacyJSON = """
        {
          "version": 1,
          "contrast": 15.0
        }
        """.data(using: .utf8)!

        let decodedLegacy = try JSONDecoder().decode(EditSettings.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.colorGrading, .default)
        XCTAssertFalse(decodedLegacy.colorGrading.hasActiveEffect)
        XCTAssertFalse(decodedLegacy.colorGrading.isModified)

        var settings = EditSettings.default
        settings.colorGrading = ColorGradingSettings(
            isEnabled: true,
            shadows: ColorWheelSettings(hue: 215, saturation: 35, luminance: -12),
            midtones: ColorWheelSettings(hue: 45, saturation: 18, luminance: 4),
            highlights: ColorWheelSettings(hue: 35, saturation: 28, luminance: 10),
            global: ColorWheelSettings(hue: 190, saturation: 12, luminance: -5, isEnabled: false),
            blending: 70,
            balance: -25
        )
        let encoded = try JSONEncoder().encode(settings)
        let roundTrip = try JSONDecoder().decode(EditSettings.self, from: encoded)
        XCTAssertEqual(roundTrip.colorGrading, settings.colorGrading)
    }

    // MARK: - 2. Zone Weights Smoothness, Partition of Unity, Balance & Blending

    func testZoneWeightsPartitionSmoothnessBalanceAndBlending() {
        // Partition of unity & C2 smoothness across 256 luminance steps
        var prevS = 1.0
        var prevM = 0.0
        var prevH = 0.0
        for i in 0...255 {
            let y = Double(i) / 255.0
            let w = ColorGradingProcessor.zoneWeights(luminance: y, balance: 0, blending: 50)
            XCTAssertEqual(w.shadows + w.midtones + w.highlights, 1.0, accuracy: 1e-6)
            XCTAssertGreaterThanOrEqual(w.shadows, 0.0)
            XCTAssertGreaterThanOrEqual(w.midtones, 0.0)
            XCTAssertGreaterThanOrEqual(w.highlights, 0.0)
            if i > 0 {
                XCTAssertLessThan(abs(w.shadows - prevS), 0.03)
                XCTAssertLessThan(abs(w.midtones - prevM), 0.03)
                XCTAssertLessThan(abs(w.highlights - prevH), 0.03)
            }
            prevS = w.shadows
            prevM = w.midtones
            prevH = w.highlights
        }

        let w0 = ColorGradingProcessor.zoneWeights(luminance: 0.0, balance: 0, blending: 50)
        XCTAssertEqual(w0.shadows, 1.0, accuracy: 1e-6)
        let w1 = ColorGradingProcessor.zoneWeights(luminance: 1.0, balance: 0, blending: 50)
        XCTAssertEqual(w1.highlights, 1.0, accuracy: 1e-6)

        // Balance negative expands shadows weight at y=0.45; positive expands highlights weight
        let balNeg = ColorGradingProcessor.zoneWeights(luminance: 0.45, balance: -80, blending: 50)
        let balZero = ColorGradingProcessor.zoneWeights(luminance: 0.45, balance: 0, blending: 50)
        let balPos = ColorGradingProcessor.zoneWeights(luminance: 0.45, balance: 80, blending: 50)
        XCTAssertGreaterThan(balNeg.shadows, balZero.shadows)
        XCTAssertGreaterThan(balPos.highlights, balZero.highlights)

        // Blending 100 increases overlap between shadows and highlights in midtones compared to Blending 0
        let blend0 = ColorGradingProcessor.zoneWeights(luminance: 0.25, balance: 0, blending: 0)
        let blend100 = ColorGradingProcessor.zoneWeights(luminance: 0.25, balance: 0, blending: 100)
        XCTAssertGreaterThan(blend100.highlights, blend0.highlights)
    }

    // MARK: - 3. Metal Kernel Zone Targeting, Eye Toggles & Wide-Gamut / HDR Preservation

    func testMetalZoneTargetingEyeTogglesAndExtendedHeadroom() throws {
        let inputCI = try makePerceptualP3PixelCIImage([
            (0.15, 0.15, 0.15), // Shadow gray
            (0.50, 0.50, 0.50), // Midtone gray
            (0.85, 0.85, 0.85), // Highlight gray
            (0.00, 0.00, 0.00), // Pure black
        ])

        // Blue shadows (hue=240, sat=80) + warm orange highlights (hue=30, sat=80)
        var cg = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 240, saturation: 80, luminance: -20),
            highlights: ColorWheelSettings(hue: 30, saturation: 80, luminance: 20),
            blending: 20,
            balance: 0
        )

        let graded = ColorGradingProcessor.apply(to: inputCI, colorGrading: cg)
        let out = try readExtendedLinearP3Pixels(graded, count: 4)
        for px in out {
            XCTAssertTrue(px.r.isFinite && px.g.isFinite && px.b.isFinite)
        }
        // Shadow shifted blue (B > R) and darkened
        XCTAssertGreaterThan(out[0].b, out[0].r + 0.006)
        // Highlight shifted warm (R > B)
        XCTAssertGreaterThan(out[2].r, out[2].b + 0.05)
        // Pure black stays pure neutral black (black protection)
        XCTAssertEqual(out[3].r, 0.0, accuracy: 1e-4)
        XCTAssertEqual(out[3].g, 0.0, accuracy: 1e-4)
        XCTAssertEqual(out[3].b, 0.0, accuracy: 1e-4)

        // Per-wheel eye toggle disables only that wheel
        var shadowsDisabled = cg
        shadowsDisabled.shadows.isEnabled = false
        let outNoSh = try readExtendedLinearP3Pixels(
            ColorGradingProcessor.apply(to: inputCI, colorGrading: shadowsDisabled),
            count: 4
        )
        XCTAssertGreaterThanOrEqual(outNoSh[0].r, outNoSh[0].b - 0.002)
        XCTAssertGreaterThan(outNoSh[2].r, outNoSh[2].b + 0.05)

        // Panel-level eye toggle bypasses entire Color Grading
        cg.isEnabled = false
        let outBypassed = try readExtendedLinearP3Pixels(
            ColorGradingProcessor.apply(to: inputCI, colorGrading: cg),
            count: 4
        )
        let outBaseline = try readExtendedLinearP3Pixels(inputCI, count: 4)
        for i in 0..<4 {
            XCTAssertEqual(outBypassed[i].r, outBaseline[i].r, accuracy: 1e-4)
            XCTAssertEqual(outBypassed[i].g, outBaseline[i].g, accuracy: 1e-4)
            XCTAssertEqual(outBypassed[i].b, outBaseline[i].b, accuracy: 1e-4)
        }

        // Wide-gamut Display P3 primaries & >1.0 HDR highlight headroom preserved without clipping
        let hdrAndP3 = try makeExtendedLinearP3CIImage(pixels: [
            (0.85, 0.00, 0.00, 1.0), // Pure Display P3 red
            (1.50, 1.50, 1.50, 1.0), // Extended highlight
            (2.20, 2.20, 2.20, 1.0), // Higher extended highlight
        ])
        let warmGrade = ColorGradingSettings(
            midtones: ColorWheelSettings(hue: 45, saturation: 35, luminance: 10),
            highlights: ColorWheelSettings(hue: 35, saturation: 40, luminance: -25),
            global: ColorWheelSettings(hue: 200, saturation: 15, luminance: 10)
        )
        let hdrOut = try readExtendedLinearP3Pixels(
            ColorGradingProcessor.apply(to: hdrAndP3, colorGrading: warmGrade),
            count: 3
        )
        XCTAssertGreaterThan(hdrOut[0].r, 0.70)
        XCTAssertGreaterThan(hdrOut[1].r, 1.15)
        XCTAssertGreaterThan(hdrOut[2].r, hdrOut[1].r + 0.25)
    }

    // MARK: - 4. Preview vs Export Parity & Sync Options

    func testPreviewAndExportColorParityAndSync() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("cg_parity.png")
        try write16BitDisplayP3PNG(
            to: srcURL,
            patches: [
                (10000, 10000, 10000),
                (32000, 32000, 32000),
                (54000, 54000, 54000),
                (44000, 30000, 22000),
            ],
            patchSize: 16
        )

        let source = try RawImageSource(url: srcURL)
        let pipeline = EditPipeline(source: source)

        var settings = EditSettings.default
        settings.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 220, saturation: 45, luminance: -15),
            midtones: ColorWheelSettings(hue: 38, saturation: 25, luminance: 8),
            highlights: ColorWheelSettings(hue: 48, saturation: 35, luminance: 12),
            global: ColorWheelSettings(hue: 195, saturation: 10, luminance: -4),
            blending: 62,
            balance: 18
        )

        let previewCI = try pipeline.renderForDisplay(settings, quality: .full)

        var exportOpts = ExportOptions()
        exportOpts.format = .png
        exportOpts.colorSpace = .displayP3
        let exportFolder = dir.appendingPathComponent("out", isDirectory: true)
        let exportedURL = try await Exporter.export(
            source: source,
            pipeline: pipeline,
            settings: settings,
            options: exportOpts,
            toFolder: exportFolder
        )

        let exportedSource = try XCTUnwrap(CGImageSourceCreateWithURL(exportedURL as CFURL, nil))
        let exportedCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(exportedSource, 0, nil))
        let exportedCI = CIImage(cgImage: exportedCG)

        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let w = 64
        let h = 16
        var previewRGBA = [UInt8](repeating: 0, count: w * h * 4)
        var exportRGBA = [UInt8](repeating: 0, count: w * h * 4)
        RenderContext.shared.displayCIContext.render(
            previewCI,
            toBitmap: &previewRGBA,
            rowBytes: w * 4,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            format: .RGBA8,
            colorSpace: p3
        )
        RenderContext.shared.displayCIContext.render(
            exportedCI,
            toBitmap: &exportRGBA,
            rowBytes: w * 4,
            bounds: CGRect(x: 0, y: 0, width: w, height: h),
            format: .RGBA8,
            colorSpace: p3
        )
        for patchIdx in 0..<4 {
            let x = patchIdx * 16 + 8
            let offset = (8 * w + x) * 4
            XCTAssertLessThanOrEqual(abs(Int(previewRGBA[offset]) - Int(exportRGBA[offset])), 1)
            XCTAssertLessThanOrEqual(abs(Int(previewRGBA[offset + 1]) - Int(exportRGBA[offset + 1])), 1)
            XCTAssertLessThanOrEqual(abs(Int(previewRGBA[offset + 2]) - Int(exportRGBA[offset + 2])), 1)
        }

        // Sync options selectively sync Color Grading
        let target = EditSettings.default
        let synced = EditSettingsSyncOptions(
            whiteBalance: false,
            basicTone: false,
            toneCurve: false,
            hsl: false,
            colorGrading: true,
            detail: false,
            opticsAndEffects: false
        ).applying(from: settings, to: target)
        XCTAssertEqual(synced.colorGrading, settings.colorGrading)

        let unsynced = EditSettingsSyncOptions(colorGrading: false).applying(from: settings, to: target)
        XCTAssertEqual(unsynced.colorGrading, .default)
    }
}
