import Foundation
import Observation
import UIKit
import WebKit

/// One screen's web view and its load state. The web view is created once and kept,
/// so switching tabs, folding, unfolding and rotating only show, hide or resize it.
@MainActor @Observable
final class WebPane {
    enum Phase: Equatable {
        case idle, loading, ready, unreachable, untrusted, rejected(Int), failed
    }

    let route: DashboardRoute
    private(set) var phase: Phase = .idle
    private(set) var hasContent = false
    private(set) var showingProbe = false

    @ObservationIgnored var needsReload = false
    @ObservationIgnored private(set) var lastLoadFailed = false
    @ObservationIgnored private(set) var hasStarted = false
    /// The last address this pane asked its web view to load.
    @ObservationIgnored private(set) var requestedURL: URL?
    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private let delegate = WebViewDelegate()
    @ObservationIgnored let webView: WKWebView

    init(route: DashboardRoute, app: AppModel) {
        self.route = route
        self.app = app
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default() // shared by every tab: one cookie or pairing covers all
        configuration.allowsInlineMediaPlayback = true
        configuration.dataDetectorTypes = []
        if route == .terminal {
            // The one bridge (D10): only the Terminal tab's page can ask for a Touch ID
            // signature, and only from the terminal's own origin.
            let bridge = DeviceKeyBridge(signer: SecureEnclaveSigner.app) { [weak app] in
                app?.terminalURL.flatMap(TerminalAddress.webOrigin(of:))
            }
            configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: DeviceKeyBridge.name)
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = .labOpsBackground
        web.underPageBackgroundColor = .labOpsBackground
        web.scrollView.backgroundColor = .labOpsBackground
        // The terminal scrolls itself; a bounce or pull-to-refresh would fight it.
        web.scrollView.alwaysBounceVertical = route != .terminal
        web.allowsBackForwardNavigationGestures = false
        #if DEBUG
        web.isInspectable = true
        #endif
        webView = web
        delegate.pane = self
        web.navigationDelegate = delegate
        web.uiDelegate = delegate
        // A refresh control reports a pull as .valueChanged, not .primaryActionTriggered.
        if route != .terminal {
            let refresh = UIRefreshControl()
            refresh.tintColor = .lightGray
            refresh.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
            web.scrollView.refreshControl = refresh
        }
        let settingsGesture = UILongPressGestureRecognizer(target: delegate, action: #selector(WebViewDelegate.openSettingsGesture(_:)))
        settingsGesture.numberOfTouchesRequired = 2
        settingsGesture.minimumPressDuration = 0.8
        settingsGesture.cancelsTouchesInView = false
        settingsGesture.delegate = delegate
        web.addGestureRecognizer(settingsGesture)
    }

    /// Edge-to-edge: the page receives the insets as `env(safe-area-inset-*)` and pads itself.
    /// Inside the safe area: the web view's own insets are zero, so automatic adds nothing.
    func applyInsetBehavior(_ pageHandlesSafeAreas: Bool) {
        webView.scrollView.contentInsetAdjustmentBehavior = pageHandlesSafeAreas ? .never : .automatic
    }

    // MARK: Loading

    /// Called when the pane's view appears: first load, or a reload that was deferred
    /// while the pane was hidden.
    func didAppear() {
        if !hasStarted || needsReload || lastLoadFailed { load() }
    }

    func load() {
        guard let app, let config = app.config else { return }
        hasStarted = true
        needsReload = false
        showingProbe = false
        // The Terminal tab shows the terminal itself, on its own origin (D10).
        let url = route == .terminal ? app.terminalURL : config.requestURL(for: route)
        guard let url else {
            lastLoadFailed = true
            phase = .failed
            return
        }
        phase = .loading
        request(url)
    }

    /// Loads a same-origin URL for this route (a link from another tab), adding the key if it is missing.
    func navigate(to url: URL) {
        // A dashboard link to its terminal view opens the terminal itself.
        if route == .terminal {
            load()
            return
        }
        guard let config = app?.config else { return }
        let hasKey = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "k" } == true
        let target = hasKey ? url : ServerConfig(baseURL: url, accessKey: config.accessKey).requestURL
        // The page on screen differs only by its fragment (the Machines page's
        // #overview, #telemetry, #network): WebKit only changes the fragment, the page
        // follows it on hashchange, and no page load starts or finishes, so the pane
        // keeps its state. Never a reload.
        if hasContent, !lastLoadFailed, !showingProbe,
           NavigationPolicy.isFragmentOnlyChange(from: webView.url, to: target) {
            needsReload = false
            request(target)
            return
        }
        hasStarted = true
        needsReload = false
        showingProbe = false
        phase = .loading
        request(target)
    }

    /// The Terminal tab: loads the terminal's page with a link's fragment (the Machines
    /// page's btop link), as a new page load so the terminal page reads the fragment itself.
    func launch(_ url: URL) {
        hasStarted = true
        needsReload = false
        lastLoadFailed = false // so appearing does not replace this load with a plain one
        showingProbe = false
        phase = .loading
        let sameDocument = NavigationPolicy.isFragmentOnlyChange(from: webView.url, to: url)
        request(url)
        // Only the fragment differs from the page on screen: WebKit would just change the
        // fragment, so reload to give the terminal page a fresh load with it.
        if sameDocument { webView.reload() }
    }

    private func request(_ url: URL) {
        requestedURL = url
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if showingProbe {
            webView.reload()
            return
        }
        if lastLoadFailed || webView.url == nil || !hasContent {
            load()
        } else {
            phase = .loading
            webView.reload()
        }
    }

    // MARK: Web view events (from WebViewDelegate)

    func navigationStarted() {
        if phase != .loading && !hasContent { phase = .loading }
    }

    func navigationFinished() {
        lastLoadFailed = false
        hasContent = true
        phase = .ready
        endRefreshing()
    }

    func navigationFailed(_ error: any Error) {
        endRefreshing()
        guard let failure = LoadFailure.classify(error) else { return }
        lastLoadFailed = true
        hasContent = false
        switch failure {
        case .unreachable: phase = .unreachable
        case .untrustedCertificate: phase = .untrusted
        case .other: phase = .failed
        }
        let code = (error as NSError).code
        AppModel.logger.notice("\(self.route.rawValue) load failed: \(String(describing: failure)) (\(code))")
    }

    func serverRejected(status: Int) {
        lastLoadFailed = true
        hasContent = false
        phase = .rejected(status)
        endRefreshing()
        AppModel.logger.notice("\(self.route.rawValue): server rejected the request: \(status)")
    }

    func contentProcessTerminated() {
        AppModel.logger.notice("\(self.route.rawValue): web content process ended; reloading")
        hasContent = false
        if showingProbe { showProbe() } else { load() }
    }

    private func endRefreshing() {
        webView.scrollView.refreshControl?.endRefreshing()
    }

    /// Debug: a bundled page that draws and prints each `env(safe-area-inset-*)` value.
    func showProbe() {
        guard let url = Bundle.main.url(forResource: "SafeAreaProbe", withExtension: "html") else { return }
        hasStarted = true
        showingProbe = true
        phase = .loading
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}
