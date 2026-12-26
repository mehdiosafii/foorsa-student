import SwiftUI
import WidgetKit

/// The attendance widget on the home screen: whether today is checked in, as the
/// CRM has it, and a tap that opens the app on the check-in camera.
@main
struct AttendanceWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: AttendanceDay.widgetKind, provider: AttendanceProvider()) { entry in
      AttendanceWidgetView(moment: entry.moment)
    }
    .configurationDisplayName("Attendance")
    .description("See if you are checked in, and check in with one tap.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct AttendanceEntry: TimelineEntry {
  let date: Date
  /// Nil until somebody signs in to the app.
  let moment: AttendanceMoment?
}

struct AttendanceProvider: TimelineProvider {
  private static let sample = AttendanceMoment(
    from: 0, tone: "off", title: "Not checked in", detail: "Tap to check in", button: "Check in", route: "/")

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

struct AttendanceWidgetView: View {
  let moment: AttendanceMoment?
  @Environment(\.colorScheme) private var scheme

  private var ink: Color { scheme == .dark ? .white : Color(red: 4 / 255, green: 18 / 255, blue: 41 / 255) }
  private var ground: Color { scheme == .dark ? Color(red: 14 / 255, green: 26 / 255, blue: 41 / 255) : .white }
  private var toneColour: Color {
    switch moment?.tone {
    case "on": return Color(red: 0.13, green: 0.66, blue: 0.38)
    case "break": return Color(red: 0.93, green: 0.60, blue: 0.10)
    case "off": return Color(red: 0.88, green: 0.27, blue: 0.25)
    default: return .secondary
    }
  }
  private var link: URL? {
    var parts = URLComponents(string: "foorsacrm://open")
    parts?.queryItems = [URLQueryItem(name: "route", value: moment?.route ?? "/")]
    return parts?.url
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top) {
        Image(uiImage: UIImage(named: "foorsa_mark") ?? UIImage()).renderingMode(.template).resizable().scaledToFit()
          .frame(width: 26, height: 26).foregroundColor(ink).accessibilityHidden(true)
        Spacer()
        Circle().fill(toneColour).frame(width: 10, height: 10).accessibilityHidden(true)
      }
      Spacer(minLength: 6)
      Text(moment?.title ?? "Attendance").font(.system(size: 17, weight: .semibold)).foregroundColor(ink)
        .lineLimit(2).minimumScaleFactor(0.8)
      Text(moment?.detail ?? "Open Foorsa CRM to sign in").font(.system(size: 13)).foregroundColor(ink.opacity(0.65))
        .lineLimit(2).minimumScaleFactor(0.85).padding(.top, 2)
      if let button = moment?.button {
        if #available(iOS 16.0, *) {
          TintedButton(title: button, ink: ink, ground: ground).padding(.top, 10)
        } else {
          WidgetButton(title: button, text: ground, fill: ink).padding(.top, 10)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .widgetURL(link)
    .modifier(WidgetGround(colour: ground))
  }
}

private struct WidgetButton: View {
  let title: String
  let text: Color
  let fill: Color

  var body: some View {
    Text(title).font(.system(size: 14, weight: .semibold)).foregroundColor(text)
      .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 8)
      .frame(maxWidth: .infinity, minHeight: 32).background(Capsule().fill(fill))
  }
}

/// On a tinted home screen every colour becomes one, so a solid button would hide its own words.
@available(iOS 16.0, *)
private struct TintedButton: View {
  let title: String
  let ink: Color
  let ground: Color
  @Environment(\.widgetRenderingMode) private var mode

  var body: some View {
    WidgetButton(title: title, text: mode == .fullColor ? ground : ink, fill: mode == .fullColor ? ink : ink.opacity(0.2))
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
