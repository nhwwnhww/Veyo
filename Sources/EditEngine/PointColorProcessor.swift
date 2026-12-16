import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Shared CPU/GPU math helpers for `Point Color` color space conversion, circular hue wrap,
/// smooth 3D Hermite range falloff, and soft-clamped HSL shifts.
public enum PointColorMath {
    public static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let cr = min(1.0, max(0.0, r))
        let cg = min(1.0, max(0.0, g))
        let cb = min(1.0, max(0.0, b))
        let maxC = max(cr, max(cg, cb))
        let minC = min(cr, min(cg, cb))
        let l = 0.5 * (maxC + minC)
        let delta = maxC - minC
        if delta <= 1e-6 {
            return (0.0, 0.0, l)
        }

        let denom = max(1e-6, 1.0 - abs(2.0 * l - 1.0))
        let s = min(1.0, max(0.0, delta / denom))

        var h: Double
        if maxC == cr {
            h = 60.0 * ((cg - cb) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == cg {
            h = 60.0 * (((cb - cr) / delta) + 2.0)
        } else {
            h = 60.0 * (((cr - cg) / delta) + 4.0)
        }
        if h < 0.0 {
            h += 360.0
        }
        return (h, s, l)
    }

    public static func hslToRGB(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        let cs = min(1.0, max(0.0, s))
        let cl = min(1.0, max(0.0, l))
        if cs <= 1e-6 {
            return (cl, cl, cl)
        }

        var wrappedH = h.truncatingRemainder(dividingBy: 360.0)
        if wrappedH < 0.0 {
            wrappedH += 360.0
        }

        let c = (1.0 - abs(2.0 * cl - 1.0)) * cs
        let hPrime = wrappedH / 60.0
        let x = c * (1.0 - abs(hPrime.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = cl - 0.5 * c

        let rgb1: (Double, Double, Double)
        if hPrime < 1.0 {
            rgb1 = (c, x, 0.0)
        } else if hPrime < 2.0 {
            rgb1 = (x, c, 0.0)
        } else if hPrime < 3.0 {
            rgb1 = (0.0, c, x)
        } else if hPrime < 4.0 {
            rgb1 = (0.0, x, c)
        } else if hPrime < 5.0 {
            rgb1 = (x, 0.0, c)
        } else {
            rgb1 = (c, 0.0, x)
        }
        return (
            min(1.0, max(0.0, rgb1.0 + m)),
            min(1.0, max(0.0, rgb1.1 + m)),
            min(1.0, max(0.0, rgb1.2 + m))
        )
    }

    /// Shortest signed hue delta from `sourceHue` to `pixelHue` in `[-180, 180)`.
    public static func signedHueDeltaDegrees(from sourceHue: Double, to pixelHue: Double) -> Double {
        var delta = (pixelHue - sourceHue).truncatingRemainder(dividingBy: 360.0)
        if delta >= 180.0 {
            delta -= 360.0
        } else if delta < -180.0 {
            delta += 360.0
        }
        return delta
    }

    /// Unsigned circular hue distance in `[0, 180]` across the `0°/360°` boundary.
    public static func circularHueDistanceDegrees(_ h1: Double, _ h2: Double) -> Double {
        abs(signedHueDeltaDegrees(from: h1, to: h2))
    }

    /// Maps master `Range` (`0...100`, default `50`) to a multiplier (`0.20...2.20`, `50 -> 1.0`).
    public static func rangeScale(for range: Double) -> Double {
        let r = min(100.0, max(0.0, range))
        if r <= 50.0 {
            return 0.20 + (r / 50.0) * 0.80
        } else {
            return 1.0 + ((r - 50.0) / 50.0) * 1.20
        }
    }

    /// Scales a 4-knot range around `anchor` while preserving boundary-pinned `0.0` and `1.0` endpoints.
    public static func scaledKnots(
        _ axis: PointColorAxisRange,
        anchor: Double,
        scale: Double
    ) -> (lf: Double, lc: Double, uc: Double, uf: Double) {
        let s = max(0.05, scale)
        let ref = min(max(anchor, axis.lowerCore), axis.upperCore)

        let lf: Double
        let lc: Double
        if axis.lowerCore <= 0.0005 && axis.lowerFeather <= 0.0005 {
            lf = 0.0
            lc = 0.0
        } else {
            lc = min(ref, max(0.0, ref - (ref - axis.lowerCore) * s))
            lf = min(lc, max(0.0, ref - (ref - axis.lowerFeather) * s))
        }

        let uc: Double
        let uf: Double
        if axis.upperCore >= 0.9995 && axis.upperFeather >= 0.9995 {
            uc = 1.0
            uf = 1.0
        } else {
            uc = max(ref, min(1.0, ref + (axis.upperCore - ref) * s))
            uf = max(uc, min(1.0, ref + (axis.upperFeather - ref) * s))
        }

        return (lf, lc, uc, uf)
    }

    /// Hermite smoothstep 1D weight in `[0, 1]` over `[lf, lc, uc, uf]`.
    public static func evaluateAxisWeight(
        _ x: Double,
        knots: (lf: Double, lc: Double, uc: Double, uf: Double)
    ) -> Double {
        if x >= knots.lc && x <= knots.uc {
            return 1.0
        }
        if x < knots.lc {
            if x <= knots.lf || knots.lc <= knots.lf {
                return 0.0
            }
            let t = (x - knots.lf) / (knots.lc - knots.lf)
            return t * t * (3.0 - 2.0 * t)
        } else {
            if x >= knots.uf || knots.uf <= knots.uc {
                return 0.0
            }
            let t = (knots.uf - x) / (knots.uf - knots.uc)
            return t * t * (3.0 - 2.0 * t)
        }
    }

    /// Evaluates the joint 3D smooth mask weight `w = wH * wS * wL` in `[0, 1]` for a pixel HSL.
    public static func evaluateWeight(
        pixelHSL: (h: Double, s: Double, l: Double),
        swatch: PointColorSwatch
    ) -> Double {
        let scale = rangeScale(for: swatch.range)
        let hueKnots = scaledKnots(swatch.hueRange, anchor: 0.5, scale: scale)
        let satKnots = scaledKnots(swatch.saturationRange, anchor: swatch.sourceSaturation, scale: scale)
        let lumKnots = scaledKnots(swatch.luminanceRange, anchor: swatch.sourceLuminance, scale: scale)

        let hueRel = 0.5 + signedHueDeltaDegrees(from: swatch.sourceHue, to: pixelHSL.h) / 360.0
        let wH = evaluateAxisWeight(hueRel, knots: hueKnots)
        let wS = evaluateAxisWeight(pixelHSL.s, knots: satKnots)
        let wL = evaluateAxisWeight(pixelHSL.l, knots: lumKnots)
        return min(1.0, max(0.0, wH * wS * wL))
    }

    /// Applies `Point Color` Hue/Saturation/Luminance shift in perceptual HSL space with `[0, 360)` hue wrap
    /// and smooth highlight/saturation roll-off.
    public static func applyShift(
        pixelHSL: (h: Double, s: Double, l: Double),
        swatch: PointColorSwatch,
        weight: Double
    ) -> (h: Double, s: Double, l: Double) {
        let w = min(1.0, max(0.0, weight))
        guard w > 1e-6 else { return pixelHSL }

        let hDelta = (swatch.hueShift / 100.0) * 60.0 * w
        var newH = (pixelHSL.h + hDelta).truncatingRemainder(dividingBy: 360.0)
        if newH < 0.0 {
            newH += 360.0
        }

        let satNorm = (swatch.saturationShift / 100.0) * w
        let newS: Double
        if satNorm >= 0.0 {
            newS = min(1.0, max(0.0, pixelHSL.s + (1.0 - pixelHSL.s) * (satNorm * 0.85)))
        } else {
            newS = min(1.0, max(0.0, pixelHSL.s * (1.0 + satNorm)))
        }

        let lumBell = 1.0 - abs(2.0 * pixelHSL.l - 1.0) * 0.45
        let lumDelta = (swatch.luminanceShift / 100.0) * 0.35 * w * lumBell
        let newL = min(1.0, max(0.0, pixelHSL.l + lumDelta))
        return (newH, newS, newL)
    }
}

/// Pure-GPU Metal Point Color processor operating in `.RGBAh` `extendedLinearDisplayP3`.
/// Applies up to 8 independent 3D-masked color shifts (and optional Develop-only Range Visualization)
/// while preserving HDR `> 1.0` headroom and wide-gamut negative components.
internal enum PointColorProcessor {
    static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? PointColorCIKernel.computePipeline(for: device)
    }

    static func apply(
        to image: CIImage,
        swatches: [PointColorSwatch],
        applyShifts: Bool = true,
        visualizeSwatch: PointColorSwatch? = nil
    ) -> CIImage {
        let activeSwatches = applyShifts
            ? Array(swatches.filter(\.hasActiveShift).prefix(PointColorSwatch.maxSwatches))
            : []
        guard visualizeSwatch != nil || !activeSwatches.isEmpty else {
            return image
        }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return image
        }

        let config = PointColorKernelConfig(
            fullExtent: extent,
            swatches: activeSwatches,
            applyShifts: applyShifts,
            visualizeSwatch: visualizeSwatch
        )

        return ((try? PointColorCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: ["config": config]
        )) ?? image).cropped(to: extent)
    }
}

