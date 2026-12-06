import SwiftUI

/// Native screens shown over the web view: first setup, loading, offline, untrusted
/// certificate, rejected address or key, and other failures. Laid out by available
/// space only, inside the safe area.
struct StatusOverlay: View {
    let pane: WebPane
    let app: AppModel

    var body: some View {
        if app.config == nil {
            card(symbol: "server.rack",
                 title: "Set up Lab Ops",
                 message: "Enter your dashboard's address in Settings.",
                 retry: false)
        } else {
            phaseView
        }
    }

    @ViewBuilder private var phaseView: some View {
        switch pane.phase {
        case .ready, .idle:
            EmptyView()
        case .loading:
            if !pane.hasContent {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.labOpsBackground)
            }
        case .unreachable:
            card(symbol: "network.slash",
                 title: "Can't reach the lab server",
                 message: "Is Tailscale on? The dashboard is only reachable over your tailnet. Lab Ops retries when the network changes.",
                 retry: true)
        case .untrusted:
            card(symbol: "lock.slash",
                 title: "The server's certificate isn't trusted",
                 message: "Lab Ops won't connect without a valid certificate. Check that the address uses the server's .ts.net name and that HTTPS is set up on it.",
                 retry: true)
        case .rejected(let status):
            card(symbol: "hand.raised",
                 title: "The server rejected this address or key",
                 message: "Check the address and access key in Settings. (HTTP \(status))",
                 retry: true)
        case .failed:
            card(symbol: "exclamationmark.triangle",
                 title: "The dashboard didn't load",
                 message: "Something went wrong loading the page.",
                 retry: true)
        }
    }

    private func card(symbol: String, title: String, message: String, retry: Bool) -> some View {
        let content = VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .regular))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let host = app.config?.baseURL.host() {
                Text(host)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
            HStack(spacing: 12) {
                if retry {
                    Button("Retry") { pane.load() }
                        .buttonStyle(.borderedProminent)
                }
                Button("Settings") { app.showingSettings = true }
                    .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: 440)

        return ViewThatFits(in: .vertical) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView { content.frame(maxWidth: .infinity) }
        }
        .background(Color.labOpsBackground)
    }
}
