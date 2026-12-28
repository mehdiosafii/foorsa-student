import SwiftUI

/// How the widgets look, apart from WidgetKit, so that CI can draw them to
/// pictures on a Mac (scripts/crm_widget_pictures.swift). The attendance one is
/// the CRM's own attendance card (components/phone/phone.css in foorsa-reward).
struct WidgetLook {
  let dark: Bool
  /// False on a tinted or clear home screen: every colour becomes one there, so
  /// only how see-through a shape is tells it from the words on it.
  var full = true

  private func pick(_ light: UInt32, _ dark: UInt32) -> Color {
    let hex = self.dark ? dark : light
    return Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
  }
  var ground: Color { pick(0xFFFFFF, 0x1A2530) }
  var ink: Color { full ? pick(0x14202C, 0xE6EBF1) : .white }
  var soft: Color { full ? pick(0x5F6F7F, 0x9AA9B8) : .white.opacity(0.7) }
  /// See-through, because iOS lays its own light over the ground of a dark widget.
  var line: Color { full ? (dark ? .white.opacity(0.2) : pick(0xDCE1E6, 0)) : .white.opacity(0.18) }
  var button: Color { full ? pick(0x1F4F80, 0x9FC6EE) : .white.opacity(0.22) }
  var onButton: Color { full ? pick(0xFFFFFF, 0x0E1720) : .white }
  var green: Color { full ? pick(0x23A35F, 0x35A867) : .white.opacity(0.4) }
  var amber: Color { full ? pick(0xD08417, 0xC98A2C) : .white.opacity(0.4) }
  var lateWords: Color { full ? pick(0x93600F, 0xF0BD6C) : .white }
  var red: Color { full ? pick(0xD9363E, 0xE8646A) : .white }

  /// The dashboard's own two: recruited, then succeeded.
  func series(_ i: Int) -> Color {
    full ? (i == 0 ? pick(0x2A78D6, 0x5B9DEE) : pick(0x1F9E5A, 0x35B26C)) : .white.opacity(i == 0 ? 0.4 : 1)
  }

  func dot(_ tone: String?) -> Color {
    switch tone {
    case "on": return full ? green : .white
    case "break": return full ? amber : .white
    case "off": return red
    default: return soft
    }
  }
}

struct AttendanceFace: View {
  /// Nil until somebody signs in to the app.
  let moment: AttendanceMoment?
  let wide: Bool
  let look: WidgetLook
  let mark: Image?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: wide ? 8 : 6) {
        Circle().fill(look.dot(moment?.tone)).frame(width: wide ? 9 : 8, height: wide ? 9 : 8).accessibilityHidden(true)
        Text((wide ? moment?.headline : nil) ?? moment?.title ?? "Attendance")
          .font(.system(size: wide ? 18 : 15, weight: .semibold)).tracking(-0.3).foregroundColor(look.ink)
        Spacer(minLength: 0)
        if wide, let mark = mark {
          mark.renderingMode(.template).resizable().scaledToFit().frame(width: 18, height: 18)
            .foregroundColor(look.soft).accessibilityHidden(true)
        }
      }
      Text((wide ? moment?.note : nil) ?? moment?.detail ?? "Open Foorsa CRM to sign in")
        .font(.system(size: wide ? 13 : 12)).foregroundColor(look.soft).padding(.top, 1)
        .lineLimit(moment == nil ? 2 : 1)
      Spacer(minLength: 4)
      if let steps = moment?.steps, !steps.isEmpty {
        StepsRow(steps: steps, wide: wide, look: look)
        Spacer(minLength: 4)
      }
      if let button = moment?.button {
        Text(button).font(.system(size: wide ? 15 : 14, weight: .semibold)).foregroundColor(look.onButton)
          .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: wide ? 29 : 31)
          .background(Capsule().fill(look.button))
      }
    }
    .lineLimit(1).minimumScaleFactor(0.75)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// The day from left to right: a check for each time recorded, amber when late, and the way between them.
private struct StepsRow: View {
  let steps: [AttendanceMoment.Step]
  let wide: Bool
  let look: WidgetLook

  var body: some View {
    let last = steps.lastIndex { $0.time != nil } ?? -1
    let size: CGFloat = 19
    HStack(alignment: .top, spacing: 0) {
      ForEach(steps.indices, id: \.self) { i in
        let step = steps[i]
        VStack(spacing: 0) {
          ZStack {
            HStack(spacing: size - 1) {
              way(shown: i > 0, walked: i <= last)
              way(shown: i < steps.count - 1, walked: i < last)
            }
            if step.time != nil {
              Circle().fill(step.late ? look.amber : look.green)
              Image(systemName: "checkmark").font(.system(size: size * 0.46, weight: .bold)).foregroundColor(.white)
            } else {
              Circle().strokeBorder(look.line, lineWidth: 2.5)
            }
          }
          .frame(height: size)
          Text(step.time ?? "–").font(.system(size: wide ? 12.5 : 10, weight: .semibold).monospacedDigit())
            .foregroundColor(step.time == nil ? look.soft : !wide && step.late ? look.lateWords : look.ink)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
          if wide {
            Text(step.label).font(.system(size: 10.5, weight: step.late ? .semibold : .regular))
              .foregroundColor(step.late ? look.lateWords : look.soft)
          }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.label), \(step.time ?? "not yet")")
      }
    }
  }

