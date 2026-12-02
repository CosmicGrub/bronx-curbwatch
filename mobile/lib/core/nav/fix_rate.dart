/// How often to ask for GPS while guiding: less when stopped or far from the next turn, more when a turn is close. Saves battery.
class FixRate {
  const FixRate({required this.distanceFilterM});

  /// Minimum movement between fixes, in metres.
  final int distanceFilterM;

  static FixRate forState({required double speedMps, required double? metersToNextManeuver}) {
    if (speedMps < 0.5) return const FixRate(distanceFilterM: 10); // stopped: fixes would only be noise
    final near = metersToNextManeuver != null && metersToNextManeuver < 150;
    if (near) return const FixRate(distanceFilterM: 2);
    if (speedMps > 20) return const FixRate(distanceFilterM: 8); // highway
    return const FixRate(distanceFilterM: 4);
  }
}
