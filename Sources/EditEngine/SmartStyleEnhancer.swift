import CoreGraphics
import CoreImage
import Foundation

// MARK: - V2 Smart Style Analysis & Recommendation Models

/// Coarse tonal/mood classification derived from an 8-bit sRGB histogram and color profile.
public enum PhotoKeyProfile: String, Codable, Equatable, Hashable, Sendable {
    case dramaticLight
    case lowKeyNight
    case flatUnderexposed
    case highKeyBright
    case overexposed
    case balanced

    public var displayTitle: String {
        switch self {
        case .dramaticLight: return "高反差光影"
        case .lowKeyNight: return "暗调 / 夜景"
        case .flatUnderexposed: return "偏暗 / 欠曝"
        case .highKeyBright: return "通透高调"
        case .overexposed: return "高光偏亮"
        case .balanced: return "影调均衡"
        }
    }
}

/// Objective tonal & chromatic fingerprint extracted from a <=160px 8-bit sRGB proxy.
public struct PhotoAnalysisProfile: Codable, Equatable, Hashable, Sendable {
    public let p05: Double
    public let p25: Double
    public let p50: Double
    public let p75: Double
    public let p95: Double
    public let spread: Double

    public let darkRatio: Double
    public let brightRatio: Double
    public let clipHigh: Double
    public let clipLow: Double

    public let meanSat: Double
    public let vividRatio: Double
    public let warmthIndex: Double
    public let highlightWarmth: Double
    public let shadowCoolness: Double
    public let aquaShadowRatio: Double

    /// Indexed by `HSLBand.allCases` (red, orange, yellow, green, aqua, blue, purple, magenta).
    public let bandWeights: [Double]
    public let bandPeakSat: [Double]

    public let hasPortrait: Bool
    public let hasSky: Bool

    public let detectedKey: PhotoKeyProfile
    public let diagnosisText: String
}

/// Expected tonal starting point and safety guards for a recommended style template.
public struct AutoStyleToneTarget: Codable, Equatable, Hashable, Sendable {
    public let targetP50: Double
    public let allowShadowLift: Bool
    public let allowBlackCrush: Bool
    public let highlightRecoveryBias: Double
}

public struct AutoStyleGuardRules: Codable, Equatable, Hashable, Sendable {
    public let maxSatBoostWhenVivid: Double
    public let protectSkinTone: Bool
    public let cleanOutlierHSL: Bool
}

public struct SmartStyleTemplate: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let reasonBadge: String
    public let targetTone: AutoStyleToneTarget
    public let guardRules: AutoStyleGuardRules
    public let baseSettings: EditSettings
    public let isMonochrome: Bool
}

/// A single recommended style card returned to the Smart Enhance popup.
public struct SmartStyleRecommendation: Identifiable, Equatable, Sendable {
    public var id: String { templateID }
    public let templateID: String
    public let name: String
    public let subtitle: String
    public let matchScore: Int
    public let reasonBadge: String
    public let synthesizedSettings: EditSettings
}

/// Complete session output for "Analyze -> Recommend Top-4 Styles -> Adaptive Apply".
public struct SmartEnhanceSessionResult: Equatable, Sendable {
    public let analysis: PhotoAnalysisProfile
    public let recommendations: [SmartStyleRecommendation]
    public let defaultIntensity: Double
}

// MARK: - SmartStyleEnhancer Engine

/// Three-stage Smart Auto-Enhance engine shared across Veyo platforms:
/// 1. Diagnose original tonal key & color richness in 8-bit sRGB (<=160px).
/// 2. Score 8 built-in style templates with smooth continuous ramps and pick Top-4 (with Natural fallback).
/// 3. Synthesize `BaseCorrection + StyleTemplate * AdaptiveGuard` onto `EditSettings`.
public enum SmartStyleEnhancer {
    public static let naturalStyleID = "auto.natural"
    public static let dramaticLightStyleID = "auto.dramatic_light"

