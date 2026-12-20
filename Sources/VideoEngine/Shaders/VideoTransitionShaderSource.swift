import EditEngine
import Foundation

/// Runtime-compiled MSL source for the dual-input 16-bit float (`.rgba16Float`) video transition kernel.
/// Uses mirrored-repeat sampling so directional blur, whip stretch, zoom-out, and spin never reveal black edges.
public enum VideoTransitionShaderSource {
    public static let kernelName = "video_transition_kernel"

    /// Byte-for-byte mirror of the MSL `TransitionUniforms` struct (32 bytes aligned).
    public struct TransitionUniforms: Sendable {
        public var effectType: UInt32
        public var progress: Float
        public var param0: Float
        public var param1: Float
        public var aspectRatio: Float
        public var pad0: Float
        public var pad1: Float
        public var pad2: Float

        public init(
            effectType: UInt32,
            progress: Float,
            param0: Float = 0,
            param1: Float = 0,
            aspectRatio: Float = 16.0 / 9.0
        ) {
            self.effectType = effectType
            self.progress = progress
            self.param0 = param0
            self.param1 = param1
            self.aspectRatio = aspectRatio
            self.pad0 = 0
            self.pad1 = 0
            self.pad2 = 0
        }
    }

    public static func makeUniforms(
        for transition: TimelineTransition,
        easedProgress: Float,
        width: Int,
        height: Int
    ) -> TransitionUniforms {
        let clampedProgress = easedProgress.isFinite ? min(max(0.0, easedProgress), 1.0) : 0.0
        let aspect = Float(max(1, width)) / Float(max(1, height))
        let params = transition.parameters

        let effectType: UInt32
        let p0: Float
        let p1: Float

        switch transition.effectID {
        case "cross_dissolve":
            effectType = 0
            p0 = Float(params["intensity"] ?? 0.5)
            p1 = 0
        case "dip_to_black":
            effectType = 1
            p0 = Float(params["holdBlack"] ?? 0.15)
            p1 = 0
        case "blur_left", "whip_pan":
            effectType = 2
            p0 = Float(params["intensity"] ?? 0.7)
            p1 = Float(params["angle"] ?? 0.0)
        case "blur_up":
            effectType = 3
            p0 = Float(params["intensity"] ?? 0.7)
            p1 = Float(params["angle"] ?? 0.0)
        case "stretch_left":
            effectType = 4
            p0 = Float(params["stretch"] ?? 1.0)
            p1 = Float(params["motionBlur"] ?? 0.65)
        case "stretch_right":
            effectType = 5
            p0 = Float(params["stretch"] ?? 1.0)
            p1 = Float(params["motionBlur"] ?? 0.65)
        case "zoom_out", "zoom_blur":
            effectType = 6
            p0 = Float(params["scale"] ?? 1.65)
            p1 = Float(params["radialBlur"] ?? 0.55)
        case "spin_cw":
            effectType = 7
            p0 = Float(params["rotationDegrees"] ?? 90.0)
            p1 = Float(params["zoomFill"] ?? 1.25)
        case "rgb_glitch":
            effectType = 8
            p0 = Float(params["intensity"] ?? 0.75)
            p1 = 0
        default:
            effectType = 0
            p0 = Float(params["intensity"] ?? 0.5)
            p1 = 0
        }

        return TransitionUniforms(
            effectType: effectType,
            progress: clampedProgress,
            param0: p0.isFinite ? p0 : 0,
            param1: p1.isFinite ? p1 : 0,
            aspectRatio: aspect
        )
    }

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct TransitionUniforms {
        uint effectType;
        float progress;
        float param0;
        float param1;
        float aspectRatio;
        float pad0;
        float pad1;
        float pad2;
    };

    inline float4 sampleDirectionalBlur(
        texture2d<float, access::sample> tex,
        sampler s,
        float2 uv,
        float2 dir,
        float strength
    ) {
        if (strength <= 0.0005f) {
            return tex.sample(s, uv);
        }
        constexpr int halfTaps = 6;
        float4 acc = float4(0.0f);
        float weightSum = 0.0f;
        for (int i = -halfTaps; i <= halfTaps; ++i) {
            float t = float(i) / float(halfTaps);
            float w = 1.0f - 0.55f * abs(t);
            acc += tex.sample(s, uv + dir * (t * strength)) * w;
            weightSum += w;
        }
        return acc / max(weightSum, 1e-4f);
    }

