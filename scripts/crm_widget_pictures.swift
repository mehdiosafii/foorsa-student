// Draws the CRM's home screen widgets to pictures, for a person to look at before a release (crm-testflight.yml).
// swiftc crm/ios/AttendanceWidget/{AttendanceStore,WidgetFaces}.swift scripts/crm_widget_pictures.swift -o pictures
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

@main
struct Pictures {
  @MainActor static func main() throws {
    let mark = NSImage(contentsOfFile: CommandLine.arguments[1]).map { Image(nsImage: $0) }
    let renderer = ImageRenderer(content: Sheet(mark: mark))
    renderer.scale = 1.5
    guard let image = renderer.cgImage, let png = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { fatalError("nothing drawn") }
    try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
  }
}
