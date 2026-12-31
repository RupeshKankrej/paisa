import 'package:flutter/services.dart';

const _channel = MethodChannel('paisa/reminders');

/// Replaces every reminder iOS holds for Paisa with these.
Future<void> publishReminders(String json) =>
    _channel.invokeMethod<void>('set', json);

/// False when refused, or where there are no reminders; the waiting list then
/// still asks inside the app (SPEC 5.31).
Future<bool> askToRemind() async {
  try {
    return await _channel.invokeMethod<bool>('ask') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
