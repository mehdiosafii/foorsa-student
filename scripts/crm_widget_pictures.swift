// Draws the CRM's home screen widgets to pictures, for a person to look at before a release (crm-testflight.yml).
// swiftc crm/ios/AttendanceWidget/{AttendanceStore,WidgetFaces,CeoStore,CeoFace}.swift scripts/crm_widget_pictures.swift -o pictures
import AppKit
import SwiftUI

typealias Step = AttendanceMoment.Step
func day(_ tone: String, _ title: String, _ detail: String, _ headline: String, _ note: String, _ button: String?, _ steps: [Step]) -> AttendanceMoment {
  AttendanceMoment(from: 0, tone: tone, title: title, detail: detail, button: button, route: "/", headline: headline, note: note, steps: steps)
}
let empty = ["In", "Lunch", "Back", "Out"].map { Step(label: $0, time: nil, late: false) }
let days: [AttendanceMoment?] = [
  day("off", "Not checked in", "Tap to check in", "Ready when you are", "Start your day with a quick face check", "Check in", empty),
  day("break", "On lunch", "Since 20:37", "On your lunch break", "Lunch started at 20:37", "Back from lunch",
      [Step(label: "Late", time: "15:20", late: true), Step(label: "Lunch", time: "20:37", late: false), empty[2], empty[3]]),
  day("done", "Day finished", "Out at 18:00", "Finished for today", "Checked out at 18:00", nil,
      [Step(label: "In", time: "09:40", late: false), Step(label: "Lunch", time: "13:20", late: false), Step(label: "Late", time: "14:50", late: true), Step(label: "Out", time: "18:00", late: false)]),
  day("on", "Remote work", "Since 20:00", "Working remotely", "Started at 20:00", "End remote work",
      [Step(label: "Start", time: "20:00", late: false), Step(label: "End", time: nil, late: false)]),
  nil,
]
func card(_ title: String, _ value: String, _ values: [Double], _ recruited: [Double], _ figures: [(String, String)]) -> Achievements {
  Achievements(title: title, value: value, label: "Succeeded in December",
               bars: ["Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].indices.map { .init(label: ["Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][$0], value: values[$0], recruited: recruited[$0]) },
               figures: figures.map { .init(label: $0.0, value: $0.1) }, month: "December",
               pair: [.init(label: "Recruited", value: String(Int(recruited[5]))), .init(label: "Succeeded", value: value)], route: "/")
}
let cards: [Achievements?] = [
  card("All applicants", "10", [197, 130, 40, 22, 3, 10], [84, 61, 52, 70, 95, 128], [("Applicants", "1 509"), ("In progress", "612"), ("All succeeded", "704")]),
  card("My achievements", "12", [6, 9, 7, 11, 8, 12], [4, 12, 9, 6, 14, 10], [("Applicants", "86"), ("In progress", "41"), ("All succeeded", "32")]),
  nil,
]

struct Sheet: View {
  let mark: Image?
  func pane<V: View>(_ width: CGFloat, _ look: WidgetLook, _ face: V) -> some View {
    face.padding(16).frame(width: width, height: 158)
      .background(look.full ? AnyView(look.ground) : AnyView(Color(red: 0.25, green: 0.3, blue: 0.5)))
      .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
  }
  func column(_ look: WidgetLook) -> some View {
    VStack(spacing: 14) {
      ForEach(days.indices, id: \.self) { i in
        HStack(spacing: 14) {
          pane(158, look, AttendanceFace(moment: days[i], wide: false, look: look, mark: mark))
          pane(338, look, AttendanceFace(moment: days[i], wide: true, look: look, mark: mark))
        }
      }
      ForEach([12, 0, -1], id: \.self) { count in
        let item = count < 0 ? nil : InboxCount(open: count, asOf: 1798446600000)
        HStack(spacing: 14) {
          pane(158, look, InboxFace(card: item, signedIn: count >= 0, wide: false, look: look))
          pane(338, look, InboxFace(card: item, signedIn: count >= 0, wide: true, look: look))
        }
      }
      ForEach(cards.indices, id: \.self) { i in
        HStack(spacing: 14) {
          pane(158, look, AchievementsFace(card: cards[i], wide: false, look: look, mark: mark))
          pane(338, look, AchievementsFace(card: cards[i], wide: true, look: look, mark: mark))
        }
      }
    }
  }
  var body: some View {
    HStack(alignment: .top, spacing: 30) {
      column(WidgetLook(dark: true))
      column(WidgetLook(dark: false))
      column(WidgetLook(dark: true, full: false))
    }
    .padding(24).background(Color(white: 0.55))
  }
}

