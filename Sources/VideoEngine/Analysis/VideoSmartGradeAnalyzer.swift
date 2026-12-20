import AVFoundation
import CoreGraphics
import EditEngine
import Foundation
import Vision
import simd

/// On-device video keyframe color & semantic analyzer for Smart Auto-Grade V1.
/// Samples 3 representative keyframes from the clip's trimmed range, optionally decodes
/// Camera Log (`C-Log3` / `Apple Log`) via `ColorScience.evaluateCST`, computes scope-level
/// luminance/RGB/HSL statistics, and runs macOS Vision scene + face detection.
public enum VideoSmartGradeAnalyzer {
    private static let sampleFractions: [Double] = [0.18, 0.50, 0.82]
    private static let generatorMaxSize = CGSize(width: 480, height: 480)
    private static let statsTargetWidth = 128
    private static let statsTargetHeight = 72

    public static func analyzeClip(
        clipID: UUID,
        url: URL,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        baseGrade: VideoGradeSettings,
        availablePresets: [VideoLookPreset] = VideoLookPresetStore.builtInPresets
    ) async -> VideoSmartGradeAnalysis {
        let safeStart = max(0, trimStartSeconds.isFinite ? trimStartSeconds : 0)
        let safeEnd = max(safeStart + 0.1, trimEndSeconds.isFinite ? trimEndSeconds : safeStart + 5.0)
        let span = safeEnd - safeStart

        let sampleTimes: [Double] = sampleFractions.map { frac in
            safeStart + span * frac
        }

        let metrics: [VideoFrameColorMetrics] = await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = generatorMaxSize
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

            var extracted: [VideoFrameColorMetrics] = []
            for (index, sec) in sampleTimes.enumerated() {
                if Task.isCancelled { break }
                let cmTime = CMTime(seconds: sec, preferredTimescale: 600)
                guard let cgImage = try? generator.copyCGImage(at: cmTime, actualTime: nil) else {
                    continue
                }
                // Run Vision scene + face detection on the middle frame (or first valid frame)
                let runVision = (index == 1) || extracted.isEmpty
                let frameMetric = analyzeFrame(
                    cgImage: cgImage,
                    timeSeconds: sec,
                    baseGrade: baseGrade,
                    runVision: runVision
                )
                extracted.append(frameMetric)
            }
            return extracted
        }.value

