import '../models/curb_models.dart';

/// Dart port of the backend MUTCD sign-text parser (subset used for temporary paper signs).
class ParsedSign {
  const ParsedSign({
    required this.category,
    required this.daysMask,
    required this.startMin,
    required this.endMin,
    required this.maxStayMin,
    required this.dates,
    required this.permitNumber,
  });
  final RuleCategory category;
  final int daysMask;
  final int startMin;
  final int endMin;
  final int? maxStayMin;

  /// Specific calendar dates printed on the sign (month/day), resolved by [SignTextParser.parse].
  final List<DateTime> dates;
  final String? permitNumber;
}

class SignTextParser {
  SignTextParser._();

  static const _dayRe =
      r'(MON(?:DAY)?|TUES?(?:DAY)?|WED(?:NES)?(?:DAY)?|THU(?:RS?)?(?:DAY)?|FRI(?:DAY)?|SAT(?:URDAY)?|SUN(?:DAY)?)';
  static final _dayTok = RegExp('\\b$_dayRe\\b');
  static final _dayRange = RegExp('\\b$_dayRe\\s*(?:THRU|THROUGH|TO|-)\\s*$_dayRe\\b');
  static final _timeRange = RegExp(
      r'(\d{1,2})(?::(\d{2}))?\s*(A\.?M\.?|P\.?M\.?)?\s*(?:-|TO|THRU)\s*(\d{1,2})(?::(\d{2}))?\s*(A\.?M\.?|P\.?M\.?)');
  static final _stay = RegExp(r'\b(\d+(?:/\d+)?)\s*(HRS?|HOURS?|MINS?|MINUTES?)\b');
  static const _months = {
    'JAN': 1, 'FEB': 2, 'MAR': 3, 'APR': 4, 'MAY': 5, 'JUN': 6, 'JUL': 7, 'AUG': 8, 'SEP': 9, 'SEPT': 9, 'OCT': 10, 'NOV': 11, 'DEC': 12,
  };

  static int _idx(String tok) => const {'MON': 0, 'TUE': 1, 'WED': 2, 'THU': 3, 'FRI': 4, 'SAT': 5, 'SUN': 6}[tok.substring(0, 3)]!;

  static Set<int> _daysIn(String s) {
    final out = <int>{};
    for (final m in _dayRange.allMatches(s)) {
      var i = _idx(m.group(1)!);
      final b = _idx(m.group(2)!);
      while (true) {
        out.add(i);
        if (i == b) break;
        i = (i + 1) % 7;
      }
    }
    final scrub = s.replaceAll(_dayRange, ' ');
    for (final m in _dayTok.allMatches(scrub)) {
      out.add(_idx(m.group(1)!));
    }
    return out;
  }

  static int parseDays(String upper) {
    final k = upper.indexOf('EXCEPT');
    final main = k < 0 ? upper : upper.substring(0, k);
    final exc = k < 0 ? '' : upper.substring(k + 6);
    final base = _daysIn(main);
    var mask = base.isEmpty ? 127 : base.fold<int>(0, (a, d) => a | (1 << d));
    for (final d in _daysIn(exc)) {
      mask &= ~(1 << d);
    }
    return mask;
  }

  static int? _mins(int h, int m, String? mer) {
    if (mer == null) return null;
    final pm = mer.toUpperCase().startsWith('P');
    return ((h % 12) + (pm ? 12 : 0)) * 60 + m;
  }

  static (int, int) parseWindow(String upper) {
    final t = upper.replaceAll('NOON', '12PM').replaceAll('MIDNIGHT', '12AM');
    final m = _timeRange.firstMatch(t);
    if (m == null) return (0, 1440);
    final mer2 = m.group(6)!;
    var end = _mins(int.parse(m.group(4)!), int.tryParse(m.group(5) ?? '') ?? 0, mer2)!;
    var start = _mins(int.parse(m.group(1)!), int.tryParse(m.group(2) ?? '') ?? 0, m.group(3));
    if (start == null) {
      start = _mins(int.parse(m.group(1)!), int.tryParse(m.group(2) ?? '') ?? 0, mer2)!;
      if (start >= end) start = _mins(int.parse(m.group(1)!), int.tryParse(m.group(2) ?? '') ?? 0, mer2.toUpperCase().startsWith('P') ? 'AM' : 'PM')!;
    }
    if (end == 0) end = 1440;
    return (start, end);
  }

  /// Dates such as "FEB 5", "FEBRUARY 5", "2/5" or "02/05/26" (year defaults to [reference]'s year).
  static List<DateTime> parseDates(String upper, DateTime reference) {
    final out = <DateTime>[];
    for (final m in RegExp(r'\b(JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEPT?|OCT|NOV|DEC)[A-Z]*\.?\s+(\d{1,2})\b').allMatches(upper)) {
      out.add(_roll(_months[m.group(1)!]!, int.parse(m.group(2)!), reference));
    }
    for (final m in RegExp(r'\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b').allMatches(upper)) {
      final mo = int.parse(m.group(1)!), d = int.parse(m.group(2)!);
      if (mo < 1 || mo > 12 || d < 1 || d > 31) continue;
      if (m.group(3) != null) {
        var y = int.parse(m.group(3)!);
        if (y < 100) y += 2000;
        out.add(DateTime.utc(y, mo, d));
      } else {
        out.add(_roll(mo, d, reference));
      }
    }
    return out;
  }

  static DateTime _roll(int month, int day, DateTime ref) {
    var d = DateTime.utc(ref.year, month, day);
    if (d.isBefore(DateTime.utc(ref.year, ref.month, ref.day).subtract(const Duration(days: 60)))) d = DateTime.utc(ref.year + 1, month, day);
    return d;
  }

  static ParsedSign? parse(String text, DateTime referenceWall) {
    final t = text.toUpperCase().replaceAll(RegExp(r'[–—]'), '-').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (t.isEmpty) return null;
    RuleCategory? cat;
    if (t.contains('NO STOPPING')) {
      cat = RuleCategory.noStopping;
    } else if (t.contains('NO STANDING')) {
      cat = RuleCategory.noStanding;
    } else if (RegExp(r'BROOM|SANITATION|STREET CLEANING').hasMatch(t)) {
      cat = RuleCategory.aspStreetCleaning;
    } else if (t.contains('NO PARKING')) {
      cat = RuleCategory.noParking;
    }
    if (cat == null) return null;
    final (s, e) = parseWindow(t);
    int? stay;
    final sm = _stay.firstMatch(t);
    if (sm != null) {
      final n = sm.group(1)!;
      final v = n.contains('/') ? int.parse(n.split('/')[0]) / int.parse(n.split('/')[1]) : double.parse(n);
      stay = (v * (sm.group(2)!.startsWith('H') ? 60 : 1)).round();
    }
    final permit = RegExp(r'PERMIT\s*(?:NO\.?|NUMBER|#)?\s*[:#]?\s*([A-Z0-9-]{5,})').firstMatch(t)?.group(1);
    return ParsedSign(
      category: cat,
      daysMask: parseDays(t),
      startMin: s,
      endMin: e,
      maxStayMin: stay,
      dates: parseDates(t, referenceWall),
      permitNumber: permit,
    );
  }
}