private struct PointColorSwatchGPU {
    // x: sourceHue (0..360), y: sourceSat (0..1), z: sourceLum (0..1), w: isActive (1 or 0)
    var sourceAndActive: SIMD4<Float>
    // x: hueShift, y: saturationShift, z: luminanceShift, w: 0
    var shifts: SIMD4<Float>
    // Pre-scaled Hermite knots (lf, lc, uc, uf)
    var hueKnots: SIMD4<Float>
    var satKnots: SIMD4<Float>
    var lumKnots: SIMD4<Float>

    static let zero = PointColorSwatchGPU(
        sourceAndActive: .zero,
        shifts: .zero,
        hueKnots: .zero,
        satKnots: .zero,
        lumKnots: .zero
    )

    init(
        sourceAndActive: SIMD4<Float>,
        shifts: SIMD4<Float>,
        hueKnots: SIMD4<Float>,
        satKnots: SIMD4<Float>,
        lumKnots: SIMD4<Float>
    ) {
        self.sourceAndActive = sourceAndActive
        self.shifts = shifts
        self.hueKnots = hueKnots
        self.satKnots = satKnots
        self.lumKnots = lumKnots
    }

    init(swatch: PointColorSwatch) {
        let scale = PointColorMath.rangeScale(for: swatch.range)
        let hk = PointColorMath.scaledKnots(swatch.hueRange, anchor: 0.5, scale: scale)
        let sk = PointColorMath.scaledKnots(swatch.saturationRange, anchor: swatch.sourceSaturation, scale: scale)
        let lk = PointColorMath.scaledKnots(swatch.luminanceRange, anchor: swatch.sourceLuminance, scale: scale)

        self.sourceAndActive = SIMD4<Float>(
            Float(swatch.sourceHue),
            Float(swatch.sourceSaturation),
            Float(swatch.sourceLuminance),
            1.0
        )
        self.shifts = SIMD4<Float>(
            Float(swatch.hueShift),
            Float(swatch.saturationShift),
            Float(swatch.luminanceShift),
            0.0
        )
        self.hueKnots = SIMD4<Float>(Float(hk.lf), Float(hk.lc), Float(hk.uc), Float(hk.uf))
        self.satKnots = SIMD4<Float>(Float(sk.lf), Float(sk.lc), Float(sk.uc), Float(sk.uf))
        self.lumKnots = SIMD4<Float>(Float(lk.lf), Float(lk.lc), Float(lk.uc), Float(lk.uf))
    }
}

