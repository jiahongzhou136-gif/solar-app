import SwiftUI
import UIKit

// MARK: - 设计系统
//
// 圆角同心层级：屏幕 62pt − 边距 14pt = 容器 48pt，卡片 28pt，控件 16pt。

enum Design {
    static var screenRadius: CGFloat {
        if let r = UIScreen.main.value(forKey: "_displayCornerRadius") as? CGFloat, r > 0 {
            return r
        }
        return 62
    }
    static let screenPadding: CGFloat = 14
    static var containerRadius: CGFloat { max(20, screenRadius - screenPadding) }
    static let cardRadius: CGFloat = 28
    static let chipRadius: CGFloat = 16

    static let gap: CGFloat = 12
    static let padH: CGFloat = 14

    static let titleFont = Font.system(size: 17, weight: .semibold)
    static let cardValue = Font.system(size: 22, weight: .bold, design: .rounded)
    static let label = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 10.5, weight: .medium)

    static let springy = Animation.spring(response: 0.45, dampingFraction: 0.84)
    static let snappy = Animation.snappy(duration: 0.34)
    static let press = Animation.spring(response: 0.28, dampingFraction: 0.72)
}

enum Palette {
    static let bg = Color(hex: 0x0B1118)
    static let card = Color(hex: 0x16212D)
    static let glass = Color(hex: 0x0C2A43)
    static let accent = Color(hex: 0xF5A623)
    static let cyan = Color(hex: 0x41F4FF)
    static let text = Color(hex: 0xF6FBFF)
    static let dim = Color(hex: 0x9FB6C9)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - 格式化

enum Fmt {
    private static let intFmt: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    private static let clockFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static func watt(_ v: Double?) -> String {
        guard let v else { return "--" }
        let n = Int(v.rounded())
        return (intFmt.string(from: NSNumber(value: n)) ?? "\(n)") + " W"
    }

    static func kwh(_ v: Double?, digits: Int = 1) -> String {
        guard let v else { return "--" }
        return String(format: "%.\(digits)f kWh", v)
    }

    static func percent(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.0f%%", v)
    }

    static func clock(_ d: Date) -> String { clockFmt.string(from: d) }
}

// MARK: - 主视图

struct ContentView: View {
    @AppStorage("haURL") private var haURL: String = ""
    @AppStorage("haToken") private var haToken: String = ""

    @State private var data: SolarData = .empty
    @State private var errorText: String?
    @State private var isLoading = false
    @State private var showSettings = false
    @State private var appeared = false

