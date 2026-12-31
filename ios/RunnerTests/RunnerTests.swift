import UserNotifications
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  func testAppendWritesOneJsonObjectPerLine() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let multiline = "Sent Rs.120.00\nFrom HDFC Bank A/C *4321 \"quoted\""

    try Inbox.append(multiline, to: url, now: Date(timeIntervalSince1970: 0))
    try Inbox.append("second", to: url, source: "share")

    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(lines.count, 2)
    let first = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: String])
    XCTAssertEqual(
      first, ["text": multiline, "received_at": "1970-01-01T00:00:00Z", "source": "intent"])
    XCTAssertTrue(lines[1].contains("\"source\":\"share\""))
  }

  func testTheIntentKeepsHowAMessageCame() async throws {
    XCTAssertEqual(IngestBankMessageIntent().kind, .sms)
    XCTAssertEqual(BankMessageKind.sms.source, "intent")
    XCTAssertEqual(BankMessageKind.email.source, "email")
    let empty = IngestBankMessageIntent()
    empty.text = " \n\u{00A0}"
    do {
      _ = try await empty.perform()
      XCTFail("an empty message was taken")
    } catch is NoMessageText {}
  }

  func testALongMessageIsCutBetweenWords() {
    XCTAssertEqual(Inbox.limited("Ref 600000000001"), "Ref 600000000001")
    let long = String(repeating: "x ", count: Inbox.maxLength / 2 - 4) + "Ref 600000000001"
    let kept = Inbox.limited(long)
    XCTAssertTrue(kept.hasSuffix("Ref"))
    XCTAssertLessThanOrEqual(kept.utf16.count, Inbox.maxLength)
  }

  func testClaimKeepsUnackedLinesAndNewArrivals() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("inbox.jsonl")

    XCTAssertEqual(try Inbox.claim(from: url), "")
    try Inbox.append("first", to: url)
    XCTAssertTrue(try Inbox.claim(from: url).contains("first"))

    // Arrives mid-processing, then the app dies before acking.
    try Inbox.append("second", to: url)
    let retried = try Inbox.claim(from: url)
    XCTAssertTrue(retried.contains("first"))
    XCTAssertFalse(retried.contains("second"))

    try Inbox.ack(for: url)
    XCTAssertTrue(try Inbox.claim(from: url).contains("second"))
    try Inbox.ack(for: url)
    XCTAssertEqual(try Inbox.claim(from: url), "")
  }

  func testQuickAddLineMatchesSpec() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }

    try Inbox.appendQuickAdd(
      type: "debit", amountPaise: 12000, categoryId: 3, name: "Chai", to: url,
      now: Date(timeIntervalSince1970: 0.123))
    try Inbox.appendQuickAdd(
      type: "credit", amountPaise: 100, categoryId: nil, name: nil, to: url)

    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    let first = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? NSDictionary)
    XCTAssertEqual(
      first,
      [
        "source": "quick_add", "received_at": "1970-01-01T00:00:00.123Z", "type": "debit",
        "amount_paise": 12000, "category_id": 3, "name": "Chai",
      ] as NSDictionary)
    XCTAssertFalse(lines[1].contains("category_id"))
    XCTAssertFalse(lines[1].contains("name"))
  }

  func testAWishLineMatchesSpec() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }

    let shared = "Sample headphones\nhttps://shop.example/item/1"
    try Inbox.appendWish(shared, to: url, now: Date(timeIntervalSince1970: 0.123))

    let line = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: String])
    XCTAssertEqual(
      line, ["source": "wish", "text": shared, "received_at": "1970-01-01T00:00:00.123Z"])
  }

  func testRemindersAreMadeFromWhatDartSends() throws {
    let requests = try Reminders.requests(
      from: #"[{"id":7,"text":"🎧 Headphones","year":2027,"month":2,"day":1,"hour":9}]"#)
    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(request.identifier, "wish-7")
    XCTAssertEqual(request.content.title, "Should I buy it?")
    XCTAssertEqual(request.content.body, "🎧 Headphones")
    XCTAssertEqual(request.content.userInfo[Reminders.wishKey] as? Int, 7)
    let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
    XCTAssertFalse(trigger.repeats)
    XCTAssertEqual(
      trigger.dateComponents, DateComponents(year: 2027, month: 2, day: 1, hour: 9))
    XCTAssertTrue(try Reminders.requests(from: "[]").isEmpty)
    XCTAssertThrowsError(try Reminders.requests(from: "{}"))
  }

  func testTheLinksOfTheBuyingCheck() {
    XCTAssertEqual(BuyCheck.link().absoluteString, "paisa://buy")
    XCTAssertEqual(BuyCheck.link(7).absoluteString, "paisa://buy?id=7")
    XCTAssertTrue(ShouldIBuyItIntent.openAppWhenRun)
  }

  // MARK: The widgets of SPEC 5.32

  /// The file test/new_widgets_test.dart records, so both sides read the same one.
  private func plan() throws -> Plan {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    return try XCTUnwrap(
      Plan.read(
        Data(contentsOf: repo.appendingPathComponent("test/fixtures/widget_summary.json"))))
  }

  private func jan(_ day: Int, hour: Int = 9, month: Int = 1) -> Date {
    Calendar(identifier: .gregorian).date(
      from: DateComponents(year: 2027, month: month, day: day, hour: hour))!
  }

  func testSafeToSpendByTheDayAsInDart() throws {
    let plan = try plan()
    for (day, safe, aDay, days) in [
      (8, 2_815_433, 140_700, 20), (9, 2_815_433, 148_100, 19), (13, 3_195_433, 213_000, 15),
      (27, 3_195_433, 3_195_400, 1),
    ] {
      for hour in [0, 23] {
        let now = try XCTUnwrap(plan.safe(on: jan(day, hour: hour)))
        XCTAssertEqual(now.safe, safe)
        XCTAssertEqual(now.aDay, aDay)
        XCTAssertEqual(now.days, days)
      }
    }
    XCTAssertNil(plan.safe(on: jan(28, hour: 0)))
    let short = Safe(left: 100, setAside: 300, days: 3)
    XCTAssertNil(short.aDay)
    XCTAssertEqual(short.level, 0)
    XCTAssertEqual(Safe(left: 400, setAside: 300, days: 3).level, 0.25)
  }

  func testATripByTheDayAsInDart() throws {
    let plan = try plan()
    let fair = try XCTUnwrap(plan.trip(on: jan(8)))
    XCTAssertEqual(fair.name, "Sample fair")
    XCTAssertEqual(fair.length, 7)
    XCTAssertEqual(fair.aDay(on: jan(8)), 76_000)
    XCTAssertEqual(fair.dayNumber(on: jan(8)), 3)
    XCTAssertEqual(fair.line(on: jan(8)), [500_000, 500_000, 380_000, 380_000])
    XCTAssertEqual(fair.aheadOfPace(on: jan(8)), 94_286)
    XCTAssertEqual(fair.aheadOfPace(on: jan(6)), 71_429)
    XCTAssertEqual(fair.aheadOfPace(on: jan(12, hour: 23)), 380_000)
    // The morning after it, the next one.
    let beach = try XCTUnwrap(plan.trip(on: jan(13, hour: 0)))
    XCTAssertEqual(beach.name, "Sample beach")
    XCTAssertEqual(beach.daysToGo(on: jan(13)), 12)
    XCTAssertNil(beach.aDay(on: jan(13)))
    XCTAssertNil(beach.aheadOfPace(on: jan(13)))
    XCTAssertNil(plan.trip(on: jan(4, month: 2)))
  }

  func testTheTimelineHasOneEntryADayUntilThePeriodEnds() throws {
    let plan = try plan()
    let entries = PlanEntry.all(from: jan(8), plan: plan, ticks: [:])
    XCTAssertEqual(entries.count, 21)
    XCTAssertEqual(entries.first?.date, jan(8))
    XCTAssertEqual(entries[1].date, jan(9, hour: 0))
    XCTAssertEqual(entries.last?.date, jan(28, hour: 0))
    XCTAssertEqual(entries.map { plan.isOver(on: $0.date) }.filter { $0 }.count, 1)
    // Reloaded later without the app, and for an old file: one entry.
    XCTAssertEqual(PlanEntry.all(from: jan(2, month: 2), plan: plan, ticks: [:]).count, 1)
    XCTAssertEqual(PlanEntry.all(from: jan(8), plan: nil, ticks: [:]).count, 1)
  }

  func testAGoalAsInDart() throws {
    let goal = try XCTUnwrap(plan().goal)
    XCTAssertEqual(goal.name, "Sample laptop")
    XCTAssertEqual(goal.savedPaise, 2_000_000)
    XCTAssertEqual(goal.percent, 28)
    func percent(_ saved: Int) -> Int {
      Plan.Goal(name: "", emoji: "", savedPaise: saved, targetPaise: 7_000_000).percent
    }
    XCTAssertEqual([-1, 0, 6_999_999, 7_000_000, 9_000_000].map(percent), [0, 0, 99, 100, 100])
  }

  func testAFileOfPhase28HasAPlanWithoutAGoal() throws {
    let plan = try XCTUnwrap(
      Plan.read(
        Data(
          #"{"period_end":"2027-01-28","set_aside_changes":[],"bills":[],"trips":[],"wish":null}"#
            .utf8)))
    XCTAssertNil(plan.goal)
  }

  func testAnOlderFileHasNoPlan() {
    XCTAssertNil(
      Plan.read(Data(#"{"month":"2027-01","spent_paise":1,"salary_paise":2}"#.utf8)))
  }

  func testABillPaidLineMatchesSpecAndIsWrittenOnce() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("inbox.jsonl")
    let rent = Inbox.BillMonth(bill: 2, month: "2027-01")
    let at = Date(timeIntervalSince1970: 0.123)

    try Inbox.append("a bank message", to: url)
    try Inbox.appendBillPaid(rent, to: url, now: at)
    try Inbox.appendBillPaid(rent, to: url)
    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(
      try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? NSDictionary,
      [
        "source": "bill_paid", "bill_id": 2, "due_month": "2027-01",
        "received_at": "1970-01-01T00:00:00.123Z",
      ] as NSDictionary)

    // Still ticked while the app is reading it, and written once then too.
    _ = try Inbox.claim(from: url)
    XCTAssertEqual(
      try XCTUnwrap(Inbox.pendingBills(at: url)[rent]).timeIntervalSince1970, 0.123,
      accuracy: 0.001)
    try Inbox.appendBillPaid(rent, to: url)
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    // Another month of it is another tick.
    try Inbox.appendBillPaid(.init(bill: 2, month: "2027-02"), to: url)
    XCTAssertEqual(Inbox.pendingBills(at: url).count, 2)
    try Inbox.ack(for: url)
    XCTAssertNil(Inbox.pendingBills(at: url)[rent])
  }

  func testATickedBillStaysForItsDayAndLeavesSafeToSpendAlone() throws {
    let plan = try plan()
    XCTAssertEqual(plan.comingUp(on: jan(8)).map(\.name), ["Rent", "Electricity", "Car loan"])
    XCTAssertEqual(plan.dueSum(), 3_250_000)
    let ticks: Ticks = [plan.bills[0].key: jan(8, hour: 22)]
    XCTAssertEqual(plan.comingUp(on: jan(8, hour: 23), ticks: ticks).count, 3)
    XCTAssertEqual(
      plan.comingUp(on: jan(9, hour: 0), ticks: ticks).map(\.name), ["Electricity", "Car loan"])
    XCTAssertEqual(plan.dueSum(ticks: ticks), 1_050_000)
    let safe = try XCTUnwrap(plan.safe(on: jan(8), ticks: ticks))
    XCTAssertEqual(safe.safe, 2_815_433)
    XCTAssertEqual(safe.setAside, 2_630_000)
  }

  func testTheTickIsForTheWidgetOnly() {
    let intent = TickBillIntent(.init(bill: 2, month: "2027-01"))
    XCTAssertEqual(intent.bill, 2)
    XCTAssertEqual(intent.month, "2027-01")
    XCTAssertFalse(TickBillIntent.isDiscoverable)
    XCTAssertFalse(TickBillIntent.openAppWhenRun)
  }
}
