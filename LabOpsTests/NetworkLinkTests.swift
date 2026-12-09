import Foundation
import Testing
import WebKit
@testable import LabOps

/// Owner decision 2026-12-08: Network lives in the Machines tab, beside Telemetry. The
/// dashboard's Machines page has an Overview | Telemetry | Network switch and opens on the
/// view its fragment names (`view/machines#network`), so a link to the standalone
/// `view/network` page opens the Machines page there with `#network`.
struct NetworkLinkPolicyTests {
    let server = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/")!, accessKey: "abc")

    private func mapped(_ link: String, server: ServerConfig? = nil) -> String? {
        NavigationPolicy.machinesURL(forNetworkLink: URL(string: link)!, server: server ?? self.server)?.absoluteString
    }

    @Test func networkLinkBecomesTheMachinesPageWithTheNetworkFragment() {
        #expect(mapped("https://delta.example.ts.net/view/network?k=abc") == "https://delta.example.ts.net/view/machines?k=abc#network")
        #expect(mapped("https://delta.example.ts.net/view/network") == "https://delta.example.ts.net/view/machines#network")
        #expect(mapped("https://delta.example.ts.net/view/network/") == "https://delta.example.ts.net/view/machines#network")
        // Built from the base address, so the Machines pane sees the same spelling it loads.
        #expect(mapped("https://DELTA.example.ts.net:443/view/network?k=abc") == "https://delta.example.ts.net/view/machines?k=abc#network")
    }

    @Test func theLinksQueryIsKeptAndItsFragmentReplaced() {
        #expect(mapped("https://delta.example.ts.net/view/network?k=abc&x=1") == "https://delta.example.ts.net/view/machines?k=abc&x=1#network")
        #expect(mapped("https://delta.example.ts.net/view/network?k=abc#overview") == "https://delta.example.ts.net/view/machines?k=abc#network")
    }

    @Test func aBaseWithASubpathKeepsIt() {
        let sub = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/dash/")!, accessKey: nil)
        #expect(mapped("https://delta.example.ts.net/dash/view/network", server: sub) == "https://delta.example.ts.net/dash/view/machines#network")
        #expect(mapped("https://delta.example.ts.net/view/network", server: sub) == nil)
    }

    @Test func otherURLsAreNotNetworkLinks() {
        for link in ["https://other.example.ts.net/view/network?k=abc",
                     "http://delta.example.ts.net/view/network",
                     "https://delta.example.ts.net:8443/view/network",
                     "https://delta.example.ts.net/view/networks",
                     "https://delta.example.ts.net/view/machines",
                     "https://delta.example.ts.net/view/machines#network",
                     "https://delta.example.ts.net/network",
                     "https://delta.example.ts.net/view/pipeline?k=abc"] {
            #expect(mapped(link) == nil, "\(link)")
        }
    }

    @Test func noMappingInSinglePageMode() {
        let page = ServerConfig(baseURL: URL(string: "http://localhost:8795/option-d-tree-ring.html")!, accessKey: nil)
        #expect(mapped("http://localhost:8795/view/network", server: page) == nil)
    }

    @Test func machinesLinksWithAFragmentStillRouteToMachines() {
        for fragment in ["network", "telemetry", "overview"] {
            let url = URL(string: "https://delta.example.ts.net/view/machines?k=abc#\(fragment)")!
            #expect(NavigationPolicy.route(for: url, server: server) == .machines)
        }
    }
}

/// The app model's side: which tab shows the link, and what the Machines pane loads.
@MainActor
@Suite(.serialized)
struct NetworkLinkAppModelTests {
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

