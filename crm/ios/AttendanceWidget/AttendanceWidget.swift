import SwiftUI
import WidgetKit

@main
struct FoorsaWidgets: WidgetBundle {
  var body: some Widget {
    AttendanceWidget()
    AchievementsWidget()
    InboxWidget()
    if #available(iOS 17.0, *) { CeoWidget() }
  }
}

/// Today's attendance on the home screen, as the CRM has it, and a tap that
/// opens the app on the check-in camera.
struct AttendanceWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "AttendanceWidget", provider: AttendanceProvider()) { entry in
      WidgetFrame(route: entry.moment?.route) { wide, look in
        AttendanceFace(moment: entry.moment, wide: wide, look: look, mark: foorsaMark)
      }
    }
    .configurationDisplayName("Attendance")
    .description("Your day at a glance, and the next clock-in with one tap.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

/// Somebody's own figures of the month, as My achievements counts them.
struct AchievementsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "AchievementsWidget", provider: AchievementsProvider()) { entry in
      WidgetFrame(route: WidgetLink.achievements) { wide, look in
        AchievementsFace(card: entry.card, wide: wide, look: look, mark: foorsaMark)
      }
    }
    .configurationDisplayName("My achievements")
    .description("This month’s figures and six months of recruitment and success.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

private let foorsaMark = UIImage(named: "foorsa_mark").map { Image(uiImage: $0) }

struct AttendanceEntry: TimelineEntry {
  let date: Date
  /// Nil until somebody signs in to the app.
  let moment: AttendanceMoment?
}

struct AttendanceProvider: TimelineProvider {
  private static let sample = AttendanceMoment(
    from: 0, tone: "on", title: "Checked in", detail: "In at 09:40", button: "Start lunch", route: "/",
    headline: "You're checked in", note: "Started at 09:40",
    steps: [("In", "09:40"), ("Lunch", nil), ("Back", nil), ("Out", nil)].map { .init(label: $0.0, time: $0.1, late: false) })

  func placeholder(in context: Context) -> AttendanceEntry {
    AttendanceEntry(date: Date(), moment: Self.sample)
  }

  func getSnapshot(in context: Context, completion: @escaping (AttendanceEntry) -> Void) {
    let now = Date()
    completion(AttendanceEntry(date: now, moment: context.isPreview ? Self.sample : Self.entries(AttendanceDay.stored(), now)[0].moment))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AttendanceEntry>) -> Void) {
    AttendanceDay.refreshed { day in
      let now = Date()
      // The phone turns to the later moments by itself; the day is read again for what was recorded elsewhere.
      completion(Timeline(entries: Self.entries(day, now), policy: .after(now.addingTimeInterval(30 * 60))))
    }
  }

  static func entries(_ day: AttendanceDay?, _ now: Date) -> [AttendanceEntry] {
    let moments = day?.moments ?? []
    let current = moments.last { $0.date <= now } ?? moments.first
    return [AttendanceEntry(date: now, moment: current)]
      + moments.filter { $0.date > now }.map { AttendanceEntry(date: $0.date, moment: $0) }
  }
}

struct AchievementsEntry: TimelineEntry {
  let date: Date
  let card: Achievements?
}

struct AchievementsProvider: TimelineProvider {
  /// Invented figures, for the phone's list of widgets.
  private static let sample = Achievements(
    title: "My achievements", value: "12", label: "Succeeded this month",
    bars: [("Jul", 4, 12), ("Aug", 10, 16), ("Sep", 5, 8), ("Oct", 7, 14), ("Nov", 8, 10), ("Dec", 12, 18)]
      .map { .init(label: $0.0, value: Double($0.1), recruited: Double($0.2)) }, figures: [], month: "December",
    pair: [.init(label: "Recruited", value: "18"), .init(label: "Succeeded", value: "12")],
    route: "/achievements")

  func placeholder(in context: Context) -> AchievementsEntry {
    AchievementsEntry(date: Date(), card: Self.sample)
  }

  func getSnapshot(in context: Context, completion: @escaping (AchievementsEntry) -> Void) {
    completion(AchievementsEntry(date: Date(), card: context.isPreview ? Self.sample : AttendanceDay.stored()?.achievements))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<AchievementsEntry>) -> Void) {
    AttendanceDay.refreshed { day in
      let now = Date()
      let card = day?.achievements?.current(at: now)
      var entries = [AchievementsEntry(date: now, card: card)]
      var refresh = now.addingTimeInterval(60 * 60)
      if let end = card?.validUntil {
        // WidgetKit may defer a network refresh. Clear the old month even offline.
        let expiry = Date(timeIntervalSince1970: end / 1000)
        entries.append(AchievementsEntry(date: expiry, card: nil))
        refresh = min(refresh, expiry)
      }
      completion(Timeline(entries: entries, policy: .after(refresh)))
    }
  }
}

struct InboxWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "InboxWidget", provider: InboxProvider()) { entry in
      WidgetFrame(route: WidgetLink.inbox) { wide, look in
        InboxFace(card: entry.card, signedIn: entry.signedIn, wide: wide, look: look)
      }
    }
    .configurationDisplayName("MFC · My Inbox")
    .description("Open conversations assigned to you in your default MFC workspace.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct InboxEntry: TimelineEntry {
  let date: Date
  let card: InboxCount?
  let signedIn: Bool
}

struct InboxProvider: TimelineProvider {
  func placeholder(in context: Context) -> InboxEntry {
    let now = Date()
    return InboxEntry(date: now, card: InboxCount(open: 12, asOf: now.timeIntervalSince1970 * 1000), signedIn: true)
  }

  func getSnapshot(in context: Context, completion: @escaping (InboxEntry) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : entry(Date()))
  }

  private func entry(_ date: Date) -> InboxEntry {
    let day = AttendanceDay.stored()
    return InboxEntry(date: date, card: day?.currentInbox(at: date), signedIn: day?.key?.isEmpty == false)
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
    AttendanceDay.refreshed { _ in
      let now = Date()
      let current = entry(now)
      var entries = [current]
      var refresh = now.addingTimeInterval(1800)
      if let expiry = current.card?.expiry {
        entries.append(InboxEntry(date: expiry, card: nil, signedIn: true))
        refresh = min(refresh, expiry)
      }
      completion(Timeline(entries: entries, policy: .after(refresh)))
    }
  }
}

/// What every widget here has: the phone's theme, its tint, the ground and the page a tap opens.
private struct WidgetFrame<Face: View>: View {
  let route: String?
  @ViewBuilder let face: (Bool, WidgetLook) -> Face
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let look = WidgetLook(dark: scheme == .dark)
    Group {
      if #available(iOS 16.0, *) {
        Tinted(look: look) { face(family == .systemMedium, $0) }
      } else {
        face(family == .systemMedium, look)
      }
    }
    .contentShape(Rectangle())
    .widgetURL(WidgetLink.url(route))
    .modifier(WidgetGround(colour: look.ground))
  }
}

@available(iOS 16.0, *)
private struct Tinted<Face: View>: View {
  let look: WidgetLook
  @ViewBuilder let face: (WidgetLook) -> Face
  @Environment(\.widgetRenderingMode) private var mode

  var body: some View {
    face(WidgetLook(dark: look.dark, full: mode == .fullColor))
  }
}

/// From iOS 17 the system draws the ground and keeps the margins; before it, the widget does.
private struct WidgetGround: ViewModifier {
  let colour: Color

  func body(content: Content) -> some View {
    if #available(iOS 17.0, *) {
      content.containerBackground(colour, for: .widget)
    } else {
      content.padding(16).background(colour)
    }
  }
}
