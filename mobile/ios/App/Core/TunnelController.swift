// 控制隧道扩展：核心（Go 经 TunnelHost，Rust 经 VelumHost）回调这里。调用都发生在核心的后台线程上，可以阻塞，绝不会在主线程。
import Foundation
import Network
import NetworkExtension

final class TunnelController: NSObject, @unchecked Sendable {
    static let group = "group.io.github.foreverwzh.velum"
    static let tunnelBundleID = "io.github.foreverwzh.velum.tunnel"
    private static let startTimeout: TimeInterval = 30

    private let lock = NSLock()
    private var manager: NETunnelProviderManager?
    private var loaded = false
    /// 正在由核心主动启停：这期间的状态变化不是「被系统断开」。
    private var transitioning = false
    private var wasActive = false
    private var checkedDisconnect = false
    private let statusQueue = DispatchQueue(label: "velum.status")
    private var statusObserver: NSObjectProtocol?
    private var statusPending = false
    /// 隧道被系统断开时通知核心。
    private var revoked: (() -> Void)?
    var onRevoked: (() -> Void)? {
        get { lock.withLock { revoked } }
        set { lock.withLock { revoked = newValue } }
    }
    /// 物理网络变了（换了网卡或类型；同一网卡上换 Wi-Fi 也会触发，由引擎按名称去重）。在后台队列上调用。
    private var networkHandler: (() -> Void)?
    var onNetworkChanged: (() -> Void)? {
        get { lock.withLock { networkHandler } }
        set { lock.withLock { networkHandler = newValue } }
    }
    private let networkQueue = DispatchQueue(label: "velum.network")

    /// 断网保护（protect.lockdown）。nil：核心还没回报，沿用已保存的 VPN 配置里的值，不能当成关闭而把它改掉。
    private var lockdownSetting: Bool?
    var lockdown: Bool? {
        get { lock.withLock { lockdownSetting } }
        set { lock.withLock { lockdownSetting = newValue } }
    }

    private let monitor = NWPathMonitor()
    private var path: Network.NWPath?
    /// 第一次网络状态到达：启动时核心立刻会查询，不等就会被当成没有网络。
    private let firstPath = DispatchSemaphore(value: 0)
    private var gotPath = false
    private var lastPhysical = ""

