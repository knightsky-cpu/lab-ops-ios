import Foundation
import Security
import Testing
@testable import LabOps

/// A software P-256 key standing in for the Secure Enclave, which the simulator lacks.
final class SoftwareSigner: DeviceKeySigner, @unchecked Sendable {
    let key: SecKey
    var signed: [Data] = []
    /// The Touch ID text each signature asked with (PBc).
    var reasons: [String] = []
    var failure: (any Error)?

    init() {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits as String: 256]
        key = SecKeyCreateRandomKey(attributes as CFDictionary, nil)!
    }

    func sign(_ message: Data, reason: String) async throws -> (publicKey: Data, signature: Data) {
        if let failure { throw failure }
        signed.append(message)
        reasons.append(reason)
        let publicKey = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        return (publicKey, SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, nil)! as Data)
    }

    func verifies(_ signature: Data, _ message: Data) -> Bool {
        SecKeyVerifySignature(SecKeyCopyPublicKey(key)!, .ecdsaSignatureMessageX962SHA256, message as CFData, signature as CFData, nil)
    }
}

/// 32 bytes 0...31, as the gateway would issue a challenge.
let sampleChallenge = Base64URL.encode(Data(0..<32))

struct TerminalAddressTests {
    @Test func terminalIsTheDashboardHostOnPort8443() {
        let url = TerminalAddress.url(forDashboard: URL(string: "https://Alpha.Example.ts.net/dash/view/machines?k=x")!)
        #expect(url?.absoluteString == "https://alpha.example.ts.net:8443/")
    }

    @Test func noTerminalWithoutHTTPS() {
        #expect(TerminalAddress.url(forDashboard: URL(string: "http://localhost:8795/")!) == nil)
    }

    @Test func originsAreSerializedLikeABrowser() {
        #expect(TerminalAddress.webOrigin(scheme: "HTTPS", host: "Alpha.Example", port: 8443) == "https://alpha.example:8443")
        #expect(TerminalAddress.webOrigin(scheme: "https", host: "alpha.example", port: 443) == "https://alpha.example")
        #expect(TerminalAddress.webOrigin(scheme: "https", host: "alpha.example", port: 0) == "https://alpha.example")
        #expect(TerminalAddress.webOrigin(scheme: "https", host: "alpha.example", port: nil) == "https://alpha.example")
        #expect(TerminalAddress.webOrigin(of: URL(string: "https://alpha.example:8443/")!) == "https://alpha.example:8443")
    }
}

struct DeviceKeyRequestTests {
    @Test func messageMatchesTheGatewaysV1Format() throws {
        let request = try DeviceKeyRequest.parse(["action": "sign", "ceremony": "register", "challenge": sampleChallenge])
        let text = String(decoding: request.message(origin: "https://alpha.invalid"), as: UTF8.self)
        #expect(text == "lab-term-devicekey-v1\nregister\nhttps://alpha.invalid\nAAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
    }

    @Test func acceptsAssert() throws {
        #expect(try DeviceKeyRequest.parse(["action": "sign", "ceremony": "assert", "challenge": sampleChallenge]).ceremony == .assert)
    }

    @Test func refusesAnythingElse() {
        let bad: [Any] = [
            "sign",
            ["action": "sign", "ceremony": "register"],
            ["action": "sign", "ceremony": "register", "challenge": sampleChallenge, "origin": "https://evil.invalid"],
            ["action": "publicKey", "ceremony": "register", "challenge": sampleChallenge],
            ["action": "sign", "ceremony": 1, "challenge": sampleChallenge],
        ]
        for body in bad {
            #expect(throws: DeviceKeyRequest.Refusal.malformed) { try DeviceKeyRequest.parse(body) }
        }
        #expect(throws: DeviceKeyRequest.Refusal.ceremony) {
            try DeviceKeyRequest.parse(["action": "sign", "ceremony": "devicekey", "challenge": sampleChallenge])
        }
        for challenge in [Base64URL.encode(Data(0..<31)), sampleChallenge + "=", "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh+", "not a challenge", String(repeating: "A", count: 43) + "A"] {
            #expect(throws: DeviceKeyRequest.Refusal.challenge) {
                try DeviceKeyRequest.parse(["action": "sign", "ceremony": "assert", "challenge": challenge])
            }
        }
    }

    @Test func base64URLRoundTrips() {
        let data = Data((0..<256).map { UInt8($0) })
        #expect(Base64URL.decode(Base64URL.encode(data)) == data)
        #expect(Base64URL.encode(Data([0, 255, 254])) == "AP_-")
        #expect(Base64URL.decode("AP+-") == nil)
    }
}

