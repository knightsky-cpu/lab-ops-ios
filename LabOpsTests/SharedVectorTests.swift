import CryptoKit
import Foundation
import Testing
@testable import LabOps

/// PBc: the vectors the Go gateway writes (terminal/gateway/internal/agentproto/testdata/
/// pbc-vectors.json in the dashboard repository), copied here unchanged. The app must build
/// the same message bytes, hashes and codes, and the gateway's signatures must verify over them.
struct SharedVectorTests {
    struct Vectors: Decodable {
        struct Signer: Decodable {
            struct Key: Decodable { let kind: String; let publicKey: String }
            let key: Key
            let canonicalKey: String
            let code: String
        }
        struct Case: Decodable {
            let purpose: String
            let statement: String
            let statementHash: String
            let message: String
            let messageHashHex: String
            let signature: String
            let canonicalKey: String?
            let label: String?
            let code: String?
        }
        struct Labels: Decodable { let valid: [String]; let invalid: [String] }
        let origin: String
        let signer: Signer
        let unlock: Case
        let approve: [Case]
        let labels: Labels
    }

    static func load() throws -> Vectors {
        let url = try #require(Bundle(for: SoftwareSigner.self).url(forResource: "pbc-vectors", withExtension: "json"))
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    /// A clock that makes the vector's pass current: one hour before it expires.
    static func now(for pass: String) throws -> Date {
        let expires = try #require(Int64(pass.split(separator: "\n", omittingEmptySubsequences: false)[3]))
        return Date(timeIntervalSince1970: TimeInterval(expires - 3_600_000) / 1000)
    }

    func check(_ vector: Vectors.Case, _ vectors: Vectors, now: Date) throws -> PurposeRequest {
        let body: [String: Any] = ["action": "sign", "purpose": vector.purpose, "statement": vector.statement]
        let request = try PurposeRequest.parse(body, origin: vectors.origin, now: now)
        #expect(request.purpose.rawValue == vector.purpose)
        #expect(Base64URL.encode(Data(SHA256.hash(data: Data(vector.statement.utf8)))) == vector.statementHash)
        let message = request.message(origin: vectors.origin)
        #expect(String(decoding: message, as: UTF8.self) == vector.message)
        #expect(SHA256.hash(data: message).map { String(format: "%02x", $0) }.joined() == vector.messageHashHex)
        // The gateway's signer key signed exactly these bytes.
        let signer = try P256.Signing.PublicKey(x963Representation: try #require(Base64URL.decode(vectors.signer.key.publicKey)))
        let signature = try P256.Signing.ECDSASignature(derRepresentation: try #require(Base64URL.decode(vector.signature)))
        #expect(signer.isValidSignature(signature, for: message))
        return request
    }

    @Test func unlockMatchesTheGateway() throws {
        let vectors = try Self.load()
        let request = try check(vectors.unlock, vectors, now: try Self.now(for: vectors.unlock.statement))
        #expect(request.reason == "Unlock the lab terminal for 1 hour")
        #expect(request.matchingCode == nil)
    }

    @Test func approvalsMatchTheGateway() throws {
        let vectors = try Self.load()
        #expect(vectors.approve.count >= 2)
        for vector in vectors.approve {
            let request = try check(vector, vectors, now: Date())
            #expect(request.ownerKey == vector.canonicalKey)
            #expect(request.label == vector.label)
            #expect(request.matchingCode == vector.code)
            #expect(request.reason == "Approve device \(vector.label ?? "")")
        }
    }

    @Test func theSignersOwnCodeMatchesTheGateway() throws {
        let vectors = try Self.load()
        #expect(vectors.signer.key.kind == "devicekey")
        let publicKey = try #require(Base64URL.decode(vectors.signer.key.publicKey))
        #expect(MatchingCode.canonicalDeviceKey(publicKey: publicKey) == vectors.signer.canonicalKey)
        #expect(MatchingCode.ownCode(publicKey: publicKey) == vectors.signer.code)
    }

    @Test func labelsMatchTheHubsRules() throws {
        let vectors = try Self.load()
        let key = try #require(vectors.approve.first?.canonicalKey)
        for label in vectors.labels.valid {
            let body: [String: Any] = ["action": "sign", "purpose": "approve",
                                       "statement": "lab-term-endorse-v2\n\(vectors.origin)\n\(key)\n\(label)"]
            #expect((try? PurposeRequest.parse(body, origin: vectors.origin, now: Date()))?.label == label)
        }
        for label in vectors.labels.invalid {
            let body: [String: Any] = ["action": "sign", "purpose": "approve",
                                       "statement": "lab-term-endorse-v2\n\(vectors.origin)\n\(key)\n\(label)"]
            #expect(throws: DeviceKeyRequest.Refusal.statement) { try PurposeRequest.parse(body, origin: vectors.origin, now: Date()) }
        }
    }
}
