import CryptoKit
import Foundation
import LocalAuthentication
import Security

// The lab terminal's sign-in inside the app (PLAN.md section 5, D10): a Touch ID key
// in the Secure Enclave, used through one narrow web-view message handler.

/// Where the terminal lives: the dashboard's host on port 8443, HTTPS only.
enum TerminalAddress {
    static let port = 8443

    static func url(forDashboard dashboard: URL) -> URL? {
        guard dashboard.scheme?.lowercased() == "https", let host = dashboard.host()?.lowercased(), !host.isEmpty else {
            return nil
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.port = port
        parts.path = "/"
        return parts.url
    }

    /// A browser's serialization of an origin: scheme://host, plus :port unless it is the default.
    /// The gateway binds the signed message to exactly this text.
    static func webOrigin(scheme: String, host: String, port: Int?) -> String {
        let scheme = scheme.lowercased()
        let host = host.lowercased()
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        guard let port, port != 0, port != defaultPort else { return "\(scheme)://\(host)" }
        return "\(scheme)://\(host):\(port)"
    }

    static func webOrigin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host() else { return nil }
        return webOrigin(scheme: scheme, host: host, port: url.port)
    }
}

/// What the page may ask the app to sign. Anything else is refused.
struct DeviceKeyRequest: Equatable, Sendable {
    enum Ceremony: String, Sendable { case register, assert }
    enum Refusal: Error, Equatable { case malformed, ceremony, challenge, purpose, statement }

    let ceremony: Ceremony
    let challenge: String

    /// The body must be exactly {action: "sign", ceremony, challenge}, with a
    /// 32-byte challenge in unpadded base64url (as the gateway issues them).
    static func parse(_ body: Any) throws(Refusal) -> DeviceKeyRequest {
        guard let dict = body as? [String: Any], Set(dict.keys) == ["action", "ceremony", "challenge"],
              dict["action"] as? String == "sign",
              let ceremonyText = dict["ceremony"] as? String,
              let challenge = dict["challenge"] as? String else { throw .malformed }
        guard let ceremony = Ceremony(rawValue: ceremonyText) else { throw .ceremony }
        guard challenge.count == 43, Base64URL.decode(challenge)?.count == 32,
              Base64URL.encode(Base64URL.decode(challenge) ?? Data()) == challenge else { throw .challenge }
        return DeviceKeyRequest(ceremony: ceremony, challenge: challenge)
    }

