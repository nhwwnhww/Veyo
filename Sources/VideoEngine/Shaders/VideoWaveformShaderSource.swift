import Foundation

/// Runtime-compiled MSL source for the zero-CPU-readback GPU waveform compute & display passes.
public enum VideoWaveformShaderSource {
    public static let accumulateKernelName = "waveform_accumulate_kernel"
    public static let accumulateFallbackKernelName = "waveform_accumulate_fallback_kernel"
    public static let vectorscopeAccumulateKernelName = "vectorscope_accumulate_kernel"
    public static let displayVertexName = "waveform_display_vertex"
    public static let displayFragmentName = "waveform_display_fragment"
    public static let vectorscopeDisplayFragmentName = "vectorscope_display_fragment"

    public static let source: String = """
    #include <metal_stdlib>
    using namespace metal;

    struct WaveformAccumulateUniforms {
        uint binWidth;
        uint binHeight;
        uint samplesPerBinX;
        uint strideY;
        float4 lumaWeights; // (kr, kg, kb, 0)
    };

    struct WaveformDisplayUniforms {
        uint binWidth;
        uint binHeight;
        uint mode;
        uint pad0;
        float samplesPerColumn;
        float traceGain;
        float viewportWidth;
        float viewportHeight;
    };

    /// Fast-path for default 256-bin height: 1 threadgroup per bin column using 4 KiB on-chip SRAM atomics.
    kernel void waveform_accumulate_kernel(
        texture2d<float, access::read> gradedTex [[texture(0)]],
        device uint *bins [[buffer(0)]],
        constant WaveformAccumulateUniforms& u [[buffer(1)]],
        uint3 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]
    ) {
        uint col = tgid.x;
        if (col >= u.binWidth) {
            return;
        }

        threadgroup atomic_uint colBins[256 * 4];
        uint tgBase = tid * 4u;
        atomic_store_explicit(&colBins[tgBase], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 1u], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 2u], 0u, memory_order_relaxed);
        atomic_store_explicit(&colBins[tgBase + 3u], 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint texW = gradedTex.get_width();
        uint texH = gradedTex.get_height();
        if (texW > 0u && texH > 0u) {
            uint strideY = max(1u, u.strideY);
            uint sampleCountY = (texH + strideY - 1u) / strideY;
            uint samplesX = max(1u, u.samplesPerBinX);
            for (uint yIdx = tid; yIdx < sampleCountY; yIdx += 256u) {
                uint y = min(texH - 1u, yIdx * strideY);
                for (uint s = 0u; s < samplesX; ++s) {
                    float fx = (float(col) + (float(s) + 0.5f) / float(samplesX)) / float(u.binWidth);
                    uint x = min(texW - 1u, uint(fx * float(texW)));
                    float3 rgb = gradedTex.read(uint2(x, y)).rgb;
                    float luma = dot(rgb, u.lumaWeights.xyz);
                    float vals[4] = { rgb.r, rgb.g, rgb.b, luma };
                    for (uint ch = 0u; ch < 4u; ++ch) {
                        uint row = uint(clamp(vals[ch], 0.0f, 1.0f) * 255.0f + 0.5f);
                        atomic_fetch_add_explicit(&colBins[row * 4u + ch], 1u, memory_order_relaxed);
                    }
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint outBase = (tid * u.binWidth + col) * 4u;
        bins[outBase]      = atomic_load_explicit(&colBins[tgBase], memory_order_relaxed);
        bins[outBase + 1u] = atomic_load_explicit(&colBins[tgBase + 1u], memory_order_relaxed);
        bins[outBase + 2u] = atomic_load_explicit(&colBins[tgBase + 2u], memory_order_relaxed);
        bins[outBase + 3u] = atomic_load_explicit(&colBins[tgBase + 3u], memory_order_relaxed);
    }

    /// Fallback kernel for non-256 `binHeight` configurations (paired with blit buffer zero-clear).
    kernel void waveform_accumulate_fallback_kernel(
        texture2d<float, access::read> gradedTex [[texture(0)]],
        device atomic_uint *bins [[buffer(0)]],
        constant WaveformAccumulateUniforms& u [[buffer(1)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        uint col = gid.x;
        uint yIdx = gid.y;
        uint texW = gradedTex.get_width();
        uint texH = gradedTex.get_height();
        if (col >= u.binWidth || texW == 0u || texH == 0u) {
            return;
        }
        uint strideY = max(1u, u.strideY);
        uint y = yIdx * strideY;
        if (y >= texH) {
            return;
        }
        uint samplesX = max(1u, u.samplesPerBinX);
        float maxRow = float(max(int(u.binHeight) - 1, 1));
        for (uint s = 0u; s < samplesX; ++s) {
            float fx = (float(col) + (float(s) + 0.5f) / float(samplesX)) / float(u.binWidth);
            uint x = min(texW - 1u, uint(fx * float(texW)));
            float3 rgb = gradedTex.read(uint2(x, y)).rgb;
            float luma = dot(rgb, u.lumaWeights.xyz);
            float vals[4] = { rgb.r, rgb.g, rgb.b, luma };
            for (uint ch = 0u; ch < 4u; ++ch) {
                uint row = uint(clamp(vals[ch], 0.0f, 1.0f) * maxRow + 0.5f);
                uint idx = (row * u.binWidth + col) * 4u + ch;
                atomic_fetch_add_explicit(&bins[idx], 1u, memory_order_relaxed);
            }
        }
    }

    struct WaveformVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex WaveformVertexOut waveform_display_vertex(uint vid [[vertex_id]]) {
        float2 positions[3] = {
            float2(-1.0f, -1.0f),
            float2(3.0f, -1.0f),
            float2(-1.0f, 3.0f)
        };
        float2 uvs[3] = {
            float2(0.0f, 0.0f),
            float2(2.0f, 0.0f),
            float2(0.0f, 2.0f)
        };
        WaveformVertexOut out;
        out.position = float4(positions[vid], 0.0f, 1.0f);
        out.uv = uvs[vid];
        return out;
    }

    inline float waveformTraceIntensity(uint count, float samplesPerColumn, float traceGain) {
        if (count == 0u) {
            return 0.0f;
        }
        float norm = (float(count) * traceGain) / max(samplesPerColumn, 1.0f);
        float response = clamp(log2(1.0f + norm) / log2(1.0f + max(traceGain, 1.0f)), 0.0f, 1.0f);
        return max(0.14f, pow(response, 0.72f));
    }

    fragment half4 waveform_display_fragment(
        WaveformVertexOut in [[stage_in]],
        device const uint *bins [[buffer(0)]],
        constant WaveformDisplayUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, 0.0f, 1.0f);
        float3 color = float3(0.055f, 0.055f, 0.062f);

        // IRE 0 / 25 / 50 / 75 / 100 horizontal graticule lines
        float vpH = max(u.viewportHeight, 1.0f);
        float vpW = max(u.viewportWidth, 1.0f);
        const float ireLevels[5] = { 0.0f, 0.25f, 0.50f, 0.75f, 1.0f };
        for (int i = 0; i < 5; ++i) {
            float distPx = abs(uv.y - ireLevels[i]) * (vpH - 1.0f);
            if (distPx < 0.75f) {
                float strength = (i == 0 || i == 2 || i == 4) ? 0.22f : 0.14f;
                color = max(color, float3(strength, strength, strength + 0.02f));
            }
        }

        // Parade third dividers
        if (u.mode == 2u) {
            float d1 = abs(uv.x - (1.0f / 3.0f)) * vpW;
            float d2 = abs(uv.x - (2.0f / 3.0f)) * vpW;
            if (min(d1, d2) < 0.75f) {
                color = max(color, float3(0.16f, 0.16f, 0.18f));
            }
        }

        float maxY = float(max(int(u.binHeight) - 1, 1));
        float maxX = float(max(int(u.binWidth) - 1, 1));
        float halfPixel = 0.5f / vpH;
        uint yBin0 = min(u.binHeight - 1u, uint(clamp(uv.y - halfPixel, 0.0f, 1.0f) * maxY));
        uint yBin1 = min(u.binHeight - 1u, uint(clamp(uv.y + halfPixel, 0.0f, 1.0f) * maxY + 0.5f));

        if (u.mode == 0u) {
            // Luma waveform
            uint binX = min(u.binWidth - 1u, uint(uv.x * maxX + 0.5f));
            uint maxCount = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                maxCount = max(maxCount, bins[(by * u.binWidth + binX) * 4u + 3u]);
            }
            float intensity = waveformTraceIntensity(maxCount, u.samplesPerColumn, u.traceGain);
            color += float3(0.45f, 0.95f, 0.62f) * intensity;
        } else if (u.mode == 1u) {
            // RGB Overlay
            uint binX = min(u.binWidth - 1u, uint(uv.x * maxX + 0.5f));
            uint maxR = 0u;
            uint maxG = 0u;
            uint maxB = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                uint base = (by * u.binWidth + binX) * 4u;
                maxR = max(maxR, bins[base]);
                maxG = max(maxG, bins[base + 1u]);
                maxB = max(maxB, bins[base + 2u]);
            }
            float rI = waveformTraceIntensity(maxR, u.samplesPerColumn, u.traceGain);
            float gI = waveformTraceIntensity(maxG, u.samplesPerColumn, u.traceGain);
            float bI = waveformTraceIntensity(maxB, u.samplesPerColumn, u.traceGain);
            color += float3(rI, gI, bI);
        } else {
            // RGB Parade
            float scaled = uv.x * 3.0f;
            uint ch = min(2u, uint(floor(scaled)));
            float localX = clamp(scaled - float(ch), 0.0f, 1.0f);
            uint binX = min(u.binWidth - 1u, uint(localX * maxX + 0.5f));
            uint maxCount = 0u;
            for (uint by = yBin0; by <= yBin1; ++by) {
                maxCount = max(maxCount, bins[(by * u.binWidth + binX) * 4u + ch]);
            }
            float intensity = waveformTraceIntensity(maxCount, u.samplesPerColumn, u.traceGain);
            if (ch == 0u) {
                color += float3(1.0f, 0.28f, 0.25f) * intensity;
            } else if (ch == 1u) {
                color += float3(0.25f, 0.95f, 0.38f) * intensity;
            } else {
                color += float3(0.28f, 0.55f, 1.0f) * intensity;
            }
        }

        return half4(half3(color), 1.0h);
    }

    /// 128x128 GPU Vectorscope via 2x2 threadgroups using 16 KiB on-chip SRAM tile atomics (zero CPU readback).
    kernel void vectorscope_accumulate_kernel(
        texture2d<float, access::read> gradedTex [[texture(0)]],
        device uint *vectorBins [[buffer(0)]],
        constant WaveformAccumulateUniforms& u [[buffer(1)]],
        uint3 tgid [[threadgroup_position_in_grid]],
        uint tid [[thread_index_in_threadgroup]]
    ) {
        uint qX0 = tgid.x * 64u;
        uint qY0 = tgid.y * 64u;
        if (qX0 >= 128u || qY0 >= 128u) {
            return;
        }

        threadgroup atomic_uint tile[64u * 64u];
        for (uint i = tid; i < 4096u; i += 256u) {
            atomic_store_explicit(&tile[i], 0u, memory_order_relaxed);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint texW = gradedTex.get_width();
        uint texH = gradedTex.get_height();
        if (texW > 0u && texH > 0u) {
            uint stepX = max(1u, texW / 128u);
            uint stepY = max(1u, texH / 128u);
            uint cols = (texW + stepX - 1u) / stepX;
            uint rows = (texH + stepY - 1u) / stepY;
            uint totalSamples = cols * rows;
            float invKb = 0.5f / max(1.0f - u.lumaWeights.z, 1e-4f);
            float invKr = 0.5f / max(1.0f - u.lumaWeights.x, 1e-4f);

            for (uint idx = tid; idx < totalSamples; idx += 256u) {
                uint sx = min(texW - 1u, (idx % cols) * stepX);
                uint sy = min(texH - 1u, (idx / cols) * stepY);
                float3 rgb = clamp(gradedTex.read(uint2(sx, sy)).rgb, 0.0f, 1.0f);
                float luma = dot(rgb, u.lumaWeights.xyz);
                float pb = (rgb.b - luma) * invKb;
                float pr = (rgb.r - luma) * invKr;
                int bx = clamp(int((pb + 0.5f) * 127.0f + 0.5f), 0, 127);
                int by = clamp(int((pr + 0.5f) * 127.0f + 0.5f), 0, 127);
                if (uint(bx) >= qX0 && uint(bx) < qX0 + 64u &&
                    uint(by) >= qY0 && uint(by) < qY0 + 64u) {
                    uint localIdx = (uint(by) - qY0) * 64u + (uint(bx) - qX0);
                    atomic_fetch_add_explicit(&tile[localIdx], 1u, memory_order_relaxed);
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint i = tid; i < 4096u; i += 256u) {
            uint lx = i & 63u;
            uint ly = i >> 6u;
            uint gx = qX0 + lx;
            uint gy = qY0 + ly;
            vectorBins[gy * 128u + gx] = atomic_load_explicit(&tile[i], memory_order_relaxed);
        }
    }

    fragment half4 vectorscope_display_fragment(
        WaveformVertexOut in [[stage_in]],
        device const uint *vectorBins [[buffer(0)]],
        constant WaveformDisplayUniforms& u [[buffer(1)]]
    ) {
        float2 uv = clamp(in.uv, 0.0f, 1.0f);
        float vpW = max(u.viewportWidth, 1.0f);
        float vpH = max(u.viewportHeight, 1.0f);
        float minDim = min(vpW, vpH);
        float radiusPx = minDim * 0.44f;

        float2 px = float2(uv.x * vpW, uv.y * vpH);
        float2 center = float2(vpW * 0.5f, vpH * 0.5f);
        float2 dPx = px - center;
        float distPx = length(dPx);
        float normR = distPx / max(radiusPx, 1.0f);

        float3 color = (normR <= 1.0f)
            ? float3(0.045f, 0.045f, 0.052f)
            : float3(0.055f, 0.055f, 0.062f);

        // Outer boundary + concentric 25% / 50% / 75% saturation rings + crosshairs
        float ringD100 = abs(distPx - radiusPx);
        float ringD75 = abs(distPx - radiusPx * 0.75f);
        float ringD50 = abs(distPx - radiusPx * 0.50f);
        float ringD25 = abs(distPx - radiusPx * 0.25f);
        if (ringD100 < 0.85f) {
            color = max(color, float3(0.24f, 0.24f, 0.27f));
        } else if (ringD75 < 0.70f || ringD50 < 0.70f || ringD25 < 0.70f) {
            color = max(color, float3(0.14f, 0.14f, 0.16f));
        }
        if (normR <= 1.0f && (abs(dPx.x) < 0.65f || abs(dPx.y) < 0.65f)) {
            color = max(color, float3(0.13f, 0.13f, 0.15f));
        }

        float2 pbpr = dPx / max(radiusPx * 2.0f, 1.0f); // [-0.5, +0.5] inside circle
        if (abs(pbpr.x) <= 0.5f && abs(pbpr.y) <= 0.5f) {
            int cx = clamp(int((pbpr.x + 0.5f) * 127.0f + 0.5f), 0, 127);
            int cy = clamp(int((pbpr.y + 0.5f) * 127.0f + 0.5f), 0, 127);
            uint maxCount = 0u;
            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    int sx = clamp(cx + dx, 0, 127);
                    int sy = clamp(cy + dy, 0, 127);
                    uint count = vectorBins[uint(sy) * 128u + uint(sx)];
                    maxCount = max(maxCount, count);
                }
            }
            if (maxCount > 0u) {
                float intensity = waveformTraceIntensity(maxCount, max(u.samplesPerColumn, 1.0f), u.traceGain * 1.35f);
                // Rec.709 inverse chroma display color centered around Y=0.65
                float3 chromaTint = clamp(float3(
                    0.65f + 1.5748f * pbpr.y,
                    0.65f - 0.1873f * pbpr.x - 0.4681f * pbpr.y,
                    0.65f + 1.8556f * pbpr.x
                ), 0.15f, 1.0f);
                color = mix(color, chromaTint, intensity);
            }
        }

        return half4(half3(color), 1.0h);
    }
    """
}
