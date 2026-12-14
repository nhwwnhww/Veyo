import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Non-clamping analytic Metal GPU Canon Standard filmic S-curve processor.
/// Operates directly on `.RGBAh` extended linear Display P3 pixels without intermediate
/// sRGB `[0, 1]` clipping, smoothly extending below `0.0` and into `> 1.0` highlight headroom.
internal enum CanonFilmicCurveProcessor {
    static func prewarm(device: MTLDevice? = RawMetalDeviceContext.shared.device) {
        guard let device else { return }
        _ = try? CanonFilmicCurveCIKernel.computePipeline(for: device)
    }

    static func apply(to image: CIImage) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }
        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
        ]
        return ((try? CanonFilmicCurveCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: extent)
    }
}

private struct CanonFilmicUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
}

private final class CanonFilmicCurveCIKernel: CIImageProcessorKernel {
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

        var uniforms = CanonFilmicUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height)))
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<CanonFilmicUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "canonFilmicCurveKernel") else {
            throw NSError(domain: "RawLab.CanonFilmic", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function canonFilmicCurveKernel"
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

    struct CanonFilmicUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 outputOrigin;
        float2 outputSize;
    };

    inline float sanitizeFinite(float x) {
        return isfinite(x) ? x : 0.0f;
    }

    // Extended symmetric Display P3 / sRGB transfer function (preserves negative & > 1.0 values)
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

    inline float hermiteSegment(float x, float x0, float y0, float m0, float x1, float y1, float m1) {
        float h = x1 - x0;
        float t = (x - x0) / h;
        float t2 = t * t;
        float t3 = t2 * t;
        float h00 = 2.0f * t3 - 3.0f * t2 + 1.0f;
        float h10 = t3 - 2.0f * t2 + t;
        float h01 = -2.0f * t3 + 3.0f * t2;
        float h11 = t3 - t2;
        return h00 * y0 + h10 * h * m0 + h01 * y1 + h11 * h * m1;
    }

    // Fritsch-Carlson monotone cubic spline matching Canon Standard 5 control points:
    // (0,0), (0.22,0.14), (0.50,0.50), (0.78,0.82), (1.0,1.0)
    // Precomputed C1 tangents: [0.63636364, 0.96103896, 1.21428571, 0.98051948, 0.81818182]
    inline float evaluateCanonFilmicPerceptual(float v) {
        constexpr float m0 = 0.63636364f;
        constexpr float m1 = 0.96103896f;
        constexpr float m2 = 1.21428571f;
        constexpr float m3 = 0.98051948f;
        constexpr float m4 = 0.81818182f;

        if (v < 0.0f) {
            return m0 * v;
        }
        if (v > 1.0f) {
            // Smooth C1 monotonic highlight shoulder preserving > 1.0 headroom without clipping to 1.0
            float dv = v - 1.0f;
            return 1.0f + 0.5f * m4 * dv + 0.5f * m4 * log(1.0f + dv);
        }
        if (v <= 0.22f) {
            return hermiteSegment(v, 0.00f, 0.00f, m0, 0.22f, 0.14f, m1);
        }
        if (v <= 0.50f) {
            return hermiteSegment(v, 0.22f, 0.14f, m1, 0.50f, 0.50f, m2);
        }
        if (v <= 0.78f) {
            return hermiteSegment(v, 0.50f, 0.50f, m2, 0.78f, 0.82f, m3);
        }
        return hermiteSegment(v, 0.78f, 0.82f, m3, 1.00f, 1.00f, m4);
    }

    kernel void canonFilmicCurveKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant CanonFilmicUniforms &u [[buffer(0)]],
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

        float3 p3 = float3(
            linearToP3Perceptual(lin.r),
            linearToP3Perceptual(lin.g),
            linearToP3Perceptual(lin.b)
        );
        float3 curved = float3(
            evaluateCanonFilmicPerceptual(p3.r),
            evaluateCanonFilmicPerceptual(p3.g),
            evaluateCanonFilmicPerceptual(p3.b)
        );
        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(curved.r),
                p3PerceptualToLinear(curved.g),
                p3PerceptualToLinear(curved.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
