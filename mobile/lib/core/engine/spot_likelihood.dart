import 'rule_evaluator.dart';
import '../models/street_risk.dart';

/// How hard a block is likely to be for finding a legal open spot.
enum LikelihoodLabel {
  easy('Easy'),
  moderate('Moderate'),
  hard('Hard');

  const LikelihoodLabel(this.text);
  final String text;
}

/// Everything the estimator needs, as plain values. Build it with [SpotLikelihoodInput.fromVerdict] or directly in tests.
class SpotLikelihoodInput {
  const SpotLikelihoodInput({
    required this.verdict,
    required this.usableFeet,
    required this.requiredFeet,
    required this.arrival,
    this.zoneType = 'R',
    this.hasMeter = false,
    this.ticketLevel,
    this.peakTicketHours = const [],
    this.roadwayClosures = 0,
    this.sidewalkClosures = 0,
    this.activePermits = 0,
    this.ruleCount = -1,
    this.minutesUntilMoveBy,
  });

  /// Rule-engine verdict for this curb at [arrival].
  final Verdict verdict;
  final double usableFeet;

  /// Vehicle length plus the 3 ft manoeuvring buffer (as computed by the rule engine).
  final double requiredFeet;

  /// NYC wall-clock arrival time (see NycClock).
  final DateTime arrival;

  /// 'R' residential, 'C' commercial, 'M' industrial.
  final String zoneType;
  final bool hasMeter;

  /// 'high' | 'typical' | 'low' from [StreetRisk.level], or null when unknown.
  final String? ticketLevel;
  final List<int> peakTicketHours;
  final int roadwayClosures;
  final int sidewalkClosures;

  /// Construction permits active at [arrival].
  final int activePermits;

  /// Posted sign rules on file (-1 = unknown, 0 = none on file).
  final int ruleCount;

  /// Minutes from [arrival] until the verdict says the car must move (null = no move-by).
  final int? minutesUntilMoveBy;

  factory SpotLikelihoodInput.fromVerdict({
    required CurbVerdict verdict,
    required DateTime arrival,
    String zoneType = 'R',
    StreetRisk? risk,
    int roadwayClosures = 0,
    int sidewalkClosures = 0,
    int activePermits = 0,
    int ruleCount = -1,
  }) =>
      SpotLikelihoodInput(
        verdict: verdict.verdict,
        usableFeet: verdict.usableFeet,
        requiredFeet: verdict.requiredFeet,
        arrival: arrival,
        zoneType: zoneType,
        hasMeter: verdict.meterPlan != null,
        ticketLevel: risk?.level,
        peakTicketHours: risk?.peakHours ?? const [],
        roadwayClosures: roadwayClosures,
        sidewalkClosures: sidewalkClosures,
        activePermits: activePermits,
        ruleCount: ruleCount,
        minutesUntilMoveBy: verdict.moveBy?.difference(arrival).inMinutes,
      );
}

class SpotLikelihood {
  const SpotLikelihood({required this.score, required this.label, required this.reasons});

  /// 0-100. Higher = a legal open spot is more likely.
  final int score;
  final LikelihoodLabel label;

  /// Short human-readable factors, most important first.
  final List<String> reasons;

  /// Shown wherever a likelihood appears. This is never live availability.
  static const disclaimer = 'Estimate from posted rules, curb length and ticket history. Not live availability.';

  static const easyAtLeast = 65;
  static const moderateAtLeast = 40;

  /// Rough number of vehicles that fit along [usableFeet] (each needs [requiredFeet]).
  static int slotsFor(double usableFeet, double requiredFeet) {
    // NaN / infinite lengths (a corrupt pack row) must never reach floor(), which throws on them.
    if (!usableFeet.isFinite || !requiredFeet.isFinite || requiredFeet <= 0 || usableFeet <= 0) return 0;
    return (usableFeet / requiredFeet).floor();
  }

  static LikelihoodLabel labelFor(int score) =>
      score >= easyAtLeast ? LikelihoodLabel.easy : (score >= moderateAtLeast ? LikelihoodLabel.moderate : LikelihoodLabel.hard);

