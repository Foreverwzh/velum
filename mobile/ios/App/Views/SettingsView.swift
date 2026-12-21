import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("apnsGroup") private var apnsGroup = ""
    @State private var repairing = false
    @State private var steps: [RepairStep]?

    var body: some View {
        NavigationStack {
            List {
                Section("订阅") {
                    if let s = model.status?.subscription, !s.source.isEmpty {
                        NavigationLink(value: Route.subscriptions) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.name ?? String(localized: "订阅"))
                                Text("\(s.nodes) 个节点 · \(s.groups) 个策略组 · \(s.rules) 条规则")
                                    .font(.footnote).foregroundStyle(.secondary)
                                if let i = s.info { UsageBar(info: i) }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                Section {
                    NavigationLink(value: Route.rules) { Label("本地规则", systemImage: "text.badge.plus") }
                    NavigationLink(value: Route.warnings) {
                        LabeledContent {
                            if (model.status?.warnings ?? 0) > 0 { Text("\(model.status!.warnings)") }
                        } label: {
                            Label("转换提醒", systemImage: "exclamationmark.triangle")
                        }
                    }
                    Picker(selection: Binding(get: { model.status?.routeMode ?? "rule" },
                                              set: { v in Task { await model.setMode(v) } })) {
                        Text("规则分流").tag("rule")
                        Text("全局代理").tag("global")
                        Text("全局直连").tag("direct")
                    } label: {
                        Label("出站模式", systemImage: "arrow.triangle.branch")
                    }
                    Toggle(isOn: Binding(get: { model.status?.domainFirst ?? false },
                                         set: { v in Task { await model.setDomainFirst(v) } })) {
                        Label("域名规则优先", systemImage: "arrow.up.arrow.down")
                    }
                } header: {
                    Text("规则")
                } footer: {
                    Text("先匹配所有域名规则，都没命中才解析 DNS 并匹配 IP 规则，可以少查 DNS。排在前面的 IP 规则不再优先于后面的域名规则。")
                }
                Section {
                    Picker("增强 APNs 代理（实验）", selection: $apnsGroup) {
                        Text("不启用").tag("")
                        let groups = model.status?.groups ?? []
                        if !apnsGroup.isEmpty && !groups.contains(where: { $0.tag == apnsGroup }) {
                            Text("不可用 · \(apnsGroup)").tag(apnsGroup)
                        }
                        ForEach(groups) { group in Text(group.tag).tag(group.tag) }
                    }
                    .disabled(protectBusy || model.status?.tunOn == true)
                } footer: {
                    Text("断开后选择策略组，再从 Velum 连接。所有 App 的 Apple 推送将优先使用该组，请确认组内节点。开启后系统会接管更多流量，隧道意外断开可能中断联网。")
                }
                Section {
                    Toggle(isOn: protectBinding(\.lockdown)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("断网保护")
                                Text("隧道意外断开时，系统拦下所有流量，不放行直连；局域网照常可用。").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "lock.shield") }
                    }
                    .disabled(protectBusy)
                    Toggle(isOn: protectBinding(\.ipv4Only)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("只走 IPv4")
                                Text("不经 IPv6 连接，DNS 不返回 IPv6 地址，避免 IPv6 绕开代理。").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "4.circle") }
                    }
                    .disabled(protectBusy)
                    Toggle(isOn: protectBinding(\.blockQuic)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("阻断 QUIC")
                                Text("拦截 UDP 443，浏览器和 App 随即改用 TCP。").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "bolt.horizontal.circle") }
                    }
                    .disabled(protectBusy)
                    Toggle(isOn: protectBinding(\.remoteDns)) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("DNS 防泄漏")
                                Text("除了按规则直连的域名，域名都经代理解析，本地网络的 DNS 看不到你访问了什么。").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "network.badge.shield.half.filled") }
                    }
                    .disabled(protectBusy)
                    NavigationLink(value: Route.checkup) { Label("泄漏体检", systemImage: "stethoscope") }
                } header: {
                    Text("防泄漏")
                } footer: {
                    if model.reconnecting { Text("正在重新连接，让断网保护生效…") }
                    else { Text("切换断网保护时，已连接的隧道会重新连接一次。") }
                }
                Section {
                    Button {
                        Task {
                            repairing = true
                            steps = try? await model.core.repair()
                            repairing = false
                            await model.refresh()
                        }
                    } label: {
                        HStack {
                            Label("一键修复", systemImage: "wrench.and.screwdriver")
                            Spacer()
                            if repairing { ProgressView() }
                        }
                    }
                    .disabled(repairing)
                    if let steps {
                        ForEach(steps) { st in
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(st.name).font(.subheadline)
                                    if let d = st.detail { Text(d).font(.footnote).foregroundStyle(.secondary) }
                                }
                            } icon: {
                                Image(systemName: !st.ok ? "xmark.circle.fill" : st.warn == true ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                    .foregroundStyle(!st.ok ? Color.err : st.warn == true ? Color.warn : Color.teal500)
                            }
                        }
                    }
                } header: {
                    Text("排查")
                } footer: {
                    if steps == nil { Text("重新拉取订阅和规则、检查隧道、测速，再实际访问一次互联网。") }
                }
                Section("关于") {
                    LabeledContent("版本", value: model.status?.version ?? "—")
                    if NoticesView.available {
                        NavigationLink(value: Route.notices) { Text("第三方组件") }
                    }
                    if model.status?.tunOn == true, model.isRealCore, let m = AppFiles.tunnelMemory() {
                        // 隧道受系统内存上限约束，超过会被杀掉：这里能直接看到离上限还有多远
                        let text = String(format: "%.0f / %.0f / %.0f MB", m.current, m.peak, m.limit)
                        LabeledContent("隧道内存（当前 / 峰值 / 上限）", value: text).monospacedDigit()
                    }
                    if model.status?.tunOn == true, model.isRealCore, let n = AppFiles.tunnelNetwork() {
                        LabeledContent("隧道看到的网络", value: networkText(n))
                    }
                    Link(destination: URL(string: "https://github.com/Foreverwzh/velum")!) {
                        LabeledContent("源代码", value: "GPL-3.0-or-later")
                    }
                    #if DEBUG
                    if model.core is DemoCore { LabeledContent("数据", value: "演示数据") }
                    #endif
                }
            }
            .navigationTitle("设置")
            .velumRoutes()
        }
    }

    private var protectBusy: Bool { model.status == nil || model.reconnecting || model.toggling }

    /// 防泄漏的一个开关：整体替换设置（与核心的接口一致）。
    private func protectBinding(_ kp: WritableKeyPath<ProtectSettings, Bool>) -> Binding<Bool> {
        Binding(get: { model.status?.protect?[keyPath: kp] ?? false },
                set: { v in
                    var p = model.status?.protect ?? ProtectSettings()
                    p[keyPath: kp] = v
                    Task { await model.setProtect(p) }
                })
    }
}

