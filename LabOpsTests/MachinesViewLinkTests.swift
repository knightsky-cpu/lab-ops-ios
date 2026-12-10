import Foundation
import Testing
import WebKit
@testable import LabOps

/// Owner decisions 2026-12-08 (Network) and 2026-12-09 (Accounts): both live in the
/// Machines tab. The dashboard's Machines page has an Overview | Network | Accounts switch
/// and opens on the view its fragment names (`view/machines#network`,
/// `view/machines#accounts`), so a link to the standalone `view/network` or
/// `view/accounts` page opens the Machines page there with that fragment.
let machinesViews = ["network", "accounts"]

struct MachinesViewLinkPolicyTests {
    let server = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/")!, accessKey: "abc")

    private func mapped(_ link: String, server: ServerConfig? = nil) -> String? {
        NavigationPolicy.machinesURL(forViewLink: URL(string: link)!, server: server ?? self.server)?.absoluteString
    }

    @Test(arguments: machinesViews)
    func viewLinkBecomesTheMachinesPageWithTheViewsFragment(view: String) {
        #expect(mapped("https://delta.example.ts.net/view/\(view)?k=abc") == "https://delta.example.ts.net/view/machines?k=abc#\(view)")
        #expect(mapped("https://delta.example.ts.net/view/\(view)") == "https://delta.example.ts.net/view/machines#\(view)")
        #expect(mapped("https://delta.example.ts.net/view/\(view)/") == "https://delta.example.ts.net/view/machines#\(view)")
        // Built from the base address, so the Machines pane sees the same spelling it loads.
        #expect(mapped("https://DELTA.example.ts.net:443/view/\(view)?k=abc") == "https://delta.example.ts.net/view/machines?k=abc#\(view)")
    }

    @Test(arguments: machinesViews)
    func theLinksQueryIsKeptAndItsFragmentReplaced(view: String) {
        #expect(mapped("https://delta.example.ts.net/view/\(view)?k=abc&x=1") == "https://delta.example.ts.net/view/machines?k=abc&x=1#\(view)")
        #expect(mapped("https://delta.example.ts.net/view/\(view)?k=abc#overview") == "https://delta.example.ts.net/view/machines?k=abc#\(view)")
    }

    @Test(arguments: machinesViews)
    func aBaseWithASubpathKeepsIt(view: String) {
        let sub = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/dash/")!, accessKey: nil)
        #expect(mapped("https://delta.example.ts.net/dash/view/\(view)", server: sub) == "https://delta.example.ts.net/dash/view/machines#\(view)")
        #expect(mapped("https://delta.example.ts.net/view/\(view)", server: sub) == nil)
    }

    @Test func otherURLsAreNotMachinesViewLinks() {
        for link in ["https://other.example.ts.net/view/network?k=abc",
                     "http://delta.example.ts.net/view/network",
                     "https://delta.example.ts.net:8443/view/network",
                     "https://delta.example.ts.net/view/networks",
                     "https://delta.example.ts.net/view/machines#network",
                     "https://delta.example.ts.net/network",
                     "https://other.example.ts.net/view/accounts?k=abc",
                     "http://delta.example.ts.net/view/accounts",
                     "https://delta.example.ts.net:8443/view/accounts",
                     "https://delta.example.ts.net/view/accountsx",
                     "https://delta.example.ts.net/view/machines#accounts",
                     "https://delta.example.ts.net/accounts",
                     "https://delta.example.ts.net/view/machines",
                     "https://delta.example.ts.net/view/pipeline?k=abc",
                     "https://delta.example.ts.net/view/graph",
                     "https://delta.example.ts.net/view/terminal",
                     "https://delta.example.ts.net/view/overview",
                     "https://delta.example.ts.net/view/telemetry"] {
            #expect(mapped(link) == nil, "\(link)")
        }
    }

