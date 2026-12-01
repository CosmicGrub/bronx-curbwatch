import 'geo_utils.dart';

/// Pure, deterministic state machine for motion-based parking detection (R3).
///
/// No platform code, no timers and no I/O: callers feed it events (activity transitions, car connect /
/// disconnect, speed samples, session changes) and call [tick] periodically; it returns the decisions.
/// The clock is injected so every debounce rule is unit-testable.
///
/// Decisions:
///  * [PossibleParking]: driving ended (vehicle -> not vehicle, or Android Auto disconnected) and the
///    car stayed stopped for the debounce window. A traffic light or a short stop never qualifies because
///    (a) a stop that ends with vehicle motion inside the window cancels the candidate, (b) a speed sample
///    above [ParkingDetectorConfig.resumeSpeedMps] cancels it, and (c) the preceding drive must have lasted
///    at least [ParkingDetectorConfig.minDrive].
///  * [OfferEndSession]: while a parking session is active, driving resumed (or the car reconnected and
///    moved away) so the app may offer to end the session. It is only an offer; nothing is ended here.

enum MotionActivity { inVehicle, onBicycle, walking, running, still, unknown }

enum TransitionKind { enter, exit }

enum ParkingSignal { motion, androidAuto }

enum EndOfferReason { driveResumed, carReconnected }

class ActivityTransition {
  const ActivityTransition({required this.activity, required this.kind, required this.at, this.lat, this.lng, this.accuracyM, this.fixAgeMs});

  final MotionActivity activity;
  final TransitionKind kind;
  final DateTime at; // real instant
  final double? lat; // last known location captured by the native receiver
  final double? lng;
  final double? accuracyM;
  final int? fixAgeMs; // age of the captured location when the event fired

  static MotionActivity activityFromName(String? n) => switch (n) {
        'in_vehicle' => MotionActivity.inVehicle,
        'on_bicycle' => MotionActivity.onBicycle,
        'walking' || 'on_foot' => MotionActivity.walking,
        'running' => MotionActivity.running,
        'still' => MotionActivity.still,
        _ => MotionActivity.unknown,
      };

  /// Parses the native event map (`ActivityTransitionReceiver.kt`). Returns null for malformed input.
  static ActivityTransition? fromMap(Map<Object?, Object?> m) {
    final kind = m['transition'];
    if (kind != 'enter' && kind != 'exit') return null;
    final ts = m['timestampMs'];
    if (ts is! num || !ts.isFinite) return null;
    final actName = m['activity'];
    final act = activityFromName(actName is String ? actName : null);
    if (act == MotionActivity.unknown) return null;
    double? d(Object? v) => v is num && v.isFinite ? v.toDouble() : null; // a wrongly typed or NaN field must not throw
    final lat = d(m['lat']), lng = d(m['lng']);
    final hasPoint = lat != null && lng != null && lat.abs() <= 90 && lng.abs() <= 180;
    final age = m['fixAgeMs'];
    return ActivityTransition(
      activity: act,
      kind: kind == 'enter' ? TransitionKind.enter : TransitionKind.exit,
      at: DateTime.fromMillisecondsSinceEpoch(ts.toInt(), isUtc: true),
      lat: hasPoint ? lat : null,
      lng: hasPoint ? lng : null,
      accuracyM: d(m['accuracyM']),
      fixAgeMs: age is num && age.isFinite ? age.toInt() : null,
    );
  }
}

class ParkingDetectorConfig {
  const ParkingDetectorConfig({
    this.minStop = const Duration(minutes: 2),
    this.carDisconnectConfirm = const Duration(seconds: 30),
    this.minDrive = const Duration(seconds: 60),
    this.resumeSpeedMps = 4.0,
    this.driveResumeConfirm = const Duration(seconds: 45),
    this.carReconnectConfirm = const Duration(seconds: 90),
    this.resumeMoveM = 40,
    this.resumeGiveUp = const Duration(minutes: 10),
    this.resumeRecheck = const Duration(seconds: 15),
    this.maxEventAge = const Duration(minutes: 30),
    this.duplicateRadiusM = 60,
    this.duplicateWindow = const Duration(minutes: 20),
    this.sessionNearM = 40,
  });

