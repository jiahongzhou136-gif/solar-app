import SwiftUI

// MARK: - 玻璃水珠（苹果天气风格）

/// 给整块内容加一层屏幕空间的水珠：水滴停留、滑落、拖尾，并对下层做透镜折射。
///
/// 性能约束：
/// - 只在雨天开启；晴/阴直接返回原内容，零开销
/// - 24fps 驱动（不是 60），配合 TimelineView 的 periodic 时钟
/// - 系统「减弱动态效果」或低电量模式下自动禁用
struct RainGlassOverlay: ViewModifier {
    let enabled: Bool
    var density: Float = 0.55
    var refract: Float = 1.15

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool {
        guard enabled, !reduceMotion else { return false }
        return !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func body(content: Content) -> some View {
        if active {
            TimelineView(.periodic(from: .now, by: 1.0 / 24.0)) { ctx in
                content.layerEffect(
                    ShaderLibrary.rainGlass(
                        .float(shaderTime(ctx.date)),
                        .float(density),
                        .float(refract)
                    ),
                    maxSampleOffset: CGSize(width: 26, height: 26)
                )
            }
        } else {
            content
        }
    }

    private func shaderTime(_ date: Date) -> Float {
        // 取 1000 秒为一个循环，避免 Float 精度随时间推移下降导致水珠抖动
        Float(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000))
    }
}

extension View {
    func rainGlass(enabled: Bool, density: Float = 0.55, refract: Float = 1.15) -> some View {
        modifier(RainGlassOverlay(enabled: enabled, density: density, refract: refract))
    }
}
