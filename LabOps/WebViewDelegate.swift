import UIKit
import WebKit

/// Navigation and UI delegate for the dashboard web view. No script message handlers
/// and no injected scripts: the page cannot call native code.
@MainActor
final class WebViewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    weak var model: DashboardModel?

    // MARK: Navigation policy

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let model, let url = navigationAction.request.url else { return .cancel }
        if url.isFileURL {
            // Only the bundled probe page (Debug) is ever loaded from a file.
            return url.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path) ? .allow : .cancel
        }
        guard let server = model.config else { return .cancel }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        switch NavigationPolicy.decide(url: url, isMainFrame: isMainFrame, server: server) {
        case .allow:
            return .allow
        case .openExternally:
            model.openExternally(url, from: webView)
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse,
           LoadFailure.isRejection(status: http.statusCode) {
            model?.serverRejected(status: http.statusCode)
            return .cancel
        }
        return .allow
    }

    // MARK: Navigation progress

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        model?.navigationStarted()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        model?.navigationFinished()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        model?.navigationFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        model?.navigationFailed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        model?.contentProcessTerminated()
    }

    // MARK: New windows and JavaScript panels

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let model, let url = navigationAction.request.url else { return nil }
        guard let server = model.config, url.scheme == "http" || url.scheme == "https" else {
            model.openExternally(url, from: webView)
            return nil
        }
        switch NavigationPolicy.decideNewWindow(url: url, server: server) {
        case .loadInPlace: webView.load(navigationAction.request)
        case .openExternally: model.openExternally(url, from: webView)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        let _: Bool = await present(message: message, in: webView, cancellable: false, fallback: true) { _ in true }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await present(message: message, in: webView, cancellable: true, fallback: false) { _ in true }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await present(message: prompt, in: webView, cancellable: true, fallback: nil, defaultText: defaultText) { alert in
            alert.textFields?.first?.text ?? ""
        }
    }

    private func present<T: Sendable>(message: String, in view: UIView, cancellable: Bool, fallback: T,
                            defaultText: String? = nil, ok: @escaping @MainActor (UIAlertController) -> T) async -> T {
        guard var presenter = view.window?.rootViewController else { return fallback }
        while let next = presenter.presentedViewController { presenter = next }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            if let defaultText {
                alert.addTextField { $0.text = defaultText }
            }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in
                continuation.resume(returning: alert.map(ok) ?? fallback)
            })
            if cancellable {
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                    continuation.resume(returning: fallback)
                })
            }
            presenter.present(alert, animated: true)
        }
    }

    // MARK: Two-finger long press opens Settings (PLAN.md D5)

    @objc func openSettingsGesture(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { model?.showingSettings = true }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
