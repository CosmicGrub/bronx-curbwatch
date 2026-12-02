import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../diagnostics/crash_log.dart';

/// Spoken readout of verdicts for hands-free use. Fails silently if the device has no TTS engine.
class VoiceReadout {
  FlutterTts? _tts;
  bool _broken = false;

  /// Speech rate from Settings (0.5 is the original value).
  double rate = 0.5;

  /// Speaks [text]. Returns false when nothing was said because the phone has no voice for [languages] (candidate tags, best
  /// first); text in another language is never read with an English voice. The default is the original English-only path.
  Future<bool> speak(String text, {List<String> languages = const ['en-US']}) async {
    if (_broken || text.trim().isEmpty) return true;
    try {
      final t = _tts ??= FlutterTts();
      if (!_duckingSet) await _setupDucking(t);
      var lang = 'en-US';
      if (!(languages.length == 1 && languages.first == 'en-US')) {
        final found = await _firstAvailable(t, languages);
        if (found == null) return false;
        lang = found;
      }
      await t.setLanguage(lang);
      await t.setSpeechRate(rate);
      await t.stop();
      await t.speak(text);
      return true;
    } catch (e, st) {
      _broken = true;
      CrashLog.recordError('text to speech', e, st);
      debugPrint('TTS unavailable: $e');
      return true;
    }
  }

  bool _duckingSet = false;

  /// Tell the phone this is navigation guidance, so music or a podcast gets quieter while a prompt is spoken and comes back
  /// after (Android: navigation-guidance audio usage; iOS: playback category that ducks others). If the phone or plugin does
  /// not support it, speech still works, just without lowering other audio.
  Future<void> _setupDucking(FlutterTts t) async {
    _duckingSet = true;
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        await t.setAudioAttributesForNavigation();
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        await t.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
          IosTextToSpeechAudioCategoryOptions.duckOthers,
          IosTextToSpeechAudioCategoryOptions.interruptSpokenAudioAndMixWithOthers,
        ]);
      }
    } catch (e, st) {
      CrashLog.recordError('text to speech ducking', e, st); // speech still works without it
    }
  }

  final Map<String, String?> _langCache = {};

  Future<String?> _firstAvailable(FlutterTts t, List<String> tags) async {
    final key = tags.join('|');
    if (_langCache.containsKey(key)) return _langCache[key];
    String? found;
    for (final tag in tags) {
      final r = await t.isLanguageAvailable(tag);
      if (r == true || r == 1) {
        found = tag;
        break;
      }
    }
    _langCache[key] = found;
    return found;
  }

  Future<void> stop() async {
    try {
      await _tts?.stop();
    } catch (_) {
      // silent-ok: stopping speech that already ended or never started has nothing to recover.
    }
  }
}
