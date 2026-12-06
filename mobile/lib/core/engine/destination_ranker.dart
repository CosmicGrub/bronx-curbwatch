import '../models/curb_models.dart';
import 'rule_evaluator.dart';
import 'spot_likelihood.dart';
import 'stay_cost.dart';

/// Street-walk estimate from a straight-line distance. Approximate: real routes depend on the street grid.
class WalkEstimate {
  const WalkEstimate(this.meters, this.minutes);
  final int meters;
  final int minutes;

  static const double detourFactor = 1.3;
  static const double metersPerMinute = 80;

  /// [metersPerMinute] defaults to the long-standing 80; Settings passes 60 / 80 / 100 (slow / normal / fast).
  factory WalkEstimate.fromStraightLineM(double straightM, {double metersPerMinute = WalkEstimate.metersPerMinute}) {
    // NaN / infinite distance or a non-positive speed would make round()/ceil() throw: fall back to safe values.
    final d = straightM.isFinite && straightM > 0 ? straightM : 0.0;
    final speed = metersPerMinute.isFinite && metersPerMinute > 0 ? metersPerMinute : WalkEstimate.metersPerMinute;
    final m = d * detourFactor;
    return WalkEstimate(m.round(), m <= 0 ? 0 : (m / speed).ceil());
  }

  String get label => minutes <= 1 ? '~1 min walk' : '~$minutes min walk';
  static const note = 'Walk times are approximate (straight line x 1.3, about 80 m per minute).';

  /// Same note for the walking speed chosen in Settings.
  static String noteFor(double metersPerMinute) => metersPerMinute == WalkEstimate.metersPerMinute
      ? note
      : 'Walk times are approximate (straight line x 1.3, about ${metersPerMinute.round()} m per minute, your walking speed setting).';
}

/// One candidate curb for a destination, already evaluated at the arrival time.
class DestinationCandidate {
  const DestinationCandidate({
    required this.segment,
    required this.verdict,
    required this.likelihood,
    required this.walk,
    required this.straightLineM,
    this.cost,
  });
  final CurbSegment segment;
  final CurbVerdict verdict;
  final SpotLikelihood likelihood;
  final WalkEstimate walk;
  final double straightLineM;

  /// Meter cost of the planned stay at this curb; null when no stay was chosen.
  final StayCost? cost;

  bool get usable => verdict.verdict != Verdict.forbidden;
}

class DestinationRanker {
  DestinationRanker._();

  static int _verdictRank(Verdict v) => switch (v) {
        Verdict.allowed => 0,
        Verdict.restricted => 1,
        Verdict.forbidden => 2,
      };

  /// Order: verdict (legal, then restricted, then no parking), then sure before not-sure, then fits-the-stay, then higher likelihood, then shorter walk.
  /// Final tie-break on segment id so the order is fully deterministic. Does not mutate [items].
  static List<DestinationCandidate> rank(Iterable<DestinationCandidate> items) {
    final l = [...items];
    l.sort((a, b) {
      var c = _verdictRank(a.verdict.verdict).compareTo(_verdictRank(b.verdict.verdict));
      if (c != 0) return c;
      // Within a verdict, a curb the app is sure about comes before one it is not sure about (unreadable signs, no sign data,
      // unconfirmed side, old pack): "no restriction found" is not the same as "checked".
      c = (a.verdict.uncertainty == null ? 0 : 1).compareTo(b.verdict.uncertainty == null ? 0 : 1);
      if (c != 0) return c;
      // A curb whose meter limit is shorter than the planned stay is ranked after one that fits (within the same verdict).
      c = (a.cost?.fitsStay ?? true ? 0 : 1).compareTo(b.cost?.fitsStay ?? true ? 0 : 1);
      if (c != 0) return c;
      c = b.likelihood.score.compareTo(a.likelihood.score);
      if (c != 0) return c;
      c = a.straightLineM.compareTo(b.straightLineM);
      if (c != 0) return c;
      return a.segment.segmentId.compareTo(b.segment.segmentId);
    });
    return l;
  }
}
