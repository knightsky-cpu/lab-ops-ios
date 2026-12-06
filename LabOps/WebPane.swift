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
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = .labOpsBackground
        web.underPageBackgroundColor = .labOpsBackground
        web.scrollView.backgroundColor = .labOpsBackground
        web.scrollView.alwaysBounceVertical = true
        web.allowsBackForwardNavigationGestures = false
        #if DEBUG
        web.isInspectable = true
        #endif
        webView = web
        delegate.pane = self
        web.navigationDelegate = delegate
        web.uiDelegate = delegate
        // A refresh control reports a pull as .valueChanged, not .primaryActionTriggered.
        let refresh = UIRefreshControl()
        refresh.tintColor = .lightGray
        refresh.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        web.scrollView.refreshControl = refresh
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
        guard let config = app?.config else { return }
        hasStarted = true
        needsReload = false
        showingProbe = false
        phase = .loading
        webView.load(URLRequest(url: config.requestURL(for: route)))
    }

    /// Loads a same-origin URL for this route (a link from another tab), adding the key if it is missing.
    func navigate(to url: URL) {
        guard let config = app?.config else { return }
        hasStarted = true
        needsReload = false
        showingProbe = false
        phase = .loading
        let hasKey = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "k" } == true
        let target = hasKey ? url : ServerConfig(baseURL: url, accessKey: config.accessKey).requestURL
        webView.load(URLRequest(url: target))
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
