import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../diagnostics/crash_log.dart';

/// Spoken readout of verdicts for hands-free use. Fails silently if the device has no TTS engine.
class VoiceReadout {
  FlutterTts? _tts;
  bool _broken = false;

  /// Speech rate from Settings (0.5 is the original value).
  double rate = 0.5;

  Future<void> speak(String text) async {
    if (_broken || text.trim().isEmpty) return;
    try {
      final t = _tts ??= FlutterTts();
      await t.setLanguage('en-US');
      await t.setSpeechRate(rate);
      await t.stop();
      await t.speak(text);
    } catch (e, st) {
      _broken = true;
      CrashLog.recordError('text to speech', e, st);
      debugPrint('TTS unavailable: $e');
    }
  }

  Future<void> stop() async {
    try {
      await _tts?.stop();
    } catch (_) {
      // silent-ok: stopping speech that already ended or never started has nothing to recover.
    }
  }
}
