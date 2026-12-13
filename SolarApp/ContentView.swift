import SwiftUI
import UIKit

// MARK: - 设计系统
//
// iPhone 17 Pro 同心圆角：屏幕 62pt − 边距 14pt = 48pt 容器；
// 整行卡片 28pt、半宽卡片 22pt、图标 10pt，全部 .continuous（超椭圆）。

enum Design {
    static var screenRadius: CGFloat {
        if let r = UIScreen.main.value(forKey: "_displayCornerRadius") as? CGFloat, r > 0 {
            return r
        }
        return 62
    }
    static let screenPadding: CGFloat = 14
    static var containerRadius: CGFloat { max(20, screenRadius - screenPadding) }

    static let rowRadius: CGFloat = 28
    static let cardRadius: CGFloat = 22
    static let iconRadius: CGFloat = 10
    static let chipRadius: CGFloat = 12
    static let buoyRadius: CGFloat = 7
    static let controlRadius: CGFloat = 15

    static let gap: CGFloat = 9
    static let padH: CGFloat = 14

    static let titleFont = Font.system(size: 17, weight: .semibold)
    static let cardValue = Font.system(size: 23, weight: .bold, design: .rounded)
    static let label = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 10, weight: .regular)

    static let springy = Animation.spring(response: 0.45, dampingFraction: 0.84)
    static let snappy = Animation.snappy(duration: 0.34)
    static let press = Animation.spring(response: 0.26, dampingFraction: 0.7)
}

enum Palette {
    // 与 HA 面板 CSS 变量 1:1：--text #f7fbff / --muted #b7cfdf
    static let bg = Color(hex: 0x0B1118)
    static let accent = Color(hex: 0xF5A623)
    static let cyan = Color(hex: 0x41F4FF)
    /// HA --text：主文字与数值
    static let text = Color(hex: 0xF7FBFF)
    /// HA 卡片标题：比主文字略柔
    static let title = Color(hex: 0xEAF3FA)
    /// HA --muted：副行、脚注
    static let dim = Color(hex: 0xB7CFDF)
    /// 三级提示：沿用 HA detail-board small #a9c2d6
    static let sub = Color(hex: 0xA9C2D6)
    static let danger = Color(hex: 0xFFB4B4)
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

    private static let twoFmt: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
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

    static func temp(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.1f °C", v)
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
    @State private var showTrend = false
    @State private var appeared = false
    @State private var selected: DeviceKind?
    @State private var consecutiveFailures = 0
    @State private var weatherCardFrames: [CGRect] = []
    @Namespace private var zoomNS

    private var configured: Bool {
        !haURL.trimmingCharacters(in: .whitespaces).isEmpty &&
        !haToken.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var client: HAClient { HAClient(baseURL: haURL, token: haToken) }

    var body: some View {
        NavigationStack {
            ZStack {
                WeatherBackdrop(kind: data.weather, isNight: data.isNight)
                    .ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: Design.gap) {
                        header
                            .padding(.top, 2)

                        LuminaHero(data: data)
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 10)

                        ForecastBar(data: data) { showTrend = true }

                        HStack(spacing: Design.gap) {
                            deviceCard(.pv1)
                            deviceCard(.inverter)
                        }

                        batteryCard

                        HStack(spacing: Design.gap) {
                            deviceCard(.grid)
                            deviceCard(.load)
                        }

                        energyCard
                    }
                    .padding(.horizontal, Design.padH)
                    .padding(.bottom, 20)
                }
                .refreshable { await refresh(haptic: true) }

                if !configured {
                    configHint
                }

                WeatherOverlay(kind: data.weather, frames: weatherCardFrames)
                    .ignoresSafeArea()
            }
            .coordinateSpace(name: "weatherSpace")
            .onPreferenceChange(WeatherCardFrames.self) { weatherCardFrames = $0 }
            .navigationBarHidden(true)
            .navigationDestination(item: $selected) { kind in
                DeviceDetailView(kind: kind, client: client)
                    .navigationTransition(.zoom(sourceID: kind.id, in: zoomNS))
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(haURL: $haURL, haToken: $haToken) {
                    Task { await refresh() }
                }
                .presentationCornerRadius(Design.containerRadius)
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showTrend) {
                ForecastTrendSheet(baseURL: haURL,
                                   token: haToken,
                                   todayKWh: data.forecastToday,
                                   tomorrowKWh: data.forecastTomorrow)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            // 先用上次成功的数据渲染，网络回来后再覆盖：避免冷启动十几秒空白
            if data.isEmptyReading, let cached = HAClient.cachedSolar() {
                data = cached
            }
            withAnimation(Design.springy) { appeared = true }
            SharedConfig.save(url: haURL, token: haToken)
            await refreshLoop()
        }
        .onChange(of: haURL) { SharedConfig.save(url: haURL, token: haToken) }
        .onChange(of: haToken) { SharedConfig.save(url: haURL, token: haToken) }
    }

