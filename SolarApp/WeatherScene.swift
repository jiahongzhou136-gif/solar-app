import SwiftUI

// MARK: - 天气场景（程序化渲染，替代静态背景图）
//
// 旧实现的问题：
//  1) 背景是 4 张 ~1.5MB PNG + 独立漂移动画，另叠 RainLayer / LightningLayer / NightSkyLayer 三个 30fps Canvas；
//     前景还有 RainOverlay/SnowOverlay 一个 30fps Canvas，同时 FlowBands 也常驻 30fps —— 最多 5~6 路逐帧重绘。
//  2) 雨在背景里画一遍、前景再画一遍，两套算法互不相关。
//  3) 前景 overlay `.ignoresSafeArea()` 展开后 Canvas 原点变成屏幕左上角，而卡片帧记录在安全区的
//     "weatherSpace" 里，雨滴/积雪实际比卡片高出一个状态栏高度（~47~59pt）。
//  4) 卡片帧变化直接改 ContentView 的 @State，滚动时每帧都会让整个主界面 body（含所有玻璃卡）重算。
//
// 新实现：
//  - 一层程序化天空：渐变天空 / 太阳 / 月亮 / 星星 / 多层云 / 雨雪 / 雾 / 闪电，全部在一个 24fps Canvas 里画完。
//  - 前景层只保留与卡片交互的部分（雨滴落在卡顶溅射、玻璃表面水珠下滑、雪在卡片顶部堆积、雷暴点亮卡片），
//    坐标按 overlay 自身在 weatherSpace 里的原点换算，修掉偏移。
//  - 卡片帧放进独立 ObservableObject，滚动时只重绘天气前景，不再带崩整个主界面。
//  - 支持「减弱动态效果」：自动降帧/静止；无雨雪时不启动前景 Canvas。

/// 卡片帧共享容器：把帧变化从 ContentView 的 state 里剥离出来。
final class WeatherFrameStore: ObservableObject {
    @Published var frames: [CGRect] = []

    func update(_ newFrames: [CGRect]) {
        guard newFrames != frames else { return }
        frames = newFrames
    }
}

struct WeatherCardFrames: PreferenceKey {
    static var defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct WeatherCardReporter: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geo in
                Color.clear.preference(key: WeatherCardFrames.self,
                                       value: [geo.frame(in: .named("weatherSpace"))])
            }
        }
    }
}

// MARK: - 背景

