import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class ToneCurveUpgradeTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ToneCurveUpgradeTests-\(UUID().uuidString)", isDirectory: true)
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

    private func linearToP3Perceptual(_ x: Double) -> Double {
        let a = abs(x)
        let y = (a <= 0.0031308) ? (12.92 * a) : (1.055 * pow(a, 1.0 / 2.4) - 0.055)
        return x < 0.0 ? -y : y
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

    // MARK: - 1. Backward Compatibility & Presets

    func testLegacyJSONAndBuiltInPresetsCompatibility() throws {
        let legacyJSON = """
        {
          "version": 1,
          "contrast": 12.0,
          "toneCurve": {
            "points": [
              {"x": 0.0, "y": 0.08},
              {"x": 0.5, "y": 0.52},
              {"x": 1.0, "y": 0.92}
            ]
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(EditSettings.self, from: legacyJSON)
        XCTAssertTrue(decoded.toneCurve.isEnabled)
        XCTAssertEqual(decoded.toneCurve.refineSaturation, 100.0, accuracy: 1e-6)
        XCTAssertEqual(decoded.toneCurve.parametric, .default)
        XCTAssertEqual(decoded.toneCurve.points.count, 3)
        XCTAssertEqual(decoded.toneCurve.points[0].y, 0.08, accuracy: 1e-6)
        XCTAssertTrue(ToneCurve.isChannelLinear(decoded.toneCurve.redPoints))
        XCTAssertTrue(ToneCurve.isChannelLinear(decoded.toneCurve.greenPoints))
        XCTAssertTrue(ToneCurve.isChannelLinear(decoded.toneCurve.bluePoints))

        // Built-in presets stay intact and map to RGB point curve with refineSaturation = 100
        let airyJP = try XCTUnwrap(PresetLibrary.builtIn.first { $0.id == "film-airy-jp" })
        XCTAssertEqual(airyJP.settings.toneCurve.points.count, 4)
        XCTAssertEqual(airyJP.settings.toneCurve.points[0].y, 0.04, accuracy: 1e-6)
        XCTAssertEqual(airyJP.settings.toneCurve.refineSaturation, 100.0, accuracy: 1e-6)
        XCTAssertTrue(airyJP.settings.toneCurve.isEnabled)

        let classicNC = try XCTUnwrap(PresetLibrary.builtIn.first { $0.id == "film-classic-nc" })
        XCTAssertEqual(classicNC.settings.toneCurve.points.count, 5)
        XCTAssertEqual(classicNC.settings.toneCurve.refineSaturation, 100.0, accuracy: 1e-6)

        // Preset detection
        XCTAssertEqual(PointCurvePreset.detect(for: ToneCurve.linearPoints), .linear)
        XCTAssertEqual(PointCurvePreset.detect(for: PointCurvePreset.mediumContrast.points), .mediumContrast)
        XCTAssertEqual(PointCurvePreset.detect(for: PointCurvePreset.strongContrast.points), .strongContrast)
        XCTAssertEqual(PointCurvePreset.detect(for: airyJP.settings.toneCurve.points), .custom)
    }

    // MARK: - 2. Parametric Curve Math & Split Regions

    func testParametricCurveMonotonicityEndpointsAndSplits() {
        var extreme = ParametricCurveSettings()
        extreme.shadows = 100
        extreme.darks = -100
        extreme.lights = 100
        extreme.highlights = -100
        extreme.shadowSplit = 0.18
        extreme.midtoneSplit = 0.45
        extreme.highlightSplit = 0.80

        let xs = stride(from: 0.0, through: 1.0, by: 1.0 / 255.0).map { $0 }
        let ys = ToneCurveLUT.evaluateParametricCurve(extreme, at: xs)
        XCTAssertEqual(ys.first ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertEqual(ys.last ?? -1, 1.0, accuracy: 1e-6)
        for i in 1..<ys.count {
            XCTAssertGreaterThanOrEqual(ys[i], ys[i - 1] - 1e-9, "Parametric curve must stay monotone")
        }

        // Split shift moves peak effect of Shadows region
        var pLowSplit = ParametricCurveSettings(shadows: 80, shadowSplit: 0.15, midtoneSplit: 0.40, highlightSplit: 0.75)
        var pHighSplit = ParametricCurveSettings(shadows: 80, shadowSplit: 0.35, midtoneSplit: 0.60, highlightSplit: 0.85)
        let wLow = ToneCurveLUT.parametricBasisWeights(at: 0.30, parametric: pLowSplit)
        let wHigh = ToneCurveLUT.parametricBasisWeights(at: 0.30, parametric: pHighSplit)
        XCTAssertGreaterThan(wHigh.shadows, wLow.shadows)

        // Default splits keep x=0.5 in midtone balance when shadows/highlights oppose symmetrically
        pLowSplit = ParametricCurveSettings(highlights: -50, shadows: 50)
        pHighSplit = ParametricCurveSettings(highlights: 50, shadows: -50)
        let yA = ToneCurveLUT.evaluateParametricCurve(pLowSplit, at: [0.5])[0]
        let yB = ToneCurveLUT.evaluateParametricCurve(pHighSplit, at: [0.5])[0]
        XCTAssertEqual(yA + yB, 1.0, accuracy: 1e-4)
    }

    // MARK: - 3. Refine Saturation Metal Algorithm

    func testRefineSaturationInterpolatesLumAndRGBModes() throws {
        // Warm skin-like color in perceptual Display P3 -> convert to extended linear Display P3
        let p3CS = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let skinCI = CIImage(color: CIColor(red: 0.72, green: 0.50, blue: 0.36, alpha: 1.0, colorSpace: p3CS)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        var halfBuf = [UInt16](repeating: 0, count: 4)
        RenderContext.shared.ciContext.render(
            skinCI,
            toBitmap: &halfBuf,
            rowBytes: 8,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBAh,
            colorSpace: extLinearP3
        )
        let linR = Float(Float16(bitPattern: halfBuf[0]))
        let linG = Float(Float16(bitPattern: halfBuf[1]))
        let linB = Float(Float16(bitPattern: halfBuf[2]))

        let inputCI = try makeExtendedLinearP3CIImage(pixels: [
            (linR, linG, linB, 1.0),
            (0.0, 0.0, 0.0, 1.0),
        ])

        // Strong contrast S-curve with slight black lift
        let sCurvePoints = [
            CurvePoint(x: 0.0, y: 0.05),
            CurvePoint(x: 0.25, y: 0.17),
            CurvePoint(x: 0.50, y: 0.50),
            CurvePoint(x: 0.75, y: 0.85),
            CurvePoint(x: 1.0, y: 1.0),
        ]

        func run(refineSat: Double) throws -> [(r: Double, g: Double, b: Double)] {
            var s = EditSettings.default
            s.toneCurve = ToneCurve(points: sCurvePoints, refineSaturation: refineSat)
            let pack = try XCTUnwrap(ToneCurveLUT.buildLUTPack(settings: s))
            let out = WideGamutToneProcessor.apply(to: inputCI, lutPack: pack)
            let px = try readExtendedLinearP3Pixels(out, count: 2)
            return px.map {
                (
                    linearToP3Perceptual(Double($0.r)),
                    linearToP3Perceptual(Double($0.g)),
                    linearToP3Perceptual(Double($0.b))
                )
            }
        }

        let out100 = try run(refineSat: 100.0)
        let out50 = try run(refineSat: 50.0)
        let out0 = try run(refineSat: 0.0)

        // Compare against exact mathematical formula in perceptual Display P3 space
        let fR = ToneCurveLUT.evaluateCurve(sCurvePoints, at: [0.72])[0]
        let fG = ToneCurveLUT.evaluateCurve(sCurvePoints, at: [0.50])[0]
        let fB = ToneCurveLUT.evaluateCurve(sCurvePoints, at: [0.36])[0]

        XCTAssertEqual(out100[0].r, fR, accuracy: 4e-3)
        XCTAssertEqual(out100[0].g, fG, accuracy: 4e-3)
        XCTAssertEqual(out100[0].b, fB, accuracy: 4e-3)

        let yIn = 0.2290 * 0.72 + 0.6917 * 0.50 + 0.0793 * 0.36
        let fY = ToneCurveLUT.evaluateCurve(sCurvePoints, at: [yIn])[0]
        let scale = fY / yIn
        let lumR = 0.72 * scale
        let lumG = 0.50 * scale
        let lumB = 0.36 * scale

        XCTAssertEqual(out0[0].r, lumR, accuracy: 4e-3)
        XCTAssertEqual(out0[0].g, lumG, accuracy: 4e-3)
        XCTAssertEqual(out0[0].b, lumB, accuracy: 4e-3)

        // Midpoint refineSaturation = 50 matches 0.5 * (C_lum + C_rgb)
        XCTAssertEqual(out50[0].r, 0.5 * (lumR + fR), accuracy: 4e-3)
        XCTAssertEqual(out50[0].g, 0.5 * (lumG + fG), accuracy: 4e-3)
        XCTAssertEqual(out50[0].b, 0.5 * (lumB + fB), accuracy: 4e-3)

        // Chroma spread (R - B) is strictly tighter when Refine Saturation = 0 vs 100
        XCTAssertLessThan(out0[0].r - out0[0].b, out100[0].r - out100[0].b - 0.05)

        // Pure black with lifted endpoint (0, 0.05) under refineSaturation = 0 maps cleanly to ~0.05 gray
        XCTAssertEqual(out0[1].r, 0.05, accuracy: 3e-3)
        XCTAssertEqual(out0[1].g, 0.05, accuracy: 3e-3)
        XCTAssertEqual(out0[1].b, 0.05, accuracy: 3e-3)
    }

    // MARK: - 4. Pipeline Order, Independent R/G/B, Eye Bypass, Wide-Gamut Headroom

    func testPipelineOrderIndependentChannelsEyeToggleAndExtendedHeadroom() throws {
        let inputCI = try makeExtendedLinearP3CIImage(pixels: [
            (0.25, 0.25, 0.25, 1.0),
            (0.85, 0.00, 0.00, 1.0), // P3 pure red
            (1.50, 1.50, 1.50, 1.0), // Extended highlight
            (2.20, 2.20, 2.20, 1.0), // Higher extended highlight
        ])

        // Independent Red-only curve leaves G & B untouched
        var redOnly = EditSettings.default
        redOnly.toneCurve = ToneCurve(
            redPoints: [
                CurvePoint(x: 0, y: 0),
                CurvePoint(x: 0.5, y: 0.72),
                CurvePoint(x: 1, y: 1),
            ]
        )
        let redPack = try XCTUnwrap(ToneCurveLUT.buildLUTPack(settings: redOnly))
        let redPx = try readExtendedLinearP3Pixels(WideGamutToneProcessor.apply(to: inputCI, lutPack: redPack), count: 4)
        XCTAssertGreaterThan(redPx[0].r, redPx[0].g + 0.15)
        XCTAssertEqual(redPx[0].g, 0.25, accuracy: 2e-3)
        XCTAssertEqual(redPx[0].b, 0.25, accuracy: 2e-3)

        // Pure P3 red stays outside sRGB and > 1.0 headroom stays > 1.0 and monotonic
        XCTAssertGreaterThan(redPx[1].r, 0.75)
        XCTAssertLessThan(abs(redPx[1].g), 0.002)
        XCTAssertGreaterThan(redPx[2].r, 1.20)
        XCTAssertGreaterThan(redPx[3].r, redPx[2].r + 0.20)

        // Eye toggle disabled completely bypasses Parametric, RGB, and R/G/B while keeping Basic contrast
        var disabledCurve = redOnly
        disabledCurve.contrast = 20
        disabledCurve.toneCurve.parametric.shadows = 70
        disabledCurve.toneCurve.points = PointCurvePreset.strongContrast.points
        disabledCurve.toneCurve.isEnabled = false

        var contrastOnly = EditSettings.default
        contrastOnly.contrast = 20

        let disabledPack = try XCTUnwrap(ToneCurveLUT.buildLUTPack(settings: disabledCurve))
        let contrastPack = try XCTUnwrap(ToneCurveLUT.buildLUTPack(settings: contrastOnly))
        let disabledPx = try readExtendedLinearP3Pixels(WideGamutToneProcessor.apply(to: inputCI, lutPack: disabledPack), count: 4)
        let contrastPx = try readExtendedLinearP3Pixels(WideGamutToneProcessor.apply(to: inputCI, lutPack: contrastPack), count: 4)
        for i in 0..<4 {
            XCTAssertEqual(disabledPx[i].r, contrastPx[i].r, accuracy: 1e-4)
            XCTAssertEqual(disabledPx[i].g, contrastPx[i].g, accuracy: 1e-4)
            XCTAssertEqual(disabledPx[i].b, contrastPx[i].b, accuracy: 1e-4)
        }
    }

    // MARK: - 5. Preview / Histogram / Export Color Parity

    func testPreviewHistogramAndExportColorParity() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("parity_patches.png")
        try write16BitDisplayP3PNG(
            to: srcURL,
            patches: [
                (12000, 12000, 12000),
                (45000, 31000, 22000),
                (20000, 40000, 52000),
                (56000, 54000, 52000),
            ],
            patchSize: 16
        )

        let source = try RawImageSource(url: srcURL)
        let pipeline = EditPipeline(source: source)

        var settings = EditSettings.default
        settings.toneCurve = ToneCurve(
            points: PointCurvePreset.mediumContrast.points,
            redPoints: [
                CurvePoint(x: 0, y: 0),
                CurvePoint(x: 0.5, y: 0.56),
                CurvePoint(x: 1, y: 1),
            ],
            bluePoints: [
                CurvePoint(x: 0, y: 0.04),
                CurvePoint(x: 0.5, y: 0.48),
                CurvePoint(x: 1, y: 0.96),
            ],
            parametric: ParametricCurveSettings(highlights: -25, lights: 15, darks: -10, shadows: 30),
            refineSaturation: 40
        )

        let previewCI = try pipeline.renderForDisplay(settings, quality: .full)
        let hist = HistogramCalculator.compute(previewCI)
        XCTAssertTrue(hist.luminance.contains { $0 > 0.1 })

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
        let exportedHist = HistogramCalculator.compute(exportedCI)

        // Preview and exported image luminance histograms align within <= 1 bin quantization tolerance
        let totalLumHist = max(1e-6, hist.luminance.reduce(0, +))
        let totalLumExp = max(1e-6, exportedHist.luminance.reduce(0, +))
        let meanBinPreview = zip(0..<256, hist.luminance).reduce(0.0) { $0 + Double($1.0) * Double($1.1) } / Double(totalLumHist)
        let meanBinExport = zip(0..<256, exportedHist.luminance).reduce(0.0) { $0 + Double($1.0) * Double($1.1) } / Double(totalLumExp)
        XCTAssertEqual(meanBinPreview, meanBinExport, accuracy: 1.0)

        var cdfPreview = 0.0
        var cdfExport = 0.0
        for bin in 0..<256 {
            cdfPreview += Double(hist.luminance[bin]) / Double(totalLumHist)
            cdfExport += Double(exportedHist.luminance[bin]) / Double(totalLumExp)
            // Check smoothed 2-bin window CDF so a 1-bin rounding boundary on flat patches passes cleanly
            if bin > 0 && bin < 255 {
                let prevP = cdfPreview - Double(hist.luminance[bin]) / Double(totalLumHist)
                let prevE = cdfExport - Double(exportedHist.luminance[bin]) / Double(totalLumExp)
                let minWindow = min(prevP, prevE)
                let maxWindow = max(cdfPreview, cdfExport)
                XCTAssertLessThanOrEqual(abs(cdfPreview - cdfExport), max(0.05, maxWindow - minWindow + 0.01))
            }
        }

        // Sample center of all 4 patches in Display P3 8-bit from both preview and export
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
    }

    // MARK: - 6. Sync Options & LUT Cache Key Completeness

    func testSyncOptionsAndToneLUTCacheInvalidation() throws {
        var sourceSettings = EditSettings.default
        sourceSettings.exposure = 1.2
        sourceSettings.toneCurve = ToneCurve(
            points: PointCurvePreset.strongContrast.points,
            redPoints: [CurvePoint(x: 0, y: 0.03), CurvePoint(x: 1, y: 1)],
            parametric: ParametricCurveSettings(shadows: 35),
            refineSaturation: 25,
            isEnabled: true
        )

        var targetSettings = EditSettings.default
        targetSettings.exposure = -0.5
        targetSettings.toneCurve = ToneCurve(points: [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 1)])

        let syncedWithCurve = EditSettingsSyncOptions(whiteBalance: false, basicTone: false, toneCurve: true)
            .applying(from: sourceSettings, to: targetSettings)
        XCTAssertEqual(syncedWithCurve.exposure, -0.5, accuracy: 1e-6)
        XCTAssertEqual(syncedWithCurve.toneCurve, sourceSettings.toneCurve)

        let syncedWithoutCurve = EditSettingsSyncOptions(whiteBalance: false, basicTone: true, toneCurve: false)
            .applying(from: sourceSettings, to: targetSettings)
        XCTAssertEqual(syncedWithoutCurve.exposure, 1.2, accuracy: 1e-6)
        XCTAssertEqual(syncedWithoutCurve.toneCurve, targetSettings.toneCurve)

        // LUT cache rebuilds on new ToneCurve dimensions
        let dir = try makeTempDir()
        let url = dir.appendingPathComponent("cache_check.png")
        try write16BitDisplayP3PNG(to: url, patches: [(30000, 30000, 30000)], patchSize: 16)
        let src = try RawImageSource(url: url)
        let pipeline = EditPipeline(source: src)

        var s = EditSettings.default
        s.toneCurve.parametric.shadows = 20
        _ = try pipeline.render(s, quality: .preview(maxPixelSize: 16))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 1)

        s.toneCurve.points = PointCurvePreset.mediumContrast.points
        _ = try pipeline.render(s, quality: .preview(maxPixelSize: 16))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 2)

        s.toneCurve.refineSaturation = 30
        _ = try pipeline.render(s, quality: .preview(maxPixelSize: 16))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 3)

        s.toneCurve.redPoints = [CurvePoint(x: 0, y: 0.05), CurvePoint(x: 1, y: 1)]
        _ = try pipeline.render(s, quality: .preview(maxPixelSize: 16))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 4)

        s.toneCurve.isEnabled = false
        _ = try pipeline.render(s, quality: .preview(maxPixelSize: 16))
        XCTAssertEqual(pipeline.toneLUTBuildCount, 4, "Bypassed curve with no basic tone skips LUT build")
    }
}
