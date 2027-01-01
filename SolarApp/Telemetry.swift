import Foundation
import SwiftUI

// MARK: - 一致性门闸

/// 判据按数据来源分两条：
///
/// **网关成帧（P1 起，常态）**：`seq/partial/skew_ms` 由采集端给出，一帧就是一轮扫描，App 不再靠猜。
///   - `partial=true`（四段没在 4s 内到齐）→ 拒收，保留上一帧；
///   - 残差兜底：完整帧跨 1.8~2.9s 采集，若正处在快的斜坡上仍可能瞬时对不上账 → 残差超容差也拒收。
///
/// **模板兼容路径（旧固件无 solar_snapshot 实体）**：沿用 P0 实测标定的经验门闸：
///   - 残差 ≤ max(120W, 8% 负载)（实测拦 11.5% 截面）；
///   - 关键字段刚变化部分的时间偏斜 ≤ 8s（合法扫描跨度 5~6s，阈值不能更小）。
enum ConsistencyGate {
    static let maxSkew: TimeInterval = 8.0
    static let minTolerance: Double = 120
    static let toleranceRatio: Double = 0.08

    /// 返回 nil = 通过；非 nil = 拒绝原因（直接给界面做「同步中…」文案）
    static func judge(_ s: SolarData) -> String? {
        if s.isEmptyReading { return "无数据" }
        if s.isGatewayFrame {
            if s.partial { return "本轮未采齐" }
            if let r = s.residual, abs(r) > s.balanceTolerance {
                return "能量不平衡 \(Int(r.rounded()))W"
            }
            return nil
        }
        guard let r = s.residual else { return "功率字段缺失" }
        let tol = max(minTolerance, toleranceRatio * (s.load ?? 0))
        if abs(r) > tol { return "能量不平衡 \(Int(r.rounded()))W" }
        if let sk = s.fastSkew, sk > maxSkew { return "跨周期 \(Int(sk.rounded()))s" }
        return nil
    }
}

// MARK: - 诊断：帧回放记录

/// 最近若干帧的判决记录（诊断页「快照回放」展示）。只保留摘要，不存整帧。
struct FrameLogEntry: Identifiable, Equatable {
    let id = UUID()
    let at: Date
    let seq: String
    let kind: String
    let verdict: String
    let detail: String
    let accepted: Bool
}

// MARK: - 遥测 Store：全 App 唯一的取数者

/// 主界面、详情页、电池卡、小组件全部读同一份数据。
/// - 主快照：每 2 秒读一次 `sensor..._solar_snapshot`（1 条状态 = 一整帧 JSON）；旧固件自动退回带时间戳模板
/// - 网关帧按 `seq` 去重、按 `partial` / 残差拒收；被拒时保留上一帧，界面显示「同步中…」
/// - 详情：详情页只「声明自己在看哪个设备」，由本 Store 代为轮询，不再自己起定时器
/// - 天气：10 分钟一次，后台取回后合并，不阻塞主轮询
@MainActor
final class TelemetryStore: ObservableObject {