  /// Stillness (not in a vehicle) required after "driving ended" before asking. Default 2 minutes.
  final Duration minStop;

  /// Shorter confirmation after an Android Auto disconnect (a strong, explicit signal).
  final Duration carDisconnectConfirm;

  /// A parking candidate needs a preceding drive at least this long (ignores sitting in a parked car).
  final Duration minDrive;

  /// A speed sample above this (m/s, about 9 mph) means the car is moving again: cancel the candidate.
  final double resumeSpeedMps;

  /// Continuous in-vehicle time before offering to end an active session.
  final Duration driveResumeConfirm;

  /// Wait after a car reconnect before offering to end an active session.
  final Duration carReconnectConfirm;

  /// When a location check is available, the car must be this far from the session pin to offer to end it.
  final double resumeMoveM;

  /// Drop a pending end-offer that never satisfied [resumeMoveM] after this long.
  final Duration resumeGiveUp;

  /// While an end-offer is due but the car has not moved [resumeMoveM] yet, re-check no more often than this.
  /// (Without it the deadline stays in the past and the caller would poll GPS every second for up to [resumeGiveUp].)
  final Duration resumeRecheck;

  /// Candidates older than this when they finally confirm are discarded (stale queued events).
  final Duration maxEventAge;

  /// Do not prompt again for a spot within this radius of the last prompt for [duplicateWindow].
  final double duplicateRadiusM;
  final Duration duplicateWindow;

  /// A candidate within this distance of the active session's pin is the same spot: no prompt.
  final double sessionNearM;
}

sealed class DetectorOutput {
  const DetectorOutput();
}

class PossibleParking extends DetectorOutput {
  const PossibleParking({required this.signal, required this.at, this.lat, this.lng, this.accuracyM, this.fixAgeMs});
  final ParkingSignal signal;
  final DateTime at; // when driving ended
  final double? lat; // null = no captured location; the caller should take a fresh fix
  final double? lng;
  final double? accuracyM;
  final int? fixAgeMs;
  bool get hasLocation => lat != null && lng != null;

  /// A captured location older than 60 s or coarser than 50 m may be far from the car: take a fresh GPS fix instead.
  static bool needsFreshFix({int? fixAgeMs, double? accuracyM}) => (fixAgeMs != null && fixAgeMs > 60000) || (accuracyM != null && accuracyM > 50);
  bool get isCoarseOrStale => needsFreshFix(fixAgeMs: fixAgeMs, accuracyM: accuracyM);
}

class OfferEndSession extends DetectorOutput {
  const OfferEndSession({required this.reason, required this.at, required this.sessionId});
  final EndOfferReason reason;
  final DateTime at;
  final String sessionId;
}

class ActiveSessionRef {
  const ActiveSessionRef({required this.id, required this.lat, required this.lng});
  final String id;
  final double lat;
  final double lng;
}

class _Candidate {
  _Candidate({required this.since, required this.signal, required this.confirm, this.lat, this.lng, this.accuracyM, this.fixAgeMs});
  DateTime since;
  ParkingSignal signal;
  Duration confirm;
  double? lat, lng, accuracyM;
  int? fixAgeMs;
  DateTime get due => since.add(confirm);
}

class _Resume {
  _Resume({required this.since, required this.reason, required this.confirm});
  final DateTime since;
  EndOfferReason reason;
  final Duration confirm;
  DateTime? nextCheck; // set after a due check that found the car still at the pin
  DateTime get due => nextCheck ?? since.add(confirm);
}

