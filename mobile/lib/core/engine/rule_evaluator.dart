import 'dart:math' as math;

import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../models/vehicle_profile.dart';

/// Deterministic NYC Title 34 curb rule engine.
///
/// Pure Dart: no I/O, no clock reads. Every input (including "now") is passed in, so results are
/// reproducible and unit-testable. All `DateTime`s are NYC wall-clock values (see [NycClock]).
///
/// Precedence (lowest number wins): NO_STOPPING > NO_STANDING > NO_PARKING >
/// COMMERCIAL_LOADING_ONLY > METERED > ASP_STREET_CLEANING > UNRESTRICTED_7_DAY.

enum Verdict { allowed, restricted, forbidden }

enum FindingSeverity { info, soft, hard }

class Citations {
  static const grace = '34 RCNY § 4-08 (5-minute grace)';
  static const hydrant = '34 RCNY § 4-08 (15 ft hydrant clearance)';
  static const truckBan = '34 RCNY § 4-08 (overnight truck ban, residential streets)';
  static const commercialCap = '34 RCNY § 4-08 (3-hour commercial parking limit)';
  static const abandoned7Day = '34 RCNY § 4-08(m)(9) (7-day vehicle guard)';
  static const meterDrift = '34 RCNY § 4-08(h)(4) (meter receipt valid only in paid zone)';
  static const tempSign = '34 RCNY § 4-08(a)(6) (temporary signs)';
  static const sweeperMyth = 'Posted ASP rules apply for the full window, even if the sweeper already passed.';
}

class TimeWindow {
  const TimeWindow(this.start, this.end);
  final DateTime start;
  final DateTime end;
  bool contains(DateTime t) => !t.isBefore(start) && t.isBefore(end);
  @override
  String toString() => 'TimeWindow($start → $end)';
}

class Finding {
  const Finding({
    required this.severity,
    required this.title,
    required this.detail,
    this.category,
    this.citation,
    this.startsAt,
    this.endsAt,
    this.rule,
  });
  final FindingSeverity severity;
  final RuleCategory? category;
  final String title;
  final String detail;
  final String? citation;
  final DateTime? startsAt;
  final DateTime? endsAt;
  final SignRule? rule;
}

class MeterPlan {
  const MeterPlan({
    required this.windowStart,
    required this.windowEnd,
    required this.maxStayMin,
    required this.rateCentsPerHour,
    required this.canPayAhead,
  });
  final DateTime windowStart;
  final DateTime windowEnd;
  final int maxStayMin;
  final int? rateCentsPerHour;

  /// True when the meter is not yet in effect: you may pay now and the time starts counting at [windowStart].
  final bool canPayAhead;

  /// Time at which a purchase of [minutesPaid] made at [now] stops covering the vehicle.
  /// Pay-ahead: time bought before [windowStart] is counted from [windowStart].
  DateTime coveredUntil(DateTime now, int minutesPaid) {
    final from = now.isBefore(windowStart) ? windowStart : now;
    final bought = from.add(Duration(minutes: math.min(minutesPaid, maxStayMin)));
    return bought.isAfter(windowEnd) ? windowEnd : bought;
  }

  /// Enforcement begins after the statutory +5 minute grace.
  DateTime enforceableAfter(DateTime coveredUntil) => coveredUntil.add(const Duration(minutes: RuleEvaluator.graceMinutes));

  int? costCents(int minutes) => rateCentsPerHour == null ? null : (rateCentsPerHour! * minutes / 60).ceil();
}

class EvalInput {
  const EvalInput({
    required this.segment,
    required this.rules,
    required this.profile,
    required this.mission,
    required this.now,
    required this.overrides,
    this.overlays = const [],
    this.hydrantDistanceFt,
    this.meter,
    this.permits = const [],
    this.parkedSince,
  });

  final CurbSegment segment;
  final List<SignRule> rules;
  final VehicleProfile profile;
  final Mission mission;
  final DateTime now;
  final OverrideState overrides;

