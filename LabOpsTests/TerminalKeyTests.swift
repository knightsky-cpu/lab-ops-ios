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

// HZ-I: the signer's saved fingerprint-set record and the Settings reset. The Secure
// Enclave itself (making a key, signing, a real fingerprint change) cannot run in the
// simulator, so these cover the record handling and the reset outcome around it.
@Suite(.serialized)
struct SignerRecordTests {
    let defaults: UserDefaults
    let signer: SecureEnclaveSigner
    let saved = Data([1, 2, 3])

    let suite: String

    init() {
        suite = "labops.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        signer = SecureEnclaveSigner(tag: Data("labops.tests.\(UUID().uuidString)".utf8), stateKey: "state", defaults: defaults)
    }

    // Each test gets its own suite; remove it so no plist is left behind.
    func cleanUp() { defaults.removePersistentDomain(forName: suite) }

    // N1: a key made while the fingerprint state cannot be read (a lockout) must not
    // leave an older record, which would later pass for the new key's record.
    @Test func aNewKeyWithNoReadableStateClearsAnOlderRecord() {
        defer { cleanUp() }
        defaults.set(saved, forKey: "state")
        SecureEnclaveSigner.recordState(nil, stateKey: "state", defaults: defaults)
        #expect(defaults.data(forKey: "state") == nil)
    }

    @Test func aNewKeyRecordsTheCurrentState() {
        defer { cleanUp() }
        let current = Data([9, 9])
        defaults.set(saved, forKey: "state")
        SecureEnclaveSigner.recordState(current, stateKey: "state", defaults: defaults)
        #expect(defaults.data(forKey: "state") == current)
        defaults.removeObject(forKey: "state")
        SecureEnclaveSigner.recordState(current, stateKey: "state", defaults: defaults)
        #expect(defaults.data(forKey: "state") == current)
    }

    // T1: reset forgets the key and its record, and a missing key still counts as gone.
    @Test func resetClearsTheRecordAndReportsTheKeyGone() async {
        defer { cleanUp() }
        defaults.set(saved, forKey: "state")
        #expect(await signer.reset())
        #expect(defaults.data(forKey: "state") == nil)
        #expect(await signer.existingPublicKey() == nil)
    }

    @Test func deleteClearsTheRecordWhenTheKeyIsGone() {
        defer { cleanUp() }
        defaults.set(saved, forKey: "state")
        #expect(SecureEnclaveSigner.delete(tag: signer.tag, stateKey: "state", defaults: defaults))
        #expect(defaults.data(forKey: "state") == nil)
    }

    @Test func deleteTreatsAMissingKeyAsGoneAndClearsTheRecord() {
        defer { cleanUp() }
        defaults.set(saved, forKey: "state")
        #expect(SecureEnclaveSigner.delete(tag: signer.tag, stateKey: "state", defaults: defaults, deleteItem: { _ in errSecItemNotFound }))
        #expect(defaults.data(forKey: "state") == nil)
    }

    @Test func aFailedDeleteKeepsTheRecordAndReturnsFalse() {
        defer { cleanUp() }
        defaults.set(saved, forKey: "state")
        #expect(!SecureEnclaveSigner.delete(tag: signer.tag, stateKey: "state", defaults: defaults, deleteItem: { _ in errSecInteractionNotAllowed }))
        #expect(defaults.data(forKey: "state") == saved)
    }
}

struct TerminalKeyResetTests {
    // N3 (first half): a failed reset must say so.
    @Test func aFailedResetShowsAMessage() {
        let text = TerminalKeyReset.footer(result: false)
        #expect(text.hasPrefix("Could not reset"))
        #expect(text == "Could not reset the terminal key; it may still be in place. Try again.")
        #expect(text != TerminalKeyReset.footer(result: nil))
    }

    @Test func aSuccessfulResetSaysToPairAgain() {
        #expect(TerminalKeyReset.footer(result: true).hasPrefix("Done."))
        #expect(TerminalKeyReset.footer(result: nil).hasPrefix("When another device"))
    }
}
