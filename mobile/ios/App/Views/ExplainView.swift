// 解释页：一个地址为什么这样走。先给结论（路由链），再给证据（DNS、命中的规则和来源行），最后给行动（本地规则）。
import SwiftUI

struct ExplainView: View {
    var target: String
    @Environment(AppModel.self) private var model
    @State private var r: WhyResponse?
    @State private var error: String?
    @State private var showRule = false
    @ScaledMetric(relativeTo: .body) private var iconWidth = 24
    /// 刚添加的本地规则，可以就地撤销。
    @State private var added: OverlayEntry?

    var body: some View {
        List {
            if let r { content(r) }
            else if let error {
                ContentUnavailableView {
                    Label("无法推演", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("重试") { Task { await load() } }
                }
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
        }
        .navigationTitle(target)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.selectionKey) { await load() } // 换了节点，结论要跟着变
        .sheet(isPresented: $showRule) {
            RuleSheet(target: target) { entry in
                added = entry
                Task { await load() }
            }
        }
    }

    @ViewBuilder private func content(_ r: WhyResponse) -> some View {
        let d = r.report.decision
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(sentence(r)).font(.headline)
                RouteChain(steps: ChainStep.from(r.chain ?? [], ruleIndex: d.ruleIndex))
                if let entry = added {
                    HStack {
                        Label("本地规则已生效", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(Color.teal500)
                        Spacer()
                        Button("撤销") {
                            Task {
                                _ = try? await model.core.editOverlay(add: false, entry: entry)
                                added = nil
                                await load()
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .font(.footnote)
                }
                if d.uncertain == true {
                    Label("结果取决于运行时才知道的信息，实际可能不同", systemImage: "questionmark.circle")
                        .font(.footnote).foregroundStyle(Color.warn)
                }
            }
            .padding(.vertical, 2)
        }

        Section("为什么") {
            if r.report.dns.applicable, let a = r.resolved?.first {
                step("DNS", symbol: "globe") {
                    Text(a).font(.subheadline.monospaced())
                    if let by = r.resolvedBy { Text(resolverName(by)).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            if let e = r.resolveError {
                step("DNS", symbol: "globe") { Text(e).font(.footnote).foregroundStyle(Color.warn) }
            }
            step(d.ruleIndex >= 0 ? String(localized: "规则 #\(d.ruleIndex)") : String(localized: "没有规则命中，走默认出站"), symbol: "checkmark.seal") {
                if let t = d.source.text { Text(t).font(.subheadline.monospaced()).textSelection(.enabled) }
                Text("来自 \(d.source.location)").font(.footnote).foregroundStyle(.secondary)
            }
            let misses = (r.report.rules ?? []).filter { !$0.matched }
            if !misses.isEmpty {
                NavigationLink {
                    RuleTraceList(rules: r.report.rules ?? [])
                } label: {
                    Text("前面 \(misses.count) 条规则未命中").font(.subheadline)
                }
            }
        }

        if let notes = r.report.notes, !notes.isEmpty {
            Section("说明") { ForEach(notes, id: \.self) { Text($0).font(.footnote) } }
        }

        let real = model.connections.filter { $0.host == target }.prefix(3)
        if !real.isEmpty {
            Section {
                ForEach(Array(real)) { c in
                    NavigationLink(value: Route.connection(c)) { ConnectionRow(c: c) }
                }
            } header: {
                Text("最近的真实连接")
            } footer: {
                if real.contains(where: { $0.chain != (r.chain ?? []) }) {
                    Text("和上面的推演不同，可能是规则或线路变化之前的连接。")
                }
            }
        }

        Section {
            Button("添加本地规则…", systemImage: "plus.circle") { showRule = true }
        } footer: {
            Text("本地规则优先于订阅，可以让这个地址直连、走指定的策略组，或拦截。")
        }
    }

    private func resolverName(_ by: String) -> String {
        switch by {
        case "engine": String(localized: "按 Velum 的 DNS 规则解析")
        case "user": String(localized: "你指定的地址")
        default: String(localized: "由 \(by) 解析")
        }
    }

    private func sentence(_ r: WhyResponse) -> String {
        guard let last = r.chain?.last else { return String(localized: "没有匹配的线路") }
        if last == "DIRECT" { return String(localized: "直连，不经过节点") }
        if last == "REJECT" || last.hasPrefix("reject") { return String(localized: "被规则拦截") }
        return String(localized: "经 \(last) 转发")
    }

    private func step<C: View>(_ title: String, symbol: String, @ViewBuilder content: () -> C) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: iconWidth)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func load() async {
        do { r = try await model.core.why(target: target); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// 规则逐条推演：未命中的原因，以及最后命中的那一条。
struct RuleTraceList: View {
    var rules: [RuleTrace]

    var body: some View {
        List(rules) { t in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("#\(t.index)").font(.footnote.monospaced()).foregroundStyle(Color.info)
                    Text(t.reason).font(.footnote).foregroundStyle(t.matched ? Color.teal500 : .secondary)
                    Spacer()
                    if t.matched { Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.teal500) }
                }
                if let x = t.source.text { Text(x).font(.footnote.monospaced()).lineLimit(2) }
                Text(t.source.location).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("规则推演")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 添加本地规则：直连、走指定的策略组或节点、拦截、指定 IP。
struct RuleSheet: View {
    var target: String
    var onDone: (OverlayEntry) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var action = "direct"
    @State private var base = ""
    @State private var scope = "suffix"
    @State private var ip = ""
    @State private var via = ""
    @State private var saving = false
    @State private var error: String?

    private var isIP: Bool { Fmt.isIP(target) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("动作", selection: $action) {
                        Text("直连").tag("direct")
                        if !model.groups.isEmpty { Text("走代理").tag("route") }
                        Text("拦截").tag("reject")
                        if !isIP { Text("指定 IP").tag("host") }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                if action == "route" {
                    Section {
                        Picker("经", selection: $via) {
                            Section("策略组") { ForEach(model.groups) { Text($0.tag).tag($0.tag) } }
                            Section("节点") { ForEach(nodes, id: \.self) { Text($0).tag($0) } }
                        }
                        .pickerStyle(.navigationLink)
                    }
                }
                if !isIP {
                    Section("范围") {
                        if action != "host" {
                            Picker("域名", selection: $base) {
                                ForEach(Fmt.parents(target), id: \.self) { Text($0).tag($0) }
                            }
                            Picker("匹配", selection: $scope) {
                                Text("含子域").tag("suffix")
                                Text("仅此域名").tag("exact")
                                Text("仅子域").tag("sub")
                            }
                        } else {
                            LabeledContent("域名", value: target)
                            TextField("IP 地址", text: $ip)
                                .keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                }
                Section {
                    Text(summary).font(.footnote)
                } header: {
                    Text("将写入本地规则")
                } footer: {
                    if let error { Text(error).foregroundStyle(Color.err) }
                }
            }
            .navigationTitle("本地规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("添加") { Task { await save() } }.disabled(action == "host" && ip.isEmpty)
                    }
                }
            }
            .onAppear {
                if base.isEmpty { base = Fmt.parents(target).last ?? target }
                if via.isEmpty { via = model.primaryGroup?.tag ?? "" }
            }
        }
        .presentationDetents([.fraction(0.68), .large]) // 要写入的内容不用上拉就能看到
    }

    private var entry: OverlayEntry {
        let value = isIP ? target : ["suffix": "", "exact": "=", "sub": "."][scope]! + base
        if action == "route" { return OverlayEntry(kind: "route", value: value, target: via) }
        if action == "reject" { return OverlayEntry(kind: "route", value: value, target: "REJECT") }
        if isIP { return OverlayEntry(kind: "cidr", value: target) }
        if action == "host" { return OverlayEntry(kind: "host", value: target, ip: ip.trimmingCharacters(in: .whitespaces)) }
        return OverlayEntry(kind: "domain", value: value)
    }

    /// 各策略组里的节点（去掉策略组自己和内置出口）。
    private var nodes: [String] {
        var seen = Set(model.groups.map(\.tag) + ["DIRECT", "REJECT"])
        return model.groups.flatMap(\.members).filter { seen.insert($0).inserted }
    }

    private var summary: String {
        if action == "host" {
            let shown = ip.isEmpty ? "…" : ip
            return String(localized: "\(target) 解析为 \(shown)")
        }
        let what: String
        switch isIP ? "ip" : scope {
        case "ip": what = target
        case "exact": what = String(localized: "仅 \(base)")
        case "sub": what = String(localized: "\(base) 的子域")
        default: what = String(localized: "\(base) 及其子域")
        }
        switch action {
        case "route": return String(localized: "\(what) 经 \(via)")
        case "reject": return String(localized: "拦截 \(what)")
        default: return String(localized: "\(what) 直连")
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            _ = try await model.core.editOverlay(add: true, entry: entry)
            onDone(entry)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
