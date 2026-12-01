import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../automotive/automotive_bridge.dart';
import '../engine/rule_evaluator.dart';
import '../location/bluetooth_auto_pin_service.dart';
import '../location/geo_utils.dart';
import '../location/meter_drift_guard.dart';
import '../location/positioning_fusion_engine.dart';
import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../models/vehicle_profile.dart';
import '../notifications/alarm_scheduler.dart';
import '../voice/voice_readout.dart';
import '../ocr/receipt_ocr_service.dart';
import '../storage/device_profile_repository.dart';
import '../storage/local_curb_db.dart';
import '../sync/curbwatch_api.dart';
import '../sync/nyc_open_data.dart';

class CurbEval {
  const CurbEval({required this.segment, required this.distanceM, required this.verdict, this.ruleCount = -1, this.closures = const []});

  /// Active street-work closures on this block (informational; the rule engine is unchanged).
  final List<NycClosure> closures;

  /// Number of posted sign rules on file for this curb (-1 = unknown).
  final int ruleCount;
  final CurbSegment segment;
  final double distanceM;
  final CurbVerdict verdict;
}

/// App-level orchestrator: profile, overrides, nearby curb verdicts, the active parking session and every
/// side effect that hangs off it (alarms, car UI, drift guard, anonymous departure pulse).
class SessionController extends ChangeNotifier {
  SessionController({
    required this.db,
    required this.profileRepo,
    required this.fusion,
    required this.alarms,
    required this.bridge,
    required this.api,
    required this.bluetooth,
    required this.drift,
  });

  final LocalCurbDb db;
  final DeviceProfileRepository profileRepo;
  final PositioningFusionEngine fusion;
  final AlarmScheduler alarms;
  final AutomotiveBridge bridge;
  final CurbWatchApi api;
  final BluetoothAutoPinService bluetooth;
  final GeoFencedMeterDriftGuard drift;

  static const _uuid = Uuid();
  static const bronxCenter = GeoPoint(40.8448, -73.8648);
  static const feederRadiusM = 800.0;

  VehicleProfile profile = VehicleProfile.civilianDefault;
  bool profileLocked = false;
  Mission mission = Mission.parkUnattended;
  late OverrideState overrides = OverrideState.offlineFallback(NycClock.nowWall());
  ParkingSession? session;
  CurbVerdict? sessionVerdict;
  CurbSegment? sessionSegment;
  List<CurbEval> nearby = const [];
  FusedFix? lastFix;
  GeoPoint viewCenter = bronxCenter;
  String? previewSegmentId;
  String statusMessage = '';

  // map filters
  bool transitOnly = false;
  bool showAce = false;
  bool drivingMode = false;
  bool voiceEnabled = false;
  final NycOpenData openData = NycOpenData();
  List<NycClosure> closures = const [];
  bool plateLookupConsent = false;

  Future<void> setPlateLookupConsent(bool v) async {
    plateLookupConsent = v;
    await db.setSetting('plate_lookup_ok', v ? '1' : '0');
    _notify();
  }

  /// Street-work closures from NYC Open Data, cached for 6 hours so they still show offline.
  Future<void> refreshClosures({bool force = false}) async {
    try {
      final cachedAt = DateTime.tryParse(await db.getSetting('closures_at') ?? '');
      final cached = await db.getSetting('closures_json');
      if (closures.isEmpty && cached != null) {
        closures = [for (final j in (jsonDecode(cached) as List)) NycClosure.fromJson(j as Map)];
      }
      if (!force && cachedAt != null && DateTime.now().toUtc().difference(cachedAt) < const Duration(hours: 6)) {
        await refreshNearby(notify: true);
        return;
      }
      closures = await openData.fetchBronxClosures(NycClock.nowWall());
      await db.setSetting('closures_json', jsonEncode([for (final c in closures) c.toJson()]));
      await db.setSetting('closures_at', DateTime.now().toUtc().toIso8601String());
    } catch (_) {
      // offline or API down: keep whatever is cached
    }
    await refreshNearby(notify: true);
  }

  /// Random per-install token for community-report dedupe (not an identity; the server hashes it).
  Future<String> _installId() async {
    var id = await db.getSetting('install_id');
    if (id == null || id.length < 8) {
      id = _uuid.v4();
      await db.setSetting('install_id', id);
    }
    return id;
  }