  private func way(shown: Bool, walked: Bool) -> some View {
    Rectangle().fill(!shown ? .clear : walked ? look.green : look.line).frame(height: 2.5)
  }
}

struct AchievementsFace: View {
  let card: Achievements?
  let wide: Bool
  let look: WidgetLook
  let mark: Image?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let card = card {
        if wide {
          HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) { figure(card) }.frame(maxWidth: .infinity, alignment: .leading)
            Bars(bars: card.bars, words: true, look: look).frame(maxWidth: .infinity)
          }
          .frame(maxHeight: .infinity)
        } else {
          figure(card)
          Spacer(minLength: 6)
          Bars(bars: card.bars, words: false, look: look).frame(maxHeight: 42)
        }
      } else {
        Text("My achievements").font(.system(size: 15, weight: .semibold)).foregroundColor(look.ink)
        Text("Open Foorsa CRM to see your figures").font(.system(size: 12)).foregroundColor(look.soft).lineLimit(3).padding(.top, 2)
      }
    }
    .lineLimit(1).minimumScaleFactor(0.75)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder private func figure(_ card: Achievements) -> some View {
    HStack(spacing: 6) {
      if let mark = mark {
        mark.renderingMode(.template).resizable().scaledToFit().frame(width: 15, height: 15)
          .foregroundColor(look.soft).accessibilityHidden(true)
      }
      Text(card.title).font(.system(size: 13, weight: .semibold)).foregroundColor(look.soft)
    }
    if let pair = card.pair, let month = card.month {
      Text(month).font(.system(size: 12)).foregroundColor(look.soft).padding(.top, 1)
      HStack(alignment: .top, spacing: 4) {
        ForEach(pair.indices, id: \.self) { i in
          VStack(alignment: .leading, spacing: 0) {
            Text(pair[i].value).font(.system(size: wide ? 32 : 26, weight: .bold).monospacedDigit()).tracking(-0.8).foregroundColor(look.ink)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 3) {
              Circle().fill(look.series(i)).frame(width: 6, height: 6).accessibilityHidden(true)
              Text(pair[i].label).font(.system(size: wide ? 11 : 9.8, weight: .medium)).foregroundColor(look.soft)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
        }
      }
      .padding(.top, 1)
    } else {
      single(card)
    }
  }

  /// One figure alone, from what the CRM sent before there were two.
  @ViewBuilder private func single(_ card: Achievements) -> some View {
    Text(card.value).font(.system(size: wide ? 38 : 34, weight: .bold).monospacedDigit()).tracking(-1).foregroundColor(look.ink)
    Text(card.label).font(.system(size: 12)).foregroundColor(look.soft)
  }
}

/// The current month follows the five previous months.
private struct Bars: View {
  let bars: [Achievements.Bar]
  let words: Bool
  let look: WidgetLook

  var body: some View {
    let most = max(bars.flatMap { [$0.value, $0.recruited ?? 0] }.max() ?? 0, 1)
    HStack(alignment: .bottom, spacing: words ? 4 : 2) {
      ForEach(bars.indices, id: \.self) { i in
        let now = i == bars.count - 1
        VStack(spacing: 2) {
          GeometryReader { room in
            HStack(alignment: .bottom, spacing: 1.5) {
              if let recruited = bars[i].recruited { bar(recruited / most, room.size.height, look.series(0)) }
              bar(bars[i].value / most, room.size.height, look.series(1))
            }
            .opacity(now ? 1 : 0.5)
            .frame(maxHeight: .infinity, alignment: .bottom)
          }
          Text(bars[i].label).font(.system(size: words ? 9.5 : 8, weight: now ? .semibold : .regular))
            .foregroundColor(now ? look.ink : look.soft)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bars[i].label), \(bars[i].recruited.map { "\(Int($0)) recruited, " } ?? "")\(Int(bars[i].value)) succeeded")
      }
    }
  }

  private func bar(_ share: Double, _ height: CGFloat, _ colour: Color) -> some View {
    RoundedRectangle(cornerRadius: 2).fill(colour).frame(height: share == 0 ? 0 : max(2.5, height * share))
  }
}

struct InboxFace: View {
  let card: InboxCount?
  let signedIn: Bool
  let wide: Bool
  let look: WidgetLook

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 5) {
        Image(systemName: "tray.fill").foregroundColor(look.full ? look.series(0) : look.ink)
        Text("MFC · My Inbox").foregroundColor(look.soft)
        Spacer(minLength: 0)
        if wide { Image(systemName: "arrow.up.right").foregroundColor(look.soft) }
      }.font(.system(size: 13, weight: .semibold))
      Spacer(minLength: 2)
      Text(card.map { String($0.open) } ?? "—")
        .font(.system(size: wide ? 46 : 38, weight: .bold).monospacedDigit()).foregroundColor(look.full ? look.series(0) : look.ink)
        .privacySensitive()
      Text("Open conversations").font(.system(size: wide ? 16 : 12, weight: .semibold)).foregroundColor(look.ink)
      Spacer(minLength: 2)
      Group {
        if let card = card {
          Text("Updated \(card.updated, style: .time)")
        } else {
          Text(signedIn ? "Open MFC to refresh" : "Open Foorsa CRM to sign in").lineLimit(2)
        }
      }.font(.system(size: 11)).foregroundColor(look.soft)
    }
    .lineLimit(1).minimumScaleFactor(0.75)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}