    inline float4 sampleRadialBlur(
        texture2d<float, access::sample> tex,
        sampler s,
        float2 uv,
        float strength
    ) {
        if (strength <= 0.0005f) {
            return tex.sample(s, uv);
        }
        float2 center = float2(0.5f, 0.5f);
        float2 delta = uv - center;
        constexpr int taps = 9;
        float4 acc = float4(0.0f);
        float weightSum = 0.0f;
        for (int i = 0; i < taps; ++i) {
            float t = float(i) / float(taps - 1);
            float w = 1.0f - 0.45f * t;
            float scale = 1.0f - strength * 0.22f * t;
            acc += tex.sample(s, center + delta * scale) * w;
            weightSum += w;
        }
        return acc / max(weightSum, 1e-4f);
    }

    inline float2 rotateAroundCenter(float2 uv, float radians, float aspect, float zoom) {
        float2 p = uv - float2(0.5f, 0.5f);
        p.x *= aspect;
        float c = cos(radians);
        float s = sin(radians);
        float2 r = float2(p.x * c - p.y * s, p.x * s + p.y * c);
        r /= max(zoom, 0.5f);
        r.x /= max(aspect, 0.05f);
        return r + float2(0.5f, 0.5f);
    }

    inline float hash12(float2 p) {
        float3 p3 = fract(float3(p.xyx) * 0.1031f);
        p3 += dot(p3, p3.yzx + 33.33f);
        return fract((p3.x + p3.y) * p3.z);
    }

