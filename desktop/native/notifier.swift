// Foorsa Notifications: posts Foorsa's notifications to macOS Notification Center.
// macOS lets only apps signed by an Apple developer use the modern notification API; the older
// NSUserNotificationCenter still serves locally signed apps, so Foorsa's notifications go through this
// small helper app (inside Foorsa.app) and show as native notifications named "Foorsa".
// Foorsa talks to it over stdin/stdout, one JSON object per line:
//   in:  {"cmd":"show","id":"…","title":"…","body":"…","silent":false,"reply":false}   {"cmd":"remove","id":"…"}
//        {"cmd":"clear"}
//   out: {"event":"ready"}   {"event":"click","id":"…"}   {"event":"reply","id":"…","text":"…"}
// Opened by macOS on its own (a notification clicked while Foorsa was closed), it opens Foorsa.
import Cocoa

final class Notifier: NSObject, NSUserNotificationCenterDelegate, NSApplicationDelegate {
  let center = NSUserNotificationCenter.default
  let standalone: Bool
  init(standalone: Bool) { self.standalone = standalone }

  func emit(_ obj: [String: String]) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj), var line = String(data: data, encoding: .utf8) else { return }
    line += "\n"
    FileHandle.standardOutput.write(line.data(using: .utf8)!)
  }
  func openFoorsa() {
    // …/Foorsa.app/Contents/Frameworks/Foorsa Notifications.app → Foorsa.app
    let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
      DispatchQueue.main.async { NSApp.terminate(nil) }
    }
  }
  func applicationDidFinishLaunching(_ note: Notification) {
    center.delegate = self
    if let n = note.userInfo?[NSApplication.launchUserNotificationUserInfoKey] as? NSUserNotification { activated(n); return }
    if standalone { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.openFoorsa() }; return }
    readInput()
    emit(["event": "ready"])
  }
  func readInput() {
    let handle = FileHandle.standardInput
    var buffer = Data()
    handle.readabilityHandler = { h in
      let chunk = h.availableData
      if chunk.isEmpty { DispatchQueue.main.async { NSApp.terminate(nil) }; h.readabilityHandler = nil; return }
      buffer.append(chunk)
      while let nl = buffer.firstIndex(of: 0x0A) {
        let line = buffer.subdata(in: buffer.startIndex..<nl)
        buffer.removeSubrange(buffer.startIndex...nl)
        if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { DispatchQueue.main.async { self.handle(obj) } }
      }
    }
  }
  func handle(_ obj: [String: Any]) {
    let id = obj["id"] as? String ?? ""
    switch obj["cmd"] as? String {
    case "show":
      remove(id)
      let n = NSUserNotification()
      n.identifier = id
      n.title = obj["title"] as? String ?? "Foorsa"
      n.informativeText = obj["body"] as? String
      if (obj["silent"] as? Bool) != true { n.soundName = NSUserNotificationDefaultSoundName }
      if (obj["reply"] as? Bool) == true { n.hasReplyButton = true; n.responsePlaceholder = "Reply" }
      n.userInfo = ["id": id]
      center.deliver(n)
    case "remove": remove(id)
    case "clear": center.removeAllDeliveredNotifications()
    case "touch": if (obj["on"] as? Bool) == true { TouchWatch.start { self.emit(["event": "three-finger-hold"]) } }
    default: break
    }
  }
  func remove(_ id: String) {
    for n in center.deliveredNotifications where n.identifier == id { center.removeDeliveredNotification(n) }
  }
  func activated(_ n: NSUserNotification) {
    let id = (n.userInfo?["id"] as? String) ?? n.identifier ?? ""
    center.removeDeliveredNotification(n)
    if standalone { openFoorsa(); return }
    // A reply typed in the notification goes back to the page without opening Foorsa, as in WhatsApp.
    if n.activationType == .replied, let text = n.response?.string, !text.isEmpty { emit(["event": "reply", "id": id, "text": text]); return }
    emit(["event": "click", "id": id])
  }
  func userNotificationCenter(_ c: NSUserNotificationCenter, shouldPresent n: NSUserNotification) -> Bool { true }
  func userNotificationCenter(_ c: NSUserNotificationCenter, didActivate n: NSUserNotification) { activated(n) }
}

let standalone = !CommandLine.arguments.contains("--foorsa")
// Three fingers resting on the trackpad, still, for 1.2 s: Foorsa opens its tab overview. Read from the
// trackpad's own touch frames (MultitouchSupport, loaded at run time); nothing is sent to the system.
enum TouchWatch {
  typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
  static var started = false
  static var fire: (() -> Void)?
  // One touch sequence: when three fingers came down, where, and whether it already fired or moved.
  static var since = 0.0
  static var origin: [(Float, Float)] = []
  static var spent = false
  static let holdSeconds = 1.2
  static let maxMove: Float = 0.03   // of the trackpad's width or height
  static let fingerStride = 96, posOffset = 32, stateOffset = 20

  static func start(_ onHold: @escaping () -> Void) {
    if started { return }
    started = true
    fire = onHold
    guard let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY),
          let listSym = dlsym(lib, "MTDeviceCreateList"), let regSym = dlsym(lib, "MTRegisterContactFrameCallback"),
          let startSym = dlsym(lib, "MTDeviceStart") else { return }
    typealias ListFn = @convention(c) () -> Unmanaged<CFArray>?
    typealias RegFn = @convention(c) (UnsafeMutableRawPointer?, Callback) -> Void
    typealias StartFn = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int32
    let list = unsafeBitCast(listSym, to: ListFn.self), reg = unsafeBitCast(regSym, to: RegFn.self), go = unsafeBitCast(startSym, to: StartFn.self)
    guard let devices = list()?.takeUnretainedValue() else { return }
    for i in 0..<CFArrayGetCount(devices) {
      let device = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(devices, i))
      reg(device, frame)
      _ = go(device, 0)
    }
  }

  static let frame: Callback = { _, data, count, timestamp, _ in
    var points: [(Float, Float)] = []
    if let data = data {
      for i in 0..<Int(max(0, min(count, 20))) {
        let base = data + i * TouchWatch.fingerStride
        let state = base.load(fromByteOffset: TouchWatch.stateOffset, as: Int32.self)
        if state >= 3 && state <= 5 {   // on the surface
          points.append((base.load(fromByteOffset: TouchWatch.posOffset, as: Float.self), base.load(fromByteOffset: TouchWatch.posOffset + 4, as: Float.self)))
        }
      }
    }
    TouchWatch.step(points, timestamp)
    return 0
  }

  static func step(_ points: [(Float, Float)], _ t: Double) {
    if points.count != 3 {
      origin = []
      if points.isEmpty { spent = false }
      return
    }
    let sorted = points.sorted { $0.0 < $1.0 }
    if origin.isEmpty { origin = sorted; since = t; return }
    if spent { return }
    for (a, b) in zip(origin, sorted) where abs(a.0 - b.0) > maxMove || abs(a.1 - b.1) > maxMove { spent = true; return }
    if t - since >= holdSeconds {
      spent = true
      DispatchQueue.main.async { TouchWatch.fire?() }
    }
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let notifier = Notifier(standalone: standalone)
app.delegate = notifier
app.run()
