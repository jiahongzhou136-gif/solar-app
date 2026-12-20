import SwiftUI
import Foundation

// MARK: - 7 天发电趋势（Solcast 前 2 天 + Open-Meteo 辐射量校准估算）

struct ForecastDayPoint: Identifiable, Codable {
    let id: Int
    let date: Date?
    let kwh: Double
    let estimated: Bool
}

@MainActor
final class ForecastTrendStore: ObservableObject {
    @Published var days: [ForecastDayPoint] = []
    @Published var loading = false
    @Published var errorText: String?
    @Published var usingExternal = false

    private static let coordKey = "trend.coord"
    private static let coordStampKey = "trend.coordStamp"
    private static let coordTTL: TimeInterval = 7 * 24 * 3600
    private static let cacheKey = "trend.cache"
    private static let cacheStampKey = "trend.cacheStamp"
    private static let cacheTTL: TimeInterval = 2 * 60 * 60

    /// 先用 Solcast 已知的今天/明天铺底，网络回来再补齐后五天
    func seed(todayKWh: Double?, tomorrowKWh: Double?) {
        guard days.isEmpty else { return }
        var points: [ForecastDayPoint] = []
        if let today = todayKWh, today > 0.05 {
            points.append(ForecastDayPoint(id: 0, date: Date(), kwh: today, estimated: false))
        }
        if let tomorrow = tomorrowKWh, tomorrow > 0.05 {
            let d = Calendar.current.date(byAdding: .day, value: 1, to: Date())
            points.append(ForecastDayPoint(id: 1, date: d, kwh: tomorrow, estimated: false))
        }
        if !points.isEmpty { days = points }
    }

