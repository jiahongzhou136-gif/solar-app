import SwiftUI

// MARK: - 天气场景（实拍照片拟真版 v4）
//
// 结构：
//  - 背景：六张实拍天空照片（Pexels 免费授权）按天气择一，Ken-Burns 慢速平移缩放；
//    上面叠 2~3 条"同一张照片裁出的羽化云带"以不同速度横向漂移 → 云的运动是真实照片纹理。
//    夜晚统一用银河实拍图 + 暗色云带 + 月亮。
//  - 降水：三层景深雨/雪（程序化，带阵风）、雷暴云内闪电。
//  - 前景：卡片顶边雨滴截断/涟漪/水花、玻璃水珠、积雪增厚、多云白天云影+玻璃反光带。
//  - 素材烘焙：weather_sim/gen_photos.py（渐变调色）+ gen_strips.py（羽化云带）。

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
    var isNight: Bool = false
    @ObservedObject var framesStore: WeatherFrameStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var snowStart = Date()

    private var interactive: Bool {
        kind == .rain || kind == .thunderstorm || kind == .snow || (kind == .cloudy && !isNight)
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
                            isNight: isNight,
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

        // ---- 实拍天空：Ken-Burns 慢漂 + 天气切换 1s 交叉淡化 ----
        let base: String
        if isNight {
            base = "SkyNight"
        } else {
            switch kind {
            case .sunny: base = "SkySunny"
            case .cloudy: base = "SkyCloudy"
            case .rain: base = "SkyRain"
            case .snow: base = "SkySnow"
            case .thunderstorm: base = "SkyThunder"
            }
        }
        let key = SceneKey(kind: kind, night: isNight)
        if key != fadeKey {
            fadePrevBase = fadeKey.map { baseName(for: $0.kind, night: $0.night) }
            fadeSwitchT = t
            fadeKey = key
        }
        var fade: Double = 1
        if fadePrevBase != nil {
            let x = min(max((t - fadeSwitchT) / 1.0, 0), 1)
            fade = x * x * (3 - 2 * x)
        }
        drawSkyPhoto(ctx, base, size: size, t: t)
        if let prev = fadePrevBase, fade < 1, prev != base {
            drawSkyPhoto(ctx, prev, size: size, t: t, alpha: 1 - fade)
        }
        if isNight && kind != .sunny {
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .color(Color.black.opacity(0.34 * fade)))
        }

        // ---- 真实照片云带漂移 ----
        if !isNight {
            switch kind {
            case .sunny:
                drawBank(ctx, "BankSunny", size: size, yFrac: 0.13, wFrac: 1.30, speed: 6, alpha: 0.88, phase: 0.13, t: t)
                drawBank(ctx, "BankSunny", size: size, yFrac: 0.31, wFrac: 0.85, speed: 9, alpha: 0.45, phase: 0.61, t: t)
            case .cloudy:
                drawBank(ctx, "BankCloudyA", size: size, yFrac: 0.08, wFrac: 1.34, speed: 5, alpha: 0.85, phase: 0.11, t: t)
                drawBank(ctx, "BankCloudyB", size: size, yFrac: 0.22, wFrac: 1.00, speed: 8, alpha: 0.78, phase: 0.44, t: t)
                drawBank(ctx, "BankCloudyC", size: size, yFrac: 0.37, wFrac: 1.10, speed: 11, alpha: 0.68, phase: 0.77, t: t)
            case .rain:
                drawBank(ctx, "BankRainA", size: size, yFrac: 0.08, wFrac: 1.38, speed: 6, alpha: 0.80, phase: 0.15, t: t)
                drawBank(ctx, "BankRainB", size: size, yFrac: 0.26, wFrac: 1.02, speed: 9, alpha: 0.60, phase: 0.58, t: t)
            case .snow:
                drawBank(ctx, "BankSnowA", size: size, yFrac: 0.12, wFrac: 1.18, speed: 5, alpha: 0.84, phase: 0.20, t: t)
                drawBank(ctx, "BankSnowB", size: size, yFrac: 0.28, wFrac: 0.98, speed: 8, alpha: 0.68, phase: 0.60, t: t)
            case .thunderstorm:
                drawBank(ctx, "BankThunderA", size: size, yFrac: 0.04, wFrac: 1.54, speed: 7, alpha: 0.92, phase: 0.20, t: t)
                drawBank(ctx, "BankThunderB", size: size, yFrac: 0.21, wFrac: 1.16, speed: 10, alpha: 0.80, phase: 0.62, t: t)
            }
        } else {
            drawBank(ctx, "BankNightA", size: size, yFrac: 0.09, wFrac: 1.30, speed: 4, alpha: 0.60, phase: 0.12, t: t)
            if kind != .sunny {
                drawBank(ctx, "BankNightB", size: size, yFrac: 0.24, wFrac: 1.02, speed: 7, alpha: 0.55, phase: 0.50, t: t)
                drawBank(ctx, "BankNightA", size: size, yFrac: 0.37, wFrac: 0.92, speed: 9, alpha: 0.45, phase: 0.80, t: t)
            }
        }

        if isNight && kind == .sunny {
            drawMoon(ctx: ctx, size: size, kind: kind)
        }

        // ---- 降水 ----
        switch kind {
        case .rain:
            drawRainField(ctx: ctx, size: size, t: t, count: 90, opacity: 0.95, isNight: isNight)
        case .thunderstorm:
            drawRainField(ctx: ctx, size: size, t: t, count: 130, opacity: 1.0, isNight: isNight)
        case .snow:
            drawSnowField(ctx: ctx, size: size, t: t, isNight: isNight)
        default:
            break
        }

        // ---- 可读性压暗：顶部标题带 + 内容带（房屋/浮标）----
        ctx.fill(
            Path(CGRect(x: 0, y: 0, width: w, height: h * 0.20)),
            with: .linearGradient(
                Gradient(colors: [isNight ? Color.black.opacity(0.34) : Color(hex: 0x061426).opacity(0.30),
                                  Color.black.opacity(0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h * 0.20)
            )
        )
        ctx.fill(
            Path(CGRect(x: 0, y: h * 0.16, width: w, height: h * 0.40)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0x061426).opacity(0), location: 0),
                    .init(color: Color(hex: 0x061426).opacity(isNight ? 0.10 : 0.14), location: 0.5),
                    .init(color: Color(hex: 0x061426).opacity(0), location: 1)
                ]),
                startPoint: CGPoint(x: 0, y: h * 0.16),
                endPoint: CGPoint(x: 0, y: h * 0.56)
            )
        )

        let bottom = isNight ? Color(hex: 0x01060E) : Color(hex: 0x02101F)
        let dayClear = !isNight && (kind == .cloudy || kind == .sunny)
        ctx.fill(
            Path(CGRect(x: 0, y: h * 0.38, width: w, height: h * 0.62)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: bottom.opacity(0), location: 0.0),
                    .init(color: bottom.opacity(dayClear ? 0.24 : 0.40), location: 0.55),
                    .init(color: bottom.opacity(dayClear ? 0.64 : 0.84), location: 1.0)
                ]),
                startPoint: CGPoint(x: 0, y: h * 0.38),
                endPoint: CGPoint(x: 0, y: h)
            )
        )

        if kind == .thunderstorm {
            drawLightning(ctx: ctx, size: size, isNight: isNight, t: t)
        }
    }

    /// 实拍天空照片：aspect-fill + 极慢平移/缩放（Ken-Burns）
    private static func drawSkyPhoto(_ ctx: GraphicsContext, _ name: String,
                                     size: CGSize, t: TimeInterval,
                                     scale: CGFloat = 1.10, panAmp: CGFloat = 9,
                                     alpha: Double = 1) {
        let img = ctx.resolve(Image(name))
        let iw = img.size.width
        let ih = img.size.height
        guard iw > 1, ih > 1, alpha > 0.01 else { return }
        let sc = max(size.width / iw, size.height / ih) * scale
        let dw = iw * sc
        let dh = ih * sc
        let ox = (size.width - dw) / 2 + CGFloat(sin(t * 0.132)) * panAmp
        let oy = (size.height - dh) / 2 + CGFloat(cos(t * 0.093)) * panAmp * 0.7
        var layer = ctx
        layer.opacity = alpha
        layer.draw(img, in: CGRect(x: ox, y: oy, width: dw, height: dh))
    }

    // 天气切换交叉淡化的状态（Canvas 在主线程渲染，跨帧记忆上一个场景）
    private struct SceneKey: Equatable {
        let kind: WeatherKind
        let night: Bool
    }
    nonisolated(unsafe) private static var fadeKey: SceneKey?
    nonisolated(unsafe) private static var fadePrevBase: String?
    nonisolated(unsafe) private static var fadeSwitchT: TimeInterval = 0

    private static func baseName(for kind: WeatherKind, night: Bool) -> String {
        if night { return "SkyNight" }
        switch kind {
        case .sunny: return "SkySunny"
        case .cloudy: return "SkyCloudy"
        case .rain: return "SkyRain"
        case .snow: return "SkySnow"
        case .thunderstorm: return "SkyThunder"
        }
    }

    /// 羽化实拍云带：横向循环漂移（x ∈ [-w, W]），轻微上下浮动
    private static func drawBank(_ ctx: GraphicsContext, _ name: String, size: CGSize,
                                 yFrac: Double, wFrac: Double, speed: Double,
                                 alpha: Double, phase: Double, t: TimeInterval) {
        let img = ctx.resolve(Image(name))
        let iw = img.size.width
        let ih = img.size.height
        guard iw > 1, ih > 1 else { return }
        let w = size.width * CGFloat(wFrac)
        let h = w * ih / iw
        let travel = Double(size.width) + Double(w)
        var raw = (phase * travel + t * speed).truncatingRemainder(dividingBy: travel)
        if raw < 0 { raw += travel }
        let x = CGFloat(raw) - w
        let y = size.height * CGFloat(yFrac) + CGFloat(sin(t * 0.35 + phase * 6.28)) * 3
        var layer = ctx
        layer.opacity = alpha
        layer.draw(img, in: CGRect(x: x, y: y, width: w, height: h))
    }

    private static func drawMoon(ctx: GraphicsContext, size: CGSize, kind: WeatherKind) {
        let vis: Double
        switch kind {
        case .sunny: vis = 1.0
        case .cloudy: vis = 0.72
        case .snow: vis = 0.42
        case .rain: vis = 0.28
        case .thunderstorm: vis = 0.20
        }
        let c = CGPoint(x: size.width * 0.80, y: size.height * 0.145)
        let halo = min(size.width, size.height) * 0.34
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - halo, y: c.y - halo, width: halo * 2, height: halo * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0xD9E7FF).opacity(0.36 * vis), location: 0),
                    .init(color: Color(hex: 0xB6CEFF).opacity(0.12 * vis), location: 0.45),
                    .init(color: Color(hex: 0xB6CEFF).opacity(0), location: 1)
                ]),
                center: c, startRadius: 8, endRadius: halo
            )
        )

        // 月牙：外圆弧 + 内切圆弧采样成闭合路径（避免双圆 evenodd 溢出）
        let r: CGFloat = 21
        let d: CGFloat = 13.5
        let a = acos(Double(d / (2 * r)))
        let segs = 30
        var p = Path()
        let startA = -a
        let endA = a - Double.pi * 2
        for i in 0...segs {
            let ang = startA + (endA - startA) * Double(i) / Double(segs)
            let pt = CGPoint(x: c.x + r * CGFloat(cos(ang)), y: c.y + r * CGFloat(sin(ang)))
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        for i in 1...segs {
            let ang = Double.pi - a + (2 * a) * Double(i) / Double(segs)
            p.addLine(to: CGPoint(x: c.x + d + r * CGFloat(cos(ang)),
                                  y: c.y + r * CGFloat(sin(ang))))
        }
        p.closeSubpath()
        ctx.fill(
            p,
            with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.97 * vis), Color(hex: 0xCDDCEE).opacity(0.86 * vis)]),
                startPoint: CGPoint(x: c.x - r, y: c.y - r),
                endPoint: CGPoint(x: c.x + r * 0.4, y: c.y + r)
            )
        )
        // 月面淡斑
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 15.6, y: c.y - 5.6, width: 7.2, height: 7.2)),
                 with: .color(Color(hex: 0x9FB4CE).opacity(0.20 * vis)))
        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 12.6, y: c.y + 6.4, width: 5.2, height: 5.2)),
                 with: .color(Color(hex: 0x9FB4CE).opacity(0.20 * vis)))
    }

    // MARK: 云（体积贴图多层视差）

    // MARK: 降水

    private static func windAt(_ t: TimeInterval) -> Double {
        3.5 + 3.0 * sin(t * 0.35) + 1.5 * sin(t * 0.9 + 1.3)
    }

    private static func drawRainField(ctx: GraphicsContext, size: CGSize, t: TimeInterval,
                                      count: Int, opacity: Double, isNight: Bool) {
        let w = size.width
        let h = size.height
        let wind = windAt(t)
        let col = Color(hex: isNight ? 0xBFD4E8 : 0xE2EEF9)
        let layers: [(frac: Double, wMin: Double, wMax: Double, lMin: Double, lMax: Double,
                      aMin: Double, aMax: Double, sMin: Double, sMax: Double)] = [
            (0.55, 0.55, 0.95, 6, 12, 0.07, 0.15, 0.55, 0.85),
            (0.30, 0.85, 1.35, 11, 20, 0.11, 0.22, 0.80, 1.25),
            (0.15, 1.30, 2.00, 18, 32, 0.16, 0.28, 1.10, 1.60)
        ]
        var idx = 0
        for L in layers {
            let n = max(2, Int(Double(count) * L.frac))
            for _ in 0..<n {
                idx += 1
                let s1 = rnd(idx * 53 + 1)
                let s2 = rnd(idx * 97 + 2)
                let s3 = rnd(idx * 31 + 9)
                let speed = L.sMin + s2 * (L.sMax - L.sMin)
                let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
                let fall = phase * phase
                let x = CGFloat(s1) * (w + 160) - 80
                let y = CGFloat(fall) * (h + 160) - 80
                let len = CGFloat(L.lMin + s2 * (L.lMax - L.lMin))
                let slant = CGFloat(wind * (0.55 + s3 * 0.9))
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x - slant, y: y + len))
                ctx.stroke(
                    p,
                    with: .color(col.opacity((L.aMin + s2 * (L.aMax - L.aMin)) * opacity)),
                    lineWidth: CGFloat(L.wMin + s3 * (L.wMax - L.wMin))
                )
            }
        }
    }

    private static func drawSnowField(ctx: GraphicsContext, size: CGSize, t: TimeInterval, isNight: Bool) {
        let w = size.width
        let h = size.height
        let col = Color(hex: isNight ? 0xE6EEF7 : 0xFFFFFF)
        let layers: [(n: Int, rMin: Double, rMax: Double, aMin: Double, aMax: Double,
                      sMin: Double, sMax: Double, sway: Double)] = [
            (58, 0.55, 1.15, 0.22, 0.42, 0.08, 0.16, 7),
            (28, 1.00, 1.90, 0.34, 0.58, 0.15, 0.25, 12),
            (12, 1.80, 3.00, 0.50, 0.78, 0.24, 0.36, 18)
        ]
        var idx = 0
        for L in layers {
            for _ in 0..<L.n {
                idx += 1
                let s1 = rnd(idx * 71 + 4)
                let s2 = rnd(idx * 43 + 8)
                let s3 = rnd(idx * 23 + 2)
                let speed = L.sMin + s2 * (L.sMax - L.sMin)
                let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
                let swirl = sin(t * 0.5 + s1 * 6.28 + Double(idx) * 0.1) * L.sway
                let x = CGFloat(s1) * (w + 40) - 20 + CGFloat(swirl)
                let y = CGFloat(phase) * (h + 100) - 50
                let r = CGFloat(L.rMin + s3 * (L.rMax - L.rMin))
                ctx.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                    with: .color(col.opacity(L.aMin + s2 * (L.aMax - L.aMin)))
                )
            }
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
        glow = glow * glow
        glow *= 0.62 + 0.38 * abs(sin(within * 86.0))
        return (glow, cycle)
    }

    private static func boltPath(seed: Int, width: CGFloat, height: CGFloat) -> (path: Path, startX: CGFloat) {
        var p = Path()
        let startX = width * (0.18 + CGFloat(rnd(seed)) * 0.64)
        var x = startX
        var y: CGFloat = -8
        p.move(to: CGPoint(x: x, y: y))
        let segments = 8 + Int(rnd(seed + 5) * 6)
        for i in 1...segments {
            let hv = rnd(seed * 13 + i)
            let nx = x + CGFloat(hv - 0.5) * width * 0.28 + (i > 2 ? (x - startX) * -0.02 : 0)
            let ny = y + height / CGFloat(segments)
            p.addLine(to: CGPoint(x: nx, y: ny))
            if hv > 0.58 {
                let h2 = rnd(seed * 17 + i * 3)
                let bx = nx + CGFloat(h2 - 0.5) * width * 0.18
                let by = ny + height * CGFloat(0.05 + h2 * 0.08)
                p.move(to: CGPoint(x: nx, y: ny))
                p.addLine(to: CGPoint(x: bx, y: by))
                p.move(to: CGPoint(x: nx, y: ny))
            }
            x = nx
            y = ny
        }
        return (p, startX)
    }

    private static func drawLightning(ctx: GraphicsContext, size: CGSize, isNight: Bool, t: TimeInterval) {
        guard let pulse = lightningPulse(t) else { return }
        let w = size.width
        let h = size.height
        let glow = pulse.glow
        let bolt = boltPath(seed: pulse.cycle * 13, width: w, height: h * 0.50)

        // 云内局部照亮（不是整屏泛白）
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0xE8F0FF).opacity(glow * 0.42), location: 0),
                    .init(color: Color(hex: 0xBFD4FF).opacity(glow * 0.18), location: 0.35),
                    .init(color: Color(hex: 0xBFD4FF).opacity(0), location: 1)
                ]),
                center: CGPoint(x: bolt.startX, y: h * 0.16),
                startRadius: 10, endRadius: w * 0.85
            )
        )
        ctx.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .color(Color(hex: isNight ? 0x8FA9CC : 0xFFFFFF)
                    .opacity(glow * (isNight ? 0.05 : 0.045))))

        ctx.stroke(bolt.path, with: .color(Color(hex: 0x9FC6FF).opacity(glow * 0.22)),
                   style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round))
        ctx.stroke(bolt.path, with: .color(Color(hex: 0xD6E6FF).opacity(glow * 0.55)),
                   style: StrokeStyle(lineWidth: 4.2, lineCap: .round, lineJoin: .round))
        ctx.stroke(bolt.path, with: .color(Color.white.opacity(glow * 0.96)),
                   style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

        if rnd(pulse.cycle * 3 + 7) > 0.5 {
            let sub = boltPath(seed: pulse.cycle * 11 + 2, width: w, height: h * 0.34)
            ctx.stroke(sub.path, with: .color(Color(hex: 0xCFE2FF).opacity(glow * 0.28)),
                       style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            ctx.stroke(sub.path, with: .color(Color.white.opacity(glow * 0.62)),
                       style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round))
        }
    }

    // MARK: 前景（雨雪与卡片交互）

    /// 多云白天前景：云影缓慢扫过（整屏压暗）+ 每张玻璃卡上的斜向反光带漂移
    private static func drawCloudySweep(ctx: GraphicsContext, frames: [CGRect], size: CGSize, t: TimeInterval) {
        let w = size.width
        let h = size.height
        // 1) 云影：四个大椭圆软斑，水平漂移，纵向压扁
        for i in 0..<4 {
            let seed = 8200 + i * 53
            let width = Double(w) * (0.55 + 0.50 * rnd(seed))
            let travel = Double(w) + width * 2.2
            var raw = rnd(seed + 1) * travel + t * (7.0 + 5.0 * rnd(seed + 2))
            raw = raw.truncatingRemainder(dividingBy: travel)
            let cx = CGFloat(raw) - CGFloat(width) * 1.1 - w * 0.1
            let cy = h * CGFloat(0.20 + 0.55 * rnd(seed + 3))
            let rx = CGFloat(width)
            let ry = rx * 0.58
            ctx.drawLayer { layer in
                layer.translateBy(x: cx, y: cy)
                layer.scaleBy(x: 1, y: ry / rx)
                layer.fill(
                    Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: Color(hex: 0x0B2438).opacity(0.14), location: 0),
                            .init(color: Color(hex: 0x0B2438).opacity(0.07), location: 0.55),
                            .init(color: Color(hex: 0x0B2438).opacity(0), location: 1)
                        ]),
                        center: .zero, startRadius: 0, endRadius: rx
                    )
                )
            }
        }
        // 2) 玻璃反光带：斜向亮带在卡面缓慢左右扫
        for (idx, card) in frames.enumerated() where card.width > 60 && card.height > 40 {
            let band = 0.35 + 0.30 * (0.5 + 0.5 * sin(t * 0.22 + Double(idx) * 1.7))
            let gx = card.minX - card.width * 0.2 + CGFloat(band) * card.width * 1.3
            let clip = Path(roundedRect: card, cornerRadius: 22)
            ctx.drawLayer { layer in
                layer.clip(to: clip)
                layer.fill(
                    Path(CGRect(x: gx - 40, y: card.minY, width: 80, height: card.height)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: Color.white.opacity(0), location: 0),
                            .init(color: Color.white.opacity(0.085), location: 0.5),
                            .init(color: Color.white.opacity(0), location: 1)
                        ]),
                        startPoint: CGPoint(x: gx - 40, y: card.minY),
                        endPoint: CGPoint(x: gx + 40, y: card.minY + card.height * 0.5)
                    )
                )
            }
        }
    }

    static func drawOverlay(kind: WeatherKind, isNight: Bool, frames: [CGRect], size: CGSize,
                            t: TimeInterval, snowElapsed: TimeInterval, ctx: GraphicsContext) {
        switch kind {
        case .rain:
            drawRainForeground(ctx: ctx, frames: frames, size: size, t: t, intensity: 0.55)
        case .thunderstorm:
            drawRainForeground(ctx: ctx, frames: frames, size: size, t: t, intensity: 1.0)
            if let pulse = lightningPulse(t) {
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color.white.opacity(pulse.glow * 0.055)))
            }
        case .snow:
            drawSnowForeground(ctx: ctx, frames: frames, size: size, t: t)
            drawSnowCaps(ctx: ctx, frames: frames, elapsed: snowElapsed, isNight: isNight)
        case .cloudy where !isNight:
            drawCloudySweep(ctx: ctx, frames: frames, size: size, t: t)
        default:
            break
        }
    }

    private static func drawRainForeground(ctx: GraphicsContext, frames: [CGRect], size: CGSize,
                                           t: TimeInterval, intensity: Double) {
        let w = size.width
        let h = size.height
        let count = Int(26 * intensity) + 12
        let wind = windAt(t)

        // 近景雨滴：被卡顶截断，不再穿卡
        for i in 0..<count {
            let s1 = rnd(i * 89 + i / 13 + 1)
            let s2 = rnd(i * 47 + 3)
            let s3 = rnd(i * 61 + 5)
            let speed = 0.62 + s2 * 0.45
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let x = CGFloat(s1) * (w + 120) - 60
            let y = CGFloat(phase) * (h + 220) - 110
            let len0 = CGFloat(14 + s2 * 20)
            let slant = CGFloat(wind * (0.8 + s3 * 0.7))
            let tipX = x - slant

            var visible = true
            var drawLen = len0
            for card in frames where tipX >= card.minX && tipX <= card.maxX {
                if y >= card.minY { visible = false; break }
                if y + len0 >= card.minY { drawLen = max(0, card.minY - y) }
            }
            guard visible, drawLen > 1 else { continue }

            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - slant, y: y + drawLen))
            ctx.stroke(
                p,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0.62 + s2 * 0.28),
                                      Color(hex: 0xEAF4FF).opacity(0)]),
                    startPoint: CGPoint(x: x, y: y),
                    endPoint: CGPoint(x: x - slant, y: y + drawLen)
                ),
                lineWidth: CGFloat(1.0 + s2 * 0.7)
            )
        }

        // 卡片联动
        for (index, card) in frames.enumerated() {
            let inset: CGFloat = 16
            var wet = Path()
            wet.move(to: CGPoint(x: card.minX + inset, y: card.minY + 1.2))
            wet.addLine(to: CGPoint(x: card.maxX - inset, y: card.minY + 1.2))
            ctx.stroke(
                wet,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0),
                                      Color(hex: 0xEAF4FF).opacity(0.40),
                                      Color(hex: 0xEAF4FF).opacity(0)]),
                    startPoint: CGPoint(x: card.minX + inset, y: 0),
                    endPoint: CGPoint(x: card.maxX - inset, y: 0)
                ),
                lineWidth: 1.3
            )
            drawCardFrost(ctx: ctx, card: card, t: t, seed: index * 53 + 5)
            drawCardSplashes(ctx: ctx, card: card, t: t, seed: index * 131 + 17)
            drawCardBeads(ctx: ctx, card: card, t: t, seed: index * 173 + 29)
        }
    }

    private static func drawCardSplashes(ctx: GraphicsContext, card: CGRect, t: TimeInterval, seed: Int) {
        guard card.width > 60 else { return }
        let n = max(4, min(8, Int(card.width / 56)))
        for j in 0..<n {
            let s1 = rnd(seed + j * 29)
            let s2 = rnd(seed + j * 53 + 5)
            let period = 0.85 + s2 * 0.9
            let prog = ((t / period) + s1).truncatingRemainder(dividingBy: 1.0)
            guard prog < 0.42 else { continue }
            let p = prog / 0.42
            let x = card.minX + 14 + CGFloat(s1) * (card.width - 28)
            let fade = (1 - p) * (1 - p) * 0.75
            let radius = CGFloat(2.2 + p * 11)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: x - radius, y: card.minY - radius * 0.5,
                                       width: radius * 2, height: radius)),
                with: .color(Color(hex: 0xEAF4FF).opacity(fade)), lineWidth: 1.1
            )
            ctx.stroke(
                Path(ellipseIn: CGRect(x: x - radius * 0.55, y: card.minY - radius * 0.28,
                                       width: radius * 1.1, height: radius * 0.56)),
                with: .color(Color(hex: 0xEAF4FF).opacity(fade * 0.55)), lineWidth: 0.8
            )
            for k in 0..<4 {
                let a = rnd(seed + j * 11 + k) * 6.28
                let dist = p * (4 + rnd(seed + k * 7 + j) * 8)
                let dx = CGFloat(cos(a) * dist)
                let dy = CGFloat(-abs(sin(a)) * dist * 0.9 + p * p * 3)
                let r = CGFloat(0.7 + p * (0.7 + rnd(seed + k * 3 + j) * 0.6))
                ctx.fill(
                    Path(ellipseIn: CGRect(x: x + dx, y: card.minY + dy, width: r, height: r)),
                    with: .color(Color(hex: 0xEAF4FF).opacity(fade * 0.95))
                )
            }
        }
    }

    private static func drawCardBeads(ctx: GraphicsContext, card: CGRect, t: TimeInterval, seed: Int) {
        guard card.width > 60, card.height > 60 else { return }
        let n = max(3, min(6, Int(card.width / 64)))
        for j in 0..<n {
            let s1 = rnd(seed + j * 41 + 2)
            let s2 = rnd(seed + j * 67 + 9)
            let s3 = rnd(seed + j * 17 + 5)
            let period = 7.0 + s2 * 8.0
            let prog = ((t / period) + s1).truncatingRemainder(dividingBy: 1.0)
            let alpha = min(1.0, prog * 8) * min(1.0, max(0.0, (1 - prog) * 5)) * (0.60 + s2 * 0.26)
            guard alpha > 0.02 else { continue }
            // 间歇性停顿 + 轻微左右摆动，避免一排直钉子
            let sticky = prog + 0.022 * sin(prog * 42 + s3 * 6.28)
            let wobble = CGFloat(sin(CGFloat(prog) * 11 + CGFloat(s1) * 6.28) * 1.8)
            let x = card.minX + 12 + CGFloat(s1) * (card.width - 24) + wobble
            let y = card.minY + 8 + CGFloat(sticky) * (card.height - 22)
            let trail = CGFloat(14 + s2 * 22)
            var tp = Path()
            tp.move(to: CGPoint(x: x, y: y - trail))
            tp.addLine(to: CGPoint(x: x, y: y))
            ctx.stroke(
                tp,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0),
                                      Color(hex: 0xEAF4FF).opacity(alpha * 0.62)]),
                    startPoint: CGPoint(x: x, y: y - trail),
                    endPoint: CGPoint(x: x, y: y)
                ),
                lineWidth: 1.4
            )
            let r = CGFloat(1.8 + s2 * 1.4)
            // 下方折射暗边
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r * 1.02, y: y - r * 1.0, width: r * 2.04, height: r * 2.4)),
                with: .color(Color(hex: 0xBFD8EE).opacity(alpha * 0.45))
            )
            // 水珠本体
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r * 0.92, y: y - r * 1.12, width: r * 1.84, height: r * 2.24)),
                with: .color(Color(hex: 0xE4F1FC).opacity(alpha * 0.9))
            )
            // 高光
            let hr = r * 0.36
            ctx.fill(
                Path(ellipseIn: CGRect(x: x - r * 0.28 - hr, y: y - r * 0.42 - hr, width: hr * 2, height: hr * 2)),
                with: .color(Color.white.opacity(alpha * 0.95))
            )
        }
    }

    private static func drawCardFrost(ctx: GraphicsContext, card: CGRect, t: TimeInterval, seed: Int) {
        guard card.height >= 60 else { return }
        for j in 0..<14 {
            let s1 = rnd(seed + j * 23 + 3)
            let s2 = rnd(seed + j * 47 + 11)
            let s3 = rnd(seed + j * 13 + 7)
            let x = card.minX + 8 + CGFloat(s1) * (card.width - 16)
            let y = card.minY + 8 + CGFloat(s2) * (card.height - 16)
            let r = CGFloat(0.5 + s3 * 0.9)
            let tw = 0.25 + 0.25 * abs(sin(t * 0.6 + s1 * 12.56))
            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color(hex: 0xEAF4FF).opacity(tw * 0.55))
            )
        }
    }

    private static func drawSnowForeground(ctx: GraphicsContext, frames: [CGRect], size: CGSize, t: TimeInterval) {
        let w = size.width
        let h = size.height
        let wind = windAt(t) * 0.6
        for i in 0..<32 {
            let s1 = rnd(i * 71 + i / 9 + 21)
            let s2 = rnd(i * 43 + 7)
            let s3 = rnd(i * 19 + 3)
            let speed = 0.18 + s2 * 0.18
            let phase = (t * speed + s1).truncatingRemainder(dividingBy: 1.0)
            let sway = sin(t * 0.65 + s1 * 6.28 + Double(i)) * 15 + wind * 4
            let x = CGFloat(s1) * (w + 30) - 15 + CGFloat(sway)
            let y = CGFloat(phase) * (h + 120) - 60
            let r = CGFloat(1.0 + s3 * 1.9)
            var blocked = false
            for card in frames where x >= card.minX && x <= card.maxX && y >= card.minY {
                blocked = true
                break
            }
            if blocked { continue }
            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color.white.opacity(0.40 + s2 * 0.38))
            )
        }
    }

    private static func drawSnowCaps(ctx: GraphicsContext, frames: [CGRect],
                                     elapsed: TimeInterval, isNight: Bool) {
        let depth = CGFloat(4.5 + min(11.0, max(0, elapsed) / 5.5))
        for (index, card) in frames.enumerated() {
            let w = card.width
            guard w > 60 else { continue }
            let inset: CGFloat = 11
            let left = card.minX + inset
            let right = card.maxX - inset
            let top = card.minY
            let segs = max(6, Int(w / 15))

            var p = Path()
            p.move(to: CGPoint(x: left, y: top + 1.5))
            for j in 0...segs {
                let f = CGFloat(j) / CGFloat(segs)
                let xx = left + (right - left) * f
                let bump = CGFloat(rnd(index * 97 + j * 13 + 3)) * depth * 0.58
                let wave = sin(f * 8 + CGFloat(index)) * 1.5
                let edge = sin(f * .pi)
                let y = top - depth * (0.28 + 0.62 * edge) - bump * edge + wave * 0.4
                p.addLine(to: CGPoint(x: xx, y: y))
            }
            p.addLine(to: CGPoint(x: right, y: top + 1.5))
            p.closeSubpath()

            let topColor = isNight ? Color(hex: 0xF2F7FC) : Color.white
            let botColor = isNight ? Color(hex: 0x9DB3C8) : Color(hex: 0xC7D7E5)
            ctx.fill(
                p,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: topColor.opacity(0.97), location: 0),
                        .init(color: Color.white.opacity(0.80), location: 0.55),
                        .init(color: botColor.opacity(0.58), location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: top - depth - 2),
                    endPoint: CGPoint(x: 0, y: top + 3)
                )
            )
            ctx.stroke(p, with: .color(Color(hex: 0x8FA9BF).opacity(0.35)), lineWidth: 0.8)
            var hl = Path()
            hl.move(to: CGPoint(x: left + 8, y: top - depth * 0.70))
            hl.addLine(to: CGPoint(x: right - 8, y: top - depth * 0.70))
            ctx.stroke(
                hl,
                with: .linearGradient(
                    Gradient(colors: [Color.white.opacity(0), Color.white.opacity(0.75), Color.white.opacity(0)]),
                    startPoint: CGPoint(x: left, y: 0),
                    endPoint: CGPoint(x: right, y: 0)
                ),
                lineWidth: 1.0
            )
            for j in 0..<5 {
                let s1 = rnd(index * 31 + j * 7 + 2)
                let tx = left + 8 + CGFloat(s1) * (right - left - 16)
                let ty = top - depth * CGFloat(0.35 + rnd(index * 17 + j * 5) * 0.4)
                let r = CGFloat(0.6)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: tx, y: ty, width: r, height: r)),
                    with: .color(Color.white.opacity(0.55))
                )
            }
        }
    }
}
