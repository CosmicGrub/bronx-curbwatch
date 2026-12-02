import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Keeps the phone screen on while guidance is running (Android `FLAG_KEEP_SCREEN_ON`), so the map does not go dark mid-drive.
/// Reference counted; a no-op off Android and in tests unless a channel is injected.
class KeepAwake {
  KeepAwake({MethodChannel? channel, bool Function()? supported})
      : _c = channel ?? const MethodChannel('com.bronxcurbwatch/screen'),
        _supported = supported ?? (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static final KeepAwake instance = KeepAwake();
  final MethodChannel _c;
  final bool Function() _supported;
  int _holders = 0;

  @visibleForTesting
  int get holders => _holders;

  Future<void> acquire() async {
    if (++_holders == 1) await _set(true);
  }

  Future<void> release() async {
    if (_holders > 0 && --_holders == 0) await _set(false);
  }

  Future<void> _set(bool on) async {
    if (!_supported()) return;
    try {
      await _c.invokeMethod<void>('setKeepOn', {'on': on});
    } on MissingPluginException {
      // silent-ok: an older native half simply lets the screen sleep; guidance still works
    } on PlatformException {
      // silent-ok: best effort, never blocks navigation
    }
  }
}