    func load(baseURL: String, token: String, todayKWh: Double?, tomorrowKWh: Double?,
              actualTodayKWh: Double? = nil, remainingKWh: Double? = nil) async {
        if let cached = Self.cachedDays(), cached.count >= 5 {
            days = cached
            usingExternal = cached.contains { $0.estimated }
            return
        }

        loading = true
        errorText = nil
        defer { loading = false }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = HAClient.normalize(baseURL)
        guard !base.isEmpty, !trimmedToken.isEmpty else {
            if days.isEmpty { errorText = HAError.notConfigured.errorDescription }
            return
        }

        do {
            let coord = try await coordinate(base: base, token: trimmedToken)

            var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
            comps?.queryItems = [
                URLQueryItem(name: "latitude", value: String(format: "%.5f", coord.lat)),
                URLQueryItem(name: "longitude", value: String(format: "%.5f", coord.lon)),
                URLQueryItem(name: "daily", value: "shortwave_radiation_sum"),
                URLQueryItem(name: "timezone", value: "auto"),
                URLQueryItem(name: "forecast_days", value: "7")
            ]
            guard let omURL = comps?.url else { throw HAError.badURL }

            let (omStatus, omData) = try await HTTPClient.get(url: omURL, timeout: 10)
            guard (200..<300).contains(omStatus) else { throw HAError.http(omStatus) }
            guard let root = (try? JSONSerialization.jsonObject(with: omData)) as? [String: Any],
                  let daily = root["daily"] as? [String: Any],
                  let timeList = daily["time"] as? [String],
                  let radList = daily["shortwave_radiation_sum"] as? [Any] else {
                throw HAError.badBody
            }

            // MJ/m² → kWh/m²
            let radKWh: [Double?] = radList.map { item in
                guard let n = item as? NSNumber else { return nil }
                return n.doubleValue / 3.6
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

            // 反推「每单位辐射量对应多少 kWh」。
            // 旧算法用「今日 Solcast 预计 ÷ 今日 Open-Meteo 辐射」：今天两家上游互相打架
            // （Solcast 按晴天给 16.2 kWh，Open-Meteo 按阴天只给 2.26 kWh/m²），scale 被抬到 7.15，
            // 后面 5 天全部虚高 2~3 倍。改为锚定「今日实测已发 + 今日剩余预测」，把系数钉在真实电站上。
            var scale: Double?
            if let actual = actualTodayKWh, let remaining = remainingKWh,
               let r0 = radKWh.first ?? nil, r0 > 0.05, actual + remaining > 0.05 {
                scale = (actual + remaining) / r0
            } else if let today = todayKWh, today > 0.05, let r0 = radKWh.first ?? nil, r0 > 0.05 {
                scale = today / r0
            } else if let tomorrow = tomorrowKWh, tomorrow > 0.05,
                      radKWh.count > 1, let r1 = radKWh[1], r1 > 0.05 {
                scale = tomorrow / r1
            }

            // 把 Forecast.Solar 的预测锚到实测上：ratio =（今日已发 + 剩余）÷ 今日预计。
            // 明天原本给原始预测 20.2，而第 3 天起按实测折算给 ~12，两天辐射几乎一样却断层 40%；
            // 明天也乘同一 ratio，整周形状才一致（站点配置/发电异常导致 ratio 明显小于 1 时能看到全周等比例缩）。
            let realizedRatio: Double? = {
                guard let a = actualTodayKWh, let rem = remainingKWh,
                      let today = todayKWh, today > 0.05, a + rem > 0.05 else { return nil }
                let r = (a + rem) / today
                return (0.02...1.5).contains(r) ? r : nil
            }()

            var points: [ForecastDayPoint] = []
            for i in 0..<min(7, timeList.count) {
                let date = formatter.date(from: timeList[i])
                let kwh: Double
                let estimated: Bool
                if i == 0, let today = todayKWh, today > 0.05 {
                    kwh = today; estimated = false
                } else if i == 1, let tomorrow = tomorrowKWh, tomorrow > 0.05 {
                    kwh = tomorrow * (realizedRatio ?? 1)
                    estimated = realizedRatio != nil
                } else if let s = scale, let r = radKWh[i] {
                    kwh = r * s; estimated = true
                } else {
                    continue
                }
                points.append(ForecastDayPoint(id: i, date: date, kwh: kwh, estimated: estimated))
            }

            if points.isEmpty {
                if days.isEmpty { errorText = "没有取到任何预测数据" }
                return
            }
            usingExternal = points.contains { $0.estimated }
            days = points
            Self.saveCache(points)
        } catch {
            if days.isEmpty { errorText = HAError.describe(error) }
        }
    }

    // MARK: 坐标（首次取到后长期缓存，省掉一次往返）

    private struct Coord { let lat: Double; let lon: Double }

    private func coordinate(base: String, token: String) async throws -> Coord {
        if let cached = Self.cachedCoord() { return cached }
        guard let cfgURL = URL(string: base + "/api/config") else { throw HAError.badURL }
        let headers = ["Authorization": "Bearer \(token)", "Accept": "application/json"]
        let (status, data) = try await HTTPClient.get(url: cfgURL, headers: headers)
        guard (200..<300).contains(status) else { throw HAError.http(status) }
        guard let cfg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let lat = cfg["latitude"] as? Double,
              let lon = cfg["longitude"] as? Double else { throw HAError.badBody }
        UserDefaults.standard.set("\(lat),\(lon)", forKey: Self.coordKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.coordStampKey)
        return Coord(lat: lat, lon: lon)
    }

    private static func cachedCoord() -> Coord? {
        // 坐标会随 HA 位置设置变化，缓存必须设有效期，否则会一直用旧位置
        let stamp = UserDefaults.standard.double(forKey: coordStampKey)
        guard stamp > 0, Date().timeIntervalSince1970 - stamp < coordTTL else { return nil }
        guard let s = UserDefaults.standard.string(forKey: coordKey) else { return nil }
        let parts = s.split(separator: ",")
        guard parts.count == 2,
              let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return Coord(lat: lat, lon: lon)
    }

    // MARK: 结果缓存（30 分钟内不重复请求）

    private static func cachedDays() -> [ForecastDayPoint]? {
        let stamp = UserDefaults.standard.double(forKey: cacheStampKey)
        guard stamp > 0, Date().timeIntervalSince1970 - stamp < cacheTTL else { return nil }
        // 跨午夜作废：缓存里的第 0/1 项写死了「今天/明天」标签，隔天再拿出来会把昨天当今天
        guard Calendar.current.isDateInToday(Date(timeIntervalSince1970: stamp)) else { return nil }
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let list = try? JSONDecoder().decode([ForecastDayPoint].self, from: data),
              !list.isEmpty else { return nil }
        return list
    }

    private static func saveCache(_ points: [ForecastDayPoint]) {
        guard let data = try? JSONEncoder().encode(points) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: cacheStampKey)
    }
}

// MARK: - 面板