    @Published private(set) var snapshot: SolarData = .empty
    /// 网络/HTTP 层错误（红字）
    @Published private(set) var errorText: String?
    /// 收到回包但被门闸拒了（原因；界面只在持续未通过 ≥8s 后才变黄）
    @Published private(set) var holdReason: String?
    /// 持续被拒超过迟滞阈值 → 才在头部显示黄字「同步中…」。单次 partial（常态 ~20%）不再闪黄。
    @Published private(set) var syncing = false
    /// 是否已经成功读到过至少一帧（区分「正在读取」与「暂无数据」）
    @Published private(set) var didEverLoad = false
    /// 诊断页回放：最近最多 120 条帧判决
    @Published private(set) var frameLog: [FrameLogEntry] = []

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
    private var lastLogKey = ""
    /// 网关帧长时间不前进（同 seq 超过该秒数）判陈旧
    private static let staleAfter: TimeInterval = 25
    /// 连续被拒多久才亮黄字：20 分钟历史里 partial 占比 ~23%、单次驻留约 4s，单次/连续两次不该闪黄
    private static let syncHysteresis: TimeInterval = 8
    private var holdSince: Date?
    /// 缓存写入节流：新帧被接受后最多每 20s 写一次 UserDefaults（原来每 2s 轮询都在编码+写盘）
    private var lastCacheSave = Date(timeIntervalSince1970: 0)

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
            holdSince = nil
            syncing = false
            snapshot = .empty
            didEverLoad = false
            frameLog = []
        }
    }

    // MARK: 同步提示迟滞

    /// 记录一次被拒：保留上一帧数值；只有从首次被拒起持续 ≥8s 仍未通过，才把头部变黄
    private func markHold(_ reason: String) {
        holdReason = reason
        if holdSince == nil { holdSince = Date() }
        evaluateSync()
    }

    private func clearHold() {
        holdReason = nil
        holdSince = nil
        if syncing { syncing = false }
    }

    private func persistSnapshot(_ frame: SolarData) {
        let now = Date()
        guard now.timeIntervalSince(lastCacheSave) >= 20 else { return }
        lastCacheSave = now
        HAClient.saveCache(frame)
    }

    /// 每轮 tick 末尾调用：时间到了但中间没有再被拒，也要把黄字点亮
    private func evaluateSync() {
        guard let since = holdSince else {
            if syncing { syncing = false }
            return
        }
        let on = Date().timeIntervalSince(since) >= Self.syncHysteresis
        if syncing != on { syncing = on }
    }

    private var lastURL = ""
    private var lastToken = ""

    /// 幂等：只允许一个轮询循环
    func start() {
        guard loopTask == nil else { return }
        // 冷启动先用上次缓存渲染（时间戳是缓存的真实读取时刻）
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
            failures = 0
            errorText = nil
            didEverLoad = true

            let judged = fresh
                .withForecastConditions(rainConditions)
                .fillingExternals(from: snapshot)

            if judged.isGatewayFrame {
                applyGatewayFrame(judged)
            } else {
                if let reason = ConsistencyGate.judge(judged) {
                    // 撕裂帧：不覆盖 snapshot，保留上一帧，只挂「同步中」原因
                    markHold(reason)
                    logFrame(judged, verdict: reason, accepted: false)
                } else {
                    clearHold()
                    if judged != snapshot { snapshot = judged }
                    persistSnapshot(judged)
                    logFrame(judged, verdict: "通过", accepted: true)
                }
            }
            scheduleWeather(client)
        } catch {
            failures += 1
            errorText = HAError.describe(error)
            // 连续失败才清空旧读数，避免长期停在固定数字误导
            if failures >= 3, !snapshot.isEmptyReading {
                snapshot = .empty
                clearHold()
            }
        }

        evaluateSync()
        if detailKind != nil {
            await tickDetail()
        }
    }

    /// 网关成帧的落盘规则（P2 核心）：
    /// 1) 残差超容差 → 拒收（帧内跨 1.8~2.9s，斜坡上仍会瞬时对不上）
    /// 2) 同 seq（2s 轮询比 ~5s 帧快，重复读到同一帧）→ 不算异常；仅当帧长时间不前进才判陈旧
    /// 3) 比当前帧更旧的乱序帧 → 忽略
    /// 4) partial=true（一轮没采齐）→ 拒收，保留上一帧
    /// 5) 其余：新完整帧，替换 snapshot
    private func applyGatewayFrame(_ frame: SolarData) {
        if let r = frame.residual, abs(r) > frame.balanceTolerance {
            let reason = "能量不平衡 \(Int(r.rounded()))W"
            markHold(reason)
            logFrame(frame, verdict: reason, accepted: false)
            return
        }
        if frame.seq == snapshot.seq, snapshot.isGatewayFrame {
            let age = frame.frameAt.map { Date().timeIntervalSince($0) } ?? 0
            if age > Self.staleAfter {
                let reason = "快照 \(Int(age))s 未更新"
                markHold(reason)
                logFrame(frame, verdict: reason, accepted: false)
            } else {
                clearHold()
            }
            return
        }
        if snapshot.isGatewayFrame, let nf = frame.frameAt, let of = snapshot.frameAt, nf < of {
            return
        }
        if frame.partial {
            let reason = "本轮未采齐"
            markHold(reason)
            logFrame(frame, verdict: reason, accepted: false)
            return
        }
        clearHold()
        snapshot = frame
        persistSnapshot(frame)
        logFrame(frame, verdict: "通过", accepted: true)
    }

    /// 写诊断回放。同样内容（同 seq + 同判决 + 同关键读数）不重复记，避免 2 秒轮询灌满缓冲。
    private func logFrame(_ f: SolarData, verdict: String, accepted: Bool) {
        let verdictKey = verdict.contains("未更新") ? "快照陈旧" : verdict
        let fp = "\(Int((f.pv1 ?? -1).rounded())),\(Int((f.load ?? -1).rounded())),\(Int((f.grid ?? -1).rounded())),\(Int((f.charge ?? -1).rounded())),\(Int((f.discharge ?? -1).rounded()))"
        let key = "\(f.seq)|\(accepted)|\(verdictKey)|\(fp)"
        if key == lastLogKey { return }
        lastLogKey = key

        let residualText = f.residual.map { String(format: "%.0fW", $0) } ?? "--"
        let detail: String
        if f.isGatewayFrame {
            detail = "seq \(f.seq) · skew \(f.skewMS)ms · 残差 \(residualText) · PV1 \(fmt(f.pv1)) / 负载 \(fmt(f.load))"
        } else {
            detail = "模板路径 · 残差 \(residualText) · 偏斜 \(f.fastSkew.map { String(format: "%.1fs", $0) } ?? "--")"
        }
        let entry = FrameLogEntry(at: Date(),
                                  seq: f.isGatewayFrame ? "\(f.seq)" : "模板",
                                  kind: f.isGatewayFrame ? "网关帧" : "模板",
                                  verdict: verdictKey,
                                  detail: detail,
                                  accepted: accepted)
        frameLog.insert(entry, at: 0)
        if frameLog.count > 120 { frameLog.removeLast(frameLog.count - 120) }
    }

    private func fmt(_ v: Double?) -> String {
        v.map { String(format: "%.0f", $0) } ?? "--"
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