    /// The v1 message the gateway verifies. The app, never the page, supplies the
    /// origin, so a signature can only ever be used at the terminal's own address.
    func message(origin: String) -> Data {
        Data("lab-term-devicekey-v1\n\(ceremony.rawValue)\n\(origin)\n\(challenge)".utf8)
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Canonical unpadded base64url only, never empty, as the gateway accepts it.
    static func strict(_ text: String) -> Data? {
        guard !text.isEmpty, let data = decode(text), !data.isEmpty, encode(data).utf8.elementsEqual(text.utf8) else { return nil }
        return data
    }

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

/// Holds the terminal key and signs with it.
protocol DeviceKeySigner: Sendable {
    /// After Touch ID: the key's public half as 65 uncompressed P-256 bytes and an
    /// ECDSA P-256 SHA-256 signature (ASN.1 DER) over the message, both from the
    /// same key, which is created on first use.
    func sign(_ message: Data, reason: String) async throws -> (publicKey: Data, signature: Data)
}

/// The Touch ID text for each kind of request (PBc), so the owner sees what a tap does.
enum TouchIDReason {
    /// Version 1 requests: pairing, adding a key, and the raw sign-in or step-up challenge.
    static let v1 = "Unlock the lab terminal"
    static let unlock = "Unlock the lab terminal for 1 hour"
    static func approve(label: String) -> String { "Approve device \(label)" }
}

/// The matching code (PBc): the first 4 bytes of SHA-256(canonical owner key), as
/// XXXX-XXXX in upper-case hex. The Approve sheet shows the code of the key it would
/// endorse, and the device being approved shows its own.
enum MatchingCode {
    static func of(canonicalKey: String) -> String {
        let hex = SHA256.hash(data: Data(canonicalKey.utf8)).prefix(4).map { String(format: "%02X", $0) }.joined()
        return "\(hex.prefix(4))-\(hex.suffix(4))"
    }

    /// The hub's canonical JSON for a device key: {"kind":"devicekey","publicKey":"<b64url>"}.
    static func canonicalDeviceKey(publicKey: Data) -> String {
        #"{"kind":"devicekey","publicKey":"\#(Base64URL.encode(publicKey))"}"#
    }

    /// Settings' line for this iPhone's own key.
    static func ownCode(publicKey: Data?) -> String {
        guard let publicKey else { return "No key yet" }
        return of(canonicalKey: canonicalDeviceKey(publicKey: publicKey))
    }
}

/// A version 2 request (PBc): {action: "sign", purpose: "unlock" | "approve", statement}.
/// The app reads the statement itself, checks it strictly for its purpose, and signs
/// lab-term-devicekey-v2\n<purpose>\n<origin>\n<b64url SHA-256(statement)>. It never
/// signs a hash the page hands it.
struct PurposeRequest: Equatable, Sendable {
    enum Purpose: String, Sendable { case unlock, approve }

    let purpose: Purpose
    /// The statement exactly as parsed; its bytes are what the message hashes.
    let statement: String
    /// Approve only: the device being approved and its canonical owner key.
    let label: String?
    let ownerKey: String?

    /// The furthest ahead a pass may expire, in ms: the hub's and agents' PassAhead, 1 h 2 min.
    static let passAhead: Int64 = 62 * 60 * 1000

    static func parse(_ body: Any, origin: String, now: Date) throws(DeviceKeyRequest.Refusal) -> PurposeRequest {
        guard let dict = body as? [String: Any], Set(dict.keys) == ["action", "purpose", "statement"],
              dict["action"] as? String == "sign",
              let purposeText = dict["purpose"] as? String,
              let statement = dict["statement"] as? String else { throw .malformed }
        guard let purpose = Purpose(rawValue: purposeText) else { throw .purpose }
        guard let lines = Statement.lines(statement) else { throw .statement }
        switch purpose {
        case .unlock:
            // lab-term-pass-v1\n<origin>\n<b64url session key>\n<expires ms>\n<b64url nonce>
            guard statement.utf8.count <= 1024, lines.count == 5,
                  Statement.same(lines[0], "lab-term-pass-v1"), Statement.same(lines[1], origin),
                  let sessionKey = Base64URL.strict(lines[2]), Statement.isPoint(sessionKey),
                  let expires = Statement.decimal(lines[3]),
                  let nonce = Base64URL.strict(lines[4]), nonce.count == 32 else { throw .statement }
            let nowMs = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
            guard expires > nowMs, expires <= nowMs + passAhead else { throw .statement }
            return PurposeRequest(purpose: .unlock, statement: statement, label: nil, ownerKey: nil)
        case .approve:
            // lab-term-endorse-v2\n<origin>\n<canonical owner key>\n<label>
            guard lines.count == 4,
                  Statement.same(lines[0], "lab-term-endorse-v2"), Statement.same(lines[1], origin),
                  Statement.isCanonicalOwnerKey(lines[2]), Statement.isLabel(lines[3]) else { throw .statement }
            return PurposeRequest(purpose: .approve, statement: statement, label: lines[3], ownerKey: lines[2])
        }
    }

    /// The version 2 message. The app, never the page, supplies the origin.
    func message(origin: String) -> Data {
        let hash = Base64URL.encode(Data(SHA256.hash(data: Data(statement.utf8))))
        return Data("lab-term-devicekey-v2\n\(purpose.rawValue)\n\(origin)\n\(hash)".utf8)
    }

    var reason: String {
        switch purpose {
        case .unlock: TouchIDReason.unlock
        case .approve: TouchIDReason.approve(label: label ?? "")
        }
    }

    /// Approve only: the code of the key the statement would endorse.
    var matchingCode: String? { ownerKey.map(MatchingCode.of(canonicalKey:)) }
}

/// Strict, byte-level checks for version 2 statements, matching the gateway's.
private enum Statement {
    /// The lines of a statement split on \n, or nil if it holds any \r. Works on the
    /// UTF-8 bytes, because Swift treats \r\n as one character.
    static func lines(_ statement: String) -> [String]? {
        let bytes = Array(statement.utf8)
        guard !bytes.contains(0x0D) else { return nil }
        return bytes.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Byte equality: Swift's == would also match canonically equivalent Unicode.
    static func same(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    /// An uncompressed P-256 point on the curve.
    static func isPoint(_ raw: Data) -> Bool {
        raw.count == 65 && raw.first == 0x04 && (try? P256.Signing.PublicKey(x963Representation: raw)) != nil
    }

    /// The canonical decimal form: digits only, no leading zero, at most 19 digits, fits in Int64.
    static func decimal(_ text: String) -> Int64? {
        let bytes = Array(text.utf8)
        guard (1...19).contains(bytes.count), bytes[0] != UInt8(ascii: "0"),
              bytes.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int64(text)
    }

    /// The hub's validLabel: 1 to 40 of A–Z, a–z, 0–9, space, '.', '_' and '-'.
    static func isLabel(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...40).contains(bytes.count) && bytes.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: " "), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"): true
            default: false
            }
        }
    }

