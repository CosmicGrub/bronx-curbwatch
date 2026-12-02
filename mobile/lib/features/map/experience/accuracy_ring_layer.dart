import 'dart:async';

import 'package:maplibre_gl/maplibre_gl.dart';

import '../../../core/diagnostics/crash_log.dart';
import '../../../core/util/coalescing_runner.dart';
import 'accuracy_ring.dart';

/// Draws and removes the accuracy ring on a map (one Fill, replaced by the next fix). Shared by the phone map and the web preview.
///
/// Owns the wanted fix and the drawn Fill. Every change goes through a [CoalescingRunner], so a pinpoint, a follow toggle and a
/// style reload can never leave two rings. After a style reload call [styleReloaded]: the new style holds no ring, so it forgets
/// the old Fill handle and redraws the wanted one. The ring is static (no pulse, no fade), so it has nothing to switch off for
/// reduce-motion. Best effort: a plugin error is logged and the map keeps working.
class AccuracyRingLayer {
  AccuracyRingLayer({required this.controller, required this.isReady, required this.styleGen, required this.isDark}) {
    _runner = CoalescingRunner(_sync, onError: (e, st) => CrashLog.recordError('accuracy ring', e, st));
  }

  final MapLibreMapController? Function() controller;
  final bool Function() isReady; // style loaded
  final int Function() styleGen; // bumps on every style (re)load
  final bool Function() isDark; // night basemap

  late final CoalescingRunner _runner;
  _Fix? _fix;
  Fill? _fill;

  /// True while a ring is wanted (drawn, or about to be).
  bool get active => _fix != null;

  /// Shows a ring of [accuracyM] metres around the fix, replacing any earlier one. Draws nothing for an unusable accuracy.
  Future<void> show(double lat, double lng, double accuracyM) {
    _fix = AccuracyRing.radiusFor(accuracyM) == null ? null : _Fix(lat, lng, accuracyM);
    return _runner.trigger();
  }

  /// Removes the ring.
  Future<void> clear() {
    _fix = null;
    return _runner.trigger();
  }

  /// The style was (re)loaded: its layers are new, so drop the stale handle and redraw the wanted ring.
  Future<void> styleReloaded() {
    _fill = null;
    return _runner.trigger();
  }

  void dispose() => _runner.dispose();

  Future<void> _sync() async {
    final m = controller();
    if (m == null || !isReady()) return;
    final gen = styleGen();
    final old = _fill;
    _fill = null;
    if (old != null) {
      try {
        await m.removeFill(old);
      } catch (_) {
        // silent-ok: after a style reload the old ring is already gone; the goal is "not there".
      }
    }
    final fix = _fix;
    if (fix == null) return;
    final radius = AccuracyRing.radiusFor(fix.accuracyM);
    final poly = radius == null ? const <List<double>>[] : AccuracyRing.polygon(fix.lat, fix.lng, radius);
    if (poly.isEmpty) return;
    final st = AccuracyRing.style(dark: isDark());
    final added = await m.addFill(FillOptions(
      geometry: [
        [for (final p in poly) LatLng(p[0], p[1])]
      ],
      fillColor: st.fillHex,
      fillOpacity: st.fillOpacity,
      fillOutlineColor: st.outlineHex,
    ));
    if (gen != styleGen() || !identical(fix, _fix)) {
      // The style reloaded or the fix changed while this ring was being added: take it back (a coalesced re-run follows).
      try {
        await m.removeFill(added);
      } catch (_) {
        // silent-ok: the style may already be gone, so there is nothing left to remove.
      }
      return;
    }
    _fill = added;
  }
}

class _Fix {
  const _Fix(this.lat, this.lng, this.accuracyM);
  final double lat;
  final double lng;
  final double accuracyM;
}
