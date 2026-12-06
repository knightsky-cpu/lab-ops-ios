import SwiftUI
import WebKit

struct RootView: View {
    @State private var model = DashboardModel()
    @EnvironmentObject private var sceneDelegate: SceneDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.labOpsBackground.ignoresSafeArea()
            // Inside-safe-area mode still ignores the keyboard region: WebKit handles the
            // keyboard itself, so the web view must not shrink a second time.
            DashboardWebView(model: model)
                .ignoresSafeArea(model.pageHandlesSafeAreas ? .all : .keyboard)
            StatusOverlay(model: model)
        }
        .background { keyboardShortcuts }
        .sheet(isPresented: $model.showingSettings) {
            SettingsView(model: model)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            model.start()
            if sceneDelegate.settingsRequests > 0 { model.showingSettings = true }
        }
        .onChange(of: sceneDelegate.settingsRequests) {
            model.showingSettings = true
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.sceneDidEnterBackground()
            case .active: model.sceneDidBecomeActive()
            default: break
            }
        }
    }

    /// ⌘R reloads and ⌘, opens Settings on a hardware keyboard; terminals use neither.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("Reload") { model.reload() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Settings") { model.showingSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Hosts the model's single web view. SwiftUI resizes it on fold, unfold and rotation;
/// WebKit re-lays out the page and updates its viewport and `env()` values itself.
struct DashboardWebView: UIViewRepresentable {
    let model: DashboardModel

    func makeUIView(context: Context) -> WKWebView {
        model.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
