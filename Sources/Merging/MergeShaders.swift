/// Compiled at runtime, because SwiftPM does not build a Metal library into the package.
enum MergeShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
    static inline float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

    /// Position in the source: `m` * position + `shift`, both measured from the centre in pixels.
    struct Placement { float a; float b; float x; float y; };

    static inline float4 cubic(float t) {
        float t2 = t * t, t3 = t2 * t;
        return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
    }

    /// Moves a photo to where the reference is. Alpha is zero where the photo has nothing to offer.
    kernel void place(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                      constant Placement &p [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 size = float2(src.get_width(), src.get_height()), q = float2(gid) + 0.5 - size / 2;
        float2 s = float2(p.a * q.x - p.b * q.y + p.x, p.b * q.x + p.a * q.y + p.y) + size / 2 - 0.5;
        float2 base = floor(s), t = s - base;
        float4 wx = cubic(t.x), wy = cubic(t.y);
        int2 limit = int2(size) - 1;
        float3 sum = 0, low = INFINITY, high = -INFINITY;
        for (int j = 0; j < 4; j++) for (int i = 0; i < 4; i++) {
            float3 c = src.read(uint2(clamp(int2(base) + int2(i - 1, j - 1), int2(0), limit))).rgb;
            sum += c * wx[i] * wy[j];
            if (i == 1 || i == 2) if (j == 1 || j == 2) { low = min(low, c); high = max(high, c); }
        }
        bool inside = all(s >= -0.5) && all(s <= size - 0.5);
        // Without the limits, sharp edges would get bright seams.
        dst.write(float4(clamp(sum, low, high), inside ? 1 : 0), gid);
    }

    /// Half the size, smoothed with 1 4 6 4 1.
    kernel void reduce(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
        constexpr float w[5] = { 0.0625, 0.25, 0.375, 0.25, 0.0625 };
        int2 limit = int2(src.get_width(), src.get_height()) - 1;
        float4 sum = 0;
        for (int j = -2; j <= 2; j++) for (int i = -2; i <= 2; i++) sum += src.read(uint2(clamp(int2(gid) * 2 + int2(i, j), int2(0), limit))) * w[i + 2] * w[j + 2];
        dst.write(sum, gid);
    }

    static inline float4 expand(texture2d<float, access::sample> small, uint2 gid) {
        return small.sample(smooth, (float2(gid) / 2 + 0.5) / float2(small.get_width(), small.get_height()));
    }

    /// Strength of the detail at this scale.
    kernel void detail(texture2d<float, access::read> fine [[texture(0)]], texture2d<float, access::sample> coarse [[texture(1)]],
                       texture2d<float, access::write> dst [[texture(2)]], uint2 gid [[thread_position_in_grid]]) {
        dst.write(abs(luma(fine.read(gid).rgb - expand(coarse, gid).rgb)), gid);
    }

    /// One direction of a blur over nine pixels. The decision for a photo should not change from pixel to pixel.
    kernel void spread(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                       constant int2 &step [[buffer(0)]], uint2 gid [[thread_position_in_grid]], uint2 size [[threads_per_grid]]) {
        constexpr float w[5] = { 0.2042, 0.1802, 0.1238, 0.0663, 0.0276 };
        // The texture may be larger than the level, with old values outside.
        int2 limit = int2(size) - 1;
        float sum = 0;
        for (int i = -4; i <= 4; i++) { float v = src.read(uint2(clamp(int2(gid) + step * i, int2(0), limit))).r; sum += v * v * w[abs(i)]; }
        dst.write(sqrt(sum), gid);
    }

    /// Photos with strong detail win clearly. Where all are equally smooth they are averaged, which lowers the noise.
    kernel void focusWeight(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
        float v = (src.read(gid).r + 0.004) * 16;
        v *= v; v *= v;
        dst.write(v * v, gid);
    }

    /// Every photo counts the same.
    kernel void evenWeight(texture2d<float, access::write> dst [[texture(0)]], uint2 gid [[thread_position_in_grid]]) { dst.write(float4(1), gid); }

    static inline void average(texture2d<float, access::read_write> mean, texture2d<float, access::read_write> total, uint2 gid, float3 value, float weight) {
        float sum = total.read(gid).r + weight;
        float3 old = mean.read(gid).rgb;
        mean.write(float4(old + (sum > 0 ? weight / sum : 0) * (value - old), 1), gid);
        total.write(sum, gid);
    }

    /// Adds one photo to the running average of a level.
    kernel void blendDetail(texture2d<float, access::read> fine [[texture(0)]], texture2d<float, access::sample> coarse [[texture(1)]],
                            texture2d<float, access::read> weight [[texture(2)]], texture2d<float, access::read_write> mean [[texture(3)]],
                            texture2d<float, access::read_write> total [[texture(4)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = fine.read(gid);
        average(mean, total, gid, c.rgb - expand(coarse, gid).rgb, weight.read(gid).r * c.a);
    }

    kernel void blendBase(texture2d<float, access::read> base [[texture(0)]], texture2d<float, access::read> weight [[texture(1)]],
                          texture2d<float, access::read_write> mean [[texture(2)]], texture2d<float, access::read_write> total [[texture(3)]], uint2 gid [[thread_position_in_grid]]) {
        float4 c = base.read(gid);
        average(mean, total, gid, c.rgb, weight.read(gid).r * c.a);
    }

    /// Puts the levels together again, from the smallest to the largest.
    kernel void collapse(texture2d<float, access::sample> coarse [[texture(0)]], texture2d<float, access::read_write> fine [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
        fine.write(float4(fine.read(gid).rgb + expand(coarse, gid).rgb, 1), gid);
    }

    /// Keeps the brighter pixel, so stars draw lines.
    kernel void lightest(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::read_write> dst [[texture(1)]], uint2 gid [[thread_position_in_grid]]) {
        dst.write(max(src.read(gid), dst.read(gid)), gid);
    }

    struct Light { float scale; float trust; float isDarkest; float isBrightest; };

    /// Adds the light measured by one exposure. Long exposures have less noise, but nothing to say where they are clipped.
    kernel void addLight(texture2d<float, access::sample> src [[texture(0)]], texture2d<float, access::read_write> mean [[texture(1)]],
                         texture2d<float, access::read_write> total [[texture(2)]], constant Light &light [[buffer(0)]], constant Placement &p [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
        float2 size = float2(src.get_width(), src.get_height()), q = float2(gid) + 0.5 - size / 2;
        float2 s = (float2(p.a * q.x - p.b * q.y + p.x, p.b * q.x + p.a * q.y + p.y) + size / 2) / size;
        float3 c = max(src.sample(smooth, s).rgb, 0);
        float top = max(c.r, max(c.g, c.b));
        float valid = light.isDarkest > 0 ? 1 : 1 - smoothstep(0.75, 0.92, top);
        // Deep shadows of the short exposures are mostly noise.
        float useful = light.isBrightest > 0 ? 1 : smoothstep(0.0, 0.02, top);
        bool inside = all(s >= 0) && all(s <= 1);
        average(mean, total, gid, c * light.scale, inside ? light.trust * valid * useful + (light.isDarkest > 0 ? 1e-6 : 0) : 0);
    }

    /// Stops above middle grey.
    static inline float stops(float3 light) { return log2(max(luma(light), 1e-5) / 0.18); }

    struct Tone { float high; float low; };
    struct Step { float below; float own; float above; };

    /// Blends the frames of a bracket. Each place asks for an exposure, and the two frames next to it deliver it.
    /// `local` describes the brightness of the surroundings without blurring across edges (guided filter by He and others).
    kernel void expose(texture2d<float, access::sample> src [[texture(0)]], texture2d<float, access::read> light [[texture(1)]], texture2d<float, access::sample> local [[texture(2)]],
                       texture2d<float, access::read_write> mean [[texture(3)]], texture2d<float, access::read_write> total [[texture(4)]],
                       constant Tone &tone [[buffer(0)]], constant Step &step [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
        float2 size = float2(mean.get_width(), mean.get_height());
        float4 line = local.sample(smooth, (float2(gid) + 0.5) / size);
        float around = line.x * stops(light.read(gid).rgb) + line.y;
        // Bright surroundings are held back and dark ones lifted. Middle grey stays.
        float wanted = -around * mix(tone.low, tone.high, smoothstep(-1.0, 1.0, around));
        float distance = wanted - step.own, reach = distance > 0 ? step.above : step.below;
        float4 c = src.read(gid);
        average(mean, total, gid, c.rgb, max(saturate(1 - abs(distance) / reach), 1e-6) * (c.a + 1e-4));
    }

    /// Brightness of a photo as people see it, or in stops above middle grey.
    kernel void brightness(texture2d<float, access::read> src [[texture(0)]], device float *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        out[gid.y * src.get_width() + gid.x] = luma(src.read(gid).rgb);
    }

    kernel void linearBrightness(texture2d<float, access::read> src [[texture(0)]], device float *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        out[gid.y * src.get_width() + gid.x] = pow(saturate(luma(src.read(gid).rgb)), 1 / 2.4);
    }

    kernel void stopsBrightness(texture2d<float, access::read> src [[texture(0)]], device float *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        out[gid.y * src.get_width() + gid.x] = stops(src.read(gid).rgb);
    }

    kernel void store16(texture2d<float, access::read> src [[texture(0)]], device ushort4 *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        out[gid.y * src.get_width() + gid.x] = ushort4(float4(saturate(src.read(gid).rgb), 1) * 65535 + 0.5);
    }

    kernel void storeHalf(texture2d<float, access::read> src [[texture(0)]], device half4 *out [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        out[gid.y * src.get_width() + gid.x] = half4(half3(src.read(gid).rgb), 1);
    }

    kernel void clear(texture2d<float, access::write> dst [[texture(0)]], uint2 gid [[thread_position_in_grid]]) { dst.write(float4(0), gid); }
    """
}
