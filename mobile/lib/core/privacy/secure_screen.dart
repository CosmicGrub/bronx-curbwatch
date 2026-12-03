// ignore_for_file: deprecated_member_use
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../diagnostics/crash_log.dart';

/// Android `FLAG_SECURE` for screens that show plates, tickets, photos or saved places: while one is on screen the system
/// blocks screenshots and screen recording and shows a blank thumbnail in the recents list. Reference counted, so nested
/// sensitive screens (vault -> 311 tracker) keep it on until the last one closes.
///
/// Android only. On iOS the platform has no equivalent flag; hiding the app-switcher snapshot needs Swift work that is
/// listed in backend/SECURITY_FOLLOWUPS.md. Everywhere else (web, desktop, tests) this is a no-op.
class ScreenSecurity {
  ScreenSecurity({MethodChannel? channel, bool Function()? supported})
      : _c = channel ?? const MethodChannel(channelName),
        _supported = supported ?? _isAndroid;

  static const channelName = 'com.bronxcurbwatch/screen';
  static final ScreenSecurity instance = ScreenSecurity();
  static bool _isAndroid() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  final MethodChannel _c;
  final bool Function() _supported;
  int _holders = 0;

  /// Screens currently asking for protection (for tests).
  @visibleForTesting
  int get holders => _holders;

  Future<void> acquire() async {
    if (++_holders == 1) await _set(true);
  }

  Future<void> release() async {
    if (_holders > 0 && --_holders == 0) await _set(false);
  }

  Future<void> _set(bool secure) async {
    if (!_supported()) return;
    try {
      await _c.invokeMethod<void>('setSecure', {'secure': secure});
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // no native half (older embedding): the screen simply is not protected
    } on PlatformException catch (e, st) { CrashLog.recordError('secure screen', e, st);
      // best effort; never block the screen
    }
  }
}

/// Wraps a sensitive screen: protected while mounted.
class SecureScreen extends StatefulWidget {
  const SecureScreen({super.key, required this.child, this.security});
  final Widget child;

  /// Injection point for tests; the default is the shared instance.
  final ScreenSecurity? security;

  @override
  State<SecureScreen> createState() => _SecureScreenState();
}

class _SecureScreenState extends State<SecureScreen> {
  late final ScreenSecurity _s = widget.security ?? ScreenSecurity.instance;

  @override
  void initState() {
    super.initState();
    _s.acquire();
  }

  @override
  void dispose() {
    _s.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