    @Test(arguments: machinesViews)
    func noMappingInSinglePageMode(view: String) {
        let page = ServerConfig(baseURL: URL(string: "http://localhost:8795/option-d-tree-ring.html")!, accessKey: nil)
        #expect(mapped("http://localhost:8795/view/\(view)", server: page) == nil)
    }

    @Test func machinesLinksWithAFragmentStillRouteToMachines() {
        for fragment in ["network", "accounts", "telemetry", "overview"] {
            let url = URL(string: "https://delta.example.ts.net/view/machines?k=abc#\(fragment)")!
            #expect(NavigationPolicy.route(for: url, server: server) == .machines)
        }
    }
}

/// The app model's side: which tab shows the link, and what the Machines pane loads.
@MainActor
@Suite(.serialized)
struct MachinesViewLinkAppModelTests {
    let store = KeychainStore(service: "com.example.labops.tests.\(UUID().uuidString)")
    // A host that never resolves: nothing in these tests may reach a real server.
    let base = "https://alpha.invalid"

    private func model(key: String? = "abc") throws -> AppModel {
        let app = AppModel(store: store)
        #expect(app.applySettings(address: base + "/", key: key.map { .set($0) } ?? .remove) == nil)
        return app
    }

    private func cleanUp() throws {
        try store.delete(.address)
        try store.delete(.accessKey)
    }

