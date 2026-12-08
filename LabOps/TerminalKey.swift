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
    /// After Touch ID: the key's public half as 65 uncompressed P-256 bytes and an
    /// ECDSA P-256 SHA-256 signature (ASN.1 DER) over the message, both from the
    /// same key, which is created on first use.
    func sign(_ message: Data) async throws -> (publicKey: Data, signature: Data)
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
}

/// A non-exportable Secure Enclave key that needs Touch ID (or Face ID) for every
/// signature. Changing the enrolled fingerprints invalidates it: the signer then
/// deletes it and reports `reset`, and the page asks the owner to pair again.
struct SecureEnclaveSigner: DeviceKeySigner {
    let tag: Data
    /// Where the fingerprint-set state at key creation is kept (not a secret).
    let stateKey: String

    static let app: SecureEnclaveSigner = {
        let base = (Bundle.main.bundleIdentifier ?? "labops") + ".terminal.devicekey"
        return SecureEnclaveSigner(tag: Data(base.utf8), stateKey: base + ".biometry")
    }()

    /// Lookup, creation and deletion run one at a time, so two first requests cannot make two keys.
    private static let lock = NSLock()

    func sign(_ message: Data) async throws -> (publicKey: Data, signature: Data) {
        let tag = tag, stateKey = stateKey
        return try await Task.detached {
            let context = LAContext()
            context.localizedReason = "Unlock the lab terminal"
            let key = try Self.lock.withLock { try Self.loadOrCreate(tag: tag, stateKey: stateKey, context: context) }
            guard let pub = SecKeyCopyPublicKey(key),
                  let publicKey = SecKeyCopyExternalRepresentation(pub, nil) as Data?, publicKey.count == 65 else {
                throw DeviceKeyError.failed
            }
            var error: Unmanaged<CFError>?
            if let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, &error) as Data? {
                // A success proves the current fingerprints match the key: record them if
                // nothing is recorded (a reinstall keeps the key but drops the record).
                if UserDefaults.standard.data(forKey: stateKey) == nil, let state = Self.biometryState() {
                    UserDefaults.standard.set(state, forKey: stateKey)
                }
                return (publicKey, signature)
            }
            error?.release()
            let saved = UserDefaults.standard.data(forKey: stateKey)
            if KeyInvalidation.confirmed(savedState: saved, currentState: Self.biometryState()) {
                Self.lock.withLock { Self.delete(tag: tag, stateKey: stateKey) }
                throw DeviceKeyError.reset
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
    private static func delete(tag: Data, stateKey: String) -> Bool {
        let status = SecItemDelete(baseQuery(tag: tag) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        UserDefaults.standard.removeObject(forKey: stateKey)
        return true
    }

    /// Settings' escape hatch: forget the terminal key, so the phone pairs again with a new one.
    func reset() async -> Bool {
        let tag = tag, stateKey = stateKey
        return await Task.detached { Self.lock.withLock { Self.delete(tag: tag, stateKey: stateKey) } }.value
    }

    private static func loadOrCreate(tag: Data, stateKey: String, context: LAContext) throws -> SecKey {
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
        if let state = biometryState() { UserDefaults.standard.set(state, forKey: stateKey) }
        // Look the new key up again through the context, so its Touch ID prompt shows our reason.
        var fresh: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &fresh) == errSecSuccess, let fresh {
            return fresh as! SecKey // the query asks for a key reference
        }
        return key
    }
}
