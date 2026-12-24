import UIKit
import UserNotifications

/// OneSixty for iPhone and iPad: the pages of the web app, and around them what a page cannot do by itself (README.md).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UNUserNotificationCenter.current().delegate = Reminders.shared
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .ground
        window.tintColor = .ink
        window.rootViewController = WebController()
        window.makeKeyAndVisible()
        self.window = window
    }

    /// Whoever is here needs no reminder on the lock screen any more.
    func sceneDidBecomeActive(_ scene: UIScene) { Reminders.shared.tidy() }
}

/// Where the pages live. The same addresses stand in Info.plist under WKAppBoundDomains: without that, iOS gives the pages no offline copy inside an app.
enum Site {
    /// The second one is for the day the address changes: the old one leads there, and the learner's progress comes along (`Vault`).
    static let hosts: Set<String> = ["onesixty-prep.vercel.app", "onesixty.foorsa.ma"]

    static var start: URL {
        var start = "https://onesixty-prep.vercel.app/app"
        #if DEBUG
        start = ProcessInfo.processInfo.environment["ONESIXTY_START"] ?? start
        #endif
        return URL(string: start)!
    }

    static func isOurs(_ host: String?) -> Bool { host.map(hosts.contains) ?? false }
}

extension UIColor {
    static let ground = UIColor(named: "Ground") ?? .systemBackground
    static let ink = UIColor(named: "Ink") ?? .label

    /// "rgb(10, 22, 51)", as a page says it.
    convenience init?(css: String) {
        let parts = css.split { !($0.isNumber || $0 == ".") }.compactMap { Double($0) }
        guard css.hasPrefix("rgb"), parts.count >= 3, parts.count < 4 || parts[3] > 0 else { return nil }
        self.init(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /// Does dark text stand better on it than light text?
    var isLight: Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        getRed(&red, green: &green, blue: &blue, alpha: nil)
        return red * 0.299 + green * 0.587 + blue * 0.114 > 0.5
    }
}
