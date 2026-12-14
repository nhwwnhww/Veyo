import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

/// Single-pass Metal GPU optical correction processor:
/// performs Brown-Conrady radial distortion + auto black-border scaling,
/// per-channel R/B transverse chromatic aberration removal, and radial lens vignetting compensation.
public enum LensCorrectionProcessor {
    public static func prewarm(device: MTLDevice? = RenderContext.shared.metalDevice) {
        guard let device else { return }
        _ = try? LensCorrectionCIKernel.computePipeline(for: device)
    }

    internal static func computeInputROI(
        forOutputRect outputRect: CGRect,
        fullExtent: CGRect,
        parameters: ResolvedLensParameters,
        distortionAmount: Double,
        removeChromaticAberration: Bool
    ) -> CGRect {
        let distScale = max(0.0, min(2.0, distortionAmount / 100.0))
        let hasDistortion = distScale > 1e-4 && (abs(parameters.k1) > 1e-7 || abs(parameters.k2) > 1e-7 || abs(parameters.k3) > 1e-7)
        let hasCA = removeChromaticAberration && (
            abs(parameters.caRedScale - 1.0) > 1e-7 ||
            abs(parameters.caRedK1) > 1e-7 ||
            abs(parameters.caRedK2) > 1e-7 ||
            abs(parameters.caBlueScale - 1.0) > 1e-7 ||
            abs(parameters.caBlueK1) > 1e-7 ||
            abs(parameters.caBlueK2) > 1e-7
        )
        let aspect = fullExtent.width / max(1.0, fullExtent.height)
        let autoScale = (hasDistortion || hasCA)
            ? parameters.computeAutoScale(distortionScale: distScale, aspectRatioWidthOverHeight: aspect)
            : 1.0
        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: fullExtent),
            "centerFocal": CIVector(
                x: parameters.imageXCenter,
                y: parameters.imageYCenter,
                z: parameters.focalLengthX,
                w: parameters.focalLengthY
            ),
            "distortion": CIVector(
                x: parameters.k1,
                y: parameters.k2,
                z: parameters.k3,
                w: distScale
            ),
            "caRed": CIVector(
                x: parameters.caRedScale,
                y: parameters.caRedK1,
                z: parameters.caRedK2,
                w: hasCA ? 1.0 : 0.0
            ),
            "caBlue": CIVector(
                x: parameters.caBlueScale,
                y: parameters.caBlueK1,
                z: parameters.caBlueK2,
                w: autoScale
            )
        ]
        return LensCorrectionCIKernel.computeInputROI(forOutputRect: outputRect, arguments: args)
    }

    public static func apply(
        to image: CIImage,
        parameters: ResolvedLensParameters,
        distortionAmount: Double,
        vignettingAmount: Double,
        removeChromaticAberration: Bool
    ) -> CIImage {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite else { return image }

        let distScale = max(0.0, min(2.0, distortionAmount / 100.0))
        let vigScale = max(0.0, min(2.0, vignettingAmount / 100.0))

        let hasDistortion = distScale > 1e-4 && (abs(parameters.k1) > 1e-7 || abs(parameters.k2) > 1e-7 || abs(parameters.k3) > 1e-7)
        let hasVignette = vigScale > 1e-4 && (abs(parameters.v1) > 1e-7 || abs(parameters.v2) > 1e-7 || abs(parameters.v3) > 1e-7)
        let hasCA = removeChromaticAberration && (
            abs(parameters.caRedScale - 1.0) > 1e-7 ||
            abs(parameters.caRedK1) > 1e-7 ||
            abs(parameters.caRedK2) > 1e-7 ||
            abs(parameters.caBlueScale - 1.0) > 1e-7 ||
            abs(parameters.caBlueK1) > 1e-7 ||
            abs(parameters.caBlueK2) > 1e-7
        )

        guard hasDistortion || hasVignette || hasCA else {
            return image
        }

        let aspect = extent.width / max(1.0, extent.height)
        let autoScale = hasDistortion || hasCA
            ? parameters.computeAutoScale(distortionScale: distScale, aspectRatioWidthOverHeight: aspect)
            : 1.0

        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "centerFocal": CIVector(
                x: parameters.imageXCenter,
                y: parameters.imageYCenter,
                z: parameters.focalLengthX,
                w: parameters.focalLengthY
            ),
            "distortion": CIVector(
                x: parameters.k1,
                y: parameters.k2,
                z: parameters.k3,
                w: distScale
            ),
            "vignette": CIVector(
                x: parameters.v1,
                y: parameters.v2,
                z: parameters.v3,
                w: vigScale
            ),
            "caRed": CIVector(
                x: parameters.caRedScale,
                y: parameters.caRedK1,
                z: parameters.caRedK2,
                w: hasCA ? 1.0 : 0.0
            ),
            "caBlue": CIVector(
                x: parameters.caBlueScale,
                y: parameters.caBlueK1,
                z: parameters.caBlueK2,
                w: autoScale
            )
        ]

        return ((try? LensCorrectionCIKernel.apply(
            withExtent: extent,
            inputs: [image],
            arguments: args
        )) ?? image).cropped(to: extent)
    }
}