    @Test func networkLinkFromAnotherPaneOpensMachinesWithTheNetworkFragmentAndTheKey() throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        #expect(app.openNetworkLink(URL(string: base + "/view/network?k=abc")!))
        #expect(app.selectedTab == .machines)
        #expect(app.visibleRoute == .machines)
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
    }

    @Test func networkLinkWithoutTheKeyGetsTheKeyAdded() throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .graph
        #expect(app.openNetworkLink(URL(string: base + "/view/network")!))
        #expect(app.selectedTab == .machines)
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
    }

    @Test func otherLinksAreNotNetworkLinks() throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        for link in [base + "/view/pipeline", base + "/view/machines#network", "https://other.invalid/view/network",
                     base + ":8443/#open=bravo&run=btop"] {
            #expect(!app.openNetworkLink(URL(string: link)!), "\(link)")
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
        <!doctype html><title>-</title><a id="net" href="\(href)">Network</a>
        <a id="net-blank" href="\(href)" target="_blank">Network</a>
        <script>
        document.title = "load " + location.hash;
        addEventListener("hashchange", () => { document.title = "hashchange " + location.hash; });
        </script>
        """
    }

    /// Shows an inline page in a pane; its links lead to `href` (relative: under
    /// view/<name> it leads to view/network).
    private func show(_ route: DashboardRoute, in app: AppModel, at url: String, href: String = "network") async throws -> WebPane {
        let pane = app.pane(route)
        pane.webView.loadHTMLString(Self.page(linkingTo: href), baseURL: URL(string: url)!)
        try #require(await waitUntil { pane.phase == .ready && pane.hasContent && !pane.webView.isLoading })
        return pane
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
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview")
        #expect(pane.webView.title == "load #overview")
        app.selectedTab = .graph
        app.open(.machines, url: URL(string: base + "/view/machines?k=abc#telemetry")!)
        #expect(app.selectedTab == .machines)
        #expect(pane.phase == .ready)
        #expect(await waitUntil { pane.webView.title == "hashchange #telemetry" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#telemetry")
        #expect(pane.phase == .ready && pane.hasContent)
    }

    @Test func theSameAddressAgainLeavesThePageAlone() async throws {
        let app = try model()
        defer { try? cleanUp() }
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#network")
        #expect(app.openNetworkLink(URL(string: base + "/view/network")!))
        try await Task.sleep(for: .seconds(1))
        #expect(pane.webView.title == "load #network")
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#network")
        #expect(pane.phase == .ready && pane.hasContent)
        #expect(pane.requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
    }

    @Test func networkLinkOnTheMachinesPaneOnlyChangesTheFragment() async throws {
        let app = try model()
        defer { try? cleanUp() }
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview")
        #expect(app.openNetworkLink(URL(string: base + "/view/network?k=abc")!))
        #expect(pane.phase == .ready)
        #expect(await waitUntil { pane.webView.title == "hashchange #network" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#network")
    }

    @Test func tappingANetworkLinkInTheMachinesPageGoesThroughTheDelegate() async throws {
        let app = try model()
        defer { try? cleanUp() }
        // The inline page's link is relative: under view/machines it leads to view/network.
        let pane = try await show(.machines, in: app, at: base + "/view/machines?k=abc#overview")
        pane.webView.evaluateJavaScript("document.getElementById('net').click(); 0", completionHandler: nil)
        #expect(await waitUntil { pane.webView.title == "hashchange #network" })
        #expect(pane.webView.url?.absoluteString == base + "/view/machines?k=abc#network")
        #expect(app.selectedTab == .machines)
    }

    @Test func tappingANetworkLinkInAnotherPaneSwitchesToMachines() async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .pipeline
        let pipeline = try await show(.pipeline, in: app, at: base + "/view/pipeline?k=abc")
        pipeline.webView.evaluateJavaScript("document.getElementById('net').click(); 0", completionHandler: nil)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
        #expect(pipeline.webView.url?.absoluteString == base + "/view/pipeline?k=abc")
    }

    @Test func aTargetBlankNetworkLinkInAnotherPaneSwitchesToMachines() async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .graph
        let graph = try await show(.graph, in: app, at: base + "/view/graph?k=abc")
        graph.webView.evaluateJavaScript("document.getElementById('net-blank').click(); 0", completionHandler: nil)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
        #expect(graph.webView.url?.absoluteString == base + "/view/graph?k=abc")
    }

    /// A tap on the plain link, a tap on the target=_blank link (WebKit asks the
    /// navigation policy first, with no target frame), and window.open (which goes
    /// straight to createWebViewWith).
    nonisolated static let opens = ["document.getElementById('net').click()",
                        "document.getElementById('net-blank').click()",
                        "window.open(document.getElementById('net').href)"]

    // The Terminal tab sends other origins outside the app; a link to the dashboard's
    // Network page is the exception, from any pane.
    @Test(arguments: opens)
    func aNetworkLinkInTheTerminalPaneSwitchesToMachines(open: String) async throws {
        let app = try model()
        defer { try? cleanUp() }
        app.selectedTab = .terminal
        let terminal = try await show(.terminal, in: app, at: base + ":8443/", href: base + "/view/network")
        terminal.webView.evaluateJavaScript(open + "; 0", completionHandler: nil)
        #expect(await waitUntil { app.selectedTab == .machines })
        #expect(app.pane(.machines).requestedURL?.absoluteString == base + "/view/machines?k=abc#network")
        #expect(terminal.webView.url?.absoluteString == base + ":8443/")
    }
}
