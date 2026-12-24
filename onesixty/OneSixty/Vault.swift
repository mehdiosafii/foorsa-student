import Foundation
import WebKit

/// A second copy of the learner's progress, in the app's own files.
///
/// Everything a learner does is saved by the page in its own storage. iOS may clear that storage when room is short, and it belongs to
/// one web address only. So the page hands over what it has saved (`keep`), and at the next start the app puts it back before the page
/// runs, if the page has nothing. The file is part of the learner's iCloud backup, so it also comes along to a new iPhone.
final class Vault {
    private static let main = "onesixty:v1"
    private let file: URL

    init(folder: URL = URL.applicationSupportDirectory) {
        file = folder.appending(path: "progress.json")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #if DEBUG
        // The tests begin where they want to begin.
        if let seed = ProcessInfo.processInfo.environment["ONESIXTY_SEED"] { wipe(); if !seed.isEmpty { keep([Self.main: seed]) } }
        #endif
    }

    func keep(_ items: [String: String]) {
        guard items[Self.main] != nil, let data = try? JSONSerialization.data(withJSONObject: items) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func wipe() { try? FileManager.default.removeItem(at: file) }

    /// Runs before the page does. A page that has its progress is left alone.
    var script: WKUserScript? {
        guard let data = try? Data(contentsOf: file), let items = try? JSONSerialization.jsonObject(with: data) as? [String: String], items[Self.main] != nil,
              let safe = try? JSONSerialization.data(withJSONObject: items, options: .withoutEscapingSlashes), let json = String(data: safe, encoding: .utf8) else { return nil }
        let source = """
        (function () { try { if (localStorage.getItem('\(Self.main)')) return; var kept = \(json);
        Object.keys(kept).forEach(function (k) { if (k.indexOf('onesixty:') === 0 && localStorage.getItem(k) === null) localStorage.setItem(k, kept[k]); }); } catch (e) {} })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
}
