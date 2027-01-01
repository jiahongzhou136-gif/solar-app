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

    /// 全 App 唯一取数者：主界面、详情页都读它，不存在第二份快照
    @StateObject private var store = TelemetryStore()

    @State private var showSettings = false
    @State private var showTrend = false
    @State private var appeared = false
    @State private var selected: DeviceKind?
    /// 卡片帧独立存放：滚动时只通知天气前景，不再整页 body 重算
    @StateObject private var weatherFrames = WeatherFrameStore()
    @Namespace private var zoomNS

    private var configured: Bool {
        !haURL.trimmingCharacters(in: .whitespaces).isEmpty &&
        !haToken.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 主快照投影（数值只来自 store.snapshot，View 不再持有数据）
    private var data: SolarData { store.snapshot }

    /// 仅用于电池卡里的写操作（开关 / 容量校准）；读数一律走 store，不用这个 client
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
                .refreshable {
                    await store.refreshNow()
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                }

                if !configured {
                    configHint
                }

                WeatherOverlay(kind: data.weather, isNight: data.isNight, framesStore: weatherFrames)
            }
            .coordinateSpace(name: "weatherSpace")
            .onPreferenceChange(WeatherCardFrames.self) { weatherFrames.update($0) }
            .navigationBarHidden(true)
            .navigationDestination(item: $selected) { kind in
                DeviceDetailView(kind: kind, store: store)
                    .navigationTransition(.zoom(sourceID: kind.id, in: zoomNS))
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(haURL: $haURL, haToken: $haToken, store: store) {
                    store.configure(url: haURL, token: haToken)
                    Task { await store.refreshNow() }
                }
                .presentationCornerRadius(Design.containerRadius)
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showTrend) {
                ForecastTrendSheet(baseURL: haURL,
                                   token: haToken,
                                   todayKWh: data.forecastToday,
                                   tomorrowKWh: data.forecastTomorrow,
                                   actualTodayKWh: data.dailyPv,
                                   remainingKWh: data.forecastRemaining)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            withAnimation(Design.springy) { appeared = true }
            SharedConfig.save(url: haURL, token: haToken)
            store.configure(url: haURL, token: haToken)
            store.start()
        }
        .onChange(of: haURL) {
            SharedConfig.save(url: haURL, token: haToken)
            store.configure(url: haURL, token: haToken)
        }
        .onChange(of: haToken) {
            SharedConfig.save(url: haURL, token: haToken)
            store.configure(url: haURL, token: haToken)
        }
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
                    .foregroundStyle(store.errorText != nil ? Palette.danger
                                     : (store.syncing ? Palette.accent : Palette.dim))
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
        if !configured { return "未配置 HA 地址与令牌" }
        if let e = store.errorText { return e }
        if data.isEmptyReading {
            if let h = store.holdReason { return "等待首个完整帧…（\(h)）" }
            return store.didEverLoad ? "暂无数据，下拉刷新" : "正在读取…"
        }
        // 被门闸拦下时保留上一帧，持续 ≥8s 才亮黄字，明确告诉用户这是「上次」的数，不是实时
        if store.syncing, let h = store.holdReason {
            return "同步中… \(h) · 上次 \(Fmt.clock(data.updatedAt))"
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
            // 只认 PV1：pv_total_power 实测恒比 PV1 高约 292W 且不流过任何支路，展示它会让四张卡对不上账
            return (Fmt.watt(data.pv1), "PV1 实时输出")
        case .inverter:
            // 现场没有交流输出寄存器：这一格不再借 load_power 顶替（会与「住宅负载」永久同值），改显示机温
            return (Fmt.temp(data.inverterTemp), "逆变器机温 · 无输出寄存器")
        case .battery:
            if data.isCharging { return ("充电 \(Fmt.watt(data.charge))", "能量流入") }
            if data.isDischarging { return ("放电 \(Fmt.watt(data.discharge))", "能量流出") }
            return ("待机 0 W", "待机")
        case .grid:
            let g = data.grid ?? 0
            let direction = abs(g) < SolarData.gridDeadband ? "正常" : (g > 0 ? "取电" : "馈电")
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

                BatteryGlyph(soc: data.soc, charging: data.isCharging)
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
        if data.isCharging { return "充电 \(Fmt.watt(data.charge))" }
        if data.isDischarging { return "放电 \(Fmt.watt(data.discharge))" }
        return "待机 0 W"
    }

    private var batterySubline: String {
        if data.isCharging { return "能量流入" }
        if data.isDischarging { return "能量流出" }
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

    // 取数全部在 TelemetryStore：这里不再有轮询、重试、门闸，本视图只做投影。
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
                buoy("光伏板", Fmt.watt(data.pv1), 0.807, 0.061, w: w, h: h)
                loadBubble(Fmt.watt(data.load), 0.688, 0.378, w: w, h: h)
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
        if abs(g) < SolarData.gridDeadband { return "0 W" }
        return Fmt.watt(data.grid)
    }
    // 电池：充电正 / 放电负
    private var batteryText: String {
        if data.isCharging, let c = data.charge { return "+\(Fmt.watt(c))" }
        if data.isDischarging, let d = data.discharge { return "-\(Fmt.watt(d))" }
        return "0 W"
    }

    private var loadOn: Bool { (data.load ?? 0) > 20 }
    private var gridOn: Bool { abs(data.grid ?? 0) > SolarData.gridDeadband }
    private var gridExporting: Bool { (data.grid ?? 0) < -SolarData.gridDeadband }
    private var battOn: Bool {
        (data.charge ?? 0) > 20 || (data.discharge ?? 0) > 20
    }
    private var batteryDischarging: Bool {
        (data.discharge ?? 0) > 20 && data.isDischarging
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

    /// 住宅负载：雷凌原版白底圆角气泡（浅底 + 深色字）
    private func loadBubble(_ value: String, _ xf: CGFloat, _ yf: CGFloat,
                            w: CGFloat, h: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text("住宅负载")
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
            // A 逆变器 → 住宅负载
            Seg(ny: 0.4597, nx0: 0.5523, nx1: 0.7189, blen: 0.0568, speed: 0.0605, on: loadOn, rev: false),
            // B 市电电表 ↔ 逆变器（取电向右，馈电向左）
            Seg(ny: 0.5370, nx0: 0.1847, nx1: 0.4279, blen: 0.0820, speed: 0.0995, on: gridOn, rev: gridRev),
            // C 逆变器 ↔ 电池（充电向右，放电向左）
            Seg(ny: 0.7182, nx0: 0.5126, nx1: 0.6802, blen: 0.0658, speed: 0.0788, on: battOn, rev: battRev),
        ]
    }

    /// 三条流全部静止时暂停逐帧刷新（夜间/待机不再白烧 30fps）
    private var anyFlowOn: Bool { loadOn || gridOn || battOn }

    var body: some View {
        let imgH = w * 905.0 / 1110.0
        let imgTop = (h - imgH) / 2
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !anyFlowOn)) { ctx in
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
                    Text("已发").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.dailyPv))
                        .foregroundStyle(.white)
                        .fontWeight(.semibold)
                    Text("预计").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastToday))
                        .foregroundStyle(.white)
                        .fontWeight(.semibold)
                    Text("剩余").foregroundStyle(Palette.dim)
                    Text(Fmt.kwh(data.forecastRemaining))
                        .foregroundStyle(.white)
                        .fontWeight(.semibold)
                }
                .font(.system(size: 13))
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
    var store: TelemetryStore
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
                        DiagnosticsView(baseURL: haURL, token: haToken, store: store)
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
