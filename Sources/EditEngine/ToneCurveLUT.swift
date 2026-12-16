import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

public enum ToneCurveLUT {
    public static let standardEntries = 256

    /// Evaluates monotone cubic Hermite interpolation (Fritsch-Carlson) for sorted points in [0, 1].
    public static func evaluateCurve(_ points: [CurvePoint], at xValues: [Double]) -> [Double] {
        let sorted = sanitizePoints(points)
        guard sorted.count >= 2 else {
            return xValues.map { min(1, max(0, $0)) }
        }

        let n = sorted.count
        var secants = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            let dx = sorted[k + 1].x - sorted[k].x
            secants[k] = dx > 1e-9 ? (sorted[k + 1].y - sorted[k].y) / dx : 0
        }

        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]

        if n > 2 {
            for k in 1..<(n - 1) {
                let d0 = secants[k - 1]
                let d1 = secants[k]
                if d0 * d1 <= 0 {
                    tangents[k] = 0
                } else {
                    tangents[k] = 0.5 * (d0 + d1)
                }
            }
        }

        for k in 0..<(n - 1) {
            let dk = secants[k]
            if abs(dk) < 1e-12 {
                tangents[k] = 0
                tangents[k + 1] = 0
            } else {
                let a = tangents[k] / dk
                let b = tangents[k + 1] / dk
                let sq = a * a + b * b
                if sq > 9.0 {
                    let tau = 3.0 / sqrt(sq)
                    tangents[k] = tau * a * dk
                    tangents[k + 1] = tau * b * dk
                }
            }
        }

        var results = [Double]()
        results.reserveCapacity(xValues.count)

        for rawX in xValues {
            let x = min(1.0, max(0.0, rawX))
            if x <= sorted[0].x {
                results.append(min(1.0, max(0.0, sorted[0].y)))
                continue
            }
            if x >= sorted[n - 1].x {
                results.append(min(1.0, max(0.0, sorted[n - 1].y)))
                continue
            }

            // Binary search for segment
            var lo = 0
            var hi = n - 2
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if sorted[mid].x <= x {
                    lo = mid
                } else {
                    hi = mid - 1
                }
            }

            let x0 = sorted[lo].x
            let x1 = sorted[lo + 1].x
            let h = x1 - x0
            if h < 1e-9 {
                results.append(min(1.0, max(0.0, sorted[lo].y)))
                continue
            }

            let t = (x - x0) / h
            let t2 = t * t
            let t3 = t2 * t

            let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
            let h10 = t3 - 2.0 * t2 + t
            let h01 = -2.0 * t3 + 3.0 * t2
            let h11 = t3 - t2

            let y = h00 * sorted[lo].y
                + h10 * h * tangents[lo]
                + h01 * sorted[lo + 1].y
                + h11 * h * tangents[lo + 1]

            results.append(min(1.0, max(0.0, y)))
        }

        return results
    }

    public static func sanitizePoints(_ points: [CurvePoint]) -> [CurvePoint] {
        guard !points.isEmpty else {
            return ToneCurve.linearPoints
        }
        let clamped = points
            .map { CurvePoint(x: min(1.0, max(0.0, $0.x)), y: min(1.0, max(0.0, $0.y))) }
            .sorted { $0.x < $1.x }

        var deduped: [CurvePoint] = []
        deduped.reserveCapacity(clamped.count)
        for pt in clamped {
            if let last = deduped.last, abs(pt.x - last.x) < 1e-5 {
                deduped[deduped.count - 1] = pt
            } else {
                deduped.append(pt)
            }
        }
        return deduped.count >= 2 ? deduped : ToneCurve.linearPoints
    }

    /// Computes raised-cosine basis weights in `[0, 1]` for the four parametric curve regions.
    public static func parametricBasisWeights(
        at rawX: Double,
        parametric: ParametricCurveSettings
    ) -> (shadows: Double, darks: Double, lights: Double, highlights: Double) {
        let x = min(1.0, max(0.0, rawX))
        let (s1, s2, s3) = parametric.clampedSplits()
        let c0 = 0.5 * s1
        let c1 = 0.5 * (s1 + s2)
        let c2 = 0.5 * (s2 + s3)
        let c3 = 0.5 * (s3 + 1.0)

        return (
            shadows: raisedCosineBell(x, left: 0.0, center: c0, right: s2),
            darks: raisedCosineBell(x, left: 0.0, center: c1, right: s3),
            lights: raisedCosineBell(x, left: s1, center: c2, right: 1.0),
            highlights: raisedCosineBell(x, left: s2, center: c3, right: 1.0)
        )
    }

    private static func raisedCosineBell(_ x: Double, left: Double, center: Double, right: Double) -> Double {
        guard x > left && x < right else { return 0.0 }
        let u: Double
        if x <= center {
            let span = center - left
            guard span > 1e-9 else { return 0.0 }
            u = (x - left) / span
        } else {
            let span = right - center
            guard span > 1e-9 else { return 0.0 }
            u = (right - x) / span
        }
        let s = sin(0.5 * Double.pi * min(1.0, max(0.0, u)))
        return s * s
    }

    /// Evaluates the parametric curve in `[0, 1]` using smooth logit-shift basis functions with anchored endpoints.
    public static func evaluateParametricCurve(
        _ parametric: ParametricCurveSettings,
        at xValues: [Double]
    ) -> [Double] {
        guard parametric.hasActiveAdjustment else {
            return xValues.map { min(1.0, max(0.0, $0)) }
        }

        let p0 = min(1.0, max(-1.0, parametric.shadows / 100.0))
        let p1 = min(1.0, max(-1.0, parametric.darks / 100.0))
        let p2 = min(1.0, max(-1.0, parametric.lights / 100.0))
        let p3 = min(1.0, max(-1.0, parametric.highlights / 100.0))

        var rawY = [Double]()
        rawY.reserveCapacity(xValues.count)

        for rawX in xValues {
            let x = min(1.0, max(0.0, rawX))
            if x <= 1e-6 {
                rawY.append(0.0)
                continue
            }
            if x >= 1.0 - 1e-6 {
                rawY.append(1.0)
                continue
            }
            let w = parametricBasisWeights(at: x, parametric: parametric)
            let delta = p0 * 0.78 * w.shadows
                + p1 * 0.68 * w.darks
                + p2 * 0.68 * w.lights
                + p3 * 0.78 * w.highlights
            let logit = log(x / (1.0 - x))
            let y = 1.0 / (1.0 + exp(-(logit + delta)))
            rawY.append(min(1.0, max(0.0, y)))
        }

        // Enforce monotonicity when inputs are non-decreasing (e.g. LUT or curve sampling)
        let isSorted = zip(xValues, xValues.dropFirst()).allSatisfy { $0.0 <= $0.1 + 1e-12 }
        if isSorted, rawY.count > 1 {
            for i in 1..<rawY.count {
                if rawY[i] < rawY[i - 1] {
                    rawY[i] = rawY[i - 1]
                }
            }
        }
        return rawY
    }

    private static func buildBasicToneValues(settings: EditSettings, entries: Int) -> [Double] {
        let hasContrast = abs(settings.contrast) > 1e-6
        let hasWhites = abs(settings.whites) > 1e-6
        let hasBlacks = abs(settings.blacks) > 1e-6
        let hasHighlights = abs(settings.highlights) > 1e-6

        let b = settings.blacks / 100.0
        let w = settings.whites / 100.0
        let c = settings.contrast / 100.0
        let h = settings.highlights / 100.0

        var xs = [Double](repeating: 0, count: entries)
        for i in 0..<entries {
            var v = Double(i) / Double(max(1, entries - 1))

            // Blacks: affects deep shadows
            if hasBlacks {
                let weight = pow(1.0 - v, 2.5)
                v = min(1.0, max(0.0, v + b * 0.14 * weight))
            }

            // Whites: affects upper highlights
            if hasWhites {
                let weight = pow(v, 2.5)
                v = min(1.0, max(0.0, v + w * 0.16 * weight))
            }

            // Highlights (both positive boost & negative highlight recovery)
            if hasHighlights {
                if h > 0 {
                    let weight = v * v * (1.0 - 0.3 * v)
                    v = min(1.0, max(0.0, v + h * 0.18 * weight))
                } else {
                    let weight = v * v * (1.0 - 0.15 * v)
                    v = min(1.0, max(0.0, v + h * 0.18 * weight))
                }
            }

            // Contrast: symmetric S-curve around 0.5
            if hasContrast {
                if c > 0 {
                    let sCurve = 0.5 + 0.5 * sin(Double.pi * (v - 0.5))
                    v = v + c * 0.55 * (sCurve - v)
                } else {
                    v = v + (-c) * 0.45 * (0.5 - v)
                }
                v = min(1.0, max(0.0, v))
            }

            xs[i] = v
        }
        return xs
    }

    private static func makeFloatLUT(from doubles: [Double]) -> [Float] {
        doubles.map { Float(min(1.0, max(0.0, $0))) }
    }

    private static func makeIdentityFloatLUT(entries: Int) -> [Float] {
        let denom = Float(max(1, entries - 1))
        return (0..<entries).map { Float($0) / denom }
    }

    private static func computeSlopes(
        for lut: [Float],
        minSlope: Float,
        maxSlope: Float
    ) -> (bot: Float, top: Float) {
        let count = lut.count
        guard count >= 2 else { return (1.0, 1.0) }
        let denom = Float(count - 1)
        let topIdx = max(0, count - 9)
        let topSpan = Float(count - 1 - topIdx) / denom
        let botIdx = min(count - 1, 5)
        let botSpan = Float(botIdx) / denom
        let rawTop = topSpan > 1e-5 ? (lut[count - 1] - lut[topIdx]) / topSpan : 1.0
        let rawBot = botSpan > 1e-5 ? (lut[botIdx] - lut[0]) / botSpan : 1.0
        return (
            min(maxSlope, max(minSlope, rawBot)),
            min(maxSlope, max(minSlope, rawTop))
        )
    }

    /// Builds a multi-stage LUT pack for `WideGamutToneProcessor`:
    /// Stage 1: Basic tone + Parametric curve (`baseLUT`)
    /// Stage 2: RGB point curve + Refine Saturation (`rgbPointLUT`)
    /// Stage 3: Independent Red / Green / Blue channel point curves
    static func buildLUTPack(settings: EditSettings, entries: Int = 256) -> ToneCurveLUTPack? {
        let hasContrast = abs(settings.contrast) > 1e-6
        let hasWhites = abs(settings.whites) > 1e-6
        let hasBlacks = abs(settings.blacks) > 1e-6
        let hasHighlights = abs(settings.highlights) > 1e-6
        let hasBasic = hasContrast || hasWhites || hasBlacks || hasHighlights
        let hasParametric = settings.toneCurve.hasActiveParametricEffect
        let hasBase = hasBasic || hasParametric

        let hasRGBPoint = settings.toneCurve.hasActiveRGBPointCurve
        let hasRed = settings.toneCurve.isEnabled && !ToneCurve.isChannelLinear(settings.toneCurve.redPoints)
        let hasGreen = settings.toneCurve.isEnabled && !ToneCurve.isChannelLinear(settings.toneCurve.greenPoints)
        let hasBlue = settings.toneCurve.isEnabled && !ToneCurve.isChannelLinear(settings.toneCurve.bluePoints)

        var stageFlags: UInt32 = 0
        if hasBase { stageFlags |= 1 << 0 }
        if hasRGBPoint { stageFlags |= 1 << 1 }
        if hasRed { stageFlags |= 1 << 2 }
        if hasGreen { stageFlags |= 1 << 3 }
        if hasBlue { stageFlags |= 1 << 4 }

        guard stageFlags != 0 else {
            return nil
        }

        let identityLUT = makeIdentityFloatLUT(entries: entries)
        let uniformX = (0..<entries).map { Double($0) / Double(max(1, entries - 1)) }

        let baseLUT: [Float]
        if hasBase {
            let basicValues = hasBasic ? buildBasicToneValues(settings: settings, entries: entries) : uniformX
            let stage1Values = hasParametric
                ? evaluateParametricCurve(settings.toneCurve.parametric, at: basicValues)
                : basicValues
            baseLUT = makeFloatLUT(from: stage1Values)
        } else {
            baseLUT = identityLUT
        }

        let rgbPointLUT = hasRGBPoint
            ? makeFloatLUT(from: evaluateCurve(settings.toneCurve.points, at: uniformX))
            : identityLUT
        let redLUT = hasRed
            ? makeFloatLUT(from: evaluateCurve(settings.toneCurve.redPoints, at: uniformX))
            : identityLUT
        let greenLUT = hasGreen
            ? makeFloatLUT(from: evaluateCurve(settings.toneCurve.greenPoints, at: uniformX))
            : identityLUT
        let blueLUT = hasBlue
            ? makeFloatLUT(from: evaluateCurve(settings.toneCurve.bluePoints, at: uniformX))
            : identityLUT

        let baseSlopes = computeSlopes(for: baseLUT, minSlope: 0.25, maxSlope: 1.8)
        let rgbSlopes = computeSlopes(for: rgbPointLUT, minSlope: 0.15, maxSlope: 2.0)
        let rSlopes = computeSlopes(for: redLUT, minSlope: 0.15, maxSlope: 2.0)
        let gSlopes = computeSlopes(for: greenLUT, minSlope: 0.15, maxSlope: 2.0)
        let bSlopes = computeSlopes(for: blueLUT, minSlope: 0.15, maxSlope: 2.0)

        let refineWeight = Float(min(100.0, max(0.0, settings.toneCurve.refineSaturation)) / 100.0)

        return ToneCurveLUTPack(
            entries: entries,
            baseLUT: baseLUT,
            rgbPointLUT: rgbPointLUT,
            redLUT: redLUT,
            greenLUT: greenLUT,
            blueLUT: blueLUT,
            stageFlags: stageFlags,
            refineSaturationWeight: refineWeight,
            baseBotSlope: baseSlopes.bot,
            baseTopSlope: baseSlopes.top,
            rgbBotSlope: rgbSlopes.bot,
            rgbTopSlope: rgbSlopes.top,
            rBotSlope: rSlopes.bot,
            rTopSlope: rSlopes.top,
            gBotSlope: gSlopes.bot,
            gTopSlope: gSlopes.top,
            bBotSlope: bSlopes.bot,
            bTopSlope: bSlopes.top
        )
    }

    /// Builds a combined 256-entry 1D Float LUT buffer (`entries * MemoryLayout<Float>.size` bytes)
    /// in perceptual Display P3 space for `WideGamutToneProcessor`.
    /// Returns `nil` when all tone controls are identity.
    static func buildCombined1DLUTData(settings: EditSettings, entries: Int = 256) -> Data? {
        let hasContrast = abs(settings.contrast) > 1e-6
        let hasWhites = abs(settings.whites) > 1e-6
        let hasBlacks = abs(settings.blacks) > 1e-6
        let hasHighlights = abs(settings.highlights) > 1e-6
        let hasParametric = settings.toneCurve.hasActiveParametricEffect
        let hasUserCurve = settings.toneCurve.hasActiveRGBPointCurve

        guard hasContrast || hasWhites || hasBlacks || hasHighlights || hasParametric || hasUserCurve else {
            return nil
        }

        let uniformX = (0..<entries).map { Double($0) / Double(max(1, entries - 1)) }
        var xs = (hasContrast || hasWhites || hasBlacks || hasHighlights)
            ? buildBasicToneValues(settings: settings, entries: entries)
            : uniformX

        if hasParametric {
            xs = evaluateParametricCurve(settings.toneCurve.parametric, at: xs)
        }

        let finalValues: [Double]
        if hasUserCurve {
            finalValues = evaluateCurve(settings.toneCurve.points, at: xs)
        } else {
            finalValues = xs
        }

        var floats = [Float]()
        floats.reserveCapacity(entries)
        for val in finalValues {
            floats.append(Float(min(1.0, max(0.0, val))))
        }
        return floats.withUnsafeBytes { Data($0) }
    }

    /// Builds a combined 256-entry RGB curve data buffer.
    static func buildCombinedCurveData(settings: EditSettings, entries: Int = 256) -> Data? {
        guard let lut = buildCombined1DLUTData(settings: settings, entries: entries) else {
            return nil
        }
        let scalars: [Float] = lut.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var rgbFloats = [Float]()
        rgbFloats.reserveCapacity(scalars.count * 3)
        for f in scalars {
            rgbFloats.append(f)
            rgbFloats.append(f)
            rgbFloats.append(f)
        }
        return rgbFloats.withUnsafeBytes { Data($0) }
    }
}

