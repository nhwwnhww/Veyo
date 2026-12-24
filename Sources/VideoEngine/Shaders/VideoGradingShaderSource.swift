import Foundation

/// Runtime-compiled MSL source for the 10-bit+ video grading and viewport presentation passes.
public enum VideoGradingShaderSource {
    public static let gradeKernelName = "video_grade_kernel"
    public static let displayVertexName = "video_display_vertex"
    public static let displayFragmentName = "video_display_fragment"

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    constant uint FLAG_INPUT_IS_RGBA       = 1u << 0;
    constant uint FLAG_BYPASS_CST          = 1u << 1;
    constant uint FLAG_INPUT_IS_CLOG3      = 1u << 2;
    constant uint FLAG_OUTPUT_IS_P3        = 1u << 3;
    constant uint FLAG_SOFT_ROLLOFF        = 1u << 4;
    constant uint FLAG_HAS_LUT             = 1u << 5;
    constant uint FLAG_LUT_AT_CAMERA_INPUT = 1u << 6;
    constant uint FLAG_LUT_TETRAHEDRAL     = 1u << 7;
    constant uint FLAG_HAS_PRIMARY_GRADE   = 1u << 8;
    constant uint FLAG_HAS_CURVES          = 1u << 9;
    constant uint FLAG_HAS_HSL             = 1u << 10;
    constant uint FLAG_INPUT_IS_APPLE_LOG  = 1u << 11;
    constant uint FLAG_HAS_EFFECTS         = 1u << 12;
    constant uint FLAG_HAS_DENOISE         = 1u << 13;
    constant uint FLAG_HAS_PREV_FRAME      = 1u << 14;

    constant uint BYPASS_PRIMARY = 1u << 0;
    constant uint BYPASS_CURVES  = 1u << 1;
    constant uint BYPASS_HSL     = 1u << 2;
    constant uint BYPASS_LUT     = 1u << 4;

    struct GradingUniforms {
        float3x3 ycbcrToRGB;
        float3x3 gamutMatrix;
        float4 ycbcrParams0;        // (codeScale, lumaOffset, lumaRange, chromaOffset)
        float4 ycbcrParams1;        // (chromaRange, legalToCodeScale, legalToCodeOffset, lutIntensity)
        float4 lutDomainMinAndSize; // (domainMin.r, domainMin.g, domainMin.b, lutDimension)
        float4 lutDomainMax;        // (domainMax.r, domainMax.g, domainMax.b, unused)
        uint flags;
        uint rotationQuarterTurns;
        uint isMirrored;
        uint bypassGrading;
        uint pipelineBypassFlags;
        uint pad1;
        uint pad2;
        uint pad3;
        float4 primaryBasic0;       // (exposureEV, contrastNorm, highlightsNorm, shadowsNorm)
        float4 primaryBasic1;       // (tempNorm, tintNorm, saturationScale, unused)
        float4 primaryLift;         // (r, g, b, master)
        float4 primaryGamma;        // (r, g, b, master)
        float4 primaryGain;         // (r, g, b, master)
        float4 cropRect;            // (minX, minY, width, height)
        float4 hslBands[8];         // R, O, Y, G, A, B, P, M: (hueNorm, satNorm, lumNorm, 0)
        float4 denoiseParams;       // (spatialStrength, temporalStrength, chromaStrength, detailPreservation)
    };

    struct ViewportDisplayUniforms {
        float3x3 displayMatrix;
        float4 rectTransform;   // (scaleX, scaleY, offsetX, offsetY) in NDC
        float4 backgroundColor; // linear Display P3 (r, g, b, a)
        float4 displayParams;   // (transferMode: 0=Rec709InvOETF, 1=sRGBDecode, 0, 0, 0)
    };

    inline float canonLog3DecodeScalar(float t) {
        float x;
        if (t < 0.097465473f) {
            x = -(pow(10.0f, (0.12783901f - t) / 0.36726845f) - 1.0f) / 14.98325f;
        } else if (t <= 0.152778907f) {
            x = (t - 0.12512219f) / 1.9754798f;
        } else {
            x = (pow(10.0f, (t - 0.12240537f) / 0.36726845f) - 1.0f) / 14.98325f;
        }
        return x * 0.9f;
    }

