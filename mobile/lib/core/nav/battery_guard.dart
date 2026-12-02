import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Whether Android lets guidance keep running with the screen off, and a way to open the system page where the person can allow it.
/// Android only. A phone maker's battery manager is the usual reason turn-by-turn stops when the screen sleeps.
class BatteryGuard {
  BatteryGuard({MethodChannel? channel, bool Function()? supported})
      : _c = channel ?? const MethodChannel('com.bronxcurbwatch/screen'),
        _supported = supported ?? (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static final BatteryGuard instance = BatteryGuard();
  final MethodChannel _c;
  final bool Function() _supported;

  /// True when the app is exempt from battery optimization. Null when it cannot be known (other platforms, older native half).
  Future<bool?> unrestricted() async {
    if (!_supported()) return null;
    try {
      return await _c.invokeMethod<bool>('batteryUnrestricted');
    } on MissingPluginException {
      return null; // silent-ok: an older native half cannot answer; the prompt is simply not shown
    } on PlatformException {
      return null; // silent-ok: best effort, never blocks navigation
    }
  }

  /// Opens the system battery-optimization list. Returns false when it could not be opened.
  Future<bool> openSettings() async {
    if (!_supported()) return false;
    try {
      return await _c.invokeMethod<bool>('openBatterySettings') ?? false;
    } on MissingPluginException {
      return false; // silent-ok: older native half
    } on PlatformException {
      return false; // silent-ok: best effort
    }
  }

  /// Show the one-time prompt only when we know the phone is restricting us and the person has not been asked yet.
  static bool shouldPrompt({required bool? unrestricted, required bool alreadyAsked}) => unrestricted == false && !alreadyAsked;
}
