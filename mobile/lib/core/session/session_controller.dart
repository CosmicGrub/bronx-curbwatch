// ignore_for_file: curly_braces_in_flow_control_structures
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:uuid/uuid.dart';

import '../automotive/automotive_bridge.dart';
import '../automotive/session_deadline.dart';
import '../diagnostics/crash_log.dart';
import '../l10n/curb_l10n.dart';
import '../engine/rule_evaluator.dart';
import '../engine/stay_planner.dart';
import '../location/bluetooth_auto_pin_service.dart';
import '../location/foreground_gate.dart';
import '../location/geo_utils.dart';
import '../location/meter_drift_guard.dart';
import '../location/pinpoint_engine.dart';
import '../location/positioning_fusion_engine.dart';
import '../models/data_freshness.dart';
import '../models/curb_models.dart';
import '../location/side_inference.dart';
import '../location/travel_heading.dart';
import '../vault/park_record.dart';
import '../models/override_state.dart';
import '../models/vehicle_profile.dart';
import '../notifications/alarm_scheduler.dart';
import '../notifications/quiet_prompt_notifier.dart';
import '../settings/app_settings.dart';
import '../settings/appearance.dart';
import '../settings/display_format.dart';
import '../settings/quiet_hours.dart';
import '../settings/settings_controller.dart';
import '../settings/settings_repository.dart';
import 'automation_service.dart';
import '../voice/voice_readout.dart';
import '../ocr/receipt_ocr_service.dart';
import '../storage/device_profile_repository.dart';
import '../storage/local_curb_db.dart';
import '../sync/curbwatch_api.dart';
import '../sync/freshness_guard.dart';
import '../sync/manifest_signature.dart';
import '../sync/nyc_open_data.dart';
import '../transit/transit_context.dart';
import '../transit/transit_models.dart';
import '../transit/transit_pack.dart';
import '../activity/step_counter_service.dart';
import '../activity/step_ledger.dart';
import 'arrival_plan.dart';
import 'closures_service.dart';
import 'community_reports_service.dart';
import 'experience_mode.dart';
import 'pack_sync_service.dart';
import 'paper_sign_rules.dart';