    inline float3 canonLog3Decode(float3 t) {
        return float3(
            canonLog3DecodeScalar(t.r),
            canonLog3DecodeScalar(t.g),
            canonLog3DecodeScalar(t.b)
        );
    }

    inline float appleLogDecodeScalar(float p) {
        constexpr float r0 = -0.05641088f;
        constexpr float c = 47.28711236f;
        constexpr float beta = 0.00964052f;
        constexpr float gamma = 0.08550479f;
        constexpr float delta = 0.69336945f;
        constexpr float pt = 0.20855528f;
        if (p >= pt) {
            return exp2((p - delta) / gamma) - beta;
        } else if (p >= 0.0f) {
            return sqrt(p / c) + r0;
        }
        return r0;
    }

    inline float3 appleLogDecode(float3 p) {
        return float3(
            appleLogDecodeScalar(p.r),
            appleLogDecodeScalar(p.g),
            appleLogDecodeScalar(p.b)
        );
    }

    inline float rec709InverseOETFScalar(float encoded) {
        float e = max(encoded, 0.0f);
        return (e < 0.081f) ? (e / 4.5f) : pow((e + 0.099f) / 1.099f, 1.0f / 0.45f);
    }

    inline float3 rec709InverseOETF(float3 encoded) {
        return float3(
            rec709InverseOETFScalar(encoded.r),
            rec709InverseOETFScalar(encoded.g),
            rec709InverseOETFScalar(encoded.b)
        );
    }

    inline float rec709OETFScalar(float linear) {
        float l = max(linear, 0.0f);
        return (l < 0.018f) ? (4.5f * l) : (1.099f * pow(l, 0.45f) - 0.099f);
    }

    inline float3 rec709OETF(float3 linear) {
        return float3(
            rec709OETFScalar(linear.r),
            rec709OETFScalar(linear.g),
            rec709OETFScalar(linear.b)
        );
    }

    inline float srgbEncodeScalar(float linear) {
        float l = max(linear, 0.0f);
        return (l <= 0.0031308f) ? (12.92f * l) : (1.055f * pow(l, 1.0f / 2.4f) - 0.055f);
    }

    inline float3 srgbEncode(float3 linear) {
        return float3(
            srgbEncodeScalar(linear.r),
            srgbEncodeScalar(linear.g),
            srgbEncodeScalar(linear.b)
        );
    }

    inline float srgbDecodeScalar(float encoded) {
        float e = max(encoded, 0.0f);
        return (e <= (0.0031308f * 12.92f)) ? (e / 12.92f) : pow((e + 0.055f) / 1.055f, 2.4f);
    }

    inline float3 srgbDecode(float3 encoded) {
        return float3(
            srgbDecodeScalar(encoded.r),
            srgbDecodeScalar(encoded.g),
            srgbDecodeScalar(encoded.b)
        );
    }

    inline float softRollOffScalar(float linear) {
        float c = max(linear, 0.0f);
        if (c <= 0.75f) {
            return c;
        }
        float scaled = min((c - 0.75f) / 0.25f, 20.0f);
        return 0.75f + 0.25f * tanh(scaled);
    }

    inline float3 softRollOff(float3 linear) {
        return float3(
            softRollOffScalar(linear.r),
            softRollOffScalar(linear.g),
            softRollOffScalar(linear.b)
        );
    }

    inline float3 applyPrimaryGrade(float3 c, constant GradingUniforms& u) {
        const float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);

        c *= exp2(u.primaryBasic0.x);

        float temp = u.primaryBasic1.x;
        float tint = u.primaryBasic1.y;
        float3 wb = float3(
            exp2(temp * 0.45f + tint * 0.20f),
            exp2(-tint * 0.25f),
            exp2(-temp * 0.45f + tint * 0.20f)
        );
        wb /= max(dot(wb, lumaW), 1e-4f);
        c *= wb;

        float3 liftVec = u.primaryLift.xyz * 0.25f + float3(u.primaryLift.w * 0.20f);
        float3 gainVec = max(float3(1.0f) + u.primaryGain.xyz * 0.65f + float3(u.primaryGain.w * 0.65f), float3(0.05f));
        float3 gammaExp = exp2(-(u.primaryGamma.xyz * 0.55f + float3(u.primaryGamma.w * 0.55f)));
        c = c * gainVec + liftVec * (1.0f - clamp(c, 0.0f, 1.0f));
        c = pow(max(c, float3(0.0f)), gammaExp);

