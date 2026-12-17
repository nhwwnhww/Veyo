import Foundation

public enum PresetLibrary {
    public static let filmCategory = "Film"

    public static let builtIn: [Preset] = {
        // MARK: - Modern Film Presets (6)

        var airyJP = EditSettings()
        airyJP.exposure = 0.22
        airyJP.contrast = -10
        airyJP.highlights = -26
        airyJP.shadows = 30
        airyJP.whites = 8
        airyJP.blacks = 10
        airyJP.clarity = -8
        airyJP.vibrance = 8
        airyJP.saturation = -6
        airyJP.bloomAmount = 10
        airyJP.hsl[.green] = HSLAdjustment(hue: 10, saturation: -18, luminance: 10)
        airyJP.hsl[.aqua] = HSLAdjustment(hue: -4, saturation: 12, luminance: 8)
        airyJP.hsl[.blue] = HSLAdjustment(hue: -10, saturation: -10, luminance: 12)
        airyJP.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 205, saturation: 8, luminance: 3),
            midtones: ColorWheelSettings(hue: 195, saturation: 4, luminance: 2),
            highlights: ColorWheelSettings(hue: 45, saturation: 5, luminance: 0),
            blending: 65,
            balance: 10
        )
        airyJP.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.04),
            CurvePoint(x: 0.25, y: 0.27),
            CurvePoint(x: 0.75, y: 0.78),
            CurvePoint(x: 1.0, y: 0.98),
        ])

        var classicNC = EditSettings()
        classicNC.contrast = 20
        classicNC.highlights = -22
        classicNC.shadows = 12
        classicNC.whites = 10
        classicNC.blacks = -14
        classicNC.clarity = 10
        classicNC.vibrance = -4
        classicNC.saturation = -10
        classicNC.grainAmount = 18
        classicNC.hsl[.red] = HSLAdjustment(hue: -4, saturation: 10, luminance: -6)
        classicNC.hsl[.orange] = HSLAdjustment(hue: -6, saturation: -8, luminance: 6)
        classicNC.hsl[.yellow] = HSLAdjustment(hue: -10, saturation: -16, luminance: -4)
        classicNC.hsl[.green] = HSLAdjustment(hue: 18, saturation: -24, luminance: -12)
        classicNC.hsl[.blue] = HSLAdjustment(hue: -8, saturation: -12, luminance: -8)
        classicNC.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 165, saturation: 12, luminance: -4),
            midtones: ColorWheelSettings(hue: 35, saturation: 6, luminance: 0),
            highlights: ColorWheelSettings(hue: 32, saturation: 8, luminance: 0),
            blending: 55,
            balance: -8
        )
        classicNC.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.02),
            CurvePoint(x: 0.25, y: 0.21),
            CurvePoint(x: 0.50, y: 0.50),
            CurvePoint(x: 0.75, y: 0.78),
            CurvePoint(x: 1.0, y: 0.96),
        ])

        var portra = EditSettings()
        portra.exposure = 0.12
        portra.contrast = 6
        portra.highlights = -30
        portra.shadows = 26
        portra.whites = 6
        portra.blacks = 4
        portra.texture = -8
        portra.clarity = -6
        portra.vibrance = 10
        portra.saturation = -4
        portra.grainAmount = 14
        portra.hsl[.red] = HSLAdjustment(hue: 4, saturation: 6, luminance: 4)
        portra.hsl[.orange] = HSLAdjustment(hue: 2, saturation: 8, luminance: 10)
        portra.hsl[.yellow] = HSLAdjustment(hue: -6, saturation: -10, luminance: 6)
        portra.hsl[.green] = HSLAdjustment(hue: 8, saturation: -18, luminance: -4)
        portra.hsl[.blue] = HSLAdjustment(hue: -6, saturation: -12, luminance: 6)
        portra.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 195, saturation: 6, luminance: 2),
            midtones: ColorWheelSettings(hue: 36, saturation: 8, luminance: 2),
            highlights: ColorWheelSettings(hue: 42, saturation: 7, luminance: 0),
            blending: 65,
            balance: 12
        )

        var nostalgicNN = EditSettings()
        nostalgicNN.contrast = 10
        nostalgicNN.highlights = -22
        nostalgicNN.shadows = 16
        nostalgicNN.whites = 6
        nostalgicNN.blacks = 4
        nostalgicNN.clarity = 2
        nostalgicNN.vibrance = 8
        nostalgicNN.saturation = -6
        nostalgicNN.grainAmount = 16
        nostalgicNN.vignetteAmount = -8
        nostalgicNN.hsl[.red] = HSLAdjustment(hue: 4, saturation: 8, luminance: -2)
        nostalgicNN.hsl[.orange] = HSLAdjustment(hue: -2, saturation: 8, luminance: 6)
        nostalgicNN.hsl[.yellow] = HSLAdjustment(hue: -8, saturation: 4, luminance: -2)
        nostalgicNN.hsl[.green] = HSLAdjustment(hue: -10, saturation: -16, luminance: -6)
        nostalgicNN.hsl[.blue] = HSLAdjustment(hue: -8, saturation: -14, luminance: -4)
        nostalgicNN.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 210, saturation: 5, luminance: 0),
            midtones: ColorWheelSettings(hue: 34, saturation: 6, luminance: 0),
            highlights: ColorWheelSettings(hue: 42, saturation: 10, luminance: 0),
            blending: 60,
            balance: 10
        )
        nostalgicNN.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.03),
            CurvePoint(x: 0.25, y: 0.24),
            CurvePoint(x: 0.50, y: 0.50),
            CurvePoint(x: 0.75, y: 0.76),
            CurvePoint(x: 1.0, y: 0.96),
        ])

        var blackMistBloom = EditSettings()
        blackMistBloom.contrast = 6
        blackMistBloom.highlights = -18
        blackMistBloom.shadows = 14
        blackMistBloom.blacks = 3
        blackMistBloom.clarity = -8
        blackMistBloom.vibrance = 6
        blackMistBloom.saturation = -4
        blackMistBloom.bloomAmount = 32
        blackMistBloom.grainAmount = 12
        blackMistBloom.vignetteAmount = -8
        blackMistBloom.colorGrading = ColorGradingSettings(
            shadows: ColorWheelSettings(hue: 215, saturation: 6, luminance: 1),
            midtones: .default,
            highlights: ColorWheelSettings(hue: 40, saturation: 8, luminance: 0),
            blending: 70,
            balance: 8
        )

        var filmMono = EditSettings()
        filmMono.saturation = -100
        filmMono.contrast = 28
        filmMono.highlights = -20
        filmMono.shadows = 18
        filmMono.whites = 14
        filmMono.blacks = -16
        filmMono.clarity = 16
        filmMono.grainAmount = 26
        filmMono.vignetteAmount = -14
        filmMono.toneCurve = ToneCurve(points: [
            CurvePoint(x: 0.0, y: 0.03),
            CurvePoint(x: 0.25, y: 0.20),
            CurvePoint(x: 0.50, y: 0.50),
            CurvePoint(x: 0.75, y: 0.80),
            CurvePoint(x: 1.0, y: 0.97),
        ])

        return [
            Preset(id: "film-airy-jp", name: "日系空气", category: filmCategory, settings: airyJP),
            Preset(id: "film-classic-nc", name: "富士经典 NC", category: filmCategory, settings: classicNC),
            Preset(id: "film-portra", name: "柯达人像 Portra", category: filmCategory, settings: portra),
            Preset(id: "film-nostalgic-nn", name: "怀旧琥珀 NN", category: filmCategory, settings: nostalgicNN),
            Preset(id: "film-black-mist", name: "黑柔朦胧 Bloom", category: filmCategory, settings: blackMistBloom),
            Preset(id: "film-mono", name: "胶片黑白", category: filmCategory, settings: filmMono),
        ]
    }()

    public static var filmPresets: [Preset] {
        builtIn
    }

    public static func preset(withID id: String) -> Preset? {
        builtIn.first { $0.id == id }
    }

    /// Applies `preset` on top of `base` with a smooth `0.0...1.0` intensity blend,
    /// preserving geometry (`crop`), white balance (`temperature`, `tint`), local `masks`,
    /// `detail`, and lens correction profile settings.
    public static func apply(_ preset: Preset, to base: EditSettings, intensity: Double = 1.0) -> EditSettings {
        let t = min(1.0, max(0.0, intensity))
        guard t > 1e-6 else { return base }

        let target = preset.settings
        if t >= 1.0 - 1e-6 {
            var result = target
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
            return result
        }

        var result = base
        result.exposure = lerp(base.exposure, target.exposure, t)
        result.contrast = lerp(base.contrast, target.contrast, t)
        result.highlights = lerp(base.highlights, target.highlights, t)
        result.shadows = lerp(base.shadows, target.shadows, t)
        result.whites = lerp(base.whites, target.whites, t)
        result.blacks = lerp(base.blacks, target.blacks, t)
        result.texture = lerp(base.texture, target.texture, t)
        result.clarity = lerp(base.clarity, target.clarity, t)
        result.dehaze = lerp(base.dehaze, target.dehaze, t)
        result.vibrance = lerp(base.vibrance, target.vibrance, t)
        result.saturation = lerp(base.saturation, target.saturation, t)
        result.vignetteAmount = lerp(base.vignetteAmount, target.vignetteAmount, t)
        result.grainAmount = lerp(base.grainAmount, target.grainAmount, t)
        result.bloomAmount = lerp(base.bloomAmount, target.bloomAmount, t)

        // Blend HSL across all 8 bands
        var blendedHSL = HSLAdjustments()
        for band in HSLBand.allCases {
            let a = base.hsl[band]
            let b = target.hsl[band]
            blendedHSL[band] = HSLAdjustment(
                hue: lerp(a.hue, b.hue, t),
                saturation: lerp(a.saturation, b.saturation, t),
                luminance: lerp(a.luminance, b.luminance, t)
            )
        }
        result.hsl = blendedHSL

        // Blend Color Grading
        result.colorGrading = blendColorGrading(base.colorGrading, target.colorGrading, t: t)

        // Blend Tone Curve
        result.toneCurve = blendToneCurve(base.toneCurve, target.toneCurve, t: t)

        return result
    }

    /// Highlight-preserving Smart Enhance driven by the active photo's luminance histogram.
    /// Lifts underexposed shadows/midtones and adds gentle micro-contrast + vibrance
    /// while actively protecting highlights from clipping.
    public static func smartEnhance(base: EditSettings, histogram: Histogram?) -> EditSettings {
        var result = base

        guard let histogram, histogram.luminance.count == 256 else {
            // Sensible highlight-safe fallback if histogram isn't ready yet
            result.contrast = 14
            result.highlights = -24
            result.shadows = 22
            result.whites = 8
            result.blacks = -10
            result.clarity = 10
            result.vibrance = 12
            return result
        }

        let bins = histogram.luminance
        var totalWeight = 0.0
        var weightedSum = 0.0
        var darkWeight = 0.0
        var brightWeight = 0.0

        for i in 0..<256 {
            let w = Double(max(0, bins[i]))
            totalWeight += w
            let x = Double(i) / 255.0
            weightedSum += w * x
            if i < 64 {
                darkWeight += w
            } else if i >= 192 {
                brightWeight += w
            }
        }

        guard totalWeight > 1e-6 else {
            result.contrast = 14
            result.highlights = -24
            result.shadows = 22
            result.whites = 8
            result.blacks = -10
            result.clarity = 10
            result.vibrance = 12
            return result
        }

        let meanLum = weightedSum / totalWeight
        let darkFraction = darkWeight / totalWeight
        let brightFraction = brightWeight / totalWeight

        // 1. Exposure: gently lift underexposed frames only when highlights have headroom
        var exposureDelta = 0.0
        if meanLum < 0.44 && !histogram.highlightsClipped && brightFraction < 0.14 {
            exposureDelta = min(0.55, (0.46 - meanLum) * 1.45)
        } else if histogram.highlightsClipped || meanLum > 0.68 {
            exposureDelta = -min(0.35, max(0.12, (meanLum - 0.60) * 1.1))
        }
        result.exposure = (min(1.5, max(-1.5, base.exposure + exposureDelta)) * 100.0).rounded() / 100.0

        // 2. Highlight protection: stronger recovery when bright pixels or clipping exist
        let highlightPull: Double
        if histogram.highlightsClipped {
            highlightPull = -46
        } else if brightFraction > 0.22 {
            highlightPull = -36
        } else if brightFraction > 0.10 {
            highlightPull = -26
        } else {
            highlightPull = -18
        }
        result.highlights = min(base.highlights, highlightPull)

        // 3. Shadow recovery proportional to dark pixel density
        let shadowLift = min(44.0, max(16.0, (14.0 + darkFraction * 55.0).rounded()))
        result.shadows = max(base.shadows, shadowLift)

        // 4. Midtone contrast, whites/blacks anchor, clarity & vibrance
        let isFlat = darkFraction < 0.12 && brightFraction < 0.12
        result.contrast = isFlat ? 18 : 12
        result.whites = histogram.highlightsClipped ? 0 : (brightFraction < 0.08 ? 14 : 8)
        result.blacks = histogram.shadowsClipped ? 0 : -10
        result.clarity = 10
        result.vibrance = 14

        return result
    }

    // MARK: - Interpolation Helpers

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }

    private static func blendColorWheel(_ a: ColorWheelSettings, _ b: ColorWheelSettings, t: Double) -> ColorWheelSettings {
        if !a.hasActiveEffect && !b.hasActiveEffect {
            return a
        }
        // Blend in polar Cartesian vector space so hue wraps smoothly around 0°/360°
        let radA = a.hue * Double.pi / 180.0
        let radB = b.hue * Double.pi / 180.0
        let satA = a.isEnabled ? a.saturation : 0.0
        let satB = b.isEnabled ? b.saturation : 0.0
        let x = lerp(cos(radA) * satA, cos(radB) * satB, t)
        let y = lerp(sin(radA) * satA, sin(radB) * satB, t)
        let blendedSat = min(100.0, hypot(x, y))
        var blendedHue = atan2(y, x) * 180.0 / Double.pi
        if blendedHue < 0 { blendedHue += 360.0 }
        let lumA = a.isEnabled ? a.luminance : 0.0
        let lumB = b.isEnabled ? b.luminance : 0.0
        return ColorWheelSettings(
            hue: blendedSat > 1e-4 ? blendedHue : b.hue,
            saturation: blendedSat,
            luminance: lerp(lumA, lumB, t),
            isEnabled: true
        )
    }

    private static func blendColorGrading(_ a: ColorGradingSettings, _ b: ColorGradingSettings, t: Double) -> ColorGradingSettings {
        if !a.hasActiveEffect && !b.hasActiveEffect {
            return a
        }
        return ColorGradingSettings(
            isEnabled: true,
            shadows: blendColorWheel(a.shadows, b.shadows, t: t),
            midtones: blendColorWheel(a.midtones, b.midtones, t: t),
            highlights: blendColorWheel(a.highlights, b.highlights, t: t),
            global: blendColorWheel(a.global, b.global, t: t),
            blending: lerp(a.blending, b.blending, t),
            balance: lerp(a.balance, b.balance, t)
        )
    }

    private static func blendCurvePoints(_ a: [CurvePoint], _ b: [CurvePoint], t: Double) -> [CurvePoint] {
        let aLinear = ToneCurve.isChannelLinear(a)
        let bLinear = ToneCurve.isChannelLinear(b)
        if aLinear && bLinear {
            return ToneCurve.linearPoints
        }
        let sourceA = a.isEmpty ? ToneCurve.linearPoints : a
        let sourceB = b.isEmpty ? ToneCurve.linearPoints : b

        // Collect union of unique x knots (sorted, deduplicated within 0.01)
        var rawXs: [Double] = [0.0, 1.0]
        rawXs.append(contentsOf: sourceA.map(\.x))
        rawXs.append(contentsOf: sourceB.map(\.x))
        rawXs.sort()

        var xs: [Double] = []
        for x in rawXs {
            let clamped = min(1.0, max(0.0, x))
            if let last = xs.last, abs(clamped - last) < 0.01 {
                continue
            }
            xs.append(clamped)
        }
        if xs.last != 1.0 {
            xs.append(1.0)
        }

        let ysA = ToneCurveLUT.evaluateCurve(sourceA, at: xs)
        let ysB = ToneCurveLUT.evaluateCurve(sourceB, at: xs)
        return zip(xs, zip(ysA, ysB)).map { x, pair in
            CurvePoint(x: x, y: min(1.0, max(0.0, lerp(pair.0, pair.1, t))))
        }
    }

    private static func blendToneCurve(_ a: ToneCurve, _ b: ToneCurve, t: Double) -> ToneCurve {
        if a.isLinear && b.isLinear {
            return a
        }
        let pa = a.parametric
        let pb = b.parametric
        let blendedParametric = ParametricCurveSettings(
            highlights: lerp(pa.highlights, pb.highlights, t),
            lights: lerp(pa.lights, pb.lights, t),
            darks: lerp(pa.darks, pb.darks, t),
            shadows: lerp(pa.shadows, pb.shadows, t),
            shadowSplit: lerp(pa.shadowSplit, pb.shadowSplit, t),
            midtoneSplit: lerp(pa.midtoneSplit, pb.midtoneSplit, t),
            highlightSplit: lerp(pa.highlightSplit, pb.highlightSplit, t)
        )
        return ToneCurve(
            points: blendCurvePoints(a.points, b.points, t: t),
            redPoints: blendCurvePoints(a.redPoints, b.redPoints, t: t),
            greenPoints: blendCurvePoints(a.greenPoints, b.greenPoints, t: t),
            bluePoints: blendCurvePoints(a.bluePoints, b.bluePoints, t: t),
            parametric: blendedParametric,
            refineSaturation: lerp(a.refineSaturation, b.refineSaturation, t),
            isEnabled: a.isEnabled || b.isEnabled
        )
    }
}
