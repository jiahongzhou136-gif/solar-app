import SwiftUI

// MARK: - 诊断页：定位「数据在动但界面不动」还是「数据压根没来」

struct DiagnosticsView: View {
    let baseURL: String
    let token: String
    @ObservedObject var store: TelemetryStore

    @ObservedObject private var diag = DiagnosticsCenter.shared
    @State private var testing = false
    @State private var testResult: String?
    @State private var testIsError = false

    private var ageText: String {
        guard let t = diag.lastSuccessAt else { return "还没有成功过" }
        let s = Int(Date().timeIntervalSince(t))
        if s < 3 { return "刚刚" }
        if s < 60 { return "\(s) 秒前" }
        return "\(s / 60) 分钟前"
    }

    private var failureRate: String {
        guard diag.requestCount > 0 else { return "—" }
        let rate = Double(diag.failureCount) / Double(diag.requestCount) * 100
        return String(format: "%.1f%%", rate)
    }

    var body: some View {
        Form {
            Section {
                let log = store.frameLog
                let accepted = log.filter { $0.accepted }.count
                let partialCount = log.filter { $0.verdict == "本轮未采齐" }.count
                if log.isEmpty {
                    Text("还没有收到过数据帧")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.dim)
                } else {
                    row("最近 \(log.count) 帧", "通过 \(accepted) · 拦截 \(log.count - accepted)", warn: accepted < log.count)
                    row("未采齐（partial）", "\(partialCount) 帧", warn: partialCount > 0)
                    ForEach(log.prefix(8)) { e in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("\(e.kind) #\(e.seq)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.text)
                                Spacer()
                                Text(e.verdict)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(e.accepted ? Palette.dim : Palette.accent)
                            }
                            Text(e.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.dim)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Text(e.at.formatted(date: .omitted, time: .standard))
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.sub)
                        }
                    }
                }
            } header: {
                Text("快照回放")
            } footer: {
                Text("最近 120 帧的通过/拦截记录。拦截时界面保留上一帧，头部显示「同步中…」。")
            }

            Section("连接方式") {
                row("当前通道",
                    HTTPClient.usingFallback ? "自研实现（降级）" : "URLSession（连接池）",
                    warn: HTTPClient.usingFallback)
                if let reason = diag.fallbackReason {
                    Text(reason)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.danger)
                }
            }

            Section("请求统计（本次启动）") {
                row("总请求", "\(diag.requestCount)")
                row("失败", "\(diag.failureCount)", warn: diag.failureCount > 0)
                row("失败率", failureRate, warn: diag.failureCount > 0)
                row("最近一次耗时", String(format: "%.0f ms", diag.lastLatencyMS))
                row("最近成功", ageText, warn: diag.lastSuccessAt == nil)
            }

            if let err = diag.lastError {
                Section("最近一次错误") {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.danger)
                    if let at = diag.lastErrorAt {
                        Text(at.formatted(date: .omitted, time: .standard))
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.dim)
                    }
                }
            }

            Section {
                Button {
                    Task { await selfTest() }
                } label: {
                    HStack {
                        Text(testing ? "自检中…" : "网络自检（发一次模板请求）")
                        Spacer()
                        if testing { ProgressView().controlSize(.mini) }
                    }
                }
                .disabled(testing || baseURL.trimmingCharacters(in: .whitespaces).isEmpty)

                if let result = testResult {
                    Text(result)
                        .font(.system(size: 12))
                        .foregroundStyle(testIsError ? Palette.danger : Palette.dim)
                }
            } header: {
                Text("自检")
            } footer: {
                Text("自检会真实请求一次 HA，用来判断是网络问题还是数据问题。")
            }

            Section {
                Button("重置统计", role: .destructive) {
                    diag.reset()
                    testResult = nil
                }
            }
        }
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, _ value: String, warn: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(warn ? Palette.danger : Palette.dim)
                .monospacedDigit()
        }
        .font(.system(size: 14))
    }

    private func selfTest() async {
        testing = true
        defer { testing = false }
        let base = HAClient.normalize(baseURL)
        guard let url = URL(string: base + "/api/template") else {
            testIsError = true
            testResult = "地址格式不对"
            return
        }
        let headers = [
            "Authorization": "Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))",
            "Content-Type": "application/json"
        ]
        let body = #"{"template":"{{ 1 + 1 }}"}"#.data(using: .utf8) ?? Data()
        let started = Date()
        do {
            let (status, data) = try await HTTPClient.post(url: url, headers: headers, body: body, timeout: 8)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            testIsError = !(200..<300).contains(status)
            testResult = "HTTP \(status) · \(ms) ms · 返回 \(text.prefix(20))"
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            testIsError = true
            testResult = "失败（\(ms) ms）：\(HAError.describe(error))"
        }
    }
}
