import SwiftUI

// MARK: - 储能电池卡片内嵌：充放电 MOS 控制

/// 卡片内可直接点按的充放电通道开关。
///
/// 设计约束：两个 MOS 全断会让电池与逆变器脱开（逆变器可能报"电池未连接"），
/// 所以单独关某一路时若另一路也已断开，会拦下操作。
struct BatteryMOSControls: View {
    let client: HAClient
    let data: SolarData

    @State private var chargingOn = true
    @State private var dischargingOn = true
    @State private var busy = false
    @State private var note: String?
    @State private var noteIsError = false
    @State private var expanded = false

    // 开关状态随主模板一起取回（每 2 秒），不再单独发请求
    private var ready: Bool { data.bmsCharging != nil && data.bmsDischarging != nil }
    private var locked: Bool { busy }

    /// 收起时显示的一行摘要，避免必须展开才知道当前通断状态
    private var summary: String {
        if !ready { return "未接入" }
        return "充 \(chargingOn ? "通" : "断") · 放 \(dischargingOn ? "通" : "断")"
    }

    /// 把主数据里的开关状态同步到本地（写入后有 2 秒的乐观窗口）
    private func sync() {
        if let c = data.bmsCharging { chargingOn = c }
        if let d = data.bmsDischarging { dischargingOn = d }
        if ready, noteIsError { note = nil; noteIsError = false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 默认收起：日常看数据不需要这排按钮，要用时点一下展开
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.batteryblock")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                    Text("充放电控制")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.title)
                    Spacer(minLength: 0)
                    Text(summary)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ready ? Palette.dim : Palette.danger)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.sub)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 7) {
                        mosChip(title: "充电", on: chargingOn) {
                            await push(charge: true, to: !chargingOn)
                        }
                        mosChip(title: "放电", on: dischargingOn) {
                            await push(charge: false, to: !dischargingOn)
                        }
                        if locked {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Palette.dim)
                                .frame(width: 16)
                        }
                    }

                    if let note {
                        Text(note)
                            .font(.system(size: 10.5))
                            .foregroundStyle(noteIsError ? Palette.danger : Palette.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity)
                    } else if !ready {
                        Text("电池未接入或 BMS 离线，通道状态暂时读不到")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear { sync() }
        .onChange(of: data) { sync() }
    }

    // MARK: 视觉

    private func mosChip(title: String, on: Bool, action: @escaping () async -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await action() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "bolt.fill" : "bolt.slash.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 0)
                Text(on ? "通" : "断")
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
            }
            .foregroundStyle(on ? Palette.text : Palette.danger)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(on ? Palette.accent.opacity(0.20) : Palette.danger.opacity(0.13))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(on ? Palette.accent.opacity(0.50) : Palette.danger.opacity(0.40), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(locked || !ready)
    }

    // MARK: 逻辑

    private func push(charge: Bool, to value: Bool) async {
        let entity = charge ? SolarConfig.chargingSwitch : SolarConfig.dischargingSwitch
        // 两个 MOS 同时断开会让电池与逆变器脱开，逆变器可能报"电池未连接"
        if !value {
            let otherOn = charge ? dischargingOn : chargingOn
            if !otherOn {
                noteIsError = true
                note = "不能同时断开两个通道，逆变器会报电池未连接"
                return
            }
        }
        busy = true
        defer { busy = false }
        // 乐观更新
        if charge { chargingOn = value } else { dischargingOn = value }
        do {
            try await client.setBmsSwitch(entity, on: value)
            noteIsError = false
            note = "\(charge ? "充电" : "放电")已\(value ? "接通" : "切断")"
        } catch {
            if charge { chargingOn = !value } else { dischargingOn = !value }
            noteIsError = true
            note = "操作失败：\(HAError.describe(error))"
        }
    }
}

// MARK: - 储能电池卡片内嵌：SOC 校准

/// 把「改 BMS 容量」这一步放进电池卡片，展开即用。
///
/// 磷酸铁锂电压曲线中段很平，BMS 靠库仑积分算 SOC 会漂；
/// 把容量改回电芯真实值 + 一次完整充放电循环，BMS 才会重新学习实际容量。
struct BatteryCalibrationInline: View {
    let client: HAClient
    let data: SolarData

    @State private var expanded = false
    @State private var targetAh = "310"
    @State private var working = false
    @State private var status: (text: String, isError: Bool)?
    @State private var pendingConfirm = false
    @State private var didSeedTarget = false

    /// 当前容量随主模板取回，不再单独请求
    private var currentAh: Double? { data.capacityAh }
    private var hasEntity: Bool { data.capacityAh != nil }

    private var targetValue: Double? {
        let cleaned = targetAh
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Double(cleaned), v >= 2, v <= 20000 else { return nil }
        return v
    }

