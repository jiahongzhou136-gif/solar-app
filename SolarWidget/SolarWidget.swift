import WidgetKit
import SwiftUI
import Foundation
import Network

// MARK: - Widget 数据

struct WidgetData {
    var pv: Double?          // 实时发电
    var daily: Double?       // 今日发电
    var load: Double?        // 当前负载
    var soc: Double?         // 电池 SOC
    var charge: Double?      // 充电功率
    var discharge: Double?   // 放电功率
    var dailyCharge: Double? // 今日充电
    var grid: Double?        // 市电功率
    var updated: Date = Date()

    static let empty = WidgetData()

    var batteryPower: Double? {
        guard charge != nil || discharge != nil else { return nil }
        return (charge ?? 0) - (discharge ?? 0)
    }
}

// MARK: - 轻量 HTTP（复用 RawHTTP 思路，避免跨 target 依赖）

private enum WidgetHTTP {
    static func get(_ url: URL, token: String, timeout: TimeInterval = 8) async throws -> Data {
        guard let host = url.host else { throw NSError(domain: "widget", code: 1) }
        let port = url.port ?? 80
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { throw NSError(domain: "widget", code: 2) }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)

        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data, Error>) in
                    var buf = Data()
                    let lock = NSLock()
                    var done = false
                    func finish(_ r: Result<Data, Error>) {
                        lock.lock(); if done { lock.unlock(); return }; done = true; lock.unlock()
                        conn.cancel(); c.resume(with: r)
                    }
                    func receive() {
                        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, complete, error in
                            if let d = data { buf.append(d) }
                            if let e = error { finish(.failure(e)); return }
                            if complete {
                                guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else {
                                    finish(.failure(NSError(domain: "widget", code: 3))); return
                                }
                                finish(.success(Data(buf[sep.upperBound...])))
                            } else { receive() }
                        }
                    }
                    conn.stateUpdateHandler = { state in
                        if case .ready = state {
                            let hostHeader = host.contains(":") ? "[\(host)]" : host
                            var head = "GET \(url.path) HTTP/1.1\r\n"
                            head += "Host: \(hostHeader)\(port == 80 ? "" : ":\(port)")\r\n"
                            head += "Authorization: Bearer \(token)\r\n"
                            head += "Accept: application/json\r\n"
                            head += "Connection: close\r\n\r\n"
                            conn.send(content: Data(head.utf8), completion: .contentProcessed { e in
                                if let e { finish(.failure(e)) }
                            })
                            receive()
                        } else if case .failed(let e) = state {
                            finish(.failure(e))
                        }
                    }
                    conn.start(queue: .global(qos: .utility))
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
                conn.cancel()
                throw NSError(domain: "widget", code: 4)
            }
            guard let d = try await group.next() else { throw NSError(domain: "widget", code: 5) }
            group.cancelAll()
            return d
        }
    }
}

// MARK: - Provider

struct SolarTimeline: TimelineProvider {
    func placeholder(in context: Context) -> SolarEntry {
        SolarEntry(date: Date(), data: .empty, configured: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (SolarEntry) -> Void) {
        completion(SolarEntry(date: Date(), data: .empty, configured: SharedConfig.configured))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SolarEntry>) -> Void) {
        Task {
            var data = WidgetData.empty
            if SharedConfig.configured {
                // 走 WidgetHTTP 逐个读 /api/states，绕开 ATS 对 URLSession 明文 HTTP 的拦截
                data = await fetchViaStates()
            }
            let entry = SolarEntry(date: Date(), data: data, configured: SharedConfig.configured)
            // 15 分钟刷新一次，系统会自动决定实际刷新时机
            let next = Calendar.current.date(byAdding: .minute, value: 15, to: Date())!
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    /// 优先读网关成帧实体：一条状态 = 一整帧 JSON（与 App 同一份数据）。
    /// 返回 nil 表示该实体不存在 / 还没出 complete 帧 → 退回旧路径。
    private func fetchSnapshot() async -> WidgetData? {
        let entity = "sensor.guang_fu_ben_di_wang_guan_solar_snapshot"
        guard let url = URL(string: "\(SharedConfig.url)/api/states/\(entity)") else { return nil }
        guard let raw = try? await WidgetHTTP.get(url, token: SharedConfig.token),
              let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
              let state = obj["state"] as? String,
              state != "unknown", state != "unavailable",
              let data = state.data(using: .utf8),
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (j["s"] ?? j["seq"]) is NSNumber else { return nil }
        // p: 0/1（紧凑帧）；兼容旧 partial 字段
        let partial = ((j["p"] ?? j["partial"]) as? NSNumber)?.doubleValue ?? 1
        if partial != 0 { return nil }
        func num(_ keys: [String]) -> Double? {
            for k in keys {
                if let x = j[k], !(x is NSNull), let n = x as? NSNumber { return n.doubleValue }
            }
            return nil
        }
        var d = WidgetData.empty
        if let v = num(["v1", "pv1"]), abs(v) <= 30000 { d.pv = v }                    // 与 App 同口径：PV1
        if let v = num(["l", "load"]), abs(v) <= 30000 { d.load = v }
        if let v = num(["soc"]), (0...100).contains(v) { d.soc = v }
        if let v = num(["dp", "daily_pv"]), (0...1_000_000).contains(v) { d.daily = v }
        if let v = num(["c", "chg"]), abs(v) <= 30000 { d.charge = v }
        if let v = num(["d", "dis"]), abs(v) <= 30000 { d.discharge = v }
        if let v = num(["dc", "daily_chg"]), (0...1_000_000).contains(v) { d.dailyCharge = v }
        if let v = num(["g", "grid"]), abs(v) <= 30000 { d.grid = v }
        d.updated = Date()
        return d
    }

    /// 旧固件兜底：一次 GET /api/states 取整份状态机（同一瞬间）。
    private func fetchViaStates() async -> WidgetData {
        if let snap = await fetchSnapshot() { return snap }
        // 快照可能刚好落在 partial（未采齐）：等 1.5s 重试一次，避免直接退回 240KB 的整份 /api/states
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if let snap = await fetchSnapshot() { return snap }
        return await fetchViaStatesLegacy()
    }

    private func fetchViaStatesLegacy() async -> WidgetData {
        // 一次 GET /api/states 取回整份状态机（同一瞬间），不再连发 8 个单实体请求。
        // 之前 8 次请求落在 8 个不同时刻，8 个格子互相来自不同采集周期，读数前后对不上。
        guard let url = URL(string: "\(SharedConfig.url)/api/states") else { return .empty }
        guard let raw = try? await WidgetHTTP.get(url, token: SharedConfig.token),
              let list = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] else { return .empty }

        var states: [String: String] = [:]
        states.reserveCapacity(list.count)
        for item in list {
            if let id = item["entity_id"] as? String, let value = item["state"] as? String {
                states[id] = value
            }
        }
        let p = "sensor.guang_fu_ben_di_wang_guan_"
        func value(_ key: String) -> Double? { states[p + key].flatMap(Double.init) }

        var d = WidgetData.empty
        if let v = value("pv1_power"), abs(v) <= 30000 { d.pv = v }          // 与 App 同口径：PV1
        if let v = value("load_power"), abs(v) <= 30000 { d.load = v }
        if let v = value("bms_soc"), (0...100).contains(v) { d.soc = v }
        if let v = value("daily_pv_energy"), (0...1_000_000).contains(v) { d.daily = v }
        if let v = value("battery_charge_power"), abs(v) <= 30000 { d.charge = v }
        if let v = value("battery_discharge_power"), abs(v) <= 30000 { d.discharge = v }
        if let v = value("daily_battery_charge_energy"), (0...1_000_000).contains(v) { d.dailyCharge = v }
        if let v = value("grid_power_raw"), abs(v) <= 30000 { d.grid = v }
        d.updated = Date()
        return d
    }
}

struct SolarEntry: TimelineEntry {
    let date: Date
    let data: WidgetData
    let configured: Bool
}

// MARK: - View

struct SolarWidgetEntryView: View {
    var entry: SolarTimeline.Entry