@MainActor
struct DeviceKeyBridgeTests {
    let origin = "https://alpha.invalid:8443"

    @Test func signsForTheTerminalOriginOnly() async throws {
        let signer = SoftwareSigner()
        let bridge = DeviceKeyBridge(signer: signer) { "https://alpha.invalid:8443" }
        let (reply, error) = await bridge.respond(to: ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
                                                   from: origin, isMainFrame: true)
        #expect(error == nil)
        let result = try #require(reply as? [String: String])
        #expect(Set(result.keys) == ["publicKey", "signature"])
        let publicKey = try #require(Base64URL.decode(result["publicKey"]!))
        #expect(publicKey.count == 65 && publicKey.first == 4)
        let message = Data("lab-term-devicekey-v1\nassert\nhttps://alpha.invalid:8443\n\(sampleChallenge)".utf8)
        #expect(signer.verifies(try #require(Base64URL.decode(result["signature"]!)), message))
    }

    @Test func refusesOtherCallersWithoutTouchingTheKey() async {
        let signer = SoftwareSigner()
        let bridge = DeviceKeyBridge(signer: signer) { "https://alpha.invalid:8443" }
        let body: [String: Any] = ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge]
        for (caller, mainFrame) in [("https://evil.invalid", true), ("https://alpha.invalid", true), (origin, false)] {
            let (reply, error) = await bridge.respond(to: body, from: caller, isMainFrame: mainFrame)
            #expect(reply == nil && error == "refused")
        }
        let (reply, error) = await bridge.respond(to: ["action": "sign"], from: origin, isMainFrame: true)
        #expect(reply == nil && error == "refused")
        #expect(signer.signed.isEmpty)
    }

    @Test func refusesWhenNoTerminalIsConfigured() async {
        let signer = SoftwareSigner()
        let bridge = DeviceKeyBridge(signer: signer) { nil }
        let (reply, error) = await bridge.respond(to: ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
                                                   from: origin, isMainFrame: true)
        #expect(reply == nil && error == "refused" && signer.signed.isEmpty)
    }

    @Test func signerOutcomesReachThePageAsOneWord() async {
        for (failure, word) in [(DeviceKeyError.reset, "reset"), (.unavailable, "unavailable"), (.failed, "failed")] {
            let signer = SoftwareSigner()
            signer.failure = failure
            let bridge = DeviceKeyBridge(signer: signer) { "https://alpha.invalid:8443" }
            let (reply, error) = await bridge.respond(to: ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
                                                       from: origin, isMainFrame: true)
            #expect(reply == nil && error == word)
        }
        let signer = SoftwareSigner()
        signer.failure = URLError(.unknown)
        let bridge = DeviceKeyBridge(signer: signer) { "https://alpha.invalid:8443" }
        let (_, error) = await bridge.respond(to: ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
                                              from: origin, isMainFrame: true)
        #expect(error == "failed")
    }

    @Test func aCancelledTouchIDIsReportedAsCancelled() async {
        let signer = SoftwareSigner()
        signer.failure = DeviceKeyError.cancelled
        let bridge = DeviceKeyBridge(signer: signer) { "https://alpha.invalid:8443" }
        let (reply, error) = await bridge.respond(to: ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
                                                   from: origin, isMainFrame: true)
        #expect(reply == nil && error == "cancelled")
    }
}

struct KeyInvalidationTests {
    // Review R1: only a confirmed change of the enrolled fingerprints resets the key;
    // a cancel, a lockout, a locked phone or an unknown state never does.
    @Test func onlyAConfirmedFingerprintChangeResetsTheKey() {
        let a = Data([1, 2, 3]), b = Data([4, 5, 6])
        #expect(KeyInvalidation.confirmed(savedState: a, currentState: b))
        #expect(!KeyInvalidation.confirmed(savedState: a, currentState: a))
        #expect(!KeyInvalidation.confirmed(savedState: nil, currentState: b))
        #expect(!KeyInvalidation.confirmed(savedState: a, currentState: nil))
        #expect(!KeyInvalidation.confirmed(savedState: nil, currentState: nil))
    }

    // LOA-N2: a delete that failed leaves the old key, so it must not be reported as reset.
    @Test func aFailedKeyDeleteIsNotReportedAsReset() {
        #expect(KeyInvalidation.error(afterDelete: false) == .failed)
        #expect(KeyInvalidation.error(afterDelete: true) == .reset)
    }
}