  /// Overlay polygons that contain the evaluated point (IBZ, STADIUM, ...).
  final List<OverlayZone> overlays;

  /// Distance from the pinned vehicle to the nearest hydrant, if one is within range.
  final double? hydrantDistanceFt;
  final MeterZone? meter;
  final List<ConstructionPermit> permits;

  /// Wall-clock time the vehicle has been continuously parked here (commercial cap, 7-day guard).
  final DateTime? parkedSince;
}

class CurbVerdict {
  const CurbVerdict({
    required this.verdict,
    required this.headline,
    required this.findings,
    required this.governing,
    required this.moveBy,
    required this.graceUntil,
    required this.meterPlan,
    required this.fits,
    required this.usableFeet,
    required this.requiredFeet,
    required this.sweeperMythLocked,
  });

  final Verdict verdict;
  final String headline;
  final List<Finding> findings;
  final Finding? governing;
  final DateTime? moveBy;
  final DateTime? graceUntil;
  final MeterPlan? meterPlan;
  final bool fits;
  final double usableFeet;
  final double requiredFeet;

  /// True when an ASP window is active/upcoming: nothing the user does locally can lift it.
  final bool sweeperMythLocked;

  RuleCategory? get category => governing?.category;
  bool get isParkable => verdict != Verdict.forbidden;

  List<Finding> get hard => findings.where((f) => f.severity == FindingSeverity.hard).toList();
  List<Finding> get soft => findings.where((f) => f.severity == FindingSeverity.soft).toList();
}

class GarageFit {
  const GarageFit({required this.garage, required this.distanceM, required this.heightOk, required this.suvSurchargeLikely});
  final Garage garage;
  final double distanceM;

  /// null = garage height unknown (call ahead).
  final bool? heightOk;
  final bool suvSurchargeLikely;
}

class RuleEvaluator {
  RuleEvaluator._();

  static const int graceMinutes = 5;
  static const int commercialCapMinutes = 180;
  static const double hydrantClearanceFt = 15.0;
  static const double fitBufferFt = 3.0;
  static const int truckBanStartMin = 21 * 60;
  static const int truckBanEndMin = 5 * 60;

  // ------------------------------------------------------------------------------------------
  // Time windows
  // ------------------------------------------------------------------------------------------

  static bool _suspendedOn(SignRule r, DateTime day, OverrideState ov) {
    if (r.category == RuleCategory.aspStreetCleaning) return ov.aspSuspendedOn(day);
    if (r.category == RuleCategory.metered && r.isPaid) return ov.metersSuspendedOn(day);
    return false;
  }

  /// Windows of [rule] that intersect [from] .. [from]+[span] (also returns a window that started
  /// the previous evening and is still running at [from]).
  static List<TimeWindow> windowsFor(SignRule r, DateTime from, Duration span, OverrideState ov) {
    final out = <TimeWindow>[];
    final first = DateTime.utc(from.year, from.month, from.day).subtract(const Duration(days: 1));
    final last = from.add(span);
    for (var d = first; !d.isAfter(last); d = d.add(const Duration(days: 1))) {
      if (!r.appliesOnWeekday(d.weekday)) continue;
      if (_suspendedOn(r, d, ov)) continue;
      if (r.schoolDaysOnly && !ov.schoolInSessionOn(d)) continue;
      final start = d.add(Duration(minutes: r.startMin));
      final end = r.endMin > r.startMin ? d.add(Duration(minutes: r.endMin)) : d.add(Duration(days: 1, minutes: r.endMin));
      if (end.isAfter(from) && start.isBefore(last)) out.add(TimeWindow(start, end));
    }
    return out;
  }

