import SwiftUI
import UIKit

/// PBc: the native question before an Approve signature. It names the device and shows
/// the matching code of the key it would endorse; the new device shows its own code, and
/// the owner approves only if the two match. Web content cannot draw over it or answer it.
struct ApproveSheet: View {
    let label: String
    let code: String
    let answer: @MainActor (Bool) -> Void

    static func title(label: String) -> String { "Approve device \u{201C}\(label)\u{201D}?" }

    var body: some View {
        VStack(spacing: 20) {
            Text(Self.title(label: label))
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            VStack(spacing: 6) {
                Text("Matching code")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(code)
                    .font(.system(size: 44, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .accessibilityLabel(code.map(String.init).joined(separator: " "))
            }
            Text("Approve only if the new device shows this same code.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 10) {
                Button { answer(true) } label: {
                    Text("Approve").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .cancel) { answer(false) } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: 480)
    }
}

/// Shows `ApproveSheet` modally over the app's topmost screen and waits for Approve or
/// Cancel. The sheet cannot be swiped away, so it ends only with one of the two buttons.
@MainActor
final class ApproveSheetPresenter: ApprovalPrompt {
    func confirm(label: String, code: String, in window: UIWindow?) async -> Bool {
        guard let root = (window ?? Self.activeWindow())?.rootViewController else { return false }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let presenter = top
        return await withCheckedContinuation { continuation in
            let pending = Pending(continuation)
            let host = UIHostingController(rootView: ApproveSheet(label: label, code: code) { approved in
                pending.finish(approved)
            })
            pending.host = host
            host.isModalInPresentation = true
            host.sheetPresentationController?.detents = [.medium(), .large()]
            presenter.present(host, animated: true)
            // A presentation UIKit refused (another one is under way) never shows: cancel.
            if host.presentingViewController == nil { pending.finish(false) }
        }
    }

    private static func activeWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    /// The one answer: resumes the caller once and dismisses the sheet.
    @MainActor
    private final class Pending {
        private var continuation: CheckedContinuation<Bool, Never>?
        weak var host: UIViewController?

        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }

        func finish(_ approved: Bool) {
            guard let continuation else { return }
            self.continuation = nil
            if host?.presentingViewController != nil { host?.dismiss(animated: true) }
            continuation.resume(returning: approved)
        }
    }
}