    // MARK: 头部

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("光伏监控")
                    .font(Design.titleFont)
                    .foregroundStyle(Palette.text)
                Text(statusLine)
                    .font(Design.caption)
                    .foregroundStyle(errorText == nil ? Palette.dim : Palette.danger)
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
            }
            .buttonStyle(.plain)
            .modifier(GlassCircle())
        }
    }

    private var statusLine: String {
        if let e = errorText { return e }
        if data.isEmptyReading {
            return isLoading ? "正在读取…" : "暂无数据，下拉刷新"
        }
        return "更新于 \(Fmt.clock(data.updatedAt))"
    }

    // MARK: 半宽卡

    private func deviceCard(_ kind: DeviceKind) -> some View {
        let (value, footnote) = summary(for: kind)
        return VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    iconBadge(kind.icon)
                    Spacer(minLength: 0)
                }

                Spacer(minLength: 12)

                Text(kind.title)
                    .font(Design.label)
                    .foregroundStyle(Palette.title)
                Text(value)
                    .font(Design.cardValue)
                    .foregroundStyle(Palette.text)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
                Text(footnote)
                    .font(Design.caption)
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, 2)
            }
            // 通透玻璃下靠文字投影保证浅色天气背景上的可读性
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: Design.cardRadius, style: .continuous))
            .modifier(GlassCard(radius: Design.cardRadius))
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                selected = kind
            }
            .matchedTransitionSource(id: kind.id, in: zoomNS)
            .modifier(WeatherCardReporter())
    }

    private func iconBadge(_ icon: HAIcon) -> some View {
        icon.body
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
    }

    private func summary(for kind: DeviceKind) -> (String, String) {
        switch kind {
        case .pv1:
            return (Fmt.watt(data.pvTotal ?? data.pv1), "总输出")
        case .inverter:
            let temp = data.inverterTemp.map { String(format: "实时 · %.1f °C", $0) } ?? "实时"
            // 与面板 _inverterPowerKey() 一致：现场无 inverter_output_power 时退回 load_power
            return (Fmt.watt(data.load ?? data.pvTotal ?? data.pv1), temp)
        case .battery:
            // 与 HA _derivedState 同口径：只看互斥的正值通道
            let charging = (data.charge ?? 0) > 0 && (data.discharge ?? 0) <= 0
            let discharging = (data.discharge ?? 0) > 0 && (data.charge ?? 0) <= 0
            if charging { return ("充电 \(Fmt.watt(data.charge))", "能量流入") }
            if discharging { return ("放电 \(Fmt.watt(data.discharge))", "能量流出") }
            return ("待机 0 W", "待机")
        case .grid:
            let g = data.grid ?? 0
            let direction = abs(g) < 50 ? "正常" : (g > 0 ? "取电" : "馈电")
            return (Fmt.watt(data.grid), "\(direction) · 市电\(g > 0 ? "流入" : (g < 0 ? "流出" : "待机"))")
        case .load:
            return (Fmt.watt(data.load), "当前用电")
        }
    }

    // MARK: 电池整行卡

    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 信息区：点按进入设备详情
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        iconBadge(DeviceKind.battery.icon)
                        Spacer(minLength: 0)
                    }

                    Spacer(minLength: 12)

                    Text("储能电池")
                        .font(Design.label)
                        .foregroundStyle(Palette.title)
                    Text(batteryHeadline)
                        .font(Design.cardValue)
                        .foregroundStyle(Palette.text)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.66)
                    Text(batterySubline)
                        .font(Design.caption)
                        .foregroundStyle(Palette.dim)
                        .padding(.top, 2)
                }

                Spacer(minLength: 0)

                BatteryGlyph(soc: data.soc, charging: (data.charge ?? 0) > 0 && (data.discharge ?? 0) <= 0)
                    .frame(width: 66, height: 100)
                    .padding(.trailing, 4)
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 11)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                selected = .battery
            }

            Rectangle()
                .fill(Palette.text.opacity(0.08))
                .frame(height: 0.6)
                .padding(.horizontal, 14)

            // 控制区：充放电 MOS + SOC 校准，直接嵌在卡片内
            VStack(alignment: .leading, spacing: 9) {
                BatteryMOSControls(client: client, data: data)

                Rectangle()
                    .fill(Palette.text.opacity(0.06))
                    .frame(height: 0.6)

                BatteryCalibrationInline(client: client, data: data)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCard(radius: Design.rowRadius))
        .matchedTransitionSource(id: DeviceKind.battery.id, in: zoomNS)
        .modifier(WeatherCardReporter())
    }

    private var batteryHeadline: String {
        let charging = (data.charge ?? 0) > 0 && (data.discharge ?? 0) <= 0
        let discharging = (data.discharge ?? 0) > 0 && (data.charge ?? 0) <= 0
        if charging { return "充电 \(Fmt.watt(data.charge))" }
        if discharging { return "放电 \(Fmt.watt(data.discharge))" }
        return "待机 0 W"
    }

    private var batterySubline: String {
        let charging = (data.charge ?? 0) > 0 && (data.discharge ?? 0) <= 0
        let discharging = (data.discharge ?? 0) > 0 && (data.charge ?? 0) <= 0
        if charging { return "能量流入" }
        if discharging { return "能量流出" }
        return "待机"
    }

    // MARK: 今日能量

    private var energyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("今日能量")
                .font(Design.label)
                .foregroundStyle(Palette.title)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12),
                          GridItem(.flexible(), spacing: 12)],
                alignment: .leading,
                spacing: 12
            ) {
                energyItem("日充电", Fmt.kwh(data.dailyCharge, digits: 2))
                energyItem("日放电", Fmt.kwh(data.dailyDischarge, digits: 2))
                energyItem("日发电", Fmt.kwh(data.dailyPv, digits: 2))
                energyItem("累计发电", Fmt.kwh(data.totalPv, digits: 1))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(GlassCard(radius: Design.rowRadius))
        .modifier(WeatherCardReporter())
    }

    private func energyItem(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(Design.caption)
                .foregroundStyle(Palette.dim)
            Text(value)
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 未配置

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
        .modifier(GlassCard(radius: Design.rowRadius))
        .padding(.horizontal, 34)
    }

    // MARK: 取数

    /// Modbus 6 段 × 1.2s throttle ≈ 7.2s 一轮，2 秒轮询足以跟上变化
    @MainActor
    private func refreshLoop() async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2 * 1_000_000_000)
            if Task.isCancelled { break }
            // 详情页打开时主界面被覆盖，暂停轮询避免两路请求叠加
            if selected == nil {
                await refresh()
            }
        }
    }

    @MainActor
    private func refresh(haptic: Bool = false) async {
        guard configured else {
            errorText = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let fresh = try await client.fetchSolar()
            // 不再用 withAnimation 包住整棵树：数值自身已有 .contentTransition(.numericText())，
            // 整树动画会在每 2 秒刷新时重算所有玻璃图层，是滑屏掉帧的主因。
            data = fresh
            errorText = nil
            consecutiveFailures = 0
            if haptic {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
            }
        } catch {
            // 冷启动常见：无线未唤醒导致第一次连接超时。立刻重试一次，不等下一个 2 秒轮询。
            if let retry = try? await client.fetchSolar() {
                data = retry
                errorText = nil
                consecutiveFailures = 0
                if haptic {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                }
                return
            }
            consecutiveFailures += 1
            errorText = HAError.describe(error)
            // 连续失败后清空旧读数，避免长期停在固定数字误导
            if consecutiveFailures >= 3, !data.isEmptyReading {
                data = .empty
            }
        }
    }
}

