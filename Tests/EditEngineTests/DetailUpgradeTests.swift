import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import RawCore
import UniformTypeIdentifiers
import XCTest
@testable import EditEngine

final class DetailUpgradeTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DetailUpgradeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func makeExtendedLinearP3CIImage(width: Int, height: Int, pixels: [(Float, Float, Float, Float)]) throws -> CIImage {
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
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBAh,
            colorSpace: extLinearP3
        )
    }

    private func readExtendedLinearP3Pixels(
        _ image: CIImage,
        width: Int,
        height: Int
    ) throws -> [(r: Float, g: Float, b: Float, a: Float)] {
        let extLinearP3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        let count = width * height
        var halfOut = [UInt16](repeating: 0, count: count * 4)
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &halfOut,
            rowBytes: width * 8,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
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

    private func makePerceptualP3Image(width: Int, height: Int, pixels: [(Double, Double, Double)]) throws -> CIImage {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var rgba = [UInt16](repeating: 0xFFFF, count: width * height * 4)
        for (i, px) in pixels.enumerated() {
            let base = i * 4
            rgba[base] = UInt16(min(65535.0, max(0.0, (px.0 * 65535.0).rounded())))
            rgba[base + 1] = UInt16(min(65535.0, max(0.0, (px.1 * 65535.0).rounded())))
            rgba[base + 2] = UInt16(min(65535.0, max(0.0, (px.2 * 65535.0).rounded())))
            rgba[base + 3] = 0xFFFF
        }
        let data = rgba.withUnsafeBytes { Data($0) }
        return CIImage(
            bitmapData: data,
            bytesPerRow: width * 8,
            size: CGSize(width: width, height: height),
            format: .RGBA16,
            colorSpace: p3
        )
    }

    private func readPerceptualP3Bytes(_ image: CIImage, width: Int, height: Int) throws -> [UInt8] {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var out = [UInt8](repeating: 0, count: width * height * 4)
        RenderContext.shared.ciContext.render(
            image,
            toBitmap: &out,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: p3
        )
        return out
    }

    private func write16BitDisplayP3PNG(
        to url: URL,
        width: Int,
        height: Int,
        pixelAt: (Int, Int) -> (UInt16, UInt16, UInt16)
    ) throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        var rawBytes = [UInt16](repeating: 0xFFFF, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let px = pixelAt(x, y)
                let base = (y * width + x) * 4
                rawBytes[base] = px.0
                rawBytes[base + 1] = px.1
                rawBytes[base + 2] = px.2
                rawBytes[base + 3] = 0xFFFF
            }
        }
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: &rawBytes,
            width: width,
            height: height,
            bitsPerComponent: 16,
            bytesPerRow: width * 8,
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

    // MARK: - 1. Backward Compatibility & ISO Auto Denoise

    func testBackwardCompatibilityAndRecommendedDenoise() throws {
        let legacyOmitted = """
        {
          "version": 1,
          "contrast": 10.0
        }
        """.data(using: .utf8)!
        let decodedDefault = try JSONDecoder().decode(EditSettings.self, from: legacyOmitted)
        XCTAssertEqual(decodedDefault.detail, .default)
        XCTAssertEqual(decodedDefault.sharpening, 0.0, accuracy: 1e-6)
        XCTAssertEqual(decodedDefault.colorNoiseReduction, 0.0, accuracy: 1e-6)

        let legacyWithOldValues = """
        {
          "version": 1,
          "sharpening": 55.0,
          "luminanceNoiseReduction": 24.0,
          "colorNoiseReduction": 30.0
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(EditSettings.self, from: legacyWithOldValues)
        XCTAssertTrue(decodedLegacy.detailEnabled)
        XCTAssertEqual(decodedLegacy.sharpening, 55.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.sharpeningRadius, 1.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.sharpeningDetail, 25.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.sharpeningMasking, 0.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.luminanceNoiseReduction, 24.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.luminanceNoiseDetail, 50.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.colorNoiseReduction, 30.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.colorNoiseDetail, 50.0, accuracy: 1e-6)
        XCTAssertEqual(decodedLegacy.colorNoiseSmoothness, 50.0, accuracy: 1e-6)

        // ISO Auto Denoise scales monotonically with ISO
        let lowISO = DetailSettings.recommendedDenoise(forISO: 100, isNativeRAW: true)
        let midISO = DetailSettings.recommendedDenoise(forISO: 1600, isNativeRAW: true)
        let highISO = DetailSettings.recommendedDenoise(forISO: 6400, isNativeRAW: true)
        XCTAssertLessThan(lowISO.luminance, midISO.luminance)
        XCTAssertLessThan(midISO.luminance, highISO.luminance)
        XCTAssertLessThan(lowISO.color, highISO.color)
    }

    // MARK: - 2. Color NR: Chroma Smoothing Without Blurring Luminance Contours

    func testColorNRReducesChromaNoiseAndPreservesLuminanceEdge() throws {
        let w = 24
        let h = 24
        var pixels: [(Double, Double, Double)] = []
        pixels.reserveCapacity(w * h)
        for y in 0..<h {
            for x in 0..<w {
                if x < w / 2 {
                    // Left half: chroma noise centered at Y=0.5 gray
                    let sign = ((x + y) % 2 == 0) ? 1.0 : -1.0
                    pixels.append((0.50 + sign * 0.08, 0.50 - sign * 0.03, 0.50 + sign * 0.04))
                } else {
                    // Right half: bright sharp step edge
                    pixels.append((0.90, 0.90, 0.90))
                }
            }
        }
        let img = try makePerceptualP3Image(width: w, height: h, pixels: pixels)
        let detail = DetailSettings(colorNoiseReduction: 90, colorNoiseDetail: 50, colorNoiseSmoothness: 80)
        let out = DetailProcessor.apply(to: img, detail: detail, scaleFactor: 1.0)

        let inBytes = try readPerceptualP3Bytes(img, width: w, height: h)
        let outBytes = try readPerceptualP3Bytes(out, width: w, height: h)

        var inChromaSpread = 0.0
        var outChromaSpread = 0.0
        var count = 0
        for y in 4..<(h - 4) {
            for x in 2..<(w / 2 - 3) {
                let idx = (y * w + x) * 4
                inChromaSpread += abs(Double(inBytes[idx]) - Double(inBytes[idx + 2]))
                outChromaSpread += abs(Double(outBytes[idx]) - Double(outBytes[idx + 2]))
                count += 1
            }
        }
        XCTAssertLessThan(outChromaSpread / Double(count), (inChromaSpread / Double(count)) * 0.45)

        // Step edge at x = w/2 must remain sharp (no luminance contour blur)
        let leftEdgeIdx = (12 * w + (w / 2 - 1)) * 4
        let rightEdgeIdx = (12 * w + (w / 2)) * 4
        let edgeDiff = Int(outBytes[rightEdgeIdx + 1]) - Int(outBytes[leftEdgeIdx + 1])
        XCTAssertGreaterThan(edgeDiff, 85)
    }

    // MARK: - 3. Luminance NR: Edge-Preserving Bilateral + Detail + Contrast

    func testLuminanceNRReducesNoiseAndRespectsDetailAndContrast() throws {
        let w = 24
        let h = 24
        var pixels: [(Double, Double, Double)] = []
        pixels.reserveCapacity(w * h)
        for y in 0..<h {
            for x in 0..<w {
                if x < w / 2 {
                    let delta = ((x + y) % 2 == 0) ? 0.06 : -0.06
                    let v = 0.45 + delta
                    pixels.append((v, v, v))
                } else {
                    let v = (x == w / 2) ? 0.56 : 0.85
                    pixels.append((v, v, v))
                }
            }
        }
        let img = try makePerceptualP3Image(width: w, height: h, pixels: pixels)

        let nrLowDetail = DetailSettings(luminanceNoiseReduction: 80, luminanceNoiseDetail: 10, luminanceNoiseContrast: 0)
        let nrHighDetail = DetailSettings(luminanceNoiseReduction: 80, luminanceNoiseDetail: 95, luminanceNoiseContrast: 0)
        let nrContrast = DetailSettings(luminanceNoiseReduction: 80, luminanceNoiseDetail: 50, luminanceNoiseContrast: 90)

        let outLow = try readPerceptualP3Bytes(DetailProcessor.apply(to: img, detail: nrLowDetail, scaleFactor: 1.0), width: w, height: h)
        let inBytes = try readPerceptualP3Bytes(img, width: w, height: h)

        // Checkerboard noise in flat left patch is reduced significantly
        func lumaPairDiff(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            var n = 0
            for y in 4..<(h - 4) {
                for x in 2..<(w / 2 - 4) {
                    let idx0 = (y * w + x) * 4
                    let idx1 = (y * w + x + 1) * 4
                    sum += abs(Double(bytes[idx0 + 1]) - Double(bytes[idx1 + 1]))
                    n += 1
                }
            }
            return sum / Double(n)
        }
        XCTAssertLessThan(lumaPairDiff(outLow), lumaPairDiff(inBytes) * 0.45)

        // High Detail preserves a subtle edge step at x = w/2 (0.45 -> 0.58) with less cross-edge bleeding than low Detail
        var edgePixels: [(Double, Double, Double)] = []
        edgePixels.reserveCapacity(w * h)
        for _ in 0..<h {
            for x in 0..<w {
                let v = (x < w / 2) ? 0.45 : 0.58
                edgePixels.append((v, v, v))
            }
        }
        let edgeImg = try makePerceptualP3Image(width: w, height: h, pixels: edgePixels)
        let edgeLow = try readPerceptualP3Bytes(DetailProcessor.apply(to: edgeImg, detail: nrLowDetail, scaleFactor: 1.0), width: w, height: h)
        let edgeHigh = try readPerceptualP3Bytes(DetailProcessor.apply(to: edgeImg, detail: nrHighDetail, scaleFactor: 1.0), width: w, height: h)
        let edgeContrast = try readPerceptualP3Bytes(DetailProcessor.apply(to: edgeImg, detail: nrContrast, scaleFactor: 1.0), width: w, height: h)

        let leftIdx = (12 * w + (w / 2 - 1)) * 4 + 1
        let rightIdx = (12 * w + (w / 2)) * 4 + 1
        let lowEdgeStep = Int(edgeLow[rightIdx]) - Int(edgeLow[leftIdx])
        let highEdgeStep = Int(edgeHigh[rightIdx]) - Int(edgeHigh[leftIdx])
        XCTAssertGreaterThan(highEdgeStep, lowEdgeStep)

        // Contrast > 0 boosts local micro-contrast on edge boundary
        let contrastEdgeStep = Int(edgeContrast[rightIdx]) - Int(edgeContrast[leftIdx])
        XCTAssertGreaterThan(contrastEdgeStep, lowEdgeStep)
    }

    // MARK: - 4. Sharpening, Masking Visualization, Eye Bypass & HDR Headroom

    func testSharpeningMaskVisualizationBypassAndExtendedHeadroom() throws {
        let w = 24
        let h = 24
        var pixels: [(Double, Double, Double)] = []
        pixels.reserveCapacity(w * h)
        for _ in 0..<h {
            for x in 0..<w {
                let v = (x < w / 2) ? 0.25 : 0.75
                pixels.append((v, v, v))
            }
        }
        let img = try makePerceptualP3Image(width: w, height: h, pixels: pixels)

        let sharp = DetailSettings(sharpeningAmount: 100, sharpeningRadius: 1.2, sharpeningDetail: 50, sharpeningMasking: 75)
        let outSharp = try readPerceptualP3Bytes(DetailProcessor.apply(to: img, detail: sharp, scaleFactor: 1.0), width: w, height: h)

        // Edge pixels get boosted contrast while far flat regions stay masked/protected
        let leftEdge = Int(outSharp[(12 * w + (w / 2 - 1)) * 4 + 1])
        let leftFlat = Int(outSharp[(12 * w + 2) * 4 + 1])
        let rightEdge = Int(outSharp[(12 * w + (w / 2)) * 4 + 1])
        let rightFlat = Int(outSharp[(12 * w + w - 3) * 4 + 1])
        XCTAssertLessThan(leftEdge, leftFlat)
        XCTAssertGreaterThan(rightEdge, rightFlat)
        XCTAssertEqual(leftFlat, Int((0.25 * 255.0).rounded()), accuracy: 2)

        // Mask visualization outputs pure B&W: white on edge, black on flat area
        let maskImg = DetailProcessor.renderSharpeningMask(from: img, detail: sharp, scaleFactor: 1.0)
        let maskBytes = try readPerceptualP3Bytes(maskImg, width: w, height: h)
        let flatMaskVal = maskBytes[(12 * w + 2) * 4]
        let edgeMaskVal = maskBytes[(12 * w + (w / 2)) * 4]
        XCTAssertLessThan(flatMaskVal, 15)
        XCTAssertGreaterThan(edgeMaskVal, 200)

        // Eye toggle disabled bypasses all Detail adjustments
        var disabled = sharp
        disabled.isEnabled = false
        disabled.luminanceNoiseReduction = 70
        disabled.colorNoiseReduction = 70
        let bypassedBytes = try readPerceptualP3Bytes(DetailProcessor.apply(to: img, detail: disabled, scaleFactor: 1.0), width: w, height: h)
        let origBytes = try readPerceptualP3Bytes(img, width: w, height: h)
        XCTAssertEqual(bypassedBytes, origBytes)

        // Extended linear >1.0 highlights remain finite, >1.0, and monotonic
        let hdrImg = try makeExtendedLinearP3CIImage(width: 4, height: 1, pixels: [
            (0.5, 0.5, 0.5, 1.0),
            (1.5, 1.5, 1.5, 1.0),
            (2.2, 2.2, 2.2, 1.0),
            (0.85, 0.0, 0.0, 1.0),
        ])
        let fullDetail = DetailSettings(
            sharpeningAmount: 80,
            sharpeningRadius: 1.0,
            sharpeningDetail: 40,
            sharpeningMasking: 10,
            luminanceNoiseReduction: 35,
            luminanceNoiseDetail: 50,
            luminanceNoiseContrast: 20,
            colorNoiseReduction: 30,
            colorNoiseDetail: 50,
            colorNoiseSmoothness: 50
        )
        let hdrOut = try readExtendedLinearP3Pixels(
            DetailProcessor.apply(to: hdrImg, detail: fullDetail, scaleFactor: 1.0),
            width: 4,
            height: 1
        )
        for px in hdrOut {
            XCTAssertTrue(px.r.isFinite && px.g.isFinite && px.b.isFinite)
        }
        XCTAssertGreaterThan(hdrOut[1].r, 1.2)
        XCTAssertGreaterThan(hdrOut[2].r, hdrOut[1].r + 0.25)
    }

    // MARK: - 5. 1:1 Detail Loupe vs Full Export Pixel Parity & Sync

    func testDetailLoupeMatchesFullExportAndSync() async throws {
        let dir = try makeTempDir()
        let srcURL = dir.appendingPathComponent("detail_loupe_parity.png")
        let width = 96
        let height = 96
        try write16BitDisplayP3PNG(to: srcURL, width: width, height: height) { x, y in
            let base: Double = (x < width / 2) ? 0.35 : 0.72
            let checker: Double = ((x + y) % 2 == 0) ? 0.04 : -0.04
            let r = UInt16(min(65535.0, max(0.0, (base + checker) * 65535.0)))
            let g = UInt16(min(65535.0, max(0.0, (base - checker * 0.5) * 65535.0)))
            let b = UInt16(min(65535.0, max(0.0, (base + checker * 0.7) * 65535.0)))
            return (r, g, b)
        }

        let source = try RawImageSource(url: srcURL)
        let pipeline = EditPipeline(source: source)

        var settings = EditSettings.default
        settings.detail = DetailSettings(
            isEnabled: true,
            sharpeningAmount: 75,
            sharpeningRadius: 1.2,
            sharpeningDetail: 45,
            sharpeningMasking: 15,
            luminanceNoiseReduction: 35,
            luminanceNoiseDetail: 55,
            luminanceNoiseContrast: 20,
            colorNoiseReduction: 40,
            colorNoiseDetail: 50,
            colorNoiseSmoothness: 60
        )

        let loupeCG = try XCTUnwrap(
            pipeline.renderDetailLoupe(
                settings,
                focusNormalized: CGPoint(x: 0.5, y: 0.5),
                pixelSize: 48
            )
        )
        XCTAssertEqual(loupeCG.width, 48)
        XCTAssertEqual(loupeCG.height, 48)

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
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))

        let loupeCI = CIImage(cgImage: loupeCG)
        let exportCenterCI = CIImage(cgImage: exportedCG)
            .cropped(to: CGRect(x: 24, y: 24, width: 48, height: 48))

        let loupeBytes = try readPerceptualP3Bytes(loupeCI, width: 48, height: 48)
        var exportCenterBytes = [UInt8](repeating: 0, count: 48 * 48 * 4)
        RenderContext.shared.ciContext.render(
            exportCenterCI,
            toBitmap: &exportCenterBytes,
            rowBytes: 48 * 4,
            bounds: CGRect(x: 24, y: 24, width: 48, height: 48),
            format: .RGBA8,
            colorSpace: p3
        )

        for i in 0..<(48 * 48 * 4) {
            XCTAssertLessThanOrEqual(abs(Int(loupeBytes[i]) - Int(exportCenterBytes[i])), 1)
        }

        // Sync options copy all 11 Detail fields when detail == true
        let target = EditSettings.default
        let synced = EditSettingsSyncOptions(
            whiteBalance: false,
            basicTone: false,
            toneCurve: false,
            hsl: false,
            colorGrading: false,
            detail: true,
            opticsAndEffects: false
        ).applying(from: settings, to: target)
        XCTAssertEqual(synced.detail, settings.detail)

        let unsynced = EditSettingsSyncOptions(detail: false).applying(from: settings, to: target)
        XCTAssertEqual(unsynced.detail, .default)
    }
}