        return VideoSmartGradePredictor.predict(
            clipID: clipID,
            baseGrade: baseGrade,
            frameMetrics: metrics,
            availablePresets: availablePresets
        )
    }

    // MARK: - Per-Frame Pixel & Vision Analysis

    private static func analyzeFrame(
        cgImage: CGImage,
        timeSeconds: Double,
        baseGrade: VideoGradeSettings,
        runVision: Bool
    ) -> VideoFrameColorMetrics {
        let width = statsTargetWidth
        let height = statsTargetHeight
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        if let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) {
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        let needsCST = !ColorScience.isIdentityCST(input: baseGrade.inputSpace, output: baseGrade.outputSpace)
        let quant = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 10, fullRange: false)
        let lumaCoeff = ColorScience.lumaCoefficients(for: baseGrade.outputSpace)

        let pixelCount = width * height
        var lumaHist = [Int](repeating: 0, count: 256)
        var highlightClipCount = 0
        var shadowCrushCount = 0

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0

        var shadowSumR = 0.0
        var shadowSumG = 0.0
        var shadowSumB = 0.0
        var shadowCount = 0

        var midSumR = 0.0
        var midSumG = 0.0
        var midSumB = 0.0
        var midCount = 0

        var satSum = 0.0
        var vividGreenCount = 0
        var skinCount = 0

        for idx in 0..<pixelCount {
            let offset = idx * 4
            var rgb = SIMD3<Double>(
                Double(rgba[offset]) / 255.0,
                Double(rgba[offset + 1]) / 255.0,
                Double(rgba[offset + 2]) / 255.0
            )
            if needsCST {
                rgb = ColorScience.evaluateCST(rgbPrime: rgb, quantization: quant, grade: baseGrade)
            }
            let r = min(max(rgb.x, 0.0), 1.0)
            let g = min(max(rgb.y, 0.0), 1.0)
            let b = min(max(rgb.z, 0.0), 1.0)

            let luma = min(max(r * lumaCoeff.kr + g * lumaCoeff.kg + b * lumaCoeff.kb, 0.0), 1.0)
            let bin = min(255, max(0, Int((luma * 255.0).rounded())))
            lumaHist[bin] += 1

            if luma > 0.96 { highlightClipCount += 1 }
            if luma < 0.03 { shadowCrushCount += 1 }

            sumR += r
            sumG += g
            sumB += b

            if luma >= 0.03 && luma <= 0.24 {
                shadowSumR += r
                shadowSumG += g
                shadowSumB += b
                shadowCount += 1
            } else if luma >= 0.25 && luma <= 0.75 {
                midSumR += r
                midSumG += g
                midSumB += b
                midCount += 1
            }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 1e-4 ? (delta / maxC) : 0.0
            satSum += sat

            if delta > 0.04 && sat > 0.22 {
                let hueDeg = computeHueDegrees(r: r, g: g, b: b, maxC: maxC, delta: delta)
                if hueDeg >= 72.0 && hueDeg <= 162.0 && sat > 0.34 && luma > 0.12 {
                    vividGreenCount += 1
                }
                if hueDeg >= 8.0 && hueDeg <= 42.0 && sat >= 0.18 && sat <= 0.65 && luma >= 0.22 && luma <= 0.82 {
                    skinCount += 1
                }
            }
        }

        let invTotal = 1.0 / Double(max(1, pixelCount))
        let meanR = sumR * invTotal
        let meanG = sumG * invTotal
        let meanB = sumB * invTotal

        let shadowMeanR = shadowCount > 16 ? (shadowSumR / Double(shadowCount)) : meanR
        let shadowMeanG = shadowCount > 16 ? (shadowSumG / Double(shadowCount)) : meanG
        let shadowMeanB = shadowCount > 16 ? (shadowSumB / Double(shadowCount)) : meanB

        let midMeanR = midCount > 16 ? (midSumR / Double(midCount)) : meanR
        let midMeanG = midCount > 16 ? (midSumG / Double(midCount)) : meanG
        let midMeanB = midCount > 16 ? (midSumB / Double(midCount)) : meanB

        var hasFace = false
        var visionLabels: [String] = []
        if runVision {
            let vision = runVisionChecks(on: cgImage)
            hasFace = vision.hasFace
            visionLabels = vision.labels
        }

        return VideoFrameColorMetrics(
            timeSeconds: timeSeconds,
            p02Luma: percentile(from: lumaHist, total: pixelCount, p: 0.02),
            p05Luma: percentile(from: lumaHist, total: pixelCount, p: 0.05),
            p50Luma: percentile(from: lumaHist, total: pixelCount, p: 0.50),
            p95Luma: percentile(from: lumaHist, total: pixelCount, p: 0.95),
            p98Luma: percentile(from: lumaHist, total: pixelCount, p: 0.98),
            highlightClipRatio: Double(highlightClipCount) * invTotal,
            shadowCrushRatio: Double(shadowCrushCount) * invTotal,
            meanR: meanR,
            meanG: meanG,
            meanB: meanB,
            shadowMeanR: shadowMeanR,
            shadowMeanG: shadowMeanG,
            shadowMeanB: shadowMeanB,
            midMeanR: midMeanR,
            midMeanG: midMeanG,
            midMeanB: midMeanB,
            meanSaturation: satSum * invTotal,
            vividGreenRatio: Double(vividGreenCount) * invTotal,
            skinPixelRatio: Double(skinCount) * invTotal,
            hasDetectedFace: hasFace,
            visionLabels: visionLabels
        )
    }

    private static func runVisionChecks(on cgImage: CGImage) -> (hasFace: Bool, labels: [String]) {
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let faceRequest = VNDetectFaceRectanglesRequest()
        let classifyRequest = VNClassifyImageRequest()

        do {
            try handler.perform([faceRequest, classifyRequest])
        } catch {
            return (false, [])
        }

        let hasFace = !(faceRequest.results ?? []).isEmpty
        let labels = (classifyRequest.results ?? [])
            .filter { $0.confidence >= 0.22 }
            .prefix(8)
            .map(\.identifier)
        return (hasFace, labels)
    }

    private static func percentile(from histogram: [Int], total: Int, p: Double) -> Double {
        let target = Int((Double(max(1, total)) * min(max(p, 0.0), 1.0)).rounded())
        var cumulative = 0
        for (bin, count) in histogram.enumerated() {
            cumulative += count
            if cumulative >= target {
                return Double(bin) / 255.0
            }
        }
        return 1.0
    }

    private static func computeHueDegrees(r: Double, g: Double, b: Double, maxC: Double, delta: Double) -> Double {
        guard delta > 1e-6 else { return 0 }
        var hue: Double
        if maxC == r {
            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == g {
            hue = ((b - r) / delta) + 2.0
        } else {
            hue = ((r - g) / delta) + 4.0
        }
        hue *= 60.0
        if hue < 0 { hue += 360.0 }
        return hue
    }
}