class ParkingDetector {
  ParkingDetector({this.config = const ParkingDetectorConfig(), DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final ParkingDetectorConfig config;
  final DateTime Function() _clock;

  bool _inVehicle = false;
  DateTime? _driveStart;
  _Candidate? _candidate;
  _Resume? _resume;
  ActiveSessionRef? _session;
  String? _offeredFor; // session id already offered, to offer once per session
  ({double lat, double lng, DateTime at})? _lastPrompt;

  bool get isInVehicle => _inVehicle;
  bool get hasCandidate => _candidate != null;
  bool get hasPendingEndOffer => _resume != null;

  /// True when a pending end-offer is due and the caller should pass a fresh location to [tick].
  bool get needsLocationCheck {
    final r = _resume;
    return r != null && !_clock().isBefore(r.due);
  }

  /// Earliest instant at which [tick] could produce something; null when nothing is pending.
  DateTime? get nextDeadline {
    final a = _candidate?.due, b = _resume?.due;
    if (a == null) return b;
    if (b == null) return a;
    return a.isBefore(b) ? a : b;
  }

  void setActiveSession(ActiveSessionRef? s) {
    if (s?.id != _session?.id) {
      _resume = null;
      _offeredFor = null;
    }
    _session = s;
    if (s != null) {
      // A candidate that appears to be the session's own spot is the same parking: drop it.
      final c = _candidate;
      if (c != null && c.lat != null && c.lng != null && haversineM(c.lat!, c.lng!, s.lat, s.lng) <= config.sessionNearM) _candidate = null;
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Inputs
  // ----------------------------------------------------------------------------------------------

  List<DetectorOutput> onActivity(ActivityTransition t) {
    final out = <DetectorOutput>[];
    final isVeh = t.activity == MotionActivity.inVehicle;
    if (t.kind == TransitionKind.enter) {
      if (isVeh) {
        _enterVehicle(t.at);
      } else {
        // Entering any non-vehicle activity means the vehicle phase has ended (activity types are exclusive).
        if (_inVehicle) _leaveVehicle(t);
        _cancelResume();
      }
    } else if (isVeh) {
      _leaveVehicle(t);
      _cancelResume();
    }
    return out;
  }

  /// Android Auto (or other car-surface) connection change. [lat]/[lng] are the phone's position when it happened.
  List<DetectorOutput> onCarConnection({required bool connected, required DateTime at, double? lat, double? lng, double? accuracyM}) {
    if (!connected) {
      // Disconnect: strong "I just parked" signal, confirmed over a short window.
      _cancelResume();
      final c = _candidate;
      if (c != null) {
        // Already a motion candidate: keep its earlier location, upgrade the signal and shorten the wait.
        c.signal = ParkingSignal.androidAuto;
        if (config.carDisconnectConfirm < c.confirm) c.confirm = config.carDisconnectConfirm;
        c.lat ??= lat;
        c.lng ??= lng;
        c.accuracyM ??= accuracyM;
      } else {
        _candidate = _Candidate(since: at, signal: ParkingSignal.androidAuto, confirm: config.carDisconnectConfirm, lat: lat, lng: lng, accuracyM: accuracyM);
      }
      _inVehicle = false;
      _driveStart = null;
    } else {
      // Reconnect inside the debounce window is a cable glitch, not a parking event.
      if (_candidate != null) _candidate = null;
      if (_session != null) _startResume(at, EndOfferReason.carReconnected, config.carReconnectConfirm);
    }
    return const [];
  }

  /// A speed sample in m/s. Moving fast again cancels a pending parking candidate and arms the end-offer.
  List<DetectorOutput> onSpeed(double mps, DateTime at) {
    if (mps >= config.resumeSpeedMps) {
      _candidate = null;
      if (!_inVehicle) {
        _inVehicle = true;
        _driveStart = at;
      }
      if (_session != null) _startResume(at, EndOfferReason.driveResumed, config.driveResumeConfirm);
    }
    return const [];
  }

  /// Evaluate deadlines. [current] is a fresh location (used for end-offers when [needsLocationCheck]).
  List<DetectorOutput> tick({({double lat, double lng})? current}) {
    final now = _clock();
    final out = <DetectorOutput>[];

    final c = _candidate;
    if (c != null && !now.isBefore(c.due)) {
      _candidate = null;
      final p = _confirm(c, now);
      if (p != null) out.add(p);
    }

    final r = _resume;
    final s = _session;
    if (r != null && s != null && !now.isBefore(r.due)) {
      var offer = false;
      if (current == null) {
        // No location check available: the activity / car signal alone is good enough for an offer.
        offer = true;
      } else if (haversineM(current.lat, current.lng, s.lat, s.lng) >= config.resumeMoveM) {
        offer = true;
      } else if (now.difference(r.since) >= config.resumeGiveUp) {
        _resume = null; // never moved: it was only sitting in the car
      } else {
        // Still at the pin: look again in 15 s, not every second (a past deadline would keep GPS polling for the whole give-up window).
        r.nextCheck = now.add(const Duration(seconds: 15));
      }
      if (offer && _offeredFor != s.id) {
        _offeredFor = s.id;
        _resume = null;
        out.add(OfferEndSession(reason: r.reason, at: r.since, sessionId: s.id));
      } else if (offer) {
        _resume = null;
      }
    }
    return out;
  }

  // ----------------------------------------------------------------------------------------------
  // Internals
  // ----------------------------------------------------------------------------------------------

  void _enterVehicle(DateTime at) {
    if (!_inVehicle) {
      _inVehicle = true;
      _driveStart = at;
    }
    // Driving resumed inside the debounce window: traffic light / short stop, not a parking event.
    _candidate = null;
    if (_session != null) _startResume(at, EndOfferReason.driveResumed, config.driveResumeConfirm);
  }

  void _leaveVehicle(ActivityTransition t) {
    final start = _driveStart;
    final drove = start != null ? t.at.difference(start) : Duration.zero;
    _inVehicle = false;
    _driveStart = null;
    if (start == null || drove < config.minDrive) return; // sat in the car, or the drive was too short to matter
    final c = _candidate;
    if (c != null) {
      // An Android Auto candidate already exists: keep it, fill missing location.
      c.lat ??= t.lat;
      c.lng ??= t.lng;
      c.accuracyM ??= t.accuracyM;
      c.fixAgeMs ??= t.fixAgeMs;
      return;
    }
    _candidate = _Candidate(since: t.at, signal: ParkingSignal.motion, confirm: config.minStop, lat: t.lat, lng: t.lng, accuracyM: t.accuracyM, fixAgeMs: t.fixAgeMs);
  }

  void _startResume(DateTime at, EndOfferReason reason, Duration confirm) {
    if (_session == null || _offeredFor == _session!.id) return;
    final r = _resume;
    if (r == null) {
      _resume = _Resume(since: at, reason: reason, confirm: confirm);
    } else if (reason == EndOfferReason.carReconnected) {
      r.reason = reason;
    }
  }

  void _cancelResume() => _resume = null;

  PossibleParking? _confirm(_Candidate c, DateTime now) {
    if (now.difference(c.since) > config.maxEventAge) return null; // stale (e.g. queued while the app was dead)
    final s = _session;
    if (s != null && c.lat != null && c.lng != null && haversineM(c.lat!, c.lng!, s.lat, s.lng) <= config.sessionNearM) return null;
    final lp = _lastPrompt;
    if (lp != null && c.lat != null && c.lng != null && now.difference(lp.at) < config.duplicateWindow && haversineM(c.lat!, c.lng!, lp.lat, lp.lng) <= config.duplicateRadiusM) {
      return null;
    }
    if (c.lat != null && c.lng != null) _lastPrompt = (lat: c.lat!, lng: c.lng!, at: now);
    return PossibleParking(signal: c.signal, at: c.since, lat: c.lat, lng: c.lng, accuracyM: c.accuracyM, fixAgeMs: c.fixAgeMs);
  }
}
