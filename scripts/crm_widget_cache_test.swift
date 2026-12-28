// swiftc crm/ios/AttendanceWidget/AttendanceStore.swift scripts/crm_widget_cache_test.swift -o /tmp/widget-test
import Foundation

@main
struct WidgetCacheTest {
  static func main() throws {
    for route in [WidgetLink.achievements, WidgetLink.inbox, "/", "/attendance-check-in"] {
      precondition(WidgetLink.destination(WidgetLink.url(route)!) == route)
    }
    precondition(WidgetLink.destination(WidgetLink.url("/achievements")!) == WidgetLink.achievements)
    precondition(WidgetLink.destination(WidgetLink.url("/api/other")!) == nil)
    precondition(WidgetLink.destination(URL(string: "foorsacrm://other?route=/")!) == nil)
    let fixture = #"{"key":"staff","moments":[],"inbox":{"open":0,"asOf":1000}}"#
    var day = try JSONDecoder().decode(AttendanceDay.self, from: Data(fixture.utf8))
    let start = Date(timeIntervalSince1970: 1)
    precondition(day.currentInbox(at: start)?.open == 0)
    precondition(day.currentInbox(at: start.addingTimeInterval(-1)) == nil)
    precondition(day.currentInbox(at: start.addingTimeInterval(3599)) != nil)
    precondition(day.currentInbox(at: start.addingTimeInterval(3600)) == nil)
    day.key = nil
    precondition(day.currentInbox(at: start) == nil)
    let old = try JSONDecoder().decode(AttendanceDay.self, from: Data(#"{"key":"staff","moments":[]}"#.utf8))
    precondition(old.currentInbox(at: start) == nil)
  }
}
