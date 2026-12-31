import AppIntents
import SwiftUI
import WidgetKit

/// The widgets of SPEC 5.32. Amounts are `privacySensitive`, so iOS can hide
/// them on a locked phone.

private let blue = Color(red: 0x5A / 255, green: 0xA9 / 255, blue: 0xF5 / 255)
private let red = Color(red: 0xE8 / 255, green: 0x73 / 255, blue: 0x7A / 255)
private let budgetLink = "paisa://budget"

private func shortDate(_ date: Date) -> String {
  let formatter = DateFormatter()
  formatter.locale = Locale(identifier: "en_US_POSIX")
  formatter.dateFormat = "d MMM"
  return formatter.string(from: date)
}

private func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }

/// '₹9.8k' or '₹28k', to fit the round one. Rounded down, as this is money to spend.
private func moneyCompact(_ paise: Int) -> String {
  for (unit, size) in [("Cr", 1_000_000_000), ("L", 10_000_000), ("k", 100_000)]
  where paise >= size {
    let tenths = paise / (size / 10)
    return "₹\(tenths / 10)" + (tenths % 10 == 0 || tenths >= 100 ? "" : ".\(tenths % 10)") + unit
  }
  return "₹\(paise / 100)"
}

extension Plan {
  /// Why there is no safe to spend, before the period's end.
  fileprivate var whyNoSafe: String {
    salaryPaise == nil
      ? "This account has no salary, so no safe to spend"
      : "Open Paisa to add a bill, a trip or a goal"
  }
}

/// The dark card of the older widgets, with what to say when there is no plan.
private struct PlanCard<Content: View>: View {
  let entry: PlanEntry
  let link: String
  @ViewBuilder let content: (Plan) -> Content

  var body: some View {
    Group {
      if let plan = entry.plan {
        if plan.isOver(on: entry.date) {
          Message("Open Paisa for the new month")
        } else {
          content(plan).padding(5)
        }
      } else {
        Message("Open Paisa")
      }
    }
    .darkCard(link: link)
  }
}

private struct Message: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(.caption).foregroundStyle(.secondary)
      .multilineTextAlignment(.center).padding()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// One line. An amount shrinks rather than being cut; a name stays readable.
private struct Line: View {
  let text: String
  var font = Font.caption
  var color = Color.secondary
  var isAmount = false

  var body: some View {
    Text(text).font(font).foregroundStyle(color)
      .lineLimit(1).minimumScaleFactor(isAmount ? 0.5 : 0.8)
      .privacySensitive(isAmount)
  }
}

// MARK: - Safe to spend

private struct SafeTile: View {
  let safe: Safe
  let end: Date

  var body: some View {
    Tile {
      VStack(alignment: .leading, spacing: 3) {
        // Not secondary here and below, which is too faint on the blue.
        Line(text: "Safe to spend", color: .white.opacity(0.8))
        Spacer(minLength: 0)
        if let aDay = safe.aDay {
          Line(
            text: moneyShort(safe.safe), font: .title2.weight(.bold), color: .white, isAmount: true)
          Line(
            text: "\(moneyShort(aDay)) a day", font: .subheadline, color: .white, isAmount: true)
        } else {
          Line(
            text: "Short by \(moneyShort(-safe.safe))", font: .title3.weight(.bold), color: red,
            isAmount: true)
        }
        Line(text: "\(days(safe.days)) to \(shortDate(end))", color: .white.opacity(0.8))
      }
      .padding(14)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(alignment: .bottom) {
        GeometryReader { size in
          Rectangle().fill(blue.opacity(0.35))
            .frame(height: size.size.height * safe.level)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .privacySensitive()
        .accessibilityHidden(true)
      }
      .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
  }
}

private struct SafeView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PlanEntry

  var body: some View {
    PlanCard(entry: entry, link: budgetLink) { plan in
      if let safe = plan.safe(on: entry.date, ticks: entry.ticks) {
        HStack(spacing: 5) {
          SafeTile(safe: safe, end: plan.periodEnd)
          if family == .systemMedium {
            VStack(spacing: 5) {
              Tile {
                VStack(alignment: .leading, spacing: 3) {
                  Line(text: "Set aside")
                  Line(
                    text: moneyShort(safe.setAside), font: .headline, color: .white, isAmount: true)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
              }
              ActionTile(url: "paisa://add", label: "Add expense") {
                Label("Add expense", systemImage: "plus")
                  .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
              }
            }
          }
        }
      } else {
        Message(plan.whyNoSafe)
      }
    }
  }
}

// MARK: - Coming up

private struct CircleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
      .foregroundStyle(configuration.isOn ? accent : .white.opacity(0.7))
      .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
  }
}