    var body: some View {
        Group {
            if !entry.configured { needSetup } else { gridView }
        }
        .containerBackground(for: .widget) {
            LinearGradient(
                colors: [Color(hex: 0x123F5C), Color(hex: 0x061625)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    private var needSetup: some View {
        VStack(spacing: 5) {
            Image(systemName: "sun.max.fill").font(.title2).foregroundStyle(WColor.text)
            Text("小组件未读到配置").font(.caption.weight(.semibold)).foregroundStyle(WColor.text)
            Text("打开一次 SolarApp，确认地址和令牌已保存后，再回来添加小组件")
                .font(.caption2).foregroundStyle(WColor.label)
                .multilineTextAlignment(.center)
            Text("地址:\(SharedConfig.url.isEmpty ? "无" : "有") 令牌:\(SharedConfig.token.isEmpty ? "无" : "有")")
                .font(.caption2).foregroundStyle(WColor.label.opacity(0.8))
        }
        .padding(10)
    }

    /// 唯一的布局：2 行 × 4 列，8 个核心指标。每格标签在上、数值在下。
    private var gridView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell("实时发电", Fmt.number(entry.data.pv) + " W", accent: true)
                cell("今日发电", Fmt.kwh(entry.data.daily))
                cell("当前负载", Fmt.watt(entry.data.load))
                cell("电池 SOC", Fmt.percent(entry.data.soc))
            }
            HStack(spacing: 0) {
                cell("充电功率", Fmt.watt(entry.data.charge))
                cell("放电功率", Fmt.watt(entry.data.discharge))
                cell("今日充电", Fmt.kwh(entry.data.dailyCharge))
                cell("市电功率", Fmt.watt(entry.data.grid))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cell(_ label: String, _ value: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(WColor.label)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(accent ? WColor.cyan : WColor.value)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
    }
}

// MARK: - Widget 配色（与主 App 同为 94/81% 柔和色阶）

private enum WColor {
    static let text = Color(hex: 0xF2F7FC)
    static let value = Color(hex: 0xE4EFF8)
    static let label = Color(hex: 0xCFDEEB)
    static let cyan = Color(hex: 0x41F4FF)
}

// MARK: - Format (与 App 内一致，避免跨 target 耦合)

private enum Fmt {
    static func number(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.0f", v)
    }
    static func watt(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.0f W", v)
    }
    static func kwh(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.2f kWh", v)
    }
    static func percent(_ v: Double?) -> String {
        guard let v else { return "--" }
        return String(format: "%.0f%%", v)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

@main
struct SolarWidgetBundle: WidgetBundle {
    var body: some Widget {
        SolarWidget()
    }
}

struct SolarWidget: Widget {
    let kind = "SolarWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: SolarTimeline()) { entry in
            SolarWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("光伏监控")
        .description("实时发电、今日发电与电池状态")
        .supportedFamilies([.systemMedium])
    }
}
