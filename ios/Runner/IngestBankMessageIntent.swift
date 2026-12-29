import AppIntents
import Foundation

/// How a message came, as one payment can be told by both (SPEC 5.24).
enum BankMessageKind: String, AppEnum {
  case sms, email

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kind of message"
  static let caseDisplayRepresentations: [BankMessageKind: DisplayRepresentation] = [
    .sms: "SMS", .email: "Email",
  ]

  /// As the inbox names it (SPEC 3.3).
  var source: String { self == .email ? "email" : "intent" }
}

struct NoMessageText: Error, CustomLocalizedStringResourceConvertible {
  let localizedStringResource: LocalizedStringResource =
    "The message had no text, so nothing was sent to Paisa."
}

struct IngestBankMessageIntent: AppIntent {
  static let title: LocalizedStringResource = "Ingest bank message"
  static let openAppWhenRun = false

  @Parameter(title: "Message")
  var text: String

  // The default keeps an SMS automation made before this existed working.
  @Parameter(title: "Kind", default: .sms)
  var kind: BankMessageKind

  static var parameterSummary: some ParameterSummary {
    Summary("Ingest \(\.$text) as \(\.$kind)")
  }

  func perform() async throws -> some IntentResult {
    // Said aloud, as an empty line would vanish without a trace.
    guard text.contains(where: { !$0.isWhitespace }) else { throw NoMessageText() }
    try Inbox.append(text, to: Inbox.url(), source: kind.source)
    return .result()
  }
}