// MARK: - 玻璃修饰器

struct GlassCard: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // 与 HA .card 同源：蓝灰渐变底 + 玻璃折射。
            // 底色够浓度，文字才能用 HA 的 --text/--muted 而不刺眼。
            content
                .background(
                    LinearGradient(
                        colors: [Color(hex: 0x477594).opacity(0.46), Color(hex: 0x0A3150).opacity(0.34)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
                .glassEffect(
                    .clear.tint(Color(hex: 0x1A3A55).opacity(0.10)),
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.10), Color.white.opacity(0.30)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                )
        } else {
            content
                .background(
                    Color(hex: 0x081725).opacity(0.55),
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.7)
                )
        }
    }
}

struct GlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.clear, in: Circle())
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.7))
        }
    }
}

// MARK: - 卡片按压

struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.972 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(Design.press, value: configuration.isPressed)
    }
}

// MARK: - 电池图形

struct BatteryGlyph: View {
    let soc: Double?
    let charging: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let level = min(max((soc ?? 0) / 100, 0), 1)

            ZStack {
                RoundedRectangle(cornerRadius: w * 0.32, style: .continuous)
                    .fill(Color(hex: 0x041E30).opacity(0.86))

                RoundedRectangle(cornerRadius: w * 0.26, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(hex: 0x5DF2DC), Color(hex: 0x29C9DF), Color(hex: 0x168FD6)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(height: max(6, (h - 10) * level))
                    .padding(.horizontal, 5)
                    .padding(.bottom, 5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

                Text(Fmt.percent(soc))
                    .font(.system(size: w * 0.27, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: Color(hex: 0x00192F).opacity(0.55), radius: 3, y: 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(
                RoundedRectangle(cornerRadius: w * 0.32, style: .continuous)
                    .stroke(charging ? Color(hex: 0x7DEFEF) : Color(hex: 0x5FD6E6), lineWidth: 2)
            )
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(hex: 0x7DEFEF))
                    .frame(width: w * 0.38, height: 6)
                    .offset(y: -6)
            }
        }
    }
}

// MARK: - 动态天气背景

struct WeatherBackdrop: View {
    let kind: WeatherKind
    var isNight: Bool = false

    @State private var drift: CGFloat = -1
    @State private var zoom: CGFloat = 1.04

    private var imageName: String {
        isNight ? "WeatherNight" : kind.imageName
    }

