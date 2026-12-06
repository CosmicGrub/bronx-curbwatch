import 'dart:async';

import 'package:flutter/services.dart';

import '../diagnostics/crash_log.dart';

/// Copies text the app put on the clipboard for a short job (a 311 location, a ParkNYC zone) and removes it afterwards, but only
/// if the clipboard still holds exactly that text. Anything the person copied since is never touched.
///
/// Best effort: Android may refuse clipboard reads while the app is in the background, and a timer may not run then. [sweep] is
/// also called when the app comes back to the front, so an expired copy is cleared at the next chance. Nothing is persisted.
class ClipboardGuard {
  ClipboardGuard._();

  static const ttl = Duration(minutes: 3);

  static String? _text;
  static DateTime? _expires;
  static Timer? _timer;

  /// Test hooks.
  static Future<String?> Function() read = () async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;
  static Future<void> Function(String) write = (t) => Clipboard.setData(ClipboardData(text: t));
  static DateTime Function() now = () => DateTime.now();

  static bool get armed => _text != null;

  /// Puts [text] on the clipboard and arms removal after [after].
  static Future<void> copy(String text, {Duration after = ttl}) async {
    await write(text);
    _text = text;
    _expires = now().add(after);
    _timer?.cancel();
    _timer = Timer(after, () => unawaited(sweep()));
  }

  /// Clears the clipboard if our text is still on it and its time is up. Safe to call at any time.
  static Future<void> sweep() async {
    final text = _text, exp = _expires;
    if (text == null || exp == null || now().isBefore(exp)) return;
    _text = null;
    _expires = null;
    _timer?.cancel();
    _timer = null;
    try {
      final current = await read();
      if (current == text) await write('');
    } catch (e, st) {
      CrashLog.recordError('clipboard guard', e, st);
    }
  }

  static void resetForTest() {
    _timer?.cancel();
    _timer = null;
    _text = null;
    _expires = null;
  }
}
