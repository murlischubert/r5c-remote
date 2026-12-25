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
    };
    /// Limits in percent, colour from 0 to 1.
    struct Band { float low; float high; float r; float g; float b; };
    constant uint kZebra = 1, kPeaking = 2, kFalseColor = 4, kLUT = 8, kClean = 16, kExpand = 32, kMeasureResult = 64;

    static inline float4 fetch(texture2d<float, access::read> src, uint2 position, uint flags) {
        float4 c = src.read(position);
        if (flags & kExpand) c.rgb = saturate((c.rgb * 255 - 16) / 219);
        return c;
    }

    static inline uint3 codes(float4 c) { return uint3(round(c.rgb * 255.0)); }
    static inline uint lumaOf(uint3 v) { return (54 * v.r + 183 * v.g + 19 * v.b) >> 8; }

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
        uint l = lumaOf(v);

        // Large images are sampled on a grid: enough for display, and it avoids contention on the counters.
        if (gid.x % s == 0 && gid.y % s == 0) {
            uint column = gid.x / p.waveBin;
            uint4 levels = uint4(l, v);
            for (uint channel = 0; channel < 4; channel++) {
                uint level = levels[channel];
                uint row = channel * p.waveRows + p.waveRows - 1 - level * p.waveRows / 256;
                atomic_fetch_add_explicit(&histogram[channel * 256 + level], 1, memory_order_relaxed);
                atomic_fetch_add_explicit(&waveform[row * p.waveColumns + column], 1, memory_order_relaxed);
            }
            int3 c = int3(v);
            uint cb = uint((128 * c.b - 29 * c.r - 99 * c.g + 32768) >> 8);
            uint cr = uint((128 * c.r - 116 * c.g - 12 * c.b + 32768) >> 8);
            uint cell = (p.vectorSize - 1 - cr * p.vectorSize / 256) * p.vectorSize + cb * p.vectorSize / 256;
            atomic_fetch_add_explicit(&vectorscope[cell], 1, memory_order_relaxed);
        }

        if (p.flags & kClean) clean.write(float4(saturate(color), 1), gid);
        if (p.flags & kFalseColor) color = falseColor(l, bands, p.bandCount);
        if ((p.flags & kZebra) && float(l) >= p.zebraLevel && (gid.x + gid.y) % (8 * s) < 4 * s) color = float3(0);
        if ((p.flags & kPeaking) && gid.x >= s && gid.y >= s && gid.x + s < w && gid.y + s < h) {
            int right = lumaOf(codes(fetch(src, uint2(gid.x + s, gid.y), p.flags))), left = lumaOf(codes(fetch(src, uint2(gid.x - s, gid.y), p.flags)));
            int below = lumaOf(codes(fetch(src, uint2(gid.x, gid.y + s), p.flags))), above = lumaOf(codes(fetch(src, uint2(gid.x, gid.y - s), p.flags)));
            if (uint(abs(right - left) + abs(below - above)) >= p.peakingThreshold) color = float3(1, 0, 0);
        }
        dst.write(float4(saturate(color), 1), gid);
    }

    struct QuadOut { float4 position [[position]]; float2 uv; };

    /// `rect` is the image rectangle in clip space: centre in xy, half size in zw. `flip` mirrors the picture.
    struct Quad { float4 rect; float2 flip; };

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
    """
}
