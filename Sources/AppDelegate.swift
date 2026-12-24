import UIKit
import WebKit
import Network

// 纳指管家 iOS 壳：WKWebView + App 内本地 HTTP 服务。
// 固定端口 127.0.0.1:18765 保证 origin 不变，localStorage 持久化；
// /limits.json 优先拉线上最新版，失败回退 bundle 内置版。

let kPort: UInt16 = 18765
let kRemoteLimits = "https://adh1cu.github.io/nasdaq/limits.json"

final class LocalServer {
    static let shared = LocalServer()
    private var listener: NWListener?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: kPort)!)
        guard let listener = try? NWListener(using: params) else {
            started = false
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.listener?.cancel()
                self?.listener = nil
                self?.started = false
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    self?.start()
                }
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .global(qos: .userInitiated))
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self = self, let data = data,
                  let text = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let firstLine = text.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            var path = parts.count > 1 ? String(parts[1]) : "/"
            if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
            self.respond(conn, path: path)
        }
    }

    private func bundled(_ name: String) -> Data? {
        // 直接拼 bundle 路径，不依赖 url(forResource:withExtension:) 对
        // 「全文件名+nil 扩展名」的模糊语义；找不到再走标准拆分查找。
        if let base = Bundle.main.resourceURL {
            let url = base.appendingPathComponent("web").appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) { return data }
        }
        let ns = name as NSString
        if let url = Bundle.main.url(forResource: ns.deletingPathExtension,
                                     withExtension: ns.pathExtension,
                                     subdirectory: "web") {
            return try? Data(contentsOf: url)
        }
        return nil
    }

    private func respond(_ conn: NWConnection, path: String) {
        switch path {
        case "/", "/index.html":
            if let body = bundled("index.html") {
                send(conn, status: "200 OK", type: "text/html; charset=utf-8", body: body)
            } else {
                send(conn, status: "404 Not Found", type: "text/plain; charset=utf-8", body: Data("本地服务没找到资源：\(path)".utf8))
            }
        case "/limits.json":
            fetchRemoteLimits { [weak self] remote in
                guard let self = self else { conn.cancel(); return }
                if let remote = remote {
                    self.send(conn, status: "200 OK", type: "application/json; charset=utf-8", body: remote)
                } else if let body = self.bundled("limits.json") {
                    self.send(conn, status: "200 OK", type: "application/json; charset=utf-8", body: body)
                } else {
                    self.send(conn, status: "404 Not Found", type: "text/plain; charset=utf-8", body: Data("本地服务没找到资源：\(path)".utf8))
                }
            }
        default:
            send(conn, status: "404 Not Found", type: "text/plain; charset=utf-8", body: Data("本地服务没找到资源：\(path)".utf8))
        }
    }

    private func fetchRemoteLimits(_ done: @escaping (Data?) -> Void) {
        guard let url = URL(string: kRemoteLimits) else { done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            if ok, let data = data,
               let s = String(data: data, encoding: .utf8), s.contains("\"funds\"") {
                done(data)
            } else {
                done(nil)
            }
        }.resume()
    }

    private func send(_ conn: NWConnection, status: String, type: String, body: Data) {
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(type)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        // finalMessage + isComplete：数据发完才 FIN。直接 cancel 可能
        // 截断 100KB+ 的 index.html，WKWebView 拿到半截页面判空白。
        conn.send(content: payload, contentContext: .finalMessage,
                  isComplete: true,
                  completion: .contentProcessed { _ in conn.cancel() })
    }
}

final class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private var webView: WKWebView!
    private var retries = 0
    private var pageReady = false
    private var watchdog: DispatchWorkItem?
    private var downloadDest: URL?
    private var lastStatus = 0
    private var probeTries = 0
    private let statusLabel = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.dataDetectorTypes = []

        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        view.addSubview(webView)

        // 加载状态/错误提示：失败时不再只剩黑屏，点一下重试
        statusLabel.text = "正在打开纳指管家…"
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.font = .systemFont(ofSize: 16)
        statusLabel.textColor = .secondaryLabel
        statusLabel.isUserInteractionEnabled = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),
        ])
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(retryLoad)))

        loadHome()
    }

    private func loadHome() {
        LocalServer.shared.start()
        pageReady = false
        view.bringSubviewToFront(statusLabel)
        // 看门狗：10 秒页面还没真正渲染出内容，就把错误文字露出来，
        // 不再静默白屏/黑屏（v1 黑屏、v2 白屏都死在这）。
        watchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, !self.pageReady else { return }
            self.statusLabel.isHidden = false
            self.statusLabel.text = "页面没加载出来（本地服务或网页资源异常）\n点这里重试"
            self.view.bringSubviewToFront(self.statusLabel)
        }
        watchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: item)
        if let url = URL(string: "http://127.0.0.1:\(kPort)/") {
            webView.load(URLRequest(url: url))
        }
    }

    @objc private func retryLoad() {
        retries = 0
        statusLabel.isHidden = false
        statusLabel.text = "正在打开纳指管家…"
        loadHome()
    }

    // 外链（新闻原文等）跳 Safari；站内导航放行；下载走 WKDownload
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           let host = url.host, host != "127.0.0.1" {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        lastStatus = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 0
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    // target=_blank
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            UIApplication.shared.open(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        retries = 0
        probeTries = 0
        probePage()
    }

    // didFinish 只说明请求完成。JS 异步渲染时单次探 innerText 会误报，
    // 延迟复查几次；真空白时把 HTTP 状态和页面标题写进提示，便于定位。
    private func probePage() {
        webView.evaluateJavaScript(
            "[document.title, document.body ? document.body.innerText.trim().length : 0]"
        ) { [weak self] result, _ in
            guard let self = self else { return }
            let arr = result as? [Any]
            let title = arr?.first as? String ?? ""
            let len = (arr?.last as? NSNumber)?.intValue ?? 0
            if len > 0 {
                self.pageReady = true
                self.watchdog?.cancel()
                self.statusLabel.isHidden = true
            } else if self.probeTries < 6 {
                self.probeTries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.probePage()
                }
            } else {
                self.statusLabel.isHidden = false
                self.statusLabel.text = "页面是空白的（HTTP \(self.lastStatus)，标题「\(title)」）\n点这里重试"
                self.view.bringSubviewToFront(self.statusLabel)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // 本地服务刚启动可能还没监听好，重试几次
        if retries < 20 {
            retries += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.loadHome()
            }
        } else {
            statusLabel.isHidden = false
            statusLabel.text = "打开失败：\(error.localizedDescription)\n点这里重试"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        statusLabel.isHidden = false
        statusLabel.text = "打开失败：\(error.localizedDescription)\n点这里重试"
    }

    // 备份导出等下载：存 Documents 后弹分享面板
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var dest = docs.appendingPathComponent(suggestedFilename)
        var i = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            let base = (suggestedFilename as NSString).deletingPathExtension
            let ext = (suggestedFilename as NSString).pathExtension
            dest = docs.appendingPathComponent(ext.isEmpty ? "\(base)-\(i)" : "\(base)-\(i).\(ext)")
            i += 1
        }
        downloadDest = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadDest else { return }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {}
}

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        LocalServer.shared.start()
        return true
    }
}

// 标准 UIScene 生命周期：新系统上只靠 AppDelegate 手工建 window
// 可能根本不显示（停在黑色启动屏），必须由 SceneDelegate 建 window。
// @objc 名与 Info.plist 里的 UISceneDelegateClassName 对应。
@objc(SceneDelegate)
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        LocalServer.shared.start()
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = ViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}