struct WeatherBackdrop: View {
    let kind: WeatherKind
    var isNight: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
            Canvas(rendersAsynchronously: true) { context, size in
                WeatherSceneRenderer.drawBackdrop(
                    kind: kind,
                    isNight: isNight,
                    size: size,
                    t: timeline.date.timeIntervalSinceReferenceDate,
                    ctx: context
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

// MARK: - 前景（与卡片联动）

struct WeatherOverlay: View {
    let kind: WeatherKind
    @ObservedObject var framesStore: WeatherFrameStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var snowStart = Date()

    private var interactive: Bool {
        kind == .rain || kind == .thunderstorm || kind == .snow
    }

    var body: some View {
        if interactive {
            GeometryReader { proxy in
                // overlay 忽略安全区后从屏幕原点开始，而卡片帧在 weatherSpace（安全区内）——这里换算成 overlay 局部坐标
                let origin = proxy.frame(in: .named("weatherSpace")).origin
                let localFrames = framesStore.frames.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) }
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
                    Canvas(rendersAsynchronously: true) { context, size in
                        let now = timeline.date
                        WeatherSceneRenderer.drawOverlay(
                            kind: kind,
                            frames: localFrames,
                            size: size,
                            t: now.timeIntervalSinceReferenceDate,
                            snowElapsed: now.timeIntervalSince(snowStart),
                            ctx: context
                        )
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .onAppear { snowStart = Date() }
            .onChange(of: kind) { snowStart = Date() }
        }
    }
}

// MARK: - 渲染器

enum WeatherSceneRenderer {

    // 确定性伪随机：同一 seed 每帧结果一致，TimelineView 逐帧重算不会闪
    @inline(__always)
    static func rnd(_ n: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &+ 0x9E3779B97F4A7C15
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        x = x ^ (x >> 31)
        return Double(x % 1_000_000) / 1_000_000.0
    }

    // MARK: 背景

    static func drawBackdrop(kind: WeatherKind, isNight: Bool, size: CGSize,
                             t: TimeInterval, ctx: GraphicsContext) {
        let w = size.width
        let h = size.height
        guard w > 1, h > 1 else { return }

        // 天空渐变
        let stops = skyColors(kind: kind, isNight: isNight)
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(colors: stops),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h)
            )
        )

        if isNight {
            drawStars(ctx: ctx, size: size, kind: kind, t: t)
        }

        // 日月
        if isNight {
            drawMoon(ctx: ctx, size: size, kind: kind)
        } else if kind == .sunny || kind == .cloudy {
            drawSun(ctx: ctx, size: size, t: t, dim: kind == .cloudy ? 0.45 : 1.0)
        }

        // 云层
        drawClouds(ctx: ctx, size: size, kind: kind, t: t)

        // 远处降水（在卡片后面）
        switch kind {
        case .rain:
            drawRainField(ctx: ctx, size: size, t: t, count: 82, opacity: 0.95)
        case .thunderstorm:
            drawRainField(ctx: ctx, size: size, t: t, count: 120, opacity: 1.0)
        case .snow:
            drawSnowField(ctx: ctx, size: size, t: t, count: 76)
        default:
            break
        }

        // 雾/霾：雨雪天底部蒙一层水汽
        if kind == .rain || kind == .thunderstorm || kind == .snow || kind == .cloudy {
            ctx.fill(
                Path(CGRect(x: 0, y: h * 0.42, width: w, height: h * 0.58)),
                with: .linearGradient(
                    Gradient(colors: [.clear, Color(hex: 0xD7E4F0).opacity(kind == .cloudy ? 0.06 : 0.12)]),
                    startPoint: CGPoint(x: 0, y: h * 0.42),
                    endPoint: CGPoint(x: 0, y: h)
                )
            )
        }

        // 顶部轻微压暗：亮云飘到标题下也不糊掉白字
        ctx.fill(
            Path(CGRect(x: 0, y: 0, width: w, height: h * 0.16)),
            with: .linearGradient(
                Gradient(colors: [isNight ? Color.black.opacity(0.22) : Color(hex: 0x061426).opacity(0.20),
                                  Color.black.opacity(0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h * 0.16)
            )
        )

        // 底部压暗：保证下方玻璃卡上的文字可读
        let bottom = isNight ? Color(hex: 0x01060E) : Color(hex: 0x02101F)
        ctx.fill(
            Path(CGRect(x: 0, y: h * 0.38, width: w, height: h * 0.62)),
            with: .linearGradient(
                Gradient(colors: [.clear, bottom.opacity(0.34), bottom.opacity(0.80)]),
                startPoint: CGPoint(x: 0, y: h * 0.38),
                endPoint: CGPoint(x: 0, y: h)
            )
        )

        // 闪电（雷暴）
        if kind == .thunderstorm, let pulse = lightningPulse(t) {
            let glow = pulse.glow
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(Color.white.opacity(glow * 0.10)))
            let bolt = boltPath(seed: pulse.cycle * 13, width: w, height: h * 0.52)
            ctx.stroke(bolt, with: .color(Color(hex: 0xBBD6FF).opacity(glow * 0.48)), lineWidth: 3.8)
            ctx.stroke(bolt, with: .color(Color.white.opacity(glow * 0.90)), lineWidth: 1.5)
            if rnd(pulse.cycle * 3 + 7) > 0.55 {
                let sub = boltPath(seed: pulse.cycle * 11 + 2, width: w, height: h * 0.36)
                ctx.stroke(sub, with: .color(Color.white.opacity(glow * 0.62)), lineWidth: 0.9)
            }
        }
    }

    private static func skyColors(kind: WeatherKind, isNight: Bool) -> [Color] {
        let hexes: [UInt32]
        if isNight {
            switch kind {
            case .sunny:        hexes = [0x030814, 0x0A1A33, 0x16304F]
            case .cloudy:       hexes = [0x070E1A, 0x142131, 0x243445]
            case .rain:         hexes = [0x050B13, 0x101B27, 0x20303F]
            case .snow:         hexes = [0x0E1825, 0x223141, 0x384959]
            case .thunderstorm: hexes = [0x03070D, 0x0B141E, 0x16212E]
            }
        } else {
            switch kind {
            case .sunny:        hexes = [0x1B74D4, 0x5FB0F0, 0xC2E4F8]
            case .cloudy:       hexes = [0x4C6C88, 0x86A0B6, 0xC6D4E0]
            case .rain:         hexes = [0x1E2E40, 0x394D61, 0x5A6E80]
            case .snow:         hexes = [0x6C839D, 0xA2B4C6, 0xDCE6EE]
            case .thunderstorm: hexes = [0x0A1320, 0x1A293B, 0x2C3D50]
            }
        }
        return hexes.map { Color(hex: $0) }
    }

    private static func drawStars(ctx: GraphicsContext, size: CGSize, kind: WeatherKind, t: TimeInterval) {
        let count: Int
        let dim: Double
        switch kind {
        case .sunny:        count = 46; dim = 1.0
        case .cloudy:       count = 18; dim = 0.55
        case .snow:         count = 10; dim = 0.35
        case .rain:         count = 6;  dim = 0.22
        case .thunderstorm: count = 4;  dim = 0.18
        }
        for i in 0..<count {
            let s1 = rnd(i * 37 + 5)
            let s2 = rnd(i * 61 + 11)
            let x = s1 * size.width
            let y = s2 * size.height * 0.62
            let twinkle = 0.25 + 0.75 * abs(sin(t * (0.5 + s1 * 0.9) + s2 * 6.28))
            let r = 0.6 + s2 * 1.1
            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color.white.opacity(twinkle * 0.85 * dim))
            )
        }
        // 流星：每 9 秒一颗
        let phase = (t / 9.0).truncatingRemainder(dividingBy: 1.0)
        if phase < 0.085, dim > 0.4 {
            let p = phase / 0.085
            let sx = size.width * (0.10 + 0.55 * p)
            let sy = size.height * (0.05 + 0.15 * p)
            var m = Path()
            m.move(to: CGPoint(x: sx, y: sy))
            m.addLine(to: CGPoint(x: sx + 58, y: sy + 38))
            ctx.stroke(
                m,
                with: .linearGradient(
                    Gradient(colors: [Color.white.opacity(0.85), Color.white.opacity(0)]),
                    startPoint: CGPoint(x: sx, y: sy),
                    endPoint: CGPoint(x: sx + 58, y: sy + 38)
                ),
                lineWidth: 1.3
            )
        }
    }

    private static func drawSun(ctx: GraphicsContext, size: CGSize, t: TimeInterval, dim: Double) {
        let c = CGPoint(x: size.width * 0.78, y: size.height * 0.15)
        let haloR = min(size.width, size.height) * 0.46
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - haloR, y: c.y - haloR, width: haloR * 2, height: haloR * 2)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(hex: 0xFFF3C4).opacity(0.55 * dim),
                    Color(hex: 0xFFE7A0).opacity(0.18 * dim),
                    .clear
                ]),
                center: c, startRadius: 0, endRadius: haloR
            )
        )
        // 多云（dim 低）时只留光晕，不露硬边白盘
        guard dim > 0.7 else { return }
        let pulse = 1 + 0.035 * sin(t * 0.8)
        let r = CGFloat(21.0 * pulse)
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
            with: .radialGradient(
                Gradient(colors: [Color.white.opacity(0.95), Color(hex: 0xFFF4CF).opacity(0.95)]),
                center: c, startRadius: 0, endRadius: r
            )
        )
    }

    private static func drawMoon(ctx: GraphicsContext, size: CGSize, kind: WeatherKind) {
        let visible: Double
        switch kind {
        case .sunny: visible = 1.0
        case .cloudy: visible = 0.75
        case .snow: visible = 0.45
        case .rain: visible = 0.3
        case .thunderstorm: visible = 0.22
        }
        let c = CGPoint(x: size.width * 0.79, y: size.height * 0.15)
        let haloR = min(size.width, size.height) * 0.30
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - haloR, y: c.y - haloR, width: haloR * 2, height: haloR * 2)),
            with: .radialGradient(
                Gradient(colors: [Color(hex: 0xBFD8FF).opacity(0.28 * visible), .clear]),
                center: c, startRadius: 0, endRadius: haloR
            )
        )
        let r: CGFloat = 21
        var crescent = Path()
        crescent.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        crescent.addEllipse(in: CGRect(x: c.x - r + 11, y: c.y - r - 5, width: r * 1.86, height: r * 1.86))
        ctx.fill(crescent, with: .color(Color(hex: 0xE9F1FB).opacity(0.88 * visible)), style: FillStyle(eoFill: true))
    }

    private static func drawClouds(ctx: GraphicsContext, size: CGSize, kind: WeatherKind, t: TimeInterval) {
        // 按天气分别配色，避免多云/雪天一片死白
        let count: Int
        let topHex: UInt32
        let midHex: UInt32
        let alpha: Double
        let speed: Double
        var big: CGFloat = 1.0
        switch kind {
        case .sunny:
            count = 4; topHex = 0xFDFEFF; midHex = 0xD4E6F1; alpha = 0.32; speed = 3.5
        case .cloudy:
            count = 11; topHex = 0xE6EEF5; midHex = 0x8FA6BA; alpha = 0.78; speed = 6.0; big = 1.06
        case .rain:
            count = 12; topHex = 0x56677A; midHex = 0x2A3A4B; alpha = 0.82; speed = 8.0
        case .snow:
            count = 9; topHex = 0xEDF3F8; midHex = 0xAFC2D2; alpha = 0.72; speed = 5.0
        case .thunderstorm:
            count = 14; topHex = 0x4E6074; midHex = 0x1E2A38; alpha = 0.88; speed = 9.0
        }
        let w = size.width
        let h = size.height

        for i in 0..<count {
            let s1 = rnd(i * 17 + 3)
            let s2 = rnd(i * 31 + 5)
            let s3 = rnd(i * 7 + 11)
            let cw = w * CGFloat(0.32 + s1 * 0.38) * big
            let ch = h * CGFloat(0.07 + s2 * 0.07)
            let travel = w + cw * 1.4
            let spd = CGFloat(speed * (0.55 + s1 * 0.9))
            let px = (s3 * Double(travel) + t * Double(spd)).truncatingRemainder(dividingBy: Double(travel))
            let cx = CGFloat(px) - cw * 0.7
            // 下移到 0.09~0.39 高度带，避开顶部标题
            let cy = h * CGFloat(0.09 + rnd(i * 41 + 9) * 0.30)

            var p = Path()
            // 底部椭圆压扁：软边积云，底缘不那么圆(避免裁切产生硬线)
            p.addEllipse(in: CGRect(x: cx - cw * 0.50, y: cy - ch * 0.28, width: cw * 0.56, height: ch * 0.54))
            p.addEllipse(in: CGRect(x: cx - cw * 0.24, y: cy - ch * 0.58, width: cw * 0.64, height: ch * 0.80))
            p.addEllipse(in: CGRect(x: cx + cw * 0.04, y: cy - ch * 0.42, width: cw * 0.56, height: ch * 0.68))
            p.addEllipse(in: CGRect(x: cx - cw * 0.12, y: cy - ch * 0.14, width: cw * 0.82, height: ch * 0.42))

            let top = Color(hex: topHex).opacity(alpha)
            let mid = Color(hex: midHex).opacity(alpha * 0.62)
            ctx.fill(
                p,
                with: .radialGradient(
                    Gradient(colors: [top, mid, .clear]),
                    center: CGPoint(x: cx, y: cy - ch * 0.15),
                    startRadius: 2,
                    endRadius: cw * 0.62
                )
            )
        }
    }

    private static func drawRainField(ctx: GraphicsContext, size: CGSize, t: TimeInterval,
                                      count: Int, opacity: Double) {
        let w = size.width
        let h = size.height
        let dropColor = Color(hex: 0xD8E8F8)
        for i in 0..<count {
            let s1 = rnd(i * 53 + 1)
            let s2 = rnd(i * 97 + 2)
            let speed = 0.75 + s2 * 0.95
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let fall = phase * phase
            let x = CGFloat(s1) * (w + 140) - 70
            let y = CGFloat(fall) * (h + 180) - 90
            let len = CGFloat(10 + s2 * 16)
            let slant = CGFloat(5 + s2 * 6)
            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - slant, y: y + len))
            ctx.stroke(
                p,
                with: .color(dropColor.opacity((0.10 + s2 * 0.16) * opacity)),
                lineWidth: 0.8 + s2 * 0.7
            )
        }
    }

    private static func drawSnowField(ctx: GraphicsContext, size: CGSize, t: TimeInterval, count: Int) {
        let w = size.width
        let h = size.height
        for i in 0..<count {
            let s1 = rnd(i * 71 + 4)
            let s2 = rnd(i * 43 + 8)
            let speed = 0.16 + s2 * 0.16
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let sway = sin(t * 0.55 + s1 * 6.28) * 13
            let x = CGFloat(s1) * w + CGFloat(sway)
            let y = CGFloat(phase) * (h + 110) - 55
            let r = CGFloat(1.0 + s2 * 1.7)
            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color.white.opacity(0.30 + s1 * 0.42))
            )
        }
    }

    // MARK: 闪电

    private static func lightningPulse(_ t: TimeInterval) -> (glow: Double, cycle: Int)? {
        let period = 5.5
        let cycle = Int(t / period)
        let within = t - Double(cycle) * period
        let r = rnd(cycle * 7 + 19)
        guard r > 0.42 else { return nil }
        let at = period * (0.18 + r * 0.62)
        let d = abs(within - at)
        guard d < 0.22 else { return nil }
        var glow = 1.0 - d / 0.22
        glow *= 0.62 + 0.38 * abs(sin(within * 86.0))
        return (glow, cycle)
    }

    private static func boltPath(seed: Int, width: CGFloat, height: CGFloat) -> Path {
        var p = Path()
        var x = width * (0.18 + CGFloat(rnd(seed)) * 0.64)
        var y: CGFloat = -8
        p.move(to: CGPoint(x: x, y: y))
        let segments = 7 + Int(rnd(seed + 5) * 6)
        for i in 1...segments {
            let hVal = rnd(seed * 13 + i)
            let nx = x + CGFloat(hVal - 0.5) * width * 0.30
            let ny = y + height / CGFloat(segments)
            p.addLine(to: CGPoint(x: nx, y: ny))
            if hVal > 0.62 {
                let h2 = rnd(seed * 17 + i * 3)
                let bx = nx + CGFloat(h2 - 0.5) * width * 0.16
                let by = ny + height * 0.07
                p.move(to: CGPoint(x: nx, y: ny))
                p.addLine(to: CGPoint(x: bx, y: by))
                p.move(to: CGPoint(x: nx, y: ny))
            }
            x = nx
            y = ny
        }
        return p
    }

    // MARK: 前景（降雨/降雪与卡片交互）

    static func drawOverlay(kind: WeatherKind, frames: [CGRect], size: CGSize,
                            t: TimeInterval, snowElapsed: TimeInterval, ctx: GraphicsContext) {
        switch kind {
        case .rain:
            drawRainForeground(ctx: ctx, frames: frames, size: size, t: t, intensity: 0.55)
        case .thunderstorm:
            drawRainForeground(ctx: ctx, frames: frames, size: size, t: t, intensity: 1.0)
            if let pulse = lightningPulse(t) {
                // 闪电也照亮前景卡片（画在卡片之上，轻微泛白）
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color.white.opacity(pulse.glow * 0.07)))
            }
        case .snow:
            drawSnowForeground(ctx: ctx, frames: frames, size: size, t: t)
            drawSnowCaps(ctx: ctx, frames: frames, elapsed: snowElapsed)
        default:
            break
        }
    }

    private static func drawRainForeground(ctx: GraphicsContext, frames: [CGRect],
                                           size: CGSize, t: TimeInterval, intensity: Double) {
        let w = size.width
        let h = size.height
        let count = Int(26 * intensity) + 12

        // 1) 近景雨滴：被卡片挡住（在卡片顶面终止），不再穿过玻璃卡
        for i in 0..<count {
            let s1 = rnd(i * 89 + i / 13 + 1)
            let s2 = rnd(i * 47 + 3)
            let speed = 0.62 + s2 * 0.45
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let x = CGFloat(s1) * (w + 120) - 60
            let y = CGFloat(phase) * (h + 220) - 110
            let len0 = CGFloat(14 + s2 * 20)
            let slant = CGFloat(6 + s2 * 7)
            let tipX = x - slant

            var visible = true
            var drawLen = len0
            for card in frames where tipX >= card.minX && tipX <= card.maxX {
                let top = card.minY
                if y >= top {
                    visible = false
                    break
                }
                if y + len0 >= top {
                    drawLen = max(0, top - y)
                }
            }
            guard visible, drawLen > 1 else { continue }

            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - slant, y: y + drawLen))
            ctx.stroke(
                p,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(hex: 0xEAF4FF).opacity(0.58 + s2 * 0.28),
                        Color(hex: 0xEAF4FF).opacity(0)
                    ]),
                    startPoint: CGPoint(x: x, y: y),
                    endPoint: CGPoint(x: x - slant, y: y + drawLen)
                ),
                lineWidth: CGFloat(1.0 + s2 * 0.7)
            )
        }

        // 2) 卡片联动：卡顶湿润高光 + 顶面溅射 + 玻璃表面水珠下滑
        for (index, card) in frames.enumerated() {
            // 卡顶湿润高光：玻璃边缘被雨打湿
            let inset: CGFloat = 14
            let wetLine = Path { p in
                p.move(to: CGPoint(x: card.minX + inset, y: card.minY + 1.2))
                p.addLine(to: CGPoint(x: card.maxX - inset, y: card.minY + 1.2))
            }
            ctx.stroke(
                wetLine,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0),
                                      Color(hex: 0xEAF4FF).opacity(0.38),
                                      Color(hex: 0xEAF4FF).opacity(0)]),
                    startPoint: CGPoint(x: card.minX + inset, y: 0),
                    endPoint: CGPoint(x: card.maxX - inset, y: 0)
                ),
                lineWidth: 1.2
            )
            drawCardSplashes(ctx: ctx, card: card, t: t, seed: index * 131 + 17)
            drawCardBeads(ctx: ctx, card: card, t: t, seed: index * 173 + 29)
        }
    }

    /// 雨滴落在卡片顶边的水花：小圆环扩散 + 飞溅水珠
    private static func drawCardSplashes(ctx: GraphicsContext, card: CGRect, t: TimeInterval, seed: Int) {
        guard card.width > 60 else { return }
        let n = max(4, min(8, Int(card.width / 56)))
        for j in 0..<n {
            let s1 = rnd(seed + j * 29)
            let s2 = rnd(seed + j * 53 + 5)
            let period = 0.9 + s2 * 0.9
            let prog = ((t / period) + s1).truncatingRemainder(dividingBy: 1.0)
            guard prog < 0.42 else { continue }
            let p = prog / 0.42
            let x = card.minX + 14 + CGFloat(s1) * (card.width - 28)
            let fade = (1 - p) * 0.72
            let radius = CGFloat(2.4 + p * 10)
            let ring = CGRect(x: x - radius, y: card.minY - radius * 0.55,
                              width: radius * 2, height: radius * 1.1)
            ctx.stroke(Path(ellipseIn: ring),
                       with: .color(Color(hex: 0xEAF4FF).opacity(fade)), lineWidth: 1.1)
            for k in 0..<3 {
                let a = rnd(seed + j * 11 + k) * 6.28
                let dist = CGFloat(p * (4 + rnd(seed + k * 7 + j) * 6))
                let dx = CGFloat(cos(a)) * dist
                let dy = -abs(CGFloat(sin(a))) * dist * 0.8
                let r: CGFloat = 0.8 + p * 0.8
                ctx.fill(
                    Path(ellipseIn: CGRect(x: x + dx, y: card.minY + dy, width: r, height: r)),
                    with: .color(Color(hex: 0xEAF4FF).opacity(fade * 0.9))
                )
            }
        }
    }

    /// 玻璃卡片上的水珠：沿卡面缓慢下滑，拖细尾迹
    private static func drawCardBeads(ctx: GraphicsContext, card: CGRect, t: TimeInterval, seed: Int) {
        guard card.width > 60, card.height > 60 else { return }
        let n = max(3, min(6, Int(card.width / 64)))
        for j in 0..<n {
            let s1 = rnd(seed + j * 41 + 2)
            let s2 = rnd(seed + j * 67 + 9)
            let period = 7.0 + s2 * 8.0
            let prog = ((t / period) + s1).truncatingRemainder(dividingBy: 1.0)
            let fadeIn = min(1.0, prog * 8)
            let fadeOut = min(1.0, max(0.0, (1 - prog) * 5))
            let alpha = fadeIn * fadeOut * (0.62 + s2 * 0.25)
            guard alpha > 0.02 else { continue }
            // 轻微左右摆动，避免一排钉子似的直线
            let wobble = sin(CGFloat(prog) * 11 + CGFloat(s1) * 6.28) * 1.6
            let x = card.minX + 12 + CGFloat(s1) * (card.width - 24) + wobble
            let y = card.minY + 8 + CGFloat(prog) * (card.height - 22)
            let trail = CGFloat(14 + s2 * 22)
            // 尾迹
            var tp = Path()
            tp.move(to: CGPoint(x: x, y: y - trail))
            tp.addLine(to: CGPoint(x: x, y: y))
            ctx.stroke(
                tp,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0), Color(hex: 0xEAF4FF).opacity(alpha * 0.7)]),
                    startPoint: CGPoint(x: x, y: y - trail),
                    endPoint: CGPoint(x: x, y: y)
                ),
                lineWidth: 1.5
            )
            // 水珠本体 + 高光
            let r = CGFloat(1.8 + s2 * 1.4)
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r, y: y - r * 1.15, width: r * 2, height: r * 2.3)),
                with: .color(Color(hex: 0xDCEBFA).opacity(alpha))
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r * 0.45, y: y - r * 0.75, width: r * 0.7, height: r * 0.7)),
                with: .color(Color.white.opacity(alpha * 0.95))
            )
        }
    }

    private static func drawSnowForeground(ctx: GraphicsContext, frames: [CGRect],
                                           size: CGSize, t: TimeInterval) {
        let w = size.width
        let h = size.height
        for i in 0..<30 {
            let s1 = rnd(i * 71 + i / 9 + 21)
            let s2 = rnd(i * 43 + 7)
            let speed = 0.18 + s2 * 0.16
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let sway = sin(t * 0.6 + s1 * 6.28) * 14
            let x = CGFloat(s1) * w + CGFloat(sway)
            let y = CGFloat(phase) * (h + 120) - 60
            let r = CGFloat(1.1 + s2 * 1.8)

            // 落到卡片上就被挡住（进入卡面范围不画，由顶部积雪接收）
            var blocked = false
            for card in frames where x >= card.minX && x <= card.maxX && y >= card.minY {
                blocked = true
                break
            }
            if blocked { continue }

            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color.white.opacity(0.45 + s2 * 0.35))
            )
        }
    }

    /// 卡片顶部积雪：刚下时薄，随停留时间变厚（上限 15pt），带起伏与明暗
    private static func drawSnowCaps(ctx: GraphicsContext, frames: [CGRect], elapsed: TimeInterval) {
        let depth = CGFloat(4.5 + min(11.0, max(0, elapsed) / 5.5))
        for (index, card) in frames.enumerated() {
            let w = card.width
            guard w > 60 else { continue }
            let inset: CGFloat = 12
            let left = card.minX + inset
            let right = card.maxX - inset
            let top = card.minY
            let segs = max(5, Int(w / 18))

            var p = Path()
            p.move(to: CGPoint(x: left, y: top + 1.5))
            for j in 0...segs {
                let f = CGFloat(j) / CGFloat(segs)
                let xx = left + (right - left) * f
                let bump = CGFloat(rnd(index * 97 + j * 13 + 3)) * depth * 0.55
                let wave = CGFloat(sin(f * 9.0 + CGFloat(index))) * 1.6
                let edge = sin(f * CGFloat.pi) // 两端收薄，贴合卡片圆角
                let y = top - depth * (0.25 + 0.62 * edge) - bump * edge + wave * 0.4
                p.addLine(to: CGPoint(x: xx, y: y))
            }
            p.addLine(to: CGPoint(x: right, y: top + 1.5))
            p.closeSubpath()

            ctx.fill(
                p,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.95),
                        Color.white.opacity(0.74),
                        Color(hex: 0xC7D7E5).opacity(0.52)
                    ]),
                    startPoint: CGPoint(x: 0, y: top - depth - 2),
                    endPoint: CGPoint(x: 0, y: top + 3)
                )
            )
            // 顶面高光
            var hl = Path()
            hl.move(to: CGPoint(x: left + 10, y: top - depth * 0.72))
            hl.addLine(to: CGPoint(x: right - 10, y: top - depth * 0.72))
            ctx.stroke(hl, with: .color(Color.white.opacity(0.55)), lineWidth: 1.0)
        }
    }
}
