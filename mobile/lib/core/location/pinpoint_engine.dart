import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:geolocator/geolocator.dart';

import '../../l10n/app_localizations.dart';
import '../diagnostics/crash_log.dart';
import '../l10n/curb_l10n.dart';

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

/// Which Pinpoint sentence to show. The words live in the l10n ARB files (keys pinpoint*), never in this file.
enum PinpointMessageKind {
  finding,
  here,
  rough,
  weak,
  stale,
  failServiceOff,
  failDenied,
  failDeniedForever,
  failNoFix,
  followOn,
  followOff,
}

/// A Pinpoint status line as data: the sentence kind plus the numbers that go in it (feet, metres, seconds, always whole
/// numbers with Western digits). [text] renders it in any language and puts the numbers in through placeholders, so a
/// translation can never drop or reorder them wrongly.
class PinpointMessage {
  const PinpointMessage(this.kind, {this.ft = 0, this.m = 0, this.seconds = 0});
  final PinpointMessageKind kind;
  final int ft; // accuracy in feet
  final int m; // accuracy in metres
  final int seconds; // age of a stale fix

  String text(AppLocalizations l) => switch (kind) {
        PinpointMessageKind.finding => l.pinpointFinding,
        PinpointMessageKind.here => l.pinpointHere('$ft', '$m'),
        PinpointMessageKind.rough => l.pinpointRough('$ft', '$m'),
        PinpointMessageKind.weak => l.pinpointWeak('$ft', '$m'),
        PinpointMessageKind.stale => l.pinpointStale('$seconds'),
        PinpointMessageKind.failServiceOff => l.pinpointFailServiceOff,
        PinpointMessageKind.failDenied => l.pinpointFailDenied,
        PinpointMessageKind.failDeniedForever => l.pinpointFailDeniedForever,
        PinpointMessageKind.failNoFix => l.pinpointFailNoFix,
        PinpointMessageKind.followOn => l.pinpointFollowOn,
        PinpointMessageKind.followOff => l.pinpointFollowOff,
      };

  @override
  bool operator ==(Object other) => other is PinpointMessage && other.kind == kind && other.ft == ft && other.m == m && other.seconds == seconds;
  @override
  int get hashCode => Object.hash(kind, ft, m, seconds);
  @override
  String toString() => 'PinpointMessage($kind, ft: $ft, m: $m, seconds: $seconds)';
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

  /// What to tell the user about [r], as data: which sentence and the numbers in it. Pure and language-free, so it can be
  /// tested without any text; [PinpointMessage.text] turns it into the user's language.
  static PinpointMessage messageFor(PinpointResult r) {
    final ft = (r.accuracyM * 3.28084).round();
    final m = r.accuracyM.round();
    switch (r.quality) {
      case PinpointQuality.exact:
      case PinpointQuality.good:
        return PinpointMessage(PinpointMessageKind.here, ft: ft, m: m);
      case PinpointQuality.rough:
        return PinpointMessage(PinpointMessageKind.rough, ft: ft, m: m);
      case PinpointQuality.poor:
        return PinpointMessage(PinpointMessageKind.weak, ft: ft, m: m);
      case PinpointQuality.stale:
        return PinpointMessage(PinpointMessageKind.stale, seconds: r.ageSeconds);
    }
  }

  static PinpointMessage failureMessage(PinpointFailure f) => PinpointMessage(switch (f) {
        PinpointFailure.serviceOff => PinpointMessageKind.failServiceOff,
        PinpointFailure.denied => PinpointMessageKind.failDenied,
        PinpointFailure.deniedForever => PinpointMessageKind.failDeniedForever,
        PinpointFailure.noFix => PinpointMessageKind.failNoFix,
      });

  /// Plain-words status line for the map strip, in [l] (default: the app's current language).
  static String describe(PinpointResult r, {AppLocalizations? l}) => messageFor(r).text(l ?? CurbL10n.t);

  static String describeFailure(PinpointFailure f, {AppLocalizations? l}) => failureMessage(f).text(l ?? CurbL10n.t);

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
      // Browsers have no "last known position" (geolocator_web throws), so the web preview samples live readings only.
      if (!kIsWeb) {
        final cached = await Geolocator.getLastKnownPosition();
        if (cached != null) samples.add(_from(cached));
      }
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
