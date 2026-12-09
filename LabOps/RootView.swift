import SwiftUI
import WebKit

/// Five native tabs (PLAN.md section 11). On the folded Duo, and unfolded in landscape,
/// iOS places this TabView in the right-side system bar by itself; unfolded in portrait
/// it is the standard bottom tab bar. Web tabs have no navigation bar, so the page gets
/// the full height.
struct RootView: View {
    @State private var app = AppModel()
    @EnvironmentObject private var sceneDelegate: SceneDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $app.selectedTab) {
            Tab("Machines", systemImage: "server.rack", value: AppTab.machines) {
                WebPaneView(pane: app.pane(.machines), app: app)
            }
            Tab("Pipeline", systemImage: "arrow.triangle.branch", value: AppTab.pipeline) {
                WebPaneView(pane: app.pane(.pipeline), app: app)
            }
            Tab("Graph", systemImage: "point.3.connected.trianglepath.dotted", value: AppTab.graph) {
                WebPaneView(pane: app.pane(.graph), app: app)
            }
            Tab("Terminal", systemImage: "terminal", value: AppTab.terminal) {
                WebPaneView(pane: app.pane(.terminal), app: app)
            }
            Tab("More", systemImage: "ellipsis.circle", value: AppTab.more) {
                MoreView(app: app)
            }
        }
        .background { keyboardShortcuts }
        .sheet(isPresented: $app.showingSettings) {
            SettingsView(app: app)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            app.start()
            if sceneDelegate.settingsRequests > 0 { app.showingSettings = true }
        }
        .onChange(of: sceneDelegate.settingsRequests) {
            app.showingSettings = true
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: app.sceneDidEnterBackground()
            case .active: app.sceneDidBecomeActive()
            default: break
            }
        }
    }

    /// ⌘R reloads the visible screen and ⌘, opens Settings on a hardware keyboard;
    /// terminals use neither.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("Reload") { app.reloadVisible() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Settings") { app.showingSettings = true }
                .keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One web screen: its web view plus the native status screens over it.
struct WebPaneView: View {
    let pane: WebPane
    let app: AppModel

    var body: some View {
        ZStack {
            Color.labOpsBackground.ignoresSafeArea()
            // Inside-safe-area mode still ignores the keyboard region: WebKit handles the
            // keyboard itself, so the web view must not shrink a second time.
            DashboardWebView(webView: pane.webView)
                .ignoresSafeArea(app.pageHandlesSafeAreas ? .all : .keyboard)
            StatusOverlay(pane: pane, app: app)
        }
        .onAppear { if app.config != nil { pane.didAppear() } }
        .onChange(of: app.config) { _, config in
            if config != nil && !pane.hasStarted { pane.didAppear() }
        }
    }
}

/// Hosts a pane's web view. SwiftUI resizes it on fold, unfold and rotation; WebKit
/// re-lays out the page and updates its viewport and `env()` values itself.
struct DashboardWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}

/// More: Accounts & usage (web), and Settings (native). Network is in the Machines tab.
struct MoreView: View {
    @Bindable var app: AppModel

    var body: some View {
        NavigationStack(path: $app.morePath) {
            List {
                Section {
                    ForEach(DashboardRoute.moreRoutes, id: \.self) { route in
                        NavigationLink(value: route) {
                            Label(route.title, systemImage: Self.symbol(for: route))
                        }
                    }
                }
                Section {
                    Button {
                        app.showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("More")
            .navigationDestination(for: DashboardRoute.self) { route in
                WebPaneView(pane: app.pane(route), app: app)
                    .navigationTitle(route.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    private static func symbol(for route: DashboardRoute) -> String {
        route == .accounts ? "person.2" : "globe"
    }
}