internal struct ToneCurveLUTPack: Equatable, Sendable {
    let entries: Int
    let baseLUT: [Float]
    let rgbPointLUT: [Float]
    let redLUT: [Float]
    let greenLUT: [Float]
    let blueLUT: [Float]
    let stageFlags: UInt32
    let refineSaturationWeight: Float
    let baseBotSlope: Float
    let baseTopSlope: Float
    let rgbBotSlope: Float
    let rgbTopSlope: Float
    let rBotSlope: Float
    let rTopSlope: Float
    let gBotSlope: Float
    let gTopSlope: Float
    let bBotSlope: Float
    let bTopSlope: Float
    let stage12Buffer: Data
    let stage3Buffer: Data

    init(
        entries: Int = 256,
        baseLUT: [Float],
        rgbPointLUT: [Float],
        redLUT: [Float],
        greenLUT: [Float],
        blueLUT: [Float],
        stageFlags: UInt32,
        refineSaturationWeight: Float,
        baseBotSlope: Float,
        baseTopSlope: Float,
        rgbBotSlope: Float,
        rgbTopSlope: Float,
        rBotSlope: Float,
        rTopSlope: Float,
        gBotSlope: Float,
        gTopSlope: Float,
        bBotSlope: Float,
        bTopSlope: Float
    ) {
        self.entries = entries
        self.baseLUT = baseLUT
        self.rgbPointLUT = rgbPointLUT
        self.redLUT = redLUT
        self.greenLUT = greenLUT
        self.blueLUT = blueLUT
        self.stageFlags = stageFlags
        self.refineSaturationWeight = refineSaturationWeight
        self.baseBotSlope = baseBotSlope
        self.baseTopSlope = baseTopSlope
        self.rgbBotSlope = rgbBotSlope
        self.rgbTopSlope = rgbTopSlope
        self.rBotSlope = rBotSlope
        self.rTopSlope = rTopSlope
        self.gBotSlope = gBotSlope
        self.gTopSlope = gTopSlope
        self.bBotSlope = bBotSlope
        self.bTopSlope = bTopSlope

        var buf12 = [Float]()
        buf12.reserveCapacity(entries * 2)
        buf12.append(contentsOf: baseLUT)
        buf12.append(contentsOf: rgbPointLUT)
        self.stage12Buffer = buf12.withUnsafeBytes { Data($0) }

        var buf3 = [Float]()
        buf3.reserveCapacity(entries * 3)
        buf3.append(contentsOf: redLUT)
        buf3.append(contentsOf: greenLUT)
        buf3.append(contentsOf: blueLUT)
        self.stage3Buffer = buf3.withUnsafeBytes { Data($0) }
    }
}

