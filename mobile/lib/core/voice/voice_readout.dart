import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import '../diagnostics/crash_log.dart';
import 'speech_policy.dart';

/// Spoken readout of verdicts for hands-free use. Fails silently if the device has no TTS engine.
class VoiceReadout {
  FlutterTts? _tts;
  bool _broken = false;
  final SpeechPolicy _policy = SpeechPolicy();
  String? _heldLang;
  bool _handlersSet = false;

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
      if (!_handlersSet) {
        _handlersSet = true;
        t.setCompletionHandler(_onPlaybackEnded);
        t.setCancelHandler(_onPlaybackEnded);
        t.setErrorHandler((_) => _onPlaybackEnded());
      }
      switch (_policy.request(text)) {
        case SpeechAction.drop:
          return true;
        case SpeechAction.hold:
          _heldLang = lang; // spoken when the current prompt finishes, if still fresh (see SpeechPolicy)
          return true;
        case SpeechAction.speakNow:
          await _play(t, text, lang);
          return true;
      }
    } catch (e, st) {
      _broken = true;
      CrashLog.recordError('text to speech', e, st);
      debugPrint('TTS unavailable: $e');
      return true;
    }
  }

  Future<void> _play(FlutterTts t, String text, String lang) async {
    await t.setLanguage(lang);
    await t.setSpeechRate(rate);
    await t.speak(text); // the engine flushes anything stuck; SpeechPolicy never lets us cut a live prompt
  }

  void _onPlaybackEnded() {
    final next = _policy.finished();
    final t = _tts;
    if (next == null || t == null || _broken) return;
    unawaited(_play(t, next, _heldLang ?? 'en-US').catchError((Object e, StackTrace st) => CrashLog.recordError('text to speech queue', e, st)));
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
    _policy.reset();
    try {
      await _tts?.stop();
    } catch (_) {
      // silent-ok: stopping speech that already ended or never started has nothing to recover.
    }
  }
}
