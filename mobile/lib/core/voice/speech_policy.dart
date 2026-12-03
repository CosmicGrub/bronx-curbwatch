/// Decides what to do with a new spoken prompt while an earlier one may still be playing, so guidance is never cut off in the
/// middle of a sentence and a stale prompt is never read late. Pure logic (no audio), so it is unit-tested with a fake clock.
///
/// Rules: nothing playing -> speak now. Something playing -> hold the new prompt (only the newest is kept, an older held one is
/// dropped as stale); when playback ends the held prompt is spoken if it is still fresh, else dropped. An identical prompt
/// repeated within [duplicateWindow] is ignored. A prompt that has been "playing" longer than [stuckAfter] is treated as stuck
/// (a missed completion callback must never silence guidance), so the new one goes straight through.
enum SpeechAction { speakNow, hold, drop }

class SpeechPolicy {
  SpeechPolicy({
    this.maxHold = const Duration(seconds: 8),
    this.duplicateWindow = const Duration(seconds: 4),
    this.stuckAfter = const Duration(seconds: 15),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final Duration maxHold, duplicateWindow, stuckAfter;
  final DateTime Function() _now;

  String? _playing;
  DateTime? _playingSince;
  String? _lastText;
  DateTime? _lastAt;
  String? _held;
  DateTime? _heldAt;

  bool get isPlaying => _playing != null;

  /// What to do with [text] right now.
  SpeechAction request(String text) {
    final now = _now();
    if (_lastText == text && _lastAt != null && now.difference(_lastAt!) < duplicateWindow) return SpeechAction.drop;
    if (_playing != null && _playingSince != null && now.difference(_playingSince!) > stuckAfter) _playing = null;
    if (_playing == null) {
      _begin(text, now);
      return SpeechAction.speakNow;
    }
    _held = text;
    _heldAt = now;
    return SpeechAction.hold;
  }

  /// Call when playback ends or fails. Returns the held prompt to speak next, or null when none is fresh.
  String? finished() {
    _playing = null;
    final h = _held, at = _heldAt;
    _held = null;
    _heldAt = null;
    if (h == null || at == null) return null;
    final now = _now();
    if (now.difference(at) > maxHold) return null;
    _begin(h, now);
    return h;
  }

  /// Forget everything (guidance ended or the user muted).
  void reset() {
    _playing = null;
    _held = null;
    _heldAt = null;
  }

  void _begin(String text, DateTime now) {
    _playing = text;
    _playingSince = now;
    _lastText = text;
    _lastAt = now;
  }
}
