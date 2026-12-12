#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// 玻璃上水珠：哈希网格生成水滴 → 球面法线 → UV 折射 → 镜面高光 → 滑落拖尾

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

[[ stitchable ]] half4 rainGlass(float2 pos,
                                 SwiftUI::Layer layer,
                                 float time,
                                 float density,
                                 float refract) {
    float cell = mix(96.0, 58.0, clamp(density, 0.0, 1.0));
    float2 off = float2(0.0);
    float spec = 0.0;
    float shade = 0.0;

    float2 g = floor(pos / cell);

    for (int y = -1; y <= 3; y++) {
        for (int x = -1; x <= 1; x++) {
            float2 cellId = g + float2(float(x), float(y));
            float r0 = hash21(cellId);
            if (r0 > 0.62) { continue; }

            float r1 = hash21(cellId + 17.31);
            float r2 = hash21(cellId + 41.77);

            float2 origin = cellId * cell;
            float2 c = origin + float2(4.0 + r1 * (cell - 8.0),
                                       4.0 + r2 * (cell - 8.0));

            // 停留 → 滑落：一个循环里前 70% 静止，后 30% 下坠
            float cycle = fract(time * 0.09 + r1 * 3.7);
            float slide = smoothstep(0.70, 1.0, cycle);
            c.y += slide * slide * cell * 1.5;

            float radius = 1.8 + r0 * 4.6;
            float d = length(pos - c);

            if (d < radius) {
                float h = sqrt(max(0.0, 1.0 - (d * d) / (radius * radius)));
                float2 dir = (pos - c) / max(d, 1e-4);
                off -= dir * h * refract * radius * 0.9;   // 透镜式向内折射
                spec += pow(h, 4.0) * 0.85;
                shade += h * 0.18;
            }

            // 拖尾：只在滑落阶段出现，越往上越淡越细
            if (slide > 0.01) {
                float dy = c.y - pos.y;
                float maxLen = radius * 10.0;
                if (dy > 0.0 && dy < maxLen) {
                    float taper = 1.0 - dy / maxLen;
                    float halfW = max(radius * 0.30 * taper, 0.5);
                    if (abs(pos.x - c.x) < halfW) {
                        spec += taper * 0.16 * slide;
                    }
                }
            }
        }
    }

    half4 col = layer.sample(pos + off);
    col.rgb += half3(spec * 0.50);
    col.rgb *= half3(1.0 - clamp(shade, 0.0, 0.30));
    return col;
}
