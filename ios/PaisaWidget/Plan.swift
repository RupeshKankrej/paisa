import AppIntents
import WidgetKit

/// The SPEC 5.32 part of widget_summary.json, and what changes in it by the day.
/// Read apart from `Summary`, so that nothing in it can blank the four older widgets.
struct Plan: Decodable {
  struct Change: Decodable {
    let from: Date
    let setAsidePaise: Int?
  }

  struct Bill: Decodable {
    let id: Int
    let name: String
    let emoji: String
    let amountPaise: Int
    let dueOn: Date
    let dueMonth: String

    var key: Inbox.BillMonth { .init(bill: id, month: dueMonth) }
  }

  struct Trip: Decodable {
    let name: String
    let emoji: String
    let startsOn: Date
    /// Its last day.
    let endsOn: Date
    let budgetPaise: Int
    let leftPaise: Int
    /// When it began, then at the end of each of its days.
    let leftByDayPaise: [Int]
  }

  struct Goal: Decodable {
    let name: String
    let emoji: String
    let savedPaise: Int
    let targetPaise: Int
  }

  struct Wish: Decodable {
    let id: Int
    let name: String
    let emoji: String
    let pricePaise: Int
    let askOn: Date?
  }

  /// The first day of the next period, from which no amount here is right.
  let periodEnd: Date
  let salaryPaise: Int?
  let safePaise: Int?
  let setAsidePaise: Int?
  let setAsideChanges: [Change]
  let bills: [Bill]
  let trips: [Trip]
  /// Missing from a file Phase 28 wrote.
  let goal: Goal?
  let wish: Wish?

  /// Nil for a file an older app wrote.
  static func read(_ data: Data) -> Plan? {
    let days = DateFormatter()
    days.locale = Locale(identifier: "en_US_POSIX")
    days.dateFormat = "yyyy-MM-dd"
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .formatted(days)
    return try? decoder.decode(Plan.self, from: data)
  }

  static func load() -> Plan? {
    guard
      let url = try? Inbox.url().deletingLastPathComponent()
        .appendingPathComponent("widget_summary.json"),
      let data = try? Data(contentsOf: url)
    else { return nil }
    return read(data)
  }
}

private let calendar = Calendar(identifier: .gregorian)

func daysBetween(_ from: Date, _ to: Date) -> Int {
  calendar.dateComponents(
    [.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)
  ).day ?? 0
}

/// Swift twin of SafeToSpend in safe_to_spend.dart.
struct Safe: Equatable {
  let left: Int
  let setAside: Int
  /// Today included.
  let days: Int

  var safe: Int { left - setAside }

  /// Rounded down to a whole rupee; nil when short.
  var aDay: Int? { safe < 0 ? nil : safe / (days * 100) * 100 }

  /// How much of what is left is safe, from 0 to 1.
  var level: Double { left > 0 ? max(0, Double(safe) / Double(left)) : 0 }
}

/// Bills ticked on a widget that the app has not read yet, and when.
typealias Ticks = [Inbox.BillMonth: Date]

extension Plan {
  func isOver(on day: Date) -> Bool { daysBetween(day, periodEnd) <= 0 }

  private var billsOfPeriod: [Bill] { bills.filter(isInPeriod) }

  /// Only these have a circle, as on the Plan page.
  func isInPeriod(_ bill: Bill) -> Bool { bill.dueOn < periodEnd }

  /// Nil without a salary, with nothing planned, and once the period is over.
  func safe(on day: Date, ticks: Ticks = [:]) -> Safe? {
    guard !isOver(on: day), let safePaise, let now = setAsidePaise else { return nil }
    let change = setAsideChanges.last { daysBetween($0.from, day) >= 0 }
    guard let aside = change == nil ? now : change?.setAsidePaise else { return nil }
    // A ticked bill is spent, and no longer set aside.
    let paid = billsOfPeriod.filter { ticks[$0.key] != nil }.reduce(0) { $0 + $1.amountPaise }
    return Safe(
      left: safePaise + now - paid, setAside: aside - paid, days: daysBetween(day, periodEnd))
  }

  /// A ticked bill stays for the rest of its day, then makes room for the next.
  func comingUp(on day: Date, ticks: Ticks = [:]) -> [Bill] {
    Array(
      bills.filter { bill in ticks[bill.key].map { daysBetween($0, day) <= 0 } ?? true }
        .prefix(3))
  }

  /// What is still to pay before the next period.
  func dueSum(ticks: Ticks = [:]) -> Int {
    billsOfPeriod.filter { ticks[$0.key] == nil }.reduce(0) { $0 + $1.amountPaise }
  }

  /// The one that runs, else the next one. They come by their first day.
  func trip(on day: Date) -> Trip? {
    trips.first { $0.isRunning(on: day) } ?? trips.first { $0.daysToGo(on: day) > 0 }
  }
}

/// Swift twin of EventPlan in events.dart.
extension Plan.Trip {
  var length: Int { daysBetween(startsOn, endsOn) + 1 }
  func daysToGo(on day: Date) -> Int { daysBetween(day, startsOn) }
  /// 1 on its first day.
  func dayNumber(on day: Date) -> Int { 1 - daysToGo(on: day) }
  func isRunning(on day: Date) -> Bool { (1...length).contains(dayNumber(on: day)) }

