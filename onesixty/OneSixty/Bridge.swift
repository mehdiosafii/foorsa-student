import UIKit
import WebKit

/// What the bridge needs from the screen it belongs to.
@MainActor
protocol BridgeHost: AnyObject {
    func pageIsReady()
    /// The colour the page stands on, and whether a swipe back would throw the learner out of a running task.
    func look(ground: UIColor?, lock: Bool)
    func share(_ things: [Any]) async
    func run(_ script: String)
    func forgetRestore()
}

/// Everything a page may ask of the iPhone. The other side is `src/lib/native.ts` in the web app, and the names must match.
///
/// The app hands over raw values and does as it is told; what they mean is decided by the page, because the page can change every day and the
/// app cannot. A message that this version does not know is answered with nothing.
@MainActor
final class Bridge: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "onesixty"
    weak var host: (any BridgeHost)?
    let vault = Vault()
    private let listener = Listener()
    private let touch = Touch()

    override init() {
        super.init()
        listener.onLevel = { [weak self] level in self?.host?.run("window.__onesixty&&__onesixty('level',\(level))") }
        listener.onPiece = { [weak self] piece in
            guard let data = try? JSONSerialization.data(withJSONObject: piece.json), let json = String(data: data, encoding: .utf8) else { return }
            self?.host?.run("window.__onesixty&&__onesixty('words',\(json))")
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, Site.isOurs(message.frameInfo.securityOrigin.host), let body = message.body as? [String: Any], let type = body["type"] as? String else { return (nil, "not ours") }
        return (await answer(type, body), nil)
    }

    private func answer(_ type: String, _ body: [String: Any]) async -> Any? {
        switch type {
        case "ready":
            host?.pageIsReady()
        case "look":
            host?.look(ground: (body["ground"] as? String).flatMap(UIColor.init(css:)), lock: body["lock"] as? Bool ?? false)
        case "touch":
            touch.play(body["kind"] as? String ?? "")
        case "awake":
            UIApplication.shared.isIdleTimerDisabled = body["on"] as? Bool ?? false
        case "keep":
            if let items = body["items"] as? [String: String] { vault.keep(items) }
        case "wipe":
            vault.wipe()
            host?.forgetRestore()
            await Reminders.shared.clear()
        case "remind":
            let ok = await Reminders.shared.set(title: body["title"] as? String ?? "OneSixty", text: body["text"] as? String ?? "", moments: body["at"] as? [String] ?? [])
            return ok ? "ok" : "denied"
        case "unremind":
            await Reminders.shared.clear()
        case "studied":
            if let end = body["before"] as? String { await Reminders.shared.quiet(before: end) }
        case "share":
            var things: [Any] = []
            if let text = body["text"] as? String, !text.isEmpty { things.append(text) }
            if let url = (body["url"] as? String).flatMap(URL.init(string:)) { things.append(url) }
            if !things.isEmpty { await host?.share(things) }
        case "file":
            guard let name = body["name"] as? String, let text = body["text"] as? String else { return nil }
            let file = URL.temporaryDirectory.appending(path: (name as NSString).lastPathComponent)
            guard (try? Data(text.utf8).write(to: file, options: .atomic)) != nil else { return nil }
            await host?.share([file]) // iOS empties this folder by itself
        case "settings":
            if let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) }
        case "mic":
            return await microphone(body)
        default:
            break
        }
        return nil
    }

    private func microphone(_ body: [String: Any]) async -> Any? {
        let words = body["words"] as? Bool ?? false
        switch body["do"] as? String {
        case "state": return await listener.leave()
        case "ask": return await listener.ask(words: words)
        case "start": return await listener.start(words: words)
        case "stop": return await listener.stop()
        case "cancel": listener.cancel(); return nil
        default: return nil
        }
    }

    /// The page went away in the middle of an answer.
    func pageIsGone() {
        listener.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

/// What a moment feels like in the hand.
@MainActor
final class Touch {
    private let selection = UISelectionFeedbackGenerator()
    private let notice = UINotificationFeedbackGenerator()
    private let impacts: [String: UIImpactFeedbackGenerator] = [
        "soft": UIImpactFeedbackGenerator(style: .soft), "light": UIImpactFeedbackGenerator(style: .light),
        "medium": UIImpactFeedbackGenerator(style: .medium), "rigid": UIImpactFeedbackGenerator(style: .rigid),
    ]
    private var last = Date.distantPast

    func play(_ kind: String) {
        guard Date().timeIntervalSince(last) > 0.04 else { return }
        last = Date()
        switch kind {
        case "select": selection.selectionChanged()
        case "success": notice.notificationOccurred(.success)
        default: impacts[kind]?.impactOccurred()
        }
    }
}
