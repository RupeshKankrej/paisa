import UIKit
import UniformTypeIdentifiers

/// Appends shared text to the inbox: a bank message, as the manual fallback for the
/// automation (SPEC 2.3), or a product for the waiting list (SPEC 5.31). The app reads
/// it on next open, so an alert is the only feedback possible here.
final class ShareViewController: UIViewController {
  private var started = false

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    Task { await run() }
  }

  private func run() async {
    guard let text = await sharedText(), text.contains(where: { !$0.isWhitespace }) else {
      return finish("Nothing to add", "This share has no text in it.")
    }
    let sheet = UIAlertController(title: "Add to Paisa", message: nil, preferredStyle: .alert)
    sheet.addAction(
      UIAlertAction(title: "Bank message", style: .default) { [weak self] _ in
        self?.add("It appears when you next open the app.") {
          try Inbox.append(text, to: Inbox.url(), source: "share")
        }
      })
    sheet.addAction(
      UIAlertAction(title: "Something to buy", style: .default) { [weak self] _ in
        self?.add("It is on your waiting list when you next open the app.") {
          try Inbox.appendWish(text, to: Inbox.url())
        }
      })
    sheet.addAction(
      UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
        self?.extensionContext?.completeRequest(returningItems: nil)
      })
    present(sheet, animated: true)
  }

  private func add(_ message: String, _ write: () throws -> Void) {
    do {
      try write()
      finish("Sent to Paisa", message)
    } catch {
      finish("Could not add this", "\(error)")
    }
  }

  private func sharedText() async -> String? {
    let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
    for item in items {
      if let text = item.attributedContentText?.string, !text.isEmpty { return text }
      for provider in item.attachments ?? []
      where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
        if let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
          as? String, !text.isEmpty
        {
          return text
        }
      }
    }
    // Only a link, as a shop's page can share. It is kept as text, never opened.
    for provider in items.flatMap({ $0.attachments ?? [] })
    where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      if let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
        !url.isFileURL
      {
        return url.absoluteString
      }
    }
    return nil
  }

  @MainActor private func finish(_ title: String, _ message: String) {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(
      UIAlertAction(title: "OK", style: .default) { [weak self] _ in
        self?.extensionContext?.completeRequest(returningItems: nil)
      })
    present(alert, animated: true)
  }
}
