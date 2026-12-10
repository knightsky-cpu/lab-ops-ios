import Foundation

/// Why an address typed in Settings was refused.
enum AddressError: Error, Equatable {
    case empty, missingHost, unsupportedScheme, insecureScheme, containsKey
}

/// The dashboard server the app shows: its base address and an optional access key.
/// The key is sent as `k=` because the page re-sends `location.search` on its own fetches.
struct ServerConfig: Equatable, Sendable {
    let baseURL: URL
    let accessKey: String?

    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]

    /// Checks an address typed by the owner. Release builds accept HTTPS only; Debug builds
    /// also accept plain HTTP to this machine (`allowLocalHTTP`), for the simulator.
    static func validate(address: String, allowLocalHTTP: Bool) throws(AddressError) -> URL {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw .empty }
        guard let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { throw .unsupportedScheme }
        guard let host = parts.host?.lowercased(), !host.isEmpty else { throw .missingHost }
        if scheme == "http" && !(allowLocalHTTP && localHosts.contains(host)) {
            throw .insecureScheme
        }
        if parts.queryItems?.contains(where: { $0.name == "k" }) == true { throw .containsKey }
        guard let url = parts.url else { throw .missingHost }
        return url
    }

    /// The URL to load: the base address with `k=<key>` appended when a key is set.
    var requestURL: URL {
        guard let key = accessKey, !key.isEmpty,
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return baseURL }
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = key.addingPercentEncoding(withAllowedCharacters: unreserved) ?? key
        let existing = parts.percentEncodedQuery.map { $0.isEmpty ? "" : $0 + "&" } ?? ""
        parts.percentEncodedQuery = existing + "k=" + encoded
        return parts.url ?? baseURL
    }

    /// Scheme, host and port of a URL, with default ports filled in.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : -1)
        return "\(scheme)://\(host):\(port)"
    }

    func isSameOrigin(_ url: URL) -> Bool {
        guard let mine = Self.origin(of: baseURL) else { return false }
        return Self.origin(of: url) == mine
    }
}

enum NavigationDecision: Equatable { case allow, openExternally }
enum NewWindowDecision: Equatable { case loadInPlace, openExternally }

/// Which navigations stay in the app and which open outside it (PLAN.md section 3).
enum NavigationPolicy {
    private static let internalSchemes: Set<String> = ["about", "blob", "data", "javascript"]

    static func decide(url: URL, isMainFrame: Bool, server: ServerConfig) -> NavigationDecision {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            if !isMainFrame { return .allow }
            return server.isSameOrigin(url) ? .allow : .openExternally
        }
        return internalSchemes.contains(scheme) ? .allow : .openExternally
    }

    /// `target=_blank` and `window.open`: same-origin pages load in place, the rest open outside.
    static func decideNewWindow(url: URL, server: ServerConfig) -> NewWindowDecision {
        server.isSameOrigin(url) ? .loadInPlace : .openExternally
    }
}

/// What a failed main-frame load means for the owner.
enum LoadFailure: Equatable {
    case unreachable, untrustedCertificate, other

    /// Returns nil for errors that are not failures, such as a cancelled load.
    static func classify(_ error: any Error) -> LoadFailure? {
        let ns = error as NSError
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return nil } // load handed off or cancelled by policy
        guard ns.domain == NSURLErrorDomain else { return .other }
        switch URLError.Code(rawValue: ns.code) {
        case .cancelled:
            return nil
        case .cannotConnectToHost, .timedOut, .cannotFindHost, .notConnectedToInternet,
             .networkConnectionLost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
            return .unreachable
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection:
            return .untrustedCertificate
        default:
            return .other
        }
    }

    /// Statuses the server uses to refuse an address or key (`live.py` answers 404).
    static func isRejection(status: Int) -> Bool { [401, 403, 404].contains(status) }
}

/// Whether to reload when the app comes back to the foreground (PLAN.md D4).
enum ReturnPolicy {
    static let threshold: TimeInterval = 30

    static func shouldReload(awayFor: TimeInterval, lastLoadFailed: Bool) -> Bool {
        lastLoadFailed || awayFor > threshold
    }
}

// MARK: Tabs and per-view routes (PLAN.md section 11, D11–D13)

/// The five tabs. More holds native Settings only; Network and Accounts & Usage are
/// views of the Machines tab.
enum AppTab: Hashable, Sendable { case machines, pipeline, graph, terminal, more }

/// One focused dashboard page per web tab, served by the dashboard under `view/<name>`.
enum DashboardRoute: String, CaseIterable, Hashable, Sendable {
    case machines, pipeline, graph, terminal

    var path: String { "view/" + rawValue }

    var tab: AppTab {
        switch self {
        case .machines: .machines
        case .pipeline: .pipeline
        case .graph: .graph
        case .terminal: .terminal
        }
    }

