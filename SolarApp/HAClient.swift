import Foundation

// MARK: - 实体配置

enum SolarConfig {
    static let defaultBaseURL = "http://192.168.1.100:8123"
    static let defaultPanelURL = "http://192.168.1.100:8123/solar-board/solar"

    static let prefix = "sensor.guang_fu_ben_di_wang_guan_"

    /// P1 网关成帧实体：一条 text_sensor 状态 = 一整帧 JSON（seq/skew/partial + 主界面网关字段）
    static let snapshotEntity = "sensor.guang_fu_ben_di_wang_guan_solar_snapshot"

    /// 不走网关的字段（Forecast.Solar 预测 / 天气 / 太阳）：快照路径下单独用一次小模板取，不参与一致性门闸
    /// 预测源 2026-12-20 从 Solcast 换成 Forecast.Solar（HA 里按 9×660W=5.94kWp、倾角 15°、方位 220° 重配）
    static let externalEntities: [String] = [
        "sensor.energy_production_today",
        "sensor.energy_production_today_remaining",
        "sensor.energy_production_tomorrow",
        "weather.forecast_wo_de_jia",
        "sun.sun",
    ]

    /// 主界面一次取回（顺序即解析下标，勿随意调整）
    static let mainEntities: [String] = [
        prefix + "pv1_power",                          // 0
        prefix + "pv1_voltage",                        // 1
        prefix + "pv1_current",                        // 2
        prefix + "pv_total_power",                     // 3
        prefix + "load_power",                         // 4
        prefix + "bms_soc",                            // 5
        prefix + "battery_charge_power",               // 6
        prefix + "battery_discharge_power",            // 7
        prefix + "grid_power_raw",                     // 8
        prefix + "daily_battery_charge_energy",        // 9
        prefix + "daily_battery_discharge_energy",     // 10
        prefix + "daily_pv_energy",                    // 11
        prefix + "total_pv_energy",                    // 12
        "sensor.energy_production_today",                        // 13  Forecast.Solar（5.94kWp/15°/220°）
        "sensor.energy_production_today_remaining",              // 14
        "sensor.energy_production_tomorrow",                     // 15
        "weather.forecast_wo_de_jia",                            // 16
        prefix + "inverter_temperature",               // 17
        prefix + "inverter_status_raw",                // 18
        prefix + "inverter_warning_code_raw",          // 19
        "sun.sun",                                     // 20（夜间判定，与面板同源）
        // 21：未来数小时天气状况，用于「预计多久有雨」
        "raw:" + SolarConfig.forecastConditionsRaw,
        // 22~24：并入主模板，避免开屏时并发额外连接（夜间 Wi-Fi 唤醒会超时）
        SolarConfig.chargingSwitch,
        SolarConfig.dischargingSwitch,
        SolarConfig.capacityEntity,
    ]

    /// 电池控制相关实体（固定命名，主模板一次取回）
    static let chargingSwitch = "switch.guang_fu_ben_di_wang_guan_bms_charging"
    static let dischargingSwitch = "switch.guang_fu_ben_di_wang_guan_bms_discharging"
    static let capacityEntity = "number.guang_fu_ben_di_wang_guan_bms_total_battery_capacity"

    /// 取天气实体的逐时预报状况（缺失时返回空串，前端自动隐藏该文案）
    static let forecastConditionsRaw =
        "{% set f = state_attr('weather.forecast_wo_de_jia','forecast') %}{{ (f[:4] | map(attribute='condition') | join(',')) if f else '' }}"

    static func template(_ ids: [String]) -> String {
        ids.map { id in
            // raw: 前缀是完整模板语句，不能再包 {{ }}，否则形成 {{ {% ... %} }} 导致 HA 返回 400
            id.hasPrefix("raw:") ? String(id.dropFirst(4)) : "{{ states('\(id)') }}"
        }.joined(separator: "|")
    }

    /// 带时间戳的模板：每个条目输出两段「值|last_updated 秒」，raw 条目的时间戳固定为 -1。
    /// 时间戳直接进响应体，App 才能知道每个字段是几秒前变化的（不用再发第二个请求）。
    /// 缺失实体写成 `is not none` 判空（`is defined` 对 None 仍为真，会报 UndefinedError）。
    static func timedTemplate(_ ids: [String]) -> String {
        ids.map { id in
            if id.hasPrefix("raw:") {
                return String(id.dropFirst(4)) + "|-1"
            }
            return "{{ states('\(id)') }}|{{ states['\(id)'].last_updated.timestamp() if states['\(id)'] is not none else 0 }}"
        }.joined(separator: "|")
    }
}

// MARK: - 错误

enum HAError: LocalizedError {
    case notConfigured
    case badURL
    case unauthorized
    case http(Int)
    case badBody
    case emptyResponse
    case unexpectedBody(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "还没有配置 HA 地址和令牌"
        case .badURL:        return "HA 地址格式不对（IPv6 要带方括号）"
        case .unauthorized:  return "令牌无效或已过期（401）"
        case .http(let c):   return "HA 返回 HTTP \(c)"
        case .badBody:       return "返回内容无法解析"
        case .emptyResponse: return "HA 返回了空内容，检查地址是否正确"
        case .unexpectedBody(let s): return "返回内容异常：\(s)"
        }
    }

    /// 统一把底层错误转成中文可读文案，绝不把 NSURLErrorDomain 之类的原始串抛给用户
    static func describe(_ error: Error) -> String {
        if let e = error as? HAError {
            return e.errorDescription ?? "读取失败"
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut:              return "连接超时，HA 没有响应"
            case NSURLErrorCannotConnectToHost:   return "无法连接到 HA，检查地址与端口"
            case NSURLErrorCannotFindHost:        return "找不到主机，域名解析失败"
            case NSURLErrorNetworkConnectionLost: return "网络中断，正在重连"
            case NSURLErrorNotConnectedToInternet: return "设备未联网"
            case NSURLErrorCancelled:             return "请求已取消"
            default:                              return "网络请求失败（\(ns.code)）"
            }
        }
        if ns.domain.contains("Network") || ns.domain.contains("NWError") {
            return "网络连接失败，检查 HA 地址与局域网"
        }
        return "读取失败"
    }
}

// MARK: - 数值合理性

/// 网关偶发返回 uint32 越界值（例如电池充电功率 429,496,544 W），
/// 这里按物理量程做兜底，超范围一律视为无效值（显示 --），与面板 POWER_LIMITS 同思路。
enum Sanity {
    static func check(_ value: Double, unit: String) -> Double? {
        guard value.isFinite else { return nil }
        switch unit {
        case "W":            return abs(value) <= 30_000 ? value : nil
        case "V":            return (0...1_000).contains(value) ? value : nil
        case "A":            return abs(value) <= 500 ? value : nil
        case "%":            return (0...100).contains(value) ? value : nil
        case "°C":           return (-50...150).contains(value) ? value : nil
        case "kWh":          return (0...10_000_000).contains(value) ? value : nil
        case "Ah":           return (0...100_000).contains(value) ? value : nil
        case "次":           return (0...1_000_000).contains(value) ? value : nil
        default:             return abs(value) <= 10_000_000 ? value : nil
        }
    }
}