  /// First ASP window beginning after [from], skipping suspended days.
  static TimeWindow? nextAspWindow(List<SignRule> rules, DateTime from, OverrideState ov, {Duration lookahead = const Duration(days: 8)}) {
    TimeWindow? best;
    for (final r in rules.where((r) => r.category == RuleCategory.aspStreetCleaning)) {
      for (final w in windowsFor(r, from, lookahead, ov)) {
        if (w.start.isAfter(from) && (best == null || w.start.isBefore(best.start))) best = w;
      }
    }
    return best;
  }

  static bool _isOvernight(DateTime t) {
    final m = t.hour * 60 + t.minute;
    return m >= truckBanStartMin || m < truckBanEndMin;
  }

  /// Next instant the overnight truck ban begins (9 PM).
  static DateTime _nextBanStart(DateTime t) {
    final today = DateTime.utc(t.year, t.month, t.day, 21);
    return t.isBefore(today) ? today : today.add(const Duration(days: 1));
  }

  /// Next instant the overnight ban ends (5 AM).
  static DateTime _banEnd(DateTime t) {
    final m = t.hour * 60 + t.minute;
    final base = m >= truckBanStartMin ? DateTime.utc(t.year, t.month, t.day).add(const Duration(days: 1)) : DateTime.utc(t.year, t.month, t.day);
    return base.add(const Duration(hours: 5));
  }

  // ------------------------------------------------------------------------------------------
  // Mission semantics (what each rule actually bars)
  // ------------------------------------------------------------------------------------------

  static bool _unattended(Mission m) => m == Mission.parkUnattended || m == Mission.spotSniper;

  static bool _binds(RuleCategory c, Mission m, VehicleProfile p) {
    switch (c) {
      case RuleCategory.noStopping:
        return true;
      case RuleCategory.noStanding:
        return m != Mission.quickDropOff; // passengers may be picked up / dropped off
      case RuleCategory.noParking:
        return _unattended(m);
      case RuleCategory.commercialLoadingOnly:
        if (p.vehicleClass.mayUseCommercialZones) return _unattended(m); // loading/unloading only, no parking
        return m != Mission.quickDropOff;
      case RuleCategory.metered:
        return m != Mission.quickDropOff;
      case RuleCategory.aspStreetCleaning:
        return _unattended(m);
      case RuleCategory.unrestricted7Day:
        return false;
    }
  }

  static bool _noGrace(RuleCategory c) => c == RuleCategory.noStopping || c == RuleCategory.noStanding;

  static String _hm(DateTime t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final mm = t.minute.toString().padLeft(2, '0');
    return '$h12:$mm ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  static String _dayHm(DateTime t, DateTime now) {
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    final tomorrow = DateTime.utc(now.year, now.month, now.day).add(const Duration(days: 1));
    final isTomorrow = t.year == tomorrow.year && t.month == tomorrow.month && t.day == tomorrow.day;
    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final when = sameDay ? '' : (isTomorrow ? 'tomorrow ' : '${wd[t.weekday - 1]} ');
    return '$when${_hm(t)}';
  }

  // ------------------------------------------------------------------------------------------
  // Evaluate
  // ------------------------------------------------------------------------------------------