/// Non-clamping wide-gamut Metal `.RGBAh` 1D tone processor operating in `extendedLinearDisplayP3`.
/// Evaluates the 256-entry perceptual Display P3 LUT stages over `[0, 1]` and smoothly continues negative
/// out-of-gamut channels and `> 1.0` extended highlight headroom without hard clipping at `1.0`.
internal enum WideGamutToneProcessor {
    static let lutEntries = 256

    static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? WideGamutToneCIKernel.computePipeline(for: device)
    }

    static func apply(
        to image: CIImage,
        lutData: Data,
        highlightRecovery: Double = 0.0
    ) -> CIImage {
        guard lutData.count == lutEntries * MemoryLayout<Float>.size else {
            return image
        }
        let baseLUT: [Float] = lutData.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let identity = (0..<lutEntries).map { Float($0) / Float(lutEntries - 1) }
        let count = baseLUT.count
        let rawTop = (baseLUT[count - 1] - baseLUT[max(0, count - 9)]) / (8.0 / Float(max(1, count - 1)))
        let rawBot = (baseLUT[min(count - 1, 5)] - baseLUT[0]) / (5.0 / Float(max(1, count - 1)))
        let pack = ToneCurveLUTPack(
            entries: lutEntries,
            baseLUT: baseLUT,
            rgbPointLUT: identity,
            redLUT: identity,
            greenLUT: identity,
            blueLUT: identity,
            stageFlags: 1,
            refineSaturationWeight: 1.0,
            baseBotSlope: min(1.8, max(0.25, rawBot)),
            baseTopSlope: min(1.8, max(0.25, rawTop)),
            rgbBotSlope: 1.0,
            rgbTopSlope: 1.0,
            rBotSlope: 1.0,
            rTopSlope: 1.0,
            gBotSlope: 1.0,
            gTopSlope: 1.0,
            bBotSlope: 1.0,
            bTopSlope: 1.0
        )
        return apply(to: image, lutPack: pack, highlightRecovery: highlightRecovery)
    }

    static func apply(
        to image: CIImage,
        lutPack: ToneCurveLUTPack,
        highlightRecovery: Double = 0.0
    ) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty,
              !extent.isInfinite,
              lutPack.stageFlags != 0,
              lutPack.stage12Buffer.count == lutEntries * 2 * MemoryLayout<Float>.size,
              lutPack.stage3Buffer.count == lutEntries * 3 * MemoryLayout<Float>.size else {
            return image
        }

        let clampedRecovery = max(0.0, min(1.0, highlightRecovery))
        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "lutPack": lutPack,
            "highlightRecovery": NSNumber(value: clampedRecovery),
        ]
        return ((try? WideGamutToneCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: extent)
    }
}