    override init() {
        super.init()
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            let first = lock.withLock { () -> Bool in
                self.path = p
                defer { self.gotPath = true }
                return !self.gotPath
            }
            if first { firstPath.signal() }
            // 隧道接口出现、消失也会触发：物理网卡变了才通知。只有一种例外：在 Wi-Fi 上换了另一个 Wi-Fi
            // 网卡不变、从路径上看不出来，所以在 Wi-Fi 上每次都通知（引擎按「类型|名称|网卡」去重）
            let iface = p.availableInterfaces.first(where: { $0.type != .other })
            let phys = iface.map { "\($0.name)|\($0.type)" } ?? ""
            let changed = lock.withLock { () -> Bool in
                defer { self.lastPhysical = phys }
                return self.lastPhysical != phys
            }
            if !first, changed || iface?.type == .wifi, let f = onNetworkChanged {
                networkQueue.async { f() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "velum.path"))
        // 通知在主线程发出，而 statusChanged 要等 NE 的回调（回调也在主线程）：必须转到后台且不等待。
        // 不能用 addObserver(queue:)：发送方会等观察者执行完，主线程照样被卡住。
        statusObserver = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: nil) { [weak self] note in
            guard let self, let connection = note.object as? NEVPNConnection,
                  let m = lock.withLock({ self.manager }), m.connection === connection else { return }
            scheduleStatusCheck()
        }
    }

    deinit {
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
    }

    private func scheduleStatusCheck() {
        let enqueue = lock.withLock {
            guard !transitioning, !statusPending else { return false }
            statusPending = true
            return true
        }
        guard enqueue else { return }
        statusQueue.async { [weak self] in
            guard let self else { return }
            lock.withLock { self.statusPending = false }
            statusChanged()
        }
    }

    /// App 回到前台时调用：在后台期间隧道可能已被用户或系统断开。
    func reconcile() {
        statusQueue.async { [self] in
            guard !lock.withLock({ transitioning }) else { return }
            // 旧版本建立的隧道还在运行、配置里没有按需连接：补上，不用重新连接
            if let m = reload(), m.connection.status == .connected, !m.isOnDemandEnabled {
                let rule = NEOnDemandRuleConnect()
                rule.interfaceTypeMatch = .any
                m.onDemandRules = [rule]
                m.isOnDemandEnabled = true
                _ = save(m)
            }
            statusChanged(fresh: true)
        }
    }

    private func statusChanged(fresh: Bool = false) {
        guard let m = lock.withLock({ transitioning ? nil : manager }) else {
            // 回到前台时配置可能已经被用户删除。
            let removed = lock.withLock {
                guard fresh, !transitioning, manager == nil, wasActive else { return false }
                wasActive = false
                return true
            }
            if removed { onRevoked?() }
            return
        }
        switch m.connection.status {
        case .connected, .reasserting:
            lock.withLock {
                guard !transitioning, manager === m else { return }
                wasActive = true
                checkedDisconnect = false
            }
        case .disconnected, .invalid:
            // 加载配置也会产生状态通知。每次断开只读一次，按需重连期间保持在线。
            let check = lock.withLock {
                guard !transitioning, manager === m, wasActive, fresh || !checkedDisconnect else { return false }
                checkedDisconnect = true
                return true
            }
            guard check else { return }
            let updated = fresh ? m : reload()
            if let updated, updated.isEnabled, updated.isOnDemandEnabled { return }
            let notify = lock.withLock {
                guard !transitioning, manager === updated, wasActive, checkedDisconnect else { return false }
                wasActive = false
                return true
            }
            if notify { onRevoked?() }
        default: break
        }
    }

    // MARK: 配置

    @discardableResult private func reload() -> NETunnelProviderManager? {
        let sem = DispatchSemaphore(value: 0)
        var found: NETunnelProviderManager?
        NETunnelProviderManager.loadAllFromPreferences { list, _ in
            found = list?.first
            sem.signal()
        }
        sem.wait()
        lock.withLock { manager = found; loaded = true }
        return found
    }

    private func current() -> NETunnelProviderManager? {
        lock.withLock { loaded } ? lock.withLock { manager } : reload()
    }

    /// 第一次保存配置时系统会询问是否允许添加 VPN。
    private func prepared(apns: String) throws -> NETunnelProviderManager {
        let m = current() ?? NETunnelProviderManager()
        let on = lockdown ?? (m.protocolConfiguration?.enforceRoutes ?? false)
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Self.tunnelBundleID
        proto.serverAddress = "Velum"
        proto.providerConfiguration = ["apnsGroup": apns]
        Self.apply(lockdown: on, to: proto)
        m.protocolConfiguration = proto
        m.localizedDescription = "Velum"
        m.isEnabled = true
        // 按需连接：隧道被系统结束（如内存超限）后自动恢复。用户在系统设置里断开时，系统会自己关掉它
        let rule = NEOnDemandRuleConnect()
        rule.interfaceTypeMatch = .any
        m.onDemandRules = [rule]
        m.isOnDemandEnabled = true
        if let saveErr = save(m) { throw Self.describe(saveErr) }
        // 保存后必须重新加载，否则启动时报配置无效
        guard let fresh = reload() else { throw CoreError.message(String(localized: "没有 VPN 配置：再次连接时，在系统弹窗中点“允许”")) }
        return fresh
    }

    private func save(_ m: NETunnelProviderManager) -> Error? {
        let sem = DispatchSemaphore(value: 0)
        var out: Error?
        m.saveToPreferences { out = $0; sem.signal() }
        sem.wait()
        return out
    }

    /// 断网保护：所有流量（含系统忽略路由的）都进隧道，隧道意外断开时系统不放行直连；局域网（打印机、AirPlay）照常可用。
    private static func apply(lockdown on: Bool, to proto: NEVPNProtocol) {
        let push = !VelumFiles.apnsGroup(proto).isEmpty
        proto.includeAllNetworks = on || push
        proto.excludeAPNs = !push
        proto.enforceRoutes = on
        proto.excludeLocalNetworks = on || push
    }

    /// 断网保护改了：写进已保存的 VPN 配置（按需连接自动拉起时不经过 prepared，用的就是它）。
    /// 已经在运行的隧道要重新连接才生效，由调用方决定。还没有配置时只记下，首次连接时写入。
    func setLockdown(_ on: Bool) throws {
        lockdown = on
        guard let m = current(), let proto = m.protocolConfiguration else { return }
        if proto.enforceRoutes == on { return }
        Self.apply(lockdown: on, to: proto)
        m.protocolConfiguration = proto
        if let e = save(m) { throw Self.describe(e) }
        reload()
    }

    private static func describe(_ e: Error) -> Error {
        let n = e as NSError
        if n.domain == NEVPNErrorDomain, n.code == NEVPNError.configurationReadWriteFailed.rawValue {
            return CoreError.message(String(localized: "没有 VPN 权限：再次连接时，在系统弹窗中点“允许”"))
        }
        return e
    }

    // MARK: 核心的宿主（开关隧道、发给扩展的消息、当前网络）

    /// 扩展读取的共享目录（与 AppFiles.home() 下的 tunnel 目录相同）。
    private static var velumPaths: VelumFiles.Paths? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            .map { VelumFiles.Paths(dir: $0.appendingPathComponent("velum/tunnel")) }
    }

    /// 用 velum-engine 时，在 App 进程里把配置编译成路由文件（扩展只加载）。编译错误在这里报给用户。
    private func compileVelum(apns: String) throws {
        guard let p = Self.velumPaths else { return }
        try VelumFiles.ensureCompiled(p, apns: apns)
    }

    func startTunnel() throws {
        lock.withLock { transitioning = true }
        var connected = false
        defer {
            lock.withLock {
                transitioning = false
                wasActive = connected
                checkedDisconnect = false
            }
            if connected { scheduleStatusCheck() }
        }
        let apns = UserDefaults.standard.string(forKey: "apnsGroup") ?? ""
        try compileVelum(apns: apns)
        let m = try prepared(apns: apns)
        do {
            try m.connection.startVPNTunnel()
        } catch {
            throw Self.describe(error)
        }
        let deadline = Date().addingTimeInterval(Self.startTimeout)
        var left = false
        while Date() < deadline {
            switch m.connection.status {
            case .connected:
                connected = true
                return
            case .connecting, .reasserting: left = true
            case .disconnected, .invalid:
                if left { throw lastError(m) ?? CoreError.message(String(localized: "隧道启动失败")) }
            default: break
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        m.connection.stopVPNTunnel()
        throw CoreError.message(String(localized: "等待隧道连接超时"))
    }

    private func lastError(_ m: NETunnelProviderManager) -> Error? {
        guard let session = m.connection as? NETunnelProviderSession else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var out: Error?
        session.fetchLastDisconnectError { out = $0; sem.signal() }
        sem.wait()
        return out
    }

    func stopTunnel() {
        guard let m = current() else { return }
        lock.withLock { transitioning = true; wasActive = false }
        defer { lock.withLock { transitioning = false } }
        // 先关掉按需连接，否则系统会立刻把隧道拉起来
        if m.isOnDemandEnabled {
            m.isOnDemandEnabled = false
            _ = save(m)
        }
        m.connection.stopVPNTunnel()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, m.connection.status != .disconnected, m.connection.status != .invalid {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    func tunnelActive() -> Bool {
        switch current()?.connection.status {
        case .connected, .reasserting: true
        default: false
        }
    }

    /// 发消息给隧道扩展（JSON 进、JSON 出）。
    func call(_ data: Data) throws -> Data {
        // 隧道没在运行时 sendProviderMessage 的回调可能永远不来，每次都要等满 25 秒；
        // 而核心在持读锁时会连续查询几百次（每个策略组、每个成员），切换开关就被一直卡住。
        guard tunnelActive(), let session = current()?.connection as? NETunnelProviderSession else {
            throw CoreError.message(String(localized: "隧道未运行"))
        }
        // 重新加载前先编译（velum-engine）：扩展收到 reload 时直接加载新的路由文件
        if let r = try? JSONSerialization.jsonObject(with: data) as? [String: Any], r["op"] as? String == "reload" {
            try compileVelum(apns: current()?.protocolConfiguration.map(VelumFiles.apnsGroup) ?? "")
        }
        let sem = DispatchSemaphore(value: 0)
        var out: Data?
        try session.sendProviderMessage(data) { out = $0; sem.signal() }
        guard sem.wait(timeout: .now() + 25) == .success, let out else {
            throw CoreError.message(String(localized: "隧道没有响应"))
        }
        return out
    }

    /// 当前的物理网络接口；没有网络时为 nil。
    func physicalInterface() -> NWInterface? {
        if !lock.withLock({ gotPath }), firstPath.wait(timeout: .now() + 1) == .success { firstPath.signal() }
        let p = lock.withLock { path }
        // 隧道开着时列表里也有隧道接口（类型 other），要跳过它才是物理网络
        guard let p, p.status == .satisfied else { return nil }
        return p.availableInterfaces.first(where: { $0.type != .other })
    }

    /// 物理网络的 DNS 服务器。隧道开着时系统解析器返回的是隧道的 DNS，这时用切换前记下的值。
    func physicalDNS(_ iface: NWInterface) -> [String] {
        var dns = Self.resolvers().filter { !$0.hasPrefix("172.19.") && !$0.hasPrefix("fdfe:dcba:") }
        let key = "dns." + iface.name
        if dns.isEmpty { dns = UserDefaults.standard.stringArray(forKey: key) ?? [] }
        else { UserDefaults.standard.set(dns, forKey: key) }
        return dns
    }

    private static func resolvers() -> [String] {
        let size = MemoryLayout<__res_9_state>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<__res_9_state>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size) // res_ninit 要求结构体清零
        let st = raw.assumingMemoryBound(to: __res_9_state.self)
        guard res_9_ninit(st) == 0 else { return [] }
        defer { res_9_ndestroy(st) }
        var addrs = [res_9_sockaddr_union](repeating: res_9_sockaddr_union(), count: 8)
        let n = Int(res_9_getservers(st, &addrs, 8))
        var out: [String] = []
        for i in 0..<max(0, n) {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = withUnsafePointer(to: &addrs[i]) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                }
            }
            if rc == 0 { out.append(String(cString: host)) }
        }
        return out
    }
}
