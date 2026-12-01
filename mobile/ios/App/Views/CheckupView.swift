// 泄漏体检：核对出口、IPv6、DNS、UDP、WebRTC、时区与断网保护。核心做网络检查，WebRTC 在 WebView 里做。
import SwiftUI

struct CheckupView: View {
    @Environment(AppModel.self) private var model
    @State private var running = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task { await run() }
                } label: {
                    HStack {
                        if model.checkup == nil { Label("开始体检", systemImage: "stethoscope") }
                        else { Label("重新体检", systemImage: "arrow.clockwise") }
                        Spacer()
                        if running { ProgressView() }
                    }
                }
                .disabled(running)
            } footer: {
                if let error { Text(error).foregroundStyle(Color.err) }
                else if running { Text("正在检查，大约需要 20 秒…") }
                else { Text("访问几个公开的检测服务，看看普通 App 和网页能看到的出口、DNS 与 WebRTC 地址是否都经过代理。") }
            }
            if let r = model.checkup {
                Section("出口") {
                    if let e = r.exit {
                        LabeledContent("出口 IP", value: e.ip ?? "—").textSelection(.enabled)
                        if !e.place.isEmpty { LabeledContent("位置", value: e.place) }
                        if let o = e.org, !o.isEmpty { LabeledContent("运营商", value: o) }
                        if let tz = e.timezone, !tz.isEmpty { LabeledContent("时区", value: tz) }
                    } else {
                        Text("没有取到出口").foregroundStyle(.secondary)
                    }
                    if let d = r.direct, let ip = d.ip {
                        LabeledContent("本地网络出口", value: d.place.isEmpty ? ip : "\(ip) · \(d.place)").textSelection(.enabled)
                    }
                }
                Section {
                    ForEach(r.checks) { CheckRow(item: $0) }
                } header: {
                    Text("检查项")
                } footer: {
                    if let t = r.finishedAt {
                        Text("完成于 \(Date(timeIntervalSince1970: TimeInterval(t)).formatted(date: .omitted, time: .standard))")
                    }
                }
            }
        }
        .navigationTitle("泄漏体检")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func run() async {
        running = true
        error = nil
        defer { running = false }
        let core = model.core
        async let report = core.checkup()
        let rtc = await webrtc()
        do {
            var r = try await report
            let item = WebRTCProbe.judge(rtc, exitIP: r.exit?.ip)
            // 放在 UDP（STUN）后面：两项都看 UDP 出口
            let at = r.checks.firstIndex { $0.id == "stun" }.map { $0 + 1 } ?? r.checks.count
            r.checks.insert(item, at: at)
            model.checkup = r
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func webrtc() async -> [String]? {
        #if DEBUG
        if !model.isRealCore { return ["203.0.113.7"] } // 演示数据不发起网络请求
        #endif
        return await WebRTCProbe.candidates()
    }
}

private struct CheckRow: View {
    var item: CheckupItem

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                if let d = item.detail, !d.isEmpty {
                    Text(d).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(spoken)
    }

    private var symbol: String {
        switch item.status {
        case "pass": "checkmark.circle.fill"
        case "warn": "exclamationmark.circle.fill"
        case "fail": "xmark.circle.fill"
        default: "minus.circle.fill"
        }
    }

    private var color: Color {
        switch item.status {
        case "pass": .teal500
        case "warn": .warn
        case "fail": .err
        default: .secondary
        }
    }

    private var spoken: String {
        switch item.status {
        case "pass": String(localized: "通过")
        case "warn": String(localized: "需要留意")
        case "fail": String(localized: "未通过")
        default: String(localized: "跳过")
        }
    }
}