private func networkText(_ n: (kind: String, ssid: String)) -> String {
    switch n.kind {
    case "cellular": String(localized: "蜂窝网络")
    case "wifi": n.ssid.isEmpty ? String(localized: "Wi-Fi（取不到名称）") : "Wi-Fi：\(n.ssid)"
    default: String(localized: "未知")
    }
}

struct UsageBar: View {
    var info: SubInfo

    var body: some View {
        let used = info.upload + info.download
        let frac = info.total > 0 ? min(1, Double(used) / Double(info.total)) : 0
        VStack(alignment: .leading, spacing: 3) {
            ProgressView(value: frac).tint(frac >= 0.9 ? Color.warn : Color.accentColor)
            HStack {
                Text("\(Fmt.bytes(used)) / \(Fmt.bytes(info.total))").monospacedDigit()
                Spacer()
                if let e = info.expire { Text("\(e.formatted(.dateTime.year().month().day())) 到期") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SubscriptionsView: View {
    @Environment(AppModel.self) private var model
    @State private var showAdd = false
    @State private var busy: String?
    @State private var error: String?

    var body: some View {
        List {
            if let e = model.status?.subscription.fetchError, !e.isEmpty {
                Section { Label(e, systemImage: "exclamationmark.triangle.fill").labelStyle(TintedIcon(color: .warn)).font(.footnote) }
            }
            if let error {
                Section { Text(error).font(.footnote).foregroundStyle(Color.err) }
            }
            Section {
                ForEach(model.status?.profiles ?? []) { p in
                    Button {
                        guard !p.active else { return }
                        act(p.id) { try await model.core.activateProfile(id: p.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.tint).opacity(p.active ? 1 : 0)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(p.name).foregroundStyle(.primary)
                                if let f = p.fetchedAt { Text("更新于 \(Fmt.ago(f))").font(.footnote).foregroundStyle(.secondary) }
                                if let i = p.info { UsageBar(info: i) }
                            }
                            if busy == p.id { Spacer(); ProgressView() }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        if !p.active {
                            Button("删除", role: .destructive) { act(p.id) { try await model.core.deleteProfile(id: p.id) } }
                        }
                        Button("更新") { act(p.id) { try await model.core.updateProfile(id: p.id) } }.tint(.accentColor)
                    }
                }
            } footer: {
                Text("点一下切换，左滑更新或删除。正在使用的订阅不能删除。")
            }
        }
        .navigationTitle("订阅")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("添加", systemImage: "plus") { showAdd = true } }
        }
        .sheet(isPresented: $showAdd) {
            NavigationStack {
                SubscriptionForm(cta: String(localized: "添加")) { showAdd = false }
                    .navigationTitle("添加订阅")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { showAdd = false } } }
            }
            .presentationDetents([.medium])
        }
    }

    private func act(_ id: String, _ f: @escaping () async throws -> Status) {
        Task {
            busy = id
            error = nil
            defer { busy = nil }
            do { model.status = try await f() } catch { self.error = error.localizedDescription }
        }
    }
}

/// 订阅地址表单：先拉取校验，通过才保存。
struct SubscriptionForm: View {
    var cta: String
    var intro: String?
    var onDone: () -> Void
    @Environment(AppModel.self) private var model
    @State private var url = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            if let intro {
                Section {
                    Text(intro).font(.subheadline).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }
            }
            Section {
                TextField("https://…", text: $url, axis: .vertical)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                PasteButton(payloadType: String.self) { v in
                    if let s = v.first { Task { @MainActor in url = s.trimmingCharacters(in: .whitespacesAndNewlines) } }
                }
                .labelStyle(.titleAndIcon)
            } header: {
                Text("订阅地址")
            } footer: {
                if let error { Text(error).foregroundStyle(Color.err) } else { Text("Velum 先拉取并校验，通过才保存。地址只留在这台设备上。") }
            }
            Section {
                Button {
                    Task {
                        busy = true
                        error = nil
                        defer { busy = false }
                        do { model.status = try await model.core.addProfile(url: url); onDone() }
                        catch { self.error = error.localizedDescription }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().tint(.white) }
                        Text(busy ? String(localized: "正在校验…") : cta)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .disabled(url.isEmpty || busy)
            }
        }
    }
}

