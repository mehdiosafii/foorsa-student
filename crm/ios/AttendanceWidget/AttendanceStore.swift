import Foundation
import Security

/// What the attendance widget draws from one moment to the next. Written by the
/// CRM (shared/attendanceWidget.ts in foorsa-reward), which knows the day's rules.
struct AttendanceMoment: Codable {
  /// Milliseconds since 1970.
  let from: Double
  /// off, on, break or done.
  let tone: String
  let title: String
  let detail: String
  let button: String?
  /// The CRM page a tap opens.
  let route: String
  /// The wide widget's own words, and the day as the attendance card draws it (1.0.14).
  var headline: String?
  var note: String?
  var steps: [Step]?

  struct Step: Codable {
    let label: String
    let time: String?
    let late: Bool
  }

  var date: Date { Date(timeIntervalSince1970: from / 1000) }
}

/// What the achievements widget draws, counted and worded by the CRM
/// (shared/achievementsWidget.ts in foorsa-reward).
struct Achievements: Codable {
  struct Bar: Codable {
    let label: String
    let value: Double
    /// Recruited that month, beside the succeeded of `value` (1.0.15).
    var recruited: Double?
  }
  struct Figure: Codable {
    let label: String
    let value: String
  }

  let title: String
  let value: String
  let label: String
  let bars: [Bar]
  let figures: [Figure]
  /// The month and its two figures, recruited then succeeded (1.0.15).
  var month: String?
  var pair: [Figure]?
  var validFrom: Double?
  var validUntil: Double?

  // Old cards have no year or expiry and cannot be safely reused.
  func current(at date: Date = Date()) -> Achievements? {
    let now = date.timeIntervalSince1970 * 1000
    guard let start = validFrom, let end = validUntil, start <= now, now < end else { return nil }
    return self
  }
  let route: String
}

/// The server returns only the count and its sampling time. Expire after two refresh periods.
struct InboxCount: Codable {
  let open: Int
  let asOf: Double
  var updated: Date { Date(timeIntervalSince1970: asOf / 1000) }
  var expiry: Date { updated.addingTimeInterval(3600) }
  func current(at date: Date) -> InboxCount? {
    open >= 0 && updated <= date && date < expiry ? self : nil
  }
}

/// Today's attendance and the achievements, kept where both the app and its widgets can read them: a
/// keychain item in a group of their own (an App Group would need Apple's website).
/// The app writes what the CRM hands it; the widget reads the day again with the
/// key in it, which reads one person's figures and records nothing.
struct AttendanceDay: Codable {
  var key: String?
  var moments: [AttendanceMoment]
  var achievements: Achievements?
  var inbox: InboxCount?

  func currentInbox(at date: Date) -> InboxCount? {
    guard let key = key, !key.isEmpty else { return nil }
    return inbox?.current(at: date)
  }

  private static let endpoint = URL(string: "https://home.foorsa.ma/api/attendance-widget")!
  private static let item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "attendance-widget",
    kSecAttrAccount: "today",
    kSecAttrAccessGroup: "G865J7CMBG.ma.foorsa.crm.shared",
  ]

  static func stored() -> AttendanceDay? { storedItem()?.day }

  private static func storedItem() -> (day: AttendanceDay, reference: Data)? {
    var query = item
    query[kSecReturnData] = true
    query[kSecReturnPersistentRef] = true
    var found: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
          let values = found as? [CFString: Any],
          let reference = values[kSecValuePersistentRef] as? Data,
          let data = values[kSecValueData] as? Data,
          var day = try? JSONDecoder().decode(AttendanceDay.self, from: data) else { return nil }
    day.achievements = day.achievements?.current()
    return (day, reference)
  }

  /// Nil forgets the day: signed out, or an account that no longer opens.
  @discardableResult
  static func store(_ day: AttendanceDay?) -> Bool {
    SecItemDelete(item as CFDictionary)
    guard let day = day, let data = try? JSONEncoder().encode(day) else { return day == nil }
    var added = item
    added[kSecValueData] = data
    // The widget also draws while the phone is locked.
    added[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    return SecItemAdd(added as CFDictionary, nil) == errSecSuccess
  }

  /// The day as the CRM has it now; without an answer, the one already here.
  static func refreshed(_ done: @escaping (AttendanceDay?) -> Void) {
    guard let kept = stored(), let key = kept.key else {
      done(nil)
      return
    }
    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue(key, forHTTPHeaderField: "X-Widget-Key")
    URLSession.shared.dataTask(with: request) { data, response, _ in
      // The app may have signed somebody else in while this was on its way.
      guard let latest = storedItem(), latest.day.key == key else {
        done(stored())
        return
      }
      // Only the app can create a keychain item. Never recreate a signed-out account
      // or overwrite a replacement if the app switches accounts during this refresh.
      let match = [kSecValuePersistentRef: latest.reference] as CFDictionary
      let status = (response as? HTTPURLResponse)?.statusCode
      if status == 401 {
        SecItemDelete(match)
        done(nil)
      } else if status == 200, let data = data, var day = try? JSONDecoder().decode(AttendanceDay.self, from: data) {
        day.key = key
        // Not counted this time: the ones already here stay.
        day.achievements = (day.achievements ?? latest.day.achievements)?.current()
        if let encoded = try? JSONEncoder().encode(day) {
          SecItemUpdate(match, [kSecValueData: encoded] as CFDictionary)
        }
        done(stored())
      } else {
        done(latest.day)
      }
    }.resume()
  }
}

/// Shared by WidgetKit and the app. The public scheme accepts only widget destinations.
enum WidgetLink {
  static let achievements = "/achievements?widget=mine"
  static let inbox = "/api/conversation-os/open?next=/workspace/~/my-open"

  static func url(_ route: String?) -> URL? {
    var parts = URLComponents(string: "foorsacrm://open")
    parts?.queryItems = [URLQueryItem(name: "route", value: route ?? "/")]
    return parts?.url
  }

  static func destination(_ url: URL) -> String? {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
          parts.scheme == "foorsacrm", parts.host == "open", parts.path.isEmpty,
          let items = parts.queryItems, items.count == 1, items[0].name == "route",
          let route = items[0].value else { return nil }
    if route == "/achievements" { return achievements }
    return [achievements, inbox, "/", "/attendance-check-in"].contains(route) ? route : nil
  }
}
