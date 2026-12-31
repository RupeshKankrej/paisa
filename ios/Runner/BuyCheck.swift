import AppIntents
import UIKit
import UserNotifications

/// SPEC 5.31: opens the buying check, from Shortcuts, Siri or Back Tap.
struct ShouldIBuyItIntent: AppIntent {
  static let title: LocalizedStringResource = "Should I buy it?"
  static let description = IntentDescription("Opens Paisa to check something against your money.")
  static let openAppWhenRun = true

  @MainActor func perform() async throws -> some IntentResult {
    BuyCheck.open()
    return .result()
  }
}

enum BuyCheck {
  /// paisa://buy, on something from the waiting list when it has an [id].
  static func link(_ id: Int? = nil) -> URL {
    URL(string: "paisa://buy" + (id.map { "?id=\($0)" } ?? ""))!
  }

  /// By the same link a widget would use, so that Dart has one way in.
  @MainActor static func open(_ id: Int? = nil) {
    UIApplication.shared.open(link(id))
  }
}

/// SPEC 5.31: local notifications for the waiting list. The app sends all of them
/// each time, so nothing is kept here.
enum Reminders {
  struct Item: Decodable {
    let id: Int
    let text: String
    let year: Int
    let month: Int
    let day: Int
    let hour: Int
  }

  static let wishKey = "wish"

  static func requests(from json: String) throws -> [UNNotificationRequest] {
    try JSONDecoder().decode([Item].self, from: Data(json.utf8)).map { item in
      let content = UNMutableNotificationContent()
      content.title = "Should I buy it?"
      content.body = item.text
      content.sound = .default
      content.userInfo = [wishKey: item.id]
      // By the clock on the wall, so it is nine in the morning after a flight too.
      let at = DateComponents(
        year: item.year, month: item.month, day: item.day, hour: item.hour)
      return UNNotificationRequest(
        identifier: "wish-\(item.id)", content: content,
        trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: false))
    }
  }

  static func replaceAll(with json: String) async throws {
    let requests = try requests(from: json)
    let center = UNUserNotificationCenter.current()
    center.removeAllPendingNotificationRequests()
    // Refused ones would only fail; Dart sends them again once they are allowed.
    guard await center.notificationSettings().authorizationStatus != .denied else { return }
    for request in requests { try await center.add(request) }
  }

  /// iOS shows its question only the first time.
  static func ask() async throws -> Bool {
    try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
  }
}
