import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../models/curb_models.dart';
import '../storage/local_curb_db.dart';
import 'foreground_gate.dart';
import 'geo_utils.dart';
import '../diagnostics/crash_log.dart';

class WifiObservation {
  const WifiObservation({required this.ssid, required this.bssid, required this.rssi, required this.mc});
  final String? ssid;
  final String bssid;
  final int rssi;
  final bool mc;

  bool get isLinkNyc => (ssid ?? '').toLowerCase().contains('linknyc');
}

class RttMeasurement {
  const RttMeasurement({required this.bssid, required this.distanceM, required this.stdDevM, required this.rssi});
  final String bssid;
  final double distanceM;
  final double stdDevM;
  final int rssi;
}

/// Native Wi-Fi scan + IEEE 802.11mc ranging (Android `WifiRttManager`).
abstract class RfProbe {
  Future<List<WifiObservation>> scan();
  Future<List<RttMeasurement>> range(List<String> bssids);
}

class NativeRfProbe implements RfProbe {
  NativeRfProbe([MethodChannel? c]) : _c = c ?? const MethodChannel('com.bronxcurbwatch/rtt');
  final MethodChannel _c;

  @override
  Future<List<WifiObservation>> scan() async {
    try {
      final r = await _c.invokeListMethod<Map<Object?, Object?>>('scan') ?? const [];
      return [
        for (final m in r)
          if (m['bssid'] != null)
            WifiObservation(
              ssid: m['ssid'] as String?,
              bssid: (m['bssid'] as String).toLowerCase(),
              rssi: (m['rssi'] as num).toInt(),
              mc: (m['mc'] as bool?) ?? false,
            ),
      ];
    } on PlatformException catch (e, st) { CrashLog.recordError('positioning fusion engine', e, st);
      return const [];
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return const [];
    }
  }

  @override
  Future<List<RttMeasurement>> range(List<String> bssids) async {
    try {
      final r = await _c.invokeListMethod<Map<Object?, Object?>>('range', {'bssids': bssids}) ?? const [];
      return [
        for (final m in r)
          if (m['bssid'] != null)
            RttMeasurement(
              bssid: (m['bssid'] as String).toLowerCase(),
              distanceM: (m['distanceMm'] as num) / 1000.0,
              stdDevM: (m['stdDevMm'] as num) / 1000.0,
              rssi: (m['rssi'] as num?)?.toInt() ?? -70,
            ),
      ];
    } on PlatformException catch (e, st) { CrashLog.recordError('positioning fusion engine', e, st);
      return const [];
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return const [];
    }
  }
}

abstract class GpsSource {
  Future<({double lat, double lng, double accuracyM})?> currentFix();
}

class GeolocatorGps implements GpsSource {
  /// True when the last fix came from a mock-location provider (developer option or a spoofing app). A fix like that cannot say
  /// which side of a street the car is on, so the side is left unconfirmed.
  static bool lastMocked = false;

  @override
  Future<({double lat, double lng, double accuracyM})?> currentFix() async {
    // No background location permission is held: never read (or prompt) while the app is not on screen.
    if (!ForegroundGate.isForeground) return null;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
      Position? p;
      try {
        p = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 8)),
        );
      } catch (_) {
        // silent-ok: a GPS timeout is routine indoors/in tunnels; falling back to the last known fix is the designed behaviour.
        p = await Geolocator.getLastKnownPosition();
      }
      lastMocked = p?.isMocked ?? false;
      return p == null ? null : (lat: p.latitude, lng: p.longitude, accuracyM: p.accuracy);
    } catch (e, st) {
      CrashLog.recordError('location fix', e, st);
      return null;
    }
  }
}

enum FixMethod { gpsOnly, linkSnap, rttSnap, userFlip }

class FusedFix {
  const FusedFix({
    required this.lat,
    required this.lng,
    required this.accuracyM,
    required this.segment,
    required this.segmentDistanceM,
    required this.method,
    required this.confidence,
    required this.ambiguous,
    required this.anchor,
    required this.candidates,
  });

  final double lat;
  final double lng;
  final double accuracyM;
  final CurbSegment? segment;
  final double? segmentDistanceM;
  final FixMethod method;
  final double confidence; // 0..1
  final bool ambiguous; // top two candidates are opposite curbs of the same block: prompt the 1-tap flip
  final LinkAnchor? anchor;
  final List<({CurbSegment segment, double distanceM})> candidates;
}

