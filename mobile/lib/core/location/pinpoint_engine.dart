import 'dart:async';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';

import '../diagnostics/crash_log.dart';

/// "Pinpoint me": find the user's exact position and snap any map to it, however far the map has been panned.
///
/// The old locate button took one GPS reading and, on a timeout, silently used the last known position (which can be
/// hours old). This engine samples GPS until the fix is accurate or a time limit is reached, refuses to present a stale
/// position as current, and says plainly how accurate the result is. Pure logic, so it is unit-tested without a phone.

enum PinpointFailure { serviceOff, denied, deniedForever, noFix }

enum PinpointQuality { exact, good, rough, poor, stale }

class PinpointSample {
  const PinpointSample({required this.lat, required this.lng, required this.accuracyM, required this.time, this.headingDeg});
  final double lat;
  final double lng;
  final double accuracyM;
  final DateTime time;
  final double? headingDeg; // degrees clockwise from north, only when the device is moving
}

class PinpointResult {
  const PinpointResult({
    required this.lat,
    required this.lng,
    required this.accuracyM,
    required this.quality,
    required this.ageSeconds,
    required this.samples,
    this.headingDeg,
  });
  final double lat;
  final double lng;
  final double accuracyM;
  final PinpointQuality quality;
  final int ageSeconds;
  final int samples;
  final double? headingDeg;

  bool get isStale => quality == PinpointQuality.stale;
  double get zoom => PinpointEngine.zoomForAccuracy(accuracyM);
}

class PinpointEngine {
  PinpointEngine._();

  /// Accuracy (metres) at which sampling stops early.
  static const double targetAccuracyM = 8;
  static const Duration gatherLimit = Duration(seconds: 8);
  static const Duration maxFreshAge = Duration(seconds: 30);
  static const Duration staleAfter = Duration(seconds: 60);

  static bool _valid(PinpointSample s) =>
      s.lat.isFinite &&
      s.lng.isFinite &&
      s.lat.abs() <= 90 &&
      s.lng.abs() <= 180 &&
      !(s.lat == 0 && s.lng == 0) && // the classic "no fix" placeholder
      s.accuracyM.isFinite &&
      s.accuracyM > 0;

  /// Best estimate from [samples], or null when none is usable.
  static PinpointResult? best(List<PinpointSample> samples, DateTime now) {
    final valid = samples.where(_valid).toList();
    if (valid.isEmpty) return null;
    final fresh = valid.where((s) => now.difference(s.time) <= maxFreshAge).toList();
    final pool = fresh.isEmpty ? valid : fresh;
    final minAcc = pool.map((s) => s.accuracyM).reduce(math.min);
    // Keep the samples close in quality to the best one, then weight each by 1 / accuracy^2.
    final cluster = pool.where((s) => s.accuracyM <= minAcc * 1.5 + 1).toList();
    var wSum = 0.0, la = 0.0, ln = 0.0;
    for (final s in cluster) {
      final w = 1 / (s.accuracyM * s.accuracyM);
      wSum += w;
      la += s.lat * w;
      ln += s.lng * w;
    }
    final fused = 1 / math.sqrt(wSum);
    // GPS errors in one burst are correlated, so never claim much better than the best single reading.
    final acc = cluster.length == 1 ? minAcc : math.max(minAcc * 0.7, fused);
    final newest = cluster.map((s) => s.time).reduce((a, b) => a.isAfter(b) ? a : b);
    final age = now.difference(newest).inSeconds.clamp(0, 1 << 30);
    final heading = cluster.where((s) => s.headingDeg != null).toList()
      ..sort((a, b) => b.time.compareTo(a.time));
    return PinpointResult(
      lat: la / wSum,
      lng: ln / wSum,
      accuracyM: acc,
      quality: qualityFor(acc, ageSeconds: age, wasStalePool: fresh.isEmpty),
      ageSeconds: age,
      samples: cluster.length,
      headingDeg: heading.isEmpty ? null : heading.first.headingDeg,
    );
  }

  static PinpointQuality qualityFor(double accuracyM, {required int ageSeconds, bool wasStalePool = false}) {
    if (wasStalePool || ageSeconds > staleAfter.inSeconds) return PinpointQuality.stale;
    if (accuracyM <= 8) return PinpointQuality.exact;
    if (accuracyM <= 20) return PinpointQuality.good;
    if (accuracyM <= 50) return PinpointQuality.rough;
    return PinpointQuality.poor;
  }