    private var configured: Bool {
        !haURL.trimmingCharacters(in: .whitespaces).isEmpty &&
        !haToken.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ZStack {
            WeatherBackdrop(kind: data.weather)
                .ignoresSafeArea()

            GeometryReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: Design.gap) {
                        header
                            .padding(.top, 4)

                        LuminaHero(data: data)
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 12)

                        ForecastBar(data: data)

                        metricsGrid

                        energyRow

                        panelButton

                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Design.padH)
                    .padding(.bottom, max(12, proxy.safeAreaInsets.bottom))
                    .frame(minHeight: proxy.size.height, alignment: .top)
                }
                .refreshable { await refresh() }
            }

            if !configured {
                configHint
            }
        }
        .preferredColorScheme(.dark)
        .animation(Design.snappy, value: data)
        .task {
            withAnimation(Design.springy) { appeared = true }
            await refresh()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(haURL: $haURL, haToken: $haToken) {
                Task { await refresh() }
            }
            .presentationCornerRadius(Design.containerRadius)
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("光伏监控")
                    .font(Design.titleFont)
                    .foregroundStyle(Palette.text)
                Text(statusLine)
                    .font(Design.caption)
                    .foregroundStyle(errorText == nil ? Palette.dim : Color(hex: 0xFF9B9B))
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 8)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
            }
            .buttonStyle(PressableStyle())
        }
    }

    private var statusLine: String {
        if let e = errorText { return e }
        if isLoading { return "正在读取…" }
        if data.isEmptyReading { return "暂无数据，下拉刷新" }
        return "更新于 \(Fmt.clock(data.updatedAt))"
    }

    // MARK: 四个指标

    private var metricsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: Design.gap),
                      GridItem(.flexible(), spacing: Design.gap)],
            spacing: Design.gap
        ) {
            MetricCard(
                icon: "sun.max.fill",
                tint: Color(hex: 0xFFD166),
                title: "今日发电",
                value: Fmt.kwh(data.daily),
                progress: data.forecastProgress,
                footnote: forecastFootnote
            )
            MetricCard(
                icon: "chart.line.uptrend.xyaxis",
                tint: Color(hex: 0x7FD8FF),
                title: "今日预测",
                value: Fmt.kwh(data.forecastToday),
                progress: nil,
                footnote: data.forecastRemaining.map { "剩余 \(Fmt.kwh($0))" }
            )
            MetricCard(
                icon: "battery.75percent",
                tint: Color(hex: 0x6FE7C7),
                title: "电池 SOC",
                value: Fmt.percent(data.soc),
                progress: data.soc.map { min(max($0 / 100, 0), 1) },
                footnote: batteryFootnote
            )
            MetricCard(
                icon: "house.fill",
                tint: Color(hex: 0xFFB86B),
                title: "当前负载",
                value: Fmt.watt(data.load),
                progress: nil,
                footnote: data.grid.map { "市电 \(Fmt.watt($0))" }
            )
        }
    }

    private var forecastFootnote: String? {
        guard let p = data.forecastProgress else { return nil }
        return "预测完成 \(Int((p * 100).rounded()))%"
    }

    private var batteryFootnote: String? {
        guard let p = data.batteryPower else { return nil }
        if p > 20 { return "充电 \(Fmt.watt(p))" }
        if p < -20 { return "放电 \(Fmt.watt(-p))" }
        return "待机"
    }

    // MARK: 累计发电

    private var energyRow: some View {
        HStack {
            Label("累计发电", systemImage: "bolt.fill")
                .font(Design.label)
                .foregroundStyle(Palette.dim)
            Spacer()
            Text(Fmt.kwh(data.total, digits: 0))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.text)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(glassCard)
    }

    // MARK: 打开完整面板

    private var panelButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            if let url = panelURL { UIApplication.shared.open(url) }
        } label: {
            HStack {
                Image(systemName: "rectangle.grid.2x2.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("打开完整面板")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(Palette.accent)
            .padding(.horizontal, 16)
            .frame(height: 52)
            .background(
                Palette.accent.opacity(0.13),
                in: RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                    .stroke(Palette.accent.opacity(0.38), lineWidth: 0.8)
            )
        }
        .buttonStyle(PressableStyle())
    }

    private var glassCard: some View {
        RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
            .fill(Palette.glass.opacity(0.42))
            .overlay(
                RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
            )
    }

    private var panelURL: URL? {
        let base = HAClient.normalize(haURL)
        guard !base.isEmpty else { return nil }
        return URL(string: base + "/solar-board/solar")
    }

    // MARK: 未配置提示

    private var configHint: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Palette.accent)
            Text("还没有配置 HA 地址和令牌")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.text)
            Text("点右上角齿轮填入地址与长期访问令牌")
                .font(Design.caption)
                .foregroundStyle(Palette.dim)
            Button("去配置") { showSettings = true }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(Palette.accent, in: Capsule())
        }
        .padding(26)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
        )
        .padding(.horizontal, 34)
    }

    // MARK: 取数

    @MainActor
    private func refresh() async {
        guard configured else {
            errorText = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let client = HAClient(baseURL: haURL, token: haToken)
            let fresh = try await client.fetchSolar()
            withAnimation(Design.snappy) {
                data = fresh
                errorText = nil
            }
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

// MARK: - 动态天气背景

struct WeatherBackdrop: View {
    let kind: WeatherKind

    @State private var drift: CGFloat = -1
    @State private var zoom: CGFloat = 1.04
    @State private var sunPulse: CGFloat = 0.9
    @State private var moonPulse: CGFloat = 0.86

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.bg

                Image(kind.imageName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(zoom)
                    .offset(x: drift * 10, y: drift * 5)
                    .clipped()

                if kind == .sunny {
                    sunOrb(in: geo.size)
                }
                if kind == .night {
                    starField(in: geo.size)
                    moonOrb(in: geo.size)
                }
                if kind == .rain {
                    RainLayer()
                        .allowsHitTesting(false)
                }

                Clouds(size: geo.size, kind: kind)

                LinearGradient(
                    colors: [
                        Color(hex: 0x03182D).opacity(0.08),
                        Color(hex: 0x03182D).opacity(0.30),
                        Color(hex: 0x02101F).opacity(0.82),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 13).repeatForever(autoreverses: true)) {
                drift = 1
                zoom = 1.115
            }
            withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) {
                sunPulse = 1.08
            }
            withAnimation(.easeInOut(duration: 5.5).repeatForever(autoreverses: true)) {
                moonPulse = 1.0
            }
        }
    }

    private func sunOrb(in size: CGSize) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color(hex: 0xFFF8CE).opacity(0.95),
                        Color(hex: 0xFFE47B).opacity(0.55),
                        Color(hex: 0xFFD248).opacity(0.18),
                        .clear,
                    ],
                    center: .center,
                    startRadius: 4,
                    endRadius: 90
                )
            )
            .frame(width: 180, height: 180)
            .scaleEffect(sunPulse)
            .position(x: size.width * 0.83, y: size.height * 0.10)
            .blendMode(.screen)
            .allowsHitTesting(false)
    }

    private func moonOrb(in size: CGSize) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [.white, Color(hex: 0xE6F2FF), Color(hex: 0x9AC4EA).opacity(0.5), .clear],
                    center: UnitPoint(x: 0.38, y: 0.34),
                    startRadius: 2,
                    endRadius: 60
                )
            )
            .frame(width: 110, height: 110)
            .scaleEffect(moonPulse)
            .position(x: size.width * 0.80, y: size.height * 0.09)
            .blendMode(.screen)
            .allowsHitTesting(false)
    }

    private func starField(in size: CGSize) -> some View {
        Canvas { ctx, canvas in
            for i in 0..<44 {
                let seedX = Double((i * 37) % 100) / 100
                let seedY = Double((i * 61) % 58) / 100
                let r = 0.7 + Double(i % 3) * 0.5
                let rect = CGRect(
                    x: seedX * canvas.width,
                    y: seedY * canvas.height,
                    width: r,
                    height: r
                )
                ctx.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.55)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 三层漂移云
private struct Clouds: View {
    let size: CGSize
    let kind: WeatherKind

    private var baseOpacity: Double {
        switch kind {
        case .sunny:  return 0.26
        case .cloudy: return 0.72
        case .rain:   return 0.42
        case .night:  return 0.34
        }
    }

    var body: some View {
        ZStack {
            DriftBlob(y: 0.06, widthRatio: 0.86, duration: 22, delay: 0, shift: 0.42, opacity: baseOpacity, dark: kind == .rain)
            DriftBlob(y: 0.26, widthRatio: 0.70, duration: 28, delay: -6, shift: -0.38, opacity: baseOpacity, dark: kind == .rain)
            DriftBlob(y: 0.52, widthRatio: 0.92, duration: 34, delay: -12, shift: 0.46, opacity: baseOpacity, dark: kind == .rain)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

private struct DriftBlob: View {
    let y: CGFloat
    let widthRatio: CGFloat
    let duration: Double
    let delay: Double
    let shift: CGFloat
    let opacity: Double
    let dark: Bool

    @State private var x: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: dark
                            ? [Color(hex: 0x738A9B).opacity(0.72), Color(hex: 0x274057).opacity(0.35), .clear]
                            : [Color(hex: 0xFAFDFF).opacity(0.82), Color(hex: 0xCAE1EB).opacity(0.34), .clear],
                        center: .center,
                        startRadius: 8,
                        endRadius: geo.size.width * widthRatio * 0.5
                    )
                )
                .frame(width: geo.size.width * widthRatio, height: geo.size.height * 0.22)
                .blur(radius: 26)
                .opacity(opacity)
                .offset(x: geo.size.width * (x - 0.42), y: geo.size.height * y)
                .onAppear {
                    withAnimation(
                        .easeInOut(duration: duration)
                        .repeatForever(autoreverses: true)
                        .delay(delay)
                    ) {
                        x = shift + 0.42
                    }
                }
        }
    }
}

/// 雨滴（30fps 时间驱动，避免大量独立动画）
private struct RainLayer: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                for i in 0..<64 {
                    let seed = Double((i * 29) % 100) / 100.0
                    let speed = 0.75 + Double(i % 5) * 0.16
                    let phase = (t * speed + seed * 3.7).truncatingRemainder(dividingBy: 1.0)
                    let x = seed * (size.width + 60) - 30
                    let y = phase * (size.height + 120) - 60
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x - 5, y: y + 20))
                    ctx.stroke(
                        p,
                        with: .color(Color(hex: 0xE3F4FF).opacity(0.42)),
                        lineWidth: 0.9
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 全景卡（能流 + 浮标）

struct LuminaHero: View {
    let data: SolarData
    @State private var dashPhase: CGFloat = 0
    @State private var glowIn: CGFloat = 0

    private let boxW: CGFloat = 1617
    private let boxH: CGFloat = 971

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            ZStack {
                RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Palette.glass.opacity(0.50), Color(hex: 0x03182D).opacity(0.32)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                Image("LuminaEntities")
                    .resizable()
                    .scaledToFill()
                    .frame(width: w, height: h)
                    .clipped()
                    .opacity(0.96)

                flows(w: w, h: h)

                buoyPV
                    .position(x: w * 0.115, y: h * 0.315)

                buoyLoad
                    .position(x: w * 0.518, y: h * 0.215)

                buoyBattery
                    .position(x: w * 0.268, y: h * 0.790)

                buoyGrid
                    .position(x: w * 0.900, y: h * 0.330)
            }
            .frame(width: w, height: h)
        }
        .aspectRatio(boxW / boxH, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .stroke(Color.white.opacity(0.26), lineWidth: 0.8)
        )
        .shadow(color: Color(hex: 0x000F24).opacity(0.32), radius: 18, y: 10)
        .onAppear {
            withAnimation(.linear(duration: 3.4).repeatForever(autoreverses: false)) {
                dashPhase = 220
            }
            withAnimation(.easeOut(duration: 0.8)) { glowIn = 1 }
        }
    }

    // MARK: 能流线

    private func flows(w: CGFloat, h: CGFloat) -> some View {
        ZStack {
            glow(.pv, active: activePV, w: w, h: h)
            glow(.load, active: activeLoad, w: w, h: h)
            glow(.battery, active: activeBattery, w: w, h: h)
            glow(.grid, active: activeGrid, w: w, h: h)

            pulse(.pv, active: activePV, w: w, h: h)
            pulse(.load, active: activeLoad, w: w, h: h)
            pulse(.battery, active: activeBattery, w: w, h: h)
            pulse(.grid, active: activeGrid, w: w, h: h)

            Circle()
                .fill(Palette.cyan.opacity(0.9))
                .frame(width: max(4, w * 0.012), height: max(4, w * 0.012))
                .blur(radius: 1.5)
                .position(x: w * (1010 / boxW), y: h * (640 / boxH))
        }
        .allowsHitTesting(false)
        .opacity(glowIn)
    }

    private func glow(_ route: FlowShape, active: Bool, w: CGFloat, h: CGFloat) -> some View {
        route.path(in: CGSize(width: w, height: h))
            .stroke(Palette.cyan.opacity(active ? 0.32 : 0.10), lineWidth: max(5, w * 0.018))
            .blur(radius: 4)
    }

    private func pulse(_ route: FlowShape, active: Bool, w: CGFloat, h: CGFloat) -> some View {
        route.path(in: CGSize(width: w, height: h))
            .stroke(
                LinearGradient(
                    colors: [Color(hex: 0x78F8FF), Color(hex: 0xD9FFFF), Color(hex: 0x44E5FF)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                style: StrokeStyle(
                    lineWidth: max(1.6, w * 0.007),
                    lineCap: .round,
                    dash: [max(20, w * 0.18), max(26, w * 0.20)],
                    dashPhase: dashPhase
                )
            )
            .opacity(active ? 0.95 : 0.30)
            .animation(.easeInOut(duration: 0.4), value: active)
    }

    private var activePV: Bool { (data.pv1 ?? 0) > 20 }
    private var activeLoad: Bool { (data.load ?? 0) > 20 }
    private var activeBattery: Bool { abs(data.batteryPower ?? 0) > 20 }
    private var activeGrid: Bool { abs(data.grid ?? 0) > 20 }

    // MARK: 浮标

    private var buoyText: CGFloat { 10.5 }

    private func buoy<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                LinearGradient(
                    colors: [Color(hex: 0x021424).opacity(0.88), Color(hex: 0x083448).opacity(0.72)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(hex: 0xE0FCFF).opacity(0.48), lineWidth: 0.6)
            )
            .shadow(color: Color(hex: 0x19EEFF).opacity(0.45), radius: 5)
            .foregroundStyle(Palette.cyan)
            .fixedSize()
    }

    private var buoyPV: some View {
        buoy {
            VStack(alignment: .leading, spacing: 1) {
                Text("S1: \(Fmt.watt(data.pv1))")
                    .font(.system(size: buoyText, weight: .heavy))
                Text("S2: \(data.pv2 == nil ? "未接入" : Fmt.watt(data.pv2))")
                    .font(.system(size: buoyText - 1, weight: .semibold))
            }
            .italic()
        }
    }

    private var buoyLoad: some View {
        buoy {
            VStack(spacing: 0) {
                Text(Fmt.watt(data.load))
                    .font(.system(size: buoyText + 1, weight: .heavy))
                Text("住宅负载")
                    .font(.system(size: buoyText - 1.5, weight: .semibold))
                    .opacity(0.85)
            }
        }
    }

    private var buoyBattery: some View {
        buoy {
            VStack(spacing: 0) {
                Text(Fmt.percent(data.soc))
                    .font(.system(size: buoyText + 1, weight: .heavy))
                Text(Fmt.watt(abs(data.batteryPower ?? 0)))
                    .font(.system(size: buoyText - 1, weight: .semibold))
            }
        }
    }

    private var buoyGrid: some View {
        buoy {
            VStack(alignment: .trailing, spacing: 0) {
                Text("市电")
                    .font(.system(size: buoyText - 2, weight: .semibold))
                    .opacity(0.85)
                Text(Fmt.watt(data.grid))
                    .font(.system(size: buoyText, weight: .heavy))
                Text(gridStateText)
                    .font(.system(size: buoyText - 2, weight: .semibold))
                    .opacity(0.85)
            }
        }
    }

    private var gridStateText: String {
        guard let g = data.grid else { return "--" }
        if abs(g) < 50 { return "正常" }
        return g > 0 ? "取电" : "馈电"
    }
}

