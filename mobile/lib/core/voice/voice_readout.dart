import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Spoken readout of verdicts for hands-free use. Fails silently if the device has no TTS engine.
class VoiceReadout {
  FlutterTts? _tts;
  bool _broken = false;

  Future<void> speak(String text) async {
    if (_broken || text.trim().isEmpty) return;
    try {
      final t = _tts ??= FlutterTts();
      await t.setLanguage('en-US');
      await t.setSpeechRate(0.5);
      await t.stop();
      await t.speak(text);
    } catch (e) {
      _broken = true;
      debugPrint('TTS unavailable: $e');
    }
  }

  Future<void> stop() async {
    try {
      await _tts?.stop();
    } catch (_) {}
  }
}
