import CryptoKit
import Foundation
import Testing
import UIKit
@testable import LabOps

// PBc: version 2 bridge requests. The app parses the statement itself, shows its
// purpose, and signs lab-term-devicekey-v2\n<purpose>\n<origin>\n<b64url SHA-256(statement)>.

enum PBc {
    static let origin = "https://alpha.invalid:8443"
    /// The P-256 base point: a valid public key that every lane can write down.
    static let point = Data([0x04]
        + hex("6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296")
        + hex("4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5"))
    static let pointText = "BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU"
    /// The same x with y + 1: 65 bytes, but not on the curve.
    static let offCurve: Data = {
        var bytes = point
        bytes[64] &+= 1
        return bytes
    }()
    static let nonce = Base64URL.encode(Data(0..<32))
    /// 1 800 000 000 000 ms, as the device's own clock.
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let hourLater: Int64 = 1_800_003_600_000
    static let deviceKey = #"{"kind":"devicekey","publicKey":"\#(pointText)"}"#
    static let passkey = #"{"kind":"passkey","credentialId":"AAECAwQFBgcICQoLDA0ODw","publicKey":"\#(pointText)"}"#
    static let label = "lane-1 phone"

    static func pass(origin: String = origin, key: String = pointText, expires: String = String(hourLater), nonce: String = nonce) -> String {
        "lab-term-pass-v1\n\(origin)\n\(key)\n\(expires)\n\(nonce)"
    }

    static func endorse(origin: String = origin, key: String = deviceKey, label: String = label) -> String {
        "lab-term-endorse-v2\n\(origin)\n\(key)\n\(label)"
    }

    static func body(_ purpose: String, _ statement: String) -> [String: Any] {
        ["action": "sign", "purpose": purpose, "statement": statement]
    }

    static func hex(_ text: String) -> [UInt8] {
        stride(from: 0, to: text.count, by: 2).map { i in
            let start = text.index(text.startIndex, offsetBy: i)
            return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
        }
    }
}

struct PurposeRequestTests {
    func parse(_ body: Any, now: Date = PBc.now) throws(DeviceKeyRequest.Refusal) -> PurposeRequest {
        try PurposeRequest.parse(body, origin: PBc.origin, now: now)
    }

    @Test func unlockMessageBytesAreExact() throws {
        let request = try parse(PBc.body("unlock", PBc.pass()))
        #expect(request.purpose == .unlock)
        let text = String(decoding: request.message(origin: PBc.origin), as: UTF8.self)
        #expect(text == "lab-term-devicekey-v2\nunlock\nhttps://alpha.invalid:8443\nzqq3JzGdCdr115jvGRqVXZ2Lywcec49YFq77tDvivXg")
    }

    @Test func approveMessageBytesAreExact() throws {
        let request = try parse(PBc.body("approve", PBc.endorse()))
        #expect(request.purpose == .approve)
        #expect(request.label == PBc.label)
        #expect(request.ownerKey == PBc.deviceKey)
        let text = String(decoding: request.message(origin: PBc.origin), as: UTF8.self)
        #expect(text == "lab-term-devicekey-v2\napprove\nhttps://alpha.invalid:8443\nFzEga-iD8-zAmrC4N6CXqHEYX477nxjOshPGA5WDWYM")
    }

    @Test func theMessageHashesTheStatementTheAppParsed() throws {
        let statement = PBc.pass()
        let request = try parse(PBc.body("unlock", statement))
        let hash = Base64URL.encode(Data(SHA256.hash(data: Data(statement.utf8))))
        #expect(request.message(origin: PBc.origin) == Data("lab-term-devicekey-v2\nunlock\n\(PBc.origin)\n\(hash)".utf8))
        #expect(request.statement == statement)
    }

    @Test func approvesAPasskeyTarget() throws {
        let request = try parse(PBc.body("approve", PBc.endorse(key: PBc.passkey)))
        #expect(request.ownerKey == PBc.passkey)
        #expect(request.matchingCode == "DEEE-A0E5")
    }

