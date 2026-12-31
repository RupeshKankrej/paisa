import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var emojiInput: EmojiInput?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Before launch ends, or a tapped reminder that launched the app is lost.
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Only Paisa's own reminders come here; no plugin sends any.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let id = response.notification.request.content.userInfo[Reminders.wishKey] as? Int {
      BuyCheck.open(id)
    }
    completionHandler()
  }

  /// Shown while Paisa is open too.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    completionHandler([.banner, .list, .sound])
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    emojiInput = EmojiInput(
      channel: FlutterMethodChannel(
        name: "paisa/emoji", binaryMessenger: engineBridge.applicationRegistrar.messenger()))

    FlutterMethodChannel(
      name: "paisa/accessibility", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      guard call.method == "reduceTransparency" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(UIAccessibility.isReduceTransparencyEnabled)
    }

    FlutterMethodChannel(
      name: "paisa/inbox", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      do {
        switch call.method {
        case "claim": result(try Inbox.claim(from: Inbox.url()))
        case "ack":
          try Inbox.ack(for: Inbox.url())
          result(nil)
        default: result(FlutterMethodNotImplemented)
        }
      } catch {
        result(FlutterError(code: "inbox", message: "\(error)", details: nil))
      }
    }

    FlutterMethodChannel(
      name: "paisa/reminders", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      Task { @MainActor in
        do {
          switch (call.method, call.arguments as? String) {
          case ("set", let json?):
            try await Reminders.replaceAll(with: json)
            result(nil)
          case ("ask", _): result(try await Reminders.ask())
          default: result(FlutterMethodNotImplemented)
          }
        } catch {
          result(FlutterError(code: "reminders", message: "\(error)", details: nil))
        }
      }
    }

    FlutterMethodChannel(
      name: "paisa/widget", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    ).setMethodCallHandler { call, result in
      let names = ["write": "widget_summary.json", "writeCategories": "categories.json"]
      guard let name = names[call.method], let json = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      do {
        // Atomic, so a reader never sees a half-written file. Readable while
        // locked, as the quick-add intent runs on the lock screen (SPEC 5.19).
        try Data(json.utf8).write(
          to: Inbox.url().deletingLastPathComponent().appendingPathComponent(name),
          options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        result(nil)
      } catch {
        result(FlutterError(code: "widget", message: "\(error)", details: nil))
      }
    }
  }
}

/// Flutter cannot ask iOS for the emoji keyboard, but a native field can.
private final class EmojiTextField: UITextField {
  override var textInputMode: UITextInputMode? {
    UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
  }

  // Without this iOS restores the last keyboard used instead of asking above.
  override var textInputContextIdentifier: String? { "" }
}

/// A hidden field that only summons the keyboard; the tile is drawn in Flutter.
private final class EmojiInput: NSObject, UITextFieldDelegate {
  private let channel: FlutterMethodChannel
  private var field: EmojiTextField?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "open":
        self?.open()
        result(nil)
      case "close":
        self?.close()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func open() {
    close()
    let window = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    let field = EmojiTextField(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    field.alpha = 0
    field.keyboardAppearance = .dark
    field.delegate = self
    window?.addSubview(field)
    field.becomeFirstResponder()
    self.field = field
  }

  private func close() {
    field?.resignFirstResponder()
    field?.removeFromSuperview()
    field = nil
  }

  func textField(
    _ textField: UITextField, shouldChangeCharactersIn range: NSRange,
    replacementString string: String
  ) -> Bool {
    if !string.isEmpty { channel.invokeMethod("typed", arguments: string) }
    return false
  }
}