  /// Pure, deterministic heuristic. Weights are judgement calls, not fitted to data: treat the score as a rough
  /// ranking aid. It never reads a clock; [SpotLikelihoodInput.arrival] carries the time.
  static SpotLikelihood estimate(SpotLikelihoodInput i) {
    // Hard gates first: nothing else matters if you cannot legally park there.
    if (i.verdict == Verdict.forbidden) {
      return const SpotLikelihood(score: 0, label: LikelihoodLabel.hard, reasons: ['Not legal to park here at that time']);
    }
    if (!i.usableFeet.isFinite || !i.requiredFeet.isFinite) {
      // Corrupt curb length: say so instead of throwing (round() on NaN throws) or guessing.
      return const SpotLikelihood(score: 5, label: LikelihoodLabel.hard, reasons: ['Curb length unknown: check the signs and the curb yourself']);
    }
    if (i.usableFeet < i.requiredFeet) {
      return SpotLikelihood(
        score: 5,
        label: LikelihoodLabel.hard,
        reasons: ['Curb too short: ${i.usableFeet.round()} ft usable, ${i.requiredFeet.round()} ft needed'],
      );
    }

    var score = i.verdict == Verdict.allowed ? 70 : 50;
    final r = <(int, String)>[];
    void add(int delta, String text) {
      score += delta;
      r.add((delta, text));
    }

    if (i.verdict == Verdict.restricted) add(0, 'Legal now but a restriction starts soon');

    // Capacity: more vehicle-lengths of curb means more chances that one is open.
    final slots = slotsFor(i.usableFeet, i.requiredFeet);
    final spare = i.usableFeet - i.requiredFeet;
    if (slots >= 4) {
      add(15, 'Long curb: room for about $slots vehicles your size');
    } else if (slots >= 2) {
      add(7, 'Room for about $slots vehicles your size');
    } else if (spare < 5) {
      add(-12, 'Tight fit: only ${spare.round()} ft to spare');
    } else {
      add(-5, 'Room for about one vehicle your size');
    }

    // Closures and permits remove curb.
    if (i.roadwayClosures > 0) add(-25, 'Street work may block the curb');
    if (i.sidewalkClosures > 0) add(-5, 'Sidewalk work nearby');
    if (i.activePermits > 0) add(-12, 'Construction permit active on this block');

    // Ticket pressure is a proxy for demand and enforcement.
    switch (i.ticketLevel) {
      case 'high':
        add(-10, 'Heavy ticket activity: busy, well-enforced block');
      case 'low':
        add(5, 'Light ticket activity');
      default:
        break;
    }
    if (i.peakTicketHours.contains(i.arrival.hour)) add(-6, 'Arrival falls in a peak ticketing hour');

    // Time-of-day demand pattern for the zone type.
    final h = i.arrival.hour;
    final weekday = i.arrival.weekday <= DateTime.friday;
    if (i.zoneType == 'R' && (h >= 18 || h < 8)) {
      add(-10, 'Residents are usually home at this hour');
    } else if (i.zoneType == 'R' && weekday && h >= 9 && h < 16) {
      add(6, 'Weekday daytime: many residents are out');
    } else if (i.zoneType != 'R' && weekday && h >= 9 && h < 17) {
      add(-10, 'Business hours in a commercial area');
    } else if (i.zoneType != 'R' && (h >= 19 || h < 7)) {
      add(8, 'Commercial area after hours');
    }

    if (i.hasMeter) add(6, 'Metered: paid parking turns over faster');

    final mb = i.minutesUntilMoveBy;
    if (mb != null && mb < 60) add(-10, 'You would have to move within ${mb < 1 ? 1 : mb} min');

    if (i.ruleCount == 0) add(-3, 'No posted rules on file for this curb; check the signs');

    final clamped = score.clamp(0, 100);
    // Largest effects first; stable for equal magnitude (Dart sort is not stable, so tie-break on the text).
    final ordered = [...r]..sort((a, b) {
        final c = b.$1.abs().compareTo(a.$1.abs());
        return c != 0 ? c : a.$2.compareTo(b.$2);
      });
    final reasons = [for (final e in ordered) e.$2];
    if (reasons.isEmpty) reasons.add('No strong signals either way');
    return SpotLikelihood(score: clamped, label: labelFor(clamped), reasons: reasons);
  }
}