    @Test func refusesUnknownOrMissingRequestKeys() {
        let bad: [Any] = [
            ["action": "sign", "purpose": "unlock"],
            ["action": "sign", "statement": PBc.pass()],
            ["action": "sign", "purpose": "unlock", "statement": PBc.pass(), "origin": PBc.origin],
            ["action": "sign", "purpose": "unlock", "statement": PBc.pass(), "ceremony": "assert"],
            ["action": "sign", "purpose": "unlock", "statement": PBc.pass(), "challenge": sampleChallenge],
            ["action": "publicKey", "purpose": "unlock", "statement": PBc.pass()],
            ["action": "sign", "purpose": 1, "statement": PBc.pass()],
            ["action": "sign", "purpose": "unlock", "statement": Data(PBc.pass().utf8)],
            ["action": "sign", "purpose": "register", "statement": PBc.pass()],
            ["action": "sign", "purpose": "Unlock", "statement": PBc.pass()],
            ["action": "sign", "ceremony": "assert", "challenge": sampleChallenge],
            "sign",
        ]
        for body in bad {
            #expect(throws: DeviceKeyRequest.Refusal.self) { try parse(body) }
        }
    }

    @Test func refusesAStatementForTheOtherPurpose() {
        #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("approve", PBc.pass())) }
        #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.endorse())) }
    }

