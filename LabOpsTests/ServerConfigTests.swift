import Foundation
import Testing
@testable import LabOps

struct AddressValidationTests {
    @Test func acceptsHTTPSName() throws {
        let url = try ServerConfig.validate(address: "https://delta.example.ts.net/", allowLocalHTTP: false)
        #expect(url.absoluteString == "https://delta.example.ts.net/")
    }

    @Test func trimsWhitespace() throws {
        let url = try ServerConfig.validate(address: "  https://delta.example.ts.net/dash \n", allowLocalHTTP: false)
        #expect(url.absoluteString == "https://delta.example.ts.net/dash")
    }

    @Test func rejectsEmpty() {
        #expect(throws: AddressError.empty) {
            try ServerConfig.validate(address: "   ", allowLocalHTTP: true)
        }
    }

    @Test func rejectsMissingHost() {
        #expect(throws: AddressError.missingHost) {
            try ServerConfig.validate(address: "https:///path", allowLocalHTTP: true)
        }
    }

    @Test func rejectsOtherSchemes() {
        #expect(throws: AddressError.unsupportedScheme) {
            try ServerConfig.validate(address: "ftp://delta.example.ts.net/", allowLocalHTTP: true)
        }
        #expect(throws: AddressError.unsupportedScheme) {
            try ServerConfig.validate(address: "delta.example.ts.net", allowLocalHTTP: true)
        }
    }

    @Test func releaseRejectsPlainHTTP() {
        #expect(throws: AddressError.insecureScheme) {
            try ServerConfig.validate(address: "http://localhost:8795/", allowLocalHTTP: false)
        }
    }

    @Test func debugAcceptsLocalhostHTTPOnly() throws {
        _ = try ServerConfig.validate(address: "http://localhost:8795/option-d-tree-ring.html", allowLocalHTTP: true)
        _ = try ServerConfig.validate(address: "http://127.0.0.1:8795/", allowLocalHTTP: true)
        #expect(throws: AddressError.insecureScheme) {
            try ServerConfig.validate(address: "http://100.64.0.1:8790/", allowLocalHTTP: true)
        }
    }

    @Test func rejectsAddressThatCarriesAKey() {
        #expect(throws: AddressError.containsKey) {
            try ServerConfig.validate(address: "https://delta.example.ts.net/?k=abc", allowLocalHTTP: false)
        }
        #expect(throws: AddressError.containsKey) {
            try ServerConfig.validate(address: "https://delta.example.ts.net/?view=a&k=abc", allowLocalHTTP: false)
        }
    }
}

struct RequestURLTests {
    let base = URL(string: "https://delta.example.ts.net/")!

    @Test func noKeyLeavesURLAlone() {
        let config = ServerConfig(baseURL: base, accessKey: nil)
        #expect(config.requestURL == base)
        let empty = ServerConfig(baseURL: base, accessKey: "")
        #expect(empty.requestURL == base)
    }

    @Test func addsKeyAsKQueryItem() {
        let config = ServerConfig(baseURL: base, accessKey: "s3cr3t")
        #expect(config.requestURL.absoluteString == "https://delta.example.ts.net/?k=s3cr3t")
    }

    @Test func keepsPathAndExistingQuery() {
        let url = URL(string: "https://delta.example.ts.net/dash/index.html?view=ring")!
        let config = ServerConfig(baseURL: url, accessKey: "abc")
        #expect(config.requestURL.absoluteString == "https://delta.example.ts.net/dash/index.html?view=ring&k=abc")
    }

    @Test func percentEncodesKeyCharacters() {
        let config = ServerConfig(baseURL: base, accessKey: "a+b&c=d")
        let items = URLComponents(url: config.requestURL, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.first(where: { $0.name == "k" })?.value == "a+b&c=d")
        #expect(!config.requestURL.absoluteString.contains("a+b&c=d"))
    }
}

struct NavigationPolicyTests {
    let config = ServerConfig(baseURL: URL(string: "https://delta.example.ts.net/")!, accessKey: "abc")