// MARK: - 天气

/// 只描述天气本身；昼夜是独立维度（SolarData.isNight），不参与天气判定
enum WeatherKind: String, CaseIterable {
    case sunny, cloudy, rain, snow, thunderstorm

    var imageName: String {
        switch self {
        case .sunny:  return "WeatherSunny"
        case .cloudy: return "WeatherCloudy"
        case .rain:   return "WeatherRain"
        case .snow:   return "WeatherCloudy"
        case .thunderstorm: return "WeatherRain"
        }
    }

    /// 白天符号
    var symbol: String {
        switch self {
        case .sunny:  return "sun.max.fill"
        case .cloudy: return "cloud.fill"
        case .rain:   return "cloud.rain.fill"
        case .snow:   return "cloud.snow.fill"
        case .thunderstorm: return "cloud.bolt.rain.fill"
        }
    }

    /// 夜间符号：天气不变，只换图标形态
    var nightSymbol: String {
        switch self {
        case .sunny:  return "moon.stars.fill"
        case .cloudy: return "cloud.moon.fill"
        case .rain:   return "cloud.moon.rain.fill"
        case .snow:   return "snowflake"
        case .thunderstorm: return "cloud.moon.bolt.fill"
        }
    }

    var label: String {
        switch self {
        case .sunny:  return "晴"
        case .cloudy: return "多云"
        case .rain:   return "有雨"
        case .snow:   return "有雪"
        case .thunderstorm: return "雷雨"
        }
    }

    static func from(_ raw: String) -> WeatherKind {
        let s = raw.lowercased()
        // 雪单独一类：图标用雪花，背景沿用多云（无独立雪景素材）
        if s.contains("snow") || s.contains("hail") { return .snow }
        // 雷雨优先：闪电/雷暴/风暴单独一类，避免被 rain 吞掉
        if s.contains("lightning") || s.contains("thunder") || s.contains("storm") {
            return .thunderstorm
        }
        if s.contains("rain") || s.contains("pouring") {
            return .rain
        }
        if s.contains("sunny") || s.contains("clear") {
            return .sunny
        }
        return .cloudy
    }
}

// MARK: - 设备类型

enum DeviceKind: String, CaseIterable, Identifiable, Hashable {
    case pv1, inverter, battery, grid, load

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pv1:      return "PV1"
        case .inverter: return "逆变器"
        case .battery:  return "储能电池"
        case .grid:     return "市电"
        case .load:     return "住宅负载"
        }
    }

    /// 与 HA 面板完全一致的图标
    var icon: HAIcon {
        switch self {
        case .pv1:      return .solar
        case .inverter: return .inverter
        case .battery:  return .battery
        case .grid:     return .grid
        case .load:     return .home
        }
    }

    var kicker: String {
        switch self {
        case .pv1:      return "PV ARRAY · LIVE"
        case .inverter: return "INVERTER · LIVE"
        case .battery:  return "ENERGY STORAGE · LIVE"
        case .grid:     return "GRID · LIVE"
        case .load:     return "HOME LOAD · LIVE"
        }
    }

    var desc: String {
        switch self {
        case .pv1:      return "光伏组串实时输出与发电累计"
        case .inverter: return "逆变器输出、温度与运行状态"
        case .battery:  return "实时运行与电池管理状态"
        case .grid:     return "市电功率与流向"
        case .load:     return "住宅当前用电与累计用电"
        }
    }

    struct Field {
        let label: String
        let entity: String
        let unit: String
        let digits: Int
        /// 值为 on/off 这类文本时的映射
        var textMap: [String: String] = [:]
        /// 实体在现场不存在时的静态文案（例如 PV2「未接入」）
        var missingText: String? = nil
        /// 主实体缺失或不可用时，改从该实体派生（与 HA 面板 fallback 同源）
        var deriveFrom: String? = nil
        var derive: Derive = .none
        /// 数值为 0 时改显示的文字（例如告警码「无」）
        var zeroText: String? = nil
        /// 符号规则：chargePositive = 充电显示正、放电显示负（不依赖实体原始符号约定）
        var signMode: SignMode = .none

        enum SignMode {
            case none
            case chargePositive
        }

        enum Derive {
            case none
            /// 原样取备用实体的值
            case fallback
            /// 正数部分（购电）
            case importPower
            /// 负数部分的绝对值（馈网）
            case exportPower
        }
    }

    struct FieldGroup {
        let title: String
        let fields: [Field]
    }

    /// 与 HA 面板 `_detailDialog` / `_batteryDialog` 的字段顺序保持一致
    var groups: [FieldGroup] {
        let p = SolarConfig.prefix
        switch self {
        case .pv1:
            return [FieldGroup(title: "实时运行", fields: [
                .init(label: "PV1 功率", entity: p + "pv1_power", unit: "W", digits: 0),
                .init(label: "PV1 电压", entity: p + "pv1_voltage", unit: "V", digits: 1),
                .init(label: "PV1 电流", entity: p + "pv1_current", unit: "A", digits: 2),
                .init(label: "PV2", entity: p + "pv2_power", unit: "W", digits: 0, missingText: "未接入"),
                .init(label: "今日发电", entity: p + "daily_pv_energy", unit: "kWh", digits: 2),
                .init(label: "总发电", entity: p + "total_pv_energy", unit: "kWh", digits: 2),
            ])]

        case .inverter:
            return [FieldGroup(title: "实时运行", fields: [
                // 与面板 _inverterPowerKey() 一致：有 inverter_output_power 用它，否则退回 load_power
                .init(label: "输出 / 负载", entity: p + "inverter_output_power", unit: "W", digits: 0,
                      deriveFrom: p + "load_power", derive: .fallback),
                .init(label: "逆变器温度", entity: p + "inverter_temperature", unit: "°C", digits: 1),
                .init(label: "Bus1 内部电压", entity: p + "bus1_voltage", unit: "V", digits: 1),
                // 现场只有一个码寄存器，故障通道未接线；面板同样不显示该行
                .init(label: "主告警", entity: p + "inverter_warning_code_raw", unit: "", digits: 0,
                      zeroText: "无"),
            ])]

        case .grid:
            return [FieldGroup(title: "实时运行", fields: [
                // 现场无 grid_import_power / grid_export_power，与面板一致从 grid_power_raw 拆分
                .init(label: "当前购电", entity: p + "grid_import_power", unit: "W", digits: 0,
                      deriveFrom: p + "grid_power_raw", derive: .importPower),
                .init(label: "当前馈网", entity: p + "grid_export_power", unit: "W", digits: 0,
                      deriveFrom: p + "grid_power_raw", derive: .exportPower),
                .init(label: "实时功率（原始）", entity: p + "grid_power_raw", unit: "W", digits: 0),
                .init(label: "今日购电", entity: p + "daily_grid_import_energy", unit: "kWh", digits: 2),
            ])]

        case .load:
            return [FieldGroup(title: "实时运行", fields: [
                .init(label: "当前负载", entity: p + "load_power", unit: "W", digits: 0),
                .init(label: "今日用电", entity: p + "daily_load_energy", unit: "kWh", digits: 2),
            ])]

        case .battery:
            return [
                FieldGroup(title: "逆变器数据", fields: [
                    .init(label: "SOC", entity: p + "bms_soc", unit: "%", digits: 0),
                    .init(label: "充电功率", entity: p + "battery_charge_power", unit: "W", digits: 0),
                    .init(label: "放电功率", entity: p + "battery_discharge_power", unit: "W", digits: 0),
                    .init(label: "电压", entity: p + "battery_voltage", unit: "V", digits: 2),
                    .init(label: "电流", entity: p + "battery_current", unit: "A", digits: 2,
                          signMode: .chargePositive),
                    .init(label: "温度", entity: p + "battery_temperature", unit: "°C", digits: 1),
                    .init(label: "BMS 剩余容量", entity: p + "bms_remaining_capacity", unit: "Ah", digits: 2),
                ]),
                FieldGroup(title: "BMS 数据", fields: [
                    .init(label: "SOC", entity: p + "bms_soc", unit: "%", digits: 0),
                    .init(label: "总压", entity: p + "bms_pack_voltage", unit: "V", digits: 2),
                    .init(label: "电流", entity: p + "bms_current", unit: "A", digits: 2,
                          signMode: .chargePositive),
                    .init(label: "温度", entity: p + "bms_temperature_1", unit: "°C", digits: 1),
                    .init(label: "剩余容量", entity: p + "bms_remaining_capacity", unit: "Ah", digits: 1),
                    .init(label: "标称容量", entity: p + "bms_nominal_capacity", unit: "Ah", digits: 1),
                    .init(label: "循环次数", entity: p + "bms_cycle_count", unit: "次", digits: 0),
                    .init(label: "最高单体", entity: p + "bms_cell_max_voltage", unit: "V", digits: 3),
                    .init(label: "最低单体", entity: p + "bms_cell_min_voltage", unit: "V", digits: 3),
                    .init(label: "压差", entity: p + "bms_cell_delta_voltage", unit: "V", digits: 3),
                    .init(label: "均衡", entity: "binary_sensor.guang_fu_ben_di_wang_guan_bms_balancing",
                          unit: "", digits: 0,
                          textMap: ["on": "均衡中", "off": "未均衡"]),
                    .init(label: "告警", entity: p + "bms_errors", unit: "", digits: 0, missingText: "无告警"),
                ]),
            ]
        }
    }

    var cellEntities: [String] {
        guard self == .battery else { return [] }
        return (1...16).map {
            String(format: "sensor.guang_fu_ben_di_wang_guan_bms_cell_voltage_%02d", $0)
        }
    }
}

