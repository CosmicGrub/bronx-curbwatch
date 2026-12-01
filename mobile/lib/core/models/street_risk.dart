/// Aggregate ticket-enforcement statistics for a street (never individual tickets). Built from NYC Open Data
/// "Parking Violations Issued"; it describes where tickets are written, not whether a given ticket was valid.
class StreetRisk {
  const StreetRisk({required this.level, required this.total, required this.perSegment, required this.topCodes, required this.peakHours});
  final String level; // 'high' | 'typical' | 'low', relative to other Bronx streets
  final int total;
  final double perSegment;
  final List<(int code, int n)> topCodes;
  final List<int> peakHours; // up to 3 busiest hours, 0-23

  String get levelLabel => switch (level) {
        'high' => 'Higher ticket activity',
        'low' => 'Lower ticket activity',
        _ => 'Typical ticket activity',
      };

  /// Human label for the most common NYC parking violation codes. Unknown codes read as "Violation N".
  static String codeLabel(int c) => switch (c) {
        5 => 'Bus lane',
        14 => 'No standing',
        16 => 'No standing (zone)',
        17 => 'No standing',
        19 => 'Bus stop',
        20 => 'No parking (day/time)',
        21 => 'Street cleaning',
        31 => 'No standing (commercial meter zone)',
        37 => 'Expired meter',
        38 => 'No meter receipt',
        40 => 'Fire hydrant',
        46 => 'Double parking',
        47 => 'Double parking',
        50 => 'Crosswalk',
        51 => 'Sidewalk',
        69 => 'No meter receipt',
        70 => 'Registration sticker',
        71 => 'Inspection sticker',
        74 => 'Plate missing',
        78 => 'Nighttime standing',
        98 => 'Blocking driveway',
        _ => 'Violation $c',
      };

  /// "8-9 AM" style range for an hour 0-23.
  static String hourLabel(int h) {
    String f(int x) {
      final hh = x % 24;
      final ap = hh < 12 ? 'AM' : 'PM';
      final h12 = hh % 12 == 0 ? 12 : hh % 12;
      return '$h12 $ap';
    }
    return '${f(h)}-${f(h + 1)}';
  }
}
