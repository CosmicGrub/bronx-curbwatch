import 'dart:async';

/// Serializes an async task: at most one run is in flight, and any number of [trigger] calls made while it runs
/// are coalesced into exactly one follow-up run that starts after the current one finishes.
///
/// Why: the map redraw clears and re-adds circles across several awaits. Two overlapping runs interleave and leave
/// duplicate circles. With this runner runs never overlap, and the last trigger always gets a run that sees the
/// latest state (the follow-up reads state when it starts, not when it was requested).
///
/// An error in a run is reported to [onError] (if given) and never blocks later runs or escapes as an unhandled
/// async error.
class CoalescingRunner {
  CoalescingRunner(this._task, {this.onError});

  final Future<void> Function() _task;
  final void Function(Object error, StackTrace stack)? onError;

  bool _running = false;
  bool _pending = false;
  bool _disposed = false;
  Completer<void>? _idle;

  /// True while a run is executing or queued.
  bool get busy => _running || _pending;

  /// Request a run. Returns a future that completes when the runner is idle again (this request, and every
  /// request coalesced with it, has been served).
  Future<void> trigger() {
    if (_disposed) return Future<void>.value();
    if (_running) {
      _pending = true;
      return _idle!.future;
    }
    _running = true;
    _idle = Completer<void>();
    final done = _idle!.future;
    unawaited(_loop());
    return done;
  }

  Future<void> _loop() async {
    try {
      do {
        _pending = false;
        if (_disposed) break;
        try {
          await _task();
        } catch (e, st) {
          onError?.call(e, st);
        }
      } while (_pending && !_disposed);
    } finally {
      _running = false;
      _pending = false;
      final c = _idle;
      _idle = null;
      if (c != null && !c.isCompleted) c.complete();
    }
  }

  /// Stop accepting triggers. A run already in flight finishes; no queued re-run starts.
  void dispose() {
    _disposed = true;
    _pending = false;
  }
}