// MARK: - 主数据

struct SolarData: Equatable {
    var pv1: Double?
    var pv1Voltage: Double?
    var pv1Current: Double?
    var pvTotal: Double?
    var load: Double?
    var soc: Double?
    var charge: Double?
    var discharge: Double?
    var grid: Double?
    var dailyCharge: Double?
    var dailyDischarge: Double?
    var dailyPv: Double?
    var totalPv: Double?
    var forecastToday: Double?
    var forecastRemaining: Double?
    var forecastTomorrow: Double?
    var weatherRaw: String
    var inverterTemp: Double?
    var inverterStatus: String
    var warningCode: String
    var sunState: String
    var forecastConditions: String
    var rawPreview: String
    /// 这一帧的读取时刻（真实请求返回时刻；缓存命中时是写入缓存的时刻，不是解析时刻）
    var updatedAt: Date
    // 主模板顺带取回，卡片不再单独发请求
    var bmsCharging: Bool? = nil
    var bmsDischarging: Bool? = nil
    var capacityAh: Double? = nil
    /// 关键功率字段各自的最后变化时刻（HA last_updated）
    var fastAt: [String: Date] = [:]
    /// 关键功率字段的最大时间偏斜（只统计最近 9 秒内刚变化过的字段；未变化的字段不参与）
    var fastSkew: TimeInterval? = nil
    // ── 网关成帧（P1 快照）字段；模板兼容路径下保持默认值 ──
    /// 网关快照帧序号（-1 = 模板兼容路径）
    var seq: Int = -1
    /// 网关本轮四段未采齐
    var partial: Bool = false
    /// 网关自报的帧内偏斜（四段最先/最后到达的毫秒差）
    var skewMS: Int = 0
    /// 网关成帧在 HA 的提交时刻（/api/states 的 last_updated）
    var frameAt: Date? = nil
    /// 外部字段（Solcast 预测 / 天气 / 太阳）这一帧是否取到；false 时 Store 沿用上一帧的值
    var externalsLoaded: Bool = true

    /// 只有网关快照帧才带 seq（≥0）；模板兼容路径为 -1
    var isGatewayFrame: Bool { seq >= 0 }

    /// 外部字段这一次没取到时沿用上一帧，避免标题栏与天气背景闪 "--"
    func fillingExternals(from old: SolarData) -> SolarData {
        guard !externalsLoaded else { return self }
        var copy = self
        copy.forecastToday = old.forecastToday
        copy.forecastRemaining = old.forecastRemaining
        copy.forecastTomorrow = old.forecastTomorrow
        copy.weatherRaw = old.weatherRaw
        copy.sunState = old.sunState
        copy.externalsLoaded = true
        return copy
    }

    var weather: WeatherKind { WeatherKind.from(weatherRaw) }

    /// 与面板一致的降雨预报文案；取不到逐时预报时返回 nil，前端不显示
    var rainSoonText: String? {
        let items = forecastConditions
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard !items.isEmpty else { return nil }

        func isWet(_ c: String) -> Bool {
            c.contains("rain") || c.contains("pouring") || c.contains("lightning")
                || c.contains("snow") || c.contains("hail") || c.contains("shower")
        }

        if let idx = items.firstIndex(where: isWet) {
            return idx == 0 ? "即将有雨" : "约 \(idx + 1) 小时后有雨"
        }
        return "未来 \(min(items.count, 3)) 小时无雨"
    }

