// 泄漏体检的 WebRTC 一项：核心测不了浏览器的 ICE 收集，由界面在 WKWebView 里跑 RTCPeerConnection，
// 收集约 8 秒的 srflx 候选（STUN 服务器看到的公网地址），再和出口 IP 比较。与桌面端的判定相同。
import Foundation
import Network
import WebKit

@MainActor
enum WebRTCProbe {
    private static let script = """
    const pc = new RTCPeerConnection({ iceServers: [{ urls: 'stun:stun.cloudflare.com:3478' }] });
    const found = new Set();
    pc.onicecandidate = (e) => {
      const c = e.candidate && e.candidate.candidate;
      if (!c) return;
      // candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type> ...
      const p = c.split(' ');
      if (p[7] === 'srflx') found.add(p[4]);
    };
    pc.createDataChannel('velum');
    await pc.setLocalDescription(await pc.createOffer());
    await new Promise((done) => {
      setTimeout(done, 8000);
      pc.onicegatheringstatechange = () => { if (pc.iceGatheringState === 'complete') done(); };
    });
    pc.close();
    return Array.from(found);
    """

    /// srflx 候选的地址；WebView 不支持或出错时为 nil。
    static func candidates() async -> [String]? {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        let loader = PageLoader()
        web.navigationDelegate = loader
        // https 源才是安全上下文；页面是空的，不发起任何请求
        web.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://velum.invalid/"))
        guard await loader.wait() else { return nil }
        do {
            let r = try await web.callAsyncJavaScript(script, contentWorld: .page)
            return (r as? [Any])?.compactMap { $0 as? String }
        } catch {
            return nil
        }
    }

    /// 判定：srflx 的 IPv4 候选都等于出口 IP → pass；出现其他公网地址或 IPv6 srflx → fail；没有候选 → warn。
    static func judge(_ addrs: [String]?, exitIP: String?) -> CheckupItem {
        let title = "WebRTC"
        guard let addrs else {
            return CheckupItem(id: "webrtc", status: "skip", title: title, detail: String(localized: "这台设备上的 WebView 不支持 WebRTC 检测"))
        }
        let list = Array(Set(addrs)).sorted()
        if list.isEmpty {
            return CheckupItem(id: "webrtc", status: "warn", title: title, detail: String(localized: "没有收集到公网候选：UDP 不通，不会经 WebRTC 泄漏，但视频通话可能用不了"))
        }
        let joined = list.joined(separator: ", ")
        let leaked = list.filter { a in IPv6Address(a) != nil || a != exitIP }
        if leaked.isEmpty {
            return CheckupItem(id: "webrtc", status: "pass", title: title, detail: String(localized: "公网候选 \(joined)，与出口相同"))
        }
        if exitIP == nil {
            return CheckupItem(id: "webrtc", status: "warn", title: title, detail: String(localized: "公网候选 \(joined)；没有取到出口 IP，无法比较"))
        }
        return CheckupItem(id: "webrtc", status: "fail", title: title,
                           detail: String(localized: "网页可经 WebRTC 看到 \(leaked.joined(separator: ", "))，与出口不同"))
    }
}

/// 等页面加载完（或失败）。
@MainActor
private final class PageLoader: NSObject, WKNavigationDelegate {
    private var done: CheckedContinuation<Bool, Never>?
    private var result: Bool?

    func wait() async -> Bool {
        if let result { return result }
        // 空页面应当立刻加载完：5 秒还没有就算 WebView 不可用，不让体检一直等
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.finish(false)
        }
        return await withCheckedContinuation { done = $0 }
    }

    private func finish(_ ok: Bool) {
        guard result == nil else { return }
        result = ok
        done?.resume(returning: ok)
        done = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
}
