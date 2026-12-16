import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Pure-GPU `.RGBAh` `extendedLinearDisplayP3` Detail processor executing:
/// 1. Color Noise Reduction (edge-preserving YUV chroma bilateral + low-frequency blotch smoothness)
/// 2. Luminance Noise Reduction (edge-preserving bilateral + Detail protection + Contrast recovery)
/// 3. Luminance Sharpening (hardware-blurred USM + fine Detail + Sobel gradient Masking & mask view)
public enum DetailProcessor {
    public static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? ColorNRCIKernel.computePipeline(for: device)
        _ = try? LuminanceNRCIKernel.computePipeline(for: device)
        _ = try? SharpeningCIKernel.computePipeline(for: device)
    }

    public static func apply(
        to image: CIImage,
        detail: DetailSettings,
        scaleFactor: Double
    ) -> CIImage {
        guard detail.hasActiveEffect else {
            return image
        }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return image
        }

        let safeScale = max(0.05, min(1.0, scaleFactor))
        var current = image

        if detail.hasActiveColorNR {
            current = applyColorNR(to: current, detail: detail, scaleFactor: safeScale, fullExtent: extent)
        }
        if detail.hasActiveLuminanceNR {
            current = applyLuminanceNR(to: current, detail: detail, scaleFactor: safeScale, fullExtent: extent)
        }
        if detail.hasActiveSharpening {
            current = applySharpening(
                to: current,
                detail: detail,
                scaleFactor: safeScale,
                fullExtent: extent,
                visualizeMask: false
            )
        }
        return current.cropped(to: extent)
    }

    public static func renderSharpeningMask(
        from image: CIImage,
        detail: DetailSettings,
        scaleFactor: Double
    ) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else {
            return image
        }
        let safeScale = max(0.05, min(1.0, scaleFactor))
        var current = image
        if detail.hasActiveColorNR {
            current = applyColorNR(to: current, detail: detail, scaleFactor: safeScale, fullExtent: extent)
        }
        if detail.hasActiveLuminanceNR {
            current = applyLuminanceNR(to: current, detail: detail, scaleFactor: safeScale, fullExtent: extent)
        }
        return applySharpening(
            to: current,
            detail: detail,
            scaleFactor: safeScale,
            fullExtent: extent,
            visualizeMask: true
        ).cropped(to: extent)
    }

    private static func applyColorNR(
        to image: CIImage,
        detail: DetailSettings,
        scaleFactor: Double,
        fullExtent: CGRect
    ) -> CIImage {
        let amount = min(1.0, max(0.0, detail.colorNoiseReduction / 100.0))
        let detail01 = min(1.0, max(0.0, detail.colorNoiseDetail / 100.0))
        let smoothness01 = min(1.0, max(0.0, detail.colorNoiseSmoothness / 100.0))
        let fineR = max(1, min(4, Int(( (2.0 + 2.0 * amount) * scaleFactor ).rounded())))
        let blotchStride = max(2, min(8, Int(((2.0 + 4.0 * smoothness01) * scaleFactor).rounded())))
        let pad = max(fineR, blotchStride) + 1

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: fullExtent),
            "params": CIVector(x: amount, y: detail01, z: smoothness01, w: scaleFactor),
            "radii": CIVector(x: Double(fineR), y: Double(blotchStride), z: Double(pad), w: 0),
        ]
        return ((try? ColorNRCIKernel.apply(
            withExtent: fullExtent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: fullExtent)
    }

    private static func applyLuminanceNR(
        to image: CIImage,
        detail: DetailSettings,
        scaleFactor: Double,
        fullExtent: CGRect
    ) -> CIImage {
        let amount = min(1.0, max(0.0, detail.luminanceNoiseReduction / 100.0))
        let detail01 = min(1.0, max(0.0, detail.luminanceNoiseDetail / 100.0))
        let contrast01 = min(1.0, max(0.0, detail.luminanceNoiseContrast / 100.0))
        let radius = max(1, min(4, Int(((1.5 + 2.5 * amount) * scaleFactor).rounded())))
        let pad = radius + 1

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: fullExtent),
            "params": CIVector(x: amount, y: detail01, z: contrast01, w: scaleFactor),
            "radii": CIVector(x: Double(radius), y: Double(pad), z: 0, w: 0),
        ]
        return ((try? LuminanceNRCIKernel.apply(
            withExtent: fullExtent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: fullExtent)
    }

    private static func applySharpening(
        to image: CIImage,
        detail: DetailSettings,
        scaleFactor: Double,
        fullExtent: CGRect,
        visualizeMask: Bool
    ) -> CIImage {
        let amount = min(1.5, max(0.0, detail.sharpeningAmount / 100.0))
        let radius = min(3.0, max(0.5, detail.sharpeningRadius))
        let detail01 = min(1.0, max(0.0, detail.sharpeningDetail / 100.0))
        let masking01 = min(1.0, max(0.0, detail.sharpeningMasking / 100.0))

        let scaledBlurRadius = max(0.35, radius * scaleFactor)
        let blurred = image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: scaledBlurRadius])
            .cropped(to: fullExtent)

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: fullExtent),
            "params": CIVector(x: amount, y: detail01, z: masking01, w: visualizeMask ? 1.0 : 0.0),
        ]
        return ((try? SharpeningCIKernel.apply(
            withExtent: fullExtent,
            inputs: [image, blurred],
            arguments: args
        )) ?? image).cropped(to: fullExtent)
    }
}