// The CEO's widget, with invented names and figures.
func ceoFigures(_ pairs: [(String, String)]) -> [CeoFigures.Figure] { pairs.map { .init(label: $0.0, value: $0.1) } }
let ceoDays = ["2027-01-04", "2027-01-05", "2027-01-06", "2027-01-07", "2027-01-08", "2027-01-09", "2027-01-10", "2027-01-11"]
func ceoCard(_ range: String, _ title: String, _ days: String, _ leads: String, _ absent: String, _ short: String) -> CeoFigures.Card {
  .init(range: range, title: title, days: days, leads: leads,
        channels: ceoFigures([("WhatsApp", "1\u{202F}350"), ("Instagram", "260"), ("Facebook", "5"), ("Website", "10"), ("CSCA", "112"), ("Referrals", "3")]),
        facts: ceoFigures([("Visits", "14"), ("Signed", "49"), ("App fees", "38"), ("Service fees", "12"), ("Uni fees", "21")]),
        teams: [.init(label: "Sales reply", value: "1h 12", people: ceoFigures([("Sara E.", "1m"), ("Omar B.", "2m"), ("Lina T.", "3m"), ("Yassine O.", "1h 01"), ("Khadija M.", "2h 00"), ("Abdelhamid R.", "3h 00")])),
                .init(label: "CS reply", value: "6m", people: ceoFigures([("Adam K.", "<1m"), ("Nora S.", "1m"), ("Yasmine D.", "4m"), ("Hamza A.", "9m"), ("Imane Z.", "12m"), ("Hiba F.", "–")]))],
        absent: .init(label: "Absent", value: absent, short: short))
}
let ceoAnswer = CeoFigures(
  asOf: 1799692200000,
  bars: zip(ceoDays, [("M", 180), ("T", 210), ("W", 160), ("T", 230), ("F", 200), ("S", 120), ("S", 240), ("M", 90)]).map { .init(day: $0, label: $1.0, value: Double($1.1)) },
  spans: [.init(from: ceoDays[6], to: ceoDays[6]), .init(from: ceoDays[0], to: ceoDays[6])],
  cards: [ceoCard("yesterday", "Yesterday", "Sun 10 Jan", "428", "Omar B., Lina T. (leave), Hamza A. (leave)", "Omar B., Lina T. (leave) +1"),
          ceoCard("7", "7 days", "4 – 10 Jan", "1\u{202F}740", "Abdelhamid R. 5d, Khadija M. 3d, Yassine O. 2d, Lina T. 1d, Omar B. 1d, Sara E. 1d", "Abdelhamid R. 5d, Khadija M. 3d +4")],
  months: CeoFigures.Months(
        title: "Oct 2026 – Jan 2027", labels: ["Oct", "Nov", "Dec", "Jan"],
        rows: [
          CeoFigures.MonthRow(label: "Recruited", values: ["40", "52", "90", "12"], strong: true),
          CeoFigures.MonthRow(label: "March", values: ["6", "9", "14", "2"], part: true), CeoFigures.MonthRow(label: "September", values: ["30", "35", "50", "7"], part: true),
          CeoFigures.MonthRow(label: "Old", values: ["4", "8", "26", "3"], part: true),
          CeoFigures.MonthRow(label: "Leads", values: ["14\u{202F}333", "11\u{202F}359", "11\u{202F}898", "1\u{202F}446"], strong: true),
          CeoFigures.MonthRow(label: "WhatsApp", values: ["3 000", "3 400", "3 900", "1 200"], part: true), CeoFigures.MonthRow(label: "Instagram", values: ["1 500", "1 600", "1 700", "500"], part: true),
          CeoFigures.MonthRow(label: "Visits", values: ["60", "45", "70", "20"]), CeoFigures.MonthRow(label: "Signed", values: ["42", "55", "88", "15"]), CeoFigures.MonthRow(label: "App fees", values: ["40", "52", "90", "12"]),
          CeoFigures.MonthRow(label: "Service fees", values: ["20", "14", "18", "3"]), CeoFigures.MonthRow(label: "Uni fees", values: ["30", "13", "22", "1"]),
          CeoFigures.MonthRow(label: "Sales reply", values: ["–", "–", "37m", "21m"]), CeoFigures.MonthRow(label: "CS reply", values: ["–", "–", "7m", "5m"]),
        ]))