// MARK: - 能流路径（与 HA 面板 SVG 同源，viewBox 1617×971）

enum FlowShape {
    case pv, load, battery, grid

    func path(in size: CGSize) -> Path {
        let sx = size.width / 1617
        let sy = size.height / 971
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * sx, y: y * sy)
        }

        var path = Path()
        switch self {
        case .pv:
            path.move(to: p(470, 580))
            path.addCurve(to: p(995, 640), control1: p(625, 575), control2: p(770, 645))
        case .load:
            path.move(to: p(1010, 627))
            path.addCurve(to: p(910, 365), control1: p(978, 548), control2: p(935, 455))
        case .battery:
            path.move(to: p(995, 655))
            path.addCurve(to: p(735, 765), control1: p(905, 690), control2: p(820, 730))
        case .grid:
            path.move(to: p(1390, 510))
            path.addCurve(to: p(1025, 640), control1: p(1280, 540), control2: p(1160, 610))
        }
        return path
    }
}

// MARK: - 预测条

struct ForecastBar: View {
    let data: SolarData

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: data.weather.symbol)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Palette.text.opacity(0.92))
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text("今日预计").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastToday))
                        .foregroundStyle(Palette.text).fontWeight(.semibold)
                    Text("，剩余").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastRemaining))
                        .foregroundStyle(Palette.text).fontWeight(.semibold)
                }
                .font(.system(size: 12.5))

                Text(secondLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private var secondLine: String {
        var parts: [String] = [data.weather.label]
        if let t = data.forecastTomorrow {
            parts.append("明日预计 \(Fmt.kwh(t))")
        }
        if let d = data.daily, let f = data.forecastToday, f > 1 {
            let pct = Int((min(d / f, 1) * 100).rounded())
            parts.append("已完成 \(pct)%")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 指标卡

struct MetricCard: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String
    let progress: Double?
    let footnote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(Design.label)
                    .foregroundStyle(Palette.dim)
                Spacer(minLength: 0)
            }

            Text(value)
                .font(Design.cardValue)
                .foregroundStyle(Palette.text)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            if let progress {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.55), tint],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(3, geo.size.width * progress))
                    }
                }
                .frame(height: 3)
                .animation(Design.snappy, value: progress)
            }

            if let footnote {
                Text(footnote)
                    .font(Design.caption)
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                .fill(Palette.glass.opacity(0.42))
                .overlay(
                    RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                )
        )
    }
}

// MARK: - 按压反馈

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.972 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(Design.press, value: configuration.isPressed)
    }
}

// MARK: - 设置页

struct SettingsView: View {
    @Binding var haURL: String
    @Binding var haToken: String
    var onSave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Home Assistant 地址") {
                    TextField("http://www.baifanzhoujiahong.xyz:8123", text: $haURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("外网建议填域名，DDNS 会自动跟随 IPv6 前缀变化；IPv6 直连要写成 http://[地址]:8123")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("长期访问令牌") {
                    SecureField("eyJ0eXAiOiJKV1Qi...", text: $haToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("HA → 个人资料 → 安全 → 长期访问令牌 → 创建")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("保存并刷新") {
                        onSave()
                        dismiss()
                    }
                    .frame(maxWidth: .infinity)
                    .fontWeight(.semibold)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