  Future<String?> reportCurb(String segmentId, String kind) async => api.postReport(segmentId, kind, await _installId());
  Future<List<CommunityReport>> communityReports(String segmentId) => api.reportsFor(segmentId);
  final VoiceReadout voice = VoiceReadout();

  Future<void> setVoiceEnabled(bool v) async {
    voiceEnabled = v;
    await db.setSetting('voice', v ? '1' : '0');
    if (v) unawaited(voice.speak('Voice readout is on.'));
    _notify();
  }

  /// Speak a short verdict summary for the active session (no-op when voice is off).
  Future<void> announceSession() async {
    final v = sessionVerdict, seg = sessionSegment;
    if (!voiceEnabled || v == null || seg == null) return;
    final mb = v.moveBy;
    await voice.speak('Parked on ${seg.displayName}, ${seg.sideName} side. ${v.headline}.${mb == null ? '' : ' Move by ${_hm(mb)}.'}');
  }
  int alertLeadMin = 60; // first "move soon" alert
  int alertFinalMin = 15; // last-chance alert

  Future<void> setAlertLeads({int? lead, int? finalLead}) async {
    if (lead != null) {
      alertLeadMin = lead;
      await db.setSetting('alert_lead_min', '$lead');
    }
    if (finalLead != null) {
      alertFinalMin = finalLead;
      await db.setSetting('alert_final_min', '$finalLead');
    }
    if (session != null) await _afterSessionChange(); // re-plan alarms with the new lead times
    _notify();
  }
  Map<String, String> packInfo = const {};

  Future<void> setDrivingMode(bool v) async {
    drivingMode = v;
    await db.setSetting('driving_mode', v ? '1' : '0');
    _notify();
  }

  /// True when the loaded pack was built from synthetic fixture data, not NYC Open Data.
  bool get packIsSynthetic => (packInfo['source'] ?? 'fixture-synthetic').contains('synthetic');

  List<OverlayZone> _overlays = const [];
  List<OverlayZone> get overlays => _overlays;
  List<TransitStop> transit = const [];
  final Map<String, List<SignRule>> _tempRules = {};
  DateTime? _pendingReceiptExpiry; // armed receipt waiting for the next park action
  DateTime? _pendingReceiptAt;
  Timer? _ticker;
  StreamSubscription<BtEvent>? _btSub;
  bool _disposed = false;

  // ----------------------------------------------------------------------------------------------
  // Lifecycle
  // ----------------------------------------------------------------------------------------------