    @Test(arguments: machinesViews)
    func viewLinkFromAnotherPaneOpensMachinesWithTheViewsFragmentAndTheKey(view: String) throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        #expect(app.openMachinesViewLink(URL(string: base + "/view/\(view)?k=abc")!))
        #expect(app.selectedTab == .machines)
        #expect(app.visibleRoute == .machines)
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
    }

    @Test(arguments: machinesViews)
    func viewLinkWithoutTheKeyGetsTheKeyAdded(view: String) throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .graph
        #expect(app.openMachinesViewLink(URL(string: base + "/view/\(view)")!))
        #expect(app.selectedTab == .machines)
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
    }

    @Test func otherLinksAreNotMachinesViewLinks() throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        for link in [base + "/view/pipeline", base + "/view/machines#network", "https://other.invalid/view/network",
                     base + "/view/machines#accounts", "https://other.invalid/view/accounts", base + "/view/accountsx",
                     base + ":8443/#open=bravo&run=btop"] {
            #expect(!app.openMachinesViewLink(URL(string: link)!), "\(link)")
        }
        #expect(app.selectedTab == .pipeline)
        #expect(app.pane(.machines).requestedURL == nil)
    }

    @Test func machinesLinkWithTelemetryFromAnotherPaneOpensMachines() throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .graph
        let url = URL(string: base + "/view/machines?k=abc#telemetry")!
        let route = try #require(app.config.flatMap { NavigationPolicy.route(for: url, server: $0) })
        app.open(route, url: url)
        #expect(app.selectedTab == .machines)
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#telemetry")
    }

    // MARK: With a page on screen (an inline page under the dashboard's address; no request is made)

    /// The page's title says how it last saw its fragment: "load #x" when the page loaded,
    /// "hashchange #x" when only the fragment changed under it.
    private static func page(linkingTo href: String) -> String {
        """
        <!doctype html><title>-</title><a id="link" href="\(href)">View</a>
        <a id="link-blank" href="\(href)" target="_blank">View</a>
        <script>
        document.title = "load " + location.hash;
        addEventListener("hashchange", () => { document.title = "hashchange " + location.hash; });
        </script>
        """
    }

    /// Shows an inline page in a pane; its links lead to `href` (relative: under
    /// view/<name>, "network" leads to view/network).
    private func show(_ route: DashboardRoute, in app: AppModel, at url: String, href: String) async throws -> WebPane {
        let pane = app.pane(route)
        pane.webView.loadHTMLString(Self.page(linkingTo: href), baseURL: URL(string: url)!)
        try #require(await waitUntil { pane.phase == .ready && pane.hasContent && !pane.webView.isLoading })
        return pane
    }

    /// Runs a script in the page without waiting for it (a tap or window.open).
    private func run(_ script: String, in pane: WebPane) {
        pane.webView.evaluateJavaScript(script, completionHandler: nil)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            if ContinuousClock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func fragmentOnlyChangeOnTheMachinesPaneNavigatesWithoutAReload() async throws {
        let app = try model()
        defer { try? cleanUp() }
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview", href: "network")
        #expect(pane.webView.title == "load #overview")
        app.selectedTab = .graph
        app.open(.machines, url: URL(string: base + "/view/machines?k=abc#telemetry")!)
        #expect(app.selectedTab == .machines)
        #expect(pane.phase == .ready)
        #expect(await waitUntil { pane.webView.title == "hashchange #telemetry" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#telemetry")
        #expect(pane.phase == .ready && pane.hasContent)
    }

    @Test(arguments: machinesViews)
    func theSameAddressAgainLeavesThePageAlone(view: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#\(view)", href: view)
        #expect(app.openMachinesViewLink(URL(string: base + "/view/\(view)")!))
        try await Task.sleep(for: .seconds(1))
        #expect(pane.webView.title == "load #\(view)")
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#\(view)")
        #expect(pane.phase == .ready && pane.hasContent)
        #expect(pane.requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
    }

    @Test(arguments: machinesViews)
    func viewLinkOnTheMachinesPaneOnlyChangesTheFragment(view: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview", href: view)
        #expect(app.openMachinesViewLink(URL(string: base + "/view/\(view)?k=abc")!))
        #expect(pane.phase == .ready)
        #expect(await waitUntil { pane.webView.title == "hashchange #\(view)" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#\(view)")
    }

    @Test(arguments: machinesViews)
    func tappingAViewLinkInTheMachinesPageGoesThroughTheDelegate(view: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        // The inline page's link is relative: under view/machines it leads to view/<view>.
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview", href: view)
        run("document.getElementById('link').click(); 0", in: pane)
        #expect(await waitUntil { pane.webView.title == "hashchange #\(view)" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#\(view)")
        #expect(app.selectedTab == .machines)
    }

    @Test(arguments: machinesViews)
    func tappingAViewLinkInAnotherPaneSwitchesToMachines(view: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        let pipeline = try await show(.pipeline, in: app, at: base + "/view/pipeline?k=abc", href: view)
        run("document.getElementById('link').click(); 0", in: pipeline)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
        #expect(pipeline.webView.url?.absoluteString == base + "/view/pipeline?k=abc")
    }

    @Test(arguments: machinesViews)
    func aTargetBlankViewLinkInAnotherPaneSwitchesToMachines(view: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .graph
        let graph = try await show(.graph, in: app, at: base + "/view/graph?k=abc", href: view)
        run("document.getElementById('link-blank').click(); 0", in: graph)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
        #expect(graph.webView.url?.absoluteString == base + "/view/graph?k=abc")
    }

    /// A tap on the plain link, a tap on the target=_blank link (WebKit asks the
    /// navigation policy first, with no target frame), and window.open (which goes
    /// straight to createWebViewWith).
    nonisolated static let opens = ["document.getElementById('link').click()",
                                    "document.getElementById('link-blank').click()",
                                    "window.open(document.getElementById('link').href)"]

    // The Terminal tab sends other origins outside the app; a link to the dashboard's
    // Network or Accounts page is the exception, from any pane.
    @Test(arguments: machinesViews, opens)
    func aViewLinkInTheTerminalPaneSwitchesToMachines(view: String, open: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .terminal
        let terminal = try await show(.terminal, in: app, at: base + ":8443/", href: base + "/view/\(view)")
        run(open + "; 0", in: terminal)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#\(view)")
        #expect(terminal.webView.url?.absoluteString == base + ":8443/")
    }
}
