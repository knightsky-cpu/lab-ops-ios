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
    enum Refusal: Error, Equatable { case malformed, ceremony, challenge }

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

    static func decode(_ text: String) -> Data? {
        guard text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

/// Holds the terminal key and signs with it.
protocol DeviceKeySigner: Sendable {
    /// The public key as 65 uncompressed P-256 bytes, creating the key on first use.
    func publicKey() async throws -> Data
    /// An ECDSA P-256 SHA-256 signature (ASN.1 DER) over the message, after Touch ID.
    func sign(_ message: Data) async throws -> Data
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

/// How a failed signature is handled: Local Authentication errors (cancel, failed
/// match, lockout) change nothing; any other failure means the key itself is unusable.
enum SigningFailure: Equatable {
    case authentication, unusableKey

    static func classify(domain: String) -> SigningFailure {
        domain == LAErrorDomain ? .authentication : .unusableKey
    }
}

/// A non-exportable Secure Enclave key that needs Touch ID (or Face ID) for every
/// signature. Changing the enrolled fingerprints invalidates it: the signer then
/// deletes it and reports `reset`, and the page asks the owner to pair again.
struct SecureEnclaveSigner: DeviceKeySigner {
    let tag: Data

    static let app = SecureEnclaveSigner(tag: Data(((Bundle.main.bundleIdentifier ?? "labops") + ".terminal.devicekey").utf8))

    /// Lookup and creation run one at a time, so two first requests cannot make two keys.
    private static let lock = NSLock()

    func publicKey() async throws -> Data {
        let tag = tag
        return try await Task.detached {
            let key = try Self.lock.withLock { try Self.loadOrCreate(tag: tag) }
            guard let pub = SecKeyCopyPublicKey(key),
                  let data = SecKeyCopyExternalRepresentation(pub, nil) as Data?, data.count == 65 else {
                throw DeviceKeyError.failed
            }
            return data
        }.value
    }

    func sign(_ message: Data) async throws -> Data {
        let tag = tag
        return try await Task.detached {
            let context = LAContext()
            context.localizedReason = "Unlock the lab terminal"
            let key = try Self.lock.withLock { try Self.loadOrCreate(tag: tag, context: context) }
            var error: Unmanaged<CFError>?
            if let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data? {
                return signature
            }
            let domain = error.map { CFErrorGetDomain($0.takeRetainedValue()) as String } ?? ""
            if SigningFailure.classify(domain: domain) == .authentication { throw DeviceKeyError.cancelled }
            Self.lock.withLock { Self.delete(tag: tag) }
            throw DeviceKeyError.reset
        }.value
    }

    private static func baseQuery(tag: Data) -> [String: Any] {
        [kSecClass as String: kSecClassKey,
         kSecAttrApplicationTag as String: tag,
         kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
         kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave]
    }

    private static func delete(tag: Data) {
        SecItemDelete(baseQuery(tag: tag) as CFDictionary)
    }

    private static func loadOrCreate(tag: Data, context: LAContext? = nil) throws -> SecKey {
        var query = baseQuery(tag: tag)
        query[kSecReturnRef as String] = true
        if let context { query[kSecUseAuthenticationContext as String] = context }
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
        return key
    }
}