    public static func analyzeAndRecommend(
        from ciImage: CIImage,
        baseSettings: EditSettings,
        ciContext: CIContext = RenderContext.shared.histogramCIContext,
        hasPortrait: Bool = false,
        hasSky: Bool = false,
        maxRecommendations: Int = 4
    ) -> SmartEnhanceSessionResult {
        guard let analysis = analyze(
            ciImage: ciImage,
            ciContext: ciContext,
            hasPortrait: hasPortrait,
            hasSky: hasSky
        ) else {
            let fallback = SmartStyleRecommendation(
                templateID: naturalStyleID,
                name: "自然还原",
                subtitle: "Natural",
                matchScore: 70,
                reasonBadge: "稳妥基准",
                synthesizedSettings: baseSettings
            )
            let emptyAnalysis = PhotoAnalysisProfile(
                p05: 0.05, p25: 0.25, p50: 0.45, p75: 0.70, p95: 0.90, spread: 0.85,
                darkRatio: 0.20, brightRatio: 0.15, clipHigh: 0.0, clipLow: 0.0,
                meanSat: 0.25, vividRatio: 0.05, warmthIndex: 0.0, highlightWarmth: 0.0,
                shadowCoolness: 0.0, aquaShadowRatio: 0.0,
                bandWeights: Array(repeating: 0.0, count: 8),
                bandPeakSat: Array(repeating: 0.0, count: 8),
                hasPortrait: hasPortrait, hasSky: hasSky,
                detectedKey: .balanced, diagnosisText: "影调均衡"
            )
            return SmartEnhanceSessionResult(
                analysis: emptyAnalysis,
                recommendations: [fallback],
                defaultIntensity: 0.90
            )
        }

        let templates = builtInTemplates()
        var scored: [(template: SmartStyleTemplate, score: Double)] = templates.map { template in
            (template, score(template: template, for: analysis))
        }
        scored.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            return lhs.template.id < rhs.template.id
        }

        let limit = max(1, min(maxRecommendations, scored.count))
        var selected = Array(scored.prefix(limit))

        // Always keep "自然还原" as a safe fallback in slot 4 if Top-3 are all stylized looks.
        if limit >= 4,
           !selected.prefix(3).contains(where: { $0.template.id == naturalStyleID }),
           let naturalEntry = scored.first(where: { $0.template.id == naturalStyleID }),
           !selected.contains(where: { $0.template.id == naturalStyleID }) {
            selected[limit - 1] = naturalEntry
        }

        let recommendations: [SmartStyleRecommendation] = selected.map { item in
            let synthesized = synthesizeSettings(
                analysis: analysis,
                template: item.template,
                base: baseSettings
            )
            return SmartStyleRecommendation(
                templateID: item.template.id,
                name: item.template.name,
                subtitle: item.template.subtitle,
                matchScore: Int(clamp(item.score.rounded(), 0.0, 100.0)),
                reasonBadge: dynamicReasonBadge(for: item.template, analysis: analysis),
                synthesizedSettings: synthesized
            )
        }

