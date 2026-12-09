import Foundation
import Network
import Observation
import os
import UIKit
import WebKit

/// App-wide state for one scene: the server, the selected tab, Settings, and the
/// per-route web panes. Each pane is created when its tab is first built and then kept.
@MainActor @Observable
final class AppModel {
    enum KeyChange { case keep, set(String), remove }

    private(set) var config: ServerConfig?
    var selectedTab: AppTab = .machines
    var morePath: [DashboardRoute] = []
    var showingSettings = false
    var pageHandlesSafeAreas: Bool {
        didSet {
            UserDefaults.standard.set(pageHandlesSafeAreas, forKey: Self.safeAreaDefaultsKey)
            panes.values.forEach { $0.applyInsetBehavior(pageHandlesSafeAreas) }
        }
    }

    var hasKey: Bool { !(config?.accessKey ?? "").isEmpty }

    /// The lab terminal: the dashboard's host on port 8443 (D10). Nil without an HTTPS dashboard.
    var terminalURL: URL? { config.flatMap { TerminalAddress.url(forDashboard: $0.baseURL) } }

    /// The route on screen now, if the visible screen is a web page.
    var visibleRoute: DashboardRoute? {
        switch selectedTab {
        case .machines: .machines
        case .pipeline: .pipeline
        case .graph: .graph
        case .terminal: .terminal
        case .more: morePath.last
        }
    }

    static var allowLocalHTTP: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    private static let safeAreaDefaultsKey = "pageHandlesSafeAreas"
    static let logger = Logger(subsystem: "LabOps", category: "dashboard")

    @ObservationIgnored private let store: KeychainStore
    @ObservationIgnored private var panes: [DashboardRoute: WebPane] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?

    init(store: KeychainStore = .app) {
        self.store = store
        self.pageHandlesSafeAreas = UserDefaults.standard.bool(forKey: Self.safeAreaDefaultsKey)
    }

    /// The pane for a route, created on first use. Creating one does not load it;
    /// a pane loads when its view appears.
    func pane(_ route: DashboardRoute) -> WebPane {
        if let pane = panes[route] { return pane }
        let pane = WebPane(route: route, app: self)
        pane.applyInsetBehavior(pageHandlesSafeAreas)
        panes[route] = pane
        return pane
    }

    // MARK: Lifecycle

    /// Called once the scene's view appears; reads the saved server.
    func start() {
        guard !started else { return }
        started = true
        do {
            config = try readConfig()
        } catch {
            Self.logger.error("Keychain read failed: \(error.status)")
        }
        startPathMonitor()
        if config == nil { showingSettings = true }
    }

    func sceneDidEnterBackground() {
        backgroundedAt = Date()
    }

    /// Back from the background: after a long absence the visible pane reloads now and
    /// every other loaded pane reloads when it is next shown (PLAN.md D4).
    func sceneDidBecomeActive() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        let away = Date().timeIntervalSince(since)
        for (route, pane) in panes where pane.hasStarted {
            guard ReturnPolicy.shouldReload(awayFor: away, lastLoadFailed: pane.lastLoadFailed) else { continue }
            if route == visibleRoute { pane.reload() } else { pane.needsReload = true }
        }
    }

    func reloadVisible() {
        guard let route = visibleRoute else { return }
        pane(route).reload()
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
        for pane in panes.values where pane.phase == .unreachable { pane.load() }
    }

    // MARK: Navigation

    /// Shows another tab's screen for a same-origin link, keeping any extra path or query.
    func open(_ route: DashboardRoute, url: URL) {
        if route.tab == .more {
            selectedTab = .more
            morePath = [route]
        } else {
            selectedTab = route.tab
        }
        pane(route).navigate(to: url)
    }

    /// The Machines page's btop link (`<terminal>/#open=<machine>&run=btop`): shows the
    /// Terminal tab and loads the terminal there with that fragment. Returns false, and
    /// changes nothing, for any other URL.
    func openTerminalLink(_ url: URL) -> Bool {
        guard let launch = NavigationPolicy.terminalLaunchURL(for: url, terminal: terminalURL) else { return false }
        selectedTab = .terminal
        pane(.terminal).launch(launch)
        return true
    }

    /// A link to the dashboard's Network page (`view/network`): shows the Machines tab and
    /// loads the Machines page there with `#network` (owner decision, 2026-12-08). Returns
    /// false, and changes nothing, for any other URL.
    func openNetworkLink(_ url: URL) -> Bool {
        guard let config, let target = NavigationPolicy.machinesURL(forNetworkLink: url, server: config) else { return false }
        open(.machines, url: target)
        return true
    }

    func openExternally(_ url: URL, from view: UIView) {
        view.window?.windowScene?.open(url, options: nil, completionHandler: nil)
    }

    // MARK: Settings

    private func readConfig() throws(KeychainStore.Failure) -> ServerConfig? {
        guard let address = try store.read(.address),
              let url = try? ServerConfig.validate(address: address, allowLocalHTTP: Self.allowLocalHTTP) else { return nil }
        return ServerConfig(baseURL: url, accessKey: try store.read(.accessKey))
    }

    /// Validates and saves the address and key, then reloads the screens.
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
        reloadAll()
        return nil
    }

    /// The visible pane loads now; the others load fresh when next shown.
    private func reloadAll() {
        for (route, pane) in panes {
            if route == visibleRoute { pane.load() } else { pane.needsReload = true }
        }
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
        reloadAll()
    }

    /// Debug: shows the bundled safe-area probe in the visible pane.
    func showProbe() {
        guard let route = visibleRoute else { return }
        pane(route).showProbe()
    }
}
