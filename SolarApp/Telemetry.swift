import Foundation
import SwiftUI

// MARK: - 一致性门闸（兼容期：固件尚未成帧发布时，在 App 侧挡住撕裂帧）

/// 判定一帧能不能上屏。判据两条，都来自实测（3 小时、10800 个 1 秒截面）：
///
/// 1. **能量平衡残差**：`|pv1 + 购电 + 放电 − 负载 − 充电 − 馈电| ≤ max(120W, 8% 负载)`。
///    这是撕裂帧的直接特征：字段来自不同扫描周期时供需对不上。实测拦掉约 11.5% 的截面，
///    被拦后保留上一帧，界面不跳数、不显示半新半旧的数字。
/// 2. **关键字段时间偏斜 ≤ 8s**：兜底极端混帧。阈值不能小——本机 7 段 Modbus 扫描带跳段调度，
///    同一轮内各字段的真实落盘跨度就有 5~6s，阈值设 3.5s 会把正常帧全拒掉（实测通过率只剩 43%）。
///
/// 固件按架构方案发布带 seq 的整帧后，这一层只保留 seq 单调与新鲜度检查（见文档 §3.5）。
enum ConsistencyGate {
    static let maxSkew: TimeInterval = 8.0
    static let minTolerance: Double = 120
    static let toleranceRatio: Double = 0.08

    /// 返回 nil = 通过；非 nil = 拒绝原因（直接给界面做「同步中…」文案）
    static func judge(_ s: SolarData) -> String? {
        if s.isEmptyReading { return "无数据" }
        guard let r = s.residual else { return "功率字段缺失" }
        let tol = max(minTolerance, toleranceRatio * (s.load ?? 0))
        if abs(r) > tol { return "能量不平衡 \(Int(r.rounded()))W" }
        if let sk = s.fastSkew, sk > maxSkew { return "跨周期 \(Int(sk.rounded()))s" }
        return nil
    }
}

// MARK: - 遥测 Store：全 App 唯一的取数者

/// 主界面、详情页、电池卡、小组件全部读同一份数据。
/// - 主快照：每 2 秒读一次带时间戳的主模板，过门闸后才替换 `snapshot`
/// - 详情：详情页只「声明自己在看哪个设备」，由本 Store 代为轮询，不再自己起定时器
/// - 天气：10 分钟一次，后台取回后合并，不阻塞主轮询
@MainActor
final class TelemetryStore: ObservableObject {

    @Published private(set) var snapshot: SolarData = .empty
    /// 网络/HTTP 层错误（红字）
    @Published private(set) var errorText: String?
    /// 收到回包但被门闸拒了（黄字「同步中…」，画面保留上一帧）
    @Published private(set) var holdReason: String?
    /// 是否已经成功读到过至少一帧（区分「正在读取」与「暂无数据」）
    @Published private(set) var didEverLoad = false

    @Published private(set) var detail: DeviceDetail?
    @Published private(set) var detailError: String?

    private(set) var detailKind: DeviceKind?

    private var client: HAClient?
    private var configured = false
    private var loopTask: Task<Void, Never>?
    private var ticking = false
    private var failures = 0
    private var rainConditions = ""
    private var lastWeatherAt = Date(timeIntervalSince1970: 0)
    private var weatherBusy = false

    // MARK: 生命周期

    func configure(url: String, token: String) {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let nowConfigured = !u.isEmpty && !t.isEmpty
        let changed = (u != lastURL) || (t != lastToken)
        guard changed || !nowConfigured else { return }
        lastURL = u
        lastToken = t
        configured = nowConfigured
        client = nowConfigured ? HAClient(baseURL: u, token: t) : nil
        if !nowConfigured {
            errorText = nil
            holdReason = nil
            snapshot = .empty
            didEverLoad = false
        }
    }

    private var lastURL = ""
    private var lastToken = ""

    /// 幂等：只允许一个轮询循环
    func start() {
        guard loopTask == nil else { return }
        // 冷启动先用上次缓存渲染（时间戳是缓存的真实写入时刻）
        if snapshot.isEmptyReading, let cached = HAClient.cachedSolar() {
            snapshot = cached
        }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(nanoseconds: 2 * 1_000_000_000)
            }
        }
    }

    /// 下拉刷新：立即跑一轮
    func refreshNow() async {
        await tick()
    }

    // MARK: 主快照

    private func tick() async {
        guard configured, let client else { return }
        if ticking { return }
        ticking = true
        defer { ticking = false }

        do {
            let fresh = try await client.fetchSolar()
            let judged = fresh.withForecastConditions(rainConditions)
            failures = 0
            errorText = nil
            didEverLoad = true

            if let reason = ConsistencyGate.judge(judged) {
                // 撕裂帧：不覆盖 snapshot，保留上一帧，只挂「同步中」原因
                holdReason = reason
            } else {
                holdReason = nil
                snapshot = judged
            }
            scheduleWeather(client)
        } catch {
            failures += 1
            errorText = HAError.describe(error)
            // 连续失败才清空旧读数，避免长期停在固定数字误导
            if failures >= 3, !snapshot.isEmptyReading {
                snapshot = .empty
                holdReason = nil
            }
        }

        if detailKind != nil {
            await tickDetail()
        }
    }

    // MARK: 降雨预报（10 分钟一次，不阻塞主轮询）

    private func scheduleWeather(_ client: HAClient) {
        guard !weatherBusy, Date().timeIntervalSince(lastWeatherAt) > 600 else { return }
        weatherBusy = true
        Task { [weak self] in
            let conditions = try? await client.fetchHourlyConditions()
            guard let self else { return }
            self.weatherBusy = false
            self.lastWeatherAt = Date()
            if let conditions, !conditions.isEmpty {
                self.rainConditions = conditions
                self.snapshot = self.snapshot.withForecastConditions(conditions)
            }
        }
    }

    // MARK: 详情页

    /// 详情页出现时调用：只登记要看哪个设备，数据由本 Store 统一取
    func watchDetail(_ kind: DeviceKind) {
        detailKind = kind
        detail = nil
        detailError = nil
        Task { await tickDetail() }
    }

    /// 详情页退出时调用
    func stopDetail() {
        detailKind = nil
        detail = nil
        detailError = nil
    }

    func refreshDetail() async {
        await tickDetail()
    }

    private func tickDetail() async {
        guard let kind = detailKind, let client else { return }
        do {
            let fresh = try await client.fetchDetail(kind)
            guard detailKind == kind else { return }
            detail = fresh
            detailError = nil
        } catch {
            guard detailKind == kind else { return }
            detailError = HAError.describe(error)
        }
    }
}