        float contrast = u.primaryBasic0.y;
        if (abs(contrast) > 1e-5f) {
            float p = exp2(contrast * 0.9f);
            c = 0.18f * pow(max(c, float3(0.0f)) / 0.18f, float3(p));
        }

        float luma = max(dot(max(c, float3(0.0f)), lumaW), 0.0f);
        float shadowW = exp(-luma / 0.18f);
        float highW = smoothstep(0.18f, 1.0f, luma);
        c *= exp2(u.primaryBasic0.w * 1.15f * shadowW + u.primaryBasic0.z * 1.15f * highW);

        float sat = max(u.primaryBasic1.z, 0.0f);
        float outLuma = dot(c, lumaW);
        c = mix(float3(outLuma), c, sat);
        return max(c, float3(0.0f));
    }

    inline float sampleCurveChannel(
        texture2d<float, access::sample> curvesTex,
        float x,
        uint channel
    ) {
        constexpr sampler curveSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float u = (clamp(x, 0.0f, 1.0f) * 255.0f + 0.5f) / 256.0f;
        float4 s = curvesTex.sample(curveSampler, float2(u, 0.5f));
        if (channel == 0u) return s.r;
        if (channel == 1u) return s.g;
        if (channel == 2u) return s.b;
        return s.a;
    }

    inline float3 applyCurves(
        float3 linearRGB,
        texture2d<float, access::sample> curvesTex
    ) {
        float3 clamped = clamp(linearRGB, 0.0f, 1.0f);
        float3 over = max(linearRGB - 1.0f, float3(0.0f));
        float3 p = pow(clamped, float3(1.0f / 2.2f));

        // Master Luma curve preserving chromatic ratios
        const float3 lumaW = float3(0.2126f, 0.7152f, 0.0722f);
        float lum = clamp(dot(p, lumaW), 0.0f, 1.0f);
        float mappedLum = sampleCurveChannel(curvesTex, lum, 3u);
        if (lum > 1e-4f) {
            p = clamp(p * (mappedLum / lum), 0.0f, 1.0f);
        } else {
            p = float3(mappedLum);
        }

        // Per-channel R / G / B curves
        p.r = sampleCurveChannel(curvesTex, p.r, 0u);
        p.g = sampleCurveChannel(curvesTex, p.g, 1u);
        p.b = sampleCurveChannel(curvesTex, p.b, 2u);

        return pow(clamp(p, 0.0f, 1.0f), float3(2.2f)) + over;
    }

    inline float3 rgbToHSL(float3 c) {
        float cMax = max(c.r, max(c.g, c.b));
        float cMin = min(c.r, min(c.g, c.b));
        float delta = cMax - cMin;
        float l = 0.5f * (cMax + cMin);
        float s = 0.0f;
        float h = 0.0f;
        if (delta > 1e-5f) {
            s = (l < 0.5f) ? (delta / max(cMax + cMin, 1e-5f)) : (delta / max(2.0f - cMax - cMin, 1e-5f));
            if (cMax == c.r) {
                h = (c.g - c.b) / delta + ((c.g < c.b) ? 6.0f : 0.0f);
            } else if (cMax == c.g) {
                h = (c.b - c.r) / delta + 2.0f;
            } else {
                h = (c.r - c.g) / delta + 4.0f;
            }
            h /= 6.0f;
        }
        return float3(h, clamp(s, 0.0f, 1.0f), clamp(l, 0.0f, 1.0f));
    }

    inline float hueToRGBChannel(float p, float q, float t) {
        float tt = t - floor(t);
        if (tt < (1.0f / 6.0f)) return p + (q - p) * 6.0f * tt;
        if (tt < 0.5f) return q;
        if (tt < (2.0f / 3.0f)) return p + (q - p) * ((2.0f / 3.0f) - tt) * 6.0f;
        return p;
    }

    inline float3 hslToRGB(float3 hsl) {
        float h = hsl.x - floor(hsl.x);
        float s = clamp(hsl.y, 0.0f, 1.0f);
        float l = clamp(hsl.z, 0.0f, 1.0f);
        if (s <= 1e-5f) {
            return float3(l);
        }
        float q = (l < 0.5f) ? (l * (1.0f + s)) : (l + s - l * s);
        float p = 2.0f * l - q;
        return float3(
            hueToRGBChannel(p, q, h + (1.0f / 3.0f)),
            hueToRGBChannel(p, q, h),
            hueToRGBChannel(p, q, h - (1.0f / 3.0f))
        );
    }

    inline float3 applyHSL8Band(float3 linearRGB, constant GradingUniforms& u) {
        float3 clamped = clamp(linearRGB, 0.0f, 1.0f);
        float3 over = max(linearRGB - 1.0f, float3(0.0f));
        float3 perceptual = pow(clamped, float3(1.0f / 2.2f));
        float3 hsl = rgbToHSL(perceptual);

        float satMask = smoothstep(0.015f, 0.12f, hsl.y);
        if (satMask <= 1e-5f) {
            return linearRGB;
        }

        const float centers[8] = { 0.0f, 30.0f, 60.0f, 120.0f, 180.0f, 240.0f, 275.0f, 315.0f };
        const float radii[8]   = { 35.0f, 30.0f, 45.0f, 60.0f, 60.0f, 45.0f, 40.0f, 45.0f };
        float hDeg = hsl.x * 360.0f;

        float weightSum = 0.0f;
        float hueDelta = 0.0f;
        float satDelta = 0.0f;
        float lumDelta = 0.0f;

        for (int i = 0; i < 8; ++i) {
            float d = abs(hDeg - centers[i]);
            d = min(d, 360.0f - d);
            float w = smoothstep(radii[i], 0.0f, d);
            weightSum += w;
            float4 adj = u.hslBands[i];
            hueDelta += w * adj.x;
            satDelta += w * adj.y;
            lumDelta += w * adj.z;
        }

        float norm = max(weightSum, 1.0f);
        hueDelta = (hueDelta / norm) * satMask;
        satDelta = (satDelta / norm) * satMask;
        lumDelta = (lumDelta / norm) * satMask;

        hsl.x = fract(hsl.x + hueDelta * (30.0f / 360.0f) + 1.0f);
        hsl.y = clamp(hsl.y * max(0.0f, 1.0f + satDelta), 0.0f, 1.0f);
        hsl.z = clamp(hsl.z + lumDelta * 0.35f, 0.0f, 1.0f);

        float3 outPerceptual = hslToRGB(hsl);
        return pow(clamp(outPerceptual, 0.0f, 1.0f), float3(2.2f)) + over;
    }

    inline float3 sampleLUTTetrahedral(
        texture3d<float, access::sample> lutTex,
        float3 uvw,
        float dim
    ) {
        float maxIdx = max(dim - 1.0f, 1.0f);
        float3 scaled = clamp(uvw, 0.0f, 1.0f) * maxIdx;
        uint maxU = uint(max(int(dim) - 1, 0));
        uint3 i0 = min(uint3(floor(scaled)), uint3(maxU));
        uint3 i1 = min(i0 + 1u, uint3(maxU));
        float3 f = scaled - float3(i0);

        float3 c000 = lutTex.read(i0).rgb;
        float3 c111 = lutTex.read(i1).rgb;

        if (f.x >= f.y && f.y >= f.z) {
            float3 c100 = lutTex.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c110 = lutTex.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return (1.0f - f.x) * c000 + (f.x - f.y) * c100 + (f.y - f.z) * c110 + f.z * c111;
        } else if (f.x >= f.z && f.z > f.y) {
            float3 c100 = lutTex.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c101 = lutTex.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return (1.0f - f.x) * c000 + (f.x - f.z) * c100 + (f.z - f.y) * c101 + f.y * c111;
        } else if (f.z > f.x && f.x >= f.y) {
            float3 c001 = lutTex.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c101 = lutTex.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return (1.0f - f.z) * c000 + (f.z - f.x) * c001 + (f.x - f.y) * c101 + f.y * c111;
        } else if (f.y > f.x && f.x >= f.z) {
            float3 c010 = lutTex.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c110 = lutTex.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return (1.0f - f.y) * c000 + (f.y - f.x) * c010 + (f.x - f.z) * c110 + f.z * c111;
        } else if (f.y >= f.z && f.z > f.x) {
            float3 c010 = lutTex.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c011 = lutTex.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return (1.0f - f.y) * c000 + (f.y - f.z) * c010 + (f.z - f.x) * c011 + f.x * c111;
        } else {
            float3 c001 = lutTex.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c011 = lutTex.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return (1.0f - f.z) * c000 + (f.z - f.y) * c001 + (f.y - f.x) * c011 + f.x * c111;
        }
    }

    inline float3 sampleLUT(
        texture3d<float, access::sample> lutTex,
        float3 rgb,
        constant GradingUniforms& u
    ) {
        float3 domainMin = u.lutDomainMinAndSize.xyz;
        float3 domainSpan = max(u.lutDomainMax.xyz - domainMin, float3(1e-6f));
        float3 uvw = clamp((rgb - domainMin) / domainSpan, 0.0f, 1.0f);
        float dim = max(u.lutDomainMinAndSize.w, 2.0f);

        if ((u.flags & FLAG_LUT_TETRAHEDRAL) != 0u) {
            return sampleLUTTetrahedral(lutTex, uvw, dim);
        }
        constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 texCoord = (uvw * (dim - 1.0f) + 0.5f) / dim;
        return lutTex.sample(lutSampler, texCoord).rgb;
    }

    kernel void video_grade_kernel(
        texture2d<float, access::read> lumaTex [[texture(0)]],
        texture2d<float, access::sample> chromaTex [[texture(1)]],
        texture2d<float, access::write> outTex [[texture(2)]],
        texture3d<float, access::sample> lutTex [[texture(3)]],
        texture2d<float, access::sample> curvesTex [[texture(4)]],
        texture2d<float, access::read> prevGradedTex [[texture(5)]],
        constant GradingUniforms& u [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint outW = outTex.get_width();
        uint outH = outTex.get_height();
        if (gid.x >= outW || gid.y >= outH) {
            return;
        }

        float2 ou = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
        ou = clamp(u.cropRect.xy + ou * u.cropRect.zw, float2(0.0f), float2(1.0f));
        uint turns = u.rotationQuarterTurns & 3u;
        float u1 = ou.x;
        float v1 = ou.y;
        if (turns == 1u) {
            u1 = ou.y;
            v1 = 1.0f - ou.x;
        } else if (turns == 2u) {
            u1 = 1.0f - ou.x;
            v1 = 1.0f - ou.y;
        } else if (turns == 3u) {
            u1 = 1.0f - ou.y;
            v1 = ou.x;
        }
        float su = (u.isMirrored != 0u) ? (1.0f - u1) : u1;
        float sv = v1;

        uint srcW = lumaTex.get_width();
        uint srcH = lumaTex.get_height();
        float2 srcMaxCoord = float2(float(max(int(srcW) - 1, 0)), float(max(int(srcH) - 1, 0)));
        uint2 srcCoord = uint2(clamp(floor(float2(su, sv) * float2(float(srcW), float(srcH))), float2(0.0f), srcMaxCoord));

        auto sampleSourceAt = [&](int2 coord) -> float3 {
            uint2 clampedCoord = uint2(clamp(coord, int2(0), int2(int(srcW) - 1, int(srcH) - 1)));
            if ((u.flags & FLAG_INPUT_IS_RGBA) != 0u) {
                return lumaTex.read(clampedCoord).rgb;
            }
            float sY = lumaTex.read(clampedCoord).r;
            constexpr sampler chromaSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 srcDim = float2(float(srcW), float(srcH));
            float2 chromaDim = float2(float(chromaTex.get_width()), float(chromaTex.get_height()));
            float2 normUV = (float2(clampedCoord) + 0.5f) / max(srcDim, float2(1.0f));
            float2 lumaPos = float2(clampedCoord);
            float chromaU = (chromaDim.x < srcDim.x)
                ? ((lumaPos.x * 0.5f + 0.5f) / max(chromaDim.x, 1.0f))
                : normUV.x;
            float chromaV = (chromaDim.y < srcDim.y)
                ? ((lumaPos.y * 0.5f + 0.5f) / max(chromaDim.y, 1.0f))
                : normUV.y;
            float2 sCbCr = chromaTex.sample(chromaSampler, float2(chromaU, chromaV)).rg;

            float codeScale = u.ycbcrParams0.x;
            float lumaOffset = u.ycbcrParams0.y;
            float lumaRange = max(u.ycbcrParams0.z, 1e-6f);
            float chromaOffset = u.ycbcrParams0.w;
            float chromaRange = max(u.ycbcrParams1.x, 1e-6f);

            float yNorm = (sY * codeScale - lumaOffset) / lumaRange;
            float cbNorm = (sCbCr.x * codeScale - chromaOffset) / chromaRange;
            float crNorm = (sCbCr.y * codeScale - chromaOffset) / chromaRange;
            return u.ycbcrToRGB * float3(yNorm, cbNorm, crNorm);
        };

        float3 rgb = sampleSourceAt(int2(srcCoord));

        // Stage 0: Edge-Aware 3x3 YCbCr Bilateral Spatial AI Denoise (pre-CST, detail-preserving)
        if ((u.flags & FLAG_HAS_DENOISE) != 0u && u.bypassGrading == 0u) {
            float spatialStr = clamp(u.denoiseParams.x, 0.0f, 1.0f);
            float chromaStr = clamp(u.denoiseParams.z, 0.0f, 1.0f);
            float detailKeep = clamp(u.denoiseParams.w, 0.0f, 1.0f);
            if (spatialStr > 0.005f || chromaStr > 0.005f) {
                float cy = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
                float ccb = (rgb.b - cy) * 0.5389f;
                float ccr = (rgb.r - cy) * 0.6350f;

                float sigmaY = mix(0.015f, 0.14f, spatialStr) * mix(1.25f, 0.48f, detailKeep);
                float sigmaC = mix(0.025f, 0.22f, chromaStr);
                float inv2SigmaY2 = 1.0f / max(2.0f * sigmaY * sigmaY, 1e-5f);
                float inv2SigmaC2 = 1.0f / max(2.0f * sigmaC * sigmaC, 1e-5f);

                float sumY = cy;
                float wSumY = 1.0f;
                float2 sumC = float2(ccb, ccr);
                float wSumC = 1.0f;
                int2 baseCoord = int2(srcCoord);

                for (int dy = -1; dy <= 1; ++dy) {
                    for (int dx = -1; dx <= 1; ++dx) {
                        if (dx == 0 && dy == 0) { continue; }
                        float3 nRGB = sampleSourceAt(baseCoord + int2(dx, dy));
                        float ny = dot(nRGB, float3(0.2126f, 0.7152f, 0.0722f));
                        float ncb = (nRGB.b - ny) * 0.5389f;
                        float ncr = (nRGB.r - ny) * 0.6350f;

                        float spatialW = (dx == 0 || dy == 0) ? 0.75f : 0.45f;
                        float diffY = ny - cy;
                        float wY = spatialW * exp(-(diffY * diffY) * inv2SigmaY2);
                        sumY += ny * wY;
                        wSumY += wY;

                        float2 diffC = float2(ncb - ccb, ncr - ccr);
                        float wC = spatialW * exp(-dot(diffC, diffC) * inv2SigmaC2) * exp(-(diffY * diffY) * inv2SigmaY2 * 0.35f);
                        sumC += float2(ncb, ncr) * wC;
                        wSumC += wC;
                    }
                }

                float outY = mix(cy, sumY / max(wSumY, 1e-5f), spatialStr * mix(1.0f, 0.68f, detailKeep));
                float2 outC = mix(float2(ccb, ccr), sumC / max(wSumC, 1e-5f), chromaStr);
                float rOut = outY + outC.y / 0.6350f;
                float bOut = outY + outC.x / 0.5389f;
                float gOut = (outY - 0.2126f * rOut - 0.0722f * bOut) / 0.7152f;
                rgb = float3(rOut, gOut, bOut);
            }
        }

        bool bypassAll = (u.bypassGrading != 0u);
        bool hasLUT = !bypassAll && ((u.pipelineBypassFlags & BYPASS_LUT) == 0u) && ((u.flags & FLAG_HAS_LUT) != 0u);
        bool lutAtCameraInput = (u.flags & FLAG_LUT_AT_CAMERA_INPUT) != 0u;
        bool hasPrimary = !bypassAll && ((u.pipelineBypassFlags & BYPASS_PRIMARY) == 0u) && ((u.flags & FLAG_HAS_PRIMARY_GRADE) != 0u);
        bool hasCurves = !bypassAll && ((u.pipelineBypassFlags & BYPASS_CURVES) == 0u) && ((u.flags & FLAG_HAS_CURVES) != 0u);
        bool hasHSL = !bypassAll && ((u.pipelineBypassFlags & BYPASS_HSL) == 0u) && ((u.flags & FLAG_HAS_HSL) != 0u);

        if (hasLUT && lutAtCameraInput) {
            float3 lutRGB = sampleLUT(lutTex, rgb, u);
            rgb = mix(rgb, lutRGB, clamp(u.ycbcrParams1.w, 0.0f, 1.0f));
            if (hasPrimary || hasCurves || hasHSL) {
                float3 linearPost = rec709InverseOETF(rgb);
                if (hasPrimary) {
                    linearPost = applyPrimaryGrade(linearPost, u);
                }
                if (hasCurves) {
                    linearPost = applyCurves(linearPost, curvesTex);
                }
                if (hasHSL) {
                    linearPost = applyHSL8Band(linearPost, u);
                }
                if ((u.flags & FLAG_OUTPUT_IS_P3) != 0u) {
                    rgb = srgbEncode(linearPost);
                } else {
                    rgb = rec709OETF(linearPost);
                }
            }
        } else {
            if ((u.flags & FLAG_BYPASS_CST) == 0u) {
                float3 linearInput;
                if ((u.flags & FLAG_INPUT_IS_CLOG3) != 0u) {
                    float3 t = rgb * u.ycbcrParams1.y + float3(u.ycbcrParams1.z);
                    linearInput = canonLog3Decode(t);
                } else if ((u.flags & FLAG_INPUT_IS_APPLE_LOG) != 0u) {
                    linearInput = appleLogDecode(rgb);
                } else {
                    linearInput = rec709InverseOETF(rgb);
                }

                float3 linearOutput = max(u.gamutMatrix * linearInput, float3(0.0f));
                if (hasPrimary) {
                    linearOutput = applyPrimaryGrade(linearOutput, u);
                }
                if (hasCurves) {
                    linearOutput = applyCurves(linearOutput, curvesTex);
                }
                if (hasHSL) {
                    linearOutput = applyHSL8Band(linearOutput, u);
                }
                if ((u.flags & (FLAG_INPUT_IS_CLOG3 | FLAG_INPUT_IS_APPLE_LOG)) != 0u && (u.flags & FLAG_SOFT_ROLLOFF) != 0u) {
                    linearOutput = softRollOff(linearOutput);
                }

                if ((u.flags & FLAG_OUTPUT_IS_P3) != 0u) {
                    rgb = srgbEncode(linearOutput);
                } else {
                    rgb = rec709OETF(linearOutput);
                }
            }

            if (hasLUT) {
                float3 lutRGB = sampleLUT(lutTex, rgb, u);
                rgb = mix(rgb, lutRGB, clamp(u.ycbcrParams1.w, 0.0f, 1.0f));
            }

            // Motion-Adaptive Temporal Anti-Flicker Denoise (blends previous sequential graded frame only on static pixels)
            if ((u.flags & FLAG_HAS_DENOISE) != 0u && (u.flags & FLAG_HAS_PREV_FRAME) != 0u && u.bypassGrading == 0u) {
                float temporalStr = clamp(u.denoiseParams.y, 0.0f, 1.0f);
                if (temporalStr > 0.005f && gid.x < prevGradedTex.get_width() && gid.y < prevGradedTex.get_height()) {
                    float3 prevRGB = prevGradedTex.read(gid).rgb;
                    float3 delta = abs(rgb - prevRGB);
                    float motion = max(delta.r, max(delta.g, delta.b));
                    float motionThreshold = mix(0.035f, 0.12f, temporalStr);
                    float staticConfidence = 1.0f - smoothstep(motionThreshold * 0.35f, motionThreshold, motion);
                    float blendAlpha = clamp(temporalStr * 0.58f * staticConfidence, 0.0f, 0.58f);
                    rgb = mix(rgb, prevRGB, blendAlpha);
                }
            }

            // Atmospheric Video Effects: Black Mist Bloom, Bidirectional Vignette & Organic Film Grain
            if ((u.flags & FLAG_HAS_EFFECTS) != 0u) {
                float bloomAmt = clamp(u.primaryBasic1.w, 0.0f, 1.0f);
                float grainAmt = clamp(u.lutDomainMax.w, 0.0f, 1.0f);
                float vignetteAmt = clamp(u.hslBands[0].w, -1.0f, 1.0f);

                if (bloomAmt > 1e-4f) {
                    float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
                    float highlightMask = smoothstep(0.55f, 1.0f, luma);
                    float glow = highlightMask * highlightMask * bloomAmt * 0.42f;
                    float3 warmHalo = mix(rgb, float3(luma * 1.04f, luma * 1.01f, luma * 0.96f), 0.35f);
                    rgb = clamp(rgb + warmHalo * glow, 0.0f, 1.0f);
                }

                if (abs(vignetteAmt) > 1e-4f) {
                    float2 uvNorm = (float2(gid) + 0.5f) / float2(max(outTex.get_width(), 1u), max(outTex.get_height(), 1u));
                    float2 centered = (uvNorm - 0.5f) * float2(2.0f, 2.0f);
                    float dist2 = dot(centered, centered);
                    float falloff = smoothstep(0.35f, 1.85f, dist2);
                    if (vignetteAmt < 0.0f) {
                        float darken = 1.0f - falloff * (-vignetteAmt) * 0.72f;
                        rgb *= max(darken, 0.15f);
                    } else {
                        float lift = falloff * vignetteAmt * 0.55f;
                        float3 lifted = rgb * (1.0f + lift) + lift * 0.04f;
                        rgb = clamp(mix(rgb, lifted, 1.0f - smoothstep(0.75f, 1.0f, max(rgb.r, max(rgb.g, rgb.b)))), 0.0f, 1.0f);
                    }
                }

                if (grainAmt > 1e-4f) {
                    uint seed = u.pad1;
                    float2 p = float2(gid) + float2(float((seed * 73u) & 1023u), float((seed * 151u) & 1023u));
                    float h1 = fract(sin(dot(p, float2(12.9898f, 78.233f))) * 43758.5453f);
                    float h2 = fract(sin(dot(p * 1.37f + 17.13f, float2(39.346f, 11.135f))) * 24634.6345f);
                    float noise = ((h1 + h2) - 1.0f);
                    float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
                    float weight = smoothstep(0.02f, 0.25f, luma) * (1.0f - 0.45f * smoothstep(0.75f, 1.0f, luma));
                    rgb = clamp(rgb + noise * grainAmt * 0.085f * weight, 0.0f, 1.0f);
                }
            }
        }

        outTex.write(float4(rgb, 1.0f), gid);
    }

    struct DisplayVertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex DisplayVertexOut video_display_vertex(
        uint vid [[vertex_id]],
        constant ViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        float2 positions[3] = {
            float2(-1.0f, -1.0f),
            float2(3.0f, -1.0f),
            float2(-1.0f, 3.0f)
        };
        float2 ndc = positions[vid];
        float2 scale = max(u.rectTransform.xy, float2(1e-5f));
        float2 offset = u.rectTransform.zw;
        float2 norm = (ndc - offset) / scale;
        DisplayVertexOut out;
        out.position = float4(ndc, 0.0f, 1.0f);
        out.texCoord = float2(norm.x * 0.5f + 0.5f, 0.5f - norm.y * 0.5f);
        return out;
    }

    fragment half4 video_display_fragment(
        DisplayVertexOut in [[stage_in]],
        texture2d<float, access::sample> gradedTex [[texture(0)]],
        constant ViewportDisplayUniforms& u [[buffer(0)]]
    ) {
        if (in.texCoord.x < 0.0f || in.texCoord.x > 1.0f ||
            in.texCoord.y < 0.0f || in.texCoord.y > 1.0f) {
            return half4(u.backgroundColor);
        }
        constexpr sampler dispSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float4 color = gradedTex.sample(dispSampler, in.texCoord);
        float3 linearSource = (u.displayParams.x >= 0.5f)
            ? srgbDecode(color.rgb)
            : rec709InverseOETF(color.rgb);
        float3 linearDisplayP3 = clamp(u.displayMatrix * linearSource, float3(0.0f), float3(1.0f));
        return half4(half3(linearDisplayP3), 1.0h);
    }
    """
}