private struct PointColorUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    // x: swatchCount, y: applyShifts (0/1), z: hasVisualizeSwatch (0/1), w: unused
    var flags: SIMD4<UInt32>
    var swatch0: PointColorSwatchGPU
    var swatch1: PointColorSwatchGPU
    var swatch2: PointColorSwatchGPU
    var swatch3: PointColorSwatchGPU
    var swatch4: PointColorSwatchGPU
    var swatch5: PointColorSwatchGPU
    var swatch6: PointColorSwatchGPU
    var swatch7: PointColorSwatchGPU
    var visualizeSwatch: PointColorSwatchGPU
}

private final class PointColorKernelConfig {
    let fullExtent: CGRect
    let swatches: [PointColorSwatchGPU]
    let applyShifts: Bool
    let visualizeSwatch: PointColorSwatchGPU?

    init(
        fullExtent: CGRect,
        swatches: [PointColorSwatch],
        applyShifts: Bool,
        visualizeSwatch: PointColorSwatch?
    ) {
        self.fullExtent = fullExtent
        self.swatches = swatches.prefix(PointColorSwatch.maxSwatches).map(PointColorSwatchGPU.init)
        self.applyShifts = applyShifts
        self.visualizeSwatch = visualizeSwatch.map(PointColorSwatchGPU.init)
    }
}