    /// 与 HA 面板一致：优先 sun.sun，取不到时用本地时间兜底
    var isNight: Bool {
        let s = sunState.lowercased()
        if s == "below_horizon" { return true }
        if s == "above_horizon" { return false }
        let hour = Calendar.current.component(.hour, from: Date())
        return hour < 6 || hour >= 18
    }

    // MARK: 派生口径（全 App 唯一算术入口，View 不得再自行判断充放/购馈）

    var batteryPower: Double? {
        guard charge != nil || discharge != nil else { return nil }
        return (charge ?? 0) - (discharge ?? 0)
    }

    /// 充电中：充电通道为正、放电通道不为正（互斥，与 HA 面板 _derivedState 同口径）
    var isCharging: Bool { (charge ?? 0) > 0 && (discharge ?? 0) <= 0 }
    /// 放电中：放电通道为正、充电通道不为正
    var isDischarging: Bool { (discharge ?? 0) > 0 && (charge ?? 0) <= 0 }

    /// 购电 / 馈电拆分：市电净功率正值取电、负值馈电
    var gridImport: Double? { grid.map { max($0, 0) } }
    var gridExport: Double? { grid.map { max(-$0, 0) } }

    /// 购电/馈电方向判定死区（W）：小于该值视作待机，不算取电也不算馈电
    static let gridDeadband: Double = 50

    /// 能量平衡残差（W）= 供给 − 需求 = pv1 + 购电 + 放电 − 负载 − 充电 − 馈电。
    /// 只认 PV1：实测 pv_total_power 恒比 PV1 高约 292W 且不流过任何支路，不能进平衡表。
    /// 任一核心字段缺失时返回 nil（不做猜测）。
    var residual: Double? {
        guard let pv = pv1, let l = load, let g = grid else { return nil }
        return pv + max(g, 0) + (discharge ?? 0) - (l + (charge ?? 0) + max(-g, 0))
    }

    /// 残差容差：固定 120W 起步，负载越大按 8% 放宽（CT/采样误差随负载放大）
    var balanceTolerance: Double { max(120, 0.08 * (load ?? 0)) }

    var isEmptyReading: Bool {
        pv1 == nil && load == nil && soc == nil && dailyPv == nil && forecastToday == nil
    }

    var forecastProgress: Double? {
        guard let f = forecastToday, f > 1, let d = dailyPv else { return nil }
        return min(max(d / f, 0), 1)
    }

    /// 只有真值变化的字段参与比较：读取时刻（updatedAt）与原始串预览不算差异
    static func == (lhs: SolarData, rhs: SolarData) -> Bool {
        lhs.pv1 == rhs.pv1 && lhs.pv1Voltage == rhs.pv1Voltage && lhs.pv1Current == rhs.pv1Current
            && lhs.pvTotal == rhs.pvTotal && lhs.load == rhs.load && lhs.soc == rhs.soc
            && lhs.charge == rhs.charge && lhs.discharge == rhs.discharge && lhs.grid == rhs.grid
            && lhs.dailyCharge == rhs.dailyCharge && lhs.dailyDischarge == rhs.dailyDischarge
            && lhs.dailyPv == rhs.dailyPv && lhs.totalPv == rhs.totalPv
            && lhs.forecastToday == rhs.forecastToday && lhs.forecastRemaining == rhs.forecastRemaining
            && lhs.forecastTomorrow == rhs.forecastTomorrow && lhs.weatherRaw == rhs.weatherRaw
            && lhs.inverterTemp == rhs.inverterTemp && lhs.inverterStatus == rhs.inverterStatus
            && lhs.warningCode == rhs.warningCode && lhs.sunState == rhs.sunState
            && lhs.forecastConditions == rhs.forecastConditions
            && lhs.bmsCharging == rhs.bmsCharging && lhs.bmsDischarging == rhs.bmsDischarging
            && lhs.capacityAh == rhs.capacityAh && lhs.fastAt == rhs.fastAt && lhs.fastSkew == rhs.fastSkew
            && lhs.seq == rhs.seq && lhs.partial == rhs.partial && lhs.skewMS == rhs.skewMS
            && lhs.frameAt == rhs.frameAt
    }

    /// 解析带时间戳的主模板：每实体两段「值|last_updated 秒」，raw 条目第二段为 -1
    static func parse(_ text: String, fetchedAt: Date = Date()) -> SolarData {
        let parts = text
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        // 每个实体占两段：下标 i 的值在 2i，时间戳在 2i+1
        func rawAt(_ i: Int) -> String {
            let k = i * 2
            guard k < parts.count else { return "" }
            return parts[k]
        }
        func num(_ i: Int) -> Double? {
            let raw = rawAt(i)
            guard raw != "unknown", raw != "unavailable", raw != "None", !raw.isEmpty else { return nil }
            return Double(raw)
        }
        func str(_ i: Int) -> String {
            let raw = rawAt(i)
            return (raw == "unknown" || raw == "unavailable") ? "" : raw
        }
        // 按物理量程过滤越界值
        func meter(_ i: Int, _ unit: String) -> Double? {
            num(i).flatMap { Sanity.check($0, unit: unit) }
        }
        // 第 i 个实体的最后变化时刻（HA last_updated）；缺失或 raw 条目返回 nil
        func stamp(_ i: Int) -> Date? {
            let k = i * 2 + 1
            guard k < parts.count, let t = Double(parts[k]), t > 0 else { return nil }
            return Date(timeIntervalSince1970: t)
        }

        let preview = text.count > 120 ? String(text.prefix(120)) + "…" : text

        func flag(_ i: Int) -> Bool? {
            guard i * 2 < parts.count else { return nil }
            let raw = rawAt(i).lowercased()
            if raw == "on" || raw == "true" { return true }
            if raw == "off" || raw == "false" { return false }
            return nil
        }

        // ④ PV 电压交叉校验：Modbus 偶发把电池电压写进 PV 电压寄存器（约 53V），
        // 而 PV 组串正常在 200~400V。低电压 + 有功率 = 误读，按无效处理。
        var pv1Voltage = meter(1, "V")
        let pv1Power = meter(0, "W")
        if let v = pv1Voltage, let p = pv1Power, v < 100, p > 50 {
            pv1Voltage = nil
        }

        // 关键功率字段：pv1(0) / grid(8) / load(4) / charge(6) / discharge(7)
        var fastAt: [String: Date] = [:]
        for (name, idx) in [("pv1", 0), ("grid", 8), ("load", 4), ("charge", 6), ("discharge", 7)] {
            if let t = stamp(idx) { fastAt[name] = t }
        }
        // 偏斜只量「刚变化过的字段」：没变化的字段 last_updated 会停在几分钟前，
        // 那是值稳定，不是撕裂，不能拿来拉大偏斜。
        var fastSkew: TimeInterval? = nil
        if let newest = fastAt.values.max() {
            let recent = fastAt.values
                .filter { newest.timeIntervalSince($0) <= 9 }
                .map { $0.timeIntervalSince1970 }
            if recent.count >= 2, let lo = recent.min(), let hi = recent.max() {
                fastSkew = hi - lo
            }
        }

        return SolarData(
            pv1: meter(0, "W"),
            pv1Voltage: pv1Voltage,
            pv1Current: meter(2, "A"),
            pvTotal: meter(3, "W"),
            load: meter(4, "W"),
            soc: meter(5, "%"),
            charge: meter(6, "W"),
            discharge: meter(7, "W"),
            grid: meter(8, "W"),
            dailyCharge: meter(9, "kWh"),
            dailyDischarge: meter(10, "kWh"),
            dailyPv: meter(11, "kWh"),
            totalPv: meter(12, "kWh"),
            forecastToday: meter(13, "kWh"),
            forecastRemaining: meter(14, "kWh"),
            forecastTomorrow: meter(15, "kWh"),
            weatherRaw: str(16),
            inverterTemp: meter(17, "°C"),
            inverterStatus: str(18),
            warningCode: str(19),
            sunState: str(20),
            forecastConditions: str(21),
            rawPreview: preview,
            updatedAt: fetchedAt,
            bmsCharging: flag(22),
            bmsDischarging: flag(23),
            capacityAh: meter(24, "Ah"),
            fastAt: fastAt,
            fastSkew: fastSkew
        )
    }