    /// The hub's canonical owner-key JSON, byte for byte: the key is read, checked as the
    /// hub checks it, written again in canonical form and compared with the text given.
    static func isCanonicalOwnerKey(_ text: String) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let kind = object["kind"] as? String, let publicKeyText = object["publicKey"] as? String,
              let publicKey = Base64URL.strict(publicKeyText), isPoint(publicKey) else { return false }
        let canonical: String
        switch kind {
        case "devicekey":
            guard object.count == 2 else { return false }
            canonical = MatchingCode.canonicalDeviceKey(publicKey: publicKey)
        case "passkey":
            guard object.count == 3, let idText = object["credentialId"] as? String,
                  let id = Base64URL.strict(idText), (16...1023).contains(id.count) else { return false }
            canonical = #"{"kind":"passkey","credentialId":"\#(Base64URL.encode(id))","publicKey":"\#(Base64URL.encode(publicKey))"}"#
        default:
            return false
        }
        return same(canonical, text)
    }
}

struct DeviceKeyError: Error, Equatable, Sendable {
    let reason: String
    static let unavailable = DeviceKeyError(reason: "unavailable")
    static let failed = DeviceKeyError(reason: "failed")
    /// Touch ID was cancelled, failed, or is locked out: nothing changed.
    static let cancelled = DeviceKeyError(reason: "cancelled")
    /// The key stopped working (for example the enrolled fingerprints changed) and
    /// was deleted; the next request makes a new one, so the phone must pair again.
    static let reset = DeviceKeyError(reason: "reset")
}

/// When a failed signature means the key itself is gone. Only a confirmed change of
/// the enrolled fingerprints does (the key was made with `.biometryCurrentSet`);
/// anything else (cancel, failed match, lockout, a locked phone, a passing error)
/// keeps the key, because a needless reset forces pairing again and the gateway
/// allows only two keys per device.
enum KeyInvalidation {
    static func confirmed(savedState: Data?, currentState: Data?) -> Bool {
        guard let savedState, let currentState else { return false }
        return savedState != currentState
    }

    /// What to report after the key delete that follows a confirmed change: `reset` only
    /// if the key is really gone. A failed delete leaves the old key in place, so say
    /// `failed` rather than ask the owner to pair again against a key that still loops.
    static func error(afterDelete deleted: Bool) -> DeviceKeyError {
        deleted ? .reset : .failed
    }
}

/// A non-exportable Secure Enclave key that needs Touch ID (or Face ID) for every
/// signature. Changing the enrolled fingerprints invalidates it: the signer then
/// deletes it and reports `reset`, and the page asks the owner to pair again.
struct SecureEnclaveSigner: DeviceKeySigner {
    let tag: Data
    /// Where the fingerprint-set state at key creation is kept (not a secret).
    let stateKey: String
    /// Where the record lives; tests pass a throwaway suite.
    /// UserDefaults is thread-safe; the compiler just does not know it for this SDK type.
    nonisolated(unsafe) var defaults: UserDefaults = .standard

    static let app: SecureEnclaveSigner = {
        let base = (Bundle.main.bundleIdentifier ?? "labops") + ".terminal.devicekey"
        return SecureEnclaveSigner(tag: Data(base.utf8), stateKey: base + ".biometry")
    }()

    /// Lookup, creation and deletion run one at a time, so two first requests cannot make two keys.
    private static let lock = NSLock()