// MARK: - Shared ROI & Metal Common Helpers

private func detailKernelROI(
    arguments: [String: Any]?,
    outputRect: CGRect,
    pad: Int
) -> CGRect {
    guard let fullExtent = (arguments?["fullExtent"] as? CIVector)?.cgRectValue,
          !fullExtent.isEmpty,
          !fullExtent.isInfinite else {
        return outputRect
    }
    let clamped = outputRect.intersection(fullExtent)
    if clamped.isNull || clamped.isEmpty {
        return clamped
    }
    let p = CGFloat(max(0, pad))
    return clamped.insetBy(dx: -p, dy: -p).intersection(fullExtent)
}

private let detailMetalCommonSource = """
#include <metal_stdlib>
using namespace metal;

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

inline float3 rgbToYUV(float3 rgb) {
    float y = dot(rgb, kP3Lum);
    return float3(y, rgb.r - y, rgb.b - y);
}

inline float3 yuvToRGB(float3 yuv) {
    float y = yuv.x;
    float u = yuv.y;
    float v = yuv.z;
    float r = y + u;
    float b = y + v;
    float g = y - (kP3Lum.x * u + kP3Lum.z * v) / kP3Lum.y;
    return float3(r, g, b);
}

inline float3 readPerceptualYUV(texture2d<half, access::read> tex, int2 coord) {
    int2 clamped = clamp(coord, int2(0), int2(int(tex.get_width()) - 1, int(tex.get_height()) - 1));
    half4 s = tex.read(uint2(clamped));
    float a = sanitizeFinite(float(s.a));
    if (a <= 1e-5f) {
        return float3(0.0f);
    }
    float invA = 1.0f / a;
    float3 lin = float3(
        sanitizeFinite(float(s.r) * invA),
        sanitizeFinite(float(s.g) * invA),
        sanitizeFinite(float(s.b) * invA)
    );
    float3 p3 = float3(
        linearToP3Perceptual(lin.r),
        linearToP3Perceptual(lin.g),
        linearToP3Perceptual(lin.b)
    );
    return rgbToYUV(p3);
}
"""

// MARK: - 1. Color NR Kernel

private struct ColorNRUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var inputOrigin: SIMD2<Float>
    var inputSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var amount: Float
    var detail01: Float
    var smoothness01: Float
    var fineRadius: Int32
    var blotchStride: Int32
    var pad0: Int32
    var pad1: Int32
    var pad2: Int32
}

