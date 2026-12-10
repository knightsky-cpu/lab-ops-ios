import Foundation
import UIKit
import WebKit

/// Asks the owner, natively, whether to approve a device (PBc). Answers true only for Approve.
@MainActor
protocol ApprovalPrompt: AnyObject {
    func confirm(label: String, code: String, in window: UIWindow?) async -> Bool
}

/// The one web-view bridge (PLAN.md section 3 exception, section 5 D10): the terminal
/// page asks "sign this", the owner touches Touch ID, and the page gets back only the
/// public key and the signature. It answers the main frame of the terminal's own origin
/// only; every other caller and every other request is refused.
///
/// Version 1 ({action, ceremony, challenge}) signs a raw challenge, for pairing, adding a
/// key, and sign-in or step-up without a pass. Version 2 ({action, purpose, statement},
/// PBc) signs only a statement the app has read itself: an unlock pass, or an approval
/// that the owner first confirms on a native sheet showing the matching code.
@MainActor
final class DeviceKeyBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "labDeviceKey"

    private let signer: any DeviceKeySigner
    private let prompt: any ApprovalPrompt
    private let now: @Sendable () -> Date
    private let expectedOrigin: @MainActor () -> String?
    /// An approval is in progress (sheet or Touch ID): another one is refused, so sheets never stack.
    private var approving = false

    init(signer: any DeviceKeySigner, prompt: any ApprovalPrompt = ApproveSheetPresenter(),
         now: @escaping @Sendable () -> Date = { Date() },
         expectedOrigin: @escaping @MainActor () -> String?) {
        self.signer = signer
        self.prompt = prompt
        self.now = now
        self.expectedOrigin = expectedOrigin
    }

    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let origin = message.frameInfo.securityOrigin
        let caller = TerminalAddress.webOrigin(scheme: origin.protocol, host: origin.host, port: origin.port)
        return await respond(to: message.body, from: caller, isMainFrame: message.frameInfo.isMainFrame,
                             window: message.webView?.window)
    }

    /// The whole decision, apart from WebKit, so it can be tested.
    func respond(to body: Any, from caller: String, isMainFrame: Bool, window: UIWindow? = nil) async -> (Any?, String?) {
        guard isMainFrame, let expected = expectedOrigin(), caller == expected else {
            return (nil, "refused")
        }
        if let request = try? DeviceKeyRequest.parse(body) {
            return await sign(request.message(origin: expected), reason: TouchIDReason.v1)
        }
        guard let request = try? PurposeRequest.parse(body, origin: expected, now: now()) else {
            return (nil, "refused")
        }
        switch request.purpose {
        case .unlock:
            return await sign(request.message(origin: expected), reason: request.reason)
        case .approve:
            guard !approving, let label = request.label, let code = request.matchingCode else { return (nil, "refused") }
            approving = true
            defer { approving = false }
            // Only Approve on the native sheet goes on to Touch ID; Cancel signs nothing.
            guard await prompt.confirm(label: label, code: code, in: window) else {
                return (nil, DeviceKeyError.cancelled.reason)
            }
            return await sign(request.message(origin: expected), reason: request.reason)
        }
    }

    private func sign(_ message: Data, reason: String) async -> (Any?, String?) {
        do {
            let (publicKey, signature) = try await signer.sign(message, reason: reason)
            return (["publicKey": Base64URL.encode(publicKey), "signature": Base64URL.encode(signature)], nil)
        } catch let error as DeviceKeyError {
            // The page sees only one word: cancelled, reset, unavailable or failed.
            return (nil, error.reason)
        } catch {
            return (nil, DeviceKeyError.failed.reason)
        }
    }
}
