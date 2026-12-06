import 'rule_evaluator.dart';

/// What a planned stay would cost at a metered curb, for ranking and for the price line on a result. Pure and honest about its
/// limits: the rate comes from the bundled pack, so the line says so, and nothing here claims to know a garage or app price.
enum StayCostKind {
  /// No meter applies to this stay.
  none,

  /// The meter window is not usable (end not after start): no cost is estimated.
  unclear,

  /// A meter applies and the rate is known: [StayCost.cents] is the price for the part of the stay inside the meter window.
  priced,

  /// A meter applies but the pack has no rate for it.
  rateUnknown,

  /// The meter's longest stay is shorter than the planned stay: you would have to come back and move the car.
  exceedsMax,
}

class StayCost {
  const StayCost(this.kind, {this.cents, this.maxStayMin, this.partial = false});
  final StayCostKind kind;
  final int? cents;
  final int? maxStayMin;

  /// True when the stay runs into another calendar day, so a later meter period may apply that is not included.
  final bool partial;

  bool get fitsStay => kind != StayCostKind.exceedsMax;

  /// [plan] is the verdict's meter plan for the arrival time, or null when no meter applies. [arrival] is the wall-clock arrival
  /// and [stay] the planned length. Only the minutes of the stay that fall inside the meter window are billed.
  static StayCost of(MeterPlan? plan, DateTime arrival, Duration stay) {
    if (plan == null) return const StayCost(StayCostKind.none);
    if (!plan.windowEnd.isAfter(plan.windowStart)) return const StayCost(StayCostKind.unclear);
    final start = arrival.isAfter(plan.windowStart) ? arrival : plan.windowStart;
    final end0 = arrival.add(stay);
    final end = end0.isBefore(plan.windowEnd) ? end0 : plan.windowEnd;
    // Round UP to whole minutes: a partial minute is still a minute on the meter.
    final billable = end.isAfter(start) ? (end.difference(start).inSeconds / 60).ceil() : 0;
    if (billable <= 0) return const StayCost(StayCostKind.none); // the stay ends before the meter starts, or starts after it stops
    final partial = end0.isAfter(plan.windowEnd) && (end0.year, end0.month, end0.day) != (plan.windowEnd.year, plan.windowEnd.month, plan.windowEnd.day);
    if (plan.limitKnown && billable > plan.maxStayMin) return StayCost(StayCostKind.exceedsMax, maxStayMin: plan.maxStayMin);
    if (!plan.isPaid) return const StayCost(StayCostKind.none); // a free time-limit sign: nothing to pay
    final rate = plan.rateCentsPerHour;
    if (rate == null) return StayCost(StayCostKind.rateUnknown, partial: partial);
    return StayCost(StayCostKind.priced, cents: (rate * billable / 60).ceil(), maxStayMin: plan.limitKnown ? plan.maxStayMin : null, partial: partial);
  }

  /// Short text for a result line, or null when there is nothing to say. Always names the source so a stale rate is not
  /// mistaken for a live price.
  String? get label {
    final tail = partial ? ' (first meter period only)' : '';
    return switch (kind) {
      StayCostKind.none => null,
      StayCostKind.priced => cents == 0
          ? 'Meter: no charge for this stay$tail'
          : 'About \$${(cents! / 100).toStringAsFixed(2)} at the meter (rate from the app\'s data)$tail',
      StayCostKind.rateUnknown => 'Metered, rate not in the app\'s data$tail',
      StayCostKind.exceedsMax => 'Meter limit is $maxStayMin min per the app\'s data: you would have to move the car',
      StayCostKind.unclear => 'Meter hours unclear: cost not estimated',
    };
  }
}
