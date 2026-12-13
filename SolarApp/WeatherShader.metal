#include <SwiftUI/SwiftUI_Metal.h>
#include <metal_stdlib>
using namespace metal;

// 2D 哈希噪声
static float wHash21(float2 p) {
    p = fract(p * float2(234.34, 435.345));
    p += dot(p, p + 34.23);
    return fract(p.x * p.y);
}

// 点到线段的距离（SDF）
static float wSegDist(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h);
}

// 雨滴：逐像素光照的斜向雨丝（头部高光 + 中心亮 + 尾部渐隐）
[[ stitchable ]] half4 rainShader(float2 position, SwiftUI::Layer layer, float2 size, float time, float intensity) {
    half4 bg = layer.sample(position);

    int count = int(70.0 + 60.0 * intensity);
    half3 rainCol = half3(0.82, 0.92, 1.0);

    for (int i = 0; i < count; i++) {
        float2 seed = float2(float(i) * 1.7 + 3.1, float(i) * 0.9 + 7.7);
        float r1 = wHash21(seed);
        float r2 = wHash21(seed + 13.7);

        // 雨滴水平位置固定，垂直随时间循环
        float x = r1 * size.x;
        float speed = 700.0 + r2 * 500.0;
        float span = size.y + 220.0;
        float y = fract(time * speed / span + r2) * span - 110.0;

        // 斜向线段
        float slant = 10.0 + r2 * 6.0;
        float len = 18.0 + r1 * 22.0;
        float2 a = float2(x, y);
        float2 b = float2(x - slant, y + len);

        float d = wSegDist(position, a, b);
        float wdt = 0.7 + r2 * 0.7;
        if (d < wdt) {
            float edge = 1.0 - d / wdt;
            float2 ab = b - a;
            float along = clamp(dot(position - a, ab) / dot(ab, ab), 0.0, 1.0);
            float head = 1.0 - smoothstep(0.0, 0.25, along);
            half3 c = rainCol * (edge * 0.55 + head * 0.55);
            float alpha = edge * (0.45 + r2 * 0.30);
            bg.rgb = mix(bg.rgb, c, alpha);
        }
    }
    return bg;
}

// 透传：非雨天气时原样返回
[[ stitchable ]] half4 passthrough(float2 position, SwiftUI::Layer layer) {
    return layer.sample(position);
}