    /// 底部压暗层：顶部透明不污染照片天空，底部压暗保证文字可读
    private var skyTint: [Color] {
        let bottom = isNight ? Color(hex: 0x01060E) : Color(hex: 0x02101F)
        return [.clear, bottom.opacity(0.35), bottom.opacity(0.80)]
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.bg

                Image(imageName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(zoom)
                    .offset(x: drift * 10, y: drift * 5)
                    .clipped()

                if kind == .rain { RainLayer(intensity: 0.55).allowsHitTesting(false) }
                if kind == .thunderstorm {
                    RainLayer(intensity: 1.0).allowsHitTesting(false)
                    LightningLayer().allowsHitTesting(false)
                }
                if isNight {
                    NightSkyLayer().allowsHitTesting(false)
                }

                LinearGradient(
                    colors: skyTint,
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.7), value: isNight)
        .onAppear {
            // 不用 drawingGroup：它会把动态图层烘焙成静态位图导致背景不动。
            // 用 linear 慢速循环，兼顾动感与滚动性能。
            withAnimation(.linear(duration: 18).repeatForever(autoreverses: true)) {
                drift = 1
                zoom = 1.09
            }
        }
    }

}

private struct Clouds: View {
    let size: CGSize
    let kind: WeatherKind
    var isNight: Bool = false

    private var baseOpacity: Double {
        if isNight { return 0.40 }
        switch kind {
        case .sunny:  return 0.30
        case .cloudy: return 0.82
        case .rain:   return 0.52
        case .snow:   return 0.74
        case .thunderstorm: return 0.64
        }
    }

    private var dark: Bool { isNight || kind == .rain || kind == .snow || kind == .thunderstorm }

    var body: some View {
        // 三层云合并到一个 Canvas、12fps，避免 3 个 withAnimation 在滚动时持续合成
        TimelineView(.animation(minimumInterval: 1.0 / 12)) { timeline in
            Canvas { ctx, s in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let layers: [(CGFloat, CGFloat, Double, Double, CGFloat)] = [
                    (0.04, 0.92, 18, 0, 0.55),
                    (0.28, 0.82, 24, -8, -0.52),
                    (0.58, 1.02, 29, -15, 0.60),
                ]
                for (idx, layer) in layers.enumerated() {
                    let (yP, wR, dur, delay, shift) = layer
                    let period = dur * 2
                    let raw = (t / period + Double(delay) / period).truncatingRemainder(dividingBy: 1)
                    let tri = 1 - abs(raw * 2 - 1)          // 0→1→0 往复
                    let x = (tri - 0.5) * shift * s.width
                    let cw = s.width * wR
                    let ch = s.height * 0.22
                    let rect = CGRect(x: x + (s.width - cw) / 2, y: s.height * yP - ch / 2,
                                      width: cw, height: ch)
                    let colors = dark
                        ? [Color(hex: 0x738A9B).opacity(0.72), Color(hex: 0x274057).opacity(0.35), Color.clear]
                        : [Color(hex: 0xFAFDFF).opacity(0.82), Color(hex: 0xCAE1EB).opacity(0.34), Color.clear]
                    ctx.fill(
                        Path(ellipseIn: rect),
                        with: .radialGradient(
                            Gradient(colors: colors),
                            center: CGPoint(x: rect.midX, y: rect.midY),
                            startRadius: 8,
                            endRadius: cw * 0.5
                        )
                    )
                    _ = idx
                }
            }
        }
        .opacity(baseOpacity)
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }
}

private struct RainLayer: View {
    var intensity: Double = 0.55

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                // 三层景深雨幕：远景细小慢、中景中等、近景大颗快（带高光）
                drawDrops(ctx, size, t, count: Int(55 * intensity) + 15, wMin: 0.35, wMax: 0.7,
                          speedMin: 0.45, speedMax: 0.8, lenMin: 6, lenMax: 12,
                          opMin: 0.16, opMax: 0.32, highlight: false, seedBase: 0)
                drawDrops(ctx, size, t, count: Int(30 * intensity) + 10, wMin: 0.9, wMax: 1.5,
                          speedMin: 0.85, speedMax: 1.4, lenMin: 10, lenMax: 20,
                          opMin: 0.28, opMax: 0.48, highlight: false, seedBase: 1000)
                drawDrops(ctx, size, t, count: Int(12 * intensity) + 5, wMin: 1.8, wMax: 2.8,
                          speedMin: 1.6, speedMax: 2.5, lenMin: 16, lenMax: 30,
                          opMin: 0.4, opMax: 0.62, highlight: true, seedBase: 2000)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawDrops(_ ctx: GraphicsContext, _ size: CGSize, _ t: TimeInterval,
                           count: Int, wMin: CGFloat, wMax: CGFloat,
                           speedMin: Double, speedMax: Double,
                           lenMin: CGFloat, lenMax: CGFloat,
                           opMin: Double, opMax: Double,
                           highlight: Bool, seedBase: Int) {
        for i in 0..<count {
            let seed = Double((i * 97 + seedBase + i / 11) % 1000) / 1000.0
            let seed2 = Double((i * 53 + seedBase) % 1000) / 1000.0
            let speed = speedMin + seed2 * (speedMax - speedMin)
            // 加速下落（重力）：phase 平方，越落越快
            let phase = (t * speed + seed).truncatingRemainder(dividingBy: 1.0)
            let fall = phase * phase
            let x = seed * (size.width + 100) - 50
            let y = fall * (size.height + 180) - 90
            let len = lenMin + seed2 * (lenMax - lenMin)
            let slant = 4.0 + seed2 * 4.0
            let w = wMin + seed2 * (wMax - wMin)
            var p = Path()
            p.move(to: CGPoint(x: x, y: y))
            p.addLine(to: CGPoint(x: x - slant, y: y + len))
            ctx.stroke(p, with: .linearGradient(
                Gradient(colors: [Color(hex: 0xEAF4FF).opacity(opMin + seed2 * (opMax - opMin)),
                                  Color(hex: 0xEAF4FF).opacity(0)]),
                startPoint: CGPoint(x: x, y: y),
                endPoint: CGPoint(x: x - slant, y: y + len)
            ), lineWidth: w)
            // 近景雨滴高光点（反光）
            if highlight {
                ctx.fill(Path(ellipseIn: CGRect(x: x - w * 0.35, y: y - w * 0.35, width: w * 0.7, height: w * 0.7)),
                         with: .color(Color.white.opacity(0.65)))
            }
        }
    }
}

/// 雷云闪电：确定性随机周期闪光 + 分叉折线 + 全屏白光
private struct LightningLayer: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let period = 4.5
                let cycle = Int(t / period)
                let within = t - Double(cycle) * period
                let r = lightningHash(cycle)
                guard r > 0.40 else { return }
                let flashAt = period * (0.25 + r * 0.5)
                let glow = max(0.0, 1.0 - abs(within - flashAt) / 0.16)
                guard glow > 0.04 else { return }
                // 全屏白光（乌云被照亮）
                let full = Path { p in p.addRect(CGRect(origin: .zero, size: size)) }
                ctx.fill(full, with: .color(Color.white.opacity(glow * 0.30)))
                // 主闪电
                let main = lightningBolt(seed: cycle * 7, width: size.width, height: size.height * 0.60)
                ctx.stroke(main, with: .color(Color(hex: 0xBBD6FF).opacity(glow * 0.55)), lineWidth: 5.5)
                ctx.stroke(main, with: .color(Color.white.opacity(glow * 0.95)), lineWidth: 2.0)
                // 第二道小闪电
                if lightningHash(cycle * 3 + 1) > 0.55 {
                    let sub = lightningBolt(seed: cycle * 11 + 2, width: size.width, height: size.height * 0.42)
                    ctx.stroke(sub, with: .color(Color.white.opacity(glow * 0.70)), lineWidth: 1.1)
                }
            }
        }
        .blendMode(.screen)
        .allowsHitTesting(false)
    }
}