private struct WideGamutToneUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var stageFlags: UInt32
    var refineSaturation: Float
    var highlightRecovery: Float
    var pad0: Float
    var baseBotSlope: Float
    var baseTopSlope: Float
    var rgbBotSlope: Float
    var rgbTopSlope: Float
    var rBotSlope: Float
    var rTopSlope: Float
    var gBotSlope: Float
    var gTopSlope: Float
    var bBotSlope: Float
    var bTopSlope: Float
    var pad1: Float
    var pad2: Float
}

private final class WideGamutToneCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        outputRect
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let pack = arguments?["lutPack"] as? ToneCurveLUTPack,
              pack.stage12Buffer.count == WideGamutToneProcessor.lutEntries * 2 * MemoryLayout<Float>.size,
              pack.stage3Buffer.count == WideGamutToneProcessor.lutEntries * 3 * MemoryLayout<Float>.size else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region
        let highlightRecovery = Float((arguments?["highlightRecovery"] as? NSNumber)?.doubleValue ?? 0.0)

        var uniforms = WideGamutToneUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            stageFlags: pack.stageFlags,
            refineSaturation: pack.refineSaturationWeight,
            highlightRecovery: max(0.0, min(1.0, highlightRecovery)),
            pad0: 0.0,
            baseBotSlope: pack.baseBotSlope,
            baseTopSlope: pack.baseTopSlope,
            rgbBotSlope: pack.rgbBotSlope,
            rgbTopSlope: pack.rgbTopSlope,
            rBotSlope: pack.rBotSlope,
            rTopSlope: pack.rTopSlope,
            gBotSlope: pack.gBotSlope,
            gTopSlope: pack.gTopSlope,
            bBotSlope: pack.bBotSlope,
            bTopSlope: pack.bTopSlope,
            pad1: 0.0,
            pad2: 0.0
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<WideGamutToneUniforms>.stride, index: 0)
        pack.stage12Buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                encoder.setBytes(base, length: pack.stage12Buffer.count, index: 1)
            }
        }
        pack.stage3Buffer.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                encoder.setBytes(base, length: pack.stage3Buffer.count, index: 2)
            }
        }

        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: outTex.width, height: outTex.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1)
        )
        encoder.endEncoding()
    }

    fileprivate static func computePipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
        let key = ObjectIdentifier(device)
        lock.lock()
        if let cached = pipelinesByDevice[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let library = try device.makeLibrary(source: metalShaderSource, options: nil)
        guard let fn = library.makeFunction(name: "wideGamutToneKernel") else {
            throw NSError(domain: "RawLab.WideGamutTone", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function wideGamutToneKernel"
            ])
        }
        let state = try device.makeComputePipelineState(function: fn)

        lock.lock()
        pipelinesByDevice[key] = state
        lock.unlock()
        return state
    }

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct WideGamutToneUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 outputOrigin;
        float2 outputSize;
        uint stageFlags;
        float refineSaturation;
        float highlightRecovery;
        float pad0;
        float baseBotSlope;
        float baseTopSlope;
        float rgbBotSlope;
        float rgbTopSlope;
        float rBotSlope;
        float rTopSlope;
        float gBotSlope;
        float gTopSlope;
        float bBotSlope;
        float bTopSlope;
        float pad1;
        float pad2;
    };

    inline float sanitizeFinite(float x) {
        return isfinite(x) ? x : 0.0f;
    }

    inline float linearToP3Perceptual(float x) {
        float a = fabs(x);
        float y = (a <= 0.0031308f) ? (12.92f * a) : (1.055f * pow(a, 1.0f / 2.4f) - 0.055f);
        return (x < 0.0f) ? -y : y;
    }

    inline float p3PerceptualToLinear(float v) {
        float a = fabs(v);
        float y = (a <= 0.04045f) ? (a / 12.92f) : pow((a + 0.055f) / 1.055f, 2.4f);
        return (v < 0.0f) ? -y : y;
    }

    inline float sampleExtendedLUT(
        float v,
        constant float *lut,
        float botSlope,
        float topSlope,
        float highlightRecovery
    ) {
        if (v < 0.0f) {
            return lut[0] + botSlope * v;
        }
        if (v > 1.0f) {
            float d = v - 1.0f;
            float baseExt = d + (topSlope - 1.0f) * (d / (1.0f + d));
            float recExt = topSlope * (0.45f * d + 0.55f * log(1.0f + d));
            return lut[255] + mix(baseExt, recExt, highlightRecovery);
        }
        float pos = v * 255.0f;
        uint idx = min(uint(pos), 254u);
        float frac = pos - float(idx);
        return mix(lut[idx], lut[idx + 1u], frac);
    }

    kernel void wideGamutToneKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant WideGamutToneUniforms &u [[buffer(0)]],
        constant float *stage12Luts [[buffer(1)]],
        constant float *stage3Luts [[buffer(2)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        if (px < u.fullOrigin.x || px >= u.fullOrigin.x + u.fullSize.x ||
            py < u.fullOrigin.y || py >= u.fullOrigin.y + u.fullSize.y ||
            gid.x >= inTex.get_width() || gid.y >= inTex.get_height()) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        half4 src = inTex.read(gid);
        float a = sanitizeFinite(float(src.a));
        if (a <= 1e-5f) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        float invA = 1.0f / a;
        float3 lin = float3(
            sanitizeFinite(float(src.r) * invA),
            sanitizeFinite(float(src.g) * invA),
            sanitizeFinite(float(src.b) * invA)
        );

        float3 c = float3(
            linearToP3Perceptual(lin.r),
            linearToP3Perceptual(lin.g),
            linearToP3Perceptual(lin.b)
        );

        // Stage 1: Basic tone + Parametric curve
        if ((u.stageFlags & 1u) != 0u) {
            constant float *baseLut = stage12Luts;
            c = float3(
                sampleExtendedLUT(c.r, baseLut, u.baseBotSlope, u.baseTopSlope, u.highlightRecovery),
                sampleExtendedLUT(c.g, baseLut, u.baseBotSlope, u.baseTopSlope, u.highlightRecovery),
                sampleExtendedLUT(c.b, baseLut, u.baseBotSlope, u.baseTopSlope, u.highlightRecovery)
            );
        }

        // Stage 2: RGB point curve + Refine Saturation
        if ((u.stageFlags & 2u) != 0u) {
            constant float *rgbLut = stage12Luts + 256;
            float3 c_rgb = float3(
                sampleExtendedLUT(c.r, rgbLut, u.rgbBotSlope, u.rgbTopSlope, 0.0f),
                sampleExtendedLUT(c.g, rgbLut, u.rgbBotSlope, u.rgbTopSlope, 0.0f),
                sampleExtendedLUT(c.b, rgbLut, u.rgbBotSlope, u.rgbTopSlope, 0.0f)
            );
            if (u.refineSaturation < 0.9999f) {
                float Y = 0.2290f * c.r + 0.6917f * c.g + 0.0793f * c.b;
                float fY = sampleExtendedLUT(Y, rgbLut, u.rgbBotSlope, u.rgbTopSlope, 0.0f);
                float safeY = max(Y, 1e-4f);
                float blackBlend = smoothstep(0.0f, 1e-4f, Y);
                float3 c_lum = mix(float3(fY), c * (fY / safeY), blackBlend);
                c = mix(c_lum, c_rgb, clamp(u.refineSaturation, 0.0f, 1.0f));
            } else {
                c = c_rgb;
            }
        }

        // Stage 3: Independent R / G / B channel point curves
        if ((u.stageFlags & 4u) != 0u) {
            constant float *rLut = stage3Luts;
            c.r = sampleExtendedLUT(c.r, rLut, u.rBotSlope, u.rTopSlope, 0.0f);
        }
        if ((u.stageFlags & 8u) != 0u) {
            constant float *gLut = stage3Luts + 256;
            c.g = sampleExtendedLUT(c.g, gLut, u.gBotSlope, u.gTopSlope, 0.0f);
        }
        if ((u.stageFlags & 16u) != 0u) {
            constant float *bLut = stage3Luts + 512;
            c.b = sampleExtendedLUT(c.b, bLut, u.bBotSlope, u.bTopSlope, 0.0f);
        }

        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(c.r),
                p3PerceptualToLinear(c.g),
                p3PerceptualToLinear(c.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
