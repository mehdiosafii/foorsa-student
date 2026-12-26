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

  var date: Date { Date(timeIntervalSince1970: from / 1000) }
}

/// Today's attendance, kept where both the app and its widget can read it: a
/// keychain item in a group of their own (an App Group would need Apple's website).
/// The app writes what the CRM hands it; the widget reads the day again with the
/// key in it, which reads one person's attendance and records nothing.
struct AttendanceDay: Codable {
  var key: String?
  var moments: [AttendanceMoment]

  static let widgetKind = "AttendanceWidget"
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
    return try? JSONDecoder().decode(AttendanceDay.self, from: data)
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
      } else if status == 200, let data = data, var day = try? JSONDecoder().decode(AttendanceDay.self, from: data), !day.moments.isEmpty {
        day.key = key
        store(day)
        done(day)
      } else {
        done(kept)
      }
    }.resume()
  }
}