    @Test func sameOriginMainFrameStaysInApp() {
        let url = URL(string: "https://DELTA.example.ts.net:443/other?x=1")!
        #expect(NavigationPolicy.decide(url: url, isMainFrame: true, server: config) == .allow)
    }

    @Test func otherOriginMainFrameOpensOutside() {
        for s in ["https://github.com/", "http://delta.example.ts.net/", "https://delta.example.ts.net:8443/"] {
            #expect(NavigationPolicy.decide(url: URL(string: s)!, isMainFrame: true, server: config) == .openExternally)
        }
    }

    @Test func subframesAreNotIntercepted() {
        let url = URL(string: "https://example.com/embed")!
        #expect(NavigationPolicy.decide(url: url, isMainFrame: false, server: config) == .allow)
    }

    @Test func nonWebSchemesOpenOutside() {
        for s in ["mailto:someone@example.com", "tel:+15555550100", "sms:+15555550100"] {
            #expect(NavigationPolicy.decide(url: URL(string: s)!, isMainFrame: true, server: config) == .openExternally)
            #expect(NavigationPolicy.decide(url: URL(string: s)!, isMainFrame: false, server: config) == .openExternally)
        }
    }

    @Test func internalSchemesAreAllowed() {
        for s in ["about:blank", "blob:https://delta.example.ts.net/1234", "data:text/plain,hi"] {
            #expect(NavigationPolicy.decide(url: URL(string: s)!, isMainFrame: false, server: config) == .allow)
        }
        #expect(NavigationPolicy.decide(url: URL(string: "about:blank")!, isMainFrame: true, server: config) == .allow)
    }

    @Test func newWindowSameOriginLoadsInPlace() {
        let url = URL(string: "https://delta.example.ts.net/detail")!
        #expect(NavigationPolicy.decideNewWindow(url: url, server: config) == .loadInPlace)
    }

    @Test func newWindowOtherOriginOpensOutside() {
        let url = URL(string: "https://docs.example.com/")!
        #expect(NavigationPolicy.decideNewWindow(url: url, server: config) == .openExternally)
    }

    @Test func localhostDefaultPortMatchesExplicitPort() {
        let local = ServerConfig(baseURL: URL(string: "http://localhost/")!, accessKey: nil)
        #expect(NavigationPolicy.decide(url: URL(string: "http://localhost:80/x")!, isMainFrame: true, server: local) == .allow)
    }
}

struct LoadFailureTests {
    @Test func networkErrorsMeanUnreachable() {
        let codes: [URLError.Code] = [.cannotConnectToHost, .timedOut, .cannotFindHost, .notConnectedToInternet,
                                      .networkConnectionLost, .dnsLookupFailed]
        for code in codes {
            #expect(LoadFailure.classify(URLError(code)) == .unreachable)
        }
    }

    @Test func certificateErrorsMeanUntrusted() {
        let codes: [URLError.Code] = [.serverCertificateUntrusted, .serverCertificateHasBadDate,
                                      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                                      .secureConnectionFailed]
        for code in codes {
            #expect(LoadFailure.classify(URLError(code)) == .untrustedCertificate)
        }
    }

    @Test func cancelledIsIgnored() {
        #expect(LoadFailure.classify(URLError(.cancelled)) == nil)
    }

    @Test func otherErrorsAreGeneric() {
        #expect(LoadFailure.classify(URLError(.badServerResponse)) == .other)
    }

    @Test func rejectingStatuses() {
        #expect(LoadFailure.isRejection(status: 401))
        #expect(LoadFailure.isRejection(status: 403))
        #expect(LoadFailure.isRejection(status: 404))
        #expect(!LoadFailure.isRejection(status: 200))
        #expect(!LoadFailure.isRejection(status: 500))
    }
}

struct ReturnPolicyTests {
    @Test func shortTripKeepsPage() {
        #expect(!ReturnPolicy.shouldReload(awayFor: 10, lastLoadFailed: false))
    }

    @Test func longTripReloads() {
        #expect(ReturnPolicy.shouldReload(awayFor: 31, lastLoadFailed: false))
    }

    @Test func failedLoadAlwaysReloads() {
        #expect(ReturnPolicy.shouldReload(awayFor: 1, lastLoadFailed: true))
    }
}