  static CurbVerdict evaluate(EvalInput i) {
    final now = i.now;
    final p = i.profile;
    final seg = i.segment;
    final ov = i.overrides;
    final horizon = i.mission.horizon;
    final span = horizon + const Duration(hours: 1);
    final findings = <Finding>[];
    var sweeperLock = false;
    MeterPlan? meterPlan;
    DateTime? graceUntil;

    void add(Finding f) => findings.add(f);

    // ---- geometry / vehicle fit ----------------------------------------------------------------
    final required = p.requiredCurbFeet;
    final fits = seg.usableCurbLengthFt >= required;
    if (_unattended(i.mission) && !fits) {
      add(Finding(
        severity: FindingSeverity.hard,
        title: "Doesn't fit",
        detail: 'Usable curb is ${seg.usableCurbLengthFt.toStringAsFixed(0)} ft after hydrant clearance; '
            'you need ${required.toStringAsFixed(0)} ft (${p.lengthFeet.toStringAsFixed(0)} ft + 3 ft).',
      ));
    }
    if (i.hydrantDistanceFt != null && i.hydrantDistanceFt! <= hydrantClearanceFt && i.mission != Mission.quickDropOff) {
      add(Finding(
        severity: FindingSeverity.hard,
        category: RuleCategory.noStanding,
        title: 'Hydrant within 15 ft',
        detail: 'Nearest hydrant is ${i.hydrantDistanceFt!.toStringAsFixed(0)} ft away. Move at least 15 ft clear.',
        citation: Citations.hydrant,
      ));
    }

    // ---- vehicle-class rules --------------------------------------------------------------------
    final unattended = _unattended(i.mission);
    final ibz = seg.isIndustrialBusinessZone || i.overlays.any((o) => o.kind == 'IBZ');
    if (seg.isParkway && p.vehicleClass != VehicleClass.civilianPov && p.vehicleClass != VehicleClass.fhvTaxi) {
      add(Finding(
        severity: FindingSeverity.hard,
        category: RuleCategory.noStopping,
        title: 'Commercial vehicles barred on parkways',
        detail: '${seg.street} is a parkway. ${p.vehicleClass.label} may not stop or park here.',
      ));
    }
    if (p.vehicleClass == VehicleClass.tractorTrailer && seg.isResidential && unattended) {
      add(const Finding(
        severity: FindingSeverity.hard,
        category: RuleCategory.noParking,
        title: 'Tractor-trailers barred from residential curbs',
        detail: 'Tractor-trailers may not park on residential streets at any hour.',
        citation: Citations.truckBan,
      ));
    }
    if (p.vehicleClass.isTruck && seg.isResidential && !ibz && unattended) {
      if (_isOvernight(now)) {
        add(Finding(
          severity: FindingSeverity.hard,
          category: RuleCategory.noParking,
          title: 'Overnight truck ban in effect',
          detail: 'Trucks may not park on residential streets 9 PM – 5 AM. Ban ends ${_dayHm(_banEnd(now), now)}.',
          citation: Citations.truckBan,
          endsAt: _banEnd(now),
        ));
      } else {
        final start = _nextBanStart(now);
        if (start.difference(now) <= horizon) {
          add(Finding(
            severity: FindingSeverity.soft,
            category: RuleCategory.noParking,
            title: 'Truck ban starts ${_hm(start)}',
            detail: 'Move this truck off residential streets before 9 PM.',
            citation: Citations.truckBan,
            startsAt: start,
          ));
        }
      }
    }
    if (p.vehicleClass.isCommercial && unattended && !ibz && !_isOvernight(now)) {
      final since = i.parkedSince ?? now;
      final capEnd = since.add(const Duration(minutes: commercialCapMinutes));
      if (!capEnd.isAfter(now)) {
        add(Finding(
          severity: FindingSeverity.hard,
          category: RuleCategory.noParking,
          title: '3-hour commercial limit exceeded',
          detail: 'Parked since ${_dayHm(since, now)}. Commercial vehicles may park 3 hours maximum.',
          citation: Citations.commercialCap,
        ));
      } else {
        add(Finding(
          severity: FindingSeverity.soft,
          category: RuleCategory.noParking,
          title: '3-hour commercial limit',
          detail: 'Move by ${_dayHm(capEnd, now)}.',
          citation: Citations.commercialCap,
          startsAt: capEnd,
        ));
      }
    }

    // ---- 7-day guard -----------------------------------------------------------------------------
    if (i.parkedSince != null && unattended) {
      final days = now.difference(i.parkedSince!);
      final deadline = i.parkedSince!.add(const Duration(days: 7));
      if (days >= const Duration(days: 7)) {
        add(const Finding(
          severity: FindingSeverity.hard,
          title: 'Parked 7+ days',
          detail: 'Vehicles left in one spot 7 days or more can be treated as abandoned. Move it now.',
          citation: Citations.abandoned7Day,
        ));
      } else if (days >= const Duration(days: 6)) {
        add(Finding(
          severity: FindingSeverity.soft,
          title: '7-day limit approaching',
          detail: 'Move the vehicle by ${_dayHm(deadline, now)}.',
          citation: Citations.abandoned7Day,
          startsAt: deadline,
        ));
      }
    }

    // ---- sign rules ------------------------------------------------------------------------------
    for (final r in i.rules) {
      if (r.permitExempt.contains(p.permitType.name)) continue;
      if (!_binds(r.category, i.mission, p)) continue;
      final windows = windowsFor(r, now, span, ov);
      TimeWindow? active;
      TimeWindow? next;
      for (final w in windows) {
        if (w.contains(now)) active = w;
        if (w.start.isAfter(now) && (next == null || w.start.isBefore(next.start))) next = w;
      }

      if (r.category == RuleCategory.aspStreetCleaning && (active != null || (next != null && next.start.difference(now) <= horizon))) {
        sweeperLock = true;
      }

      if (active != null) {
        final inGrace = !_noGrace(r.category) && now.isBefore(active.start.add(const Duration(minutes: graceMinutes)));
        if (inGrace) {
          final until = active.start.add(const Duration(minutes: graceMinutes));
          graceUntil = graceUntil == null || until.isAfter(graceUntil) ? until : graceUntil;
          add(Finding(
            severity: FindingSeverity.soft,
            category: r.category,
            title: '${r.category.label} just started',
            detail: 'Grace period until ${_hm(until)}. Move before then. "${r.rawText}"',
            citation: Citations.grace,
            startsAt: until,
            endsAt: active.end,
            rule: r,
          ));
          continue;
        }
        switch (r.category) {
          case RuleCategory.metered:
            final plan = _meterPlan(r, active, i.meter, now);
            meterPlan ??= plan;
            add(Finding(
              severity: FindingSeverity.soft,
              category: r.category,
              title: r.isPaid ? 'Pay to park (meter in effect)' : '${_stay(r.maxStayMin)} limit in effect',
              detail: '${r.isPaid ? 'Metered until ${_hm(active.end)}. ' : 'Until ${_hm(active.end)}. '}'
                  'Maximum stay ${plan.maxStayMin} min. "${r.rawText}"',
              startsAt: active.start,
              endsAt: active.end,
              rule: r,
            ));
          case RuleCategory.commercialLoadingOnly:
            add(Finding(
              severity: FindingSeverity.hard,
              category: r.category,
              title: p.vehicleClass.mayUseCommercialZones ? 'Loading/unloading only: no parking' : 'Commercial vehicles only',
              detail: 'Until ${_hm(active.end)}. "${r.rawText}"',
              endsAt: active.end,
              rule: r,
            ));
          case RuleCategory.aspStreetCleaning:
            add(Finding(
              severity: FindingSeverity.hard,
              category: r.category,
              title: 'Street cleaning in effect',
              detail: 'No parking until ${_hm(active.end)}. ${Citations.sweeperMyth} "${r.rawText}"',
              endsAt: active.end,
              rule: r,
            ));
          case RuleCategory.noStopping:
          case RuleCategory.noStanding:
          case RuleCategory.noParking:
          case RuleCategory.unrestricted7Day:
            add(Finding(
              severity: FindingSeverity.hard,
              category: r.category,
              title: '${r.category.label} in effect',
              detail: 'Until ${_dayHm(active.end, now)}. "${r.rawText}"',
              endsAt: active.end,
              rule: r,
            ));
        }
      } else if (next != null && next.start.difference(now) <= horizon) {
        if (r.category == RuleCategory.metered) {
          final plan = _meterPlan(r, next, i.meter, now);
          meterPlan ??= plan;
          add(Finding(
            severity: FindingSeverity.soft,
            category: r.category,
            title: r.isPaid ? 'Meter starts ${_dayHm(next.start, now)}' : '${_stay(r.maxStayMin)} limit starts ${_dayHm(next.start, now)}',
            detail: r.isPaid
                ? 'You may pay ahead now: purchased time counts from ${_hm(next.start)}. "${r.rawText}"'
                : '"${r.rawText}"',
            startsAt: next.start,
            endsAt: next.end,
            rule: r,
          ));
        } else {
          add(Finding(
            severity: FindingSeverity.soft,
            category: r.category,
            title: '${r.category.label} starts ${_dayHm(next.start, now)}',
            detail: 'Move before ${_hm(next.start)}${_noGrace(r.category) ? '' : ' (+5 min grace)'}. '
                '${r.category == RuleCategory.aspStreetCleaning ? '${Citations.sweeperMyth} ' : ''}"${r.rawText}"',
            citation: _noGrace(r.category) ? null : Citations.grace,
            startsAt: next.start,
            endsAt: next.end,
            rule: r,
          ));
        }
      }
    }

    // ---- construction permits (night-before watchdog consumes the same data) --------------------------
    if (i.mission != Mission.quickDropOff) {
      for (final pm in i.permits) {
        if (!pm.end.isAfter(now)) continue;
        if (!pm.start.isAfter(now)) {
          add(Finding(
            severity: FindingSeverity.hard,
            category: RuleCategory.noStopping,
            title: 'Construction permit in effect',
            detail: '${pm.purpose ?? 'DOT street work'} until ${_dayHm(pm.end, now)}. Vehicles may be towed.',
            endsAt: pm.end,
          ));
        } else if (pm.start.difference(now) <= horizon) {
          add(Finding(
            severity: FindingSeverity.soft,
            category: RuleCategory.noStopping,
            title: 'Construction starts ${_dayHm(pm.start, now)}',
            detail: '${pm.purpose ?? 'DOT street work'}. Move before ${_hm(pm.start)}.',
            startsAt: pm.start,
            endsAt: pm.end,
          ));
        }
      }
    }

    // ---- event / weather overrides --------------------------------------------------------------
    final hasStadium = i.overlays.any((o) => o.kind == 'STADIUM');
    if (hasStadium && i.mission != Mission.quickDropOff) {
      if (ov.stadiumLockoutActiveAt(now)) {
        add(Finding(
          severity: FindingSeverity.hard,
          category: RuleCategory.noStopping,
          title: 'Yankee Stadium event lockout',
          detail: 'Curb is closed around the stadium until ${_dayHm(ov.stadiumLockoutEnd!, now)}.',
          endsAt: ov.stadiumLockoutEnd,
        ));
      } else if (ov.nextStadiumLockoutStart != null && ov.nextStadiumLockoutStart!.isAfter(now) && ov.nextStadiumLockoutStart!.difference(now) <= horizon) {
        add(Finding(
          severity: FindingSeverity.soft,
          category: RuleCategory.noStopping,
          title: 'Stadium lockout starts ${_dayHm(ov.nextStadiumLockoutStart!, now)}',
          detail: 'Move out of the stadium perimeter before the event lockout.',
          startsAt: ov.nextStadiumLockoutStart,
        ));
      }
    }
    if (ov.snowAlert) {
      add(const Finding(
        severity: FindingSeverity.soft,
        title: 'Winter-weather alert',
        detail: 'Snow emergency routes can be declared; ASP suspensions do not protect cars on posted snow routes.',
      ));
    }
    if (ov.floodWarning && seg.floodProne) {
      add(const Finding(
        severity: FindingSeverity.soft,
        title: 'Flood warning: low-lying curb',
        detail: 'NWS flood alert is active. Avoid underpasses and low curbs.',
      ));
    }
    if (seg.aceRoutes.isNotEmpty) {
      add(Finding(
        severity: FindingSeverity.info,
        title: 'ACE bus-camera corridor (${seg.aceRoutes.join(', ')})',
        detail: 'Cameras ticket vehicles stopped in bus lanes or at bus stops, including brief stops.',
      ));
    }
    final today = ov.entryOn(now);
    if (today != null && today.type != HolidayType.none) {
      add(Finding(
        severity: FindingSeverity.info,
        title: '${today.name}: ${today.type == HolidayType.major ? 'ASP and meters suspended' : 'ASP suspended, meters in effect'}',
        detail: 'Other posted rules (No Standing, No Stopping, hydrants) still apply.',
      ));
    }

    // ---- decide -----------------------------------------------------------------------------------
    int rank(Finding f) => (f.severity == FindingSeverity.hard ? 0 : f.severity == FindingSeverity.soft ? 1 : 2) * 10 + (f.category?.priority ?? 9);
    findings.sort((a, b) => rank(a).compareTo(rank(b)));

    final hasHard = findings.any((f) => f.severity == FindingSeverity.hard);
    final hasSoft = findings.any((f) => f.severity == FindingSeverity.soft);
    final verdict = hasHard ? Verdict.forbidden : (hasSoft ? Verdict.restricted : Verdict.allowed);
    final governing = findings.isEmpty || findings.first.severity == FindingSeverity.info ? null : findings.first;

    DateTime? moveBy;
    for (final f in findings.where((f) => f.severity == FindingSeverity.soft && f.startsAt != null && f.category != RuleCategory.metered)) {
      if (moveBy == null || f.startsAt!.isBefore(moveBy)) moveBy = f.startsAt;
    }

    final headline = switch (verdict) {
      Verdict.forbidden => governing!.title,
      Verdict.restricted => governing!.title,
      Verdict.allowed => 'OK to park: no restriction in the next ${horizon.inHours >= 1 ? '${horizon.inHours} h' : '${horizon.inMinutes} min'}',
    };

    return CurbVerdict(
      verdict: verdict,
      headline: headline,
      findings: List.unmodifiable(findings),
      governing: governing,
      moveBy: moveBy,
      graceUntil: graceUntil,
      meterPlan: meterPlan,
      fits: fits,
      usableFeet: seg.usableCurbLengthFt,
      requiredFeet: required,
      sweeperMythLocked: sweeperLock,
    );
  }