    private var canWrite: Bool { hasEntity && targetValue != nil && !working }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gauge")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                    Text("SOC 校准")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.title)
                    Spacer(minLength: 0)
                    if working {
                        ProgressView().controlSize(.mini).tint(Palette.dim)
                    } else {
                        Text(currentAh.map { "\(fmt($0)) Ah" } ?? "—")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(Palette.dim)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Palette.sub)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            TextField("310", text: $targetAh)
                                .keyboardType(.decimalPad)
                                .font(.system(size: 17, weight: .bold, design: .rounded))
                                .foregroundStyle(Palette.text)
                                .multilineTextAlignment(.center)
                                .frame(width: 62)
                            Text("Ah")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Palette.dim)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            Palette.text.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )

                        if pendingConfirm {
                            // 第二道确认：按钮变红并显示将要写入的具体数值，6 秒不点自动退回
                            HStack(spacing: 6) {
                                Button {
                                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                                    pendingConfirm = false
                                    Task { await writeCapacity() }
                                } label: {
                                    HStack(spacing: 4) {
                                        if working {
                                            ProgressView().controlSize(.mini).tint(Palette.bg)
                                        }
                                        Text(working ? "写入中" : "确认写入 \(formattedTarget) Ah")
                                            .font(.system(size: 11.5, weight: .bold))
                                    }
                                    .foregroundStyle(Palette.bg)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(
                                        Palette.danger,
                                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(working)

                                Button {
                                    withAnimation(.snappy(duration: 0.18)) { pendingConfirm = false }
                                } label: {
                                    Text("取消")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Palette.dim)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 7)
                                        .background(
                                            Palette.text.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                withAnimation(.snappy(duration: 0.18)) { pendingConfirm = true }
                                autoCancelConfirm()
                            } label: {
                                HStack(spacing: 4) {
                                    if working {
                                        ProgressView().controlSize(.mini).tint(Palette.bg)
                                    }
                                    Text(working ? "写入中" : "写入容量")
                                        .font(.system(size: 11.5, weight: .bold))
                                }
                                .foregroundStyle(Palette.bg)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    (canWrite ? Palette.accent : Palette.text.opacity(0.14)),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canWrite)
                        }
                    }

                    HStack(spacing: 6) {
                        ForEach([280, 304, 310, 314], id: \.self) { v in
                            presetChip(v)
                        }
                        Button {
                            Task { await refreshFromBms() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Palette.dim)
                                .frame(width: 26, height: 22)
                                .background(
                                    Palette.text.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(working)
                    }

                    if let status {
                        Text(status.text)
                            .font(.system(size: 10.5))
                            .foregroundStyle(status.isError ? Palette.danger : Palette.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("改完容量后要做一次完整充放电循环，BMS 才会重新校准 SOC。")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.sub.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onAppear { sync() }
        .onChange(of: data) { sync() }
    }

    /// 首次拿到容量时把输入框预填成当前值；用户改过之后不再覆盖
    private func sync() {
        guard !didSeedTarget, let current = currentAh else { return }
        targetAh = fmt(current)
        didSeedTarget = true
    }

    /// 停在“确认写入”状态超过 6 秒自动退回，避免误点后一直悬着
    private func autoCancelConfirm() {
        Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if pendingConfirm && !working {
                withAnimation(.snappy(duration: 0.18)) { pendingConfirm = false }
            }
        }
    }

    private func presetChip(_ v: Int) -> some View {
        let active = targetAh == String(v)
        return Button {
            targetAh = String(v)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Text("\(v)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? Palette.bg : Palette.dim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    active ? Palette.accent : Palette.text.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(working)
    }

    // MARK: 逻辑

    private var formattedTarget: String {
        guard let v = targetValue else { return targetAh }
        return fmt(v)
    }

    private func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    private func refreshFromBms() async {
        working = true
        defer { working = false }
        do {
            try await client.pressRetrieveSettings()
            try await Task.sleep(nanoseconds: 3_000_000_000)
            status = ("已请求 BMS 重新上报参数，稍后看上方数值", false)
        } catch {
            status = ("请求失败：\(HAError.describe(error))", true)
        }
    }

    private func writeCapacity() async {
        guard let value = targetValue else { return }
        working = true
        defer { working = false }
        do {
            try await client.setBatteryCapacity(entity: SolarConfig.capacityEntity, ah: value)
            status = ("已发送写入 \(fmt(value)) Ah", false)

            try await Task.sleep(nanoseconds: 2_000_000_000)
            try? await client.pressRetrieveSettings()
            try await Task.sleep(nanoseconds: 2_500_000_000)

            // 写操作不频繁，这里单独读一次回显做核对
            let fetched = (try? await client.fetchBatteryCapacityEntity()) ?? nil
            if let readBack = fetched?.value {
                if abs(readBack - value) < 0.5 {
                    status = ("写入成功，BMS 读回 \(fmt(readBack)) Ah。接着做一次完整充放电循环即可完成校准。", false)
                } else {
                    status = ("写入未生效，读回仍是 \(fmt(readBack)) Ah。BMS 可能拒绝了写入（部分固件需参数密码）。", true)
                }
            } else {
                status = ("已写入 \(fmt(value)) Ah，等待 BMS 下次上报后核对", false)
            }
        } catch {
            status = ("写入失败：\(HAError.describe(error))", true)
        }
    }
}
