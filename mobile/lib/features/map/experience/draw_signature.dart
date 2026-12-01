/// Remembers what the map was last drawn from, so a redraw that would produce the identical picture is skipped.
///
/// Before 0.9.1 every redraw (any button tap, any controller notification) cleared all dots and re-added them across
/// several asynchronous platform calls, so the map visibly blinked even when nothing had changed.
class DrawSignature {
  String _last = '';

  /// True when [parts] differ from the last recorded drawing (or nothing was drawn yet).
  bool changed(Iterable<Object?> parts) => build(parts) != _last;

  /// Records [parts] as what is now on the map.
  void record(Iterable<Object?> parts) => _last = build(parts);

  /// Forget everything: the style was reloaded, so the map holds none of our drawing any more.
  void reset() => _last = '';

  static String build(Iterable<Object?> parts) => parts.join('\u0001');
}
