import SwiftUI

/// 电池容量校准
///
/// 磷酸铁锂（LiFePO4）的电压曲线中段很平，BMS 靠库仑积分算 SOC 会慢慢漂。
/// 校准办法：把 BMS 里的「电池容量」改回电芯真实容量，再做一次完整充放电循环，
/// BMS 会重新学习实际容量并修正 SOC 基准。
///
/// 这个页面把「改容量」这一步搬到 App 里，不用跑到电池旁边用极空 App 操作。
struct BatteryCalibrationView: View {
    let client: HAClient

    @State private var entity: HAClient.BatteryCapacityEntity?
    @State private var targetAh: String = "310"
    @State private var loading = false
    @State private var working = false
    @State private var status: StatusMessage?
    @State private var showConfirm = false

    private struct StatusMessage {
        let text: String
        let isError: Bool
        let at: Date = Date()
    }

    private var targetValue: Double? {
        let cleaned = targetAh
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Double(cleaned), v >= 2, v <= 20000 else { return nil }
        return v
    }

    private var canWrite: Bool {
        entity != nil && targetValue != nil && !working
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: Design.gap) {
                BatteryPowerControlCard(client: client)
                explainCard
                currentCard
                inputCard
                actionCard
                if let status {
                    statusCard(status)
                }
                footerNote
            }
            .padding(.horizontal, Design.padH)
            .padding(.top, 6)
            .padding(.bottom, 28)
        }
        .background(Palette.bg.ignoresSafeArea())
        .navigationTitle("电池控制")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .alert("确认写入容量？", isPresented: $showConfirm) {
            Button("取消", role: .cancel) {}
            Button("写入", role: .destructive) {
                Task { await apply() }
            }
        } message: {
            Text("将把 BMS 的电池容量改为 \(formattedTarget) Ah。\n\n写入后必须做一次完整充放电循环（充满 → 放到低电量 → 再充满），BMS 才会重新学习实际容量并校准 SOC。中途断电或只充一半，SOC 会短暂显示不准。")
        }
    }

    private var formattedTarget: String {
        guard let v = targetValue else { return targetAh }
        return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    // MARK: 说明

    private var explainCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("为什么要校准", systemImage: "info.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.title)
            Text("磷酸铁锂电池电压曲线中段很平，BMS 靠电流积分估算 SOC，用久了会漂。把容量改回电芯真实值后做一次完整充放电，BMS 会重新学习实际容量。")
                .font(.system(size: 12))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .modifier(GlassCard(radius: Design.cardRadius))
    }

    // MARK: 当前值

    private var currentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("BMS 当前容量")
                    .font(Design.label)
                    .foregroundStyle(Palette.dim)
                Spacer()
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.dim)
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

            if let entity {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(entity.value.map { format($0) } ?? "—")
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.text)
                    Text("Ah")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.dim)
                }
                Text(entity.entityID)
                    .font(.system(size: 9.5))
                    .foregroundStyle(Palette.sub.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text(loading ? "读取中…" : "未找到容量实体")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.danger)
                Text("ESP32 固件还是只读版。需要先烧入启用 number 实体的固件，这个页面才有可写的对象。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .modifier(GlassCard(radius: Design.cardRadius))
    }

    // MARK: 输入

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("目标容量")
                .font(Design.label)
                .foregroundStyle(Palette.dim)

            HStack(spacing: 8) {
                TextField("310", text: $targetAh)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Palette.text.opacity(0.08), in: RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous))

                Text("Ah")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.dim)
                    .padding(.trailing, 4)
            }

            HStack(spacing: 8) {
                ForEach([280, 304, 310, 314], id: \.self) { v in
                    Button {
                        targetAh = String(v)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text("\(v)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(targetAh == String(v) ? Palette.bg : Palette.text)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                targetAh == String(v) ? Palette.accent : Palette.text.opacity(0.08),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let v = targetValue, let current = entity?.value, abs(v - current) < 0.5 {
                Text("与当前值相同，写入不会有变化")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.sub)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .modifier(GlassCard(radius: Design.cardRadius))
    }

    // MARK: 操作

    private var actionCard: some View {
        VStack(spacing: 9) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                showConfirm = true
            } label: {
                HStack(spacing: 6) {
                    if working {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Palette.bg)
                    }
                    Text(working ? "写入中…" : "写入 \(formattedTarget) Ah")
                        .font(.system(size: 14, weight: .bold))
                }
                .foregroundStyle(Palette.bg)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    (canWrite ? Palette.accent : Palette.text.opacity(0.15)),
                    in: RoundedRectangle(cornerRadius: Design.controlRadius, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canWrite)

            Button {
                Task { await refreshFromBms() }
            } label: {
                Text("让 BMS 重新上报参数")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.dim)
            }
            .buttonStyle(.plain)
            .disabled(working)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
        .modifier(GlassCard(radius: Design.cardRadius))
    }

    private func statusCard(_ s: StatusMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: s.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(s.isError ? Palette.danger : Palette.accent)
            Text(s.text)
                .font(.system(size: 12))
                .foregroundStyle(s.isError ? Palette.danger : Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .modifier(GlassCard(radius: Design.cardRadius))
    }

    private var footerNote: some View {
        Text("写入的是极空 BMS 的「电池容量」参数（寄存器 0x20）。它只影响 SOC 计算基准，不改保护参数。如果写入后读回值没变，说明 BMS 拒绝了这次写入（部分固件需要参数设置密码），此时仍需用极空官方 App 操作。")
            .font(.system(size: 10.5))
            .foregroundStyle(Palette.sub.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
    }

    // MARK: 逻辑

    private func format(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }

    private func reload() async {
        loading = true
        defer { loading = false }
        do {
            entity = try await client.fetchBatteryCapacityEntity()
        } catch {
            status = StatusMessage(text: "读取失败：\(HAError.describe(error))", isError: true)
        }
    }

    private func refreshFromBms() async {
        working = true
        defer { working = false }
        do {
            try await client.pressRetrieveSettings()
            try await Task.sleep(nanoseconds: 2_500_000_000)
            await reload()
            status = StatusMessage(text: "已请求 BMS 重新上报参数", isError: false)
        } catch {
            status = StatusMessage(text: "请求失败：\(HAError.describe(error))", isError: true)
        }
    }

    private func apply() async {
        guard let entity, let value = targetValue else { return }
        working = true
        defer { working = false }
        do {
            try await client.setBatteryCapacity(entity: entity.entityID, ah: value)
            status = StatusMessage(text: "已发送写入 \(format(value)) Ah", isError: false)

            // 等服务端处理 + BMS 回帧
            try await Task.sleep(nanoseconds: 2_000_000_000)
            try? await client.pressRetrieveSettings()
            try await Task.sleep(nanoseconds: 2_500_000_000)
            await reload()

            if let readBack = entityValue() {
                if abs(readBack - value) < 0.5 {
                    status = StatusMessage(
                        text: "写入成功，BMS 读回 \(format(readBack)) Ah。接下来做一次完整充放电循环即可完成 SOC 校准。",
                        isError: false
                    )
                } else {
                    status = StatusMessage(
                        text: "写入未生效：读回仍是 \(format(readBack)) Ah。BMS 可能拒绝了这次写入（部分固件需要参数设置密码），请用极空官方 App 操作。",
                        isError: true
                    )
                }
            }
        } catch {
            status = StatusMessage(text: "写入失败：\(HAError.describe(error))", isError: true)
        }
    }

    private func entityValue() -> Double? {
        entity?.value
    }
}