    func sign(_ message: Data, reason: String) async throws -> (publicKey: Data, signature: Data) {
        let tag = tag, stateKey = stateKey, defaults = defaults
        return try await Task.detached {
            let context = LAContext()
            context.localizedReason = reason
            let key = try Self.lock.withLock { try Self.loadOrCreate(tag: tag, stateKey: stateKey, defaults: defaults, context: context) }
            guard let pub = SecKeyCopyPublicKey(key),
                  let publicKey = SecKeyCopyExternalRepresentation(pub, nil) as Data?, publicKey.count == 65 else {
                throw DeviceKeyError.failed
            }
            var error: Unmanaged<CFError>?
            if let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data? {
                // A success proves the current fingerprints match the key: record them if
                // nothing is recorded (a reinstall keeps the key but drops the record).
                if defaults.data(forKey: stateKey) == nil, let state = Self.biometryState() {
                    defaults.set(state, forKey: stateKey)
                }
                return (publicKey, signature)
            }
            error?.release()
            let saved = defaults.data(forKey: stateKey)
            if KeyInvalidation.confirmed(savedState: saved, currentState: Self.biometryState()) {
                let deleted = Self.lock.withLock { Self.delete(tag: tag, stateKey: stateKey, defaults: defaults) }
                throw KeyInvalidation.error(afterDelete: deleted)
            }
            throw DeviceKeyError.cancelled
        }.value
    }

    /// The current enrolled-fingerprints state, or nil if biometrics are unavailable.
    private static func biometryState() -> Data? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        return context.domainState.biometry.stateHash
    }

    private static func baseQuery(tag: Data) -> [String: Any] {
        [kSecClass as String: kSecClassKey,
         kSecAttrApplicationTag as String: tag,
         kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
         kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave]
    }

    /// Deletes the key and its record. The record is cleared only once the key is gone.
    @discardableResult
    static func delete(tag: Data, stateKey: String, defaults: UserDefaults,
                       deleteItem: (CFDictionary) -> OSStatus = { SecItemDelete($0) }) -> Bool {
        let status = deleteItem(baseQuery(tag: tag) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        defaults.removeObject(forKey: stateKey)
        return true
    }

    /// Keeps the fingerprint-set record in step with a key just made. No readable state
    /// (for example during a biometric lockout) must not leave an older record in place.
    static func recordState(_ state: Data?, stateKey: String, defaults: UserDefaults) {
        if let state {
            defaults.set(state, forKey: stateKey)
        } else {
            defaults.removeObject(forKey: stateKey)
        }
    }

    /// Settings' own code (PBc): the existing key's public half, or nil if there is no key.
    /// Never creates a key and never asks for Touch ID: reading a public key needs neither.
    func existingPublicKey() async -> Data? {
        let tag = tag
        return await Task.detached { () -> Data? in
            Self.lock.withLock {
                let context = LAContext()
                context.interactionNotAllowed = true
                var query = Self.baseQuery(tag: tag)
                query[kSecReturnRef as String] = true
                query[kSecUseAuthenticationContext as String] = context
                var item: CFTypeRef?
                guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let item,
                      CFGetTypeID(item) == SecKeyGetTypeID() else { return nil }
                let key = item as! SecKey // checked just above
                guard let pub = SecKeyCopyPublicKey(key),
                      let publicKey = SecKeyCopyExternalRepresentation(pub, nil) as Data?, publicKey.count == 65 else { return nil }
                return publicKey
            }
        }.value
    }

    /// Settings' escape hatch: forget the terminal key, so the phone pairs again with a new one.
    func reset() async -> Bool {
        let tag = tag, stateKey = stateKey, defaults = defaults
        return await Task.detached { Self.lock.withLock { Self.delete(tag: tag, stateKey: stateKey, defaults: defaults) } }.value
    }

    private static func loadOrCreate(tag: Data, stateKey: String, defaults: UserDefaults, context: LAContext) throws -> SecKey {
        var query = baseQuery(tag: tag)
        query[kSecReturnRef as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item {
            return item as! SecKey // the query asks for a key reference
        }
        // Create only when there is no key; any other lookup error must not add a second one.
        guard status == errSecItemNotFound else { throw DeviceKeyError.unavailable }
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], nil) else {
            throw DeviceKeyError.unavailable
        }
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits as String: 256,
                                         kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
                                         kSecPrivateKeyAttrs as String: [kSecAttrIsPermanent as String: true,
                                                                         kSecAttrApplicationTag as String: tag,
                                                                         kSecAttrAccessControl as String: access]]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            error?.release()
            throw DeviceKeyError.unavailable
        }
        // Remember which fingerprints the key was made for, to recognise a real invalidation.
        recordState(biometryState(), stateKey: stateKey, defaults: defaults)
        // Look the new key up again through the context, so its Touch ID prompt shows our reason.
        var fresh: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &fresh) == errSecSuccess, let fresh {
            return fresh as! SecKey // the query asks for a key reference
        }
        return key
    }
}
