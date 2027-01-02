import AppIntents
import SwiftUI
import WidgetKit

/// The company at a glance, for the CEO alone: the CRM answers his account and no other. The phone reads it again by
/// itself about every half hour, and whenever he opens the app or picks other days.
@available(iOS 17.0, *)
struct CeoWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "CeoWidget", intent: CeoOptions.self, provider: CeoProvider()) { entry in
      CeoFrame(entry: entry)
    }
    .configurationDisplayName("Foorsa CRM Pulse")
    .description("Leads, visits, fees, reply times and absences on the days you choose, and a monthly recap. For the CEO’s account.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

@available(iOS 17.0, *)
enum CeoDates: String, AppEnum {
  case onWidget, today, yesterday, week, month, months, custom
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Dates"
  static let caseDisplayRepresentations: [CeoDates: DisplayRepresentation] = [
    .onWidget: "Choose on the widget", .today: "Today", .yesterday: "Yesterday", .week: "Last 7 days", .month: "Last 30 days", .months: "Monthly recap", .custom: "My own dates",
  ]
  /// The card it always shows; nil when it is picked on the widget.
  var range: String? {
    switch self {
    case .onWidget: return nil
    case .today: return "today"
    case .yesterday: return "yesterday"
    case .week: return "7"
    case .month: return "30"
    case .months: return CeoRange.months
    case .custom: return "custom"
    }
  }
}

@available(iOS 17.0, *)
enum CeoGround: String, AppEnum {
  case phone, white, black
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Background"
  static let caseDisplayRepresentations: [CeoGround: DisplayRepresentation] = [.phone: "Same as the phone", .white: "White", .black: "Black"]
}

/// What Edit Widget asks.
@available(iOS 17.0, *)
struct CeoOptions: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Foorsa CRM Pulse"
  static let description = IntentDescription("Which days the widget shows, and its background.")

  @Parameter(title: "Dates", default: .onWidget) var dates: CeoDates
  @Parameter(title: "From", kind: .date) var from: Date?
  @Parameter(title: "To", kind: .date) var to: Date?
  @Parameter(title: "Background", default: .phone) var ground: CeoGround

  static var parameterSummary: some ParameterSummary {
    When(\.$dates, .equalTo, .custom) {
      Summary {
        \.$dates
        \.$from
        \.$to
        \.$ground
      }
    } otherwise: {
      Summary {
        \.$dates
        \.$ground
      }
    }
  }

  /// His own dates as the phone's calendar has them; one date alone is that day.
  var span: (from: String, to: String)? {
    guard dates == .custom, let first = from ?? to else { return nil }
    let words = DateFormatter()
    words.locale = Locale(identifier: "en_US_POSIX")
    words.calendar = Calendar(identifier: .gregorian)
    words.dateFormat = "yyyy-MM-dd"
    return (words.string(from: first), words.string(from: to ?? first))
  }
}

/// A touch on one of the five choices. The widget is drawn again as this ends.
@available(iOS 17.0, *)
struct CeoPick: AppIntent {
  static let title: LocalizedStringResource = "Choose the days"
  static let isDiscoverable = false

  @Parameter(title: "Days") var range: String

  init() {}
  init(_ range: String) { self.range = range }

  func perform() async throws -> some IntentResult {
    if CeoRange.all.contains(where: { $0.0 == range }) { CeoStore.pick(range) }
    return .result()
  }
}

@available(iOS 17.0, *)
struct CeoEntry: TimelineEntry {
  let date: Date
  let figures: CeoFigures?
  let range: String
  let picks: Bool
  let message: String?
  let ground: CeoGround
}

@available(iOS 17.0, *)
struct CeoProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> CeoEntry {
    CeoEntry(date: Date(), figures: .sample, range: "yesterday", picks: true, message: nil, ground: .phone)
  }

  func snapshot(for options: CeoOptions, in context: Context) async -> CeoEntry {
    context.isPreview ? placeholder(in: context) : await entry(options)
  }

  func timeline(for options: CeoOptions, in context: Context) async -> Timeline<CeoEntry> {
    let entry = await entry(options)
    // Nothing yet, for want of a network: sooner.
    if entry.figures == nil, entry.message == Self.unread {
      return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(5 * 60)))
    }
    // Half an hour after the count that is drawn, and never at once: an old answer means the CRM did not give a new one.
    let counted = entry.figures?.counted ?? entry.date
    return Timeline(entries: [entry], policy: .after(max(counted.addingTimeInterval(30 * 60), entry.date.addingTimeInterval(10 * 60))))
  }

  private static let unread = "The CRM did not answer. The widget tries again by itself."

  private func entry(_ options: CeoOptions) async -> CeoEntry {
    let span = options.span
    func entry(_ figures: CeoFigures?, _ message: String?) -> CeoEntry {
      CeoEntry(date: Date(), figures: figures, range: options.dates.range ?? CeoStore.range, picks: options.dates == .onWidget, message: message, ground: options.ground)
    }
    if options.dates == .custom, span == nil { return entry(nil, "Touch and hold, then Edit Widget, to choose the first and last day.") }
    if options.dates != .custom, let figures = CeoStore.justPicked() { return entry(figures, nil) }
    switch await CeoStore.read(from: span?.from, to: span?.to) {
    case .figures(let figures): return entry(figures, "No figures for these dates.")
    case .signedOut: return entry(nil, "Open Foorsa CRM to sign in.")
    case .notHis: return entry(nil, "This widget is for the CEO’s account.")
    case .nothingYet: return entry(nil, Self.unread)
    }
  }
}