private final class PointColorCIKernel: CIImageProcessorKernel {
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
              let config = arguments?["config"] as? PointColorKernelConfig else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = config.fullExtent

        func swatchAt(_ i: Int) -> PointColorSwatchGPU {
            i < config.swatches.count ? config.swatches[i] : .zero
        }

        var uniforms = PointColorUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            flags: SIMD4<UInt32>(
                UInt32(min(PointColorSwatch.maxSwatches, config.swatches.count)),
                config.applyShifts && !config.swatches.isEmpty ? 1 : 0,
                config.visualizeSwatch != nil ? 1 : 0,
                0
            ),
            swatch0: swatchAt(0),
            swatch1: swatchAt(1),
            swatch2: swatchAt(2),
            swatch3: swatchAt(3),
            swatch4: swatchAt(4),
            swatch5: swatchAt(5),
            swatch6: swatchAt(6),
            swatch7: swatchAt(7),
            visualizeSwatch: config.visualizeSwatch ?? .zero
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PointColorUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "pointColorKernel") else {
            throw NSError(domain: "RawLab.PointColor", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function pointColorKernel"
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

    struct PointColorSwatchGPU {
        float4 sourceAndActive;
        float4 shifts;
        float4 hueKnots;
        float4 satKnots;
        float4 lumKnots;
    };

    struct PointColorUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 outputOrigin;
        float2 outputSize;
        uint4 flags;
        PointColorSwatchGPU swatches[8];
        PointColorSwatchGPU visualizeSwatch;
    };

    inline float sanitizeFinite(float x) {
        return isfinite(x) ? x : 0.0f;
    }

    inline float linearToP3PerceptualPos(float x) {
        float c = clamp(x, 0.0f, 1.0f);
        return (c <= 0.0031308f) ? (12.92f * c) : (1.055f * pow(c, 1.0f / 2.4f) - 0.055f);
    }

    inline float p3PerceptualToLinearPos(float v) {
        float c = clamp(v, 0.0f, 1.0f);
        return (c <= 0.04045f) ? (c / 12.92f) : pow((c + 0.055f) / 1.055f, 2.4f);
    }

    inline float3 rgbToHSL(float3 c) {
        float maxC = max(c.r, max(c.g, c.b));
        float minC = min(c.r, min(c.g, c.b));
        float l = 0.5f * (maxC + minC);
        float delta = maxC - minC;
        if (delta <= 1e-6f) {
            return float3(0.0f, 0.0f, l);
        }

        float denom = max(1e-6f, 1.0f - fabs(2.0f * l - 1.0f));
        float s = clamp(delta / denom, 0.0f, 1.0f);

        float h;
        if (maxC == c.r) {
            h = 60.0f * fmod((c.g - c.b) / delta, 6.0f);
        } else if (maxC == c.g) {
            h = 60.0f * (((c.b - c.r) / delta) + 2.0f);
        } else {
            h = 60.0f * (((c.r - c.g) / delta) + 4.0f);
        }
        if (h < 0.0f) {
            h += 360.0f;
        }
        return float3(h, s, l);
    }

    inline float3 hslToRGB(float h, float s, float l) {
        if (s <= 1e-6f) {
            return float3(l);
        }
        float c = (1.0f - fabs(2.0f * l - 1.0f)) * s;
        float hPrime = h / 60.0f;
        float x = c * (1.0f - fabs(fmod(hPrime, 2.0f) - 1.0f));
        float m = l - 0.5f * c;

        float3 rgb1;
        if (hPrime < 1.0f) {
            rgb1 = float3(c, x, 0.0f);
        } else if (hPrime < 2.0f) {
            rgb1 = float3(x, c, 0.0f);
        } else if (hPrime < 3.0f) {
            rgb1 = float3(0.0f, c, x);
        } else if (hPrime < 4.0f) {
            rgb1 = float3(0.0f, x, c);
        } else if (hPrime < 5.0f) {
            rgb1 = float3(x, 0.0f, c);
        } else {
            rgb1 = float3(c, 0.0f, x);
        }
        return clamp(rgb1 + m, float3(0.0f), float3(1.0f));
    }

    inline float signedHueDeltaDeg(float sourceH, float pixelH) {
        float d = fmod(pixelH - sourceH, 360.0f);
        if (d >= 180.0f) {
            d -= 360.0f;
        } else if (d < -180.0f) {
            d += 360.0f;
        }
        return d;
    }

    inline float evalAxisWeight(float x, float4 knots) {
        if (x >= knots.y && x <= knots.z) {
            return 1.0f;
        }
        if (x < knots.y) {
            if (x <= knots.x || knots.y <= knots.x) {
                return 0.0f;
            }
            float t = (x - knots.x) / (knots.y - knots.x);
            return t * t * (3.0f - 2.0f * t);
        } else {
            if (x >= knots.w || knots.w <= knots.z) {
                return 0.0f;
            }
            float t = (knots.w - x) / (knots.w - knots.z);
            return t * t * (3.0f - 2.0f * t);
        }
    }

    inline float evalSwatchWeight(float3 hsl, PointColorSwatchGPU sw) {
        float hueRel = 0.5f + signedHueDeltaDeg(sw.sourceAndActive.x, hsl.x) / 360.0f;
        float wH = evalAxisWeight(hueRel, sw.hueKnots);
        float wS = evalAxisWeight(hsl.y, sw.satKnots);
        float wL = evalAxisWeight(hsl.z, sw.lumKnots);
        return clamp(wH * wS * wL, 0.0f, 1.0f);
    }

    kernel void pointColorKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant PointColorUniforms &u [[buffer(0)]],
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

        float3 negResidual = min(lin, float3(0.0f));
        float3 posLin = max(lin, float3(0.0f));
        float peak = max(posLin.r, max(posLin.g, posLin.b));
        float headroomScale = (peak > 1.0f) ? peak : 1.0f;
        float3 normLin = posLin / headroomScale;

        float3 p3 = float3(
            linearToP3PerceptualPos(normLin.r),
            linearToP3PerceptualPos(normLin.g),
            linearToP3PerceptualPos(normLin.b)
        );

        float3 origHSL = rgbToHSL(p3);
        float3 curHSL = origHSL;

        float vizWeight = 1.0f;
        bool hasViz = (u.flags.z != 0);
        if (hasViz) {
            vizWeight = evalSwatchWeight(origHSL, u.visualizeSwatch);
        }

        float totalHueDelta = 0.0f;
        float finalSat = curHSL.y;
        bool anyModified = false;

        if (u.flags.y != 0) {
            uint count = min(u.flags.x, 8u);
            for (uint i = 0; i < count; ++i) {
                PointColorSwatchGPU sw = u.swatches[i];
                if (sw.sourceAndActive.w < 0.5f) {
                    continue;
                }
                float w = evalSwatchWeight(curHSL, sw);
                if (w <= 1e-5f) {
                    continue;
                }
                anyModified = true;

                float hDelta = (sw.shifts.x / 100.0f) * 60.0f * w;
                totalHueDelta += fabs(sw.shifts.x) * w;
                float nextH = fmod(curHSL.x + hDelta, 360.0f);
                if (nextH < 0.0f) {
                    nextH += 360.0f;
                }

                float satNorm = (sw.shifts.y / 100.0f) * w;
                float nextS = (satNorm >= 0.0f)
                    ? clamp(curHSL.y + (1.0f - curHSL.y) * (satNorm * 0.85f), 0.0f, 1.0f)
                    : clamp(curHSL.y * (1.0f + satNorm), 0.0f, 1.0f);

                float lumBell = 1.0f - fabs(2.0f * curHSL.z - 1.0f) * 0.45f;
                float lumDelta = (sw.shifts.z / 100.0f) * 0.35f * w * lumBell;
                float nextL = clamp(curHSL.z + lumDelta, 0.0f, 1.0f);

                curHSL = float3(nextH, nextS, nextL);
                finalSat = nextS;
            }
        }

        float3 outLin;
        if (anyModified) {
            float3 newP3 = hslToRGB(curHSL.x, curHSL.y, curHSL.z);
            float3 outPosLin = float3(
                p3PerceptualToLinearPos(newP3.r),
                p3PerceptualToLinearPos(newP3.g),
                p3PerceptualToLinearPos(newP3.b)
            ) * headroomScale;
            float negScale = clamp(finalSat / max(origHSL.y, 1e-4f), 0.0f, 1.0f)
                * max(0.0f, 1.0f - totalHueDelta / 60.0f);
            outLin = clamp(outPosLin + negResidual * negScale, float3(-32.0f), float3(512.0f));
        } else {
            outLin = lin;
        }

        if (hasViz) {
            float gray = dot(max(outLin, float3(0.0f)), float3(0.22897f, 0.69174f, 0.07929f));
            outLin = mix(float3(gray), outLin, vizWeight);
        }

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