    /// 合并外部取回的降雨预报（10 分钟一次，与主轮询解耦）
    func withForecastConditions(_ conditions: String) -> SolarData {
        var copy = self
        copy.forecastConditions = conditions
        return copy
    }

    static let empty = SolarData(
        pv1: nil, pv1Voltage: nil, pv1Current: nil, pvTotal: nil, load: nil,
        soc: nil, charge: nil, discharge: nil, grid: nil,
        dailyCharge: nil, dailyDischarge: nil, dailyPv: nil, totalPv: nil,
        forecastToday: nil, forecastRemaining: nil, forecastTomorrow: nil,
        weatherRaw: "", inverterTemp: nil, inverterStatus: "", warningCode: "",
        sunState: "", forecastConditions: "",
        rawPreview: "", updatedAt: Date(timeIntervalSince1970: 0)
    )
}

// MARK: - 详情数据

struct DetailSection: Identifiable, Equatable {
    let id = UUID()
    let title: String
    var fields: [(String, String)]

    static func == (lhs: DetailSection, rhs: DetailSection) -> Bool {
        lhs.title == rhs.title
            && lhs.fields.map { $0.0 + $0.1 } == rhs.fields.map { $0.0 + $0.1 }
    }
}

struct DeviceDetail: Equatable {
    var sections: [DetailSection] = []
    var cells: [Double] = []
    var note: String?
    /// 本页各字段最后一次变化的时刻（取最大 last_updated）
    var sampledAt: Date = Date(timeIntervalSince1970: 0)
    /// 关键功率字段的时间偏斜（详情页只展示，不做门闸）
    var fastSkew: TimeInterval? = nil

    static func == (lhs: DeviceDetail, rhs: DeviceDetail) -> Bool {
        lhs.sections == rhs.sections && lhs.cells == rhs.cells && lhs.sampledAt == rhs.sampledAt
    }
}

// MARK: - 客户端

struct HAClient {
    let baseURL: String
    let token: String

    static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func postTemplate(_ ids: [String]) async throws -> String {
        try await postRawTemplate(SolarConfig.timedTemplate(ids))
    }

    /// 用任意 Jinja 模板调 /api/template。模板须是完整语句，不能再包 {{ }}。
    private func postRawTemplate(_ template: String) async throws -> String {
        guard !baseURL.isEmpty, !token.isEmpty else { throw HAError.notConfigured }
        let base = HAClient.normalize(baseURL)
        guard !base.isEmpty, let url = URL(string: base + "/api/template") else { throw HAError.badURL }

        let body = try JSONSerialization.data(
            withJSONObject: ["template": template]
        )
        let headers = [
            "Authorization": "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "SolarApp/1.0",
        ]

        // 走 Network.framework，避开 ATS 对明文 HTTP 的拦截
        let (status, data) = try await HTTPClient.post(url: url, headers: headers, body: body)

        if status == 401 { throw HAError.unauthorized }
        guard (200..<300).contains(status) else { throw HAError.http(status) }

        let text: String
        if let decoded = try? JSONDecoder().decode(String.self, from: data) {
            text = decoded
        } else if let raw = String(data: data, encoding: .utf8) {
            text = raw
        } else {
            throw HAError.badBody
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw HAError.emptyResponse }
        return trimmed
    }

    // MARK: - 启动缓存（Codable 整帧缓存，快照路径与模板路径共用）

    private static let solarCacheKey = "solar.frame.v3"

    private static func saveCache(_ frame: SolarData) {
        guard !frame.isEmptyReading, let data = try? JSONEncoder().encode(CachedSolar(frame)) else { return }
        UserDefaults.standard.set(data, forKey: solarCacheKey)
    }

    /// 上次成功取到的整帧：冷启动时先渲染，避免等网络期间界面空白。
    /// updatedAt 保留写入时的真实读取时刻（不是解出缓存的时刻）。
    static func cachedSolar() -> SolarData? {
        guard let data = UserDefaults.standard.data(forKey: solarCacheKey),
              let cached = try? JSONDecoder().decode(CachedSolar.self, from: data) else { return nil }
        let frame = cached.solar()
        return frame.isEmptyReading ? nil : frame
    }

    /// 主取数入口：优先读网关成帧实体（P1 快照）；该实体不存在/未就绪时退回模板兼容路径。
    func fetchSolar() async throws -> SolarData {
        let now = Date()
        if let frame = try await fetchSnapshotFrame(fetchedAt: now) {
            Self.saveCache(frame)
            return frame
        }
        return try await fetchLegacySolar(fetchedAt: now)
    }

    /// 读 sensor..._solar_snapshot：一条 HA 状态 = 一整帧 JSON。
    /// 返回 nil 表示实体不存在或还是 unknown（例如固件未升级）→ 调用方走模板兼容路径。
    private func fetchSnapshotFrame(fetchedAt: Date) async throws -> SolarData? {
        guard !baseURL.isEmpty, !token.isEmpty else { throw HAError.notConfigured }
        let base = HAClient.normalize(baseURL)
        guard let url = URL(string: base + "/api/states/" + SolarConfig.snapshotEntity) else { throw HAError.badURL }
        let headers = [
            "Authorization": "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Accept": "application/json",
            "User-Agent": "SolarApp/1.0",
        ]
        let (status, data) = try await HTTPClient.get(url: url, headers: headers, timeout: 6)
        if status == 401 { throw HAError.unauthorized }
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw HAError.http(status) }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let stateStr = obj["state"] as? String,
              let frameDate = HAClient.parseHAStamp(obj["last_updated"] as? String) else { return nil }
        let trimmed = stateStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != "unknown", trimmed != "unavailable", !trimmed.isEmpty,
              let frameData = trimmed.data(using: .utf8),
              let d = (try? JSONSerialization.jsonObject(with: frameData)) as? [String: Any] else { return nil }