/// Pure scoring used by the engine (and unit-tested without any plugins).
class FusionMath {
  FusionMath._();

  /// Free-space path loss, ref -40 dBm at 1 m, exponent 2.7 (street canyon).
  static double rssiToRangeM(int rssi) => math.pow(10, (-40 - rssi) / (10 * 2.7)).toDouble();

  /// GPS accuracy (metres) beyond which the street side is not trusted without a Wi-Fi anchor.
  static const poorGpsM = 25.0;

  static FusedFix fuse({
    required double lat,
    required double lng,
    required double accuracyM,
    required List<({CurbSegment segment, double distanceM})> candidates,
    required List<LinkAnchor> anchors,
    List<WifiObservation> observations = const [],
    List<RttMeasurement> rtt = const [],
    bool mocked = false,
  }) {
    if (candidates.isEmpty) {
      return FusedFix(
        lat: lat, lng: lng, accuracyM: accuracyM, segment: null, segmentDistanceM: null, method: FixMethod.gpsOnly,
        confidence: 0, ambiguous: false, anchor: null, candidates: const [],
      );
    }
    final sigma = math.max(accuracyM, 8.0);
    final score = <String, double>{for (final c in candidates) c.segment.segmentId: math.pow(c.distanceM / sigma, 2).toDouble()};

    // ---- RF evidence -----------------------------------------------------------------------------
    LinkAnchor? usedAnchor;
    double? rangeM;
    double rangeSigma = 6;
    var method = FixMethod.gpsOnly;
    final byBssid = {for (final a in anchors) if (a.bssid != null) a.bssid!: a};

    // 1) IEEE 802.11mc RTT against a known BSSID: best evidence
    for (final m in rtt) {
      final a = byBssid[m.bssid];
      if (a == null) continue;
      if (usedAnchor == null || m.distanceM < (rangeM ?? double.infinity)) {
        usedAnchor = a;
        rangeM = m.distanceM;
        rangeSigma = math.max(m.stdDevM, 1.5);
        method = FixMethod.rttSnap;
      }
    }
    // 2) known BSSID with RSSI only
    if (usedAnchor == null) {
      for (final o in observations) {
        final a = byBssid[o.bssid];
        if (a == null) continue;
        final r = rssiToRangeM(o.rssi);
        if (usedAnchor == null || r < (rangeM ?? double.infinity)) {
          usedAnchor = a;
          rangeM = r;
          rangeSigma = 0.5 * r + 3;
          method = FixMethod.linkSnap;
        }
      }
    }
    // 3) LinkNYC SSID seen very strongly, BSSID unpublished: nearest kiosk to the GPS fix
    if (usedAnchor == null) {
      final strong = observations.where((o) => o.isLinkNyc && o.rssi >= -62).toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
      if (strong.isNotEmpty && anchors.isNotEmpty) {
        final nearest = anchors.reduce((a, b) =>
            haversineM(lat, lng, a.lat, a.lng) <= haversineM(lat, lng, b.lat, b.lng) ? a : b);
        if (haversineM(lat, lng, nearest.lat, nearest.lng) <= 45) {
          usedAnchor = nearest;
          rangeM = rssiToRangeM(strong.first.rssi);
          rangeSigma = 0.5 * rangeM + 4;
          method = FixMethod.linkSnap;
        }
      }
    }

    if (usedAnchor != null && rangeM != null) {
      for (final c in candidates) {
        final lateral = LocalCurbDb.lineDistanceM(c.segment, usedAnchor.lat, usedAnchor.lng);
        // The car cannot be farther from the kiosk than the measured range (+2 sigma): eliminate impossible curbs.
        if (lateral > rangeM + 2 * rangeSigma + 2) score[c.segment.segmentId] = score[c.segment.segmentId]! + 25;
        // A short range means the car is on the kiosk's own sidewalk.
        if (rangeM < 25 && c.segment.segmentId == usedAnchor.segmentId) score[c.segment.segmentId] = score[c.segment.segmentId]! - 2.5;
      }
    }

    final ranked = candidates.toList()..sort((a, b) => score[a.segment.segmentId]!.compareTo(score[b.segment.segmentId]!));
    final best = ranked.first;
    final second = ranked.length > 1 ? ranked[1] : null;
    final margin = second == null ? 5.0 : score[second.segment.segmentId]! - score[best.segment.segmentId]!;
    final oppositePair = second != null && best.segment.oppositeSegmentId == second.segment.segmentId;
    // Parking-side trust: a street is about 15 to 20 m wide, so a GPS fix worse than [poorGpsM] with no Wi-Fi anchor to back it
    // cannot choose a curb, and a mock-location fix cannot be trusted at all. Both leave the side unconfirmed (the Flip prompt).
    final untrusted = mocked || (usedAnchor == null && accuracyM > poorGpsM && second != null && second.distanceM < accuracyM * 2);
    final ambiguous = oppositePair && (margin < 2.0 || untrusted);
    var confidence = 1 - math.exp(-math.max(margin, 0) / 2.0);
    if (method == FixMethod.gpsOnly) confidence = math.min(confidence, 0.7);
    if (untrusted) confidence = math.min(confidence, 0.3); // a caller reading confidence must not see a sure fix either

    return FusedFix(
      lat: lat,
      lng: lng,
      accuracyM: accuracyM,
      segment: best.segment,
      segmentDistanceM: best.distanceM,
      method: method,
      confidence: confidence.clamp(0.0, 1.0),
      ambiguous: ambiguous,
      anchor: usedAnchor,
      candidates: ranked,
    );
  }
}

