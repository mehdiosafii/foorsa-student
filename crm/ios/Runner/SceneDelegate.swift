import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    openWidgetPage(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    openWidgetPage(URLContexts)
  }

  /// A tap on the home screen widget (AttendanceWidget.swift): the CRM page it
  /// asks for opens as a tapped notification's does.
  private func openWidgetPage(_ contexts: Set<UIOpenURLContext>) {
    for context in contexts {
      guard let parts = URLComponents(url: context.url, resolvingAgainstBaseURL: false),
            parts.scheme == "foorsacrm", parts.host == "open",
            let route = parts.queryItems?.first(where: { $0.name == "route" })?.value else { continue }
      PushBridge.shared.tapped(["route": route])
    }
  }
}
