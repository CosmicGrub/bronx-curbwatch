import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/override_state.dart';
import '../settings/quiet_hours.dart';
import 'prompt_notifier.dart';

/// [PromptNotifier] that stays silent for "Park here?" prompts while quiet hours are active, when the user opted in
/// (Settings > Notifications > "Also silence Park here? prompts"; default OFF, so behaviour is unchanged until chosen).
///
/// Decorator by inheritance so `prompt_notifier.dart` and `automation_service.dart` stay untouched. Only the park prompt is
/// gated: motion detection itself keeps running, nothing is queued for later, and cancel calls always pass through. The
/// "End session?" prompt answers the user's own car reconnect, so it is not gated.
class QuietAwarePromptNotifier extends PromptNotifier {
  QuietAwarePromptNotifier({required this.quiet, required this.applies, DateTime Function()? nowWall, FlutterLocalNotificationsPlugin? plugin})
      : _nowWall = nowWall ?? NycClock.nowWall,
        super(plugin);

  final QuietHours Function() quiet;
  final bool Function() applies;
  final DateTime Function() _nowWall;

  /// Prompts withheld by quiet hours since start (diagnostics/tests).
  int suppressed = 0;

  bool get _hold => applies() && quiet().isQuiet(_nowWall());

  @override
  Future<void> showParkPrompt({required String title, required String body, required PromptPayload payload}) async {
    if (_hold) {
      suppressed++;
      return;
    }
    return super.showParkPrompt(title: title, body: body, payload: payload);
  }
}
