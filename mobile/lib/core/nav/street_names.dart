/// Street-name handling for the NYC centerline, whose names are abbreviated and irregular ("E  149 ST",
/// "BRUCKNER EP WB EN SHERIDAN BL", "MAJOR DEEGAN EXPWY NB ET 7 S").
class StreetNames {
  const StreetNames._();

  static const Map<String, String> _canon = {
    'EAST': 'E', 'WEST': 'W', 'NORTH': 'N', 'SOUTH': 'S',
    'STREET': 'ST', 'AVENUE': 'AVE', 'AV': 'AVE', 'BOULEVARD': 'BLVD', 'BL': 'BLVD', 'ROAD': 'RD', 'PLACE': 'PL',
    'DRIVE': 'DR', 'COURT': 'CT', 'LANE': 'LN', 'TERRACE': 'TER', 'PARKWAY': 'PKWY', 'PY': 'PKWY', 'PKY': 'PKWY',
    'EXPRESSWAY': 'EXPY', 'EXPWY': 'EXPY', 'EP': 'EXPY', 'CONCOURSE': 'CONC', 'SQUARE': 'SQ', 'SAINT': 'ST',
    'BRIDGE': 'BRG', 'HIGHWAY': 'HWY', 'PLAZA': 'PLZ', 'BRONX': 'BX',
  };

  static final RegExp _ordinal = RegExp(r'^(\d+)(ST|ND|RD|TH)$');

  /// A key two spellings of the same street share: "East 149th Street" and "E  149 ST" both give "E 149 ST".
  static String key(String raw) {
    final cleaned = raw.toUpperCase().replaceAll(RegExp(r"[.,']"), '').replaceAll('&', ' & ');
    final out = <String>[];
    for (final t in cleaned.split(RegExp(r'\s+'))) {
      if (t.isEmpty) continue;
      final m = _ordinal.firstMatch(t);
      out.add(m != null ? m.group(1)! : (_canon[t] ?? t));
    }
    return out.join(' ');
  }

  static const Map<String, String> _speak = {
    'E': 'East', 'W': 'West', 'N': 'North', 'S': 'South', 'ST': 'Street', 'AVE': 'Avenue', 'BLVD': 'Boulevard',
    'RD': 'Road', 'PL': 'Place', 'DR': 'Drive', 'CT': 'Court', 'LN': 'Lane', 'TER': 'Terrace', 'PKWY': 'Parkway',
    'EXPY': 'Expressway', 'CONC': 'Concourse', 'SQ': 'Square', 'BRG': 'Bridge', 'HWY': 'Highway', 'PLZ': 'Plaza',
    'BX': 'Bronx', 'RVR': 'River', 'NB': 'northbound', 'SB': 'southbound', 'EB': 'eastbound', 'WB': 'westbound',
  };

  /// Ramps and exits carry machine-style names ("... EN SHERIDAN BL", "... ET 7 S"); they are read as "the ramp".
  static bool isRamp(String raw, {int rwType = 1}) {
    if (rwType == 9) return true;
    final k = ' ${key(raw)} ';
    return k.contains(' EN ') || k.contains(' ET ') || k.contains(' EXIT ');
  }

  static String _ordinalWord(String n) {
    final v = int.tryParse(n);
    if (v == null) return n;
    final mod100 = v % 100;
    if (mod100 >= 11 && mod100 <= 13) return '${v}th';
    switch (v % 10) {
      case 1:
        return '${v}st';
      case 2:
        return '${v}nd';
      case 3:
        return '${v}rd';
      default:
        return '${v}th';
    }
  }

  /// Readable and speakable form: "E  149 ST" -> "East 149th Street"; "ST PAULS PL" -> "Saint Pauls Place".
  static String speak(String raw) {
    final toks = key(raw).split(' ').where((t) => t.isNotEmpty).toList();
    final out = <String>[];
    for (var i = 0; i < toks.length; i++) {
      final t = toks[i];
      if (RegExp(r'^\d+$').hasMatch(t)) {
        out.add(_ordinalWord(t));
      } else if (t == 'ST' && i == 0 && toks.length > 1) {
        out.add('Saint');
      } else if (_speak.containsKey(t)) {
        out.add(_speak[t]!);
      } else {
        out.add(_title(t));
      }
    }
    return out.join(' ');
  }

  static String _title(String t) => t.isEmpty ? t : t[0] + t.substring(1).toLowerCase();
}