    kernel void video_transition_kernel(
        texture2d<float, access::sample> texA [[texture(0)]],
        texture2d<float, access::sample> texB [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        constant TransitionUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        constexpr sampler linearMirror(coord::normalized, address::mirrored_repeat, filter::linear);
        float2 uv = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
        float p = clamp(u.progress, 0.0f, 1.0f);

        // Exact identity at transition endpoints.
        if (p <= 0.0001f) {
            outTex.write(texA.sample(linearMirror, uv), gid);
            return;
        }
        if (p >= 0.9999f) {
            outTex.write(texB.sample(linearMirror, uv), gid);
            return;
        }

        float envelope = sin(p * 3.14159265f);
        float4 color = float4(0.0f, 0.0f, 0.0f, 1.0f);

        switch (u.effectType) {
        case 0: { // cross_dissolve
            float softness = clamp(u.param0, 0.0f, 1.0f);
            float blend = mix(p, smoothstep(0.0f, 1.0f, p), softness);
            float4 a = texA.sample(linearMirror, uv);
            float4 b = texB.sample(linearMirror, uv);
            color = mix(a, b, blend);
            break;
        }

        case 1: { // dip_to_black
            float hold = clamp(u.param0, 0.0f, 0.4f);
            float halfWindow = max(0.05f, (1.0f - hold) * 0.5f);
            if (p < halfWindow) {
                float fade = 1.0f - smoothstep(0.0f, 1.0f, p / halfWindow);
                color = float4(texA.sample(linearMirror, uv).rgb * fade, 1.0f);
            } else if (p > (1.0f - halfWindow)) {
                float fade = smoothstep(0.0f, 1.0f, (p - (1.0f - halfWindow)) / halfWindow);
                color = float4(texB.sample(linearMirror, uv).rgb * fade, 1.0f);
            } else {
                color = float4(0.0f, 0.0f, 0.0f, 1.0f);
            }
            break;
        }

        case 2: { // blur_left / whip_pan
            float intensity = clamp(u.param0, 0.0f, 1.0f);
            float angleRad = u.param1 * (3.14159265f / 180.0f);
            float2 dir = float2(cos(angleRad), sin(angleRad));
            float shiftAmt = 0.28f;
            float2 uvA = uv + dir * (p * shiftAmt);
            float2 uvB = uv - dir * ((1.0f - p) * shiftAmt);
            float blurAmt = envelope * intensity * 0.11f;
            float4 a = sampleDirectionalBlur(texA, linearMirror, uvA, dir, blurAmt);
            float4 b = sampleDirectionalBlur(texB, linearMirror, uvB, dir, blurAmt);
            color = mix(a, b, smoothstep(0.12f, 0.88f, p));
            break;
        }

        case 3: { // blur_up
            float intensity = clamp(u.param0, 0.0f, 1.0f);
            float angleRad = (90.0f + u.param1) * (3.14159265f / 180.0f);
            float2 dir = float2(cos(angleRad), sin(angleRad));
            float shiftAmt = 0.28f;
            float2 uvA = uv + dir * (p * shiftAmt);
            float2 uvB = uv - dir * ((1.0f - p) * shiftAmt);
            float blurAmt = envelope * intensity * 0.11f;
            float4 a = sampleDirectionalBlur(texA, linearMirror, uvA, dir, blurAmt);
            float4 b = sampleDirectionalBlur(texB, linearMirror, uvB, dir, blurAmt);
            color = mix(a, b, smoothstep(0.12f, 0.88f, p));
            break;
        }

        case 4: // stretch_left
        case 5: { // stretch_right
            float dirSign = (u.effectType == 4) ? 1.0f : -1.0f;
            float stretch = clamp(u.param0, 0.2f, 2.0f);
            float motionBlur = clamp(u.param1, 0.0f, 1.0f);
            float warp = envelope * stretch;
            float horizDist = abs(uv.x - 0.5f) * 2.0f;
            float stretchScale = 1.0f + warp * (0.65f + 0.55f * horizDist);
            float2 uvA = float2((uv.x - 0.5f) * stretchScale + 0.5f + dirSign * p * 0.48f, uv.y);
            float2 uvB = float2((uv.x - 0.5f) * stretchScale + 0.5f - dirSign * (1.0f - p) * 0.48f, uv.y);
            float blurAmt = envelope * motionBlur * 0.14f;
            float4 a = sampleDirectionalBlur(texA, linearMirror, uvA, float2(dirSign, 0.0f), blurAmt);
            float4 b = sampleDirectionalBlur(texB, linearMirror, uvB, float2(dirSign, 0.0f), blurAmt);
            color = mix(a, b, smoothstep(0.20f, 0.80f, p));
            break;
        }

        case 6: { // zoom_out / zoom_blur
            float maxScale = max(1.1f, u.param0);
            float radialBlur = clamp(u.param1, 0.0f, 1.0f);
            float scaleA = mix(1.0f, maxScale, p);
            float scaleB = mix(1.0f / maxScale, 1.0f, p);
            float2 center = float2(0.5f, 0.5f);
            float2 uvA = center + (uv - center) * scaleA;
            float2 uvB = center + (uv - center) * scaleB;
            float blurAmt = envelope * radialBlur;
            float4 a = sampleRadialBlur(texA, linearMirror, uvA, blurAmt);
            float4 b = sampleRadialBlur(texB, linearMirror, uvB, blurAmt);
            color = mix(a, b, smoothstep(0.15f, 0.85f, p));
            break;
        }

        case 7: { // spin_cw
            float totalRad = u.param0 * (3.14159265f / 180.0f);
            float zoomFill = clamp(u.param1, 1.0f, 1.6f);
            float zoom = mix(1.0f, zoomFill, envelope);
            float angleA = p * totalRad;
            float angleB = -(1.0f - p) * totalRad;
            float spinBlur = envelope * 0.08f;
            float4 accA = float4(0.0f);
            float4 accB = float4(0.0f);
            constexpr int taps = 5;
            for (int i = 0; i < taps; ++i) {
                float off = (float(i) / float(taps - 1) - 0.5f) * spinBlur * totalRad;
                float2 uvA = rotateAroundCenter(uv, angleA + off, u.aspectRatio, zoom);
                float2 uvB = rotateAroundCenter(uv, angleB + off, u.aspectRatio, zoom);
                accA += texA.sample(linearMirror, uvA);
                accB += texB.sample(linearMirror, uvB);
            }
            color = mix(accA / float(taps), accB / float(taps), smoothstep(0.18f, 0.82f, p));
            break;
        }

        case 8: { // rgb_glitch
            float intensity = clamp(u.param0, 0.0f, 1.0f);
            float band = floor(uv.y * 28.0f);
            float jitter = (hash12(float2(band, floor(p * 18.0f))) - 0.5f) * 0.09f * envelope * intensity;
            float chroma = 0.025f * envelope * intensity;
            float2 uvShift = float2(uv.x + jitter, uv.y);
            float4 baseA = float4(
                texA.sample(linearMirror, uvShift + float2(chroma, 0.0f)).r,
                texA.sample(linearMirror, uvShift).g,
                texA.sample(linearMirror, uvShift - float2(chroma, 0.0f)).b,
                1.0f
            );
            float4 baseB = float4(
                texB.sample(linearMirror, uvShift - float2(chroma, 0.0f)).r,
                texB.sample(linearMirror, uvShift).g,
                texB.sample(linearMirror, uvShift + float2(chroma, 0.0f)).b,
                1.0f
            );
            float scanline = 1.0f - 0.08f * envelope * intensity * step(0.5f, fract(uv.y * 120.0f));
            color = float4(mix(baseA.rgb, baseB.rgb, smoothstep(0.2f, 0.8f, p)) * scanline, 1.0f);
            break;
        }

        default: {
            float4 a = texA.sample(linearMirror, uv);
            float4 b = texB.sample(linearMirror, uv);
            color = mix(a, b, p);
            break;
        }
        }

        outTex.write(float4(color.rgb, 1.0f), gid);
    }
    """
}