struct ForecastTrendSheet: View {
    let baseURL: String
    let token: String
    let todayKWh: Double?
    let tomorrowKWh: Double?
    var actualTodayKWh: Double? = nil
    var remainingKWh: Double? = nil

    @StateObject private var store = ForecastTrendStore()
    @Environment(\.dismiss) private var dismiss

    private var maxKWh: Double {
        max(store.days.map(\.kwh).max() ?? 1, 0.1)
    }

    private var threeDayTotal: Double {
        store.days.prefix(3).reduce(0) { $0 + $1.kwh }
    }

    var body: some View {
        ZStack {
            Palette.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    if store.days.isEmpty && store.loading {
                        ProgressView()
                            .tint(Palette.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                    } else if store.days.isEmpty, let error = store.errorText {
                        errorBlock(error)
                    } else {
                        chart
                        summaryRows
                    }
                    footnote
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .presentationBackground(.ultraThinMaterial)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task {
            store.seed(todayKWh: todayKWh, tomorrowKWh: tomorrowKWh)
            await store.load(baseURL: baseURL,
                             token: token,
                             todayKWh: todayKWh,
                             tomorrowKWh: tomorrowKWh,
                             actualTodayKWh: actualTodayKWh,
                             remainingKWh: remainingKWh)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("未来 7 天")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Palette.text)
            Spacer()
            if !store.days.isEmpty {
                Text("近 3 天 \(fmt(threeDayTotal)) kWh")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.dim)
            }
        }
    }

    private var chart: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(store.days) { point in
                    VStack(spacing: 6) {
                        Text((point.estimated ? "≈" : "") + fmt(point.kwh))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(point.id == 0 ? Palette.accent : Palette.dim)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(barColor(point))
                            .frame(height: max(4, 96 * point.kwh / maxKWh))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 128, alignment: .bottom)

            HStack(spacing: 6) {
                ForEach(store.days) { point in
                    Text(dayLabel(point))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(point.id == 0 ? Palette.accent : Palette.dim)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .modifier(GlassCard(radius: Design.rowRadius))
    }

    private var summaryRows: some View {
        VStack(spacing: 0) {
            if let best = store.days.max(by: { $0.kwh < $1.kwh }) {
                row(title: "最好的一天",
                    value: "\(dayLabel(best)) \(fmt(best.kwh)) kWh",
                    accent: best.id == 0)
            }
            Divider().overlay(Palette.text.opacity(0.10))
            if let worst = store.days.min(by: { $0.kwh < $1.kwh }) {
                row(title: "最弱的一天",
                    value: "\(dayLabel(worst)) \(fmt(worst.kwh)) kWh",
                    accent: false)
            }
        }
        .padding(.horizontal, 16)
        .modifier(GlassCard(radius: Design.rowRadius))
    }

    private func row(title: String, value: String, accent: Bool) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Palette.dim)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent ? Palette.accent : Palette.text)
        }
        .padding(.vertical, 13)
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("今天/明天来自 Forecast.Solar，明天起按「今日已发 + 剩余预测」的实测比例折算；第 3 天起按单位辐射估算，只看趋势")
            if store.usingExternal {
                Text("≈ 表示估算值，第 3 天后误差可能超过 ±30%")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.sub)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }

    private func errorBlock(_ text: String) -> some View {
        VStack(spacing: 10) {
            Text("趋势数据取不到")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.text)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Palette.dim)
                .multilineTextAlignment(.center)
            Button("重试") {
                Task {
                    await store.load(baseURL: baseURL, token: token,
                                     todayKWh: todayKWh, tomorrowKWh: tomorrowKWh,
                                     actualTodayKWh: actualTodayKWh, remainingKWh: remainingKWh)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .modifier(GlassCard(radius: Design.rowRadius))
    }

    private func fmt(_ v: Double) -> String { String(format: "%.1f", v) }

    private func barColor(_ point: ForecastDayPoint) -> Color {
        if point.id == 0 { return Palette.accent.opacity(0.9) }
        if point.estimated { return Palette.text.opacity(0.22) }
        return Palette.accent.opacity(0.45)
    }

    private func dayLabel(_ point: ForecastDayPoint) -> String {
        if point.id == 0 { return "今天" }
        if point.id == 1 { return "明天" }
        guard let date = point.date else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "EEE"
        return f.string(from: date)
    }
}
