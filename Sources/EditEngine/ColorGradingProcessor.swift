import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Pure-GPU `.RGBAh` `extendedLinearDisplayP3` 3-Way + Global Color Grading processor.
/// Computes smooth C2-continuous Shadows / Midtones / Highlights partition-of-unity weights
/// controlled by `Balance` and `Blending`, applies zero-luminance chroma tinting and smooth
/// logit/HDR luminance shifts without banding or highlight hard-clipping, then applies Global grading.
public enum ColorGradingProcessor {
    public static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? ColorGradingCIKernel.computePipeline(for: device)
    }

    /// Evaluates normalized `(shadows, midtones, highlights)` weights summing to `1.0` for luminance in `[0, 1]`.
    /// Matches the Metal compute shader `colorGradingKernel` weight math bit-for-bit.
    public static func zoneWeights(
        luminance rawY: Double,
        balance: Double,
        blending: Double
    ) -> (shadows: Double, midtones: Double, highlights: Double) {
        let y = min(1.0, max(0.0, rawY))
        let bal = min(1.0, max(-1.0, balance / 100.0))
        let blend = min(1.0, max(0.0, blending / 100.0))

        let u = pow(y, pow(2.0, -bal))

        let sLo = 0.25 * (1.0 - blend)
        let sHi = 0.50 + 0.50 * blend
        let rawS = 1.0 - smootherstep(sLo, sHi, u)

        let hLo = 0.50 - 0.50 * blend
        let hHi = 1.0 - 0.25 * (1.0 - blend)
        let rawH = smootherstep(hLo, hHi, u)

        let mPow = 2.2 + blend * (0.85 - 2.2)
        let rawM = pow(max(0.0, 4.0 * u * (1.0 - u)), mPow)

        let sum = max(1e-6, rawS + rawM + rawH)
        return (rawS / sum, rawM / sum, rawH / sum)
    }

    private static func smootherstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let span = max(1e-6, edge1 - edge0)
        let t = min(1.0, max(0.0, (x - edge0) / span))
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    public static func apply(to image: CIImage, colorGrading: ColorGradingSettings) -> CIImage {
        guard colorGrading.hasActiveEffect else {
            return image
        }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return image
        }

        func wheelVector(_ w: ColorWheelSettings) -> CIVector {
            guard w.hasActiveEffect else {
                return CIVector(x: 0, y: 0, z: 0, w: 0)
            }
            return CIVector(
                x: w.hue,
                y: min(1.0, max(0.0, w.saturation / 100.0)),
                z: min(1.0, max(-1.0, w.luminance / 100.0)),
                w: 1.0
            )
        }

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "shadows": wheelVector(colorGrading.shadows),
            "midtones": wheelVector(colorGrading.midtones),
            "highlights": wheelVector(colorGrading.highlights),
            "global": wheelVector(colorGrading.global),
            "blending": NSNumber(value: min(1.0, max(0.0, colorGrading.blending / 100.0))),
            "balance": NSNumber(value: min(1.0, max(-1.0, colorGrading.balance / 100.0))),
        ]

        return ((try? ColorGradingCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: extent)
    }
}

private struct ColorGradingUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var shadows: SIMD4<Float>
    var midtones: SIMD4<Float>
    var highlights: SIMD4<Float>
    var global: SIMD4<Float>
    var blending01: Float
    var balanceNorm: Float
    var pad0: Float
    var pad1: Float
}

private final class ColorGradingCIKernel: CIImageProcessorKernel {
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
              let cmdBuf = output.metalCommandBuffer else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region

        func vec(_ key: String) -> SIMD4<Float> {
            guard let v = arguments?[key] as? CIVector else { return .zero }
            return SIMD4<Float>(Float(v.x), Float(v.y), Float(v.z), Float(v.w))
        }

        let blending01 = Float((arguments?["blending"] as? NSNumber)?.doubleValue ?? 0.5)
        let balanceNorm = Float((arguments?["balance"] as? NSNumber)?.doubleValue ?? 0.0)

