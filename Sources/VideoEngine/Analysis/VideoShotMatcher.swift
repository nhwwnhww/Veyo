import AVFoundation
import CoreGraphics
import EditEngine
import Foundation
import simd

/// Compact color & tonal signature extracted from representative keyframes of a video clip.
public struct VideoShotColorSignature: Sendable, Equatable {
    public let clipID: UUID
    public let clipName: String
    public let p05Luma: Double
    public let p50Luma: Double
    public let p95Luma: Double
    public let meanLuma: Double
    public let meanRGB: SIMD3<Double>
    public let shadowRGB: SIMD3<Double>
    public let midtoneRGB: SIMD3<Double>
    public let highlightRGB: SIMD3<Double>
    public let meanSaturation: Double
    public let referenceGrade: VideoGradeSettings
    public let thumbnail: CGImage?

    public var lumaSpread: Double {
        max(0.05, p95Luma - p05Luma)
    }

    public static func == (lhs: VideoShotColorSignature, rhs: VideoShotColorSignature) -> Bool {
        lhs.clipID == rhs.clipID &&
        lhs.clipName == rhs.clipName &&
        lhs.p05Luma == rhs.p05Luma &&
        lhs.p50Luma == rhs.p50Luma &&
        lhs.p95Luma == rhs.p95Luma &&
        lhs.meanLuma == rhs.meanLuma &&
        lhs.meanRGB == rhs.meanRGB &&
        lhs.shadowRGB == rhs.shadowRGB &&
        lhs.midtoneRGB == rhs.midtoneRGB &&
        lhs.highlightRGB == rhs.highlightRGB &&
        lhs.meanSaturation == rhs.meanSaturation &&
        lhs.referenceGrade == rhs.referenceGrade
    }
}

/// Output of matching a target clip against a hero reference clip.
public struct VideoShotMatchResult: Sendable, Equatable {
    public let matchedGrade: VideoGradeSettings
    public let deltaExposure: Double
    public let deltaContrast: Double
    public let deltaHighlights: Double
    public let deltaShadows: Double
    public let deltaTemperature: Double
    public let deltaTint: Double
    public let deltaSaturation: Double
    public let summary: String
}

/// On-device multi-camera / multi-shot video color matching engine.
/// Extracts representative keyframe statistics (after CST decoding, and with primary grade
/// approximation for the hero reference clip) and solves smooth, bounded primary deltas so
/// B-roll or secondary camera angles match the reference hero shot without clipping.
public enum VideoShotMatcher {
    private static let sampleFractions: [Double] = [0.20, 0.50, 0.80]
    private static let generatorMaxSize = CGSize(width: 480, height: 480)
    private static let statsWidth = 128
    private static let statsHeight = 72

