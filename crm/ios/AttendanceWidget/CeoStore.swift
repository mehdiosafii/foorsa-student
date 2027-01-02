import Foundation

/// The company's figures for the CEO's widget, counted and worded by the CRM
/// (shared/ceoWidget.ts in foorsa-reward). The widget reads them by itself.
struct CeoFigures: Codable {
  struct Figure: Codable {
    let label: String
    let value: String
  }
  struct Team: Codable {
    let label: String
    let value: String
    let people: [Figure]
  }
  struct Absent: Codable {
    let label: String
    let value: String
    let short: String
  }
  struct Card: Codable {
    /// today, yesterday, 7, 30 or custom.
    let range: String
    let title: String
    let days: String
    let leads: String
    let channels: [Figure]
    let facts: [Figure]
    let teams: [Team]
    let absent: Absent
  }
  struct Bar: Codable {
    let day: String
    let label: String
    let value: Double
  }
  struct Span: Codable {
    let from: String
    let to: String
  }
  /// One line of the monthly recap, a value for each month.
  struct MonthRow: Codable {
    let label: String
    let values: [String]
    /// A total, and a part of the total above it.
    var strong: Bool? = nil
    var part: Bool? = nil
  }
  struct Months: Codable {
    let title: String
    /// The last months, the one still running last.
    let labels: [String]
    let rows: [MonthRow]
  }

  let asOf: Double
  let bars: [Bar]
  let spans: [Span]
  let cards: [Card]
  var months: Months? = nil

  var counted: Date { Date(timeIntervalSince1970: asOf / 1000) }

  /// The card asked for; an answer without his own dates has none.
  func card(_ range: String) -> Card? { cards.first { $0.range == range } }

  /// Which bars are days of this card.
  func lit(_ range: String) -> [Bool] {
    guard let i = cards.firstIndex(where: { $0.range == range }), i < spans.count else { return bars.map { _ in false } }
    return bars.map { spans[i].from <= $0.day && $0.day <= spans[i].to }
  }
}

/// The five choices on the widget itself; his own dates are chosen in Edit Widget.
enum CeoRange {
  /// The recap of the last months, which is a table and not a card.
  static let months = "months"
  static let all = [("today", "Today"), ("yesterday", "Yesterday"), ("7", "7 days"), ("30", "30 days"), (months, "Months")]
  static let first = "yesterday"
}

/// The last answer, kept in the widget's own space: this phone's, never backed up, and gone with the key it was read with.
enum CeoStore {
  struct Kept: Codable {
    let key: String
    let dates: String
    let figures: CeoFigures
  }
  enum Outcome {
    case figures(CeoFigures)
    /// Signed out, or an account that no longer opens.
    case signedOut
    /// Somebody else's account: the CRM gives them nothing.
    case notHis
    case nothingYet
  }

  private static let endpoint = "https://home.foorsa.ma/api/ceo-widget"
  private static let chosen = "ceo-widget-range"

  static var range: String { UserDefaults.standard.string(forKey: chosen) ?? CeoRange.first }

  static func pick(_ range: String) {
    UserDefaults.standard.set(range, forKey: chosen)
    UserDefaults.standard.set(Date(), forKey: chosen + "-at")
  }

  /// Every answer holds the four cards and the months, so a touch on another one draws it at once from an answer of the last half hour.
  static func justPicked(_ now: Date = Date()) -> CeoFigures? {
    guard let at = UserDefaults.standard.object(forKey: chosen + "-at") as? Date, abs(now.timeIntervalSince(at)) < 10,
          let key = AttendanceDay.stored()?.key, let figures = kept("", key: key),
          (0..<1800).contains(now.timeIntervalSince(figures.counted)) else { return nil }
    return figures
  }

  private static func file(_ dates: String) -> URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("ceo-widget-\(dates.isEmpty ? "usual" : "dates").json")
  }

  static func kept(_ dates: String, key: String) -> CeoFigures? {
    guard let file = file(dates), let data = try? Data(contentsOf: file),
          let kept = try? JSONDecoder().decode(Kept.self, from: data), kept.key == key, kept.dates == dates else { return nil }
    return kept.figures
  }

  private static func keep(_ kept: Kept) {
    guard var file = file(kept.dates), let data = try? JSONEncoder().encode(kept) else { return }
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    // The widget also draws while the phone is locked, after its first unlock.
    try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? file.setResourceValues(values)
  }

  private static func forget() {
    for dates in ["", "dates"] { if let file = file(dates) { try? FileManager.default.removeItem(at: file) } }
  }

  /// `from` and `to` are his own dates as YYYY-MM-DD, or nil for the four usual cards.
  static func read(from: String?, to: String?) async -> Outcome {
    guard let key = AttendanceDay.stored()?.key, !key.isEmpty else {
      forget()
      return .signedOut
    }
    var dates = ""
    var address = URLComponents(string: endpoint)!
    if let from = from, let to = to {
      dates = "\(from)_\(to)"
      address.queryItems = [URLQueryItem(name: "from", value: from), URLQueryItem(name: "to", value: to)]
    }
    var request = URLRequest(url: address.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.setValue(key, forHTTPHeaderField: "X-Widget-Key")
    let answer = try? await URLSession.shared.data(for: request)
    switch (answer?.1 as? HTTPURLResponse)?.statusCode {
    case 200:
      if let data = answer?.0, let figures = try? JSONDecoder().decode(CeoFigures.self, from: data) {
        keep(Kept(key: key, dates: dates, figures: figures))
        return .figures(figures)
      }
    case 401:
      forget()
      return .signedOut
    case 403:
      forget()
      return .notHis
    default:
      break
    }
    // No answer this time: the last one stays, with the time it was counted.
    return kept(dates, key: key).map { .figures($0) } ?? .nothingYet
  }
}
