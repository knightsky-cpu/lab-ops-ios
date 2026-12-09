import Foundation
import Testing
@testable import LabOps

struct RouteTests {
    let server = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/")!, accessKey: "abc")

    @Test func routePaths() {
        #expect(DashboardRoute.machines.path == "view/machines")
        #expect(DashboardRoute.pipeline.path == "view/pipeline")
        #expect(DashboardRoute.graph.path == "view/graph")
        #expect(DashboardRoute.terminal.path == "view/terminal")
        #expect(DashboardRoute.accounts.path == "view/accounts")
        #expect(DashboardRoute.network.path == "view/network")
    }

    @Test func routesBelongToTabs() {
        #expect(DashboardRoute.machines.tab == .machines)
        #expect(DashboardRoute.pipeline.tab == .pipeline)
        #expect(DashboardRoute.graph.tab == .graph)
        #expect(DashboardRoute.terminal.tab == .terminal)
        #expect(DashboardRoute.accounts.tab == .more)
        #expect(DashboardRoute.network.tab == .more)
    }

    // Owner decision 2026-12-08: Network sits under More, next to Accounts & Usage.
    @Test func moreHoldsAccountsAndNetwork() {
        #expect(DashboardRoute.allCases == [.machines, .pipeline, .graph, .terminal, .accounts, .network])
        #expect(DashboardRoute.allCases.filter { $0.tab == .more } == [.accounts, .network])
        #expect(DashboardRoute.network.title == "Network")
        #expect(DashboardRoute(rawValue: "network") == .network)
    }

    @Test func networkLinkIsTheAppsOwnPage() {
        #expect(server.route(forPath: "/view/network") == .network)
        let url = URL(string: "https://delta.example.ts.net/view/network?k=abc")!
        #expect(NavigationPolicy.decide(url: url, isMainFrame: true, server: server) == .allow)
        #expect(NavigationPolicy.decideNewWindow(url: url, server: server) == .loadInPlace)
        #expect(NavigationPolicy.route(for: url, server: server) == .network)
        #expect(server.requestURL(for: .network).absoluteString == "https://delta.example.ts.net/view/network?k=abc")
    }

    @Test func conversationsIsNoLongerARoute() {
        #expect(DashboardRoute(rawValue: "conversations") == nil)
        let url = URL(string: "https://delta.example.ts.net/view/conversations?k=abc")!
        #expect(NavigationPolicy.route(for: url, server: server) == nil)
    }

    @Test func requestURLForRouteAppendsPathAndKey() {
        #expect(server.requestURL(for: .machines).absoluteString == "https://delta.example.ts.net/view/machines?k=abc")
    }

    @Test func baseWithoutTrailingSlash() {
        let bare = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net")!, accessKey: nil)
        #expect(bare.requestURL(for: .pipeline).absoluteString == "https://delta.example.ts.net/view/pipeline")
    }

    @Test func baseWithSubpath() {
        let sub = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/dash/")!, accessKey: nil)
        #expect(sub.requestURL(for: .graph).absoluteString == "https://delta.example.ts.net/dash/view/graph")
        let noSlash = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/dash")!, accessKey: nil)
        #expect(noSlash.requestURL(for: .graph).absoluteString == "https://delta.example.ts.net/dash/view/graph")
    }

    @Test func pageAddressServesEveryTab() {
        let page = ServerConfig(baseURL: URL(string: "http://localhost:8795/option-d-tree-ring.html")!, accessKey: nil)
        #expect(page.isSinglePage)
        for route in DashboardRoute.allCases {
            #expect(page.requestURL(for: route).absoluteString == "http://localhost:8795/option-d-tree-ring.html")
        }
        #expect(!server.isSinglePage)
    }

    @Test func routeForSameOriginURL() {
        let url = URL(string: "https://delta.example.ts.net/view/pipeline?k=abc")!
        #expect(NavigationPolicy.route(for: url, server: server) == .pipeline)
        let nested = URL(string: "https://delta.example.ts.net/view/graph/ring")!
        #expect(NavigationPolicy.route(for: nested, server: server) == .graph)
    }

    @Test func noRouteForOtherURLs() {
        for s in ["https://other.example.com/view/pipeline", "https://delta.example.ts.net/view/unknown",
                  "https://delta.example.ts.net/live.json", "https://delta.example.ts.net/view/pipelines"] {
            #expect(NavigationPolicy.route(for: URL(string: s)!, server: server) == nil)
        }
    }

    @Test func noRouteInSinglePageMode() {
        let page = ServerConfig(baseURL: URL(string: "http://localhost:8795/option-d-tree-ring.html")!, accessKey: nil)
        #expect(NavigationPolicy.route(for: URL(string: "http://localhost:8795/view/machines")!, server: page) == nil)
    }
}