  /// While it runs, rounded down to a whole rupee; nil once over budget.
  func aDay(on day: Date) -> Int? {
    guard isRunning(on: day), leftPaise >= 0 else { return nil }
    return leftPaise / ((daysBetween(day, endsOn) + 1) * 100) * 100
  }

  /// Up to the end of [day].
  func line(on day: Date) -> [Int] { Array(leftByDayPaise.prefix(max(0, dayNumber(on: day)) + 1)) }

  /// What should be left at the end of day [n] at an even pace.
  func pace(_ n: Int) -> Int {
    let first = max(0, leftByDayPaise.first ?? 0)
    let to = length - n
    return first / length * to + first % length * to / length
  }

  /// Above zero when more is left than at an even pace; nil unless it runs.
  func aheadOfPace(on day: Date) -> Int? {
    guard isRunning(on: day), let now = line(on: day).last else { return nil }
    return now - pace(dayNumber(on: day))
  }
}

/// Swift twin of GoalPlan in goals.dart.
extension Plan.Goal {
  /// From 0 to 100, rounded down, so 100 is only for a goal that is reached.
  var percent: Int {
    savedPaise <= 0 ? 0 : savedPaise >= targetPaise ? 100 : savedPaise * 100 / targetPaise
  }
}

// MARK: - Timeline

struct PlanEntry: TimelineEntry {
  let date: Date
  let plan: Plan?
  var ticks: Ticks = [:]

  /// One for now and one for each midnight up to the period's end, whose entry
  /// says to open Paisa and stays.
  static func all(from now: Date, plan: Plan?, ticks: Ticks) -> [PlanEntry] {
    let days = plan.map { max(0, daysBetween(now, $0.periodEnd)) } ?? 0
    let midnight = calendar.startOfDay(for: now)
    let nights = (0..<days).compactMap {
      calendar.date(byAdding: .day, value: $0 + 1, to: midnight)
    }
    return ([now] + nights).map { PlanEntry(date: $0, plan: plan, ticks: ticks) }
  }
}

struct PlanProvider: TimelineProvider {
  func placeholder(in context: Context) -> PlanEntry { PlanEntry(date: Date(), plan: .sample) }

  func getSnapshot(in context: Context, completion: @escaping (PlanEntry) -> Void) {
    completion(PlanEntry(date: Date(), plan: Plan.load() ?? .sample, ticks: Self.ticks()))
  }

  // The app asks for a reload after every change, and a tick does too.
  func getTimeline(in context: Context, completion: @escaping (Timeline<PlanEntry>) -> Void) {
    completion(
      Timeline(
        entries: PlanEntry.all(from: Date(), plan: Plan.load(), ticks: Self.ticks()),
        policy: .never))
  }

  private static func ticks() -> Ticks {
    (try? Inbox.url()).map { Inbox.pendingBills(at: $0) } ?? [:]
  }
}

// MARK: - Intent

/// The circle on Coming up (SPEC 5.32). Writes one inbox line; the app adds the
/// expense when it is next opened. Until then the line itself is the tick.
struct TickBillIntent: AppIntent {
  static let title: LocalizedStringResource = "Mark a bill as paid"
  static let isDiscoverable = false

  @Parameter(title: "Bill") var bill: Int
  @Parameter(title: "Month") var month: String

  init() {}

  init(_ key: Inbox.BillMonth) {
    bill = key.bill
    month = key.month
  }

  func perform() async throws -> some IntentResult {
    try Inbox.appendBillPaid(.init(bill: bill, month: month), to: Inbox.url())
    // The others that show it; iOS reloads Coming up itself.
    for kind in ["PaisaSafeWidget", "PaisaLockWidget"] {
      WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
    return .result()
  }
}

extension Plan {
  /// For the widget gallery. Invented.
  static var sample: Plan {
    func day(_ n: Int) -> Date {
      calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: Date()))!
    }
    func bill(_ id: Int, _ name: String, _ emoji: String, _ paise: Int, _ on: Int) -> Bill {
      Bill(id: id, name: name, emoji: emoji, amountPaise: paise, dueOn: day(on), dueMonth: "")
    }
    return Plan(
      periodEnd: day(20), salaryPaise: 10_000_000, safePaise: 4_515_400, setAsidePaise: 3_250_000,
      setAsideChanges: [],
      bills: [
        bill(1, "Rent", "🏠", 2_200_000, 2), bill(2, "Electricity", "💡", 150_000, 7),
        bill(3, "Car loan", "🚗", 900_000, 12),
      ],
      trips: [
        Trip(
          name: "Beach trip", emoji: "🏖️", startsOn: day(-2), endsOn: day(4),
          budgetPaise: 2_000_000, leftPaise: 1_250_000,
          leftByDayPaise: [2_000_000, 1_700_000, 1_500_000, 1_250_000])
      ],
      goal: Goal(name: "New laptop", emoji: "💻", savedPaise: 5_200_000, targetPaise: 8_000_000),
      wish: Wish(id: 0, name: "Headphones", emoji: "🎧", pricePaise: 349_900, askOn: day(3)))
  }
}
