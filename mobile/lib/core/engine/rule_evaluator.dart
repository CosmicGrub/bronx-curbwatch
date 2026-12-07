import 'dart:math' as math;

import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../models/vehicle_profile.dart';
import '../l10n/curb_l10n.dart';

/// Deterministic NYC Title 34 curb rule engine.
///
/// Pure Dart: no I/O, no clock reads. Every input (including "now") is passed in, so results are
/// reproducible and unit-testable. All `DateTime`s are NYC wall-clock values (see [NycClock]).
///
/// Precedence (lowest number wins): NO_STOPPING > NO_STANDING > NO_PARKING >
/// COMMERCIAL_LOADING_ONLY > METERED > ASP_STREET_CLEANING > UNRESTRICTED_7_DAY.

enum Verdict { allowed, restricted, forbidden }

/// Why an "allowed" answer should not be trusted blindly. Never changes [Verdict] itself, only how the answer is worded.
enum Uncertainty { sideUnconfirmed, unreadableSigns, noSignData, oldPack }

/// The four answers a person sees. [Verdict] stays three-valued for rules and the map; "Not sure" is an allowed verdict that
/// could not be checked fully, shown with its own icon and word so it is never mistaken for "Yes, but".
enum Answer { yes, limits, unsure, no }

/// A pack older than this is called out under an "allowed" answer.
const packStaleAfter = Duration(days: 45);

enum FindingSeverity { info, soft, hard }