  /// Closer in when the fix is tight, wider when it is loose, so the accuracy circle is always on screen.
  static double zoomForAccuracy(double accuracyM) {
    if (accuracyM <= 8) return 18.5;
    if (accuracyM <= 20) return 18;
    if (accuracyM <= 50) return 17;
    return 16;
  }

  /// Plain-words status line for the map strip.
  static String describe(PinpointResult r) {
    final ft = (r.accuracyM * 3.28084).round();
    final m = r.accuracyM.round();
    switch (r.quality) {
      case PinpointQuality.exact:
        return 'You are here, within about $ft ft ($m m).';
      case PinpointQuality.good:
        return 'You are here, within about $ft ft ($m m).';
      case PinpointQuality.rough:
        return 'Rough position, within about $ft ft ($m m). Move into the open and tap again for a better fix.';
      case PinpointQuality.poor:
        return 'Weak signal: the position could be off by $ft ft ($m m). Move into the open and tap again.';
      case PinpointQuality.stale:
        return 'This is an older position (${r.ageSeconds}s old), not your live location. Tap again once the signal returns.';
    }
  }

  static String describeFailure(PinpointFailure f) {
    switch (f) {
      case PinpointFailure.serviceOff:
        return 'Location is turned off on this phone. Turn it on, then tap the locate button.';
      case PinpointFailure.denied:
        return 'Location permission was not granted. Tap the locate button again to allow it.';
      case PinpointFailure.deniedForever:
        return 'Location permission is blocked. Allow it in the phone Settings for this app, then tap again.';
      case PinpointFailure.noFix:
        return 'No position yet. Move into the open and tap the locate button again.';
    }
  }

  /// Collect samples from [stream] until one reaches [target] accuracy or [limit] passes.
  static Future<List<PinpointSample>> gather(
    Stream<PinpointSample> stream, {
    double target = targetAccuracyM,
    Duration limit = gatherLimit,
  }) async {
    final out = <PinpointSample>[];
    final done = Completer<void>();
    late StreamSubscription<PinpointSample> sub;
    final timer = Timer(limit, () {
      if (!done.isCompleted) done.complete();
    });
    sub = stream.listen((s) {
      out.add(s);
      if (_valid(s) && s.accuracyM <= target && !done.isCompleted) done.complete();
    }, onError: (Object _) {
      if (!done.isCompleted) done.complete();
    }, onDone: () {
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    timer.cancel();
    await sub.cancel();
    return out;
  }
}

class PinpointOutcome {
  const PinpointOutcome.ok(this.result) : failure = null;
  const PinpointOutcome.fail(this.failure) : result = null;
  final PinpointResult? result;
  final PinpointFailure? failure;
}

abstract class PinpointSource {
  Future<PinpointOutcome> locate();
}

class GeolocatorPinpointSource implements PinpointSource {
  @override
  Future<PinpointOutcome> locate() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return const PinpointOutcome.fail(PinpointFailure.serviceOff);
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.deniedForever) return const PinpointOutcome.fail(PinpointFailure.deniedForever);
      if (perm == LocationPermission.denied) return const PinpointOutcome.fail(PinpointFailure.denied);

      final samples = <PinpointSample>[];
      // A cached position is useful only as a labelled fallback: its timestamp is kept, so it is flagged stale when old.
      final cached = await Geolocator.getLastKnownPosition();
      if (cached != null) samples.add(_from(cached));
      final live = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, distanceFilter: 0),
      ).map(_from);
      samples.addAll(await PinpointEngine.gather(live));
      final r = PinpointEngine.best(samples, DateTime.now());
      return r == null ? const PinpointOutcome.fail(PinpointFailure.noFix) : PinpointOutcome.ok(r);
    } catch (e, st) {
      CrashLog.recordError('pinpoint', e, st);
      return const PinpointOutcome.fail(PinpointFailure.noFix);
    }
  }

  static PinpointSample _from(Position p) => PinpointSample(
        lat: p.latitude,
        lng: p.longitude,
        accuracyM: p.accuracy,
        time: p.timestamp,
        headingDeg: p.speed > 1 && p.heading.isFinite && p.heading >= 0 ? p.heading : null,
      );
}