/// 夜景动态层：闪烁星星 + 偶尔流星（叠加在照片夜空上）
private struct NightSkyLayer: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                // 闪烁星星
                for i in 0..<28 {
                    let seed = Double((i * 37 + 5) % 100) / 100.0
                    let seed2 = Double((i * 61 + 11) % 100) / 100.0
                    let x = seed * size.width
                    let y = seed2 * size.height * 0.65
                    let twinkle = 0.35 + 0.65 * abs(sin(t * 1.6 + seed * 6.28))
                    let r = 0.6 + seed2 * 0.9
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(Color.white.opacity(twinkle * 0.85)))
                }
                // 流星：每 7 秒一颗，快速斜向划过
                let phase = (t / 7.0).truncatingRemainder(dividingBy: 1.0)
                if phase < 0.10 {
                    let p = phase / 0.10
                    let sx = size.width * (0.12 + 0.55 * p)
                    let sy = size.height * (0.06 + 0.14 * p)
                    var m = Path()
                    m.move(to: CGPoint(x: sx, y: sy))
                    m.addLine(to: CGPoint(x: sx + 60, y: sy + 40))
                    ctx.stroke(m, with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.9), Color.white.opacity(0)]),
                        startPoint: CGPoint(x: sx, y: sy),
                        endPoint: CGPoint(x: sx + 60, y: sy + 40)
                    ), lineWidth: 1.4)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 闪电辅助（确定性伪随机，保证 TimelineView 逐帧重算稳定）

private func lightningHash(_ n: Int) -> Double {
    var x = UInt64(bitPattern: Int64(n)) &* 0x9E3779B97F4A7C15
    x ^= x >> 30
    x &*= 0xBF58476D1CE4E5B9
    x ^= x >> 27
    x &*= 0x94D049BB133111EB
    x ^= x >> 31
    return Double(x % 100000) / 100000.0
}