    @Test func refusesAPassForAnotherOrigin() {
        for origin in ["https://evil.invalid:8443", "https://alpha.invalid", "https://ALPHA.invalid:8443",
                       "https://alpha.invalid:8443/", "http://alpha.invalid:8443", ""] {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.pass(origin: origin))) }
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("approve", PBc.endorse(origin: origin))) }
        }
    }

    @Test func passExpiryMustBeAheadAndWithinOneHourTwoMinutes() throws {
        // The edges: just after now, and exactly 1 h 2 min ahead, are accepted.
        _ = try parse(PBc.body("unlock", PBc.pass(expires: "1800000000001")))
        _ = try parse(PBc.body("unlock", PBc.pass(expires: "1800003720000")))
        for expires in ["1800000000000", "1799999999999", "1800003720001", "1900000000000"] {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.pass(expires: expires))) }
        }
    }

    @Test func passExpiryMustBeACanonicalInteger() {
        for expires in ["01800003600000", "+1800003600000", "-1800003600000", "1800003600000.0", "1.8e12", " 1800003600000",
                        "", "0", "99999999999999999999", "18000036OOOOO"] {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.pass(expires: expires))) }
        }
    }

    @Test func passNeedsAValidSessionKeyAndA32ByteNonce() {
        let badKeys = [Base64URL.encode(PBc.offCurve), Base64URL.encode(PBc.point.prefix(64)), Base64URL.encode(PBc.point + Data([0])),
                       Base64URL.encode(Data([0x02]) + PBc.point[1..<33]), PBc.pointText + "=", "", "not a key"]
        for key in badKeys {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.pass(key: key))) }
        }
        let badNonces = [Base64URL.encode(Data(0..<31)), Base64URL.encode(Data(0..<33)), PBc.nonce + "=",
                         "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9", ""]
        for nonce in badNonces {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("unlock", PBc.pass(nonce: nonce))) }
        }
    }

    @Test func refusesExtraLinesCarriageReturnsAndOtherVersions() {
        let pass = PBc.pass(), endorse = PBc.endorse()
        let bad: [(String, String)] = [
            ("unlock", pass + "\n"),
            ("unlock", pass + "\nextra"),
            ("unlock", "\n" + pass),
            ("unlock", pass.replacingOccurrences(of: "\n", with: "\r\n")),
            ("unlock", pass + "\r"),
            ("unlock", pass.replacingOccurrences(of: "lab-term-pass-v1", with: "lab-term-pass-v2")),
            ("approve", endorse + "\n"),
            ("approve", endorse + "\nextra"),
            ("approve", endorse.replacingOccurrences(of: "\n", with: "\r\n")),
            ("approve", endorse + "\r"),
            ("approve", endorse.replacingOccurrences(of: "lab-term-endorse-v2", with: "lab-term-endorse-v1")),
            ("approve", ""),
        ]
        for (purpose, statement) in bad {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body(purpose, statement)) }
        }
    }

    @Test func approveNeedsTheCanonicalKeyByteForByte() {
        let p = PBc.pointText
        let id = "AAECAwQFBgcICQoLDA0ODw"
        let bad = [
            #"{"kind": "devicekey","publicKey":"\#(p)"}"#,
            #"{"publicKey":"\#(p)","kind":"devicekey"}"#,
            #"{"kind":"devicekey","publicKey":"\#(p)"} "#,
            #"{"kind":"devicekey","credentialId":"\#(id)","publicKey":"\#(p)"}"#,
            #"{"kind":"devicekey","publicKey":"\#(p)","extra":1}"#,
            #"{"kind":"devicekey","publicKey":"\#(Base64URL.encode(PBc.offCurve))"}"#,
            #"{"kind":"devicekey","publicKey":"\#(p)="}"#,
            #"{"kind":"devicekey","publicKey":"\#(Base64URL.encode(PBc.point.prefix(64)))"}"#,
            #"{"kind":"passkey","publicKey":"\#(p)"}"#,
            #"{"kind":"passkey","credentialId":"\#(Base64URL.encode(Data(0..<15)))","publicKey":"\#(p)"}"#,
            #"{"kind":"passkey","credentialId":"\#(Base64URL.encode(Data(repeating: 1, count: 1024)))","publicKey":"\#(p)"}"#,
            #"{"kind":"passkey","publicKey":"\#(p)","credentialId":"\#(id)"}"#,
            #"{"kind":"webauthn","publicKey":"\#(p)"}"#,
            // A JSON escape that decodes to the same key is still not the canonical bytes.
            "{\"kind\":\"devicekey\",\"publicKey\":\"" + "\\" + "u0042" + p.dropFirst() + "\"}",
            "",
            "null",
        ]
        for key in bad {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("approve", PBc.endorse(key: key))) }
        }
        // The largest credential id the hub accepts (1023 bytes) is still canonical.
        let longest = #"{"kind":"passkey","credentialId":"\#(Base64URL.encode(Data(repeating: 1, count: 1023)))","publicKey":"\#(p)"}"#
        #expect((try? parse(PBc.body("approve", PBc.endorse(key: longest)))) != nil)
    }

    @Test func approveNeedsAValidLabel() throws {
        for label in ["a", String(repeating: "x", count: 40), "Lane 1.phone_2-b"] {
            #expect(try parse(PBc.body("approve", PBc.endorse(label: label))).label == label)
        }
        for label in ["", String(repeating: "x", count: 41), "lane/1", "lane\t1", "caf\u{e9}", "lane\u{0}1", "lane:1", "\"lane\""] {
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try parse(PBc.body("approve", PBc.endorse(label: label))) }
        }
    }
}

struct MatchingCodeTests {
    @Test func theCodeIsTheFirstFourHashBytesInUpperCaseHex() {
        #expect(MatchingCode.of(canonicalKey: PBc.deviceKey) == "056A-741C")
        #expect(MatchingCode.of(canonicalKey: PBc.passkey) == "DEEE-A0E5")
        let code = MatchingCode.of(canonicalKey: "anything")
        #expect(code.count == 9)
        #expect(code.wholeMatch(of: /[0-9A-F]{4}-[0-9A-F]{4}/) != nil)
    }

    @Test func theDeviceKeyIsWrittenInCanonicalForm() {
        #expect(MatchingCode.canonicalDeviceKey(publicKey: PBc.point) == PBc.deviceKey)
    }

    @Test func settingsShowsThisDevicesOwnCodeOrNoKeyYet() {
        #expect(MatchingCode.ownCode(publicKey: PBc.point) == "056A-741C")
        #expect(MatchingCode.ownCode(publicKey: nil) == "No key yet")
    }

