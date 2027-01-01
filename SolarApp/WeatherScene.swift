import SwiftUI

// MARK: - 天气场景（体积云贴图 + 程序化天空/降水/闪电）
//
// 结构：
//  - 背景：四段天空渐变 + 地平线大气光 + 星空/银河/流星/月牙/太阳光束 + 体积云贴图（多层视差）
//          + 三层景深雨/雪 + 漂移雾带 + 顶部/底部压暗 + 雷暴云内闪电
//  - 前景：卡片顶边雨滴截断/双层涟漪/水花、玻璃卡面水珠下滑（含停顿抖动）+ 雾滴、积雪随时间增厚、雷暴点亮卡片
//  - 云图由 weather_sim/gen_clouds_v4.py 程序化烘焙（堆叠球体积积云 + 双尺度高度场法线着色 + 银边），1536×768：
//    CloudDay1/2/3、CloudFar1/2、CloudNight1、CloudStorm1/2、CloudWisp1，按近中远三层视差漂移。
//  - 多云白天另有前景层：云影缓慢扫过整屏 + 玻璃卡反光带漂移。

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

        // 四段天空渐变：天顶 → 高空 → 低空 → 地平线
        let colors = skyColors(kind: kind, isNight: isNight)
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(hex: colors[0]), location: 0.0),
                    .init(color: Color(hex: colors[1]), location: 0.38),
                    .init(color: Color(hex: colors[2]), location: 0.72),
                    .init(color: Color(hex: colors[3]), location: 1.0)
                ]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h)
            )
        )

        // 地平线大气光
        ctx.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(colors: [
                    Color.white.opacity(!isNight && kind == .sunny ? 0.16 : (!isNight && kind == .cloudy ? 0.22 : 0.05)),
                    Color.white.opacity(0)
                ]),
                center: CGPoint(x: w * 0.5, y: h * 0.62),
                startRadius: 10,
                endRadius: w * 0.78
            )
        )

        if isNight {
            drawStars(ctx: ctx, size: size, kind: kind, t: t)
            drawMoon(ctx: ctx, size: size, kind: kind)
        } else if kind == .sunny || kind == .cloudy {
            drawSun(ctx: ctx, size: size, t: t,
                    dim: kind == .cloudy ? 0.62 : 1.0,
                    rays: kind == .cloudy ? 0.55 : 1.0)
        }

        drawClouds(ctx: ctx, size: size, kind: kind, isNight: isNight, t: t)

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

        drawFog(ctx: ctx, size: size, kind: kind, isNight: isNight, t: t)

        // 顶部压暗：亮云飘到标题下也不糊掉白字
        ctx.fill(
            Path(CGRect(x: 0, y: 0, width: w, height: h * 0.16)),
            with: .linearGradient(
                Gradient(colors: [isNight ? Color.black.opacity(0.26) : Color(hex: 0x061426).opacity((kind == .cloudy || kind == .snow) ? 0.26 : 0.18),
                                  Color.black.opacity(0)]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h * 0.16)
            )
        )

        // 底部压暗：保证下方玻璃卡上的文字可读
        let bottom = isNight ? Color(hex: 0x01060E) : Color(hex: 0x02101F)
        let dayClear = !isNight && (kind == .cloudy || kind == .sunny)
        ctx.fill(
            Path(CGRect(x: 0, y: h * 0.38, width: w, height: h * 0.62)),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: bottom.opacity(0), location: 0.0),
                    .init(color: bottom.opacity(dayClear ? 0.22 : 0.38), location: 0.55),
                    .init(color: bottom.opacity(dayClear ? 0.62 : 0.84), location: 1.0)
                ]),
                startPoint: CGPoint(x: 0, y: h * 0.38),
                endPoint: CGPoint(x: 0, y: h)
            )
        )

        if kind == .thunderstorm {
            drawLightning(ctx: ctx, size: size, isNight: isNight, t: t)
        }
    }

    private static func skyColors(kind: WeatherKind, isNight: Bool) -> [UInt32] {
        if !isNight {
            switch kind {
            case .sunny:        return [0x0F5BC0, 0x2F86DD, 0x7FC2F2, 0xD8EFFB]
            case .cloudy:       return [0x1E66B4, 0x4A93D6, 0x97C6EA, 0xE6F2FA]
            case .rain:         return [0x0D1824, 0x1E3042, 0x374C5E, 0x566B7C]
            case .snow:         return [0x546B85, 0x7C93AA, 0xADBECD, 0xDDE6ED]
            case .thunderstorm: return [0x040A12, 0x0D1824, 0x1F2E3D, 0x3C4B5C]
            }
        }
        switch kind {
        case .sunny:        return [0x020611, 0x061228, 0x0E2442, 0x1A3858]
        case .cloudy:       return [0x050B18, 0x0C1A2E, 0x162A44, 0x24395A]
        case .rain:         return [0x04080F, 0x0C1621, 0x182635, 0x28394A]
        case .snow:         return [0x0C1522, 0x1D2C3C, 0x324354, 0x46586A]
        case .thunderstorm: return [0x02050A, 0x080F18, 0x131E2A, 0x22303F]
        }
    }

    // MARK: 星空 / 日月

    private static func drawStars(ctx: GraphicsContext, size: CGSize, kind: WeatherKind, t: TimeInterval) {
        let count: Int
        let dim: Double
        switch kind {
        case .sunny:        count = 96; dim = 1.0
        case .cloudy:       count = 26; dim = 0.5
        case .snow:         count = 14; dim = 0.32
        case .rain:         count = 9;  dim = 0.20
        case .thunderstorm: count = 6;  dim = 0.16
        }
        for i in 0..<count {
            let s1 = rnd(i * 37 + 5)
            let s2 = rnd(i * 61 + 11)
            let s3 = rnd(i * 23 + 7)
            let x = CGFloat(s1) * size.width
            let y = CGFloat(pow(s2, 1.25)) * size.height * 0.7
            let tw = 0.28 + 0.72 * abs(sin(t * (0.4 + s3 * 0.9) + s1 * 12.56))
            let r = CGFloat(0.55 + s3 * s3 * 1.7)
            ctx.fill(
                Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                with: .color(Color(hex: 0xEAF2FF).opacity(tw * (0.45 + s3 * 0.5) * dim))
            )
            if s3 > 0.88 {
                var cross = Path()
                cross.move(to: CGPoint(x: x - r * 2.6, y: y))
                cross.addLine(to: CGPoint(x: x + r * 2.6, y: y))
                cross.move(to: CGPoint(x: x, y: y - r * 2.6))
                cross.addLine(to: CGPoint(x: x, y: y + r * 2.6))
                ctx.stroke(cross, with: .color(Color(hex: 0xEAF2FF).opacity(tw * 0.3 * dim)), lineWidth: 0.6)
            }
        }
        // 银河带
        if dim > 0.45 {
            for i in 0..<90 {
                let s1 = rnd(i * 53 + 900)
                let s2 = rnd(i * 29 + 1300)
                let bx = CGFloat(s1) * size.width
                let by = CGFloat(0.05 + s1 * 0.42) * size.height + CGFloat((s2 - 0.5) * 60)
                let r = CGFloat(0.35 + s2 * 0.7)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: bx, y: by, width: r, height: r)),
                    with: .color(Color(hex: 0xD8E6FF).opacity((0.08 + s2 * 0.14) * dim))
                )
            }
        }
        // 流星
        let ph = (t / 9.0).truncatingRemainder(dividingBy: 1.0)
        if ph < 0.085 && dim > 0.4 {
            let p = ph / 0.085
            let sx = size.width * CGFloat(0.10 + 0.55 * p)
            let sy = size.height * CGFloat(0.05 + 0.15 * p)
            var m = Path()
            m.move(to: CGPoint(x: sx, y: sy))
            m.addLine(to: CGPoint(x: sx + 72, y: sy + 46))
            ctx.stroke(
                m,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color.white.opacity(0.9), location: 0),
                        .init(color: Color(hex: 0xCFE2FF).opacity(0.5), location: 0.25),
                        .init(color: Color(hex: 0xCFE2FF).opacity(0), location: 1)
                    ]),
                    startPoint: CGPoint(x: sx, y: sy),
                    endPoint: CGPoint(x: sx + 72, y: sy + 46)
                ),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
            )
        }
    }

    private static func drawSun(ctx: GraphicsContext, size: CGSize, t: TimeInterval, dim: Double, rays: Double) {
        let c = CGPoint(x: size.width * 0.78, y: size.height * 0.15)
        let halo = min(size.width, size.height) * 0.52
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - halo, y: c.y - halo, width: halo * 2, height: halo * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0xFFFBE8).opacity(0.62 * dim), location: 0),
                    .init(color: Color(hex: 0xFFF1BF).opacity(0.34 * dim), location: 0.18),
                    .init(color: Color(hex: 0xFFE6A0).opacity(0.10 * dim), location: 0.55),
                    .init(color: Color(hex: 0xFFE6A0).opacity(0), location: 1)
                ]),
                center: c, startRadius: 0, endRadius: halo
            )
        )

        // 太阳光束：缓慢旋转的扇形
        if rays > 0.01 {
            var fan = Path()
            for i in 0..<7 {
                let ang = Double(i) * .pi * 2 / 7 + 0.25 + t * 0.012
                let half = 0.055 + 0.03 * sin(t * 0.35 + Double(i) * 1.7)
                let len = size.width * 0.95
                fan.move(to: c)
                fan.addLine(to: CGPoint(x: c.x + CGFloat(cos(ang - half)) * len,
                                        y: c.y + CGFloat(sin(ang - half)) * len))
                fan.addLine(to: CGPoint(x: c.x + CGFloat(cos(ang + half)) * len,
                                        y: c.y + CGFloat(sin(ang + half)) * len))
                fan.closeSubpath()
            }
            ctx.fill(
                fan,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(hex: 0xFFF7DC).opacity(0.16 * rays), location: 0),
                        .init(color: Color(hex: 0xFFF7DC).opacity(0.05 * rays), location: 0.5),
                        .init(color: Color(hex: 0xFFF7DC).opacity(0), location: 1)
                    ]),
                    center: c, startRadius: 24, endRadius: size.width * 0.82
                )
            )
        }

        // 多云（dim 低）只留光晕，不露硬边白盘
        guard dim > 0.7 else { return }
        let r = CGFloat(20.5 * (1 + 0.03 * sin(t * 0.8)))
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color.white.opacity(0.98), location: 0),
                    .init(color: Color(hex: 0xFFF8E2).opacity(0.96), location: 0.7),
                    .init(color: Color(hex: 0xFFEBC0).opacity(0.9), location: 1)
                ]),
                center: CGPoint(x: c.x - r * 0.25, y: c.y - r * 0.25),
                startRadius: 0, endRadius: r * 1.15
            )
        )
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

    private static func drawSprite(_ ctx: GraphicsContext, _ name: String,
                                   cx: CGFloat, cy: CGFloat, width: CGFloat, alpha: Double) {
        guard width > 1, alpha > 0.01 else { return }
        let img = ctx.resolve(Image(name))
        let ratio: CGFloat = name.contains("Wisp") ? 0.25 : 0.5
        let height = width * ratio
        var layer = ctx
        layer.opacity = alpha
        layer.draw(img, in: CGRect(x: cx - width * 0.5, y: cy - height * 0.5,
                                   width: width, height: height))
    }

    /// 一层云：近/中/远不同速度、宽度带、透明度，名称数组循环取
    private static func cloudLayer(ctx: GraphicsContext, size: CGSize, names: [String],
                                   count: Int, wMin: Double, wMax: Double,
                                   yMin: Double, yMax: Double, speed: Double,
                                   alpha: Double, seedBase: Int, t: TimeInterval) {
        let w = size.width
        let h = size.height
        for i in 0..<count {
            let seed = seedBase + i * 97
            let pick = Int(rnd(seed + 7) * Double(names.count)) % names.count
            let name = names[pick]
            let width = w * CGFloat(wMin + rnd(seed) * (wMax - wMin))
            let travel = w + width * 1.18
            let spd = speed * (0.78 + 0.44 * rnd(seed + 2))
            let raw = (rnd(seed + 3) * Double(travel) + t * spd)
                .truncatingRemainder(dividingBy: Double(travel))
            let cx = CGFloat(raw) - width * 0.59
            let cy = h * CGFloat(yMin + rnd(seed + 4) * (yMax - yMin))
            let a = alpha * (0.88 + 0.12 * rnd(seed + 5))
            drawSprite(ctx, name, cx: cx, cy: cy, width: width, alpha: a)
        }
    }

    private static func drawClouds(ctx: GraphicsContext, size: CGSize, kind: WeatherKind,
                                   isNight: Bool, t: TimeInterval) {
        let w = size.width
        let h = size.height

        // 高空卷云：晴/多云/雪
        if kind == .sunny || kind == .cloudy || kind == .snow {
            let wispA: Double = isNight ? 0.22 : (kind == .sunny ? 0.46 : 0.34)
            for i in 0..<4 {
                let seed = 300 + i * 37
                let width = w * CGFloat(0.85 + 0.45 * rnd(seed))
                let travel = w + width * 1.15
                let raw = (rnd(seed + 1) * Double(travel) + t * (2.0 + rnd(seed + 2) * 2.6))
                    .truncatingRemainder(dividingBy: Double(travel))
                let cx = CGFloat(raw) - width * 0.55
                let cy = h * CGFloat(0.035 + 0.11 * rnd(seed + 3))
                let a = wispA * (0.75 + 0.35 * rnd(seed + 4))
                drawSprite(ctx, "CloudWisp1", cx: cx, cy: cy, width: width, alpha: a)
            }
        }

        switch kind {
        case .sunny:
            if isNight {
                cloudLayer(ctx: ctx, size: size, names: ["CloudNight1"], count: 3,
                           wMin: 0.52, wMax: 0.86, yMin: 0.14, yMax: 0.32,
                           speed: 3.0, alpha: 0.5, seedBase: 1700, t: t)
            } else {
                cloudLayer(ctx: ctx, size: size, names: ["CloudDay1", "CloudDay2"], count: 4,
                           wMin: 0.50, wMax: 0.86, yMin: 0.13, yMax: 0.30,
                           speed: 3.4, alpha: 0.96, seedBase: 1700, t: t)
            }
        case .cloudy:
            if isNight {
                cloudLayer(ctx: ctx, size: size, names: ["CloudFar1"], count: 5,
                           wMin: 0.36, wMax: 0.60, yMin: 0.30, yMax: 0.36,
                           speed: 1.8, alpha: 0.42, seedBase: 4100, t: t)
                cloudLayer(ctx: ctx, size: size, names: ["CloudNight1"], count: 6,
                           wMin: 0.66, wMax: 1.05, yMin: 0.12, yMax: 0.30,
                           speed: 3.8, alpha: 0.72, seedBase: 1700, t: t)
                cloudLayer(ctx: ctx, size: size, names: ["CloudNight1"], count: 2,
                           wMin: 1.15, wMax: 1.50, yMin: -0.02, yMax: 0.08,
                           speed: 6.4, alpha: 0.80, seedBase: 2300, t: t)
            } else {
                // 远景云堤：贴地平线、小而慢，带大气透视
                cloudLayer(ctx: ctx, size: size, names: ["CloudFar1", "CloudFar2"], count: 7,
                           wMin: 0.34, wMax: 0.58, yMin: 0.285, yMax: 0.355,
                           speed: 1.7, alpha: 0.78, seedBase: 4100, t: t)
                // 中景积云：主角
                cloudLayer(ctx: ctx, size: size, names: ["CloudDay1", "CloudDay2", "CloudDay3"], count: 6,
                           wMin: 0.62, wMax: 0.98, yMin: 0.125, yMax: 0.31,
                           speed: 3.6, alpha: 0.97, seedBase: 1700, t: t)
                // 近景大云：偶尔压过头顶，速度快制造纵深
                cloudLayer(ctx: ctx, size: size, names: ["CloudDay3", "CloudDay1"], count: 2,
                           wMin: 1.18, wMax: 1.55, yMin: -0.02, yMax: 0.08,
                           speed: 6.8, alpha: 0.985, seedBase: 2300, t: t)
            }
        case .snow:
            if isNight {
                cloudLayer(ctx: ctx, size: size, names: ["CloudNight1"], count: 6,
                           wMin: 0.70, wMax: 1.15, yMin: 0.10, yMax: 0.32,
                           speed: 3.6, alpha: 0.74, seedBase: 1700, t: t)
            } else {
                cloudLayer(ctx: ctx, size: size, names: ["CloudFar1", "CloudFar2"], count: 4,
                           wMin: 0.40, wMax: 0.66, yMin: 0.28, yMax: 0.35,
                           speed: 1.6, alpha: 0.55, seedBase: 4100, t: t)
                cloudLayer(ctx: ctx, size: size, names: ["CloudDay1", "CloudDay2", "CloudDay3"], count: 6,
                           wMin: 0.68, wMax: 1.10, yMin: 0.10, yMax: 0.30,
                           speed: 3.4, alpha: 0.92, seedBase: 1700, t: t)
            }
        case .rain:
            cloudLayer(ctx: ctx, size: size, names: ["CloudStorm1", "CloudStorm2"], count: 8,
                       wMin: 0.92, wMax: 1.45, yMin: 0.02, yMax: 0.26,
                       speed: 6.5, alpha: isNight ? 0.86 : 0.94, seedBase: 1700, t: t)
        case .thunderstorm:
            cloudLayer(ctx: ctx, size: size, names: ["CloudStorm1", "CloudStorm2"], count: 10,
                       wMin: 1.05, wMax: 1.60, yMin: -0.02, yMax: 0.24,
                       speed: 8.0, alpha: isNight ? 0.90 : 0.96, seedBase: 1700, t: t)
        }

        // 雨/雷暴低空快速碎云（纵深）
        if kind == .rain || kind == .thunderstorm {
            let scud = kind == .thunderstorm ? 6 : 4
            for i in 0..<scud {
                let seed = 7100 + i * 47
                let width = w * CGFloat(0.30 + rnd(seed) * 0.26)
                let travel = w + width * 1.2
                let raw = (rnd(seed + 2) * Double(travel) + t * (15 + rnd(seed + 3) * 11))
                    .truncatingRemainder(dividingBy: Double(travel))
                let cx = CGFloat(raw) - width * 0.6
                let cy = h * CGFloat(0.20 + rnd(seed + 4) * 0.16)
                drawSprite(ctx, i % 2 == 0 ? "CloudStorm1" : "CloudStorm2",
                           cx: cx, cy: cy, width: width, alpha: isNight ? 0.55 : 0.68)
            }
        }
    }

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

    private static func drawFog(ctx: GraphicsContext, size: CGSize, kind: WeatherKind,
                                isNight: Bool, t: TimeInterval) {
        guard kind == .rain || kind == .snow || kind == .thunderstorm else { return }
        let w = size.width
        let h = size.height
        let col = Color(hex: isNight ? 0x8FA6BD : 0xDCE8F2)
        let baseA: Double = kind == .snow ? 0.10 : 0.07
        for i in 0..<3 {
            let s1 = rnd(i * 37 + 61)
            let s2 = rnd(i * 59 + 17)
            let travel = Double(w) + 300
            let raw = (s1 * travel + t * (3 + s2 * 4)).truncatingRemainder(dividingBy: travel)
            let cx = CGFloat(raw) - 150
            let cy = h * CGFloat(0.34 + Double(i) * 0.065 + s2 * 0.03)
            let rx = w * CGFloat(0.5 + s2 * 0.35)
            let ry = h * CGFloat(0.045 + s1 * 0.03)
            ctx.drawLayer { layer in
                layer.translateBy(x: cx, y: cy)
                layer.scaleBy(x: 1, y: ry / rx)
                layer.fill(
                    Path(ellipseIn: CGRect(x: -rx, y: -rx, width: rx * 2, height: rx * 2)),
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: col.opacity(baseA), location: 0),
                            .init(color: col.opacity(baseA * 0.5), location: 0.6),
                            .init(color: col.opacity(0), location: 1)
                        ]),
                        center: .zero, startRadius: 0, endRadius: rx
                    )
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
