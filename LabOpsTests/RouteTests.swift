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
    }

    @Test func routesBelongToTabs() {
        #expect(DashboardRoute.machines.tab == .machines)
        #expect(DashboardRoute.pipeline.tab == .pipeline)
        #expect(DashboardRoute.graph.tab == .graph)
        #expect(DashboardRoute.terminal.tab == .terminal)
    }

    // Owner decisions 2026-12-08 and 2026-12-09: Network and then Accounts & Usage moved
    // from More into the Machines tab. More lists no web screen; Settings is its only row.
    @Test func moreHoldsNoWebScreen() {
        #expect(DashboardRoute.allCases == [.machines, .pipeline, .graph, .terminal])
        #expect(DashboardRoute.allCases.allSatisfy { $0.tab != .more })
        #expect(DashboardRoute(rawValue: "network") == nil)
        #expect(DashboardRoute(rawValue: "accounts") == nil)
    }

    @Test func accountsIsNoLongerARouteOfItsOwn() {
        #expect(server.route(forPath: "/view/accounts") == nil)
        let url = URL(string: "https://delta.example.ts.net/view/accounts?k=abc")!
        #expect(NavigationPolicy.route(for: url, server: server) == nil)
    }

    @Test func networkIsNoLongerARouteOfItsOwn() {
        #expect(server.route(forPath: "/view/network") == nil)
        let url = URL(string: "https://delta.example.ts.net/view/network?k=abc")!
        #expect(NavigationPolicy.route(for: url, server: server) == nil)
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