struct CeoSheet: View {
  /// The sizes of an iPhone's widgets; on a small one (`tight`) the words have the least room.
  func pane(_ size: CeoSize, _ look: CeoLook, _ figures: CeoFigures?, _ range: String, _ message: String? = nil, picks: Bool = true, tight: Bool = false) -> some View {
    let width: CGFloat = size == .small ? (tight ? 148 : 170) : (tight ? 321 : 364)
    let height: CGFloat = size == .large ? (tight ? 324 : 382) : (tight ? 148 : 170)
    return CeoFace(figures: figures, range: range, message: message, size: size, look: look, picks: picks, now: Date(timeIntervalSince1970: 1799693000)) { $1 }
      .padding(16).frame(width: width, height: height)
      .background(look.full ? AnyView(look.ground) : AnyView(LinearGradient(colors: [Color(red: 0.35, green: 0.42, blue: 0.6), Color(red: 0.55, green: 0.4, blue: 0.5)], startPoint: .top, endPoint: .bottom)))
      .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
  }
  func column(_ look: CeoLook) -> some View {
    VStack(spacing: 14) {
      pane(.large, look, ceoAnswer, "yesterday")
      pane(.medium, look, ceoAnswer, "7")
      HStack(spacing: 14) { pane(.small, look, ceoAnswer, "yesterday"); pane(.small, look, nil, "yesterday", "Open Foorsa CRM to sign in.") }
      pane(.large, look, ceoAnswer, "7", picks: false, tight: true)
      pane(.medium, look, ceoAnswer, "yesterday", tight: true)
      pane(.small, look, ceoAnswer, "7", tight: true)
    }
  }
  func months(_ look: CeoLook) -> some View {
    VStack(spacing: 14) {
      pane(.large, look, ceoAnswer, "months")
      pane(.medium, look, ceoAnswer, "months")
      HStack(spacing: 14) { pane(.small, look, ceoAnswer, "months"); pane(.small, look, ceoAnswer, "months", tight: true) }
      pane(.large, look, ceoAnswer, "months", tight: true)
      pane(.medium, look, ceoAnswer, "months", tight: true)
    }
  }
  var body: some View {
    HStack(alignment: .top, spacing: 30) {
      column(CeoLook(dark: false))
      column(CeoLook(dark: true))
      column(CeoLook(dark: true, full: false))
      months(CeoLook(dark: false))
      months(CeoLook(dark: true))
      months(CeoLook(dark: true, full: false))
    }
    .padding(24).background(Color(white: 0.6))
  }
}

@main
struct Pictures {
  @MainActor static func main() throws {
    let mark = NSImage(contentsOfFile: CommandLine.arguments[1]).map { Image(nsImage: $0) }
    try write(Sheet(mark: mark), 1.5, CommandLine.arguments[2])
    try write(CeoSheet(), 2, CommandLine.arguments[3])
  }

  @MainActor static func write<V: View>(_ sheet: V, _ scale: CGFloat, _ path: String) throws {
    let renderer = ImageRenderer(content: sheet)
    renderer.scale = scale
    guard let image = renderer.cgImage, let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { fatalError("nothing drawn") }
    try jpeg.write(to: URL(fileURLWithPath: path))
  }
}