    var title: String {
        switch self {
        case .machines: "Machines"
        case .pipeline: "Pipeline"
        case .graph: "Mission Graph"
        case .terminal: "Terminal"
        }
    }
}

extension ServerConfig {
    /// An address that names a page (such as the workshop prototype) is shown on every
    /// tab as it is; an address that names a folder gets each tab's route appended.
    var isSinglePage: Bool { baseURL.lastPathComponent.contains(".") }

    /// The base path the routes hang off, always ending in "/".
    private var routeBasePath: String {
        let path = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)?.path ?? ""
        return path.hasSuffix("/") ? path : path + "/"
    }

    func requestURL(for route: DashboardRoute) -> URL {
        guard !isSinglePage, var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return requestURL
        }
        parts.path = routeBasePath + route.path
        let routed = ServerConfig(baseURL: parts.url ?? baseURL, accessKey: accessKey)
        return routed.requestURL
    }

    /// The route a same-origin URL points at, if any.
    func route(forPath path: String) -> DashboardRoute? {
        viewName(forPath: path).flatMap(DashboardRoute.init(rawValue:))
    }

    /// The `<name>` of a `view/<name>` path under the base path, if any.
    fileprivate func viewName(forPath path: String) -> String? {
        guard !isSinglePage else { return nil }
        let prefix = routeBasePath + "view/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
    }

    /// The Machines page's path, built as `requestURL(for: .machines)` builds it.
    fileprivate var machinesPath: String { routeBasePath + DashboardRoute.machines.path }
}

extension NavigationPolicy {
    /// Which tab's route a link leads to, so the app can switch tabs instead of loading it in place.
    static func route(for url: URL, server: ServerConfig) -> DashboardRoute? {
        guard server.isSameOrigin(url) else { return nil }
        return server.route(forPath: url.path())
    }
}

// MARK: The Machines page's btop link (owner decision, 2026-12-08)

extension NavigationPolicy {
    /// The only fragment the app passes to the terminal: `open=<machine>&run=btop`,
    /// those two keys in that order, nothing else, and nothing percent-encoded.
    private static var btopFragment: Regex<Substring> { #/open=[A-Za-z0-9-]{1,24}&run=btop/# }

    /// A link to the terminal's own page with exactly the btop fragment, such as
    /// `<terminal>/#open=bravo&run=btop`, returns the terminal's address with that same
    /// fragment, for the Terminal tab to load. The terminal page checks sign-in, matches
    /// the machine and types btop itself; the app never builds keystrokes. Any other URL,
    /// fragment or shape (a query, another path, another origin) returns nil.
    static func terminalLaunchURL(for url: URL, terminal: URL?) -> URL? {
        guard let terminal, let origin = TerminalAddress.webOrigin(of: terminal),
              TerminalAddress.webOrigin(of: url) == origin,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.percentEncodedQuery == nil,
              parts.percentEncodedPath == "" || parts.percentEncodedPath == "/",
              let fragment = parts.percentEncodedFragment,
              (try? btopFragment.wholeMatch(in: fragment)) != nil,
              var launch = URLComponents(url: terminal, resolvingAgainstBaseURL: false) else { return nil }
        launch.percentEncodedFragment = fragment
        return launch.url
    }

    /// Whether loading `target` would only change the fragment of the page on screen.
    /// WebKit treats that as a same-document navigation: no new page load, so a page that
    /// reads its fragment when it loads (the terminal does) would never see it.
    static func isFragmentOnlyChange(from current: URL?, to target: URL) -> Bool {
        guard let current, target.fragment(percentEncoded: true) != nil,
              var here = URLComponents(url: current, resolvingAgainstBaseURL: false),
              var there = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return false }
        here.fragment = nil
        there.fragment = nil
        return here.url != nil && here.url == there.url
    }
}

// MARK: Network and Accounts in the Machines tab (owner decisions, 2026-12-08 and 2026-12-09)

extension NavigationPolicy {
    /// The Machines page's views that once had pages of their own. Each name is both the
    /// old `view/<name>` page and the Machines page's fragment that opens that view.
    static let machinesViews: Set<String> = ["network", "accounts"]

    /// A same-origin link to one of the dashboard's former standalone pages (`view/network`,
    /// `view/accounts`) returns the Machines page with that view's fragment (`#network`,
    /// `#accounts`), which opens the page on that view. The address is built from the base
    /// address as `requestURL(for: .machines)` builds it, with the link's own query (such
    /// as `k=`) kept and its fragment replaced; the pane adds the key if the link has none.
    /// Any other URL, and single-page mode, returns nil.
    static func machinesURL(forViewLink url: URL, server: ServerConfig) -> URL? {
        guard server.isSameOrigin(url),
              let view = server.viewName(forPath: url.path()), machinesViews.contains(view),
              let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var parts = URLComponents(url: server.baseURL, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = server.machinesPath
        parts.percentEncodedQuery = link.percentEncodedQuery
        parts.fragment = view
        return parts.url
    }
}
