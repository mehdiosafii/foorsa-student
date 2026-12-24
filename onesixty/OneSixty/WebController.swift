import Network
import SafariServices
import UIKit
import WebKit

/// The one screen of the app: a web view from edge to edge. Before the page is there it looks like the launch screen; without a connection it says so.
final class WebController: UIViewController {
    private let bridge = Bridge()
    private let cover = Cover()
    private let trouble = Trouble()
    private var page: Page!
    private var ground = UIColor.ground
    private var patience: Task<Void, Never>?
    private let network = NWPathMonitor()
    private var begun = false
    /// The old copy of the progress is put back only until the page has come to life.
    private var restoring = true

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ground
        page = makePage()
        for part in [page!, trouble, cover] {
            part.frame = view.bounds
            part.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(part)
        }
        trouble.isHidden = true
        trouble.onAgain = { [weak self] in self?.start() }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self, !self.trouble.isHidden { self.start() } } }
        }
        network.start(queue: .global(qos: .utility))
    }

    /// Not before the view has its place on the screen: a page that loads earlier may never learn how high the clock is.
    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        guard !begun else { return }
        begun = true
        #if DEBUG
        // A test that brings its own beginning wants nothing left of the last one.
        if ProcessInfo.processInfo.environment["ONESIXTY_SEED"] != nil {
            Task {
                await WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                start()
            }
            return
        }
        #endif
        start()
    }

    private func makePage() -> Page {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] ?? "0")+\(info?["CFBundleVersion"] ?? "0")"
        let configuration = WKWebViewConfiguration()
        // Together with WKAppBoundDomains in Info.plist: only so do the pages get their offline copy (a service worker) inside an app.
        configuration.limitsNavigationsToAppBoundDomains = true
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.applicationNameForUserAgent = "Mobile/15E148 OneSixtyApp/\(version)"
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: Bridge.name)
        bridge.host = self

        let page = Page(frame: view.bounds, configuration: configuration)
        page.navigationDelegate = self
        page.uiDelegate = self
        page.allowsBackForwardNavigationGestures = true
        page.allowsLinkPreview = false
        page.isOpaque = false
        page.backgroundColor = ground
        page.underPageBackgroundColor = ground
        // The page reaches under the clock and the home bar and keeps its own distance from them.
        page.scrollView.contentInsetAdjustmentBehavior = .never
        page.scrollView.alwaysBounceHorizontal = false
        page.scrollView.showsHorizontalScrollIndicator = false
        #if DEBUG
        page.isInspectable = true
        #endif
        return page
    }

    private func start() {
        trouble.isHidden = true
        cover.appear()
        restoring = true
        prepareScripts()
        page.load(URLRequest(url: Site.start, timeoutInterval: 25))
        beginPatience()
    }

    /// A page without a voice is still better than a cover that never goes away.
    private func beginPatience() {
        patience?.cancel()
        patience = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard let self, !Task.isCancelled, self.page.url != nil, !self.page.isLoading || self.page.estimatedProgress > 0.5 else { return }
            self.cover.leave()
        }
    }

    /// What runs before the page does: how far it keeps from the edges and, at the start, what it has lost since the last time.
    private func prepareScripts() {
        let scripts = page.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(source: edges, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        if restoring, let script = bridge.vault.script { scripts.addUserScript(script) }
    }

    /// The clock, the notch and the home bar. iOS tells a page about them by itself, but at a first start sometimes too late, and then the page
    /// stood under the clock (iOS 26.5). So the page hears it from here too (`--safe-top` in its style sheet).
    private var edges: String {
        let space = view.safeAreaInsets
        let sides = [("top", space.top), ("bottom", space.bottom), ("left", space.left), ("right", space.right)]
        return "(function(s){\(sides.map { "s.setProperty('--app-\($0.0)','\(Int($0.1.rounded()))px')" }.joined(separator: ";"))})(document.documentElement.style)"
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        guard begun else { return }
        prepareScripts()
        run(edges)
    }

    private func fail() {
        patience?.cancel()
        cover.leave()
        trouble.isHidden = false
        trouble.arrive()
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { ground.resolvedColor(with: traitCollection).isLight ? .darkContent : .lightContent }

    /// Something outside of our own pages: WhatsApp and the like in their own app, everything else on top of ours, with a way back.
    private func open(_ url: URL) {
        guard url.scheme == "https" || url.scheme == "http" else {
            UIApplication.shared.open(url)
            return
        }
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            guard !opened, let self else { return }
            let sheet = SFSafariViewController(url: url)
            sheet.preferredControlTintColor = .ink
            (self.presentedViewController ?? self).present(sheet, animated: true)
        }
    }
}

// MARK: - What the page asks for

extension WebController: BridgeHost {
    func pageIsReady() {
        patience?.cancel()
        cover.leave()
        // From here on the page looks after its progress. Putting the old copy back again would undo a "Delete everything".
        forgetRestore()
    }

    func forgetRestore() {
        restoring = false
        prepareScripts()
    }

    func look(ground color: UIColor?, lock: Bool) {
        page.allowsBackForwardNavigationGestures = !lock
        guard let color, color != ground else { return }
        ground = color
        view.backgroundColor = color
        page.backgroundColor = color
        page.underPageBackgroundColor = color
        setNeedsStatusBarAppearanceUpdate()
    }

    func share(_ things: [Any]) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = Once() // iOS may call twice: for the app in the list, and for the list itself.
            let sheet = UIActivityViewController(activityItems: things, applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, _, _, _ in once.run { done.resume() } }
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
            (presentedViewController ?? self).present(sheet, animated: true)
        }
    }

    func run(_ script: String) { page.evaluateJavaScript(script, completionHandler: nil) }
}

// MARK: - Where the page may go

extension WebController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if let frame = action.targetFrame, !frame.isMainFrame { return .allow }
        switch url.scheme {
        case "https", "http":
            if Site.isOurs(url.host()) { return action.shouldPerformDownload ? .cancel : .allow }
            open(url)
            return .cancel
        case "about", "blob", "data":
            return .allow
        default:
            open(url)
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 500 else { return .allow }
        fail()
        return .cancel
    }

    /// A link that wants a window of its own. Ours open here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if Site.isOurs(url.host()) { webView.load(action.request) } else { open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { failed(error) }
    /// The page was there already and lost its line half way. It has its own words for that.
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { if cover.isUp { failed(error) } }

    private func failed(_ error: any Error) {
        let error = error as NSError
        // Cancelled by a newer load, or by us (102: this one went to another app).
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        fail()
    }

    /// iOS stops the page when memory gets short. It starts again where the learner was: every step is saved.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        bridge.pageIsGone()
        guard webView.url != nil else { start(); return }
        cover.appear()
        restoring = true
        prepareScripts()
        webView.reload()
        beginPatience()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { bridge.pageIsGone() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { run(edges) }

    /// Only when the iPhone's own recorder has failed does the page ask for the microphone itself. The learner has said yes to the app already.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        Site.isOurs(origin.host) && type == .microphone ? .grant : .deny
    }
}

/// Without the bar of arrows above the keyboard: a line of text more on a small screen. A tap beside the text closes the keyboard.
final class Page: WKWebView {
    override var inputAccessoryView: UIView? { nil }
}