private struct BillRow: View {
  let bill: Plan.Bill
  let today: Date
  let isTicked: Bool
  let hasCircle: Bool

  private var due: (text: String, late: Bool) {
    switch daysBetween(today, bill.dueOn) {
    case ..<0: ("Overdue, \(shortDate(bill.dueOn))", true)
    case 0: ("Today", false)
    default: (shortDate(bill.dueOn), false)
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Group {
        if hasCircle {
          // One toggle for both states, as iOS ticks it before the intent has run.
          Toggle(isOn: isTicked, intent: TickBillIntent(bill.key)) { EmptyView() }
            .toggleStyle(CircleStyle())
            .disabled(isTicked)
            .accessibilityLabel(isTicked ? "\(bill.name) is paid" : "Mark \(bill.name) as paid")
        } else {
          Image(systemName: "calendar").foregroundStyle(.secondary).accessibilityHidden(true)
        }
      }
      .font(.title3)
      .frame(width: 40)
      Text(bill.emoji).font(.callout).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
        Line(text: bill.name, font: .footnote.weight(.semibold), color: .white)
        Line(
          text: isTicked ? "Paid" : due.text, font: .caption2,
          color: due.late && !isTicked ? red : .secondary)
      }
      Spacer(minLength: 4)
      Line(
        text: moneyShort(bill.amountPaise), font: .footnote.weight(.semibold),
        color: isTicked ? .secondary : .white, isAmount: true)
    }
    .frame(maxHeight: .infinity)
  }
}

private struct BillsView: View {
  let entry: PlanEntry

  var body: some View {
    PlanCard(entry: entry, link: budgetLink) { plan in
      let bills = plan.comingUp(on: entry.date, ticks: entry.ticks)
      let end = shortDate(plan.periodEnd)
      Tile {
        if bills.isEmpty {
          Message("No bills to pay before \(end)")
        } else {
          VStack(spacing: 0) {
            HStack {
              Line(text: "Coming up")
              Spacer(minLength: 8)
              Line(
                text: "\(moneyShort(plan.dueSum(ticks: entry.ticks))) before \(end)",
                isAmount: true)
            }
            .padding(.leading, 12)
            .padding(.bottom, 2)
            ForEach(bills, id: \.key) { bill in
              BillRow(
                bill: bill, today: entry.date, isTicked: entry.ticks[bill.key] != nil,
                hasCircle: plan.isInPeriod(bill))
            }
          }
          .frame(maxHeight: .infinity, alignment: .top)
          .padding(.trailing, 14)
          .padding(.vertical, 10)
        }
      }
    }
  }
}

// MARK: - Trip

/// What was left at the end of each day, and a dashed line at an even pace.
private struct LeftLine: View {
  let trip: Plan.Trip
  let day: Date

