import SwiftUI

/// How the CEO's widget looks: white, or black, and no colour at all (the owner: "glass, black or white", never the
/// navy). On a clear or tinted home screen the phone takes the ground away and draws its own glass.
/// Apart from WidgetKit, so that CI draws it to a picture (scripts/crm_widget_pictures.swift).
struct CeoLook {
  let dark: Bool
  /// False on a tinted or clear home screen.
  var full = true

  var ground: Color { dark ? .black : .white }
  var ink: Color { !full || dark ? .white : .black }
  var soft: Color { !full ? .white.opacity(0.7) : dark ? Color(white: 0.62) : Color(red: 0.43, green: 0.43, blue: 0.45) }
  var line: Color { !full || dark ? .white.opacity(0.2) : .black.opacity(0.12) }
  var fill: Color { !full || dark ? .white.opacity(0.16) : .black.opacity(0.06) }
  /// The choice that is on: ink, with the ground's colour on it. With one colour alone, only a stronger glass.
  var on: Color { full ? ink : .white.opacity(0.34) }
  var onWords: Color { full ? ground : .white }
}

enum CeoSize { case small, medium, large }

/// `choice` wraps one of the five choices so that a touch picks it; a picture leaves it as it is.
@available(iOS 16.0, *)
struct CeoFace<Choice: View>: View {
  let figures: CeoFigures?
  let range: String
  /// Nil while there are figures.
  let message: String?
  let size: CeoSize
  let look: CeoLook
  /// False with his own dates or one fixed choice: there is nothing to pick on the widget.
  let picks: Bool
  let now: Date
  @ViewBuilder let choice: (String, AnyView) -> Choice

  var body: some View {
    Group {
      if range == CeoRange.months, let figures = figures, let months = figures.months {
        recap(figures, months)
      } else if let figures = figures, let card = figures.card(range) {
        switch size {
        case .small: small(figures, card)
        case .medium: medium(figures, card)
        case .large:
          // The largest widget of a small phone is 324 points high: one line of names, then one person fewer.
          ViewThatFits(in: .vertical) {
            large(figures, card, people: 6, lines: 2)
            large(figures, card, people: 6, lines: 1)
            large(figures, card, people: 5, lines: 1)
          }
        }
      } else {
        VStack(alignment: .leading, spacing: 3) {
          Text("Foorsa CRM Pulse").font(.system(size: 15, weight: .semibold)).foregroundColor(look.ink)
          Text(message ?? "Reading the CRM").font(.system(size: 12)).foregroundColor(look.soft).lineLimit(4)
        }
      }
    }
    .lineLimit(1).minimumScaleFactor(0.7)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  /// The last months side by side: the students recruited, by March, September and old, then everything else there is room for.
  @ViewBuilder private func recap(_ figures: CeoFigures, _ months: CeoFigures.Months) -> some View {
    switch size {
    case .small:
      VStack(alignment: .leading, spacing: 0) {
        pill("Months", fixed: "Monthly recap")
        Spacer(minLength: 3)
        table(months, Array(months.rows.prefix(5)), last: 2, width: 34, size: 11.5)
      }
    case .medium:
      ViewThatFits(in: .vertical) {
        short(months, 12.5)
        short(months, 11.5)
        short(months, 10.5)
      }
    case .large:
      ViewThatFits(in: .vertical) {
        whole(figures, months, months.rows, 12.5)
        whole(figures, months, months.rows, 11.5)
        // On a small phone, without the leads' own channels.
        whole(figures, months, months.rows.indices.filter { $0 < 5 || months.rows[$0].part != true }.map { months.rows[$0] }, 11)
      }
    }
  }

  private func short(_ months: CeoFigures.Months, _ size: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      choices("Monthly recap", 23)
      Spacer(minLength: 3)
      table(months, Array(months.rows.prefix(5)), last: 4, width: 50, size: size)
    }
  }