private func lightningBolt(seed: Int, width: CGFloat, height: CGFloat) -> Path {
    var p = Path()
    let startX = width * (0.18 + lightningHash(seed) * 0.64)
    var x = startX
    var y: CGFloat = -8
    p.move(to: CGPoint(x: x, y: y))
    let segments = 7 + Int(lightningHash(seed + 5) * 6)
    for i in 1...segments {
        let h = lightningHash(seed * 13 + i)
        let nx = x + (h - 0.5) * width * 0.30
        let ny = y + height / CGFloat(segments)
        p.addLine(to: CGPoint(x: nx, y: ny))
        if h > 0.62 {
            let h2 = lightningHash(seed * 17 + i * 3)
            let bx = nx + (h2 - 0.5) * width * 0.16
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

// MARK: - 前景天气交互层（雨溅射 + 雪积累在玻璃卡片上）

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

struct WeatherOverlay: View {
    let kind: WeatherKind
    let frames: [CGRect]

    var body: some View {
        if kind == .rain || kind == .thunderstorm {
            RainOverlay(frames: frames, intensity: kind == .thunderstorm ? 1.0 : 0.55)
        } else if kind == .snow {
            SnowOverlay(frames: frames)
        }
    }
}

/// 前景雨：慢速近景雨滴，命中卡片顶部时溅射
private struct RainOverlay: View {
    let frames: [CGRect]
    var intensity: Double = 0.55

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let count = Int(38 * intensity) + 20
                for i in 0..<count {
                    let seed = Double((i * 89 + i / 13) % 100) / 100.0
                    let seed2 = Double((i * 47) % 100) / 100.0
                    let speed = 0.5 + seed2 * 0.4
                    let phase = (t * speed + seed).truncatingRemainder(dividingBy: 1.0)
                    let x = seed * (size.width + 120) - 60
                    let y = phase * (size.height + 240) - 120
                    let len = 10 + seed2 * 18
                    let slant = 4.5 + seed2 * 4.5
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: y))
                    p.addLine(to: CGPoint(x: x - slant, y: y + len))
                    ctx.stroke(p, with: .linearGradient(
                        Gradient(colors: [Color(hex: 0xEAF4FF).opacity(0.60 + seed2 * 0.30), Color(hex: 0xEAF4FF).opacity(0)]),
                        startPoint: CGPoint(x: x, y: y),
                        endPoint: CGPoint(x: x - slant, y: y + len)
                    ), lineWidth: 1.0 + seed2 * 0.8)
                    splash(ctx: ctx, tipX: x - slant, tipY: y + len)
                }
                // 面板表面水珠：雨滴落在玻璃上形成的痕迹
                for card in frames {
                    let w = card.width
                    let h = card.height
                    let n = max(3, Int(w / 80))
                    for j in 0..<n {
                        let s1 = lightningHash(j * 31 + Int(card.minY))
                        let s2 = lightningHash(j * 17 + Int(card.maxX))
                        let x = card.minX + 10 + s1 * (w - 20)
                        let y = card.minY + 10 + s2 * (h - 24)
                        let r = 1.1 + s2 * 1.4
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                                 with: .color(Color(hex: 0xEAF4FF).opacity(0.45 + s1 * 0.3)))
                        ctx.fill(Path(ellipseIn: CGRect(x: x - r * 0.3, y: y - r * 0.3, width: r * 0.5, height: r * 0.5)),
                                 with: .color(Color.white.opacity(0.7)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func splash(ctx: GraphicsContext, tipX: CGFloat, tipY: CGFloat) {
        for card in frames {
            guard tipX >= card.minX - 8, tipX <= card.maxX + 8 else { continue }
            let top = card.minY
            let d = tipY - top
            guard d > -6, d < 16 else { continue }
            let prog = (d + 6) / 22.0
            let fade = 1.0 - abs(prog - 0.4)
            guard fade > 0 else { continue }
            for j in 0..<5 {
                let a = CGFloat(lightningHash(j * 7 + 3))
                let ang = CGFloat(j) / 5.0 * 2 * CGFloat.pi + a * 0.9
                let dist = prog * (5 + a * 10)
                let sx = tipX + cos(ang) * dist
                let sy = top - abs(sin(ang)) * dist * 0.7
                let r = 0.9 + a * 1.3
                ctx.fill(Path(ellipseIn: CGRect(x: sx, y: sy, width: r, height: r)),
                         with: .color(Color(hex: 0xEAF4FF).opacity(fade * 0.6)))
            }
        }
    }
}

/// 前景雪：飘落雪花 + 积累在卡片顶部
private struct SnowOverlay: View {
    let frames: [CGRect]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                // 飘雪（慢速、左右摆动）
                for i in 0..<46 {
                    let seed = Double((i * 71 + i / 9) % 100) / 100.0
                    let seed2 = Double((i * 43) % 100) / 100.0
                    let speed = 0.20 + seed2 * 0.18
                    let phase = (t * speed + seed).truncatingRemainder(dividingBy: 1.0)
                    let sway = sin(t * 0.7 + seed * 6.28) * 14.0
                    let x = seed * size.width + sway
                    let y = phase * (size.height + 120) - 60
                    let r = 1.0 + seed2 * 1.7
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(Color.white.opacity(0.45 + seed2 * 0.35)))
                }
                // 雪积累：卡片顶部蓬松积雪带（有厚度、边缘不规则、明暗渐变）
                for card in frames {
                    let top = card.minY
                    let w = card.width
                    let depth: CGFloat = 11.0
                    var p = Path()
                    p.move(to: CGPoint(x: card.minX, y: top))
                    let segs = max(5, Int(w / 14))
                    for j in 0...segs {
                        let xx = card.minX + CGFloat(j) / CGFloat(segs) * w
                        let h1 = lightningHash(j * 13 + Int(card.minY * 10)) * 6.0
                        let h2 = sin(CGFloat(j) * 1.9) * 2.5
                        p.addLine(to: CGPoint(x: xx, y: top + depth + h1 + h2))
                    }
                    p.addLine(to: CGPoint(x: card.maxX, y: top))
                    p.closeSubpath()
                    ctx.fill(p, with: .linearGradient(
                        Gradient(colors: [Color.white.opacity(0.92),
                                          Color.white.opacity(0.60),
                                          Color(hex: 0xC2D2E0).opacity(0.45)]),
                        startPoint: CGPoint(x: card.minX, y: top),
                        endPoint: CGPoint(x: card.minX, y: top + depth + 6)
                    ))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 全景卡（雷凌 ios 版建筑 1:1 还原）
// 底图：从 iPhone 原图抠出（1170×1100，透明底，含底图自带的青色标识）
// 三条流动线：视频实测 全部向右，速度 25/40/32 pt/s，颜色 #12D4F0

struct LuminaHero: View {
    let data: SolarData
    @State private var glowIn: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let imgH = w * 905.0 / 1110.0

            ZStack {
                Image("LuminaHouse")
                    .resizable()
                    .frame(width: w, height: imgH)
                    .position(x: w * 0.5, y: h * 0.5)

                FlowBands(w: w, h: h,
                          loadOn: loadOn,
                          gridOn: gridOn, gridRev: gridExporting,
                          battOn: battOn, battRev: batteryDischarging)
                    .allowsHitTesting(false)
                    .opacity(glowIn)

                // 浮标（雷凌原版字号：标签 9 / 数值 12）
                buoy("电网", gridText, 0.233, 0.080, w: w, h: h)
                buoy("光伏板", Fmt.watt(data.pvTotal ?? data.pv1), 0.807, 0.061, w: w, h: h)
                loadBubble(Fmt.watt(data.load), 0.688, 0.378, w: w, h: h)
                buoy("发电机", "0 W", 0.488, 0.934, w: w, h: h)
                buoy("电池", batteryText, 0.873, 0.874, w: w, h: h)
            }
        }
        .aspectRatio(1110.0 / 905.0, contentMode: .fit)
        .modifier(WeatherCardReporter())
        .onAppear {
            withAnimation(.easeOut(duration: 0.8)) { glowIn = 1 }
        }
    }

    // 电网：正数取电，零显示 0 W
    private var gridText: String {
        guard let g = data.grid else { return "--" }
        if abs(g) < 50 { return "0 W" }
        return Fmt.watt(data.grid)
    }
    // 电池：充电正 / 放电负
    private var batteryText: String {
        let charging = (data.charge ?? 0) > 0 && (data.discharge ?? 0) <= 0
        let discharging = (data.discharge ?? 0) > 0 && (data.charge ?? 0) <= 0
        if charging, let c = data.charge { return "+\(Fmt.watt(c))" }
        if discharging, let d = data.discharge { return "-\(Fmt.watt(d))" }
        return "0 W"
    }

    private var loadOn: Bool { (data.load ?? 0) > 20 }
    private var gridOn: Bool { abs(data.grid ?? 0) > 20 }
    private var gridExporting: Bool { (data.grid ?? 0) < -20 }
    private var battOn: Bool {
        (data.charge ?? 0) > 20 || (data.discharge ?? 0) > 20
    }
    private var batteryDischarging: Bool {
        (data.discharge ?? 0) > 20 && (data.charge ?? 0) <= 0
    }

    /// 普通浮标：无底色纯文字（白字，雷凌原版字号 9/12）
    private func buoy(_ label: String, _ value: String, _ xf: CGFloat, _ yf: CGFloat,
                      w: CGFloat, h: CGFloat) -> some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.white)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .shadow(color: Color.black.opacity(0.55), radius: 2.5, x: 0, y: 1)
        .fixedSize()
        .position(x: w * xf, y: h * yf)
    }

    /// 离网负载：雷凌原版白底圆角气泡（浅底 + 深色字）
    private func loadBubble(_ value: String, _ xf: CGFloat, _ yf: CGFloat,
                            w: CGFloat, h: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text("离网负载")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Color(hex: 0x4A555F))
            Text(value)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color(hex: 0x1F2833))
                .minimumScaleFactor(0.8)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(hex: 0xF1F4F7).opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(Color.white.opacity(0.45), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.10), radius: 3, x: 0, y: 1)
        .fixedSize()
        .position(x: w * xf, y: h * yf)
    }
}

