import SwiftUI
import Foundation

// MARK: - 7 天发电趋势（Solcast 前 2 天 + Open-Meteo 辐射量校准估算）

struct ForecastDayPoint: Identifiable {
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

    func load(baseURL: String, token: String, todayKWh: Double?, tomorrowKWh: Double?) async {
        loading = true
        errorText = nil
        defer { loading = false }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = HAClient.normalize(baseURL)
        guard !base.isEmpty, !trimmedToken.isEmpty,
              let cfgURL = URL(string: base + "/api/config") else {
            errorText = HAError.notConfigured.errorDescription
            return
        }

        do {
            let cfgHeaders = ["Authorization": "Bearer \(trimmedToken)", "Accept": "application/json"]
            let (cfgStatus, cfgData) = try await RawHTTP.get(url: cfgURL, headers: cfgHeaders)
            guard (200..<300).contains(cfgStatus) else { throw HAError.http(cfgStatus) }
            guard let cfg = (try? JSONSerialization.jsonObject(with: cfgData)) as? [String: Any],
                  let lat = cfg["latitude"] as? Double,
                  let lon = cfg["longitude"] as? Double else { throw HAError.badBody }

            var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
            comps?.queryItems = [
                URLQueryItem(name: "latitude", value: String(format: "%.4f", lat)),
                URLQueryItem(name: "longitude", value: String(format: "%.4f", lon)),
                URLQueryItem(name: "daily", value: "shortwave_radiation_sum"),
                URLQueryItem(name: "timezone", value: "auto"),
                URLQueryItem(name: "forecast_days", value: "7")
            ]
            guard let omURL = comps?.url else { throw HAError.badURL }

            let (omStatus, omData) = try await RawHTTP.get(url: omURL, timeout: 10)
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

            var formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current

            // 用 Solcast 已有的当天/次日数据反推「每单位辐射量对应多少 kWh」
            var scale: Double?
            if let today = todayKWh, today > 0.05, let r0 = radKWh.first ?? nil, r0 > 0.05 {
                scale = today / r0
            } else if let tomorrow = tomorrowKWh, tomorrow > 0.05,
                      radKWh.count > 1, let r1 = radKWh[1], r1 > 0.05 {
                scale = tomorrow / r1
            }

            var points: [ForecastDayPoint] = []
            for i in 0..<min(7, timeList.count) {
                let date = formatter.date(from: timeList[i])
                let kwh: Double?
                let estimated: Bool
                if i == 0, let today = todayKWh, today > 0.05 {
                    kwh = today; estimated = false
                } else if i == 1, let tomorrow = tomorrowKWh, tomorrow > 0.05 {
                    kwh = tomorrow; estimated = false
                } else if let s = scale, let r = radKWh[i] {
                    kwh = r * s; estimated = true
                } else {
                    kwh = nil; estimated = true
                }
                if let kwh {
                    points.append(ForecastDayPoint(id: i, date: date, kwh: kwh, estimated: estimated))
                }
            }

            usingExternal = points.contains { $0.estimated }
            days = points
            if points.isEmpty { errorText = "没有取到任何预测数据" }
        } catch {
            errorText = HAError.describe(error)
        }
    }
}

// MARK: - 面板

struct ForecastTrendSheet: View {
    let baseURL: String
    let token: String
    let todayKWh: Double?
    let tomorrowKWh: Double?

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
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if store.loading && store.days.isEmpty {
                        ProgressView()
                            .tint(Palette.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else if let error = store.errorText, store.days.isEmpty {
                        errorBlock(error)
                    } else {
                        chart
                        summaryRows
                    }
                    footnote
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            await store.load(baseURL: baseURL,
                             token: token,
                             todayKWh: todayKWh,
                             tomorrowKWh: tomorrowKWh)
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
        .padding(.vertical, 14)
        .padding(.horizontal, 12)
        .background(Palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var summaryRows: some View {
        VStack(spacing: 0) {
            if let best = store.days.max(by: { $0.kwh < $1.kwh }) {
                row(title: "最好的一天",
                    value: "\(dayLabel(best)) \(fmt(best.kwh)) kWh",
                    accent: best.id == 0)
            }
            Divider().overlay(Palette.text.opacity(0.08))
            if let worst = store.days.min(by: { $0.kwh < $1.kwh }) {
                row(title: "最弱的一天",
                    value: "\(dayLabel(worst)) \(fmt(worst.kwh)) kWh",
                    accent: false)
            }
        }
        .padding(.horizontal, 14)
        .background(Palette.text.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
        .padding(.vertical, 12)
    }

    private var footnote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("前 2 天来自 Solcast；第 3 天起按今日实测反推，只用来看趋势")
            if store.usingExternal {
                Text("≈ 表示估算值，第 3 天后误差可能超过 ±30%")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Palette.sub)
        .fixedSize(horizontal: false, vertical: true)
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
                                     todayKWh: todayKWh, tomorrowKWh: tomorrowKWh)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.accent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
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