  Future<void> init() async {
    NycClock.ensureInitialized();
    profile = await profileRepo.load();
    profileLocked = await profileRepo.isLocked();
    mission = await profileRepo.loadMission();
    _overlays = await db.allOverlays();
    transit = await db.transitStops();
    packInfo = await db.packMeta();
    drivingMode = (await db.getSetting('driving_mode')) == '1';
    voiceEnabled = (await db.getSetting('voice')) == '1';
    plateLookupConsent = (await db.getSetting('plate_lookup_ok')) == '1';
    alertLeadMin = int.tryParse(await db.getSetting('alert_lead_min') ?? '') ?? 60;
    alertFinalMin = int.tryParse(await db.getSetting('alert_final_min') ?? '') ?? 15;
    session = await db.activeSession();
    if (session != null) await _refreshSessionVerdict();

    bridge.attach(
      onParkHere: _carParkHere,
      onRouteToCurb: (id) async => statusMessage = 'Routing to curb $id',
      onFlipSide: _carFlip,
      onDeparture: (_) => endSession(),
      onCarConnected: (c, s) {
        statusMessage = c ? 'Car connected ($s)' : 'Car disconnected';
        _notify();
      },
    );
    await bridge.drainPending();

    await bluetooth.start();
    _btSub = bluetooth.events.listen(_onBluetooth);

    unawaited(_loadCachedOverrides().then((_) => refreshOverrides()));
    unawaited(refreshClosures());
    _ticker = Timer.periodic(const Duration(seconds: 60), (_) => refreshNearby(notify: true));
    await refreshNearby();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _btSub?.cancel();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ----------------------------------------------------------------------------------------------
  // Profile / mission
  // ----------------------------------------------------------------------------------------------

  Future<RuleLockInReceipt> lockProfile(VehicleProfile p, {bool replace = false}) async {
    final r = await profileRepo.lock(p, replace: replace);
    profile = r.profile;
    profileLocked = true;
    await refreshNearby();
    return r;
  }

  Future<void> unlockProfile() async {
    await profileRepo.unlock();
    profile = VehicleProfile.civilianDefault;
    profileLocked = false;
    await refreshNearby();
  }

  Future<void> setMission(Mission m) async {
    mission = m;
    await profileRepo.saveMission(m);
    await refreshNearby();
  }

  void setTransitOnly(bool v) {
    transitOnly = v;
    _notify();
  }

  void setShowAce(bool v) {
    showAce = v;
    _notify();
  }

  // ----------------------------------------------------------------------------------------------
  // Overrides
  // ----------------------------------------------------------------------------------------------

  Future<void> _loadCachedOverrides() async {
    final cached = OverrideState.tryDecode(await db.getSetting('overrides_json'), NycClock.nowWall());
    if (cached != null && DateTime.now().toUtc().difference(cached.fetchedAt) < const Duration(hours: 12)) {
      overrides = cached;
      _notify();
    }
  }

  Future<void> refreshOverrides() async {
    try {
      final j = await api.fetchOverridesJson();
      overrides = OverrideState.fromServerJson(j, NycClock.nowWall());
      await db.setSetting('overrides_json', jsonEncode(j));
      statusMessage = overrides.fromServer ? 'Live overrides updated' : statusMessage;
    } catch (_) {
      statusMessage = 'Offline: using statutory holiday calendar';
    }
    await refreshNearby(notify: false);
    _notify();
  }

  // ----------------------------------------------------------------------------------------------
  // Evaluation
  // ----------------------------------------------------------------------------------------------

  Future<void> _loadTempRules(DateTime wallNow, Duration horizon) async {
    _tempRules.clear();
    final entries = await db.listVault(kinds: {VaultKind.paperSign});
    for (final e in entries) {
      final segId = e.data['segmentId'] as String?;
      final ts = e.data['tempSign'] as Map?;
      if (segId == null || ts == null) continue;
      final from = ts['validFrom'] == null ? null : DateTime.parse(ts['validFrom'] as String);
      final to = ts['validTo'] == null ? null : DateTime.parse(ts['validTo'] as String);
      if (to == null || !to.isAfter(wallNow)) continue;
      if (from != null && from.isAfter(wallNow.add(horizon))) continue;
      final cat = RuleCategory.fromDb(ts['category'] as String);
      // A dated paper sign only applies on its printed dates: restrict the weekday mask to those within the horizon.
      var mask = 0;
      for (var d = DateTime.utc(wallNow.year, wallNow.month, wallNow.day); !d.isAfter(wallNow.add(horizon)); d = d.add(const Duration(days: 1))) {
        final inRange = (from == null || !d.isBefore(DateTime.utc(from.year, from.month, from.day))) && !d.isAfter(DateTime.utc(to.year, to.month, to.day));
        if (inRange) mask |= 1 << (d.weekday - 1);
      }
      if (mask == 0) continue;
      _tempRules.putIfAbsent(segId, () => []).add(SignRule(
            ruleId: 'tmp-${e.id}',
            segmentId: segId,
            category: cat,
            daysMask: mask & (ts['daysMask'] as int),
            startMin: ts['startMin'] as int,
            endMin: ts['endMin'] as int,
            maxStayMin: null,
            isPaid: false,
            schoolDaysOnly: false,
            permitExempt: const {},
            rawText: '${Citations.tempSign}: ${e.rawText.replaceAll(RegExp(r'\s+'), ' ').trim()}',
          ));
    }
  }

  List<OverlayZone> _overlaysAt(double lat, double lng) => _overlays.where((o) => o.contains(lat, lng)).toList();

  /// Evaluate one curb. Pass a pin for hydrant-distance and 7-day/commercial-cap timing.
  Future<CurbVerdict> evaluateSegment(CurbSegment seg, {double? pinLat, double? pinLng, DateTime? parkedSinceWall, DateTime? nowWall}) async {
    final now = nowWall ?? NycClock.nowWall();
    await _loadTempRules(now, mission.horizon);
    final rules = [...await db.rulesFor(seg.segmentId), ...?_tempRules[seg.segmentId]];
    final meter = await db.meterForSegment(seg.segmentId);
    final permits = await db.permitsFor(seg.segmentId, endingAfter: now);
    double? hydrant;
    if (pinLat != null && pinLng != null) hydrant = await db.nearestHydrantFt(pinLat, pinLng);
    return RuleEvaluator.evaluate(EvalInput(
      segment: seg,
      rules: rules,
      profile: profile,
      mission: mission,
      now: now,
      overrides: overrides,
      overlays: _overlaysAt(seg.lat, seg.lng),
      hydrantDistanceFt: hydrant,
      meter: meter,
      permits: permits,
      parkedSince: parkedSinceWall,
    ));
  }

  Future<void> refreshNearby({double? lat, double? lng, bool notify = true}) async {
    if (lat != null && lng != null) viewCenter = GeoPoint(lat, lng);
    final now = NycClock.nowWall();
    await _loadTempRules(now, mission.horizon);
    final near = await db.segmentsNear(viewCenter.lat, viewCenter.lng, radiusM: 300, limit: 40);
    final ids = near.map((n) => n.segment.segmentId).toList();
    final rules = await db.rulesForSegments(ids);
    final permits = await db.permitsForSegments(ids, now);
    final out = <CurbEval>[];
    for (final n in near) {
      final s = n.segment;
      final v = RuleEvaluator.evaluate(EvalInput(
        segment: s,
        rules: [...?rules[s.segmentId], ...?_tempRules[s.segmentId]],
        profile: profile,
        mission: mission,
        now: now,
        overrides: overrides,
        overlays: _overlaysAt(s.lat, s.lng),
        permits: permits[s.segmentId] ?? const [],
      ));
      out.add(CurbEval(
        segment: s,
        distanceM: n.distanceM,
        verdict: v,
        ruleCount: (rules[s.segmentId] ?? const []).length,
        closures: closures.isEmpty
            ? const []
            : ClosureMatcher.affecting(segmentStreet: s.street, lat: s.lat, lng: s.lng, closures: closures, wallNow: now),
      ));
    }
    nearby = out;
    if (session != null) await _refreshSessionVerdict();
    unawaited(_pushCar());
    if (notify) _notify();
  }

  /// Nearby curbs after the map filters (feeder / spot-sniper ordering) are applied.
  List<CurbEval> get filteredNearby {
    var l = nearby;
    if (transitOnly) l = l.where((e) => (e.segment.feederM ?? double.infinity) <= feederRadiusM).toList();
    if (mission == Mission.spotSniper) {
      int rank(Verdict v) => v == Verdict.allowed ? 0 : (v == Verdict.restricted ? 1 : 2);
      l = [...l]..sort((a, b) {
          final c = rank(a.verdict.verdict).compareTo(rank(b.verdict.verdict));
          return c != 0 ? c : a.distanceM.compareTo(b.distanceM);
        });
    }
    return l;
  }

  // ----------------------------------------------------------------------------------------------
  // Parking session
  // ----------------------------------------------------------------------------------------------

  Future<void> _refreshSessionVerdict() async {
    final s = session;
    if (s == null) return;
    final seg = await db.segment(s.segmentId);
    if (seg == null) return;
    sessionSegment = seg;
    sessionVerdict = await evaluateSegment(seg,
        pinLat: s.lat, pinLng: s.lng, parkedSinceWall: NycClock.toWall(s.startedAt));
  }

  /// Resolve the current position without starting a session (map recentre).
  Future<FusedFix?> locateOnly() async {
    final fix = await fusion.resolve();
    if (fix == null) {
      statusMessage = 'No location fix. Allow location access and try again.';
      _notify();
    } else {
      lastFix = fix;
    }
    return fix;
  }

  /// Resolve where the car is (GPS + RF fusion) and park there.
  Future<FusedFix?> parkAtCurrentLocation({SessionSource source = SessionSource.manual}) async {
    final fix = await fusion.resolve();
    if (fix == null) {
      statusMessage = 'No location fix. Allow location access and try again.';
      _notify();
      return null;
    }
    lastFix = fix;
    if (fix.segment == null) {
      statusMessage = 'No curb data within range of your position.';
      _notify();
      return fix;
    }
    await parkHere(fix.segment!.segmentId, lat: fix.lat, lng: fix.lng, source: source);
    if (fix.ambiguous) {
      statusMessage = 'Two curbs are equally likely. Tap Flip if this is the wrong side.';
    }
    _notify();
    return fix;
  }

  Future<ParkingSession> parkHere(String segmentId, {double? lat, double? lng, SessionSource source = SessionSource.manual}) async {
    final seg = await db.segment(segmentId);
    if (seg == null) throw StateError('Unknown segment $segmentId');
    if (session != null) await endSession(pulse: false);
    final s = ParkingSession(
      id: _uuid.v4(),
      segmentId: segmentId,
      lat: lat ?? seg.lat,
      lng: lng ?? seg.lng,
      startedAt: DateTime.now().toUtc(),
      source: source,
      plate: profile.hasPlate ? profile.licensePlate : null,
    );
    if (_pendingReceiptExpiry != null && _pendingReceiptAt != null && DateTime.now().difference(_pendingReceiptAt!) < const Duration(minutes: 30)) {
      s.paidUntil = _pendingReceiptExpiry;
      s.paidZoneLat = s.lat;
      s.paidZoneLng = s.lng;
    }
    _pendingReceiptExpiry = null;
    session = s;
    await db.saveSession(s);
    await _afterSessionChange();
    unawaited(announceSession());
    return s;
  }

  Future<void> _afterSessionChange() async {
    final s = session;
    if (s == null) return;
    await _refreshSessionVerdict();
    final seg = sessionSegment;
    final v = sessionVerdict;
    if (seg != null && v != null) {
      final permits = await db.permitsFor(s.segmentId, endingAfter: NycClock.nowWall());
      final plan = AlarmPlanner.plan(session: s, verdict: v, permits: permits, wallNow: NycClock.nowWall(), streetName: seg.displayName, leadMin: alertLeadMin, finalMin: alertFinalMin);
      await alarms.schedule(s.id, plan);
      final mb = v.moveBy;
      await alarms.showOngoing(
        mb == null ? 'Parked at ${seg.displayName}' : 'Move by ${_hm(mb)}',
        mb == null ? '${seg.sideName} curb: ${v.headline}' : '${seg.displayName}: ${v.governing?.title ?? v.headline}',
      );
    }
    if (s.paidUntil != null && s.paidZoneLat != null && s.paidZoneLng != null) {
      await drift.arm(zoneLat: s.paidZoneLat!, zoneLng: s.paidZoneLng!);
    }
    await _pushCar();
    _notify();
  }

  static String _hm(DateTime t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h12:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  Future<int> armHearingReminders(String summons, DateTime hearingWall) =>
      alarms.schedule('hearing:$summons', AlarmPlanner.planHearing(summons: summons, hearingWall: hearingWall, wallNow: NycClock.nowWall()));

  /// Schedule 14/3/1-day reminders for a scanned summons.
  Future<int> armTicketReminders(String summons, DateTime issuedWall) =>
      alarms.schedule('ticket:$summons', AlarmPlanner.planTicket(summons: summons, issuedWall: issuedWall, wallNow: NycClock.nowWall()));

  /// 1-tap curb-side flip for the active session.
  Future<void> flipSessionSide() async {
    final s = session;
    if (s == null) return;
    final seg = await db.segment(s.segmentId);
    final opp = seg?.oppositeSegmentId;
    if (opp == null) {
      statusMessage = 'No opposite curb known for this block.';
      _notify();
      return;
    }
    s.segmentId = opp;
    s.sideFlipped = !s.sideFlipped;
    await db.saveSession(s);
    await _afterSessionChange();
  }

  Future<void> endSession({bool pulse = true}) async {
    final s = session;
    if (s == null) return;
    s.endedAt = DateTime.now().toUtc();
    await db.saveSession(s);
    await alarms.cancelForSession(s.id);
    await alarms.clearOngoing();
    await drift.disarm();
    if (pulse) unawaited(api.postDeparture(s.segmentId));
    session = null;
    sessionVerdict = null;
    sessionSegment = null;
    await bridge.pushSession(null);
    _notify();
  }

  /// Arm alerts from a scanned meter / ParkNYC receipt.
  Future<void> armReceipt(ParsedDocument d) async {
    final exp = d.expiresWall;
    if (exp == null) return;
    final instant = NycClock.toInstant(exp);
    final s = session;
    if (s != null) {
      s.paidUntil = instant;
      s.paidZoneLat = s.lat;
      s.paidZoneLng = s.lng;
      await db.saveSession(s);
      await _afterSessionChange();
    } else {
      _pendingReceiptExpiry = instant;
      _pendingReceiptAt = DateTime.now();
      statusMessage = 'Receipt armed: it will attach to your next parking spot.';
      _notify();
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Car / Bluetooth hooks
  // ----------------------------------------------------------------------------------------------

  Future<void> _carParkHere(String segmentId) async {
    final seg = await db.segment(segmentId);
    if (seg == null) return;
    await parkHere(segmentId, lat: seg.lat, lng: seg.lng, source: SessionSource.carAction);
  }

  Future<void> _carFlip(String segmentId, String? oppositeId, String mode) async {
    if (mode == 'session' && session != null) {
      await flipSessionSide();
    } else {
      previewSegmentId = oppositeId;
      _notify();
    }
  }

  Future<void> _onBluetooth(BtEvent e) async {
    if (e.type == BtEventType.disconnected) {
      final fix = await fusion.resolve(lat: e.lat, lng: e.lng, accuracyM: e.accuracyM);
      if (fix?.segment == null) return;
      lastFix = fix;
      await parkHere(fix!.segment!.segmentId, lat: fix.lat, lng: fix.lng, source: SessionSource.bluetooth);
      await alarms.showNow(
        'Parked: ${fix.segment!.displayName}',
        '${fix.segment!.sideName} curb. ${sessionVerdict?.headline ?? ''}${fix.ambiguous ? '  Wrong side? Open the app and tap Flip.' : ''}',
        urgent: false,
      );
    } else if (session != null) {
      // Reconnect = driver is back. Confirm the car actually moved before releasing the spot.
      final s = session!;
      Timer(const Duration(seconds: 90), () async {
        final fix = await fusion.gps.currentFix();
        if (fix != null && session?.id == s.id && haversineM(fix.lat, fix.lng, s.lat, s.lng) > 25) {
          await endSession();
        }
      });
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Car UI snapshot
  // ----------------------------------------------------------------------------------------------

  Future<void> _pushCar() async {
    final cars = <CarCurbPayload>[
      for (final e in filteredNearby.take(12))
        CarCurbPayload(
          segmentId: e.segment.segmentId,
          oppositeSegmentId: e.segment.oppositeSegmentId,
          title: e.segment.displayName,
          subtitle: '${e.segment.sideName} curb',
          detail: e.verdict.headline,
          lat: e.segment.lat,
          lng: e.segment.lng,
          distanceM: e.distanceM,
          verdict: e.verdict.verdict.name,
          sideName: e.segment.sideName,
          oppositeSideName: e.segment.oppositeSideName,
        ),
    ];
    await bridge.pushCurbs(cars, userLat: viewCenter.lat, userLng: viewCenter.lng);
    final s = session, seg = sessionSegment, v = sessionVerdict;
    if (s != null && seg != null) {
      await bridge.pushSession(CarSessionPayload(
        segmentId: s.segmentId,
        title: seg.displayName,
        sideName: seg.sideName,
        oppositeSideName: seg.oppositeSideName,
        statusLine: v?.headline ?? '',
        lat: s.lat,
        lng: s.lng,
        expiresAtMs: (s.paidUntil ?? (v?.moveBy == null ? null : NycClock.toInstant(v!.moveBy!)))?.millisecondsSinceEpoch,
      ));
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Pack sync
  // ----------------------------------------------------------------------------------------------

  /// Check the manifest and install a newer Bronx pack if one exists. Returns a human-readable result.
  Future<String> syncPack({required Future<String> Function() tempDir}) async {
    try {
      final packs = await api.fetchManifest();
      final bronx = packs.where((p) => p.boroCode == 'B').toList();
      if (bronx.isEmpty) return 'Server has no Bronx pack yet.';
      final local = await db.packMeta();
      if (local['built_at'] != null && bronx.first.builtAt != null && local['built_at']!.compareTo(bronx.first.builtAt!) >= 0 && local['source'] != 'fixture-synthetic') {
        return 'Bronx pack is up to date (${local['built_at']}).';
      }
      final dir = await tempDir();
      final f = await api.downloadPack(bronx.first, File('$dir/bronx_download.db'));
      await db.installPack(f);
      await refreshNearby();
      return 'Installed Bronx pack built ${bronx.first.builtAt}.';
    } catch (e) {
      return 'Sync failed: $e';
    }
  }
}