/// 三条能量流：位置 / 条长 / 条宽全部取自底图实测的青色标识，条带沿电缆平移
private struct FlowBands: View {
    let w: CGFloat
    let h: CGFloat
    let loadOn: Bool
    let gridOn: Bool
    let gridRev: Bool
    let battOn: Bool
    let battRev: Bool

    @State private var t0 = Date()

    private struct Seg {
        let ny: CGFloat      // 电缆中心线（底图归一化 y）
        let nx0: CGFloat     // 电缆起点（底图归一化 x）
        let nx1: CGFloat     // 电缆终点
        let blen: CGFloat    // 条带长度（占组件宽比例）
        let speed: CGFloat   // 速度（组件宽/秒）
        let on: Bool
        let rev: Bool
    }

    private var segs: [Seg] {
        [
            // A 逆变器 → 住宅（离网负载）
            Seg(ny: 0.4597, nx0: 0.5523, nx1: 0.7189, blen: 0.0568, speed: 0.0605, on: loadOn, rev: false),
            // B 市电电表 ↔ 逆变器（取电向右，馈电向左）
            Seg(ny: 0.5370, nx0: 0.1847, nx1: 0.4279, blen: 0.0820, speed: 0.0995, on: gridOn, rev: gridRev),
            // C 逆变器 ↔ 电池（充电向右，放电向左）
            Seg(ny: 0.7182, nx0: 0.5126, nx1: 0.6802, blen: 0.0658, speed: 0.0788, on: battOn, rev: battRev),
        ]
    }