        // 紧凑键（固件 P2 终版，HA state 上限 255 字符）：
        //   s/k/p   seq / skew_ms / partial(0|1)
        //   v1 pt g l c d   pv1 / pv_total / grid / load / chg / dis（整数 W）
        //   vv va soc it is w   pv1_v / pv1_a / soc / inv_temp / inv_status / warn
        //   dp tp dc dd cap   daily_pv / total_pv / daily_chg / daily_dis / cap
        //   cs ds   充/放电开关（1|0）
        // 同时兼容旧长键（v1 帧或手写调试数据）。
        func number(_ raw: Any?) -> NSNumber? {
            guard let raw, !(raw is NSNull) else { return nil }
            if let n = raw as? NSNumber { return n }
            if let s = raw as? String, let v = Double(s) { return NSNumber(value: v) }
            return nil
        }
        func num(_ keys: [String], _ unit: String? = nil) -> Double? {
            var raw: Any?
            for k in keys where d[k] != nil { raw = d[k]; break }
            guard let n = number(raw)?.doubleValue else { return nil }
            if let unit { return Sanity.check(n, unit: unit) }
            return n
        }
        func flag(_ keys: [String]) -> Bool? {
            for k in keys {
                guard let raw = d[k], !(raw is NSNull) else { continue }
                if let n = raw as? NSNumber { return n.doubleValue != 0 }
                if let s = (raw as? String)?.lowercased() {
                    if s == "on" || s == "true" || s == "1" { return true }
                    if s == "off" || s == "false" || s == "0" { return false }
                }
            }
            return nil
        }

        guard let seq = number(d["s"] ?? d["seq"])?.intValue else { return nil }

        // 与 parse 同一条交叉校验：电池电压偶发串进 PV 电压寄存器（<100V 却有大功率 ⇒ 判无效）
        let pv1Power = num(["v1", "pv1"], "W")
        var pv1Voltage = num(["vv", "pv1_v"], "V")
        if let v = pv1Voltage, let p = pv1Power, v < 100, p > 50 { pv1Voltage = nil }

        var snap = SolarData.empty
        snap.pv1 = pv1Power
        snap.pv1Voltage = pv1Voltage
        snap.pv1Current = num(["va", "pv1_a"], "A")
        snap.pvTotal = num(["pt", "pv_total"], "W")
        snap.load = num(["l", "load"], "W")
        snap.soc = num(["soc"], "%")
        snap.charge = num(["c", "chg"], "W")
        snap.discharge = num(["d", "dis"], "W")
        snap.grid = num(["g", "grid"], "W")
        snap.dailyCharge = num(["dc", "daily_chg"], "kWh")
        snap.dailyDischarge = num(["dd", "daily_dis"], "kWh")
        snap.dailyPv = num(["dp", "daily_pv"], "kWh")
        snap.totalPv = num(["tp", "total_pv"], "kWh")
        snap.inverterTemp = num(["it", "inv_temp"], "°C")
        snap.inverterStatus = num(["is", "inv_status"]).map { String(format: "%.0f", $0) } ?? ""
        snap.warningCode = num(["w", "warn"]).map { String(format: "%.0f", $0) } ?? ""
        snap.capacityAh = num(["cap"], "Ah")
        snap.bmsCharging = flag(["cs", "chg_sw"])
        snap.bmsDischarging = flag(["ds", "dis_sw"])
        snap.seq = seq
        snap.partial = (d["p"] ?? d["partial"]).map { (number($0)?.intValue ?? 0) != 0 } ?? true
        snap.skewMS = number(d["k"] ?? d["skew_ms"])?.intValue ?? 0
        snap.frameAt = frameDate
        snap.updatedAt = fetchedAt
        snap.rawPreview = String(trimmed.prefix(120))

