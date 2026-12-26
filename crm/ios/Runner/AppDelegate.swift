import Flutter
import UIKit
import UserNotifications
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    NotificationReply.registerCategories()
    StaffCalls.shared.start()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FoorsaCrmPush") {
      PushBridge.shared.attach(registrar.messenger())
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushBridge.shared.registered(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    PushBridge.shared.failed()
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }

  // While the app is on screen the CRM shows its own alerts (the chat's ping,
  // the office phone's ring), so the system banner would say it twice.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([])
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    // Reply typed in the notification itself: sent without opening the app.
    if response.actionIdentifier == NotificationReply.replyAction,
       let text = (response as? UNTextInputNotificationResponse)?.userText {
      NotificationReply.send(text, from: response.notification, done: completionHandler)
      return
    }
    PushBridge.shared.tapped(response.notification.request.content.userInfo)
    completionHandler()
  }
}

/// Replying from a chat notification, like WhatsApp. The CRM sends each chat
/// notification with the category CHAT_MESSAGE and a reply key that lets this
/// person answer that one conversation (notificationReply.service.ts in
/// foorsa-reward); the text goes to /api/chat/notification-reply with it.
enum NotificationReply {
  static let category = "CHAT_MESSAGE"
  static let replyAction = "REPLY"
  static let endpoint = URL(string: "https://home.foorsa.ma/api/chat/notification-reply")!

  static func registerCategories() {
    let reply = UNTextInputNotificationAction(
      identifier: replyAction,
      title: "Reply",
      options: [],
      textInputButtonTitle: "Send",
      textInputPlaceholder: "Message"
    )
    let chat = UNNotificationCategory(identifier: category, actions: [reply], intentIdentifiers: [], options: [])
    UNUserNotificationCenter.current().setNotificationCategories([chat])
  }

  static func send(_ text: String, from notification: UNNotification, done: @escaping () -> Void) {
    let info = notification.request.content.userInfo
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let key = info["replyKey"] as? String, !trimmed.isEmpty else {
      done()
      return
    }
    var task = UIBackgroundTaskIdentifier.invalid
    task = UIApplication.shared.beginBackgroundTask {
      UIApplication.shared.endBackgroundTask(task)
    }
    var request = URLRequest(url: endpoint, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["key": key, "text": trimmed])
    URLSession.shared.dataTask(with: request) { _, response, error in
      let ok = error == nil && ((response as? HTTPURLResponse)?.statusCode ?? 0) == 200
      if !ok { notSent(notification, text: trimmed) }
      DispatchQueue.main.async {
        done()
        UIApplication.shared.endBackgroundTask(task)
      }
    }.resume()
  }

  /// Says so when a reply could not leave, with the message, and opens the conversation on a tap.
  private static func notSent(_ original: UNNotification, text: String) {
    let content = UNMutableNotificationContent()
    let who = original.request.content.title
    content.title = who.isEmpty ? "Reply not sent" : "Reply to \(who) not sent"
    content.body = "Open Foorsa to send it: \(text)"
    content.userInfo = original.request.content.userInfo
    content.threadIdentifier = original.request.content.threadIdentifier
    content.sound = .default
    let request = UNNotificationRequest(identifier: "reply-failed-\(UUID().uuidString)", content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request)
  }
}

/// Notifications for the Foorsa CRM app (lib/src/push.dart on the Dart side).
///
/// The token is Apple's own device token, sent to the CRM as `apns:<hex>`;
/// the CRM sends to it straight through Apple (apnsPush.service.ts), with the
/// app's bundle id as the topic. A tapped notification's `route` (a CRM path)
/// is handed to the page.
final class PushBridge: NSObject {
  static let shared = PushBridge()

  private var channel: FlutterMethodChannel?
  private var token: String?
  private var waiting: [FlutterResult] = []
  private var pendingRoute: String?
  private var dartReady = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "foorsa_crm/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
    self.channel = channel
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "ready":
      dartReady = true
      result(pendingRoute)
      pendingRoute = nil
    case "getToken":
      requestToken(result)
    case "getCallToken":
      StaffCalls.shared.requestToken { result($0) }
    case "callState":
      result(StaffCalls.shared.state)
    case "attendanceWidget":
      // The day the CRM hands the home screen widget; nil when signed out.
      let day = (call.arguments as? String).flatMap { try? JSONDecoder().decode(AttendanceDay.self, from: Data($0.utf8)) }
      result(AttendanceDay.store(day))
      WidgetCenter.shared.reloadTimelines(ofKind: AttendanceDay.widgetKind)
    case "leaveApp":
      result(leaveApp())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Back to the phone's home screen, as a swipe up does. Apple has no public
  /// way to ask for this: it is for the team's TestFlight app only, and must go
  /// before the app is ever sent to the App Store.
  private func leaveApp() -> Bool {
    let app = UIApplication.shared
    guard app.applicationState == .active else { return false }
    // The page still hands the widget its day.
    var task = UIBackgroundTaskIdentifier.invalid
    let end = {
      guard task != .invalid else { return }
      app.endBackgroundTask(task)
      task = .invalid
    }
    task = app.beginBackgroundTask(expirationHandler: end)
    DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: end)
    return app.sendAction(#selector(URLSessionTask.suspend), to: app, from: nil, for: nil)
  }

  private func requestToken(_ result: @escaping FlutterResult) {
    if let token = token {
      result(token)
      return
    }
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
      DispatchQueue.main.async {
        guard granted else {
          result(nil)
          return
        }
        if let token = self.token {
          result(token)
          return
        }
        self.waiting.append(result)
        UIApplication.shared.registerForRemoteNotifications()
        // Apple usually answers within a second; never leave the page waiting.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { self.flush(nil) }
      }
    }
  }

  func registered(_ deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    token = "apns:" + hex
    flush(token)
  }

  func failed() {
    flush(nil)
  }

  private func flush(_ value: String?) {
    let pending = waiting
    waiting = []
    pending.forEach { $0(value) }
  }

  func tapped(_ userInfo: [AnyHashable: Any]) {
    guard let route = userInfo["route"] as? String, route.hasPrefix("/") else { return }
    if dartReady, let channel = channel {
      channel.invokeMethod("open", arguments: route)
    } else {
      pendingRoute = route
    }
  }
}
