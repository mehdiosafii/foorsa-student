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

/// Today's attendance and the achievements, kept where both the app and its widgets can read them: a
/// keychain item in a group of their own (an App Group would need Apple's website).
/// The app writes what the CRM hands it; the widget reads the day again with the
/// key in it, which reads one person's figures and records nothing.
struct AttendanceDay: Codable {
  var key: String?
  var moments: [AttendanceMoment]
  var achievements: Achievements?

  private static let endpoint = URL(string: "https://home.foorsa.ma/api/attendance-widget")!
  private static let item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "attendance-widget",
    kSecAttrAccount: "today",
    kSecAttrAccessGroup: "G865J7CMBG.ma.foorsa.crm.shared",
  ]

  static func stored() -> AttendanceDay? {
    var query = item
    query[kSecReturnData] = true
    var found: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
    var day = try? JSONDecoder().decode(AttendanceDay.self, from: data)
    let current = day?.achievements?.current()
    day?.achievements = current
    return day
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
      guard stored()?.key == key else {
        done(stored())
        return
      }
      let status = (response as? HTTPURLResponse)?.statusCode
      if status == 401 {
        store(nil)
        done(nil)
      } else if status == 200, let data = data, var day = try? JSONDecoder().decode(AttendanceDay.self, from: data) {
        day.key = key
        // Not counted this time: the ones already here stay.
        day.achievements = (day.achievements ?? kept.achievements)?.current()
        store(day)
        done(day)
      } else {
        done(kept)
      }
    }.resume()
  }
}