private final class ColorNRCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let pad = Int((arguments?["radii"] as? CIVector)?.z ?? 6)
        return detailKernelROI(arguments: arguments, outputRect: outputRect, pad: pad)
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
              let params = arguments?["params"] as? CIVector,
              let radii = arguments?["radii"] as? CIVector else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region

        var uniforms = ColorNRUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            inputOrigin: SIMD2<Float>(Float(input.region.origin.x), Float(input.region.origin.y)),
            inputSize: SIMD2<Float>(Float(max(1.0, input.region.width)), Float(max(1.0, input.region.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            amount: Float(params.x),
            detail01: Float(params.y),
            smoothness01: Float(params.z),
            fineRadius: Int32(max(1, Int(radii.x))),
            blotchStride: Int32(max(2, Int(radii.y))),
            pad0: 0,
            pad1: 0,
            pad2: 0
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<ColorNRUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "colorNRKernel") else {
            throw NSError(domain: "RawLab.Detail", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function colorNRKernel"
            ])
        }
        let state = try device.makeComputePipelineState(function: fn)

        lock.lock()
        pipelinesByDevice[key] = state
        lock.unlock()
        return state
    }

    private static let metalShaderSource = detailMetalCommonSource + """
    struct ColorNRUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 inputOrigin;
        float2 inputSize;
        float2 outputOrigin;
        float2 outputSize;
        float amount;
        float detail01;
        float smoothness01;
        int fineRadius;
        int blotchStride;
        int pad0;
        int pad1;
        int pad2;
    };

    kernel void colorNRKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant ColorNRUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        if (px < u.fullOrigin.x || px >= u.fullOrigin.x + u.fullSize.x ||
            py < u.fullOrigin.y || py >= u.fullOrigin.y + u.fullSize.y) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        int inBaseX = int(round(u.outputOrigin.x - u.inputOrigin.x)) + int(gid.x);
        int inBaseY = int(round((u.inputOrigin.y + u.inputSize.y) - (u.outputOrigin.y + u.outputSize.y))) + int(gid.y);
        int2 inCoord = clamp(int2(inBaseX, inBaseY), int2(0), int2(int(inTex.get_width()) - 1, int(inTex.get_height()) - 1));

        half4 centerSrc = inTex.read(uint2(inCoord));
        float a = sanitizeFinite(float(centerSrc.a));
        if (a <= 1e-5f) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        float3 centerYUV = readPerceptualYUV(inTex, inCoord);
        float y0 = centerYUV.x;
        float2 uv0 = centerYUV.yz;

        float sigmaY = mix(0.18f, 0.035f, u.detail01);
        float sigmaC = mix(0.32f, 0.06f, u.detail01) * (0.4f + 0.8f * u.amount);
        float inv2SigmaY2 = 0.5f / max(1e-5f, sigmaY * sigmaY);
        float inv2SigmaC2 = 0.5f / max(1e-5f, sigmaC * sigmaC);
        float spatialDenom = max(1.0f, float(u.fineRadius) * 0.7f);
        float inv2Space2 = 0.5f / (spatialDenom * spatialDenom);

        float2 sumUV = float2(0.0f);
        float sumW = 0.0f;
        int R = u.fineRadius;

        for (int dy = -R; dy <= R; ++dy) {
            for (int dx = -R; dx <= R; ++dx) {
                float3 sYUV = readPerceptualYUV(inTex, inCoord + int2(dx, dy));
                float dY = sYUV.x - y0;
                float2 dUV = sYUV.yz - uv0;
                float d2 = float(dx * dx + dy * dy);
                float w = exp(-d2 * inv2Space2 - (dY * dY) * inv2SigmaY2 - dot(dUV, dUV) * inv2SigmaC2);
                sumUV += sYUV.yz * w;
                sumW += w;
            }
        }
        float2 fineUV = sumUV / max(1e-5f, sumW);

        // Low-frequency blotch suppression pass (Smoothness)
        float2 finalUV = fineUV;
        if (u.smoothness01 > 0.01f) {
            float2 blotchSum = fineUV;
            float blotchW = 1.0f;
            float sigmaBlotchC = sigmaC * mix(1.0f, 1.8f, u.smoothness01);
            float inv2BlotchC2 = 0.5f / max(1e-5f, sigmaBlotchC * sigmaBlotchC);
            int stride = u.blotchStride;
            for (int oy = -1; oy <= 1; ++oy) {
                for (int ox = -1; ox <= 1; ++ox) {
                    if (ox == 0 && oy == 0) continue;
                    float3 sYUV = readPerceptualYUV(inTex, inCoord + int2(ox * stride, oy * stride));
                    float dY = sYUV.x - y0;
                    float2 dUV = sYUV.yz - fineUV;
                    float w = exp(-(dY * dY) * inv2SigmaY2 - dot(dUV, dUV) * inv2BlotchC2);
                    blotchSum += sYUV.yz * w;
                    blotchW += w;
                }
            }
            float2 coarseUV = blotchSum / max(1e-5f, blotchW);
            finalUV = mix(fineUV, coarseUV, u.smoothness01 * 0.72f);
        }

        float2 outUV = mix(uv0, finalUV, u.amount);
        float3 outP3 = yuvToRGB(float3(y0, outUV.x, outUV.y));
        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(outP3.r),
                p3PerceptualToLinear(outP3.g),
                p3PerceptualToLinear(outP3.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}

// MARK: - 2. Luminance NR Kernel

private struct LuminanceNRUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var inputOrigin: SIMD2<Float>
    var inputSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var amount: Float
    var detail01: Float
    var contrast01: Float
    var radius: Int32
}

private final class LuminanceNRCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let pad = Int((arguments?["radii"] as? CIVector)?.y ?? 5)
        return detailKernelROI(arguments: arguments, outputRect: outputRect, pad: pad)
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
              let params = arguments?["params"] as? CIVector,
              let radii = arguments?["radii"] as? CIVector else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region

        var uniforms = LuminanceNRUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            inputOrigin: SIMD2<Float>(Float(input.region.origin.x), Float(input.region.origin.y)),
            inputSize: SIMD2<Float>(Float(max(1.0, input.region.width)), Float(max(1.0, input.region.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            amount: Float(params.x),
            detail01: Float(params.y),
            contrast01: Float(params.z),
            radius: Int32(max(1, Int(radii.x)))
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<LuminanceNRUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "luminanceNRKernel") else {
            throw NSError(domain: "RawLab.Detail", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function luminanceNRKernel"
            ])
        }
        let state = try device.makeComputePipelineState(function: fn)

        lock.lock()
        pipelinesByDevice[key] = state
        lock.unlock()
        return state
    }

    private static let metalShaderSource = detailMetalCommonSource + """
    struct LuminanceNRUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 inputOrigin;
        float2 inputSize;
        float2 outputOrigin;
        float2 outputSize;
        float amount;
        float detail01;
        float contrast01;
        int radius;
    };

    kernel void luminanceNRKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant LuminanceNRUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        if (px < u.fullOrigin.x || px >= u.fullOrigin.x + u.fullSize.x ||
            py < u.fullOrigin.y || py >= u.fullOrigin.y + u.fullSize.y) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        int inBaseX = int(round(u.outputOrigin.x - u.inputOrigin.x)) + int(gid.x);
        int inBaseY = int(round((u.inputOrigin.y + u.inputSize.y) - (u.outputOrigin.y + u.outputSize.y))) + int(gid.y);
        int2 inCoord = clamp(int2(inBaseX, inBaseY), int2(0), int2(int(inTex.get_width()) - 1, int(inTex.get_height()) - 1));

        half4 centerSrc = inTex.read(uint2(inCoord));
        float a = sanitizeFinite(float(centerSrc.a));
        if (a <= 1e-5f) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        float3 centerYUV = readPerceptualYUV(inTex, inCoord);
        float y0 = centerYUV.x;
        float2 uv0 = centerYUV.yz;

        float sigmaY = mix(0.14f, 0.022f, u.detail01) * (0.25f + 0.95f * u.amount);
        float inv2SigmaY2 = 0.5f / max(1e-5f, sigmaY * sigmaY);
        float spatialDenom = max(0.8f, float(u.radius) * 0.65f);
        float inv2Space2 = 0.5f / (spatialDenom * spatialDenom);

        float sumBilat = 0.0f;
        float sumBilatW = 0.0f;
        float sumLocal = 0.0f;
        float sumLocalW = 0.0f;
        int R = u.radius;

        for (int dy = -R; dy <= R; ++dy) {
            for (int dx = -R; dx <= R; ++dx) {
                float sY = readPerceptualYUV(inTex, inCoord + int2(dx, dy)).x;
                float dY = sY - y0;
                float d2 = float(dx * dx + dy * dy);
                float ws = exp(-d2 * inv2Space2);
                float wb = ws * exp(-(dY * dY) * inv2SigmaY2);
                sumBilat += sY * wb;
                sumBilatW += wb;
                sumLocal += sY * ws;
                sumLocalW += ws;
            }
        }

        float yBilat = sumBilat / max(1e-5f, sumBilatW);
        float yLocal = sumLocal / max(1e-5f, sumLocalW);
        float yNR = mix(y0, yBilat, u.amount);

        // Micro-contrast recovery after strong smoothing
        float contrastBoost = u.contrast01 * u.amount * 0.65f;
        float yOut = yNR + (yNR - yLocal) * contrastBoost;
        if (y0 >= 0.0f) {
            yOut = max(0.0f, yOut);
        }

        float3 outP3 = yuvToRGB(float3(yOut, uv0.x, uv0.y));
        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(outP3.r),
                p3PerceptualToLinear(outP3.g),
                p3PerceptualToLinear(outP3.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}

