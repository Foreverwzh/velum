// velum-engine 的文件，App 与隧道扩展共用：
// App 的控制面（VelumCore）写 meta.json（engine 为 velum 时）与 velum-ir.json / velum-rule-sets.json / velum-meta.json；
// 这里把它们编译成路由文件（App 进程里编译，扩展只加载；扩展发现产物缺失或过期时自己编译兜底）。
import Foundation
import NetworkExtension
import VelumEngine

enum VelumFiles {
    static let engineName = "velum"

    struct Meta: Decodable {
        var engine: String?
        var hash: String
        var routes: [String]?
    }

    struct Paths {
        let dir: URL
        var meta: URL { dir.appendingPathComponent("meta.json") }
        var ir: URL { dir.appendingPathComponent("velum-ir.json") }
        var ruleSets: URL { dir.appendingPathComponent("velum-rule-sets.json") }
        var ruleMeta: URL { dir.appendingPathComponent("velum-meta.json") }
        var experimental = false
        private var prefix: String { experimental ? "velum-apns" : "velum" }
        var router: URL { dir.appendingPathComponent(prefix + "-router.vrrt") }
        var rules: URL { dir.appendingPathComponent(prefix + "-rules.vrdb") }
        /// 编译产物对应的 meta 摘要：与 meta.json 的 hash 不同就要重新编译。
        var stamp: URL { dir.appendingPathComponent(prefix + "-compiled.txt") }
        var fakeIPCache: URL { dir.appendingPathComponent("velum-fakeip.bin") }
    }

    static func meta(_ p: Paths) -> Meta? {
        guard let d = try? Data(contentsOf: p.meta) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: d)
    }

    /// 配置要求用 velum-engine。
    static func selected(_ p: Paths) -> Bool { meta(p)?.engine == engineName }

    /// 让下一次 ensureCompiled 重新编译（引擎升级后路由文件格式不兼容时）。
    static func invalidate(_ p: Paths) {
        try? FileManager.default.removeItem(at: p.stamp)
    }

    /// 引擎报路由文件无效（格式版本不符等）。
    static func isStaleRouter(_ message: String) -> Bool { message.contains("路由文件无效") }

    static func apnsGroup(_ proto: NEVPNProtocol) -> String {
        (proto as? NETunnelProviderProtocol)?.providerConfiguration?["apnsGroup"] as? String ?? ""
    }

    // https://support.apple.com/102266 — 只代理推送服务网段，不接管整个 17/8。
    static func pushRules(_ group: String) -> [[String: Any]] {
        let ranges = ["17.249.0.0/16", "17.252.0.0/16", "17.57.144.0/22", "17.188.128.0/18",
                      "17.188.20.0/23", "2620:149:a44::/48", "2403:300:a42::/48",
                      "2403:300:a51::/48", "2a01:b740:a42::/48"]
        let conditions: [[String: Any]] = [["domain_suffix": ["push.apple.com"]],
                                         ["ip_cidr": ranges, "no_resolve": true]]
        return conditions.map { condition in
            var c = condition
            c["network"] = ["tcp"]
            c["port"] = [5223, 443]
            return ["cond": c, "action": ["kind": "route", "target": group]]
        }
    }

    // 保留握手前的 IPv6、QUIC 拒绝规则以及 DNS 接管位置。
    static func pushOffset(_ ir: [String: Any]) -> Int {
        max(ir["sniff_after"] as? Int ?? 0, ir["hijack_dns_after"] as? Int ?? 0)
    }

    static func withPushRules(_ data: Data, group: String) throws -> Data {
        guard !group.isEmpty else { return data }
        guard var ir = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let groups = ir["groups"] as? [[String: Any]],
              groups.contains(where: { $0["tag"] as? String == group }) else {
            throw NSError(domain: "Velum", code: 3, userInfo: [NSLocalizedDescriptionKey:
                String(localized: "APNs 策略组不可用，请在设置中重新选择或关闭增强 APNs 代理。")])
        }
        var rules = ir["rules"] as? [[String: Any]] ?? []
        let offset = pushOffset(ir)
        guard (0...rules.count).contains(offset) else { throw CocoaError(.fileReadCorruptFile) }
        rules.insert(contentsOf: pushRules(group), at: offset)
        ir["rules"] = rules
        return try JSONSerialization.data(withJSONObject: ir)
    }

    // 引擎用规则下标查询连接来源，插入规则时同步移动原订阅的下标映射。
    static func metadata(_ p: Paths, apns: String, config: Data) throws -> Data {
        let data = try Data(contentsOf: p.ruleMeta)
        guard !apns.isEmpty else { return data }
        var meta = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let count = pushRules(apns).count
        let offset = pushOffset(try JSONSerialization.jsonObject(with: config) as? [String: Any] ?? [:])
        var indices = meta["rule_index"] as? [Int] ?? []
        var sources = meta["rule_sources"] as? [Any] ?? []
        guard (0...min(indices.count, sources.count)).contains(offset) else { throw CocoaError(.fileReadCorruptFile) }
        indices.insert(contentsOf: Array(repeating: -2, count: count), at: offset)
        meta["rule_index"] = indices
        let source = ["kind": "velum", "text": "APNs → " + apns]
        sources.insert(contentsOf: Array<Any>(repeating: source, count: count), at: offset)
        meta["rule_sources"] = sources
        return try JSONSerialization.data(withJSONObject: meta)
    }

    /// 内核是 velum-engine 且编译产物缺失或过期时编译。返回是否用 velum-engine。
    @discardableResult
    static func ensureCompiled(_ paths: Paths, apns: String) throws -> Bool {
        let p = Paths(dir: paths.dir, experimental: !apns.isEmpty)
        guard let m = meta(p), m.engine == engineName else { return false }
        let stamp = apns.isEmpty ? m.hash : m.hash + ":apns-v1:" + apns
        let fm = FileManager.default
        if fm.fileExists(atPath: p.router.path), fm.fileExists(atPath: p.rules.path),
           (try? String(contentsOf: p.stamp, encoding: .utf8)) == stamp {
            return true
        }
        let ir = try withPushRules(Data(contentsOf: p.ir), group: apns)
        let sets = (try? Data(contentsOf: p.ruleSets)) ?? Data()
        var msg = [CChar](repeating: 0, count: 512)
        let ok = ir.withUnsafeBytes { i in
            sets.withUnsafeBytes { s in
                velum_compile(i.bindMemory(to: UInt8.self).baseAddress, i.count,
                              s.bindMemory(to: UInt8.self).baseAddress, s.count,
                              p.router.path, p.rules.path, &msg, msg.count)
            }
        }
        guard ok else {
            throw NSError(domain: "io.github.foreverwzh.velum", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "编译路由失败：\(String(cString: msg))")])
        }
        try stamp.write(to: p.stamp, atomically: true, encoding: .utf8)
        return true
    }
}