  var body: some View {
    let values = trip.line(on: day)
    let top = max(values.max() ?? 0, 1)
    let bottom = min(values.min() ?? 0, 0)
    GeometryReader { size in
      let point = { (i: Int, paise: Int) in
        CGPoint(
          x: size.size.width * CGFloat(i) / CGFloat(trip.length),
          y: size.size.height * CGFloat(top - paise) / CGFloat(top - bottom))
      }
      Path { path in
        path.move(to: point(0, trip.pace(0)))
        path.addLine(to: point(trip.length, 0))
      }
      .stroke(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
      Path { path in
        path.addLines(values.enumerated().map { point($0.offset, $0.element) })
      }
      .stroke(
        (values.last ?? 0) < 0 ? red : accent,
        style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }
    .privacySensitive()
    .accessibilityHidden(true)
  }
}

private struct TripView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PlanEntry

  private func against(_ ahead: Int) -> (String, Color) {
    ahead == 0
      ? ("On plan", .white)
      : ahead > 0
        ? ("\(moneyShort(ahead)) better than plan", accent)
        : ("\(moneyShort(-ahead)) over plan", red)
  }

  var body: some View {
    PlanCard(entry: entry, link: budgetLink) { plan in
      if let trip = plan.trip(on: entry.date) {
        let day = entry.date
        let ahead = trip.aheadOfPace(on: day)
        HStack(spacing: 5) {
          Tile {
            VStack(alignment: .leading, spacing: 3) {
              Line(text: "\(trip.emoji) \(trip.name)")
              Line(
                text: trip.leftPaise < 0
                  ? "\(moneyShort(-trip.leftPaise)) over" : "\(moneyShort(trip.leftPaise)) left",
                font: .headline, color: trip.leftPaise < 0 ? red : .white, isAmount: true)
              if let aDay = trip.aDay(on: day) {
                Line(text: "\(moneyShort(aDay)) a day", color: .white, isAmount: true)
              }
              Line(
                text: ahead == nil
                  ? "\(days(trip.daysToGo(on: day))) to go"
                  : "Day \(trip.dayNumber(on: day)) of \(trip.length)")
              Spacer(minLength: 0)
              if family == .systemSmall, ahead != nil {
                LeftLine(trip: trip, day: day).frame(maxHeight: 44)
              }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          }
          if family == .systemMedium {
            Tile {
              VStack(alignment: .leading, spacing: 8) {
                if let ahead {
                  let (text, color) = against(ahead)
                  Line(text: text, color: color, isAmount: true)
                  LeftLine(trip: trip, day: day)
                } else {
                  Line(text: "\(shortDate(trip.startsOn)) to \(shortDate(trip.endsOn))")
                  Line(
                    text: "Budget \(moneyShort(trip.budgetPaise))", font: .headline, color: .white,
                    isAmount: true)
                }
              }
              .padding(14)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
          }
        }
      } else {
        Message("No trip coming up. Open Paisa to plan one")
      }
    }
  }
}

// MARK: - Goal

private struct GoalView: View {
  let entry: PlanEntry

  var body: some View {
    PlanCard(entry: entry, link: budgetLink) { plan in
      if let goal = plan.goal {
        Tile {
          VStack(spacing: 3) {
            ZStack {
              Circle().stroke(.white.opacity(0.15), lineWidth: 7)
              Circle().trim(from: 0, to: Double(goal.percent) / 100)
                .stroke(accent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
              VStack(spacing: 0) {
                Text(goal.emoji).font(.callout).accessibilityHidden(true)
                Line(
                  text: "\(goal.percent)%", font: .caption.weight(.semibold), color: .white,
                  isAmount: true)
              }
              .padding(8)
            }
            .privacySensitive()
            .padding(.bottom, 4)
            Line(text: goal.name, font: .footnote.weight(.semibold), color: .white)
            Line(
              text: goal.percent == 100
                ? "Reached" : "\(moneyShort(goal.savedPaise)) of \(moneyShort(goal.targetPaise))",
              isAmount: true)
          }
          .padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        Message("No goal yet. Open Paisa to add one")
      }
    }
  }
}

// MARK: - Waiting list

private struct WishView: View {
  let entry: PlanEntry

  private func when(_ askOn: Date?) -> String {
    guard let askOn else { return "Not checked yet" }
    let left = daysBetween(entry.date, askOn)
    return left > 0 ? "\(days(left)) to go" : "Time to decide"
  }

  var body: some View {
    PlanCard(
      entry: entry, link: entry.plan?.wish.map { "paisa://buy?id=\($0.id)" } ?? "paisa://buy"
    ) { plan in
      if let wish = plan.wish {
        Tile {
          VStack(alignment: .leading, spacing: 3) {
            Text(wish.emoji).font(.title2).accessibilityHidden(true)
            Spacer(minLength: 0)
            Text(wish.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
              .lineLimit(2).minimumScaleFactor(0.8)
            Line(
              text: wish.pricePaise == 0 ? "No price" : moneyShort(wish.pricePaise),
              font: .subheadline, color: .white, isAmount: true)
            Line(text: when(wish.askOn))
          }
          .padding(14)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
      } else {
        Message("Nothing on your waiting list. Open Paisa to check something")
      }
    }
  }
}

// MARK: - Lock screen

private struct LockView: View {
  @Environment(\.widgetFamily) private var family
  let entry: PlanEntry

  private var safe: Safe? { entry.plan?.safe(on: entry.date, ticks: entry.ticks) }

  private var missing: String {
    guard let plan = entry.plan else { return "Open Paisa" }
    return plan.isOver(on: entry.date) ? "Open Paisa for the new month" : plan.whyNoSafe
  }

  /// The next one not ticked.
  private var nextBill: Plan.Bill? {
    entry.plan?.bills.first { entry.ticks[$0.key] == nil }
  }

  var body: some View {
    Group {
      switch family {
      case .accessoryInline:
        if let safe {
          Text(
            safe.aDay.map { "\(moneyShort($0)) a day" } ?? "Short by \(moneyShort(-safe.safe))"
          ).privacySensitive()
        } else {
          Text("Open Paisa")
        }
      case .accessoryCircular:
        if let safe {
          Gauge(value: safe.level) {
            Text("Safe to spend")
          } currentValueLabel: {
            Text(safe.aDay == nil ? "Short" : moneyCompact(safe.safe))
              .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.5)
          }
          .gaugeStyle(.accessoryCircularCapacity)
          .privacySensitive()
        } else {
          ZStack {
            AccessoryWidgetBackground()
            Text("Open Paisa").font(.caption2).multilineTextAlignment(.center)
              .minimumScaleFactor(0.7).padding(4)
          }
        }
      default:
        VStack(alignment: .leading, spacing: 0) {
          Text("Safe to spend").font(.caption).widgetAccentable()
          if let safe {
            Line(
              text: safe.aDay == nil
                ? "Short by \(moneyShort(-safe.safe))" : moneyShort(safe.safe),
              font: .headline, color: .primary, isAmount: true)
            if let nextBill {
              HStack(spacing: 4) {
                Line(text: nextBill.name)
                Line(
                  text: "\(moneyShort(nextBill.amountPaise)), \(shortDate(nextBill.dueOn))",
                  isAmount: true
                ).layoutPriority(1)
              }
            }
          } else {
            Text(missing).font(.caption2).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .containerBackground(.clear, for: .widget)
    .widgetURL(URL(string: budgetLink))
  }
}

// MARK: - Widgets

struct PaisaSafeWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaSafeWidget", provider: PlanProvider()) { SafeView(entry: $0) }
      .configurationDisplayName("Safe to spend")
      .description("What is left after bills, trips and goals, and how much that is a day.")
      .contentMarginsDisabled()
      .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct PaisaBillsWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaBillsWidget", provider: PlanProvider()) { BillsView(entry: $0) }
      .configurationDisplayName("Coming up")
      .description("Your next three bills. Tap a circle once you have paid.")
      .contentMarginsDisabled()
      .supportedFamilies([.systemMedium])
  }
}

struct PaisaTripWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaTripWidget", provider: PlanProvider()) { TripView(entry: $0) }
      .configurationDisplayName("Trip")
      .description("What is left of the trip you are on, or the next one.")
      .contentMarginsDisabled()
      .supportedFamilies([.systemSmall, .systemMedium])
  }
}

struct PaisaGoalWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaGoalWidget", provider: PlanProvider()) { GoalView(entry: $0) }
      .configurationDisplayName("Goal")
      .description("How far the goal closest to its target is.")
      .contentMarginsDisabled()
      .supportedFamilies([.systemSmall])
  }
}

struct PaisaWishWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaWishWidget", provider: PlanProvider()) { WishView(entry: $0) }
      .configurationDisplayName("Waiting list")
      .description("What Paisa asks you about next.")
      .contentMarginsDisabled()
      .supportedFamilies([.systemSmall])
  }
}

struct PaisaLockWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PaisaLockWidget", provider: PlanProvider()) { LockView(entry: $0) }
      .configurationDisplayName("Safe to spend")
      .description("Safe to spend on the lock screen.")
      .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
  }
}
