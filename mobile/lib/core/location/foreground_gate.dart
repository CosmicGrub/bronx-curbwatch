import 'package:flutter/widgets.dart';

/// "Is the app on screen right now?" Every GPS read that is not a direct answer to a user action goes through this,
/// because the app no longer holds background location (ACCESS_BACKGROUND_LOCATION was removed, see docs/PRIVACY_POLICY.md).
/// On Android 10+ a background read without that permission returns nothing or a stale cached fix; asking would only look
/// like tracking. Position is therefore resolved only while the app is visible, or from a notification the user taps.
class ForegroundGate {
  ForegroundGate._();

  /// Replaced in tests. Production: the Flutter lifecycle says `resumed`.
  @visibleForTesting
  static bool Function()? override;

  static bool get isForeground {
    final o = override;
    if (o != null) return o();
    return WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }
}