struct LocalRulesView: View {
    @Environment(AppModel.self) private var model
    @State private var items: [OverlayEntry] = []

    var body: some View {
        List {
            ForEach(items) { e in
                VStack(alignment: .leading, spacing: 2) {
                    Text(display(e)).font(.subheadline.monospaced())
                    Text(ruleDetail(e)).font(.footnote).foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("删除", role: .destructive) {
                        Task { _ = try? await model.core.editOverlay(add: false, entry: e); await load() }
                    }
                }
            }
        }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("没有本地规则", systemImage: "text.badge.plus", description: Text("查询一个地址后，可以在结果页添加。"))
            }
        }
        .navigationTitle("本地规则")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func ruleDetail(_ e: OverlayEntry) -> String {
        guard e.kind == "host" else { return String(localized: "直连") }
        let ip = e.ip ?? ""
        return String(localized: "解析为 \(ip)")
    }

    private func display(_ e: OverlayEntry) -> String {
        if e.value.hasPrefix("=") { return e.value.dropFirst() + String(localized: "（仅此域名）") }
        if e.value.hasPrefix(".") { return e.value.dropFirst() + String(localized: "（仅子域）") }
        return e.kind == "domain" ? e.value + String(localized: "（含子域）") : e.value
    }

    private func load() async { items = (try? await model.core.overlayItems()) ?? [] }
}

struct WarningsView: View {
    @Environment(AppModel.self) private var model

    /// 与桌面端相同的分类名。
    private func categoryName(_ c: String) -> String {
        switch c {
        case "node": String(localized: "节点")
        case "provider": String(localized: "节点源")
        case "group": String(localized: "策略组")
        case "rule": String(localized: "规则")
        case "ruleset": String(localized: "规则集")
        case "dns": "DNS"
        case "global": String(localized: "全局")
        case "overlay": String(localized: "本地覆盖")
        case "render": String(localized: "规则与出站")
        default: c
        }
    }

    var body: some View {
        List {
            ForEach(Dictionary(grouping: model.warnings, by: \.category).sorted { $0.key < $1.key }, id: \.key) { cat, items in
                Section(categoryName(cat)) {
                    ForEach(items) { w in
                        VStack(alignment: .leading, spacing: 3) {
                            if let s = w.subject { Text(s).font(.subheadline.monospaced()).lineLimit(2) }
                            Text(w.reason).font(.subheadline)
                            // 订阅里的原文：没有它，「字段未映射」看不出是哪个字段
                            if let text = w.source.text, !text.isEmpty {
                                Text(text).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                            }
                            HStack(spacing: 6) {
                                Text(w.level == "unsupported" ? "不支持" : "已降级").foregroundStyle(w.level == "unsupported" ? Color.err : Color.warn)
                                Text(w.source.location).foregroundStyle(.secondary)
                            }
                            .font(.caption)
                        }
                    }
                }
            }
        }
        .overlay {
            if model.warnings.isEmpty {
                ContentUnavailableView("全部精确转换", systemImage: "checkmark.circle", description: Text("订阅里的内容都按原意生效。"))
            }
        }
        .navigationTitle("转换提醒")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.refreshWarnings() }
    }
}