private struct LensCorrectionUniforms {
    var fullOrigin: SIMD2<Float>
    var fullSize: SIMD2<Float>
    var inputOrigin: SIMD2<Float>
    var inputSize: SIMD2<Float>
    var outputOrigin: SIMD2<Float>
    var outputSize: SIMD2<Float>
    var center: SIMD2<Float>
    var focalScale: SIMD2<Float>
    var distortionK: SIMD4<Float> // k1, k2, k3, distScale
    var vignetteV: SIMD4<Float>   // v1, v2, v3, vigScale
    var caRed: SIMD4<Float>       // scale, k1, k2, caEnabled
    var caBlue: SIMD4<Float>      // scale, k1, k2, autoScale
}

private final class LensCorrectionCIKernel: CIImageProcessorKernel {
    private static let lock = NSLock()
    private static var pipelinesByDevice: [ObjectIdentifier: MTLComputePipelineState] = [:]

    override class var outputFormat: CIFormat { .RGBAh }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(
        forInput input: Int32,
        arguments: [String: Any]?,
        outputRect: CGRect
    ) -> CGRect {
        computeInputROI(forOutputRect: outputRect, arguments: arguments)
    }

    fileprivate static func computeInputROI(
        forOutputRect outputRect: CGRect,
        arguments: [String: Any]?
    ) -> CGRect {
        guard let fullExtent = (arguments?["fullExtent"] as? CIVector)?.cgRectValue,
              !fullExtent.isEmpty,
              !fullExtent.isInfinite,
              let centerFocal = arguments?["centerFocal"] as? CIVector,
              let distortion = arguments?["distortion"] as? CIVector,
              let caRed = arguments?["caRed"] as? CIVector,
              let caBlue = arguments?["caBlue"] as? CIVector else {
            return outputRect
        }

        let clamped = outputRect.intersection(fullExtent)
        if clamped.isNull || clamped.isEmpty {
            return clamped
        }

        let isPortrait = fullExtent.width < fullExtent.height
        let normX = max(0.15, isPortrait ? centerFocal.w : centerFocal.z)
        let normY = max(0.15, isPortrait ? centerFocal.z : centerFocal.w)
        let centerU = centerFocal.x
        let centerV = 1.0 - centerFocal.y
        let distScale = distortion.w
        let k1 = distortion.x
        let k2 = distortion.y
        let k3 = distortion.z
        let caEnabled = caRed.w > 0.5
        let autoScale = max(1.0, caBlue.w)

        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity

        func accumulateSample(px: Double, py: Double) {
            let u = (px - fullExtent.minX) / fullExtent.width
            let v = (py - fullExtent.minY) / fullExtent.height
            let dx = (u - centerU) / autoScale
            let dy = (v - centerV) / autoScale
            let nx = dx / normX
            let ny = dy / normY
            let r2 = nx * nx + ny * ny
            let r4 = r2 * r2
            let r6 = r4 * r2
            let distFactor = 1.0 + distScale * (k1 * r2 + k2 * r4 + k3 * r6)

            func record(factor: Double) {
                let srcU = centerU + dx * factor
                let srcV = centerV + dy * factor
                let ciX = fullExtent.minX + srcU * fullExtent.width
                let ciY = fullExtent.minY + srcV * fullExtent.height
                if ciX < minX { minX = ciX }
                if ciX > maxX { maxX = ciX }
                if ciY < minY { minY = ciY }
                if ciY > maxY { maxY = ciY }
            }

            record(factor: distFactor)
            if caEnabled {
                let rFactor = caRed.x + caRed.y * r2 + caRed.z * r4
                let bFactor = caBlue.x + caBlue.y * r2 + caBlue.z * r4
                record(factor: distFactor * rFactor)
                record(factor: distFactor * bFactor)
            }
        }

        let steps = 8
        for iy in 0...steps {
            let ty = Double(iy) / Double(steps)
            let py = clamped.minY + ty * clamped.height
            for ix in 0...steps {
                let tx = Double(ix) / Double(steps)
                let px = clamped.minX + tx * clamped.width
                accumulateSample(px: px, py: py)
            }
        }

        let centerX = fullExtent.minX + centerU * fullExtent.width
        if centerX >= clamped.minX && centerX <= clamped.maxX {
            accumulateSample(px: centerX, py: clamped.minY)
            accumulateSample(px: centerX, py: clamped.maxY)
        }
        let centerY = fullExtent.minY + centerV * fullExtent.height
        if centerY >= clamped.minY && centerY <= clamped.maxY {
            accumulateSample(px: clamped.minX, py: centerY)
            accumulateSample(px: clamped.maxX, py: centerY)
        }

        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite, maxX >= minX, maxY >= minY else {
            return fullExtent
        }

        let pad: Double = 4.0
        let x0 = floor(minX - pad)
        let y0 = floor(minY - pad)
        let x1 = ceil(maxX + pad)
        let y1 = ceil(maxY + pad)
        let padded = CGRect(x: x0, y: y0, width: max(1.0, x1 - x0), height: max(1.0, y1 - y0))
        return padded.intersection(fullExtent)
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
              let centerFocal = arguments?["centerFocal"] as? CIVector,
              let distortion = arguments?["distortion"] as? CIVector,
              let vignette = arguments?["vignette"] as? CIVector,
              let caRed = arguments?["caRed"] as? CIVector,
              let caBlue = arguments?["caBlue"] as? CIVector else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region

        let isPortrait = fullRect.width < fullRect.height
        let rawFX = Float(max(0.15, centerFocal.z))
        let rawFY = Float(max(0.15, centerFocal.w))
        let normX = isPortrait ? rawFY : rawFX
        let normY = isPortrait ? rawFX : rawFY

        var uniforms = LensCorrectionUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            inputOrigin: SIMD2<Float>(Float(input.region.origin.x), Float(input.region.origin.y)),
            inputSize: SIMD2<Float>(Float(max(1.0, input.region.width)), Float(max(1.0, input.region.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            center: SIMD2<Float>(Float(centerFocal.x), Float(1.0 - centerFocal.y)),
            focalScale: SIMD2<Float>(normX, normY),
            distortionK: SIMD4<Float>(Float(distortion.x), Float(distortion.y), Float(distortion.z), Float(distortion.w)),
            vignetteV: SIMD4<Float>(Float(vignette.x), Float(vignette.y), Float(vignette.z), Float(vignette.w)),
            caRed: SIMD4<Float>(Float(caRed.x), Float(caRed.y), Float(caRed.z), Float(caRed.w)),
            caBlue: SIMD4<Float>(Float(caBlue.x), Float(caBlue.y), Float(caBlue.z), Float(max(1.0, caBlue.w)))
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<LensCorrectionUniforms>.stride, index: 0)

        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let threadsPerGrid = MTLSize(width: outTex.width, height: outTex.height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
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
        guard let fn = library.makeFunction(name: "lensCorrectionKernel") else {
            throw NSError(domain: "RawLab.LensCorrection", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing Metal function lensCorrectionKernel"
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

    struct LensCorrectionUniforms {
        float2 fullOrigin;
        float2 fullSize;
        float2 inputOrigin;
        float2 inputSize;
        float2 outputOrigin;
        float2 outputSize;
        float2 center;
        float2 focalScale;
        float4 distortionK; // k1, k2, k3, distScale
        float4 vignetteV;   // v1, v2, v3, vigScale
        float4 caRed;       // scale, k1, k2, caEnabled
        float4 caBlue;      // scale, k1, k2, autoScale
    };

    inline float2 fullUVToInputTexCoord(
        float2 uv,
        constant LensCorrectionUniforms &u,
        float2 inTexDims
    ) {
        float2 ciPos = u.fullOrigin + uv * u.fullSize;
        float localX = clamp(ciPos.x - u.inputOrigin.x, 0.5f, max(0.5f, u.inputSize.x - 0.5f));
        // Metal textures backing CIImageProcessorInput/Output have row 0 at CoreImage maxY
        float localY = clamp(u.inputOrigin.y + u.inputSize.y - ciPos.y, 0.5f, max(0.5f, u.inputSize.y - 0.5f));
        return float2(localX / max(1.0f, inTexDims.x), localY / max(1.0f, inTexDims.y));
    }

    kernel void lensCorrectionKernel(
        texture2d<half, access::sample> inTex [[texture(0)]],
        texture2d<half, access::write> outTex [[texture(1)]],
        constant LensCorrectionUniforms &u [[buffer(0)]],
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

        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 inTexDims = float2(float(inTex.get_width()), float(inTex.get_height()));
        float2 uv = (float2(px, py) - u.fullOrigin) / u.fullSize;

        float autoScale = max(1.0f, u.caBlue.w);
        float2 d = (uv - u.center) / autoScale;

        float2 norm = d / max(u.focalScale, float2(0.15f));
        float r2 = dot(norm, norm);
        float r4 = r2 * r2;
        float r6 = r4 * r2;

        float distScale = u.distortionK.w;
        float distFactor = 1.0f + distScale * (
            u.distortionK.x * r2 +
            u.distortionK.y * r4 +
            u.distortionK.z * r6
        );

        float2 uvG = u.center + d * distFactor;
        float2 tcG = fullUVToInputTexCoord(uvG, u, inTexDims);
        half4 centerSample = inTex.sample(linearSampler, tcG);

        half3 rgb = centerSample.rgb;
        if (u.caRed.w > 0.5f) {
            float rFactor = u.caRed.x + u.caRed.y * r2 + u.caRed.z * r4;
            float bFactor = u.caBlue.x + u.caBlue.y * r2 + u.caBlue.z * r4;
            float2 tcR = fullUVToInputTexCoord(u.center + d * (distFactor * rFactor), u, inTexDims);
            float2 tcB = fullUVToInputTexCoord(u.center + d * (distFactor * bFactor), u, inTexDims);
            rgb.r = inTex.sample(linearSampler, tcR).r;
            rgb.b = inTex.sample(linearSampler, tcB).b;
        }

        float vigScale = u.vignetteV.w;
        if (vigScale > 1e-4f) {
            float poly = 1.0f + u.vignetteV.x * r2 + u.vignetteV.y * r4 + u.vignetteV.z * r6;
            float rawGain = clamp(1.0f / max(0.25f, poly), 0.25f, 4.0f);
            float gain = 1.0f + vigScale * (rawGain - 1.0f);
            rgb *= half(gain);
        }

        outTex.write(half4(rgb, centerSample.a), gid);
    }
    """
}