class CurbEval {
  const CurbEval(
      {required this.segment,
      required this.distanceM,
      required this.verdict,
      this.ruleCount = -1,
      this.closures = const []});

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
    ExperienceModeController? experience,
  }) : experience = experience ?? ExperienceModeController() {
    this.experience.addListener(_notify);
  }

  final LocalCurbDb db;
  final DeviceProfileRepository profileRepo;
  final PositioningFusionEngine fusion;
  final AlarmScheduler alarms;
  final AutomotiveBridge bridge;
  final CurbWatchApi api;
  final BluetoothAutoPinService bluetooth;
  final GeoFencedMeterDriftGuard drift;

  /// Foot or wheels: follows the Android Auto / CarPlay connection (10 s grace after a disconnect). Every walking reference in
  /// the UI, prompts and transit notes is guarded by `experience.walkingAllowed`. Owned and disposed here.
  final ExperienceModeController experience;

  /// Source of the last driving heading, used only to break a tie between the two curbs of a street (see [SideInference]).
  TravelHeadingSource travelHeading = const GeolocatorTravelHeading();

  /// Opt-in automation (motion parking detection, "Park here?" prompts, plate watch).
  /// "Park here?" prompts honour quiet hours only when the user switched that on (default off = unchanged behaviour).
  late final AutomationService automation = AutomationService(this,
      notifier: QuietAwarePromptNotifier(
          quiet: () => quietHours,
          applies: () => settings.value.quietAppliesToPrompts));

  static const _uuid = Uuid();
  static const bronxCenter = GeoPoint(40.8448, -73.8648);

  /// Default straight-line distance for the Transit button (the setting `transitRadius` overrides it).
  static const feederRadiusM = 800.0;

  /// The bundled transit pack (stations, entrances, lines, bus stops, bus lanes, camera routes). Null when it could not be
  /// opened: transit drawing and notes then stay off, and nothing else changes.
  TransitPack? transitPack;
  List<TransitLine>? _transitLines;
  List<AceRoute>? _aceRoutes;

  /// All lines, loaded once.
  Future<List<TransitLine>> transitLines() async =>
      _transitLines ??= await transitPack?.allLines() ?? const [];

  Future<List<AceRoute>> aceRoutes() async =>
      _aceRoutes ??= await transitPack?.aceRoutes() ?? const [];

  /// Plain-language transit notes for a place (nearest station and walk, bus stop, bus lane, camera status). Never affects a
  /// verdict. Empty when the pack is missing or nothing is near.
  Future<List<TransitNote>> transitNotesFor(double lat, double lng) async {
    final pack = transitPack;
    if (pack == null) return const [];
    try {
      return TransitContext.compute(
        lat: lat,
        lng: lng,
        stations:
            await pack.stationsNear(lat, lng, TransitContext.stationRadiusM),
        entrances:
            await pack.entrancesNear(lat, lng, TransitContext.stationRadiusM),
        busStops:
            await pack.busStopsNear(lat, lng, TransitContext.aceRouteRadiusM),
        busLanes: await pack.busLanesNear(lat, lng, 60),
        ace: await aceRoutes(),
        metersPerMinute: settings.value.walkMetersPerMinute,
      );
    } catch (e, st) {
      CrashLog.recordError('transit notes', e, st);
      return const [];
    }
  }

  VehicleProfile profile = VehicleProfile.civilianDefault;
  bool profileLocked = false;
  Mission mission = Mission.parkUnattended;
  late OverrideState overrides =
      OverrideState.offlineFallback(NycClock.nowWall());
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

  /// The big driving layout is on: the manual switch, or (when allowed in Settings) the phone is connected to a car.
  bool get driving => drivingMode || (settings.value.driveInCar && !experience.walkingAllowed);
  bool voiceEnabled = false;
  bool plateLookupConsent = false;

  // Extracted services (audit item A2). The public API below is unchanged; these hold the logic.
  late final ClosuresService _closuresService = ClosuresService(db: db);
  late final CommunityReportsService _reports =
      CommunityReportsService(db: db, api: api);
  late final PackSyncService _packSync = PackSyncService(db: db, api: api);

  /// NYC Open Data client (closures, plate lookup, 311 status).
  NycOpenData get openData => _closuresService.openData;

  /// Active street-work closures (informational; the rule engine never reads them).
  List<NycClosure> get closures => _closuresService.closures;
  set closures(List<NycClosure> v) => _closuresService.closures = v;

  /// Typed, versioned user settings (theme, units, lead times, walking speed...). Changes apply live: see
  /// [_onSettingsChanged]. Persisted as namespaced `s1.*` rows in the existing settings table.
  late final SettingsController settings = SettingsController(
      store: FnSettingsStore(read: db.getSetting, write: db.setSetting));
  final StepCounterService steps = StepCounterService();
  AppearanceNotifier? appearanceTarget;
  AppSettings _appliedSettings = AppSettings.defaults;

  /// The vehicle profile the rule inputs use: the locked profile, with the user's optional length override applied.
  /// The override changes an INPUT (length for the curb-fit check) and never the locked, integrity-checked profile.
  VehicleProfile get effectiveProfile {
    final len = settings.value.vehicleLengthOverrideFt;
    return len == null ? profile : profile.copyWith(lengthFeet: len);
  }

  QuietHours get quietHours => QuietHours(
        enabled: settings.value.quietHoursEnabled,
        startMin: settings.value.quietStartMin,
        endMin: settings.value.quietEndMin,
        appliesToCritical: settings.value.quietAppliesToCritical,
      );

  /// Loads the saved settings, applies them once and keeps applying every later change (called from [init]).
  Future<void> attachSettings() async {
    await settings.load();
    _appliedSettings = settings.value;
    (appearanceTarget ?? AppearanceNotifier.instance).value = settings.value;
    applyGlobalSettings(settings.value);
    voice.rate = settings.value.speechRate;
    arrival.setOffset(settings.value.defaultArrivalMin);
    settings.addListener(_onSettingsChanged);
  }

  /// Applies a settings change to everything that is not a widget: no restart needed.
  void _onSettingsChanged() {
    final now = settings.value;
    final changed = now.changedFrom(_appliedSettings);
    _appliedSettings = now;
    applyGlobalSettings(
        now); // palette first, so listeners notified below read the new brightness
    (appearanceTarget ?? AppearanceNotifier.instance).value = now;
    voice.rate = now.speechRate;
    if (changed.contains('defaultArrivalMin'))
      arrival.setOffset(now.defaultArrivalMin);
    if (changed.contains('vehicleLengthOverrideFt')) unawaited(refreshNearby());
    if (changed.contains('countSteps') && now.countSteps) {
      unawaited(_stepCountingTurnedOn().catchError((Object e, StackTrace st) => CrashLog.recordError('step counting on', e, st)));
    }
    if (changed.contains('stepsFromWatch') && now.stepsFromWatch) {
      unawaited(_watchStepsTurnedOn().catchError((Object e, StackTrace st) => CrashLog.recordError('watch steps on', e, st)));
    }
    const alarmFields = {
      'meterWarnLeadMin',
      'quietHoursEnabled',
      'quietStartMin',
      'quietEndMin',
      'quietAppliesToCritical',
      'timeFormat',
      'langOverride'
    };
    if (changed.any(alarmFields.contains) && session != null) {
      unawaited(_replan().catchError((Object e, StackTrace st) {
        CrashLog.recordError('alarm re-plan', e, st);
      }));
    }
  }

  /// When the driver expects to arrive (spot-likelihood and destination search evaluate at this time).
  final ArrivalPlan arrival = ArrivalPlan();

  Future<void> setPlateLookupConsent(bool v) async {
    plateLookupConsent = v;
    await db.setSetting('plate_lookup_ok', v ? '1' : '0');
    _notify();
  }

  /// Street-work closures from NYC Open Data, cached for 6 hours so they still show offline.
  Future<void> refreshClosures({bool force = false}) async {
    await _closuresService.refresh(force: force);
    await refreshNearby(notify: true);
  }

  Future<String?> reportCurb(String segmentId, String kind) =>
      _reports.report(segmentId, kind);

  /// Sends crowd reports that were kept while the phone or server was offline. Never throws.
  Future<int> flushQueuedReports() => _reports.flushQueued();

  /// "Delete all my data": erases the install token from the secure store (throws if it cannot).
  Future<void> clearInstallToken() => _reports.clearInstallToken();

  /// Asks the server for a block's recent reports, but only when the person opted in to sharing (the request itself tells the
  /// server which block they looked at).
  Future<List<CommunityReport>> communityReports(String segmentId) async =>
      settings.value.shareDepartures
          ? _reports.forSegment(segmentId)
          : const <CommunityReport>[];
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
    await voice.speak(
        'Parked on ${seg.displayName}, ${seg.sideName} side. ${v.headline}.${mb == null ? '' : ' Move by ${_hm(mb)}.'}');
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
    if (session != null)
      await _replan(); // re-plan alarms with the new lead times
    _notify();
  }

  Map<String, String> packInfo = const {};

  /// When the open street pack was built, from its metadata (null when missing or unreadable).
  DateTime? _packBuiltAt() {
    final raw = packInfo['built_at'];
    if (raw == null) return null;
    final t = DateTime.tryParse(raw);
    return t == null ? null : DateTime(t.year, t.month, t.day, t.hour, t.minute);
  }

  Future<void> setDrivingMode(bool v) async {
    drivingMode = v;
    await db.setSetting('driving_mode', v ? '1' : '0');
    _notify();
  }

  /// True when the loaded pack was built from synthetic fixture data, not NYC Open Data.
  bool get packIsSynthetic =>
      (packInfo['source'] ?? 'fixture-synthetic').contains('synthetic');

  List<OverlayZone> _overlays = const [];
  List<OverlayZone> get overlays => _overlays;
  List<TransitStop> transit = const [];
  DateTime?
      _pendingReceiptExpiry; // armed receipt waiting for the next park action
  DateTime? _pendingReceiptAt;
  Timer? _ticker;
  StreamSubscription<BtEvent>? _btSub;
  bool _disposed = false;

  // ----------------------------------------------------------------------------------------------
  // Lifecycle
  // ----------------------------------------------------------------------------------------------

  Future<void> init() async {
    NycClock.ensureInitialized();
    await attachSettings();
    alarms.calmSuppressor = () => quietHours.isQuiet(NycClock.nowWall());
    profile = await profileRepo.load();
    profileLocked = await profileRepo.isLocked();
    mission = await profileRepo.loadMission();
    _overlays = await db.allOverlays();
    transit = await db.transitStops();
    packInfo = await db.packMeta();
    drivingMode = (await db.getSetting('driving_mode')) == '1';
    voiceEnabled = (await db.getSetting('voice')) == '1';
    plateLookupConsent = (await db.getSetting('plate_lookup_ok')) == '1';
    alertLeadMin =
        int.tryParse(await db.getSetting('alert_lead_min') ?? '') ?? 60;
    alertFinalMin =
        int.tryParse(await db.getSetting('alert_final_min') ?? '') ?? 15;
    session = await db.activeSession();
    if (session != null) await _refreshSessionVerdict();

    bridge.attach(
      onParkHere: _carParkHere,
      onRouteToCurb: (id) async => statusMessage = 'Routing to curb $id',
      onFlipSide: _carFlip,
      onDeparture: (_) => endSession(),
      onCarConnected: (c, s) {
        statusMessage = c ? 'Car connected ($s)' : 'Car disconnected';
        experience.carConnected(c);
        unawaited(automation.onCarConnection(c));
        _notify();
      },
    );
    await bridge.drainPending();
    // A parking session that survived an app restart or a reboot: re-arm its alarms, the ongoing notice, the paid-time watch
    // and the car pane, which all live in memory or on the old process. Never blocks or fails startup.
    if (session != null) {
      unawaited(_exclusive(_afterSessionChange).catchError((Object e, StackTrace st) {
        CrashLog.recordError('session restore re-arm', e, st);
      }));
    }

    await bluetooth.start();
    _btSub = bluetooth.events.listen(_onBluetooth);
    try {
      await automation.init();
    } catch (e, st) {
      CrashLog.recordError('automation init', e, st);
      debugPrint(
          'automation init failed: $e'); // opt-in extras must never block startup
    }

    unawaited(_loadCachedOverrides().then((_) => refreshOverrides()));
    unawaited(refreshClosures());
    _ticker = Timer.periodic(const Duration(seconds: 60), (_) {
      if (_disposed) return;
      // Nothing is on screen and nothing is being watched: skip the database read and GPS fix. The app refreshes on resume.
      if (session == null && !_appVisible()) return;
      refreshNearby(notify: true).catchError((Object e, StackTrace st) {
        CrashLog.recordError('nearby refresh', e,
            st); // a failed tick must not become an unhandled async error
      });
    });
    await refreshNearby();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    settings.removeListener(_onSettingsChanged);
    settings.dispose();
    _btSub?.cancel();
    automation.dispose();
    experience.removeListener(_notify);
    experience.dispose();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ----------------------------------------------------------------------------------------------
  // Profile / mission
  // ----------------------------------------------------------------------------------------------

  Future<RuleLockInReceipt> lockProfile(VehicleProfile p,
      {bool replace = false}) async {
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

  /// Real instant of the last SUCCESSFUL live-overrides fetch (persisted). `overrides.fetchedAt` cannot be used: it is
  /// stamped "now" whenever a cached document is re-decoded at launch, so it would make old data look fresh.
  DateTime? overridesCheckedAt;
  bool overridesAttempted = false;
  bool overridesRefreshFailed = false;
  bool overridesRefreshing = false;

  AlertsStatus alertsStatusAt([DateTime? nowUtc]) => alertsStatus(
      liveDocInUse: overrides.fromServer,
      checkedAt: overridesCheckedAt,
      nowUtc: nowUtc ?? DateTime.now().toUtc(),
      attempted: overridesAttempted,
      lastAttemptFailed: overridesRefreshFailed);

  Future<void> _loadCachedOverrides() async {
    overridesCheckedAt =
        DateTime.tryParse(await db.getSetting('overrides_checked_at') ?? '')?.toUtc();
    final cached = OverrideState.tryDecodeCached(
        await db.getSetting('overrides_json'),
        NycClock.nowWall(),
        DateTime.now().toUtc());
    if (cached != null) {
      overrides = cached;
      _notify();
    }
  }

  Future<void> refreshOverrides() async {
    overridesRefreshing = true;
    _notify();
    try {
      final j = await api.fetchOverridesJson();
      overrides = OverrideState.fromServerJson(j, NycClock.nowWall());
      await db.setSetting('overrides_json', jsonEncode(j));
      overridesCheckedAt = DateTime.now().toUtc();
      overridesRefreshFailed = false;
      await db.setSetting('overrides_checked_at', overridesCheckedAt!.toIso8601String());
      statusMessage =
          overrides.fromServer ? 'Live overrides updated' : statusMessage;
      unawaited(flushQueuedReports()); // the server answered, so queued crowd reports can go out now
    } catch (e, st) {
      overridesRefreshFailed = true;
      CrashLog.recordError('overrides refresh', e, st);
      // A document that failed verification is not "offline": say so, and really drop back to the statutory calendar
      // (no earlier live overrides are kept, since the failure may mean someone is feeding the phone old or forged ones).
      final rejected =
          e is ManifestSignatureException || e is FreshnessException;
      if (rejected)
        overrides = OverrideState.offlineFallback(NycClock.nowWall());
      statusMessage = rejected
          ? 'Live overrides could not be verified: using statutory holiday calendar'
          : 'Offline: using statutory holiday calendar';
    }
    overridesAttempted = true;
    overridesRefreshing = false;
    await refreshNearby(notify: false);
    _notify();
  }

  // ----------------------------------------------------------------------------------------------
  // Evaluation
  // ----------------------------------------------------------------------------------------------

  /// Reads the vault ONCE and returns the dated paper-sign rules in force at [wallNow] (per segment id).
  /// Callers that evaluate many curbs at the same time (destination ranking, likelihood layer) build this once and
  /// pass it to [evaluateSegment] as `tempRules`, instead of re-reading the vault for every curb.
  Future<Map<String, List<SignRule>>> buildTempRules(DateTime wallNow, Duration horizon) async {
    // The 60 s nearby tick asks for this every minute, nearly always with an unchanged vault. Reuse the answer while the vault
    // revision, the minute and the horizon are the same; any vault write or delete changes the revision.
    final key = (db.vaultRevision, wallNow.millisecondsSinceEpoch ~/ 60000, horizon.inMinutes);
    final hit = _tempRulesCache;
    if (hit != null && hit.$1 == key) return hit.$2;
    final built = PaperSignRules.build(await db.listVault(kinds: {VaultKind.paperSign}), wallNow, horizon);
    _tempRulesCache = (key, built);
    return built;
  }

  ((int, int, int), Map<String, List<SignRule>>)? _tempRulesCache;

  List<OverlayZone> _overlaysAt(double lat, double lng) =>
      _overlays.where((o) => o.contains(lat, lng)).toList();

  /// The single place an [EvalInput] is assembled. The map list ([refreshNearby]) and the park-time verdict
  /// ([evaluateSegment]) both go through it, so the same curb can never get two different readings because one path
  /// forgot an input (the map list used to leave out the meter).
  EvalInput _evalInput(
    CurbSegment seg, {
    required DateTime now,
    required List<SignRule> rules,
    required MeterZone? meter,
    required int unreadable,
    required List<ConstructionPermit> permits,
    double? hydrantFt,
    DateTime? parkedSince,
    bool sideUnconfirmed = false,
    Duration? stay,
    OverrideState? overridesOverride,
    Mission? missionOverride,
  }) =>
      EvalInput(
        segment: seg,
        rules: rules,
        profile: effectiveProfile,
        mission: missionOverride ?? mission,
        now: now,
        overrides: overridesOverride ?? overrides,
        stay: stay,
        overlays: _overlaysAt(seg.lat, seg.lng),
        hydrantDistanceFt: hydrantFt,
        meter: meter,
        permits: permits,
        parkedSince: parkedSince,
        packBuiltAt: _packBuiltAt(),
        unreadableSigns: unreadable,
        sideUnconfirmed: sideUnconfirmed,
      );

  /// Evaluate one curb. Pass a pin for hydrant-distance and 7-day/commercial-cap timing.
  ///
  /// Pass [tempRules] (from [buildTempRules]) to skip the per-call vault read when evaluating many curbs at one time.
  Future<CurbVerdict> evaluateSegment(CurbSegment seg,
      {double? pinLat,
      double? pinLng,
      DateTime? parkedSinceWall,
      DateTime? nowWall,
      bool sideUnconfirmed = false,
      Map<String, List<SignRule>>? tempRules,
      List<ConstructionPermit>? permits,
      Duration? stay,
      bool unattended = false}) async {
    final now = nowWall ?? NycClock.nowWall();
    // The curb the car is parked on is judged with what we know about the car: its pin (hydrant distance), when it parked
    // (7-day and commercial caps) and whether the side was a coin flip. Callers that did not pass a pin get this for free,
    // so the planner and the week strip agree with the verdict on the map.
    final ps = session;
    if (ps != null && ps.segmentId == seg.segmentId && pinLat == null && pinLng == null) {
      pinLat = ps.lat;
      pinLng = ps.lng;
      parkedSinceWall ??= NycClock.toWall(ps.startedAt);
      sideUnconfirmed = sideUnconfirmed || _sideUnconfirmedFor == ps.id;
    }
    // Local, never shared: a shared map was overwritten by concurrent evaluations at a different time (a later arrival),
    // so a map refresh could mix paper-sign rules computed for another moment.
    final temp = tempRules ?? await buildTempRules(now, stay ?? (unattended ? Mission.parkUnattended.horizon : mission.horizon));
    final rules = [
      ...await db.rulesFor(seg.segmentId),
      ...?temp[seg.segmentId]
    ];
    final meter = await db.meterForSegment(seg.segmentId);
    final unreadable = (await db.unreadableSignsForSegments([seg.segmentId]))[seg.segmentId] ?? 0;
    final permitList = permits ?? await db.permitsFor(seg.segmentId, endingAfter: now);
    double? hydrant;
    if (pinLat != null && pinLng != null)
      hydrant = await db.nearestHydrantFt(pinLat, pinLng);
    return RuleEvaluator.evaluate(_evalInput(seg,
        now: now,
        rules: rules,
        meter: meter,
        unreadable: unreadable,
        permits: permitList,
        hydrantFt: hydrant,
        parkedSince: parkedSinceWall,
        sideUnconfirmed: sideUnconfirmed,
        stay: stay,
        // A planned stay is by definition unattended parking, whatever mission chip is selected for the next few minutes.
        missionOverride: (stay != null || unattended) ? Mission.parkUnattended : null));
  }

  /// The seven-day strip for one curb: each hour answered by the same evaluator as the map, using this block's rules, meter,
  /// permits and your paper signs, as an unattended stay. Today's weather flags are carried for 24 hours and then dropped; the holiday calendar is carried throughout.
  Future<List<StripDay>> weekStrip(CurbSegment seg, {DateTime? startWall}) async {
    final start = startWall ?? NycClock.nowWall();
    final temp = await buildTempRules(start, const Duration(days: 8));
    final rules = [...await db.rulesFor(seg.segmentId), ...?temp[seg.segmentId]];
    final meter = await db.meterForSegment(seg.segmentId);
    final unreadable = (await db.unreadableSignsForSegments([seg.segmentId]))[seg.segmentId] ?? 0;
    final permits = await db.permitsFor(seg.segmentId, endingAfter: start);
    final ps = session;
    final isParked = ps != null && ps.segmentId == seg.segmentId;
    final hydrant = isParked ? await db.nearestHydrantFt(ps.lat, ps.lng) : null;
    final unconfirmed = isParked && _sideUnconfirmedFor == ps.id;
    return WeekStrip.build(
      startWall: start,
      evalAt: (t, stay) => RuleEvaluator.evaluate(_evalInput(seg,
          now: t,
          rules: rules,
          meter: meter,
          unreadable: unreadable,
          permits: permits,
          hydrantFt: hydrant,
          sideUnconfirmed: unconfirmed,
          stay: stay,
          missionOverride: Mission.parkUnattended,
          overridesOverride: t.difference(start) < const Duration(hours: 1) ? null : overrides.viewAt(t, now: start))),
    );
  }

  int _nearbyGen = 0;

  Future<void> refreshNearby(
      {double? lat, double? lng, bool notify = true}) async {
    if (lat != null && lng != null) viewCenter = GeoPoint(lat, lng);
    final gen = ++_nearbyGen;
    final now = NycClock.nowWall();
    final tempRules = await buildTempRules(now, mission.horizon);
    await db.followLocation(viewCenter.lat, viewCenter.lng); // opens the borough pack for this spot when installed
    final near = await db.segmentsNear(viewCenter.lat, viewCenter.lng,
        radiusM: 300, limit: 40);
    final ids = near.map((n) => n.segment.segmentId).toList();
    final rules = await db.rulesForSegments(ids);
    final unreadable = await db.unreadableSignsForSegments(ids);
    final permits = await db.permitsForSegments(ids, now);
    final meters = await db.metersForSegments(ids);
    final out = <CurbEval>[];
    for (final n in near) {
      final s = n.segment;
      final v = RuleEvaluator.evaluate(_evalInput(s,
          now: now,
          rules: [...?rules[s.segmentId], ...?tempRules[s.segmentId]],
          meter: meters[s.segmentId],
          unreadable: unreadable[s.segmentId] ?? 0,
          permits: permits[s.segmentId] ?? const []));
      out.add(CurbEval(
        segment: s,
        distanceM: n.distanceM,
        verdict: v,
        ruleCount: (rules[s.segmentId] ?? const []).length,
        closures: closures.isEmpty
            ? const []
            : ClosureMatcher.affecting(
                segmentStreet: s.street,
                lat: s.lat,
                lng: s.lng,
                closures: closures,
                wallNow: now),
      ));
    }
    if (gen != _nearbyGen)
      return; // a newer refresh (map moved, settings changed) started: never overwrite it with stale data
    nearby = out;
    if (session != null) {
      await _refreshSessionVerdict();
      await _replanIfMoveByChanged();
    }
    unawaited(_pushCar());
    if (notify) _notify();
  }

  /// Nearby curbs after the map filters (feeder / spot-sniper ordering) are applied.
  List<CurbEval> get filteredNearby {
    var l = nearby;
    if (transitOnly)
      l = l
          .where((e) =>
              (e.segment.feederM ?? double.infinity) <=
              settings.value.transitRadius.meters)
          .toList();
    if (mission == Mission.spotSniper) {
      int rank(Verdict v) =>
          v == Verdict.allowed ? 0 : (v == Verdict.restricted ? 1 : 2);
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

  /// Session mutations (park, end, flip, receipt, re-plan) run one at a time. Without this a Bluetooth disconnect, a
  /// notification tap and a car action arriving together interleave: an alarm set scheduled AFTER its session was
  /// ended and cancelled stays armed and fires "Move your car" for a car that is no longer parked.
  Future<void> _lockTail = Future<void>.value();

  Future<T> _exclusive<T>(Future<T> Function() body) {
    final run = _lockTail.then((_) => body());
    // The caller gets the error through [run]; the queue itself must keep moving.
    _lockTail = run.then<void>((_) {},
        onError: (Object
            _) {}); // silent-ok: error is delivered to the caller via `run`
    return run;
  }

  /// Re-plan alarms for the active session (settings or lead times changed).
  Future<void> _replan() => _exclusive(_afterSessionChange);

  /// The move-by time the alarms were last planned for; a refresh that finds a different one re-plans them.
  DateTime? _plannedMoveBy;

  static const Duration alarmLookahead = Duration(days: 7);

  Future<CurbVerdict> _alarmVerdict(CurbSegment seg, ParkingSession s) => evaluateSegment(seg,
      pinLat: s.lat,
      pinLng: s.lng,
      parkedSinceWall: NycClock.toWall(s.startedAt),
      sideUnconfirmed: _sideUnconfirmedFor == s.id,
      stay: alarmLookahead);

  /// Re-plan alarms when fresh data (new alerts, a new permit, a moved holiday) changed the first restriction start.
  Future<void> _replanIfMoveByChanged() async {
    final s = session;
    final seg = sessionSegment;
    if (s == null || seg == null) return;
    try {
      final mb = (await _alarmVerdict(seg, s)).moveBy;
      if (mb != _plannedMoveBy) await _replan();
    } catch (e, st) {
      CrashLog.recordError('replan check', e, st);
    }
  }

  Future<void> _refreshSessionVerdict() async {
    final s = session;
    if (s == null) return;
    final seg = await db.segment(s.segmentId);
    if (seg == null) return;
    sessionSegment = seg;
    if (_sideChecked != s.id) await _loadSideUnconfirmed(s);
    sessionVerdict = await evaluateSegment(seg,
        pinLat: s.lat,
        pinLng: s.lng,
        parkedSinceWall: NycClock.toWall(s.startedAt),
        sideUnconfirmed: _sideUnconfirmedFor == s.id,
        // A parked car is unattended by definition, whatever mission chip is selected now (quick drop-off must not hide ASP).
        unattended: true);
  }

  /// Id of the session whose curb side was a coin flip nobody has confirmed (in memory; rebuilt from the park record on restore).
  String? _sideUnconfirmedFor;
  String? _sideChecked;

  /// After an app restart the flag comes back from the saved park record: ambiguous and never flipped.
  Future<void> _loadSideUnconfirmed(ParkingSession s) async {
    _sideChecked = s.id;
    try {
      if (!settings.value.parkRecord) return;
      final rec = ParkRecord.latestFor(await db.listVault(kinds: {VaultKind.parkRecord}), s.id);
      final d = rec?.data;
      if (d != null && d['ambiguous'] == true && d['flippedAt'] == null) _sideUnconfirmedFor = s.id;
    } catch (e, st) {
      CrashLog.recordError('side unconfirmed restore', e, st);
    }
  }

  /// Resolve the current position without starting a session (map recentre).
  /// Show a short status line on the map strip.
  void announce(String message) {
    statusMessage = message;
    _notify();
  }

  /// Source for "Pinpoint me"; replaceable in tests.
  PinpointSource pinpointSource = GeolocatorPinpointSource();

  /// Find the exact current position (samples GPS until accurate), say how good it is, and snap the curb fix to it.
  /// A stale cached position is never presented as live. Callers move the map to the returned result.
  Future<PinpointOutcome> pinpoint() async {
    statusMessage = const PinpointMessage(PinpointMessageKind.finding).text(CurbL10n.t);
    _notify();
    final o = await pinpointSource.locate();
    final r = o.result;
    if (r == null) {
      statusMessage = PinpointEngine.describeFailure(o.failure ?? PinpointFailure.noFix, l: CurbL10n.t);
      _notify();
      return o;
    }
    if (!r.isStale) {
      lastFix = await fusion.resolve(lat: r.lat, lng: r.lng, accuracyM: r.accuracyM) ?? lastFix;
    }
    statusMessage = PinpointEngine.describe(r, l: CurbL10n.t);
    _notify();
    return o;
  }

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
  Future<FusedFix?> parkAtCurrentLocation(
      {SessionSource source = SessionSource.manual}) async {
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
    var chosen = fix.segment!;
    String? sideNote;
    if (fix.ambiguous &&
        settings.value.autoSide &&
        chosen.oppositeSegmentId != null) {
      final heading = await travelHeading.recentHeading();
      final opp =
          heading == null ? null : await db.segment(chosen.oppositeSegmentId!);
      if (heading != null && opp != null) {
        final aIsRight = SideInference.rightCurbIsA(
            headingDeg: heading,
            axisDeg: chosen.axisDeg ?? opp.axisDeg,
            aLat: chosen.lat,
            aLng: chosen.lng,
            bLat: opp.lat,
            bLng: opp.lng);
        if (aIsRight != null) {
          chosen = aIsRight ? chosen : opp;
          sideNote = 'right side of the way you were driving';
        }
      }
    }
    final parked = await parkHere(chosen.segmentId,
        lat: fix.lat,
        lng: fix.lng,
        source: source,
        meta: ParkMeta(
            accuracyM: fix.accuracyM,
            method: fix.method.name,
            ambiguous: fix.ambiguous,
            sideNote: sideNote));
    _sideChecked = parked.id;
    _sideUnconfirmedFor = fix.ambiguous ? parked.id : null;
    if (fix.ambiguous) await _exclusive(_afterSessionChange);
    if (sideNote != null) {
      statusMessage =
          'Two curbs were equally likely, so I picked the ${chosen.sideName} curb: the $sideNote. Tap Flip if that is wrong.';
    } else if (fix.ambiguous) {
      statusMessage =
          'Two curbs are equally likely. Tap Flip if this is the wrong side.';
    }
    _notify();
    return fix;
  }

  Future<ParkingSession> parkHere(String segmentId,
          {double? lat,
          double? lng,
          SessionSource source = SessionSource.manual,
          ParkMeta? meta}) =>
      _exclusive(() => _parkHereLocked(segmentId,
          lat: lat, lng: lng, source: source, meta: meta));

  Future<ParkingSession> _parkHereLocked(String segmentId,
      {double? lat,
      double? lng,
      SessionSource source = SessionSource.manual,
      ParkMeta? meta}) async {
    final seg = await db.segment(segmentId);
    if (seg == null) throw StateError('Unknown segment $segmentId');
    if (session != null) await _endSessionLocked(pulse: false);
    final s = ParkingSession(
      id: _uuid.v4(),
      segmentId: segmentId,
      lat: lat ?? seg.lat,
      lng: lng ?? seg.lng,
      startedAt: DateTime.now().toUtc(),
      source: source,
      plate: profile.hasPlate ? profile.licensePlate : null,
    );
    if (_pendingReceiptExpiry != null &&
        _pendingReceiptAt != null &&
        DateTime.now().difference(_pendingReceiptAt!) <
            const Duration(minutes: 30)) {
      s.paidUntil = _pendingReceiptExpiry;
      s.paidZoneLat = s.lat;
      s.paidZoneLng = s.lng;
    }
    _pendingReceiptExpiry = null;
    session = s;
    await db.saveSession(s);
    await _afterSessionChange();
    unawaited(announceSession());
    if (settings.value.parkRecord) await _saveParkRecord(s, meta);
    return s;
  }

  /// Saves the "parking record" (what the app knew when you parked) to the vault. Never blocks or fails parking.
  Future<void> _saveParkRecord(ParkingSession s, ParkMeta? meta,
      {String? replaceId, bool flipped = false, DateTime? capturedAt}) async {
    try {
      final data = ParkRecord.dataFor(
        session: s,
        segment: sessionSegment,
        verdict: sessionVerdict,
        accuracyM: meta?.accuracyM,
        method: meta?.method,
        ambiguous: meta?.ambiguous ?? false,
        sideNote: flipped ? 'you flipped the side' : meta?.sideNote,
        flippedAt: flipped ? DateTime.now().toUtc() : null,
        dataRevision: await db.getSetting('seed_rev') ?? 'unknown',
        evaluatedAt: DateTime.now().toUtc(),
        mission: mission.name,
      );
      await db.putVault(VaultEntry(
          id: replaceId ?? _uuid.v4(),
          kind: VaultKind.parkRecord,
          capturedAt: capturedAt ?? DateTime.now().toUtc(),
          rawText: '',
          data: data));
    } catch (e, st) {
      CrashLog.recordError('park record', e,
          st); // the record is a convenience; parking itself must not fail
    }
  }

  Future<void> _afterSessionChange() async {
    final s = session;
    if (s == null) return;
    await _refreshSessionVerdict();
    final seg = sessionSegment;
    final v = sessionVerdict;
    if (seg != null && v != null) {
      final permits =
          await db.permitsFor(s.segmentId, endingAfter: NycClock.nowWall());
      // Alarms look a full week ahead (a Wednesday street-cleaning rule must warn even though the on-screen verdict only
      // looks 24 h out); the on-screen verdict keeps its own horizon.
      final alarmV = await _alarmVerdict(seg, s);
      _plannedMoveBy = alarmV.moveBy;
      final plan = quietHours.apply(AlarmPlanner.plan(
          session: s,
          verdict: alarmV,
          permits: permits,
          wallNow: NycClock.nowWall(),
          streetName: seg.displayName,
          leadMin: alertLeadMin,
          finalMin: alertFinalMin,
          meterLeadMin: settings.value.meterWarnLeadMin));
      await alarms.schedule(s.id, plan);
      final mb = v.moveBy;
      await alarms.showOngoing(
        mb == null ? 'Parked at ${seg.displayName}' : 'Move by ${_hm(mb)}',
        mb == null
            ? '${seg.sideName} curb: ${v.headline}'
            : '${seg.displayName}: ${v.governing?.title ?? v.headline}',
      );
    }
    if (s.paidUntil != null && s.paidZoneLat != null && s.paidZoneLng != null) {
      await drift.arm(zoneLat: s.paidZoneLat!, zoneLng: s.paidZoneLng!);
    }
    await _pushCar();
    _notify();
  }

  static String _hm(DateTime t) => DisplayFormat.clock(t);

  Future<int> armHearingReminders(String summons, DateTime hearingWall) async =>
      !settings.value.hearingReminders
          ? 0 // the user turned hearing reminders off in Settings
          : alarms.schedule(
              'hearing:$summons',
              quietHours.apply(AlarmPlanner.planHearing(
                  summons: summons,
                  hearingWall: hearingWall,
                  wallNow: NycClock.nowWall())));

  /// Schedule 14/3/1-day reminders for a scanned summons.
  Future<int> armTicketReminders(String summons, DateTime issuedWall) async =>
      !settings.value.ticketReminders
          ? 0 // the user turned ticket reminders off in Settings
          : alarms.schedule(
              'ticket:$summons',
              quietHours.apply(AlarmPlanner.planTicket(
                  summons: summons,
                  issuedWall: issuedWall,
                  wallNow: NycClock.nowWall())));

  /// Cancel the deadline and hearing reminders armed for [summons] (the ticket was deleted, paid or dismissed).
  Future<void> cancelTicketReminders(String summons) async {
    await alarms.cancelForSession('ticket:$summons');
    await alarms.cancelForSession('hearing:$summons');
  }

  /// 1-tap curb-side flip for the active session.
  Future<void> flipSessionSide() => _exclusive(_flipLocked);

  Future<void> _flipLocked() async {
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
    if (_sideUnconfirmedFor == s.id) _sideUnconfirmedFor = null; // the person looked at the side and chose
    _sideChecked = s.id;
    await db.saveSession(s);
    await _afterSessionChange();
    if (settings.value.parkRecord) {
      final prev = ParkRecord.latestFor(
          await db.listVault(kinds: {VaultKind.parkRecord}), s.id);
      final pd = prev?.data ?? const <String, Object?>{};
      // One record per session. Keep the ORIGINAL capture time and fix details (it is evidence of what the app saw when you
      // parked); only the side, verdict and a "flipped" marker change.
      await _saveParkRecord(
          s,
          ParkMeta(
              accuracyM: (pd['accuracyM'] as num?)?.toDouble(),
              method: pd['method'] as String?,
              ambiguous: pd['ambiguous'] == true),
          replaceId: prev?.id,
          flipped: true,
          capturedAt: prev?.capturedAt);
    }
  }

  Future<void> endSession({bool pulse = true}) =>
      _exclusive(() => _endSessionLocked(pulse: pulse));

  Future<void> _endSessionLocked({bool pulse = true}) async {
    final s = session;
    if (s == null) return;
    s.endedAt = DateTime.now().toUtc();
    await db.saveSession(s);
    await alarms.cancelForSession(s.id);
    await alarms.clearOngoing();
    await drift.disarm();
    if (pulse && settings.value.shareDepartures)
      unawaited(api.postDeparture(s.segmentId)); // opt-in only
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
      await _exclusive(() async {
        if (session?.id != s.id) return; // ended while this receipt was queued
        s.paidUntil = instant;
        s.paidZoneLat = s.lat;
        s.paidZoneLng = s.lng;
        await db.saveSession(s);
        await _afterSessionChange();
      });
    } else {
      _pendingReceiptExpiry = instant;
      _pendingReceiptAt = DateTime.now();
      statusMessage =
          'Receipt armed: it will attach to your next parking spot.';
      _notify();
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Car / Bluetooth hooks
  // ----------------------------------------------------------------------------------------------

  Future<void> _carParkHere(String segmentId) async {
    final seg = await db.segment(segmentId);
    if (seg == null) return;
    await parkHere(segmentId,
        lat: seg.lat, lng: seg.lng, source: SessionSource.carAction);
  }

  Future<void> _carFlip(
      String segmentId, String? oppositeId, String mode) async {
    if (mode == 'session' && session != null) {
      await flipSessionSide();
    } else {
      previewSegmentId = oppositeId;
      _notify();
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Parking cues recorded while the app was not on screen (no background location)
  // ----------------------------------------------------------------------------------------------

  /// Settings key holding ONLY the instant (epoch ms) of the last "car disconnected / activity ended" cue that has no
  /// position yet. No coordinates are ever stored for it; it is erased with "Delete all my data" like every setting.
  static const pendingCarStopKey = 'pending_car_stop_v1';

  /// A cue this fresh is pinned straight away from the foreground fix (the user is almost certainly still at the car).
  /// An older one only produces the "Park here?" prompt, which needs a tap, because the phone may have walked away.
  static const pinDirectlyWithin = Duration(minutes: 3);
  static const pendingCueMaxAge = Duration(minutes: 30);

  bool _resolvingCue = false;

  /// Test seam for the "Park here?" prompt shown for an older cue (production: [AutomationService.promptParkHereAt]).
  @visibleForTesting
  Future<void> Function(double lat, double lng, double accuracyM, DateTime at)? stalePromptForTest;

  /// Remember that driving ended at [at] without a position. Keeps the newest cue only.
  Future<void> deferCarStop(DateTime at) async {
    final prev = await pendingCarStopAt();
    if (prev != null && !at.toUtc().isAfter(prev)) return;
    await db.setSetting(pendingCarStopKey, '${at.toUtc().millisecondsSinceEpoch}');
  }

  Future<DateTime?> pendingCarStopAt() async {
    final raw = await db.getSetting(pendingCarStopKey);
    final ms = int.tryParse(raw ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  /// Reads the step sensor and credits the steps since the last reading. Does nothing unless "Count my steps" is on and the
  /// permission is granted. Foreground only: called from app start and resume.
  Future<void> recordSteps() async {
    if (_disposed || !settings.value.countSteps) return;
    // Watch first: Health Connect already merges the phone and the Samsung watch without counting a step twice. When it
    // answers, the phone sensor is still read, but only to keep its baseline current (nothing credited, so no double count).
    var watched = false;
    if (settings.value.stepsFromWatch && await steps.hasWatchPermission()) {
      final counts = await steps.watchDailySteps(days: 3);
      if (counts != null) {
        await db.mergeWatchStepDays(StepLedger.watchDays(counts, DateTime.now()));
        watched = true;
      }
    }
    if (!await steps.hasPermission()) return;
    final total = await steps.readTotal();
    if (total == null) return;
    final now = StepSnapshot(total, DateTime.now());
    final last = await db.lastStepSnapshot();
    await db.saveStepReading(now, watched ? null : StepLedger.credit(last: last, now: now));
  }

  Future<void> _watchStepsTurnedOn() async {
    if (await steps.watchStatus() != 3 || !await steps.ensureWatchPermission()) {
      await settings.update((s) => s.copyWith(stepsFromWatch: false)); // not available or not allowed: back off, honestly
      return;
    }
    await recordSteps();
  }

  /// Steps counted today (0 when none yet).
  Future<int> stepsToday() async => (await db.stepsByDay())[StepLedger.dayKey(DateTime.now())] ?? 0;

  Future<void> _stepCountingTurnedOn() async {
    if (!await steps.isSupported() || !await steps.ensurePermission()) {
      await settings.update((s) => s.copyWith(countSteps: false)); // no sensor or no permission: switch back off, honestly
      return;
    }
    await recordSteps();
  }

  /// Called when the app returns to the foreground (and after start-up). Resolves a pending cue with a FOREGROUND fix.
  Future<void> onAppResumed() async {
    await resolvePendingCarStop();
    unawaited(recordSteps().catchError((Object e, StackTrace st) => CrashLog.recordError('record steps', e, st)));
    if (!_disposed && session == null) {
      unawaited(refreshNearby(notify: true).catchError((Object e, StackTrace st) => CrashLog.recordError('resume refresh', e, st)));
    }
  }

  /// True while the app is in the foreground (or the state is unknown, as in tests, so ticks keep working there).
  bool _appVisible() {
    final st = WidgetsBinding.instance.lifecycleState;
    return st == null || st == AppLifecycleState.resumed;
  }

  /// If a cue is pending and the app is on screen: read one fix, resolve the curb and park (fresh cue) or ask (older cue).
  /// Nothing happens in the background, and a missing fix keeps the cue until it ages out.
  Future<void> resolvePendingCarStop() async {
    if (_resolvingCue || _disposed) return;
    final at = await pendingCarStopAt();
    if (at == null) return;
    final age = DateTime.now().toUtc().difference(at);
    if (age > pendingCueMaxAge) {
      await db.setSetting(pendingCarStopKey, '');
      return;
    }
    if (!ForegroundGate.isForeground) return;
    _resolvingCue = true;
    try {
      final gps = await fusion.gps.currentFix();
      if (gps == null) return; // no fix yet: keep the cue, try again at the next resume
      await db.setSetting(pendingCarStopKey, ''); // consumed: never prompt twice for one cue
      if (age <= pinDirectlyWithin) {
        final fix = await fusion.resolve(lat: gps.lat, lng: gps.lng, accuracyM: gps.accuracyM);
        if (fix?.segment == null) return;
        await _autoPark(fix!);
      } else {
        final hook = stalePromptForTest;
        if (hook != null) {
          await hook(gps.lat, gps.lng, gps.accuracyM, at);
        } else {
          await automation.promptParkHereAt(lat: gps.lat, lng: gps.lng, accuracyM: gps.accuracyM, at: at);
        }
      }
    } finally {
      _resolvingCue = false;
    }
  }

  /// Pin the resolved fix as a Bluetooth parking and say so (shared by live, replayed and foreground-resolved cues).
  Future<void> _autoPark(FusedFix fix) async {
    lastFix = fix;
    final cur = session;
    // The stereo dropping while the car sits at the pinned spot (engine off, phone leaves) is the same parking:
    // re-parking would reset the 7-day timer and discard an armed meter receipt.
    if (cur != null &&
        cur.endedAt == null &&
        haversineM(fix.lat, fix.lng, cur.lat, cur.lng) <= 25) return;
    await parkHere(fix.segment!.segmentId,
        lat: fix.lat, lng: fix.lng, source: SessionSource.bluetooth);
    await alarms.showNow(
      'Parked: ${fix.segment!.displayName}',
      '${fix.segment!.sideName} curb. ${sessionVerdict?.headline ?? ''}${fix.ambiguous ? '  Wrong side? Open the app and tap Flip.' : ''}',
      urgent: false,
    );
  }

  /// Test seam for the (private) Bluetooth handler.
  @visibleForTesting
  Future<void> onBluetoothForTest(BtEvent e) => _onBluetooth(e);

  Future<void> _onBluetooth(BtEvent e) async {
    automation.onBluetoothEvent(e);
    if (e.type == BtEventType.disconnected) {
      // Queued while the app was not running and replayed much later: the car is long gone from that spot.
      if (DateTime.now().toUtc().difference(e.at.toUtc()) >
          const Duration(minutes: 30)) return;
      if (e.lat == null || e.lng == null) {
        // Background location was removed: the receiver records only WHEN the stereo dropped, never where. The position
        // is read now if the app is on screen, otherwise when the user next opens it or taps the notification.
        await deferCarStop(e.at);
        await resolvePendingCarStop();
        return;
      }
      // An event with a position (queued by an older build before the update): same handling as before.
      final fix =
          await fusion.resolve(lat: e.lat, lng: e.lng, accuracyM: e.accuracyM);
      if (fix?.segment == null) return;
      await _autoPark(fix!);
    } else if (session != null) {
      // Reconnect = driver is back. Confirm the car actually moved before releasing the spot.
      final s = session!;
      Timer(const Duration(seconds: 90), () async {
        if (_disposed) return;
        try {
          final fix = await fusion.gps.currentFix();
          if (fix != null &&
              session?.id == s.id &&
              haversineM(fix.lat, fix.lng, s.lat, s.lng) > 25) {
            await endSession();
          }
        } catch (e, st) {
          CrashLog.recordError('bluetooth reconnect check', e,
              st); // never an unhandled error from a bare Timer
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
          detail: e.verdict.carLine,
          lat: e.segment.lat,
          lng: e.segment.lng,
          distanceM: e.distanceM,
          verdict: e.verdict.wireName,
          sideName: e.segment.sideName,
          oppositeSideName: e.segment.oppositeSideName,
        ),
    ];
    await bridge.pushCurbs(cars,
        userLat: viewCenter.lat, userLng: viewCenter.lng);
    final s = session, seg = sessionSegment, v = sessionVerdict;
    if (s != null && seg != null) {
      await bridge.pushSession(CarSessionPayload(
        segmentId: s.segmentId,
        title: seg.displayName,
        sideName: seg.sideName,
        oppositeSideName: seg.oppositeSideName,
        statusLine: v?.carLine ?? '',
        lat: s.lat,
        lng: s.lng,
        expiresAtMs: sessionDeadline(
                paidUntil: s.paidUntil,
                moveByInstant:
                    v?.moveBy == null ? null : NycClock.toInstant(v!.moveBy!))
            ?.millisecondsSinceEpoch,
      ));
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Pack sync
  // ----------------------------------------------------------------------------------------------

  /// Check the manifest and install a newer Bronx pack if one exists. Returns a human-readable result.
  Future<String> syncPack({required Future<String> Function() tempDir}) async {
    final r = await _packSync.sync(tempDir: tempDir);
    if (r.installed) await refreshNearby();
    return r.message;
  }
}