        // 外部字段（预测/天气/太阳）单独一次小模板；失败不阻断主帧，标记 externalsLoaded=false 交给 Store 沿用上一帧
        snap.externalsLoaded = false
        if let ext = try? await postTemplate(SolarConfig.externalEntities) {
            HAClient.applyExternals(ext, to: &snap)
            snap.externalsLoaded = true
        }
        return snap
    }

    /// 兼容路径（旧固件没有 solar_snapshot 实体）：带时间戳的 25 项模板，逐字段自证。
    private func fetchLegacySolar(fetchedAt: Date) async throws -> SolarData {
        let text = try await postTemplate(SolarConfig.mainEntities)
        let parsed = SolarData.parse(text, fetchedAt: fetchedAt)
        if parsed.isEmptyReading {
            throw HAError.unexpectedBody(String(text.prefix(100)))
        }
        Self.saveCache(parsed)
        return parsed
    }

    /// 解析 5 项外部字段的「值|时间戳」小模板并合并进帧
    private static func applyExternals(_ text: String, to s: inout SolarData) {
        let parts = text.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        func val(_ i: Int) -> String { let k = i * 2; return k < parts.count ? parts[k] : "" }
        func num(_ i: Int, _ unit: String) -> Double? {
            let r = val(i)
            guard r != "unknown", r != "unavailable", r != "None", !r.isEmpty, let v = Double(r) else { return nil }
            return Sanity.check(v, unit: unit)
        }
        s.forecastToday = num(0, "kWh")
        s.forecastRemaining = num(1, "kWh")
        s.forecastTomorrow = num(2, "kWh")
        let w = val(3)
        if w != "unknown", w != "unavailable", w != "None", !w.isEmpty { s.weatherRaw = w }
        let u = val(4)
        if u != "unknown", u != "unavailable", u != "None", !u.isEmpty { s.sunState = u }
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    /// HA last_updated 形如 "2026-12-20T06:15:02.123456+00:00"
    static func parseHAStamp(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        return isoFrac.date(from: s) ?? isoPlain.date(from: s)
    }

    /// 调 weather.get_forecasts 取未来 4 小时的天气状况，逗号分隔返回（由调用方按 10 分钟节流）
    func fetchHourlyConditions() async throws -> String {
        guard !baseURL.isEmpty, !token.isEmpty else { throw HAError.notConfigured }
        let base = HAClient.normalize(baseURL)
        // HA 2023.9+ 起返回响应的服务必须显式带 ?return_response，否则一律 400：
        // "Service call requires responses but caller did not ask for responses"。
        // 旧代码一直漏了这个参数，try? 把 400 吞了，导致「多久有雨」提示从来没显示过。
        guard let url = URL(string: base + "/api/services/weather/get_forecasts?return_response") else {
            throw HAError.badURL
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "entity_id": "weather.forecast_wo_de_jia",
            "type": "hourly",
        ])
        let headers = [
            "Authorization": "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "SolarApp/1.0",
        ]
        let (status, data) = try await HTTPClient.post(url: url, headers: headers, body: body)
        guard (200..<300).contains(status) else { throw HAError.http(status) }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = json["service_response"] as? [String: Any],
              let forecast = response["weather.forecast_wo_de_jia"] as? [String: Any],
              let items = forecast["forecast"] as? [[String: Any]] else {
            throw HAError.badBody
        }

        let conditions = items.prefix(4).compactMap { $0["condition"] as? String }
        return conditions.joined(separator: ",")
    }

    // MARK: BMS 控制（电池容量校准）
    //
    // 前提：ESP32 固件需启用 jk_bms_ble 的 number 实体（total_battery_capacity）。
    // 只读固件下这些实体不存在，fetchBatteryCapacityEntity() 返回 nil，界面会给出提示。

    /// 容量实体 + 当前读数
    struct BatteryCapacityEntity {
        let entityID: String
        let value: Double?
    }

    /// 在 number 域里找容量实体（entity_id 含 battery_capacity），并读回当前值
    func fetchBatteryCapacityEntity() async throws -> BatteryCapacityEntity? {
        let tpl = "{% for s in states.number if 'battery_capacity' in s.entity_id %}{{ s.entity_id }}={{ s.state }};{% endfor %}"
        let text = try await postRawTemplate(tpl).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        for chunk in text.split(separator: ";") {
            let parts = chunk.split(separator: "=", maxSplits: 1)
            guard let idPart = parts.first.map(String.init) else { continue }
            let entityID = idPart.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entityID.isEmpty, !entityID.contains("unavailable"), !entityID.contains("unknown") else { continue }
            let value = parts.count > 1
                ? Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines))
                : nil
            return BatteryCapacityEntity(entityID: entityID, value: value)
        }
        return nil
    }

    /// 让 BMS 重新上报一帧 settings（写入后刷新读回值用）
    func pressRetrieveSettings() async throws {
        let tpl = "{% for s in states.button if 'retrieve_settings' in s.entity_id %}{{ s.entity_id }};{% endfor %}"
        let text = try await postRawTemplate(tpl).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = text.split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty else {
            throw HAError.unexpectedBody("固件里没有 retrieve_settings 按钮")
        }
        try await callService(domain: "button", service: "press", data: ["entity_id": target])
    }

    /// 写入电池容量（单位 Ah）。BMS 端寄存器 0x20，值 = Ah × 1000。
    func setBatteryCapacity(entity: String, ah: Double) async throws {
        try await callService(
            domain: "number",
            service: "set_value",
            data: ["entity_id": entity, "value": ah]
        )
    }

    // MARK: BMS 充放电开关

    /// 读 BMS 的充放电开关状态。
    /// 返回 [key: (entityID, isOn)]，key 取 entity_id 最后一段（如 bms_charging）
    func fetchBmsSwitchStates() async throws -> [String: (entity: String, isOn: Bool)] {
        let tpl = "{% for s in states.switch if 'bms_' in s.entity_id %}{{ s.entity_id }}={{ s.state }};{% endfor %}"
        let text = try await postRawTemplate(tpl).trimmingCharacters(in: .whitespacesAndNewlines)
        var out: [String: (entity: String, isOn: Bool)] = [:]
        for chunk in text.split(separator: ";") {
            let parts = chunk.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let eid = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let raw = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !eid.isEmpty, eid.contains(".") else { continue }
            let short = eid.components(separatedBy: ".").last ?? eid
            // 实体名带设备前缀（guang_fu_ben_di_wang_guan_bms_charging），
            // 界面按 bms_charging 取，这里统一裁到最后一个 bms_ 起
            let key: String
            if let r = short.range(of: "bms_", options: .backwards) {
                key = String(short[r.lowerBound...])
            } else {
                key = short
            }
            out[key] = (eid, raw == "on")
        }
        return out
    }

    /// 控制 BMS 的充放电 MOS
    func setBmsSwitch(_ entity: String, on: Bool) async throws {
        try await callService(
            domain: "switch",
            service: on ? "turn_on" : "turn_off",
            data: ["entity_id": entity]
        )
    }

    /// 通用服务调用
    private func callService(domain: String, service: String, data: [String: Any]) async throws {
        guard !baseURL.isEmpty, !token.isEmpty else { throw HAError.notConfigured }
        let base = HAClient.normalize(baseURL)
        guard let url = URL(string: base + "/api/services/\(domain)/\(service)") else {
            throw HAError.badURL
        }
        let body = try JSONSerialization.data(withJSONObject: data)
        let headers = [
            "Authorization": "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "SolarApp/1.0",
        ]
        let (status, _) = try await HTTPClient.post(url: url, headers: headers, body: body)
        if status == 401 { throw HAError.unauthorized }
        guard (200..<300).contains(status) else { throw HAError.http(status) }
    }

    func fetchDetail(_ kind: DeviceKind) async throws -> DeviceDetail {
        let groups = kind.groups
        let allFields = groups.flatMap { $0.fields }

        // 主实体 + 派生来源，去重后一次请求；取值按实体名回查，不依赖下标
        var ordered: [String] = []
        for field in allFields {
            if !ordered.contains(field.entity) { ordered.append(field.entity) }
            if let src = field.deriveFrom, !ordered.contains(src) { ordered.append(src) }
        }
        for entity in kind.cellEntities where !ordered.contains(entity) { ordered.append(entity) }

        let text = try await postTemplate(ordered)
        let parts = text
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        // 每实体两段：值在 2i，last_updated 在 2i+1
        func rawValue(_ entity: String) -> String {
            guard let i = ordered.firstIndex(of: entity) else { return "" }
            let k = i * 2
            guard k < parts.count else { return "" }
            let v = parts[k]
            return (v == "unknown" || v == "unavailable" || v == "None") ? "" : v
        }
        func stamp(_ entity: String) -> Date? {
            guard let i = ordered.firstIndex(of: entity) else { return nil }
            let k = i * 2 + 1
            guard k < parts.count, let t = Double(parts[k]), t > 0 else { return nil }
            return Date(timeIntervalSince1970: t)
        }
        func number(_ entity: String) -> Double? { Double(rawValue(entity)) }
        func display(_ value: Double, _ field: DeviceKind.Field) -> String {
            let s = String(format: "%.\(field.digits)f", value)
            return field.unit.isEmpty ? s : s + " " + field.unit
        }

        var sections: [DetailSection] = []

        for group in groups {
            var rows: [(String, String)] = []
            for field in group.fields {
                // 1) 先读主实体；2) 缺失时按规则从备用实体派生（两者都过量程校验）
                var value = number(field.entity).flatMap { Sanity.check($0, unit: field.unit) }
                if value == nil, let src = field.deriveFrom {
                    let base = number(src).flatMap { Sanity.check($0, unit: "W") }
                    if let base {
                        switch field.derive {
                        case .none:        break
                        case .fallback:    value = base
                        case .importPower: value = max(base, 0)
                        case .exportPower: value = max(-base, 0)
                        }
                    }
                }

                let shown: String
                if let v0 = value {
                    // 电池电流符号：充电为正、放电为负（实体原始约定可能相反，按充放状态强制）
                    var v = v0
                    if field.signMode == .chargePositive {
                        let c = number(SolarConfig.prefix + "battery_charge_power") ?? 0
                        let d = number(SolarConfig.prefix + "battery_discharge_power") ?? 0
                        if c > 0 && d <= 0 { v = abs(v) }
                        else if d > 0 && c <= 0 { v = -abs(v) }
                        else { v = 0 }
                    }
                    let mapped = field.textMap[rawValue(field.entity)] ?? ""
                    if let zero = field.zeroText, abs(v) < 0.0001 {
                        shown = zero
                    } else if !mapped.isEmpty {
                        shown = mapped
                    } else {
                        shown = display(v, field)
                    }
                } else {
                    let raw = rawValue(field.entity)
                    let mapped = field.textMap[raw] ?? ""
                    if !mapped.isEmpty {
                        shown = mapped
                    } else if let missing = field.missingText {
                        shown = missing
                    } else {
                        shown = raw.isEmpty ? "--" : raw
                    }
                }
                rows.append((field.label, shown))
            }
            sections.append(DetailSection(title: group.title, fields: rows))
        }

        // 折算剩余电量：bms_pack_voltage × bms_remaining_capacity ÷ 1000（与面板 _remainingEnergyKwh 同源）
        let prefix = SolarConfig.prefix
        if kind == .battery,
           let voltage = number(prefix + "bms_pack_voltage"),
           let ampHours = number(prefix + "bms_remaining_capacity"),
           let idx = sections.firstIndex(where: { $0.title == "逆变器数据" }) {
            sections[idx].fields.append(
                ("折算剩余电量", String(format: "%.2f kWh", voltage * ampHours / 1000.0))
            )
        }

        var cells: [Double] = []
        for entity in kind.cellEntities {
            if let v = number(entity).flatMap({ Sanity.check($0, unit: "V") }) { cells.append(v) }
        }

        let note: String?
        switch kind {
        case .battery:
            note = "折算剩余电量 = BMS 实时总压 × BMS 剩余 Ah ÷ 1000，是参考值，不等同实验室可释放电量。"
        case .grid:
            note = "购电与馈网由网关实时功率按正负拆分；正值取电，负值馈电，不用光伏、负载与电池差值猜测。"
        case .inverter:
            note = "码值与说明取自说明书「7.1 报错代码」；本机只接一路码寄存器，因此只显示主告警。"
        default:
            note = nil
        }

        let newest = ordered.compactMap { stamp($0) }.max() ?? Date(timeIntervalSince1970: 0)
        return DeviceDetail(sections: sections, cells: cells, note: note, sampledAt: newest)
    }
}

