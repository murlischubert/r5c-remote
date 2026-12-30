/// Compiled at runtime, because SwiftPM does not build a Metal library into the package.
/// The tests compare the result with `ReferenceAnalyzer`.
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        uint flags;
        float zebraLevel;
        uint peakingThreshold;
        uint lutSize;
        uint waveColumns;
        uint waveBin;
        uint waveRows;
        uint vectorSize;
        uint scale;
        float lutStrength;
        uint bandCount;
        float bandZebraLow;
        float bandZebraHigh;
        int vectorZoom;
        uint vectorLow;
        uint vectorHigh;
        int3 luma;
        int3 cb;
        int3 cr;
        /// For the picture with the LUT, which is always in Rec. 709.
        int3 resultLuma;
        int3 resultCb;
        int3 resultCr;
    };
    /// Limits in percent, colour from 0 to 1.
    struct Band { float low; float high; float r; float g; float b; };
    constant uint kZebra = 1, kPeaking = 2, kFalseColor = 4, kLUT = 8, kClean = 16, kExpand = 32, kMeasureResult = 64, kBandZebra = 128, kVectorResult = 256, kWaveResult = 512;

    static inline float4 fetch(texture2d<float, access::read> src, uint2 position, uint flags) {
        float4 c = src.read(position);
        if (flags & kExpand) c.rgb = saturate((c.rgb * 255 - 16) / 219);
        return c;
    }

    static inline uint3 codes(float4 c) { return uint3(round(c.rgb * 255.0)); }
    static inline uint lumaOf(uint3 v, constant Params &p) { int3 c = int3(v); return uint((p.luma.r * c.r + p.luma.g * c.g + p.luma.b * c.b) >> 8); }

    static inline float3 falseColor(uint l, constant Band *bands, uint count) {
        float p = float(l) / 255.0 * 100.0;
        for (uint i = 0; i < count; i++) if (p >= bands[i].low && p < bands[i].high) return float3(bands[i].r, bands[i].g, bands[i].b);
        return float3(float(l) / 255.0);
    }

    kernel void monitorKernel(texture2d<float, access::read> src [[texture(0)]],
                              texture2d<float, access::write> dst [[texture(1)]],
                              texture3d<float, access::sample> lut [[texture(2)]],
                              texture2d<float, access::write> clean [[texture(3)]],
                              device atomic_uint *histogram [[buffer(0)]],
                              device atomic_uint *waveform [[buffer(1)]],
                              device atomic_uint *vectorscope [[buffer(2)]],
                              constant Params &p [[buffer(3)]],
                              constant Band *bands [[buffer(4)]],
                              uint2 gid [[thread_position_in_grid]]) {
        uint w = src.get_width(), h = src.get_height(), s = p.scale;
        float4 pixel = fetch(src, gid, p.flags);
        float3 color = pixel.rgb;
        if (p.flags & kLUT) {
            constexpr sampler linear3d(coord::normalized, address::clamp_to_edge, filter::linear);
            float n = float(p.lutSize);
            color = mix(color, lut.sample(linear3d, (color * (n - 1) + 0.5) / n).rgb, p.lutStrength);
        }
        // A negative says little about the picture on it, so its positive can be measured instead.
        if (p.flags & kMeasureResult) pixel.rgb = saturate(color);
        uint3 v = codes(pixel);
        uint l = lumaOf(v, p);

        // Large images are sampled on a grid: enough for display, and it avoids contention on the counters.
        if (gid.x % s == 0 && gid.y % s == 0) {
            uint column = gid.x / p.waveBin;
            uint3 seen = codes(float4(saturate(color), 1));
            int3 r = int3(seen);
            uint seenLuma = uint((p.resultLuma.r * r.r + p.resultLuma.g * r.g + p.resultLuma.b * r.b) >> 8);
            // The brightness of the signal is always counted, whatever the scopes show: it decides what is clipped.
            atomic_fetch_add_explicit(&histogram[4 * 256 + l], 1, memory_order_relaxed);
            uint4 levels = p.flags & kWaveResult ? uint4(seenLuma, seen) : uint4(l, v);
            for (uint channel = 0; channel < 4; channel++) {
                uint level = levels[channel];
                uint row = channel * p.waveRows + p.waveRows - 1 - level * p.waveRows / 256;
                atomic_fetch_add_explicit(&histogram[channel * 256 + level], 1, memory_order_relaxed);
                atomic_fetch_add_explicit(&waveform[row * p.waveColumns + column], 1, memory_order_relaxed);
            }
            bool isResult = p.flags & kVectorResult;
            int3 c = isResult ? r : int3(v), mb = isResult ? p.resultCb : p.cb, mr = isResult ? p.resultCr : p.cr;
            int cb = ((mb.r * c.r + mb.g * c.g + mb.b * c.b) * p.vectorZoom + 32768) >> 8;
            int cr = ((mr.r * c.r + mr.g * c.g + mr.b * c.b) * p.vectorZoom + 32768) >> 8;
            // Enlarged, strong colors lie outside.
            if (l >= p.vectorLow && l <= p.vectorHigh && cb >= 0 && cb < 256 && cr >= 0 && cr < 256) {
                uint cell = (p.vectorSize - 1 - uint(cr) * p.vectorSize / 256) * p.vectorSize + uint(cb) * p.vectorSize / 256;
                atomic_fetch_add_explicit(&vectorscope[cell], 1, memory_order_relaxed);
            }
        }

        if (p.flags & kClean) clean.write(float4(saturate(color), 1), gid);
        if (p.flags & kFalseColor) color = falseColor(l, bands, p.bandCount);
        // The two zebras lean to different sides, so they can be told apart.
        if ((p.flags & kBandZebra) && float(l) >= p.bandZebraLow && float(l) <= p.bandZebraHigh && (gid.x + 8 * s - gid.y % (8 * s)) % (8 * s) < 3 * s) color = float3(1);
        if ((p.flags & kZebra) && float(l) >= p.zebraLevel && (gid.x + gid.y) % (8 * s) < 4 * s) color = float3(0);
        if ((p.flags & kPeaking) && gid.x >= s && gid.y >= s && gid.x + s < w && gid.y + s < h) {
            int right = lumaOf(codes(fetch(src, uint2(gid.x + s, gid.y), p.flags)), p), left = lumaOf(codes(fetch(src, uint2(gid.x - s, gid.y), p.flags)), p);
            int below = lumaOf(codes(fetch(src, uint2(gid.x, gid.y + s), p.flags)), p), above = lumaOf(codes(fetch(src, uint2(gid.x, gid.y - s), p.flags)), p);
            if (uint(abs(right - left) + abs(below - above)) >= p.peakingThreshold) color = float3(1, 0, 0);
        }
        dst.write(float4(saturate(color), 1), gid);
    }

    struct QuadOut { float4 position [[position]]; float2 uv; };

    /// `rect` is the image rectangle in clip space: centre in xy, half size in zw. `flip` mirrors the picture.
    struct Quad { float4 rect; float2 flip; float2 strength; };

    vertex QuadOut quadVertex(uint id [[vertex_id]], constant Quad &quad [[buffer(0)]]) {
        float2 corner = float2(id & 1, id >> 1);
        QuadOut out;
        out.position = float4(quad.rect.xy + (corner * 2 - 1) * quad.rect.zw, 0, 1);
        out.uv = abs(quad.flip - float2(corner.x, 1 - corner.y));
        return out;
    }

    fragment float4 quadFragment(QuadOut in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        constexpr sampler smooth(filter::linear, mip_filter::none);
        return float4(image.sample(smooth, in.uv).rgb, 1);
    }

    /// Laid over the picture. Colors are multiplied with their opacity already.
    fragment float4 overlayFragment(QuadOut in [[stage_in]], texture2d<float> image [[texture(0)]], constant Quad &quad [[buffer(0)]]) {
        constexpr sampler smooth(filter::linear, mip_filter::none);
        return image.sample(smooth, in.uv) * quad.strength.x;
    }
    """
}