    public static func extractSignature(
        clipID: UUID,
        clipName: String,
        url: URL,
        trimStartSeconds: Double,
        trimEndSeconds: Double,
        grade: VideoGradeSettings,
        includePrimaryGrade: Bool
    ) async -> VideoShotColorSignature? {
        let safeStart = max(0, trimStartSeconds.isFinite ? trimStartSeconds : 0)
        let safeEnd = max(safeStart + 0.1, trimEndSeconds.isFinite ? trimEndSeconds : safeStart + 5.0)
        let span = safeEnd - safeStart
        let sampleTimes = sampleFractions.map { safeStart + span * $0 }

        return await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = generatorMaxSize
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

            var frames: [FrameStats] = []
            var thumbImage: CGImage?

            for (index, sec) in sampleTimes.enumerated() {
                if Task.isCancelled { return nil }
                let cmTime = CMTime(seconds: sec, preferredTimescale: 600)
                guard let cg = try? generator.copyCGImage(at: cmTime, actualTime: nil) else {
                    continue
                }
                if index == 1 || thumbImage == nil {
                    thumbImage = cg
                }
                let stats = computeFrameStats(
                    cgImage: cg,
                    grade: grade,
                    includePrimaryGrade: includePrimaryGrade
                )
                frames.append(stats)
            }

            guard !frames.isEmpty else { return nil }
            let count = Double(frames.count)
            let p05 = frames.reduce(0.0) { $0 + $1.p05Luma } / count
            let p50 = frames.reduce(0.0) { $0 + $1.p50Luma } / count
            let p95 = frames.reduce(0.0) { $0 + $1.p95Luma } / count
            let meanL = frames.reduce(0.0) { $0 + $1.meanLuma } / count
            let meanRGB = frames.reduce(SIMD3<Double>.zero) { $0 + $1.meanRGB } / count
            let shRGB = frames.reduce(SIMD3<Double>.zero) { $0 + $1.shadowRGB } / count
            let midRGB = frames.reduce(SIMD3<Double>.zero) { $0 + $1.midtoneRGB } / count
            let hiRGB = frames.reduce(SIMD3<Double>.zero) { $0 + $1.highlightRGB } / count
            let meanSat = frames.reduce(0.0) { $0 + $1.meanSaturation } / count

            return VideoShotColorSignature(
                clipID: clipID,
                clipName: clipName,
                p05Luma: p05,
                p50Luma: p50,
                p95Luma: p95,
                meanLuma: meanL,
                meanRGB: meanRGB,
                shadowRGB: shRGB,
                midtoneRGB: midRGB,
                highlightRGB: hiRGB,
                meanSaturation: meanSat,
                referenceGrade: grade,
                thumbnail: thumbImage
            )
        }.value
    }

    public static func match(
        targetSignature tgt: VideoShotColorSignature,
        toReference ref: VideoShotColorSignature,
        targetBaseGrade: VideoGradeSettings,
        strength: Double = 0.85,
        copyCreativeLook: Bool = true
    ) -> VideoShotMatchResult {
        let s = min(1.0, max(0.0, strength.isFinite ? strength : 0.85))

        // 1. Exposure delta (log2 ratio of median luma with dark-floor stability)
        let rawExposure = log2((ref.p50Luma + 0.06) / (tgt.p50Luma + 0.06)) * 0.78
        let deltaExposure = clamp(rawExposure, -1.6, 1.6) * s

        // 2. Contrast delta (from P95 - P05 tonal spread)
        let rawContrast = (ref.lumaSpread - tgt.lumaSpread) * 78.0
        let deltaContrast = clamp(rawContrast, -45.0, 45.0) * s

        // 3. Shadows & Highlights anchor deltas
        let rawShadows = (ref.p05Luma - tgt.p05Luma) * 95.0
        let deltaShadows = clamp(rawShadows, -40.0, 40.0) * s

        let rawHighlights = (ref.p95Luma - tgt.p95Luma) * 85.0
        let deltaHighlights = clamp(rawHighlights, -40.0, 40.0) * s

        // 4. White Balance (midtone chromaticity warm/cool & green/magenta)
        let refMidY = max(0.08, ref.midtoneRGB.y)
        let tgtMidY = max(0.08, tgt.midtoneRGB.y)

        let refWarmth = (ref.midtoneRGB.x - ref.midtoneRGB.z) / refMidY
        let tgtWarmth = (tgt.midtoneRGB.x - tgt.midtoneRGB.z) / tgtMidY
        let deltaTemp = clamp((refWarmth - tgtWarmth) * 42.0, -50.0, 50.0) * s

        let refTint = ((ref.midtoneRGB.x + ref.midtoneRGB.z) * 0.5 - ref.midtoneRGB.y) / refMidY
        let tgtTint = ((tgt.midtoneRGB.x + tgt.midtoneRGB.z) * 0.5 - tgt.midtoneRGB.y) / tgtMidY
        let deltaTint = clamp((refTint - tgtTint) * 48.0, -40.0, 40.0) * s

        // 5. Saturation delta
        let rawSat = ((ref.meanSaturation - tgt.meanSaturation) / max(0.12, tgt.meanSaturation)) * 38.0
        let deltaSat = clamp(rawSat, -40.0, 40.0) * s

        // 6. Gentle 3-way shadow & highlight tint alignment (Lift / Gain)
        let refShChroma = normalizedChroma(ref.shadowRGB)
        let tgtShChroma = normalizedChroma(tgt.shadowRGB)
        let shDiff = (refShChroma - tgtShChroma) * (0.28 * s)

        let refHiChroma = normalizedChroma(ref.highlightRGB)
        let tgtHiChroma = normalizedChroma(tgt.highlightRGB)
        let hiDiff = (refHiChroma - tgtHiChroma) * (0.24 * s)

        var matched = targetBaseGrade

        // Apply primary deltas onto a clean base (preserving target's CST inputSpace / outputSpace)
        let basePrimary = PrimaryGradeSettings.default
        matched.primary = PrimaryGradeSettings(
            exposure: basePrimary.exposure + deltaExposure,
            contrast: basePrimary.contrast + deltaContrast,
            highlights: basePrimary.highlights + deltaHighlights,
            shadows: basePrimary.shadows + deltaShadows,
            temperature: basePrimary.temperature + deltaTemp,
            tint: basePrimary.tint + deltaTint,
            saturation: basePrimary.saturation + deltaSat,
            lift: ColorWheelValue(
                red: clamp(shDiff.x, -0.20, 0.20),
                green: clamp(shDiff.y, -0.20, 0.20),
                blue: clamp(shDiff.z, -0.20, 0.20),
                master: 0
            ),
            gamma: .zero,
            gain: ColorWheelValue(
                red: clamp(hiDiff.x, -0.20, 0.20),
                green: clamp(hiDiff.y, -0.20, 0.20),
                blue: clamp(hiDiff.z, -0.20, 0.20),
                master: 0
            )
        )

        if copyCreativeLook {
            matched.lut = ref.referenceGrade.lut
            matched.lutIntensity = ref.referenceGrade.lutIntensity * s
            matched.lutPlacement = ref.referenceGrade.lutPlacement
            matched.lutInterpolation = ref.referenceGrade.lutInterpolation
            matched.curves = ref.referenceGrade.curves
            matched.hsl = ref.referenceGrade.hsl
        }

        let summary = buildSummary(
            exposure: deltaExposure,
            contrast: deltaContrast,
            temp: deltaTemp,
            tint: deltaTint,
            sat: deltaSat
        )

        return VideoShotMatchResult(
            matchedGrade: matched,
            deltaExposure: deltaExposure,
            deltaContrast: deltaContrast,
            deltaHighlights: deltaHighlights,
            deltaShadows: deltaShadows,
            deltaTemperature: deltaTemp,
            deltaTint: deltaTint,
            deltaSaturation: deltaSat,
            summary: summary
        )
    }

    // MARK: - Internal Frame Statistics

    private struct FrameStats {
        let p05Luma: Double
        let p50Luma: Double
        let p95Luma: Double
        let meanLuma: Double
        let meanRGB: SIMD3<Double>
        let shadowRGB: SIMD3<Double>
        let midtoneRGB: SIMD3<Double>
        let highlightRGB: SIMD3<Double>
        let meanSaturation: Double
    }

    private static func computeFrameStats(
        cgImage: CGImage,
        grade: VideoGradeSettings,
        includePrimaryGrade: Bool
    ) -> FrameStats {
        let width = statsWidth
        let height = statsHeight
        let bytesPerRow = width * 4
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

        let needsCST = !ColorScience.isIdentityCST(input: grade.inputSpace, output: grade.outputSpace)
        let quant = ColorScience.YCbCrQuantization.make(bitDepth: 10, storageBitDepth: 10, fullRange: false)
        let lumaCoeff = ColorScience.lumaCoefficients(for: grade.outputSpace)

        let pixelCount = width * height
        var lumaHist = [Int](repeating: 0, count: 256)
        var sumLuma = 0.0
        var sumRGB = SIMD3<Double>.zero
        var shadowSum = SIMD3<Double>.zero
        var shadowCount = 0
        var midSum = SIMD3<Double>.zero
        var midCount = 0
        var hiSum = SIMD3<Double>.zero
        var hiCount = 0
        var satSum = 0.0

        for idx in 0..<pixelCount {
            let offset = idx * 4
            var rgb = SIMD3<Double>(
                Double(rgba[offset]) / 255.0,
                Double(rgba[offset + 1]) / 255.0,
                Double(rgba[offset + 2]) / 255.0
            )
            if needsCST {
                rgb = ColorScience.evaluateCST(rgbPrime: rgb, quantization: quant, grade: grade)
            }
            if includePrimaryGrade && !grade.pipelineBypass.contains(.primary) && !grade.primary.isDefault {
                rgb = applyPrimaryApproximation(rgb, primary: grade.primary, lumaCoeff: lumaCoeff)
            }

            let r = clamp(rgb.x, 0.0, 1.0)
            let g = clamp(rgb.y, 0.0, 1.0)
            let b = clamp(rgb.z, 0.0, 1.0)
            let clamped = SIMD3<Double>(r, g, b)

            let luma = clamp(r * lumaCoeff.kr + g * lumaCoeff.kg + b * lumaCoeff.kb, 0.0, 1.0)
            let bin = min(255, max(0, Int((luma * 255.0).rounded())))
            lumaHist[bin] += 1
            sumLuma += luma
            sumRGB += clamped

            if luma >= 0.03 && luma <= 0.25 {
                shadowSum += clamped
                shadowCount += 1
            } else if luma > 0.25 && luma <= 0.75 {
                midSum += clamped
                midCount += 1
            } else if luma > 0.75 && luma <= 0.97 {
                hiSum += clamped
                hiCount += 1
            }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 1e-4 ? ((maxC - minC) / maxC) : 0.0
            satSum += sat
        }

        let inv = 1.0 / Double(max(1, pixelCount))
        let meanRGB = sumRGB * inv
        let shadowRGB = shadowCount > 12 ? (shadowSum / Double(shadowCount)) : meanRGB
        let midRGB = midCount > 12 ? (midSum / Double(midCount)) : meanRGB
        let hiRGB = hiCount > 12 ? (hiSum / Double(hiCount)) : meanRGB

        return FrameStats(
            p05Luma: percentile(from: lumaHist, total: pixelCount, p: 0.05),
            p50Luma: percentile(from: lumaHist, total: pixelCount, p: 0.50),
            p95Luma: percentile(from: lumaHist, total: pixelCount, p: 0.95),
            meanLuma: sumLuma * inv,
            meanRGB: meanRGB,
            shadowRGB: shadowRGB,
            midtoneRGB: midRGB,
            highlightRGB: hiRGB,
            meanSaturation: satSum * inv
        )
    }

    private static func applyPrimaryApproximation(
        _ input: SIMD3<Double>,
        primary: PrimaryGradeSettings,
        lumaCoeff: ColorScience.LumaCoefficients
    ) -> SIMD3<Double> {
        var rgb = input
        // Exposure
        if abs(primary.exposure) > 1e-4 {
            let mult = pow(2.0, primary.exposure * 0.55)
            rgb *= mult
        }
        // White Balance (Temperature & Tint)
        if abs(primary.temperature) > 1e-4 || abs(primary.tint) > 1e-4 {
            let t = primary.temperature / 100.0
            let ti = primary.tint / 100.0
            rgb.x *= (1.0 + t * 0.20 + ti * 0.08)
            rgb.y *= (1.0 - ti * 0.14)
            rgb.z *= (1.0 - t * 0.20 + ti * 0.08)
        }
        // Contrast around 0.5 pivot
        if abs(primary.contrast) > 1e-4 {
            let factor = 1.0 + (primary.contrast / 100.0) * 0.55
            rgb = (rgb - SIMD3<Double>(repeating: 0.5)) * factor + SIMD3<Double>(repeating: 0.5)
        }
        // Lift / Gain subtle offset
        if !primary.lift.isZero {
            let liftVec = SIMD3<Double>(primary.lift.red, primary.lift.green, primary.lift.blue) * 0.18
            rgb += liftVec * (SIMD3<Double>(repeating: 1.0) - SIMD3<Double>(
                clamp(rgb.x, 0, 1), clamp(rgb.y, 0, 1), clamp(rgb.z, 0, 1)
            ))
        }
        if !primary.gain.isZero {
            let gainVec = SIMD3<Double>(1.0 + primary.gain.red * 0.25, 1.0 + primary.gain.green * 0.25, 1.0 + primary.gain.blue * 0.25)
            rgb *= gainVec
        }
        // Saturation
        if abs(primary.saturation) > 1e-4 {
            let luma = rgb.x * lumaCoeff.kr + rgb.y * lumaCoeff.kg + rgb.z * lumaCoeff.kb
            let satFactor = max(0.0, 1.0 + primary.saturation / 100.0)
            rgb = SIMD3<Double>(repeating: luma) + (rgb - SIMD3<Double>(repeating: luma)) * satFactor
        }
        return rgb
    }

    private static func normalizedChroma(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let avg = max(0.05, (rgb.x + rgb.y + rgb.z) / 3.0)
        return (rgb / avg) - SIMD3<Double>(repeating: 1.0)
    }

    private static func percentile(from histogram: [Int], total: Int, p: Double) -> Double {
        let target = Int((Double(max(1, total)) * clamp(p, 0.0, 1.0)).rounded())
        var cumulative = 0
        for (bin, count) in histogram.enumerated() {
            cumulative += count
            if cumulative >= target {
                return Double(bin) / 255.0
            }
        }
        return 1.0
    }

    private static func buildSummary(
        exposure: Double,
        contrast: Double,
        temp: Double,
        tint: Double,
        sat: Double
    ) -> String {
        var parts: [String] = []
        if abs(exposure) >= 0.05 {
            parts.append(String(format: "曝光 %+.2f", exposure))
        }
        if abs(contrast) >= 1.5 {
            parts.append(String(format: "对比 %+.0f", contrast))
        }
        if abs(temp) >= 1.5 {
            parts.append(String(format: "色温 %+.0f", temp))
        }
        if abs(tint) >= 1.5 {
            parts.append(String(format: "色调 %+.0f", tint))
        }
        if abs(sat) >= 1.5 {
            parts.append(String(format: "饱和 %+.0f", sat))
        }
        return parts.isEmpty ? "画面已基本一致" : parts.joined(separator: " · ")
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, lo), hi)
    }
}