// MARK: - 启动缓存模型（整帧 Codable，快照路径 / 模板路径共用）

/// 冷启动缓存：把 SolarData 全量字段编码成 JSON 存 UserDefaults。
/// 解析/格式演化都只在这一个结构里，不再存原始模板串（原始串格式一改就整段错位）。
private struct CachedSolar: Codable {
    var pv1: Double?
    var pv1Voltage: Double?
    var pv1Current: Double?
    var pvTotal: Double?
    var load: Double?
    var soc: Double?
    var charge: Double?
    var discharge: Double?
    var grid: Double?
    var dailyCharge: Double?
    var dailyDischarge: Double?
    var dailyPv: Double?
    var totalPv: Double?
    var forecastToday: Double?
    var forecastRemaining: Double?
    var forecastTomorrow: Double?
    var weatherRaw: String
    var inverterTemp: Double?
    var inverterStatus: String
    var warningCode: String
    var sunState: String
    var forecastConditions: String
    var updatedAt: Date
    var bmsCharging: Bool?
    var bmsDischarging: Bool?
    var capacityAh: Double?
    var seq: Int
    var partial: Bool
    var skewMS: Int
    var frameAt: Date?
    var fastSkew: TimeInterval?

    init(_ s: SolarData) {
        pv1 = s.pv1
        pv1Voltage = s.pv1Voltage
        pv1Current = s.pv1Current
        pvTotal = s.pvTotal
        load = s.load
        soc = s.soc
        charge = s.charge
        discharge = s.discharge
        grid = s.grid
        dailyCharge = s.dailyCharge
        dailyDischarge = s.dailyDischarge
        dailyPv = s.dailyPv
        totalPv = s.totalPv
        forecastToday = s.forecastToday
        forecastRemaining = s.forecastRemaining
        forecastTomorrow = s.forecastTomorrow
        weatherRaw = s.weatherRaw
        inverterTemp = s.inverterTemp
        inverterStatus = s.inverterStatus
        warningCode = s.warningCode
        sunState = s.sunState
        forecastConditions = s.forecastConditions
        updatedAt = s.updatedAt
        bmsCharging = s.bmsCharging
        bmsDischarging = s.bmsDischarging
        capacityAh = s.capacityAh
        seq = s.seq
        partial = s.partial
        skewMS = s.skewMS
        frameAt = s.frameAt
        fastSkew = s.fastSkew
    }

    func solar() -> SolarData {
        var s = SolarData.empty
        s.pv1 = pv1
        s.pv1Voltage = pv1Voltage
        s.pv1Current = pv1Current
        s.pvTotal = pvTotal
        s.load = load
        s.soc = soc
        s.charge = charge
        s.discharge = discharge
        s.grid = grid
        s.dailyCharge = dailyCharge
        s.dailyDischarge = dailyDischarge
        s.dailyPv = dailyPv
        s.totalPv = totalPv
        s.forecastToday = forecastToday
        s.forecastRemaining = forecastRemaining
        s.forecastTomorrow = forecastTomorrow
        s.weatherRaw = weatherRaw
        s.inverterTemp = inverterTemp
        s.inverterStatus = inverterStatus
        s.warningCode = warningCode
        s.sunState = sunState
        s.forecastConditions = forecastConditions
        s.updatedAt = updatedAt
        s.bmsCharging = bmsCharging
        s.bmsDischarging = bmsDischarging
        s.capacityAh = capacityAh
        s.seq = seq
        s.partial = partial
        s.skewMS = skewMS
        s.frameAt = frameAt
        s.fastSkew = fastSkew
        return s
    }
}
