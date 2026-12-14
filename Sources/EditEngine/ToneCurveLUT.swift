import CoreGraphics
import CoreImage
import Foundation
import Metal
import simd

enum ToneCurveLUT {
    /// Evaluates monotone cubic Hermite interpolation (Fritsch-Carlson) for sorted points in [0, 1].
    static func evaluateCurve(_ points: [CurvePoint], at xValues: [Double]) -> [Double] {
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

    static func sanitizePoints(_ points: [CurvePoint]) -> [CurvePoint] {
        guard !points.isEmpty else {
            return ToneCurve.linear.points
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
        return deduped.count >= 2 ? deduped : ToneCurve.linear.points
    }

    /// Builds a combined 256-entry 1D Float LUT buffer (`entries * MemoryLayout<Float>.size` bytes)
    /// in perceptual Display P3 space for `WideGamutToneProcessor`.
    /// Returns `nil` when all tone controls are identity.
    static func buildCombined1DLUTData(settings: EditSettings, entries: Int = 256) -> Data? {
        let hasContrast = abs(settings.contrast) > 1e-6
        let hasWhites = abs(settings.whites) > 1e-6
        let hasBlacks = abs(settings.blacks) > 1e-6
        let hasHighlights = abs(settings.highlights) > 1e-6
        let hasUserCurve = !settings.toneCurve.isLinear

        guard hasContrast || hasWhites || hasBlacks || hasHighlights || hasUserCurve else {
            return nil
        }

        let b = settings.blacks / 100.0
        let w = settings.whites / 100.0
        let c = settings.contrast / 100.0
        let h = settings.highlights / 100.0

        var xs = [Double](repeating: 0, count: entries)
        for i in 0..<entries {
            var v = Double(i) / Double(entries - 1)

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

/// Non-clamping wide-gamut Metal `.RGBAh` 1D tone processor operating in `extendedLinearDisplayP3`.
/// Evaluates the 256-entry perceptual Display P3 LUT over `[0, 1]` and smoothly continues negative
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
        let extent = image.extent
        guard !extent.isEmpty,
              !extent.isInfinite,
              lutData.count == lutEntries * MemoryLayout<Float>.size else {
            return image
        }

        let clampedRecovery = max(0.0, min(1.0, highlightRecovery))
        let args: [String: Any] = [
            "fullExtent": CIVector(cgRect: extent),
            "lutData": lutData,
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
    var topSlope: Float
    var botSlope: Float
    var highlightRecovery: Float
    var pad: Float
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
              let lutData = arguments?["lutData"] as? Data,
              lutData.count == WideGamutToneProcessor.lutEntries * MemoryLayout<Float>.size else {
            return
        }

        let pipeline = try computePipeline(for: cmdBuf.device)
        let fullRect = (arguments?["fullExtent"] as? CIVector)?.cgRectValue ?? output.region
        let highlightRecovery = Float((arguments?["highlightRecovery"] as? NSNumber)?.doubleValue ?? 0.0)

        let (botSlope, topSlope) = lutData.withUnsafeBytes { raw -> (Float, Float) in
            let ptr = raw.bindMemory(to: Float.self)
            let count = ptr.count
            let rawTop = (ptr[count - 1] - ptr[max(0, count - 9)]) / (8.0 / Float(max(1, count - 1)))
            let rawBot = (ptr[min(count - 1, 5)] - ptr[0]) / (5.0 / Float(max(1, count - 1)))
            return (
                min(1.8, max(0.25, rawBot)),
                min(1.8, max(0.25, rawTop))
            )
        }

        var uniforms = WideGamutToneUniforms(
            fullOrigin: SIMD2<Float>(Float(fullRect.origin.x), Float(fullRect.origin.y)),
            fullSize: SIMD2<Float>(Float(max(1.0, fullRect.width)), Float(max(1.0, fullRect.height))),
            outputOrigin: SIMD2<Float>(Float(output.region.origin.x), Float(output.region.origin.y)),
            outputSize: SIMD2<Float>(Float(max(1.0, output.region.width)), Float(max(1.0, output.region.height))),
            topSlope: topSlope,
            botSlope: botSlope,
            highlightRecovery: max(0.0, min(1.0, highlightRecovery)),
            pad: 0.0
        )

        guard let encoder = cmdBuf.makeComputeCommandEncoder() else { return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<WideGamutToneUniforms>.stride, index: 0)
        lutData.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                encoder.setBytes(base, length: lutData.count, index: 1)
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
        float topSlope;
        float botSlope;
        float highlightRecovery;
        float pad;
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

    inline float sampleExtendedLUT(float v, constant float *lut, constant WideGamutToneUniforms &u) {
        if (v < 0.0f) {
            return lut[0] + u.botSlope * v;
        }
        if (v > 1.0f) {
            float d = v - 1.0f;
            float baseExt = d + (u.topSlope - 1.0f) * (d / (1.0f + d));
            float recExt = u.topSlope * (0.45f * d + 0.55f * log(1.0f + d));
            return lut[255] + mix(baseExt, recExt, u.highlightRecovery);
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
        constant float *lut [[buffer(1)]],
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
        float3 graded = float3(
            sampleExtendedLUT(p3.r, lut, u),
            sampleExtendedLUT(p3.g, lut, u),
            sampleExtendedLUT(p3.b, lut, u)
        );
        float3 outLin = clamp(
            float3(
                p3PerceptualToLinear(graded.r),
                p3PerceptualToLinear(graded.g),
                p3PerceptualToLinear(graded.b)
            ),
            float3(-32.0f),
            float3(512.0f)
        );

        outTex.write(half4(half3(outLin * a), half(a)), gid);
    }
    """
}
