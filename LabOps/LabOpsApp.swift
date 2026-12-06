import SwiftUI
import UIKit

@main
struct LabOpsApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// Supplies the scene configuration only, so the scene delegate below receives
/// Home-screen quick actions. All lifecycle handling is scene-based.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

/// Receives the "Settings" Home-screen quick action (PLAN.md D5). SwiftUI places this
/// object in the scene's environment because it is an `ObservableObject`.
final class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    static let settingsAction = "labops.settings"

    @Published private(set) var settingsRequests = 0

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if connectionOptions.shortcutItem?.type == Self.settingsAction {
            settingsRequests += 1
        }
    }

    func windowScene(_ windowScene: UIWindowScene,
                     performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        guard shortcutItem.type == Self.settingsAction else { return false }
        settingsRequests += 1
        return true
    }
}

extension UIColor {
    /// The dashboard's own background, used behind and around the web view.
    static var labOpsBackground: UIColor { UIColor(red: 11 / 255, green: 11 / 255, blue: 14 / 255, alpha: 1) }
}

extension Color {
    static var labOpsBackground: Color { Color(uiColor: .labOpsBackground) }
}