        var uniforms = ColorGradingUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            shadows: vec("shadows"),
            midtones: vec("midtones"),
            highlights: vec("highlights"),
            global: vec("global"),
            blending01: min(1.0, max(0.0, blending01)),
            balanceNorm: min(1.0, max(-1.0, balanceNorm)),
            pad0: 0.0,
            pad1: 0.0
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<ColorGradingUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "colorGradingKernel") else {
            throw NSError(domain: "RawLab.ColorGrading", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function colorGradingKernel"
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

    struct ColorGradingUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 outputOrigin;
        float2 outputSize;
        float4 shadows;
        float4 midtones;
        float4 highlights;
        float4 global;
        float blending01;
        float balanceNorm;
        float pad0;
        float pad1;
    };

    constant float3 kP3Lum = float3(0.2290f, 0.6917f, 0.0793f);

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

    inline float smootherstep(float edge0, float edge1, float x) {
        float span = max(1e-6f, edge1 - edge0);
        float t = clamp((x - edge0) / span, 0.0f, 1.0f);
        return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
    }

    inline float3 hueToRGB(float hueDeg) {
        float h = fmod(hueDeg, 360.0f);
        if (h < 0.0f) { h += 360.0f; }
        float hp = h / 60.0f;
        float x = 1.0f - fabs(fmod(hp, 2.0f) - 1.0f);
        if (hp < 1.0f) return float3(1.0f, x, 0.0f);
        if (hp < 2.0f) return float3(x, 1.0f, 0.0f);
        if (hp < 3.0f) return float3(0.0f, 1.0f, x);
        if (hp < 4.0f) return float3(0.0f, x, 1.0f);
        if (hp < 5.0f) return float3(x, 0.0f, 1.0f);
        return float3(1.0f, 0.0f, x);
    }

    inline float3 wheelChroma(float4 wheel) {
        if (wheel.w < 0.5f || wheel.y <= 1e-5f) {
            return float3(0.0f);
        }
        float3 tint = hueToRGB(wheel.x);
        float tintY = dot(tint, kP3Lum);
        return (tint - float3(tintY)) * wheel.y;
    }

    inline float3 applyLuminanceShift(float3 c, float lumDelta) {
        if (fabs(lumDelta) <= 1e-5f) {
            return c;
        }
        float yRaw = dot(c, kP3Lum);
        if (yRaw > 1.0f) {
            float yHdr = 1.0f + (yRaw - 1.0f) * exp2(lumDelta * 0.45f);
            return c * (yHdr / max(yRaw, 1e-4f));
        }
        if (yRaw <= 1e-4f) {
            return c;
        }
        float yClamped = clamp(yRaw, 1e-5f, 1.0f - 1e-5f);
        float logit = log(yClamped / (1.0f - yClamped));
        float yTarget = 1.0f / (1.0f + exp(-(logit + lumDelta)));
        float scale = mix(1.0f, yTarget / max(yRaw, 1e-4f), smoothstep(0.0f, 1e-3f, yRaw));
        return c * scale;
    }

    kernel void colorGradingKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant ColorGradingUniforms &u [[buffer(0)]],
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

        // Stage 1: 3-Way Shadows / Midtones / Highlights
        if (u.shadows.w > 0.5f || u.midtones.w > 0.5f || u.highlights.w > 0.5f) {
            float yRaw = dot(c, kP3Lum);
            float y = clamp(yRaw, 0.0f, 1.0f);
            float uCoord = pow(y, pow(2.0f, -u.balanceNorm));

            float sLo = 0.25f * (1.0f - u.blending01);
            float sHi = 0.50f + 0.50f * u.blending01;
            float rawS = 1.0f - smootherstep(sLo, sHi, uCoord);

            float hLo = 0.50f - 0.50f * u.blending01;
            float hHi = 1.0f - 0.25f * (1.0f - u.blending01);
            float rawH = smootherstep(hLo, hHi, uCoord);

            float mPow = mix(2.2f, 0.85f, u.blending01);
            float rawM = pow(max(0.0f, 4.0f * uCoord * (1.0f - uCoord)), mPow);

            float wSum = max(1e-6f, rawS + rawM + rawH);
            float wS = rawS / wSum;
            float wM = rawM / wSum;
            float wH = rawH / wSum;

            float3 shChroma = wheelChroma(u.shadows);
            float3 midChroma = wheelChroma(u.midtones);
            float3 hiChroma = wheelChroma(u.highlights);
            float3 zoneChroma = wS * shChroma + wM * midChroma + wH * hiChroma;

            float blackProtect = smoothstep(0.0f, 0.015f, max(yRaw, 0.0f));
            float lowAtten = mix(0.45f, 1.0f, smoothstep(0.0f, 0.16f, y));
            float hdrProtect = 1.0f / (1.0f + max(0.0f, yRaw - 0.90f) * 2.5f);
            c += zoneChroma * (0.32f * blackProtect * lowAtten * hdrProtect);

            float shLum = (u.shadows.w > 0.5f) ? u.shadows.z : 0.0f;
            float midLum = (u.midtones.w > 0.5f) ? u.midtones.z : 0.0f;
            float hiLum = (u.highlights.w > 0.5f) ? u.highlights.z : 0.0f;
            float lumDelta = (wS * shLum + wM * midLum + wH * hiLum) * 0.62f;
            c = applyLuminanceShift(c, lumDelta);
        }

        // Stage 2: Global Color Grading
        if (u.global.w > 0.5f) {
            float ygRaw = dot(c, kP3Lum);
            float yg = clamp(ygRaw, 0.0f, 1.0f);
            float3 glChroma = wheelChroma(u.global);
            float blackProtectG = smoothstep(0.0f, 0.015f, max(ygRaw, 0.0f));
            float lowAttenG = mix(0.45f, 1.0f, smoothstep(0.0f, 0.16f, yg));
            float hdrProtectG = 1.0f / (1.0f + max(0.0f, ygRaw - 0.90f) * 2.5f);
            c += glChroma * (0.32f * blackProtectG * lowAttenG * hdrProtectG);

            c = applyLuminanceShift(c, u.global.z * 0.62f);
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