    @Test func approveRequestsCarryTheCodeOfTheKeyTheyName() throws {
        let request = try PurposeRequest.parse(PBc.body("approve", PBc.endorse()), origin: PBc.origin, now: PBc.now)
        #expect(request.matchingCode == "056A-741C")
        let unlock = try PurposeRequest.parse(PBc.body("unlock", PBc.pass()), origin: PBc.origin, now: PBc.now)
        #expect(unlock.matchingCode == nil)
    }
}

struct TouchIDReasonTests {
    @Test func eachPurposeHasItsOwnText() throws {
        #expect(TouchIDReason.v1 == "Unlock the lab terminal")
        #expect(TouchIDReason.unlock == "Unlock the lab terminal for 1 hour")
        #expect(TouchIDReason.approve(label: "lane-1 phone") == "Approve device lane-1 phone")
        let unlock = try PurposeRequest.parse(PBc.body("unlock", PBc.pass()), origin: PBc.origin, now: PBc.now)
        #expect(unlock.reason == "Unlock the lab terminal for 1 hour")
        let approve = try PurposeRequest.parse(PBc.body("approve", PBc.endorse()), origin: PBc.origin, now: PBc.now)
        #expect(approve.reason == "Approve device lane-1 phone")
    }

    @Test func theApproveSheetNamesTheDevice() {
        #expect(ApproveSheet.title(label: "lane-1 phone") == "Approve device \u{201C}lane-1 phone\u{201D}?")
    }
}

/// Stands in for the native sheet: answers Approve or Cancel, or waits until told.
@MainActor
final class FakePrompt: ApprovalPrompt {
    var answer: Bool
    var asked: [(label: String, code: String)] = []
    var hold = false
    private var waiting: CheckedContinuation<Bool, Never>?

    init(answer: Bool) { self.answer = answer }

    func confirm(label: String, code: String, in window: UIWindow?) async -> Bool {
        asked.append((label, code))
        guard hold else { return answer }
        return await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        waiting?.resume(returning: answer)
        waiting = nil
    }
}

@MainActor
struct PurposeBridgeTests {
    let origin = PBc.origin

    func bridge(_ signer: SoftwareSigner, _ prompt: FakePrompt) -> DeviceKeyBridge {
        DeviceKeyBridge(signer: signer, prompt: prompt, now: { PBc.now }) { PBc.origin }
    }