// MARK: - 3. Luminance Sharpening & Mask Visualization Kernel

private struct SharpeningUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var input0Origin: SIMD2<Float>
    var input0Size: SIMD2<Float>
    var input1Origin: SIMD2<Float>
    var input1Size: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var amount: Float
    var detail01: Float
    var masking01: Float
    var visualizeMask: Float
}

private final class SharpeningCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        detailKernelROI(arguments: arguments, outputRect: outputRect, pad: 2)
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let inputs,
              inputs.count >= 2,
              let inTex = inputs[0].metalTexture,
              let blurTex = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let cmdBuf = output.metalCommandBuffer,
              let params = arguments?["params"] as? CIVector else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region
        let r0 = inputs[0].region
        let r1 = inputs[1].region

        var uniforms = SharpeningUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            input0Origin: SIMD2<Float>(Float(r0.origin.x), Float(r0.origin.y)),
            input0Size: SIMD2<Float>(Float(max(1.0, r0.width)), Float(max(1.0, r0.height))),
            input1Origin: SIMD2<Float>(Float(r1.origin.x), Float(r1.origin.y)),
            input1Size: SIMD2<Float>(Float(max(1.0, r1.width)), Float(max(1.0, r1.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            amount: Float(params.x),
            detail01: Float(params.y),
            masking01: Float(params.z),
            visualizeMask: Float(params.w)
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(blurTex, index: 1)
        encoder.setTexture(outTex, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<SharpeningUniforms>.stride, index: 0)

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
        guard let fn = library.makeFunction(name: "sharpeningKernel") else {
            throw NSError(domain: "RawLab.Detail", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function sharpeningKernel"
            ])
        }
        let state = try device.makeComputePipelineState(function: fn)

        lock.lock()
        pipelinesByDevice[key] = state
        lock.unlock()
        return state
    }

    private static let metalShaderSource = detailMetalCommonSource + """
    struct SharpeningUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 input0Origin;
        float2 input0Size;
        float2 input1Origin;
        float2 input1Size;
        float2 outputOrigin;
        float2 outputSize;
        float amount;
        float detail01;
        float masking01;
        float visualizeMask;
    };

    kernel void sharpeningKernel(
        texture2d<half, access::read> inTex [[texture(0)]],
        texture2d<half, access::read> blurTex [[texture(1)]],
        texture2d<half, access::write> outTex [[texture(2)]],
        constant SharpeningUniforms &u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
            return;
        }

        float px = u.outputOrigin.x + float(gid.x) + 0.5f;
        float py = u.outputOrigin.y + u.outputSize.y - float(gid.y) - 0.5f;
        if (px < u.fullOrigin.x || px >= u.fullOrigin.x + u.fullSize.x ||
            py < u.fullOrigin.y || py >= u.fullOrigin.y + u.fullSize.y) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        int in0X = int(round(u.outputOrigin.x - u.input0Origin.x)) + int(gid.x);
        int in0Y = int(round((u.input0Origin.y + u.input0Size.y) - (u.outputOrigin.y + u.outputSize.y))) + int(gid.y);
        int2 c0 = clamp(int2(in0X, in0Y), int2(0), int2(int(inTex.get_width()) - 1, int(inTex.get_height()) - 1));

        int in1X = int(round(u.outputOrigin.x - u.input1Origin.x)) + int(gid.x);
        int in1Y = int(round((u.input1Origin.y + u.input1Size.y) - (u.outputOrigin.y + u.outputSize.y))) + int(gid.y);
        int2 c1 = clamp(int2(in1X, in1Y), int2(0), int2(int(blurTex.get_width()) - 1, int(blurTex.get_height()) - 1));

        half4 centerSrc = inTex.read(uint2(c0));
        float a = sanitizeFinite(float(centerSrc.a));
        if (a <= 1e-5f) {
            outTex.write(half4(0.0h), gid);
            return;
        }

        float3 centerYUV = readPerceptualYUV(inTex, c0);
        float y0 = centerYUV.x;
        float2 uv0 = centerYUV.yz;
        float yBlur = readPerceptualYUV(blurTex, c1).x;

        // 3x3 luminance neighborhood for fine high-pass Detail & Sobel gradient Masking
        float tl = readPerceptualYUV(inTex, c0 + int2(-1, -1)).x;
        float tc = readPerceptualYUV(inTex, c0 + int2( 0, -1)).x;
        float tr = readPerceptualYUV(inTex, c0 + int2( 1, -1)).x;
        float ml = readPerceptualYUV(inTex, c0 + int2(-1,  0)).x;
        float mr = readPerceptualYUV(inTex, c0 + int2( 1,  0)).x;
        float bl = readPerceptualYUV(inTex, c0 + int2(-1,  1)).x;
        float bc = readPerceptualYUV(inTex, c0 + int2( 0,  1)).x;
        float br = readPerceptualYUV(inTex, c0 + int2( 1,  1)).x;

        float mean3 = (tl + tc + tr + ml + y0 + mr + bl + bc + br) * (1.0f / 9.0f);
        float gx = (tr + 2.0f * mr + br) - (tl + 2.0f * ml + bl);
        float gy = (bl + 2.0f * bc + br) - (tl + 2.0f * tc + tr);
        float gradMag = 0.25f * sqrt(gx * gx + gy * gy);
        float edgeStrength = max(gradMag, fabs(y0 - yBlur) * 1.4f);

        float edgeMask = 1.0f;
        if (u.masking01 > 1e-4f) {
            float lo = u.masking01 * 0.14f;
            float hi = lo + mix(0.08f, 0.045f, u.masking01);
            edgeMask = smoothstep(lo, hi, edgeStrength);
        }

        if (u.visualizeMask > 0.5f) {
            float linMask = p3PerceptualToLinear(clamp(edgeMask, 0.0f, 1.0f));
            outTex.write(half4(half3(linMask * a), half(a)), gid);
            return;
        }

        float usmDelta = y0 - yBlur;
        float fineDelta = y0 - mean3;
        float signal = mix(usmDelta, usmDelta * 0.65f + fineDelta * 1.15f, u.detail01);
        float delta = clamp(signal * (u.amount * 1.35f) * edgeMask, -0.35f, 0.35f);
        float yOut = y0 + delta;
        if (y0 >= 0.0f) {
            yOut = max(0.0f, yOut);
        }

        float3 outP3 = yuvToRGB(float3(yOut, uv0.x, uv0.y));
        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(outP3.r),
                p3PerceptualToLinear(outP3.g),
                p3PerceptualToLinear(outP3.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
