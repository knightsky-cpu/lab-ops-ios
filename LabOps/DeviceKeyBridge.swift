import Foundation
import WebKit

/// The one web-view bridge (PLAN.md section 3 exception, section 5 D10): the terminal
/// page asks "sign this challenge", the owner touches Touch ID, and the page gets back
/// only the public key and the signature. It answers the main frame of the terminal's
/// own origin only; every other caller and every other request is refused.
@MainActor
final class DeviceKeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "labDeviceKey"

    private let signer: any DeviceKeySigner
    private let expectedOrigin: @MainActor () -> String?

    init(signer: any DeviceKeySigner, expectedOrigin: @escaping @MainActor () -> String?) {
        self.signer = signer
        self.expectedOrigin = expectedOrigin
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let origin = message.frameInfo.securityOrigin
        let caller = TerminalAddress.webOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
        return await respond(to: message.body, from: caller, isMainFrame: message.frameInfo.isMainFrame)
    }

    /// The whole decision, apart from WebKit, so it can be tested.
    func respond(to body: Any, from caller: String, isMainFrame: Bool) async -> (Any?, String?) {
        guard isMainFrame, let expected = expectedOrigin(), caller == expected else {
            return (nil, "refused")
        }
        let request: DeviceKeyRequest
        do {
            request = try DeviceKeyRequest.parse(body)
        } catch {
            return (nil, "refused")
        }
        do {
            let publicKey = try await signer.publicKey()
            let signature = try await signer.sign(request.message(origin: expected))
            return (["publicKey": Base64URL.encode(publicKey), "signature": Base64URL.encode(signature)], nil)
        } catch let error as DeviceKeyError {
            // The page sees only one word: cancelled, reset, unavailable or failed.
            return (nil, error.reason)
        } catch {
            return (nil, DeviceKeyError.failed.reason)
        }
    }
}