    @Test func unlockSignsTheVersion2MessageWithItsOwnReasonAndNoSheet() async throws {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: false)
        let (reply, error) = await bridge(signer, prompt).respond(to: PBc.body("unlock", PBc.pass()), from: origin, isMainFrame: true)
        #expect(error == nil)
        let result = try #require(reply as? [String: String])
        #expect(Set(result.keys) == ["publicKey", "signature"])
        let message = Data("lab-term-devicekey-v2\nunlock\nhttps://alpha.invalid:8443\nzqq3JzGdCdr115jvGRqVXZ2Lywcec49YFq77tDvivXg".utf8)
        #expect(signer.signed == [message])
        #expect(signer.reasons == ["Unlock the lab terminal for 1 hour"])
        #expect(signer.verifies(try #require(Base64URL.decode(result["signature"]!)), message))
        #expect(prompt.asked.isEmpty)
    }

    @Test func approveAsksTheSheetThenSignsWithItsOwnReason() async throws {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: true)
        let (reply, error) = await bridge(signer, prompt).respond(to: PBc.body("approve", PBc.endorse()), from: origin, isMainFrame: true)
        #expect(error == nil)
        #expect(prompt.asked.count == 1)
        #expect(prompt.asked.first?.label == "lane-1 phone" && prompt.asked.first?.code == "056A-741C")
        let message = Data("lab-term-devicekey-v2\napprove\nhttps://alpha.invalid:8443\nFzEga-iD8-zAmrC4N6CXqHEYX477nxjOshPGA5WDWYM".utf8)
        #expect(signer.signed == [message])
        #expect(signer.reasons == ["Approve device lane-1 phone"])
        let result = try #require(reply as? [String: String])
        #expect(signer.verifies(try #require(Base64URL.decode(result["signature"]!)), message))
    }

    @Test func cancelSignsNothing() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: false)
        let (reply, error) = await bridge(signer, prompt).respond(to: PBc.body("approve", PBc.endorse()), from: origin, isMainFrame: true)
        #expect(reply == nil && error == "cancelled")
        #expect(prompt.asked.count == 1)
        #expect(signer.signed.isEmpty)
    }

    @Test func aRefusedStatementNeverReachesTheSheetOrTheKey() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: true)
        let b = bridge(signer, prompt)
        for body in [PBc.body("approve", PBc.endorse(origin: "https://evil.invalid:8443")),
                     PBc.body("approve", PBc.endorse(label: "")),
                     PBc.body("unlock", PBc.pass(expires: "1800003720001")),
                     PBc.body("unlock", PBc.endorse()),
                     ["action": "sign", "purpose": "approve", "statement": PBc.endorse(), "label": "x"]] {
            let (reply, error) = await b.respond(to: body, from: origin, isMainFrame: true)
            #expect(reply == nil && error == "refused")
        }
        #expect(prompt.asked.isEmpty && signer.signed.isEmpty)
    }

    @Test func version2RequestsAreRefusedFromOtherCallers() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: true)
        let b = bridge(signer, prompt)
        for (caller, mainFrame) in [("https://evil.invalid", true), (origin, false)] {
            let (reply, error) = await b.respond(to: PBc.body("approve", PBc.endorse()), from: caller, isMainFrame: mainFrame)
            #expect(reply == nil && error == "refused")
        }
        #expect(prompt.asked.isEmpty && signer.signed.isEmpty)
    }

    @Test func theClockDecidesWhetherAPassIsCurrent() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: true)
        // Two hours later the same pass has expired.
        let late = DeviceKeyBridge(signer: signer, prompt: prompt, now: { PBc.now.addingTimeInterval(7200) }) { PBc.origin }
        let (reply, error) = await late.respond(to: PBc.body("unlock", PBc.pass()), from: origin, isMainFrame: true)
        #expect(reply == nil && error == "refused" && signer.signed.isEmpty)
    }

    @Test func aSecondApproveWhileTheSheetIsOpenIsRefused() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: true)
        prompt.hold = true
        let b = bridge(signer, prompt)
        let origin = origin
        let first = Task { @MainActor () -> (Bool, String?) in
            let (reply, error) = await b.respond(to: PBc.body("approve", PBc.endorse()), from: origin, isMainFrame: true)
            return (reply != nil, error)
        }
        var spins = 0
        while prompt.asked.isEmpty, spins < 10_000 { await Task.yield(); spins += 1 }
        #expect(prompt.asked.count == 1)
        let (reply, error) = await b.respond(to: PBc.body("approve", PBc.endorse(label: "other")), from: origin, isMainFrame: true)
        #expect(reply == nil && error == "refused")
        #expect(prompt.asked.count == 1)
        prompt.release()
        let (firstSigned, firstError) = await first.value
        #expect(firstError == nil && firstSigned)
        #expect(signer.reasons == ["Approve device lane-1 phone"])
    }

    @Test func version1KeepsItsMessageAndReason() async {
        let signer = SoftwareSigner(), prompt = FakePrompt(answer: false)
        let (_, error) = await bridge(signer, prompt).respond(to: ["action": "sign", "ceremony": "register", "challenge": sampleChallenge],
                                                               from: origin, isMainFrame: true)
        #expect(error == nil)
        #expect(signer.signed == [Data("lab-term-devicekey-v1\nregister\n\(origin)\n\(sampleChallenge)".utf8)])
        #expect(signer.reasons == ["Unlock the lab terminal"])
        #expect(prompt.asked.isEmpty)
    }
}