    var body: some View {
        let imgH = w * 905.0 / 1110.0
        let imgTop = (h - imgH) / 2
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
            Canvas { base, _ in
                let t = ctx.date.timeIntervalSince(t0)
                for s in segs where s.on {
                    let yc = imgTop + s.ny * imgH
                    let x0 = s.nx0 * w
                    let x1 = s.nx1 * w
                    let blen = s.blen * w
                    let th = 0.0078 * w
                    let travel = (x1 - x0) + blen
                    let period = Double(travel / max(1, s.speed * w))
                    var p = (t / period).truncatingRemainder(dividingBy: 1)
                    if p < 0 { p += 1 }
                    let offset = CGFloat(p) * travel - blen
                    let bx = s.rev ? (x1 - offset - blen) : (x0 + offset)

                    var gc = base
                    // 严格限制在电缆范围内
                    gc.clip(to: Path(CGRect(x: x0, y: yc - th, width: x1 - x0, height: th * 2)))

                    let body = CGRect(x: bx, y: yc - th / 2, width: blen, height: th)
                    gc.fill(Path(roundedRect: body.insetBy(dx: -th * 0.40, dy: -th * 0.40),
                                 cornerRadius: th),
                            with: .color(Color(hex: 0x12D4F0).opacity(0.16)))
                    gc.fill(Path(roundedRect: body, cornerRadius: th / 2),
                            with: .linearGradient(
                                Gradient(colors: [Color(hex: 0x0ACBE8), Color(hex: 0x46E6FA), Color(hex: 0x10D2EF)]),
                                startPoint: CGPoint(x: body.minX, y: yc),
                                endPoint: CGPoint(x: body.maxX, y: yc)))
                }
            }
        }
    }
}

// MARK: - 预测条

struct ForecastBar: View {
    let data: SolarData
    var onOpenTrend: () -> Void = {}

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: data.isNight ? data.weather.nightSymbol : data.weather.symbol)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Palette.text)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("今日预计").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastToday))
                        .foregroundStyle(.white)
                        .fontWeight(.semibold)
                    Text("剩余").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastRemaining))
                        .foregroundStyle(.white)
                        .fontWeight(.semibold)
                }
                .font(.system(size: 14))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

                Text(secondLine)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.dim)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.dim.opacity(0.75))
        }
        // 预测条嵌入天气背景，不加玻璃卡片
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onOpenTrend()
        }
        .shadow(color: Color.black.opacity(0.55), radius: 3, y: 1)
    }

    private var secondLine: String {
        // 天气状态与昼夜解耦：夜间仍显示真实天气，不再把"多云"替换成"夜间"
        var parts: [String] = [data.weather.label]
        if let rain = data.rainSoonText { parts.append(rain) }
        if let t = data.forecastTomorrow { parts.append("明日预计 \(Fmt.kwh(t))") }
        return parts.joined(separator: " · ")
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
                    TextField("http://www.example.com:8123", text: $haURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("建议填 DDNS 域名；IPv6 直连要写成 http://[地址]:8123")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("诊断") {
                    NavigationLink("网络与连接诊断") {
                        DiagnosticsView(baseURL: haURL, token: haToken)
                    }
                }

                Section("天气预览") {
                    NavigationLink {
                        WeatherPreviewView()
                    } label: {
                        Label("天气背景预览", systemImage: "cloud.sun.rain")
                    }
                    Text("手动切换天气类型，预览背景特效。")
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

                Section("设备控制") {
                    NavigationLink {
                        BatteryCalibrationView(client: HAClient(baseURL: haURL, token: haToken))
                    } label: {
                        Label("电池控制", systemImage: "battery.100.bolt")
                    }
                    Text("手动切换充放电通道、校准 SOC。需 ESP32 固件启用可写实体。")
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
