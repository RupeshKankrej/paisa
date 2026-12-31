import Foundation

/// Shared by the app, its intents, the Share Extension and the widgets.
enum Inbox {
  enum Failure: Error {
    case appGroupUnavailable
    case writeFailed(errno: Int32)
  }

  static func url() throws -> URL {
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.com.rupeshkankrej.paisa")
    else { throw Failure.appGroupUnavailable }
    return container.appendingPathComponent("inbox.jsonl")
  }

  /// The app reads no more of a message than this (parser.dart).
  static let maxLength = 65_536

  /// Cut between words, as half a reference number would pass for a whole one.
  static func limited(_ text: String) -> String {
    guard text.utf16.count > maxLength else { return text }
    let head = String(decoding: Array(text.utf16.prefix(maxLength)), as: UTF16.self)
    guard let end = head.lastIndex(where: \.isWhitespace) else { return head }
    return String(head[..<end])
  }

  static func append(
    _ text: String, to url: URL, now: Date = Date(), source: String = "intent"
  ) throws {
    try appendLine(
      ["text": limited(text), "received_at": ISO8601DateFormatter().string(from: now), "source": source],
      to: url)
  }

  /// SPEC 3.3 wish line: a shared product, for the waiting list. Milliseconds let
  /// the same one be shared again later.
  static func appendWish(_ text: String, to url: URL, now: Date = Date()) throws {
    try appendLine(
      ["source": "wish", "text": limited(text), "received_at": milliseconds(now)], to: url)
  }

  private static func milliseconds(_ date: Date) -> String {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return iso.string(from: date)
  }

  /// SPEC 3.3 quick_add line. Milliseconds keep two equal adds from sharing a fingerprint.
  static func appendQuickAdd(
    type: String, amountPaise: Int, categoryId: Int?, name: String?, to url: URL,
    now: Date = Date()
  ) throws {
    var line: [String: Any] = [
      "source": "quick_add", "received_at": milliseconds(now), "type": type,
      "amount_paise": amountPaise,
    ]
    line["category_id"] = categoryId
    line["name"] = name
    try appendLine(line, to: url)
  }

  /// A month of a bill, as `due_month` names it.
  struct BillMonth: Hashable {
    let bill: Int
    let month: String
  }

  /// SPEC 3.3 bill_paid line. Nothing is written while one for that month waits,
  /// so a second tap is not a second line.
  static func appendBillPaid(_ paid: BillMonth, to url: URL, now: Date = Date()) throws {
    try appendLine(
      [
        "source": "bill_paid", "bill_id": paid.bill, "due_month": paid.month,
        "received_at": milliseconds(now),
      ], to: url, unless: { pendingBills(at: url)[paid] != nil })
  }

  /// The bill_paid lines the app has not finished with, and when each was written.
  static func pendingBills(at url: URL) -> [BillMonth: Date] {
    struct Line: Decodable {
      let source: String
      let bill_id: Int
      let due_month: String
      let received_at: String
    }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var pending: [BillMonth: Date] = [:]
    // The inbox first: a claim in between moves its lines to the other file.
    for file in [url, claimedURL(for: url)] {
      guard let data = try? Data(contentsOf: file) else { continue }
      for text in data.split(separator: 0x0A) {
        guard let line = try? JSONDecoder().decode(Line.self, from: text),
          line.source == "bill_paid", let at = iso.date(from: line.received_at)
        else { continue }
        pending[BillMonth(bill: line.bill_id, month: line.due_month)] = at
      }
    }
    return pending
  }

  private static func appendLine(
    _ object: [String: Any], to url: URL, unless isWritten: () -> Bool = { false }
  ) throws {
    var line = try JSONSerialization.data(
      withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    line.append(0x0A)

    try locked(url) {
      if isWritten() { return }
      // O_APPEND with one write() keeps lines whole if two automations fire together.
      let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
      guard fd >= 0 else { throw Failure.writeFailed(errno: errno) }
      defer { close(fd) }
      // Writable on the lock screen once unlocked since boot (SPEC 5.19).
      try? FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: url.path)
      let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
      guard written == line.count else { throw Failure.writeFailed(errno: errno) }
    }
  }

  /// Moves the inbox aside and returns its text. New messages start a fresh inbox.
  /// A claim left unacked by a crash is returned again, before anything newer.
  static func claim(from url: URL) throws -> String {
    let claimed = claimedURL(for: url)
    let files = FileManager.default
    try locked(url) {
      if !files.fileExists(atPath: claimed.path) && files.fileExists(atPath: url.path) {
        try files.moveItem(at: url, to: claimed)
      }
    }
    guard files.fileExists(atPath: claimed.path) else { return "" }
    // Decoding repairs bad bytes, so one torn line cannot block the inbox forever.
    return String(decoding: try Data(contentsOf: claimed), as: UTF8.self)
  }

  /// Call only after the claimed lines are committed to the database.
  static func ack(for url: URL) throws {
    let claimed = claimedURL(for: url)
    if FileManager.default.fileExists(atPath: claimed.path) {
      try FileManager.default.removeItem(at: claimed)
    }
  }

  private static func claimedURL(for url: URL) -> URL {
    url.appendingPathExtension("claimed")
  }

  // Without this, a writer that opened the inbox just before a claim's rename could
  // write into the claimed file after it was read, and the ack would delete that line.
  // If the lock cannot be opened, carry on: losing the message outright is worse.
  private static func locked(_ url: URL, _ body: () throws -> Void) rethrows {
    let lock = open(url.path + ".lock", O_RDWR | O_CREAT, 0o644)
    defer { if lock >= 0 { close(lock) } }
    if lock >= 0 { flock(lock, LOCK_EX) }
    try body()
  }
}