        return SmartEnhanceSessionResult(
            analysis: analysis,
            recommendations: recommendations,
            defaultIntensity: 0.90
        )
    }

    /// Blends a recommended style's synthesized `EditSettings` onto the original `base` settings
    /// at `intensity` in `0.0...1.0`, preserving crop, white balance, masks, detail, and lens correction.
    public static func blend(
        recommendation: SmartStyleRecommendation,
        onto base: EditSettings,
        intensity: Double
    ) -> EditSettings {
        let syntheticPreset = Preset(
            id: recommendation.templateID,
            name: recommendation.name,
            category: "SmartStyle",
            settings: recommendation.synthesizedSettings
        )
        return PresetLibrary.apply(syntheticPreset, to: base, intensity: intensity)
    }

    // MARK: - Stage 1: 8-bit sRGB Feature Extraction

    private static func analyze(
        ciImage: CIImage,
        ciContext: CIContext,
        hasPortrait: Bool,
        hasSky: Bool
    ) -> PhotoAnalysisProfile? {
        let extent = ciImage.extent
        guard !extent.isNull, !extent.isInfinite, extent.width >= 2, extent.height >= 2 else {
            return nil
        }

        let originNormalized = (abs(extent.origin.x) > 0.001 || abs(extent.origin.y) > 0.001)
            ? ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            : ciImage
        let longEdge = max(originNormalized.extent.width, originNormalized.extent.height)
        let sampleImage: CIImage
        if longEdge > 160 {
            let scale = 160.0 / longEdge
            sampleImage = originNormalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            sampleImage = originNormalized
        }

        let width = max(1, Int(sampleImage.extent.width.rounded(.down)))
        let height = max(1, Int(sampleImage.extent.height.rounded(.down)))
        guard width >= 2, height >= 2 else { return nil }

        let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        ciContext.render(
            sampleImage,
            toBitmap: &pixels,
            rowBytes: width * 4,
            bounds: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: srgbColorSpace
        )

        let pixelCount = width * height
        var histogram = [Int](repeating: 0, count: 256)
        var darkCount = 0
        var brightCount = 0
        var clipHighCount = 0
        var clipLowCount = 0

        var satSum = 0.0
        var vividCount = 0
        var warmthSum = 0.0
        var highlightWarmthSum = 0.0
        var highlightCount = 0
        var shadowCoolSum = 0.0
        var shadowCount = 0
        var aquaShadowCount = 0

        var bandCounts = [Int](repeating: 0, count: 8)
        var bandPeakSat = [Double](repeating: 0.0, count: 8)

        for idx in 0..<pixelCount {
            let base = idx * 4
            let r = Double(pixels[base]) / 255.0
            let g = Double(pixels[base + 1]) / 255.0
            let b = Double(pixels[base + 2]) / 255.0

            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let bin = min(255, max(0, Int((luma * 255.0).rounded())))
            histogram[bin] += 1

            if luma < 0.22 { darkCount += 1 }
            if luma > 0.78 { brightCount += 1 }
            if luma > 0.94 { clipHighCount += 1 }
            if luma < 0.03 { clipLowCount += 1 }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let sat = maxC > 0.0001 ? (delta / maxC) : 0.0

            satSum += sat
            if sat > 0.65 { vividCount += 1 }

            let rbDiff = r - b
            warmthSum += rbDiff
            if luma > 0.70 {
                highlightWarmthSum += rbDiff
                highlightCount += 1
            }
            if luma < 0.30 {
                shadowCoolSum += (b - r)
                shadowCount += 1
            }

            if delta > 0.02 && sat > 0.12 {
                var hueDeg: Double
                if maxC == r {
                    hueDeg = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                } else if maxC == g {
                    hueDeg = 60.0 * (((b - r) / delta) + 2.0)
                } else {
                    hueDeg = 60.0 * (((r - g) / delta) + 4.0)
                }
                if hueDeg < 0 { hueDeg += 360.0 }

                let bandIdx = hueBandIndex(hueDegrees: hueDeg)
                bandCounts[bandIdx] += 1
                if sat > bandPeakSat[bandIdx] {
                    bandPeakSat[bandIdx] = sat
                }

                if luma < 0.30 && hueDeg >= 165.0 && hueDeg <= 210.0 && sat > 0.18 {
                    aquaShadowCount += 1
                }
            }
        }

        func quantile(_ q: Double) -> Double {
            let target = max(1, Int((Double(pixelCount) * q).rounded(.up)))
            var acc = 0
            for bin in 0..<256 {
                acc += histogram[bin]
                if acc >= target {
                    return Double(bin) / 255.0
                }
            }
            return 1.0
        }

        let p05 = quantile(0.05)
        let p25 = quantile(0.25)
        let p50 = quantile(0.50)
        let p75 = quantile(0.75)
        let p95 = quantile(0.95)
        let spread = max(0.05, p95 - p05)

        let total = Double(pixelCount)
        let darkRatio = Double(darkCount) / total
        let brightRatio = Double(brightCount) / total
        let clipHigh = Double(clipHighCount) / total
        let clipLow = Double(clipLowCount) / total
        let meanSat = satSum / total
        let vividRatio = Double(vividCount) / total
        let warmthIndex = warmthSum / total
        let highlightWarmth = highlightCount > 0 ? (highlightWarmthSum / Double(highlightCount)) : warmthIndex
        let shadowCoolness = shadowCount > 0 ? (shadowCoolSum / Double(shadowCount)) : -warmthIndex
        let aquaShadowRatio = shadowCount > 0 ? (Double(aquaShadowCount) / Double(shadowCount)) : 0.0
        let bandWeights = bandCounts.map { Double($0) / total }

        let detectedKey = classifyKey(
            p50: p50, p95: p95, spread: spread,
            darkRatio: darkRatio, brightRatio: brightRatio,
            clipHigh: clipHigh, clipLow: clipLow
        )
        let diagnosisText = buildDiagnosisText(
            key: detectedKey,
            meanSat: meanSat,
            clipHigh: clipHigh,
            warmthIndex: warmthIndex
        )

        return PhotoAnalysisProfile(
            p05: p05, p25: p25, p50: p50, p75: p75, p95: p95, spread: spread,
            darkRatio: darkRatio, brightRatio: brightRatio, clipHigh: clipHigh, clipLow: clipLow,
            meanSat: meanSat, vividRatio: vividRatio,
            warmthIndex: warmthIndex, highlightWarmth: highlightWarmth,
            shadowCoolness: shadowCoolness, aquaShadowRatio: aquaShadowRatio,
            bandWeights: bandWeights, bandPeakSat: bandPeakSat,
            hasPortrait: hasPortrait, hasSky: hasSky,
            detectedKey: detectedKey, diagnosisText: diagnosisText
        )
    }

    private static func classifyKey(
        p50: Double,
        p95: Double,
        spread: Double,
        darkRatio: Double,
        brightRatio: Double,
        clipHigh: Double,
        clipLow: Double
    ) -> PhotoKeyProfile {
        if darkRatio > 0.42 && p95 > 0.80 && spread > 0.70 {
            return .dramaticLight
        }
        if p50 < 0.28 && brightRatio < 0.10 && clipLow > 0.02 {
            return .lowKeyNight
        }
        if p50 < 0.36 && p95 < 0.74 {
            return .flatUnderexposed
        }
        if p50 > 0.62 && clipHigh >= 0.05 {
            return .overexposed
        }
        if p50 > 0.58 && clipHigh < 0.05 {
            return .highKeyBright
        }
        return .balanced
    }

    private static func buildDiagnosisText(
        key: PhotoKeyProfile,
        meanSat: Double,
        clipHigh: Double,
        warmthIndex: Double
    ) -> String {
        var parts: [String] = []
        switch key {
        case .dramaticLight:
            parts.append("光影反差鲜明")
        case .lowKeyNight:
            parts.append("暗调氛围浓厚")
        case .flatUnderexposed:
            parts.append("整体偏暗欠曝")
        case .overexposed:
            parts.append("整体偏亮且高光易溢出")
        case .highKeyBright:
            parts.append("画面轻盈高调")
        case .balanced:
            parts.append("基础影调均衡")
        }

        if clipHigh > 0.03 && key != .overexposed {
            parts.append("局部高光偏亮")
        }
        if meanSat < 0.22 {
            parts.append("色彩偏淡")
        } else if meanSat > 0.38 {
            parts.append("色彩浓郁")
        }
        if warmthIndex > 0.10 {
            parts.append("环境偏暖")
        } else if warmthIndex < -0.10 {
            parts.append("环境偏冷")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Stage 2: Smooth Style Scoring

    private static func score(template: SmartStyleTemplate, for a: PhotoAnalysisProfile) -> Double {
        let redW = a.bandWeights[0]
        let orangeW = a.bandWeights[1]
        let yellowW = a.bandWeights[2]
        let greenW = a.bandWeights[3]
        let aquaW = a.bandWeights[4]
        let blueW = a.bandWeights[5]
        let orangePeak = a.bandPeakSat[1]

        let rawScore: Double
        switch template.id {
        case dramaticLightStyleID:
            rawScore = 50.0
                + 26.0 * ramp(a.darkRatio, 0.35, 0.60) * ramp(a.p95, 0.76, 0.92)
                + 14.0 * ramp(a.spread, 0.65, 0.88)
                + 8.0 * ramp(0.28 - a.meanSat, 0.0, 0.16)
                - 18.0 * ramp(a.p50, 0.58, 0.72)

        case "film-airy-jp":
            let skyTerm = a.hasSky ? 1.0 : ramp(blueW + aquaW, 0.15, 0.40)
            rawScore = 48.0
                + 22.0 * ramp(a.p50, 0.46, 0.66)
                + 14.0 * ramp(0.75 - a.spread, 0.0, 0.30)
                + 10.0 * ramp(0.32 - a.meanSat, 0.0, 0.18)
                + 8.0 * skyTerm
                - 25.0 * ramp(a.darkRatio, 0.45, 0.68)

        case "film-classic-nc":
            rawScore = 50.0
                + 16.0 * ramp(a.spread, 0.55, 0.85)
                + 14.0 * ramp(a.meanSat, 0.22, 0.45)
                + 12.0 * ramp(greenW + redW + blueW, 0.25, 0.55)
                + 8.0 * ramp(a.darkRatio, 0.25, 0.50)
                - 12.0 * (a.hasPortrait ? 1.0 : 0.0)

        case "film-portra":
            rawScore = 48.0
                + 30.0 * (a.hasPortrait ? 1.0 : 0.0)
                + 16.0 * ramp(orangeW, 0.12, 0.35) * ramp(0.55 - orangePeak, -0.20, 0.20)
                + 10.0 * ramp(a.p50, 0.38, 0.58)
                + 8.0 * ramp(0.80 - a.spread, 0.0, 0.25)

        case "film-nostalgic-nn":
            rawScore = 46.0
                + 22.0 * ramp(a.warmthIndex, 0.02, 0.16)
                + 16.0 * ramp(a.highlightWarmth, 0.04, 0.18)
                + 12.0 * ramp(orangeW + yellowW, 0.18, 0.45)
                - 16.0 * ramp(-a.warmthIndex, 0.04, 0.16)

        case "film-black-mist":
            rawScore = 46.0
                + 20.0 * ramp(a.clipHigh, 0.015, 0.08) * ramp(a.darkRatio, 0.30, 0.60)
                + 14.0 * ramp(a.p95, 0.85, 0.98)
                + 10.0 * (a.hasPortrait ? 1.0 : 0.0)
                - 14.0 * ramp(0.65 - a.p95, 0.0, 0.20)

        case "film-mono":
            rawScore = 44.0
                + 22.0 * ramp(a.spread, 0.68, 0.90)
                + 16.0 * ramp(0.20 - a.meanSat, 0.0, 0.12)
                + 12.0 * ramp(a.darkRatio, 0.40, 0.65)
                - 14.0 * ramp(a.meanSat, 0.35, 0.55)

        default: // auto.natural
            rawScore = 62.0
                + 12.0 * ramp(0.36 - a.p50, 0.0, 0.16)
                + 12.0 * ramp(a.p50 - 0.62, 0.0, 0.16)
        }

        return clamp(rawScore, 0.0, 100.0)
    }

    private static func dynamicReasonBadge(
        for template: SmartStyleTemplate,
        analysis: PhotoAnalysisProfile
    ) -> String {
        if template.id == dramaticLightStyleID && analysis.detectedKey == .dramaticLight {
            return "强光影首推"
        }
        if template.id == "film-portra" && analysis.hasPortrait {
            return "人像肤色适配"
        }
        if template.id == naturalStyleID &&
            (analysis.detectedKey == .flatUnderexposed || analysis.detectedKey == .overexposed) {
            return "精准纠偏"
        }
        return template.reasonBadge
    }

    // MARK: - Stage 3: BaseCorrection + StyleTemplate * AdaptiveGuard

    private static func synthesizeSettings(
        analysis a: PhotoAnalysisProfile,
        template: SmartStyleTemplate,
        base: EditSettings
    ) -> EditSettings {
        let tone = template.targetTone
        let guardRules = template.guardRules
        let style = template.baseSettings

        // 1. Exposure normalization towards the template's expected tonal key.
        var baseEV = clamp((tone.targetP50 - a.p50) * 1.45, -0.75, 0.85)
        if a.p95 > 0.86 || a.clipHigh > 0.03 {
            baseEV = min(baseEV, 0.10)
        }
        if a.p95 > 0.93 || a.clipHigh > 0.06 {
            baseEV = min(baseEV, 0.0)
        }
        baseEV = (baseEV * 20.0).rounded() / 20.0

        // 2. Highlight recovery paired with proportional Whites lift for clarity.
        var baseHighlights = 0.0
        if a.p95 > 0.78 || a.clipHigh > 0.015 {
            let rawHL = max(0.0, a.p95 - 0.78) * 200.0 + max(0.0, a.clipHigh - 0.015) * 280.0
            baseHighlights = -clamp(rawHL * tone.highlightRecoveryBias, 10.0, 65.0)
        }

        var baseWhites = 0.0
        if baseHighlights < -20.0 {
            baseWhites = clamp((-baseHighlights - 20.0) * 0.30, 0.0, 15.0)
        } else if a.p95 < 0.74 {
            baseWhites = clamp((0.80 - a.p95) * 65.0, 0.0, 22.0)
        }

        // 3. Separate Shadow recovery (underexposed) vs. Black crush (hazy darks).
        var baseShadows = 0.0
        if tone.allowShadowLift && a.p05 < 0.06 && a.p50 < 0.36 && a.p95 < 0.76 {
            baseShadows = clamp((0.36 - a.p50) * 90.0 + (0.06 - a.p05) * 150.0, 8.0, 32.0)
        }

        var baseBlacks = 0.0
        if tone.allowBlackCrush && a.p05 > 0.05 {
            baseBlacks = -clamp((a.p05 - 0.03) * 240.0, 8.0, 36.0)
        }

        // 4. Adaptive chroma guard: dull originals get global lift; vivid originals attenuate boosts.
        let satGuard = 1.0 - (1.0 - guardRules.maxSatBoostWhenVivid) * ramp(a.meanSat, 0.24, 0.42)
        var adjVib = style.vibrance > 0 ? style.vibrance * satGuard : style.vibrance
        let adjSat = style.saturation > 0 ? style.saturation * satGuard : style.saturation

        if !template.isMonochrome && a.meanSat < 0.22 {
            adjVib += clamp((0.22 - a.meanSat) * 80.0, 4.0, 10.0)
        }

        // 5. Local HSL outlier cleanup (reign in distracting high-chroma patches & cyan shadow cast).
        var finalHSL = style.hsl
        if guardRules.cleanOutlierHSL && !template.isMonochrome {
            let allBands = HSLBand.allCases
            for (idx, band) in allBands.enumerated() where idx < a.bandPeakSat.count && idx < a.bandWeights.count {
                if a.bandPeakSat[idx] > 0.72 && a.bandWeights[idx] < 0.25 {
                    let skinFactor = (guardRules.protectSkinTone && band == .orange) ? 0.4 : 1.0
                    let deltaSat = clamp((a.bandPeakSat[idx] - 0.72) * 55.0 * skinFactor, 4.0, 16.0)
                    var current = finalHSL[band]
                    current.saturation = clamp(current.saturation - deltaSat, -100.0, 100.0)
                    finalHSL[band] = current
                }
            }

            if a.aquaShadowRatio > 0.12 && template.id == dramaticLightStyleID {
                var aqua = finalHSL[.aqua]
                aqua.hue = clamp(aqua.hue + 12.0, -100.0, 100.0)
                finalHSL[.aqua] = aqua

                var blue = finalHSL[.blue]
                blue.saturation = clamp(blue.saturation - 10.0, -100.0, 100.0)
                blue.luminance = clamp(blue.luminance - 8.0, -100.0, 100.0)
                finalHSL[.blue] = blue
            }
        }

        let flatContrastBoost = a.spread < 0.58 ? 6.0 : 0.0

        // Start from style settings, preserve geometry/WB/masks/detail/lens from `base`.
        var result = style
        result.crop = base.crop
        result.temperature = base.temperature
        result.tint = base.tint
        result.masks = base.masks
        result.detail = base.detail
        result.lensCorrection = base.lensCorrection
        result.lensProfileID = base.lensProfileID
        result.removeChromaticAberration = base.removeChromaticAberration
        result.lensDistortionAmount = base.lensDistortionAmount
        result.lensVignettingAmount = base.lensVignettingAmount
        result.pointColorSwatches = base.pointColorSwatches

        result.exposure = clamp(base.exposure + baseEV + style.exposure, -1.50, 1.50)
        result.contrast = clamp(style.contrast + flatContrastBoost, -30.0, 40.0).rounded()
        result.highlights = clamp(baseHighlights + style.highlights, -85.0, 40.0).rounded()
        result.shadows = clamp(baseShadows + style.shadows, -35.0, 50.0).rounded()
        result.whites = clamp(baseWhites + style.whites, -35.0, 35.0).rounded()
        result.blacks = clamp(baseBlacks + style.blacks, -60.0, 35.0).rounded()
        result.vibrance = clamp(adjVib, -25.0, 30.0).rounded()
        result.saturation = template.isMonochrome ? -100.0 : clamp(adjSat, -35.0, 25.0).rounded()
        result.hsl = finalHSL

        return result
    }

    // MARK: - Built-in 8 Style Templates

    public static func builtInTemplates() -> [SmartStyleTemplate] {
        var naturalSettings = EditSettings()
        naturalSettings.contrast = 8
        naturalSettings.vibrance = 8

        let naturalTemplate = SmartStyleTemplate(
            id: naturalStyleID,
            name: "自然还原",
            subtitle: "Natural",
            reasonBadge: "通透基准",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.45,
                allowShadowLift: true,
                allowBlackCrush: true,
                highlightRecoveryBias: 1.0
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.35,
                protectSkinTone: true,
                cleanOutlierHSL: false
            ),
            baseSettings: naturalSettings,
            isMonochrome: false
        )

        var dramaticSettings = EditSettings()
        dramaticSettings.contrast = 10
        dramaticSettings.whites = 10
        dramaticSettings.blacks = -20
        dramaticSettings.vibrance = 12
        dramaticSettings.toneCurve = ToneCurve(
            points: [
                CurvePoint(x: 0.0, y: 0.012),
                CurvePoint(x: 0.25, y: 0.215),
                CurvePoint(x: 0.50, y: 0.50),
                CurvePoint(x: 0.75, y: 0.775),
                CurvePoint(x: 1.0, y: 0.988),
            ],
            redPoints: [
                CurvePoint(x: 0.0, y: 0.0),
                CurvePoint(x: 0.50, y: 0.505),
                CurvePoint(x: 0.75, y: 0.77),
                CurvePoint(x: 1.0, y: 1.0),
            ],
            bluePoints: [
                CurvePoint(x: 0.0, y: 0.012),
                CurvePoint(x: 0.25, y: 0.27),
                CurvePoint(x: 0.75, y: 0.735),
                CurvePoint(x: 1.0, y: 0.98),
            ],
            refineSaturation: 85.0
        )

        let dramaticLightTemplate = SmartStyleTemplate(
            id: dramaticLightStyleID,
            name: "光影对比",
            subtitle: "Light & Shadow",
            reasonBadge: "明暗冷暖",
            targetTone: AutoStyleToneTarget(
                targetP50: 0.36,
                allowShadowLift: false,
                allowBlackCrush: true,
                highlightRecoveryBias: 1.1
            ),
            guardRules: AutoStyleGuardRules(
                maxSatBoostWhenVivid: 0.30,
                protectSkinTone: false,
                cleanOutlierHSL: true
            ),
            baseSettings: dramaticSettings,
            isMonochrome: false
        )

        var list: [SmartStyleTemplate] = [naturalTemplate, dramaticLightTemplate]

        if let airyJP = PresetLibrary.preset(withID: "film-airy-jp") {
            list.append(SmartStyleTemplate(
                id: airyJP.id,
                name: airyJP.name,
                subtitle: "Airy JP",
                reasonBadge: "轻盈通透",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.55,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.85
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.40,
                    protectSkinTone: true,
                    cleanOutlierHSL: false
                ),
                baseSettings: airyJP.settings,
                isMonochrome: false
            ))
        }

        if let classicNC = PresetLibrary.preset(withID: "film-classic-nc") {
            list.append(SmartStyleTemplate(
                id: classicNC.id,
                name: classicNC.name,
                subtitle: "Classic Neg",
                reasonBadge: "街头胶片",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.42,
                    allowShadowLift: false,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.0
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.30,
                    protectSkinTone: false,
                    cleanOutlierHSL: true
                ),
                baseSettings: classicNC.settings,
                isMonochrome: false
            ))
        }

        if let portra = PresetLibrary.preset(withID: "film-portra") {
            list.append(SmartStyleTemplate(
                id: portra.id,
                name: portra.name,
                subtitle: "Portra 400",
                reasonBadge: "柔和肤色",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.48,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.90
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.35,
                    protectSkinTone: true,
                    cleanOutlierHSL: true
                ),
                baseSettings: portra.settings,
                isMonochrome: false
            ))
        }

        if let nostalgic = PresetLibrary.preset(withID: "film-nostalgic-nn") {
            list.append(SmartStyleTemplate(
                id: nostalgic.id,
                name: nostalgic.name,
                subtitle: "Nostalgic Neg",
                reasonBadge: "暖调氛围",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.43,
                    allowShadowLift: true,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.0
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.30,
                    protectSkinTone: true,
                    cleanOutlierHSL: true
                ),
                baseSettings: nostalgic.settings,
                isMonochrome: false
            ))
        }

        if let blackMist = PresetLibrary.preset(withID: "film-black-mist") {
            list.append(SmartStyleTemplate(
                id: blackMist.id,
                name: blackMist.name,
                subtitle: "Black Mist",
                reasonBadge: "柔光光晕",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.44,
                    allowShadowLift: true,
                    allowBlackCrush: false,
                    highlightRecoveryBias: 0.75
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.40,
                    protectSkinTone: true,
                    cleanOutlierHSL: false
                ),
                baseSettings: blackMist.settings,
                isMonochrome: false
            ))
        }

        if let mono = PresetLibrary.preset(withID: "film-mono") {
            list.append(SmartStyleTemplate(
                id: mono.id,
                name: mono.name,
                subtitle: "Classic B&W",
                reasonBadge: "纯粹光影",
                targetTone: AutoStyleToneTarget(
                    targetP50: 0.40,
                    allowShadowLift: false,
                    allowBlackCrush: true,
                    highlightRecoveryBias: 1.05
                ),
                guardRules: AutoStyleGuardRules(
                    maxSatBoostWhenVivid: 0.0,
                    protectSkinTone: false,
                    cleanOutlierHSL: false
                ),
                baseSettings: mono.settings,
                isMonochrome: true
            ))
        }

        return list
    }

    // MARK: - Math Helpers

    private static func hueBandIndex(hueDegrees h: Double) -> Int {
        switch h {
        case 0..<18, 342...360: return 0
        case 18..<45: return 1
        case 45..<75: return 2
        case 75..<155: return 3
        case 155..<200: return 4
        case 200..<255: return 5
        case 255..<295: return 6
        default: return 7
        }
    }

    private static func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        guard abs(hi - lo) > 1e-6 else { return x >= hi ? 1.0 : 0.0 }
        return clamp((x - lo) / (hi - lo), 0.0, 1.0)
    }

    private static func clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(x, lo), hi)
    }
}
