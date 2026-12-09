import Foundation
import Testing
@testable import LabOps

/// The Machines page's "btop" link: `<terminal origin>/#open=<machine>&run=btop` (owner, 2026-12-08).
struct TerminalLinkTests {
    let terminal = URL(string: "https://alpha.example.ts.net:8443/")!

    private func launch(_ link: String) -> String? {
        NavigationPolicy.terminalLaunchURL(for: URL(string: link)!, terminal: terminal)?.absoluteString
    }

    @Test func btopLinkOpensTheTerminalWithTheSameFragment() {
        #expect(launch("https://alpha.example.ts.net:8443/#open=bravo&run=btop") == "https://alpha.example.ts.net:8443/#open=bravo&run=btop")
        #expect(launch("https://alpha.example.ts.net:8443#open=lane-1&run=btop") == "https://alpha.example.ts.net:8443/#open=lane-1&run=btop")
        #expect(launch("https://ALPHA.example.ts.net:8443/#open=Bravo&run=btop") == "https://alpha.example.ts.net:8443/#open=Bravo&run=btop")
        let longest = String(repeating: "a", count: 24)
        #expect(launch("https://alpha.example.ts.net:8443/#open=\(longest)&run=btop") == "https://alpha.example.ts.net:8443/#open=\(longest)&run=btop")
    }

    @Test func otherOriginsAreNotTerminalLinks() {
        for link in ["https://other.example.ts.net:8443/#open=bravo&run=btop",
                     "https://alpha.example.ts.net/#open=bravo&run=btop",
                     "https://alpha.example.ts.net:8444/#open=bravo&run=btop",
                     "http://alpha.example.ts.net:8443/#open=bravo&run=btop",
                     "https://user@alpha.example.ts.net:8443/#open=bravo&run=btop"] {
            #expect(launch(link) == nil, "\(link)")
        }
    }

    @Test func noTerminalNoLink() {
        let link = URL(string: "https://alpha.example.ts.net:8443/#open=bravo&run=btop")!
        #expect(NavigationPolicy.terminalLaunchURL(for: link, terminal: nil) == nil)
    }

    @Test func extraOrRepeatedKeysAreRefused() {
        for fragment in ["open=bravo&run=btop&x=1", "open=bravo&run=btop&", "&open=bravo&run=btop",
                         "open=bravo&&run=btop", "open=bravo&open=charlie&run=btop", "open=bravo&run=btop&run=btop",
                         "run=btop&open=bravo", "x=1&open=bravo&run=btop", "?open=bravo&run=btop"] {
            #expect(launch("https://alpha.example.ts.net:8443/#" + fragment) == nil, "\(fragment)")
        }
    }

    @Test func badMachineNamesAreRefused() {
        let tooLong = String(repeating: "a", count: 25)
        for name in ["", tooLong, "bra_vo", "bra%20vo", "bravo.lan", "bra%2Dvo", "%62ravo", "br%C3%A4vo", "bravo%0A", ".."] {
            #expect(launch("https://alpha.example.ts.net:8443/#open=\(name)&run=btop") == nil, "\(name)")
        }
    }

    @Test func runMustBeBtop() {
        for fragment in ["open=bravo", "open=bravo&run=", "open=bravo&run", "open=bravo&run=top", "open=bravo&run=BTOP",
                         "open=bravo&run=btop%0D", "open=bravo&run=btop;ls", "open=bravo&run=btop2", "open=bravo&run=%62top",
                         "open=bravo&cmd=btop"] {
            #expect(launch("https://alpha.example.ts.net:8443/#" + fragment) == nil, "\(fragment)")
        }
    }

    @Test func aQueryInsteadOfAFragmentIsNotALink() {
        #expect(launch("https://alpha.example.ts.net:8443/?open=bravo&run=btop") == nil)
        #expect(launch("https://alpha.example.ts.net:8443/?x=1#open=bravo&run=btop") == nil)
        #expect(launch("https://alpha.example.ts.net:8443/") == nil)
        #expect(launch("https://alpha.example.ts.net:8443/other#open=bravo&run=btop") == nil)
    }
}

/// The app model's side: a btop link switches to the Terminal tab and loads it there.
@MainActor
@Suite(.serialized)
struct TerminalLinkAppModelTests {
    let store = KeychainStore(service: "com.example.labops.tests.\(UUID().uuidString)")

    private func model() throws -> AppModel {
        let app = AppModel(store: store)
        #expect(app.applySettings(address: "https://alpha.example.ts.net/", key: .keep) == nil)
        return app
    }

    private func cleanUp() throws {
        try store.delete(.address)
        try store.delete(.accessKey)
    }

    @Test func btopLinkSwitchesToTheTerminalTabAndLoadsTheFragment() throws {
        let app = try model()
        defer { try? cleanUp() }
        let link = URL(string: "https://alpha.example.ts.net:8443/#open=bravo&run=btop")!
        #expect(app.openTerminalLink(link))
        #expect(app.selectedTab == .terminal)
        #expect(app.pane(.terminal).requestedURL?.absoluteString == "https://alpha.example.ts.net:8443/#open=bravo&run=btop")
    }

    @Test func otherLinksLeaveTheTabsAlone() throws {
        let app = try model()
        defer { try? cleanUp() }
        for link in ["https://alpha.example.ts.net:8443/#open=bravo&run=top",
                     "https://alpha.example.ts.net:8443/?open=bravo&run=btop",
                     "https://other.example.ts.net:8443/#open=bravo&run=btop"] {
            #expect(!app.openTerminalLink(URL(string: link)!), "\(link)")
        }
        #expect(app.selectedTab == .machines)
        #expect(app.pane(.terminal).requestedURL == nil)
    }

    @Test func networkLinkOpensUnderMore() throws {
        let app = try model()
        defer { try? cleanUp() }
        let url = URL(string: "https://alpha.example.ts.net/view/network")!
        app.open(.network, url: url)
        #expect(app.selectedTab == .more)
        #expect(app.morePath == [.network])
        #expect(app.visibleRoute == .network)
        #expect(app.pane(.network).requestedURL?.absoluteString == "https://alpha.example.ts.net/view/network")
    }
}

/// The terminal page reads its fragment once, when it loads. A load that differs from the
/// page on screen only by its fragment is a same-document navigation in WebKit (no new
/// page load), so the pane must reload to let the page read the link.
struct FragmentOnlyChangeTests {
    @Test func sameDocumentWithANewFragment() {
        let target = URL(string: "https://alpha.example.ts.net:8443/#open=bravo&run=btop")!
        #expect(NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/")!, to: target))
        #expect(NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/#open=bravo&run=btop")!, to: target))
        #expect(NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/#x")!, to: target))
    }

    @Test func anotherDocumentIsAFullLoadAnyway() {
        let target = URL(string: "https://alpha.example.ts.net:8443/#open=bravo&run=btop")!
        #expect(!NavigationPolicy.isFragmentOnlyChange(from: nil, to: target))
        #expect(!NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/other")!, to: target))
        #expect(!NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/?x=1")!, to: target))
        #expect(!NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net/")!, to: target))
        #expect(!NavigationPolicy.isFragmentOnlyChange(from: URL(string: "https://alpha.example.ts.net:8443/")!,
                                                         to: URL(string: "https://alpha.example.ts.net:8443/")!))
    }
}
