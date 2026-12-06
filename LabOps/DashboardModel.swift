import Foundation
import Network
import Observation
import os
import UIKit
import WebKit

/// State of the one dashboard web view for this scene. The web view is created once and
/// kept, so folding, unfolding and rotating only resize it.
@MainActor @Observable
final class DashboardModel {
    enum Phase: Equatable {
        case needsSetup, loading, ready, unreachable, untrusted, rejected(Int), failed
    }

    enum KeyChange { case keep, set(String), remove }

    private(set) var phase: Phase = .needsSetup
    private(set) var config: ServerConfig?
    private(set) var hasContent = false
    private(set) var showingProbe = false
    var showingSettings = false
    var pageHandlesSafeAreas: Bool {
        didSet {
            UserDefaults.standard.set(pageHandlesSafeAreas, forKey: Self.safeAreaDefaultsKey)
            applyInsetBehavior()
        }
    }

    var hasKey: Bool { !(config?.accessKey ?? "").isEmpty }

    static var allowLocalHTTP: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private static let safeAreaDefaultsKey = "pageHandlesSafeAreas"
    private static let logger = Logger(subsystem: "LabOps", category: "dashboard")

    @ObservationIgnored private let store: KeychainStore
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastLoadFailed = false
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var storedWebView: WKWebView?
    @ObservationIgnored private let delegate = WebViewDelegate()

    init(store: KeychainStore = .app) {
        self.store = store
        self.pageHandlesSafeAreas = UserDefaults.standard.bool(forKey: Self.safeAreaDefaultsKey)
    }

    // MARK: Web view

    var webView: WKWebView {
        if let storedWebView { return storedWebView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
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
        delegate.model = self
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
        storedWebView = web
        applyInsetBehavior(web)
        return web
    }

    /// Edge-to-edge: the page receives the insets as `env(safe-area-inset-*)` and pads itself.
    /// Inside the safe area: the web view's own insets are zero, so automatic adds nothing.
    private func applyInsetBehavior(_ web: WKWebView? = nil) {
        guard let web = web ?? storedWebView else { return }
        web.scrollView.contentInsetAdjustmentBehavior = pageHandlesSafeAreas ? .never : .automatic
    }

    // MARK: Lifecycle

    /// Called once the scene's view appears; reads the saved server and starts loading.
    func start() {
        guard !started else { return }
        started = true
        do {
            config = try readConfig()
        } catch {
            Self.logger.error("Keychain read failed: \(error.status)")
        }
        startPathMonitor()
        if config == nil {
            phase = .needsSetup
            showingSettings = true
        } else {
            load()
        }
    }

    func load() {
        guard let config else {
            phase = .needsSetup
            endRefreshing()
            return
        }
        showingProbe = false
        phase = .loading
        Self.logger.info("Loading dashboard on \(config.baseURL.host() ?? "?", privacy: .private)")
        webView.load(URLRequest(url: config.requestURL))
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

    func sceneDidEnterBackground() {
        backgroundedAt = Date()
    }

    func sceneDidBecomeActive() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        if config != nil, ReturnPolicy.shouldReload(awayFor: Date().timeIntervalSince(since), lastLoadFailed: lastLoadFailed) {
            reload()
        }
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.networkBecameAvailable()
            }
        }
        monitor.start(queue: DispatchQueue(label: "LabOps.path"))
        pathMonitor = monitor
    }

    private func networkBecameAvailable() {
        if phase == .unreachable { load() }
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
        Self.logger.notice("Dashboard load failed: \(String(describing: failure)) (\(code))")
    }

    func serverRejected(status: Int) {
        lastLoadFailed = true
        hasContent = false
        phase = .rejected(status)
        endRefreshing()
        Self.logger.notice("Server rejected the request: \(status)")
    }

    func contentProcessTerminated() {
        Self.logger.notice("Web content process ended; reloading")
        hasContent = false
        if showingProbe { showProbe() } else { load() }
    }

    func openExternally(_ url: URL, from view: UIView) {
        view.window?.windowScene?.open(url, options: nil, completionHandler: nil)
    }

    private func endRefreshing() {
        storedWebView?.scrollView.refreshControl?.endRefreshing()
    }

    // MARK: Settings

    private func readConfig() throws(KeychainStore.Failure) -> ServerConfig? {
        guard let address = try store.read(.address),
              let url = try? ServerConfig.validate(address: address, allowLocalHTTP: Self.allowLocalHTTP) else { return nil }
        return ServerConfig(baseURL: url, accessKey: try store.read(.accessKey))
    }

    /// Validates and saves the address and key, then loads the dashboard.
    /// Returns a message for the owner when something is wrong.
    func applySettings(address: String, key: KeyChange) -> String? {
        let url: URL
        do {
            url = try ServerConfig.validate(address: address, allowLocalHTTP: Self.allowLocalHTTP)
        } catch {
            return Self.message(for: error)
        }
        var accessKey = config?.accessKey
        do {
            try store.write(url.absoluteString, for: .address)
            switch key {
            case .keep:
                break
            case .set(let value):
                try store.write(value, for: .accessKey)
                accessKey = value
            case .remove:
                try store.delete(.accessKey)
                accessKey = nil
            }
        } catch {
            return "Couldn't save to the Keychain (error \(error.status))."
        }
        config = ServerConfig(baseURL: url, accessKey: accessKey)
        hasContent = false
        load()
        return nil
    }

    static func message(for error: AddressError) -> String {
        switch error {
        case .empty: "Enter the dashboard's address."
        case .missingHost: "The address needs a host name, such as https://name.ts.net/."
        case .unsupportedScheme: "The address must start with https://."
        case .insecureScheme:
            allowLocalHTTP
                ? "Use https://. Plain http:// works only for localhost in Debug builds."
                : "Use https://, such as https://name.ts.net/."
        case .containsKey: "Remove k= from the address and enter the key in Access key instead."
        }
    }

    func clearWebsiteData() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        Self.logger.info("Website data cleared")
        load()
    }

    /// Debug: a bundled page that draws and prints each `env(safe-area-inset-*)` value.
    func showProbe() {
        guard let url = Bundle.main.url(forResource: "SafeAreaProbe", withExtension: "html") else { return }
        showingProbe = true
        phase = .loading
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
}