  private func whole(_ figures: CeoFigures, _ months: CeoFigures.Months, _ rows: [CeoFigures.MonthRow], _ size: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Monthly recap").font(.system(size: 20, weight: .bold)).tracking(-0.4).foregroundColor(look.ink)
      Text("\(months.title) · \(stamp(figures))").font(.system(size: 11)).foregroundColor(look.soft)
      Spacer(minLength: 5)
      choices("Monthly recap", 27)
      Spacer(minLength: 5)
      table(months, rows, last: 4, width: 50, size: size)
    }
  }

  private func table(_ months: CeoFigures.Months, _ rows: [CeoFigures.MonthRow], last: Int, width: CGFloat, size: CGFloat) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        ForEach(Array(months.labels.suffix(last).enumerated()), id: \.offset) { month in Text(month.element).frame(width: width, alignment: .trailing) }
      }
      .font(.system(size: size - 1.5, weight: .medium)).foregroundColor(look.soft).padding(.bottom, 1)
      ForEach(rows.indices, id: \.self) { i in
        let row = rows[i], part = row.part == true
        // A line after the parts of a total.
        if i > 0, !part, rows[i - 1].part == true || rows[i - 1].strong == true { Rectangle().fill(look.line).frame(height: 0.5).padding(.vertical, 1.5) }
        HStack(spacing: 0) {
          Text(row.label).fontWeight(row.strong == true ? .semibold : .regular).foregroundColor(row.strong == true ? look.ink : look.soft)
            .padding(.leading, part ? 8 : 0).frame(maxWidth: .infinity, alignment: .leading)
          ForEach(Array(row.values.suffix(last).enumerated()), id: \.offset) { month in
            Text(month.element).fontWeight(row.strong == true ? .semibold : .medium).monospacedDigit().foregroundColor(look.ink).frame(width: width, alignment: .trailing)
          }
        }
        .font(.system(size: size))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label): " + zip(months.labels, row.values).suffix(last).map { "\($0) \($1)" }.joined(separator: ", "))
      }
    }
  }

  /// The small widget's one button: a touch goes to the next choice.
  @ViewBuilder private func pill(_ words: String, fixed: String) -> some View {
    if picks {
      choice(next, AnyView(HStack(spacing: 4) {
        Text(words).font(.system(size: 12, weight: .semibold))
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold))
      }
      .foregroundColor(look.ink).padding(.horizontal, 9).frame(height: 24).background(Capsule().fill(look.fill))))
    } else {
      Text(fixed).font(.system(size: 12, weight: .semibold)).foregroundColor(look.ink)
    }
  }

  private func small(_ figures: CeoFigures, _ card: CeoFigures.Card) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      pill(card.title, fixed: card.days)
      Spacer(minLength: 2)
      Text(card.leads).font(.system(size: 34, weight: .bold).monospacedDigit()).tracking(-1).foregroundColor(look.ink)
      Text("leads · \(stamp(figures))").font(.system(size: 11)).foregroundColor(look.soft)
      Spacer(minLength: 4)
      ForEach(card.teams.indices, id: \.self) { i in row(card.teams[i].label, card.teams[i].value, 11.5) }
      if let visits = card.facts.first { row(visits.label, visits.value, 11.5) }
    }
  }

  private func medium(_ figures: CeoFigures, _ card: CeoFigures.Card) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 10) {
        head(figures, card, 30)
        Bars(bars: figures.bars, lit: figures.lit(range), look: look).frame(width: 92, height: 44)
      }
      Spacer(minLength: 5)
      choices(card.title, 23)
      Spacer(minLength: 5)
      HStack(alignment: .top, spacing: 4) {
        ForEach(card.teams.indices, id: \.self) { i in cell(card.teams[i].label, card.teams[i].value) }
        ForEach(card.facts.indices, id: \.self) { i in cell(card.facts[i].label, card.facts[i].value) }
      }
      Spacer(minLength: 3)
      absent(card, card.absent.short, 1)
    }
  }

  private func large(_ figures: CeoFigures, _ card: CeoFigures.Card, people: Int, lines: Int) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 10) {
        head(figures, card, 34)
        Bars(bars: figures.bars, lit: figures.lit(range), look: look).frame(width: 104, height: 50)
      }
      Spacer(minLength: 6)
      choices(card.title, 27)
      Spacer(minLength: 8)
      HStack(alignment: .top, spacing: 4) { ForEach(card.channels.indices, id: \.self) { i in cell(card.channels[i].label, card.channels[i].value) } }
      gap
      HStack(alignment: .top, spacing: 4) { ForEach(card.facts.indices, id: \.self) { i in cell(card.facts[i].label, card.facts[i].value) } }
      gap
      HStack(alignment: .top, spacing: 18) {
        ForEach(card.teams.indices, id: \.self) { i in
          VStack(alignment: .leading, spacing: 1.5) {
            HStack(spacing: 4) {
              Text(card.teams[i].label).foregroundColor(look.ink)
              Spacer(minLength: 2)
              Text(card.teams[i].value).monospacedDigit().foregroundColor(look.ink)
            }
            .font(.system(size: 13, weight: .semibold))
            ForEach(shown(card.teams[i].people, people), id: \.self) { j in row(card.teams[i].people[j].label, card.teams[i].people[j].value, 11.5) }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
        }
      }
      .privacySensitive()
      gap
      absent(card, lines == 1 ? card.absent.short : card.absent.value, lines)
    }
  }

  /// Of a team with more people than there is room for, the last place is its slowest.
  private func shown(_ people: [CeoFigures.Figure], _ most: Int) -> [Int] {
    guard people.count > most else { return Array(people.indices) }
    return Array(0..<(most - 1)) + [max(people.lastIndex { $0.value != "–" } ?? 0, most - 1)]
  }

  private func head(_ figures: CeoFigures, _ card: CeoFigures.Card, _ size: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(card.leads).font(.system(size: size, weight: .bold).monospacedDigit()).tracking(-1).foregroundColor(look.ink)
        Text("leads").font(.system(size: 14)).foregroundColor(look.soft)
      }
      Text("\(card.days) · \(stamp(figures))").font(.system(size: 11)).foregroundColor(look.soft)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func choices(_ title: String, _ height: CGFloat) -> some View {
    if picks {
      HStack(spacing: 3) {
        ForEach(CeoRange.all.indices, id: \.self) { i in
          let on = CeoRange.all[i].0 == range
          choice(CeoRange.all[i].0, AnyView(
            Text(CeoRange.all[i].1).font(.system(size: 11.5, weight: .semibold)).foregroundColor(on ? look.onWords : look.ink)
              .padding(.horizontal, 3).frame(maxWidth: .infinity).frame(height: height).background(Capsule().fill(on ? look.on : look.fill))))
        }
      }
    } else {
      Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(look.ink)
        .frame(maxWidth: .infinity).frame(height: height).background(Capsule().fill(look.fill))
    }
  }

  private var next: String {
    let i = CeoRange.all.firstIndex { $0.0 == range } ?? -1
    return CeoRange.all[(i + 1) % CeoRange.all.count].0
  }

  /// When the CRM counted: the time today, the day before that.
  private func stamp(_ figures: CeoFigures) -> String {
    let words = DateFormatter()
    words.locale = Locale(identifier: "en_GB")
    words.dateFormat = Calendar.current.isDate(figures.counted, inSameDayAs: now) ? "HH:mm" : "d MMM, HH:mm"
    return "at \(words.string(from: figures.counted))"
  }

  private var gap: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 3)
      Rectangle().fill(look.line).frame(height: 0.5)
      Spacer(minLength: 3)
    }
  }

  private func cell(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundColor(look.ink)
      Text(label).font(.system(size: 10)).foregroundColor(look.soft)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore).accessibilityLabel("\(label), \(value)")
  }

  private func row(_ label: String, _ value: String, _ size: CGFloat) -> some View {
    HStack(spacing: 4) {
      Text(label).foregroundColor(look.soft)
      Spacer(minLength: 2)
      Text(value).fontWeight(.medium).monospacedDigit().foregroundColor(look.ink)
    }
    .font(.system(size: size))
    .accessibilityElement(children: .combine)
  }

  private func absent(_ card: CeoFigures.Card, _ names: String, _ lines: Int) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(card.absent.label).foregroundColor(look.soft).fixedSize()
      Text(names).fontWeight(.medium).foregroundColor(look.ink).lineLimit(lines).privacySensitive()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.system(size: 12))
  }
}

/// New leads of the last eight days, today last: the days on the card in ink, the others pale.
private struct Bars: View {
  let bars: [CeoFigures.Bar]
  let lit: [Bool]
  let look: CeoLook

  var body: some View {
    let most = max(bars.map(\.value).max() ?? 0, 1)
    HStack(alignment: .bottom, spacing: 4) {
      ForEach(bars.indices, id: \.self) { i in
        VStack(spacing: 2) {
          GeometryReader { room in
            RoundedRectangle(cornerRadius: 2).fill(look.ink.opacity(lit[i] ? 1 : 0.25))
              .frame(height: max(2, room.size.height * bars[i].value / most))
              .frame(maxHeight: .infinity, alignment: .bottom)
          }
          Text(bars[i].label).font(.system(size: 8, weight: lit[i] ? .semibold : .regular)).foregroundColor(lit[i] ? look.ink : look.soft)
        }
        .frame(maxWidth: .infinity)
      }
    }
    .accessibilityElement(children: .ignore).accessibilityLabel("New leads of the last eight days")
  }
}
