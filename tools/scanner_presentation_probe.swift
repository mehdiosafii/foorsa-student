// Whether the student's page stays on screen under the scanner (docs/web-view-recovery.md,
// "The scanner took the page with it"). Run on a simulator by scanner-native-checks.yml: a web view
// is put in a window, the real scanner is presented over it as DocumentScanner does, and the web
// view must still be in the window, with its page still visible to itself. The same is asked of a
// plain `.fullScreen` screen, which must take it out: if that ever stops being so, this check
// proves nothing any more and says so.
import UIKit
import WebKit

final class ProbeApp: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    configuration.delegateClass = Probe.self
    return configuration
  }
}

final class Probe: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var web: WKWebView!

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene else { return end("PROBE FAIL: no window scene") }
    let host = UIViewController()
    let window = UIWindow(windowScene: scene)
    window.rootViewController = host
    window.makeKeyAndVisible()
    self.window = window
    web = WKWebView(frame: host.view.bounds)
    host.view.addSubview(web)
    web.loadHTMLString("<p>page</p>", baseURL: nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.run(host) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { self.end("PROBE FAIL: timed out") }
  }

  private func run(_ host: UIViewController) {
    let replacing = UIViewController()
    replacing.modalPresentationStyle = .fullScreen
    host.present(replacing, animated: false) {
      self.look { fullScreen in
        replacing.dismiss(animated: false) {
          let scanner = FoorsaScannerViewController(
            profile: FoorsaScannerProfile(arguments: ["profile": ["documentKey": "passport"]])) { _ in }
          host.present(scanner, animated: true) {
            self.look { over in
              print("fullScreen: \(fullScreen)  scanner: \(over)  covers: \(scanner.view.frame == host.view.frame)")
              let ok = fullScreen == "gone hidden" && over == "in window visible" && scanner.view.frame == host.view.frame
              scanner.dismiss(animated: false) {
                self.look { after in
                  self.end(ok && after == "in window visible" ? "PROBE OK" : "PROBE FAIL: after \(after)")
                }
              }
            }
          }
        }
      }
    }
  }

  private func look(_ done: @escaping (String) -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      let place = self.web.window == nil ? "gone" : "in window"
      self.web.evaluateJavaScript("document.visibilityState") { value, _ in done("\(place) \(value as? String ?? "?")") }
    }
  }

  private func end(_ line: String) {
    print(line)
    fflush(stdout)
    exit(line == "PROBE OK" ? 0 : 1)
  }
}

setvbuf(stdout, nil, _IOLBF, 0)
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(ProbeApp.self))
