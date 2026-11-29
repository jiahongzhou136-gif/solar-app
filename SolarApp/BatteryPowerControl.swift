import SwiftUI

/// BMS 充放电 MOS 控制卡片
///
/// 用途：SOC 校准期间手动切通道 ——
///   充电阶段：只充不放（关 discharging）
///   满电转放电：关 charging、开 discharging
///
/// 注意：两个 MOS 都关会让电池与逆变器完全脱开，逆变器可能报"电池未连接"，
/// 所以界面上不提供"全部断开"，只提供「只充电 / 只放电 / 双向」三个快捷组合。
struct BatteryPowerControlCard: View {
    let client: HAClient

    @State private var chargingEntity: String?
    @State private var dischargingEntity: String?
    @State private var chargingOn = true
    @State private var dischargingOn = true
    @State private var loading = false
    @State private var busy = false
    @State private var message: String?
    @State private var messageIsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if chargingEntity == nil && !loading {
                Text("未找到 bms_charging / bms_discharging 实体。固件需要启用 jk_bms_ble 的 switch 段。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                toggleRow(title: "充电", on: $chargingOn, icon: "bolt.fill") { newValue in
                    await push(charging: newValue)
                }
                toggleRow(title: "放电", on: $dischargingOn, icon: "bolt.slash.fill") { newValue in
                    await pushDischarging(newValue)
                }

                quickActions

                if let message {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(messageIsError ? Palette.danger : Palette.accent)
                        Text(message)
                            .font(.system(size: 11))
                            .foregroundStyle(messageIsError ? Palette.danger : Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Text("关闭 MOS 会物理切断电流通道。校准充电时关放电，满电后改关充电、开放电。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.sub.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .modifier(GlassCard(radius: Design.cardRadius))
        .task { await reload() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "bolt.batteryblock")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.accent)
            Text("充放电控制")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.title)
            Spacer()
            if loading || busy {
                ProgressView().controlSize(.small).tint(Palette.dim)
            } else {
                Button {
                    Task { await reload() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.dim)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggleRow(
        title: String,
        on: Binding<Bool>,
        icon: String,
        action: @escaping (Bool) async -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(on.wrappedValue ? Palette.accent : Palette.sub)
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
            Spacer()
            Text(on.wrappedValue ? "已接通" : "已切断")
                .font(.system(size: 11))
                .foregroundStyle(on.wrappedValue ? Palette.dim : Palette.danger)
            Toggle("", isOn: Binding(
                get: { on.wrappedValue },
                set: { newValue in
                    on.wrappedValue = newValue
                    Task { await action(newValue) }
                }
            ))
            .labelsHidden()
            .tint(Palette.accent)
            .disabled(busy || loading || chargingEntity == nil)
        }
    }

    private var quickActions: some View {
        HStack(spacing: 7) {
            quickButton("只充电") { await apply(charge: true, discharge: false) }
            quickButton("只放电") { await apply(charge: false, discharge: true) }
            quickButton("双向开启") { await apply(charge: true, discharge: true) }
        }
    }

    private func quickButton(_ title: String, action: @escaping () async -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task { await action() }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Palette.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy || loading || chargingEntity == nil)
    }

    // MARK: 逻辑

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            let map = try await client.fetchBmsSwitchStates()
            if let c = map["bms_charging"] {
                chargingEntity = c.entity
                chargingOn = c.isOn
            } else {
                chargingEntity = nil
            }
            if let d = map["bms_discharging"] {
                dischargingEntity = d.entity
                dischargingOn = d.isOn
            } else {
                dischargingEntity = nil
            }
            message = nil
        } catch {
            messageIsError = true
            message = "读取状态失败：\(HAError.describe(error))"
        }
    }

    private func push(charging: Bool) async {
        guard let entity = chargingEntity else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.setBmsSwitch(entity, on: charging)
            messageIsError = false
            message = "充电已\(charging ? "接通" : "切断")"
        } catch {
            chargingOn = !charging   // 回滚
            messageIsError = true
            message = "操作失败：\(HAError.describe(error))"
        }
    }

    private func pushDischarging(_ value: Bool) async {
        guard let entity = dischargingEntity else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.setBmsSwitch(entity, on: value)
            messageIsError = false
            message = "放电已\(value ? "接通" : "切断")"
        } catch {
            dischargingOn = !value   // 回滚
            messageIsError = true
            message = "操作失败：\(HAError.describe(error))"
        }
    }

    private func apply(charge: Bool, discharge: Bool) async {
        busy = true
        defer { busy = false }
        do {
            if let c = chargingEntity, charge != chargingOn {
                try await client.setBmsSwitch(c, on: charge)
                chargingOn = charge
            }
            if let d = dischargingEntity, discharge != dischargingOn {
                try await client.setBmsSwitch(d, on: discharge)
                dischargingOn = discharge
            }
            messageIsError = false
            message = "已切换为「\(modeText(charge: charge, discharge: discharge))」"
        } catch {
            messageIsError = true
            message = "切换失败：\(HAError.describe(error))"
            await reload()
        }
    }

    private func modeText(charge: Bool, discharge: Bool) -> String {
        switch (charge, discharge) {
        case (true, false): return "只充电"
        case (false, true): return "只放电"
        case (true, true): return "双向开启"
        default: return "全部断开"
        }
    }
}