/// Legal references shown beside findings. The "34 RCNY § 4-08" part is never translated; the words in brackets follow the language.
class Citations {
  static String get grace => CurbL10n.t.citeGrace;
  static String get hydrant => CurbL10n.t.citeHydrant;
  static String get truckBan => CurbL10n.t.citeTruckBan;
  static String get commercialCap => CurbL10n.t.citeCommercialCap;
  static String get abandoned7Day => CurbL10n.t.citeAbandoned7Day;
  static String get meterDrift => CurbL10n.t.citeMeterDrift;
  static String get tempSign => CurbL10n.t.citeTempSign;
  static String get sweeperMyth => CurbL10n.t.citeSweeperMyth;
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
    this.limitKnown = true,
    this.isPaid = true,
  });
  final DateTime windowStart;
  final DateTime windowEnd;
  final int maxStayMin;
  final int? rateCentsPerHour;

  /// True when the meter is not yet in effect: you may pay now and the time starts counting at [windowStart].
  final bool canPayAhead;

  /// False when neither the sign nor the zone states a limit and [maxStayMin] is only a placeholder: it must not be shown as
  /// a limit or used to rank.
  final bool limitKnown;

  /// False for a free time-limit sign (no payment due).
  final bool isPaid;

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
    this.packBuiltAt,
    this.unreadableSigns = 0,
    this.sideUnconfirmed = false,
    this.stay,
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

  /// When the street pack in use was built (NYC wall clock); null when unknown.
  final DateTime? packBuiltAt;

  /// Posted signs on this block that the pipeline could not read into a rule.
  final int unreadableSigns;

  /// The parking side was a coin flip between the two curbs and nobody has confirmed it.
  final bool sideUnconfirmed;

  /// How long you mean to stay, in real hours. Null means the mission's usual horizon. Park-until and the week strip use it.
  final Duration? stay;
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
    this.uncertainty,
    this.packAgeDays,
  });

  /// Set only when [verdict] is allowed but the data behind it is thin or old.
  final Uncertainty? uncertainty;

  /// The answer shown to a person: yes, yes with limits, not sure, or no.
  Answer get answer => switch (verdict) {
        Verdict.forbidden => Answer.no,
        Verdict.restricted => Answer.limits,
        Verdict.allowed => uncertainty != null ? Answer.unsure : Answer.yes,
      };

  /// The word the car screens, widget and notifications receive. A curb that looks fine but could not be checked is 'unsure',
  /// never 'allowed' (the Kotlin and Swift sides treat an unknown word as the cautious yellow state).
  /// One line for surfaces with no room for the full explanation: leads with "Not sure" when the check was incomplete.
  String get carLine => verdict == Verdict.allowed && uncertainty != null ? '${CurbL10n.t.verdictAnswerUnsure}: $headline' : headline;

  String get wireName => verdict == Verdict.allowed && uncertainty != null ? 'unsure' : verdict.name;
  final int? packAgeDays;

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
    if (sameDay) return _hm(t);
    return isTomorrow ? CurbL10n.t.whenTomorrowTime(_hm(t)) : CurbL10n.t.whenWeekdayTime(CurbL10n.weekdayShort(t.weekday), _hm(t));
  }

  // ------------------------------------------------------------------------------------------
  // Evaluate
  // ------------------------------------------------------------------------------------------

  static CurbVerdict evaluate(EvalInput i) {
    final now = i.now;
    final p = i.profile;
    final seg = i.segment;
    final ov = i.overrides;
    final realHorizon = i.stay ?? i.mission.horizon;
    // The stay is measured in real hours; the engine compares wall-clock values. Across a clock change a wall-clock "+24 h" is
    // really 23 h (spring forward) or 25 h (fall back), so convert the stay end through the real instant first.
    final horizon = NycClock.toWall(NycClock.toInstant(now).add(realHorizon)).difference(now);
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
        title: CurbL10n.t.ruleDoesntFitTitle,
        detail: CurbL10n.t.ruleDoesntFitDetail(seg.usableCurbLengthFt.toStringAsFixed(0), required.toStringAsFixed(0), p.lengthFeet.toStringAsFixed(0)),
      ));
    }
    if (i.hydrantDistanceFt != null && i.hydrantDistanceFt! <= hydrantClearanceFt && i.mission != Mission.quickDropOff) {
      add(Finding(
        severity: FindingSeverity.hard,
        category: RuleCategory.noStanding,
        title: CurbL10n.t.ruleHydrantTitle,
        detail: CurbL10n.t.ruleHydrantDetail(i.hydrantDistanceFt!.toStringAsFixed(0)),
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
        title: CurbL10n.t.ruleParkwayTitle,
        detail: CurbL10n.t.ruleParkwayDetail(CurbL10n.isolate(seg.street), p.vehicleClass.label),
      ));
    }
    if (p.vehicleClass == VehicleClass.tractorTrailer && seg.isResidential && unattended) {
      add(Finding(
        severity: FindingSeverity.hard,
        category: RuleCategory.noParking,
        title: CurbL10n.t.ruleTractorTitle,
        detail: CurbL10n.t.ruleTractorDetail,
        citation: Citations.truckBan,
      ));
    }
    if (p.vehicleClass.isTruck && seg.isResidential && !ibz && unattended) {
      if (_isOvernight(now)) {
        add(Finding(
          severity: FindingSeverity.hard,
          category: RuleCategory.noParking,
          title: CurbL10n.t.ruleTruckBanNowTitle,
          detail: CurbL10n.t.ruleTruckBanNowDetail(_dayHm(_banEnd(now), now)),
          citation: Citations.truckBan,
          endsAt: _banEnd(now),
        ));
      } else {
        final start = _nextBanStart(now);
        if (start.difference(now) <= horizon) {
          add(Finding(
            severity: FindingSeverity.soft,
            category: RuleCategory.noParking,
            title: CurbL10n.t.ruleTruckBanSoonTitle(_hm(start)),
            detail: CurbL10n.t.ruleTruckBanSoonDetail,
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
          title: CurbL10n.t.ruleCommercialOverTitle,
          detail: CurbL10n.t.ruleCommercialOverDetail(_dayHm(since, now)),
          citation: Citations.commercialCap,
        ));
      } else {
        add(Finding(
          severity: FindingSeverity.soft,
          category: RuleCategory.noParking,
          title: CurbL10n.t.ruleCommercialCapTitle,
          detail: CurbL10n.t.ruleMoveByDetail(_dayHm(capEnd, now)),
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
        add(Finding(
          severity: FindingSeverity.hard,
          title: CurbL10n.t.rule7DayOverTitle,
          detail: CurbL10n.t.rule7DayOverDetail,
          citation: Citations.abandoned7Day,
        ));
      } else if (days >= const Duration(days: 6)) {
        add(Finding(
          severity: FindingSeverity.soft,
          title: CurbL10n.t.rule7DaySoonTitle,
          detail: CurbL10n.t.rule7DaySoonDetail(_dayHm(deadline, now)),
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
            title: CurbL10n.t.ruleGraceTitle(r.category.label),
            detail: CurbL10n.t.ruleGraceDetail(_hm(until), r.rawText),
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
              title: r.isPaid ? CurbL10n.t.rulePayToParkTitle : CurbL10n.t.ruleStayLimitTitle(_stay(r.maxStayMin)),
              detail: r.isPaid
                  ? CurbL10n.t.ruleMeteredDetailPaid(_hm(active.end), plan.maxStayMin.toString(), r.rawText)
                  : CurbL10n.t.ruleMeteredDetailFree(_hm(active.end), plan.maxStayMin.toString(), r.rawText),
              startsAt: active.start,
              endsAt: active.end,
              rule: r,
            ));
            // A free time-limit sign ("2 HR") is checked against how long you will stay (or have stayed).
            if (!r.isPaid && r.maxStayMin != null && r.maxStayMin! > 0) {
              final limit = Duration(minutes: r.maxStayMin!);
              final left = active.end.difference(now);
              if (i.stay != null) {
                final eff = i.stay! < left ? i.stay! : left;
                if (eff > limit) {
                  add(Finding(
                    severity: FindingSeverity.hard,
                    category: r.category,
                    title: CurbL10n.t.ruleOverStayLimitTitle(_stay(r.maxStayMin)),
                    detail: CurbL10n.t.ruleOverStayLimitDetail(_stay(r.maxStayMin), _hm(active.end), r.rawText),
                    endsAt: active.end,
                    rule: r,
                  ));
                }
              } else if (i.parkedSince != null) {
                final since = i.parkedSince!.isAfter(active.start) ? i.parkedSince! : active.start;
                final leaveBy = since.add(limit);
                if (!leaveBy.isAfter(now)) {
                  add(Finding(
                    severity: FindingSeverity.hard,
                    category: r.category,
                    title: CurbL10n.t.ruleOverStayLimitTitle(_stay(r.maxStayMin)),
                    detail: CurbL10n.t.ruleOverStayLimitDetail(_stay(r.maxStayMin), _hm(active.end), r.rawText),
                    endsAt: active.end,
                    rule: r,
                  ));
                } else if (leaveBy.isBefore(active.end)) {
                  // No category: this is the car's own move-by time, which the alarms and the clock above the map use.
                  add(Finding(
                    severity: FindingSeverity.soft,
                    title: CurbL10n.t.ruleStayMoveByTitle(_hm(leaveBy), _stay(r.maxStayMin)),
                    detail: '"${r.rawText}"',
                    startsAt: leaveBy,
                    endsAt: active.end,
                    rule: r,
                  ));
                }
              }
            }
          case RuleCategory.commercialLoadingOnly:
            add(Finding(
              severity: FindingSeverity.hard,
              category: r.category,
              title: p.vehicleClass.mayUseCommercialZones ? CurbL10n.t.ruleLoadingOnlyTitle : CurbL10n.t.ruleCommercialOnlyTitle,
              detail: CurbL10n.t.ruleUntilDetail(_hm(active.end), r.rawText),
              endsAt: active.end,
              rule: r,
            ));
          case RuleCategory.aspStreetCleaning:
            add(Finding(
              severity: FindingSeverity.hard,
              category: r.category,
              title: CurbL10n.t.ruleStreetCleaningTitle,
              detail: CurbL10n.t.ruleStreetCleaningDetail(_hm(active.end), Citations.sweeperMyth, r.rawText),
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
              title: CurbL10n.t.ruleCategoryInEffectTitle(r.category.label),
              detail: CurbL10n.t.ruleUntilDetail(_dayHm(active.end, now), r.rawText),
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
            title: r.isPaid ? CurbL10n.t.ruleMeterStartsTitle(_dayHm(next.start, now)) : CurbL10n.t.ruleStayStartsTitle(_stay(r.maxStayMin), _dayHm(next.start, now)),
            detail: r.isPaid ? CurbL10n.t.ruleMeterPayAheadDetail(_hm(next.start), r.rawText) : '"${r.rawText}"',
            startsAt: next.start,
            endsAt: next.end,
            rule: r,
          ));
        } else {
          add(Finding(
            severity: FindingSeverity.soft,
            category: r.category,
            title: CurbL10n.t.ruleCategoryStartsTitle(r.category.label, _dayHm(next.start, now)),
            detail: '${_noGrace(r.category) ? CurbL10n.t.ruleMoveBeforeNoGrace(_hm(next.start)) : CurbL10n.t.ruleMoveBeforeGrace(_hm(next.start))} '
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
        // A permit alone never proves a curb is closed (most are sidewalk or paperwork permits and carry no side or hours). One that
        // names no work at all says nothing the driver can act on (in the bundled pack none does), so it is shown as information
        // and never turns a verdict amber; one with a stated purpose stays a caution. Hard closures come from the street-closure
        // feed or a posted sign.
        final sev = (pm.purpose ?? '').trim().isEmpty ? FindingSeverity.info : FindingSeverity.soft;
        if (!pm.start.isAfter(now)) {
          add(Finding(
            severity: sev,
            category: RuleCategory.noStopping,
            title: CurbL10n.t.ruleConstructionNowTitle,
            detail: CurbL10n.t.ruleConstructionNowDetail(pm.purpose ?? CurbL10n.t.ruleStreetWorkDefault, _dayHm(pm.end, now)),
            endsAt: pm.end,
          ));
        } else if (pm.start.difference(now) <= horizon) {
          add(Finding(
            severity: sev,
            category: RuleCategory.noStopping,
            title: CurbL10n.t.ruleConstructionSoonTitle(_dayHm(pm.start, now)),
            detail: CurbL10n.t.ruleConstructionSoonDetail(pm.purpose ?? CurbL10n.t.ruleStreetWorkDefault, _hm(pm.start)),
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
          title: CurbL10n.t.ruleStadiumNowTitle,
          detail: CurbL10n.t.ruleStadiumNowDetail(_dayHm(ov.stadiumLockoutEnd!, now)),
          endsAt: ov.stadiumLockoutEnd,
        ));
      } else if (ov.nextStadiumLockoutStart != null && ov.nextStadiumLockoutStart!.isAfter(now) && ov.nextStadiumLockoutStart!.difference(now) <= horizon) {
        add(Finding(
          severity: FindingSeverity.soft,
          category: RuleCategory.noStopping,
          title: CurbL10n.t.ruleStadiumSoonTitle(_dayHm(ov.nextStadiumLockoutStart!, now)),
          detail: CurbL10n.t.ruleStadiumSoonDetail,
          startsAt: ov.nextStadiumLockoutStart,
        ));
      }
    }
    if (ov.snowAlert) {
      add(Finding(
        severity: FindingSeverity.soft,
        title: CurbL10n.t.ruleSnowTitle,
        detail: CurbL10n.t.ruleSnowDetail,
      ));
    }
    if (ov.floodWarning && seg.floodProne) {
      add(Finding(
        severity: FindingSeverity.soft,
        title: CurbL10n.t.ruleFloodTitle,
        detail: CurbL10n.t.ruleFloodDetail,
      ));
    }
    if (seg.aceRoutes.isNotEmpty) {
      add(Finding(
        severity: FindingSeverity.info,
        title: CurbL10n.t.ruleAceTitle(seg.aceRoutes.join(', ')),
        detail: CurbL10n.t.ruleAceDetail,
      ));
    }
    final today = ov.entryOn(now);
    if (today != null && today.type != HolidayType.none) {
      add(Finding(
        severity: FindingSeverity.info,
        title: today.type == HolidayType.major ? CurbL10n.t.ruleHolidayMajorTitle(today.name) : CurbL10n.t.ruleHolidayMinorTitle(today.name),
        detail: CurbL10n.t.ruleHolidayDetail,
      ));
    }

    // A meter zone on this block but no metered sign rule: the hours and limit are not in the data. Say so (information only: it
    // never changes the verdict) instead of leaving the meter silent.
    final meterWithoutHours = i.meter != null && !i.rules.any((r) => r.category == RuleCategory.metered);
    if (meterWithoutHours) {
      add(const Finding(
        severity: FindingSeverity.info,
        title: 'Meter on this block, hours not in the app\'s data',
        detail: 'The city lists a meter here but the app has no meter hours for it. Read the meter sign.',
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
      Verdict.allowed => CurbL10n.t.ruleOkHeadline(realHorizon.inHours >= 1 ? CurbL10n.t.ruleSpanHours(realHorizon.inHours.toString()) : CurbL10n.t.ruleSpanMinutes(realHorizon.inMinutes.toString())),
    };

    Uncertainty? uncertainty;
    int? packAgeDays;
    if (verdict == Verdict.allowed) {
      final built = i.packBuiltAt;
      if (i.sideUnconfirmed) {
        uncertainty = Uncertainty.sideUnconfirmed;
      } else if (i.unreadableSigns > 0) {
        uncertainty = Uncertainty.unreadableSigns;
      } else if (i.rules.isEmpty && (i.meter == null || meterWithoutHours)) {
        uncertainty = Uncertainty.noSignData;
      } else if (built != null && now.difference(built) > packStaleAfter) {
        uncertainty = Uncertainty.oldPack;
        packAgeDays = now.difference(built).inDays;
      }
    }

    return CurbVerdict(
      uncertainty: uncertainty,
      packAgeDays: packAgeDays,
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
    if (min == null) return CurbL10n.t.ruleStayTime;
    if (min % 60 == 0) return CurbL10n.t.ruleStayHours((min ~/ 60).toString());
    return CurbL10n.t.ruleStayMinutes(min.toString());
  }

  static MeterPlan _meterPlan(SignRule r, TimeWindow w, MeterZone? zone, DateTime now) => MeterPlan(
        windowStart: w.start,
        windowEnd: w.end,
        maxStayMin: r.maxStayMin ?? zone?.maxMinutes ?? 120,
        rateCentsPerHour: zone?.rateCentsPerHour,
        canPayAhead: now.isBefore(w.start),
        limitKnown: r.maxStayMin != null || zone?.maxMinutes != null,
        isPaid: r.isPaid || zone != null,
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
