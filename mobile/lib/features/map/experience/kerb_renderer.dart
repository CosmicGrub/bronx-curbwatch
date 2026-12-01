import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../../core/diagnostics/crash_log.dart';
import 'kerb_layers.dart';
import 'map_motion_spec.dart';

/// Draws the kerb lines and the pulsing halo around the parked car as runtime GeoJSON layers (Team M, M0 + M1).
///
/// Everything here is best-effort decoration: any plugin error is logged and the screen keeps the dot-based map, which is
/// the tested path. Nothing in this file touches a verdict. Not device-tested; see docs/MASTERFILE.md section 23.
class KerbRenderer {
  KerbRenderer(this._ctl, {this.spec = const MapMotionSpec(), this.dark = false});

  /// True on the night basemap: the casing turns light so the coloured line stays readable on a dark map.
  final bool dark;
  final MapLibreMapController _ctl;
  final MapMotionSpec spec;

  bool _installed = false;
  bool _failed = false;
  bool _installing = false; // true from the first add* call, so a half-finished install can still be cleaned up
  bool _hasCar = false;
  Timer? _tick;
  Stopwatch? _clock;
  int _burstEndsMs = 0;

  bool get installed => _installed;

  Future<bool> _install() async {
    if (_installed) return true;
    if (_failed) return false;
    _installing = true;
    try {
      await _ctl.addGeoJsonSource(KerbIds.source, buildKerbGeoJson(const []));
      await _ctl.addGeoJsonSource(KerbIds.carSource, buildCarGeoJson(null, null));
      // Casing first (wider, dark) so the coloured line stays readable on every basemap colour.
      await _ctl.addLineLayer(
        KerbIds.source,
        KerbIds.casing,
        LineLayerProperties(lineColor: dark ? '#FFFFFF' : '#101418', lineWidth: 7.0, lineOpacity: dark ? 0.45 : 0.55, lineCap: 'round', lineJoin: 'round'),
        enableInteraction: false,
      );
      await _ctl.addLineLayer(
        KerbIds.source,
        KerbIds.line,
        const LineLayerProperties(lineColor: ['get', 'color'], lineWidth: 4.5, lineOpacity: 0.95, lineCap: 'round', lineJoin: 'round'),
        enableInteraction: false,
      );
      await _ctl.addCircleLayer(
        KerbIds.carSource,
        KerbIds.carHalo,
        const CircleLayerProperties(circleRadius: 18.0, circleColor: '#4DA3FF', circleOpacity: 0.4, circleBlur: 0.6, circleStrokeWidth: 2.0, circleStrokeColor: '#FFFFFF'),
        enableInteraction: false,
      );
      _installed = true;
      return true;
    } catch (e, st) {
      _failed = true; // do not retry every redraw; the dot map keeps working
      CrashLog.recordError('kerb layers install', e, st);
      await _removeAll(); // a partial install must not leave a casing layer or sources behind
      return false;
    }
  }

  /// Replaces the line and car data. No-op (and no crash) if the layers could not be installed.
  Future<void> update(List<KerbInput> items, {double? carLat, double? carLng}) async {
    if (!await _install()) return;
    try {
      await _ctl.setGeoJsonSource(KerbIds.source, buildKerbGeoJson(items));
      await _ctl.setGeoJsonSource(KerbIds.carSource, buildCarGeoJson(carLat, carLng));
      _hasCar = carLat != null && carLng != null && carLat.isFinite && carLng.isFinite;
    } catch (e, st) {
      CrashLog.recordError('kerb layers update', e, st);
    }
  }

  /// Removes every layer and source this renderer added (setting turned off, or the screen is closing).
  Future<void> remove() async {
    stopPulse();
    if (!_installed && !_installing) return;
    await _removeAll();
  }

  Future<void> _removeAll() async {
    _installed = false;
    _installing = false;
    for (final l in KerbIds.all) {
      try {
        await _ctl.removeLayer(l);
      } catch (_) {
        // silent-ok: the layer may already be gone after a style reload; the goal is "not there".
      }
    }
    for (final s in [KerbIds.source, KerbIds.carSource]) {
      try {
        await _ctl.removeSource(s);
      } catch (_) {
        // silent-ok: same as above.
      }
    }
  }

  /// Pulses the halo for [MapMotionSpec.idleStopMs], then settles to a still ring. Never runs under reduce-motion, and
  /// stops by itself when the app is not in the foreground, so it cannot drain the battery in a pocket.
  void pulseBurst({required bool reduceMotion}) {
    if (!_installed) return;
    if (reduceMotion || !_hasCar) { // nothing to pulse without a parked car, so no timer runs
      stopPulse();
      _applyHalo(0);
      return;
    }
    _clock ??= Stopwatch()..start();
    _burstEndsMs = _clock!.elapsedMilliseconds + spec.idleStopMs;
    _tick ??= Timer.periodic(Duration(milliseconds: spec.frameIntervalMs), (_) {
      final now = _clock!.elapsedMilliseconds;
      final fg = WidgetsBinding.instance.lifecycleState;
      if (now >= _burstEndsMs || (fg != null && fg != AppLifecycleState.resumed)) {
        stopPulse();
        _applyHalo(0);
        return;
      }
      _applyHalo(spec.pulse(now, reduceMotion: false));
    });
  }

  void stopPulse() {
    _tick?.cancel();
    _tick = null;
  }

  void _applyHalo(double intensity) {
    final h = haloAt(intensity);
    unawaited(_ctl
        .setLayerProperties(
          KerbIds.carHalo,
          CircleLayerProperties(circleRadius: h.radius, circleColor: '#4DA3FF', circleOpacity: h.opacity, circleBlur: 0.6, circleStrokeWidth: 2.0, circleStrokeColor: '#FFFFFF'),
        )
        .catchError((Object e, StackTrace st) {
      stopPulse(); // a failing property update must not repeat 24 times a second
      CrashLog.recordError('kerb halo', e, st);
    }));
  }
}