@available(iOS 17.0, *)
private struct CeoFrame: View {
  let entry: CeoEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family
  @Environment(\.widgetRenderingMode) private var mode

  var body: some View {
    let look = CeoLook(dark: entry.ground == .black || (entry.ground == .phone && scheme == .dark), full: mode == .fullColor)
    CeoFace(figures: entry.figures, range: entry.range, message: entry.message, size: family == .systemLarge ? .large : family == .systemMedium ? .medium : .small,
            look: look, picks: entry.picks, now: entry.date) { range, words in
      Button(intent: CeoPick(range)) { words }.buttonStyle(.plain)
    }
    .widgetURL(WidgetLink.url("/"))
    .containerBackground(look.ground, for: .widget)
  }
}

extension CeoFigures {
  /// Invented figures, for the phone's list of widgets.
  static let sample: CeoFigures = {
    func figures(_ pairs: [(String, String)]) -> [Figure] { pairs.map { Figure(label: $0.0, value: $0.1) } }
    let days = ["2027-01-04", "2027-01-05", "2027-01-06", "2027-01-07", "2027-01-08", "2027-01-09", "2027-01-10", "2027-01-11"]
    let card = Card(
      range: "yesterday", title: "Yesterday", days: "Sun 10 Jan", leads: "240",
      channels: figures([("WhatsApp", "150"), ("Instagram", "60"), ("Facebook", "5"), ("Website", "10"), ("CSCA", "12"), ("Referrals", "3")]),
      facts: figures([("Visits", "4"), ("Signed", "9"), ("App fees", "8"), ("Service fees", "2"), ("Uni fees", "1")]),
      teams: [
        Team(label: "Sales reply", value: "12m", people: figures([("Sara", "4m"), ("Omar", "9m"), ("Lina", "21m")])),
        Team(label: "CS reply", value: "6m", people: figures([("Adam", "3m"), ("Nora", "6m"), ("Yasmine", "10m")])),
      ],
      absent: Absent(label: "Absent", value: "Nobody", short: "Nobody"))
    return CeoFigures(
      asOf: Date().timeIntervalSince1970 * 1000,
      bars: zip(days, [("M", 180), ("T", 210), ("W", 160), ("T", 230), ("F", 200), ("S", 120), ("S", 240), ("M", 90)]).map { Bar(day: $0, label: $1.0, value: Double($1.1)) },
      spans: [Span(from: days[6], to: days[6])], cards: [card],
      months: Months(
        title: "Oct 2026 – Jan 2027", labels: ["Oct", "Nov", "Dec", "Jan"],
        rows: [
          MonthRow(label: "Recruited", values: ["40", "52", "90", "12"], strong: true),
          MonthRow(label: "March", values: ["6", "9", "14", "2"], part: true), MonthRow(label: "September", values: ["30", "35", "50", "7"], part: true),
          MonthRow(label: "Old", values: ["4", "8", "26", "3"], part: true),
          MonthRow(label: "Leads", values: ["5 100", "5 600", "6 200", "1 900"], strong: true),
          MonthRow(label: "WhatsApp", values: ["3 000", "3 400", "3 900", "1 200"], part: true), MonthRow(label: "Instagram", values: ["1 500", "1 600", "1 700", "500"], part: true),
          MonthRow(label: "Visits", values: ["60", "45", "70", "20"]), MonthRow(label: "Signed", values: ["42", "55", "88", "15"]), MonthRow(label: "App fees", values: ["40", "52", "90", "12"]),
          MonthRow(label: "Service fees", values: ["20", "14", "18", "3"]), MonthRow(label: "Uni fees", values: ["30", "13", "22", "1"]),
          MonthRow(label: "Sales reply", values: ["–", "–", "37m", "21m"]), MonthRow(label: "CS reply", values: ["–", "–", "7m", "5m"]),
        ]))
  }()
}
