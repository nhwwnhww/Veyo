import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Pure-GPU analytic 8-band HSL processor operating in `.RGBAh` `extendedLinearDisplayP3`.
/// Replaces the 32³ CPU sRGB 3D LUT with zero-copy Metal compute, preserving Display P3 wide-gamut
/// saturation, protecting neutral grays/negative components without `NaN`, and retaining `> 1.0` HDR headroom.
internal enum AnalyticHSLProcessor {
    private static let bandOrder: [(band: HSLBand, center: Double)] = [
        (.red, 0.0),
        (.orange, 30.0),
        (.yellow, 60.0),
        (.green, 120.0),
        (.aqua, 180.0),
        (.blue, 240.0),
        (.purple, 275.0),
        (.magenta, 315.0),
    ]

    static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? AnalyticHSLCIKernel.computePipeline(for: device)
    }

    static func apply(to image: CIImage, hsl: HSLAdjustments) -> CIImage {
        guard !hsl.isIdentity else {
            return image
        }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return image
        }

        var args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
        ]
        for (idx, entry) in bandOrder.enumerated() {
            let adj = hsl[entry.band]
            args["band\(idx)"] = CIVector(
                x: entry.center,
                y: adj.hue,
                z: adj.saturation,
                w: adj.luminance
            )
        }

        return ((try? AnalyticHSLCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: extent)
    }
}

private struct AnalyticHSLUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    // (centerDeg, hueShift, saturationShift, luminanceShift) x 8 bands
    var band0: SIMD4<Float>
    var band1: SIMD4<Float>
    var band2: SIMD4<Float>
    var band3: SIMD4<Float>
    var band4: SIMD4<Float>
    var band5: SIMD4<Float>
    var band6: SIMD4<Float>
    var band7: SIMD4<Float>
}

private final class AnalyticHSLCIKernel: CIImageProcessorKernel {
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

        func bandVec(_ index: Int, defaultCenter: Float) -> SIMD4<Float> {
            guard let v = arguments?["band\(index)"] as? CIVector else {
                return SIMD4<Float>(defaultCenter, 0, 0, 0)
            }
            return SIMD4<Float>(Float(v.x), Float(v.y), Float(v.z), Float(v.w))
        }

        var uniforms = AnalyticHSLUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            band0: bandVec(0, defaultCenter: 0),
            band1: bandVec(1, defaultCenter: 30),
            band2: bandVec(2, defaultCenter: 60),
            band3: bandVec(3, defaultCenter: 120),
            band4: bandVec(4, defaultCenter: 180),
            band5: bandVec(5, defaultCenter: 240),
            band6: bandVec(6, defaultCenter: 275),
            band7: bandVec(7, defaultCenter: 315)
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<AnalyticHSLUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "analyticHSLKernel") else {
            throw NSError(domain: "RawLab.AnalyticHSL", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function analyticHSLKernel"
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

    struct AnalyticHSLUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 outputOrigin;
        float2 outputSize;
        float4 band0;
        float4 band1;
        float4 band2;
        float4 band3;
        float4 band4;
        float4 band5;
        float4 band6;
        float4 band7;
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

    inline float3 interpolateHSLShift(float hue, constant AnalyticHSLUniforms &u) {
        float4 bands[8] = {
            u.band0, u.band1, u.band2, u.band3,
            u.band4, u.band5, u.band6, u.band7
        };

        int i0 = 7;
        int i1 = 0;
        float c0 = bands[7].x;
        float c1 = bands[0].x + 360.0f;

        for (int i = 0; i < 7; ++i) {
            if (hue >= bands[i].x && hue < bands[i + 1].x) {
                i0 = i;
                i1 = i + 1;
                c0 = bands[i].x;
                c1 = bands[i + 1].x;
                break;
            }
        }

        float hAdjusted = (hue < bands[0].x) ? (hue + 360.0f) : hue;
        float span = max(1e-5f, c1 - c0);
        float t = clamp((hAdjusted - c0) / span, 0.0f, 1.0f);
        float w = t * t * (3.0f - 2.0f * t);
        return mix(bands[i0].yzw, bands[i1].yzw, w);
    }

    kernel void analyticHSLKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant AnalyticHSLUniforms &u [[buffer(0)]],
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

        float3 hsl = rgbToHSL(p3);
        if (hsl.y <= 1e-4f) {
            outTex.write(src, gid);
            return;
        }

        float3 shift = interpolateHSLShift(hsl.x, u); // (hue, sat, lum)
        if (fabs(shift.x) < 1e-5f && fabs(shift.y) < 1e-5f && fabs(shift.z) < 1e-5f) {
            outTex.write(src, gid);
            return;
        }

        float chromaWeight = clamp(hsl.y / 0.12f, 0.0f, 1.0f);
        float newHue = fmod(hsl.x + (shift.x / 100.0f) * 30.0f * chromaWeight, 360.0f);
        if (newHue < 0.0f) {
            newHue += 360.0f;
        }

        float satScale = 1.0f + (shift.y / 100.0f) * chromaWeight;
        float newSat = clamp(hsl.y * satScale, 0.0f, 1.0f);

        float lumBell = 1.0f - fabs(2.0f * hsl.z - 1.0f) * 0.5f;
        float lumDelta = (shift.z / 100.0f) * 0.30f * chromaWeight * lumBell;
        float newLum = clamp(hsl.z + lumDelta, 0.0f, 1.0f);

        float3 newP3 = hslToRGB(newHue, newSat, newLum);
        float3 outPosLin = float3(
            p3PerceptualToLinearPos(newP3.r),
            p3PerceptualToLinearPos(newP3.g),
            p3PerceptualToLinearPos(newP3.b)
        ) * headroomScale;

        float negScale = clamp(newSat / max(hsl.y, 1e-4f), 0.0f, 1.0f)
            * max(0.0f, 1.0f - fabs(shift.x) / 50.0f);
        float3 outLin = clamp(outPosLin + negResidual * negScale, float3(-32.0f), float3(512.0f));
        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