/// GPS + LinkNYC Wi-Fi (BSSID / RSSI / RTT) fusion that resolves *which side of the street* the car is on.
class PositioningFusionEngine {
  PositioningFusionEngine({required this.db, RfProbe? rf, GpsSource? gps})
      : rf = rf ?? NativeRfProbe(),
        gps = gps ?? GeolocatorGps();

  final LocalCurbDb db;
  final RfProbe rf;
  final GpsSource gps;

  /// One-shot fused fix. Pass [lat]/[lng] to fuse a known position (e.g. a Bluetooth-disconnect location).
  Future<FusedFix?> resolve({double? lat, double? lng, double? accuracyM}) async {
    var la = lat, ln = lng, acc = accuracyM ?? 20.0;
    // The mock flag belongs to the fix read in THIS call; a position handed in (a Bluetooth-disconnect location) carries none.
    var mockedNow = false;
    if (la == null || ln == null) {
      GeolocatorGps.lastMocked = false;
      final g = await gps.currentFix();
      if (g == null) return null;
      mockedNow = gps is GeolocatorGps && GeolocatorGps.lastMocked;
      la = g.lat;
      ln = g.lng;
      acc = g.accuracyM;
    }
    final radius = (acc * 2).clamp(35.0, 120.0);
    final candidates = await db.segmentsNear(la, ln, radiusM: radius, limit: 12);
    final anchors = await db.anchorsNear(la, ln, radiusM: radius + 40);

    var observations = const <WifiObservation>[];
    var rtt = const <RttMeasurement>[];
    if (anchors.isNotEmpty) {
      observations = await rf.scan();
      final known = anchors.where((a) => a.bssid != null).map((a) => a.bssid!).toSet();
      final mcSeen = observations.where((o) => o.mc && (known.contains(o.bssid) || o.isLinkNyc)).map((o) => o.bssid).toList();
      if (mcSeen.isNotEmpty) rtt = await rf.range(mcSeen);
    }
    return FusionMath.fuse(
      lat: la, lng: ln, accuracyM: acc, candidates: candidates, anchors: anchors, observations: observations, rtt: rtt,
      mocked: mockedNow,
    );
  }

  /// 1-tap curb-side flip: re-point a fix at the opposite curb of the same block.
  Future<FusedFix> flipSide(FusedFix fix) async {
    final opp = fix.segment?.oppositeSegmentId;
    if (opp == null) return fix;
    final seg = await db.segment(opp);
    if (seg == null) return fix;
    return FusedFix(
      lat: fix.lat, lng: fix.lng, accuracyM: fix.accuracyM, segment: seg,
      segmentDistanceM: LocalCurbDb.lineDistanceM(seg, fix.lat, fix.lng),
      method: FixMethod.userFlip, confidence: 1, ambiguous: false, anchor: fix.anchor, candidates: fix.candidates,
    );
  }
}