  static String _stay(int? min) {
    if (min == null) return 'Time';
    if (min % 60 == 0) return '${min ~/ 60} hr';
    return '$min min';
  }

  static MeterPlan _meterPlan(SignRule r, TimeWindow w, MeterZone? zone, DateTime now) => MeterPlan(
        windowStart: w.start,
        windowEnd: w.end,
        maxStayMin: r.maxStayMin ?? zone?.maxMinutes ?? 120,
        rateCentsPerHour: zone?.rateCentsPerHour,
        canPayAhead: now.isBefore(w.start),
      );

  // ------------------------------------------------------------------------------------------
  // Garages (DCWP licensed): height + SUV surcharge flags
  // ------------------------------------------------------------------------------------------

  static List<GarageFit> rankGarages(VehicleProfile p, List<Garage> garages, double lat, double lng, double Function(double, double, double, double) distanceM) {
    final suvLike = p.vehicleClass == VehicleClass.civilianPov && p.heightFeet >= 6.0 || p.vehicleClass != VehicleClass.civilianPov;
    final fits = [
      for (final g in garages)
        GarageFit(
          garage: g,
          distanceM: distanceM(lat, lng, g.lat, g.lng),
          heightOk: g.maxHeightFt == null ? null : p.heightFeet <= g.maxHeightFt!,
          suvSurchargeLikely: suvLike && (g.suvSurcharge ?? false),
        ),
    ];
    int bucket(GarageFit f) => f.heightOk == false ? 2 : (f.heightOk == null ? 1 : 0);
    fits.sort((a, b) {
      final c = bucket(a).compareTo(bucket(b));
      return c != 0 ? c : a.distanceM.compareTo(b.distanceM);
    });
    return fits;
  }
}
