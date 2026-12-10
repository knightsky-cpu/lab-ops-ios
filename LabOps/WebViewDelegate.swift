import UIKit
import WebKit

/// Navigation and UI delegate for one pane's web view. No injected scripts. The only
/// script message handler is the Terminal tab's Touch ID bridge (DeviceKeyBridge, D10).
@MainActor
final class WebViewDelegate: NSObject, WKNavigationDelegate, WKUIDelegate, UIGestureRecognizerDelegate {
    weak var pane: WebPane?
    private var app: AppModel? { pane?.app }

    // MARK: Navigation policy

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let pane, let app, let url = navigationAction.request.url else { return .cancel }
        if url.isFileURL {
            // Only the bundled probe page (Debug) is ever loaded from a file.
            return url.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path) ? .allow : .cancel
        }
        guard let server = app.config else { return .cancel }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        // A link to the dashboard's Network or Accounts page, from any pane, opens the
        // Machines tab on that view (owner decisions, 2026-12-08 and 2026-12-09).
        if isMainFrame, app.openMachinesViewLink(url) { return .cancel }
        if pane.route == .terminal {
            // The terminal tab stays on the terminal's origin; anything else opens outside.
            guard let terminal = app.terminalURL.flatMap(TerminalAddress.webOrigin(of:)) else { return .cancel }
            if !isMainFrame || TerminalAddress.webOrigin(of: url) == terminal { return .allow }
            app.openExternally(url, from: webView)
            return .cancel
        }
        // The Machines page's btop link opens in the Terminal tab. (Not checked in the
        // terminal pane itself: its own load of that link must go ahead.)
        if isMainFrame, app.openTerminalLink(url) { return .cancel }
        switch NavigationPolicy.decide(url: url, isMainFrame: isMainFrame, server: server) {
        case .allow:
            // A link to another tab's view switches to that tab instead of loading here.
            if isMainFrame, let route = NavigationPolicy.route(for: url, server: server), route != pane.route {
                app.open(route, url: url)
                return .cancel
            }
            return .allow
        case .openExternally:
            app.openExternally(url, from: webView)
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame,
           let http = navigationResponse.response as? HTTPURLResponse,
           LoadFailure.isRejection(status: http.statusCode) {
            pane?.serverRejected(status: http.statusCode)
            return .cancel
        }
        return .allow
    }

    // MARK: Navigation progress

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pane?.navigationStarted()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pane?.navigationFinished()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        pane?.navigationFailed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        pane?.navigationFailed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pane?.contentProcessTerminated()
    }

    // MARK: New windows and JavaScript panels

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let app, let url = navigationAction.request.url else { return nil }
        guard let server = app.config, url.scheme == "http" || url.scheme == "https" else {
            app.openExternally(url, from: webView)
            return nil
        }
        // The Machines page's btop link (target=_blank) opens in the Terminal tab.
        if app.openTerminalLink(url) { return nil }
        // window.open to the Network or Accounts page opens the Machines tab on that view.
        // (A target=_blank link is already caught by the navigation policy above.)
        if app.openMachinesViewLink(url) { return nil }
        if pane?.route == .terminal {
            // A new window to the terminal itself loads in the terminal tab.
            if let terminal = app.terminalURL.flatMap(TerminalAddress.webOrigin(of:)), TerminalAddress.webOrigin(of: url) == terminal {
                webView.load(navigationAction.request)
            } else {
                app.openExternally(url, from: webView)
            }
            return nil
        }
        switch NavigationPolicy.decideNewWindow(url: url, server: server) {
        case .loadInPlace:
            if let route = NavigationPolicy.route(for: url, server: server), route != pane?.route {
                app.open(route, url: url)
            } else {
                webView.load(navigationAction.request)
            }
        case .openExternally:
            app.openExternally(url, from: webView)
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
        if gesture.state == .began { app?.showingSettings = true }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
