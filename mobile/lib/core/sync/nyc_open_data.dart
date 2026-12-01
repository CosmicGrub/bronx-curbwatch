import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

/// Direct, key-less client for public NYC Open Data (Socrata) datasets, so these features work with no CurbWatch server.
class NycOpenData {
  NycOpenData({http.Client? client}) : _http = client ?? http.Client();
  final http.Client _http;
  static const _host = 'data.cityofnewyork.us';

  /// Street Closures due to Construction Activities by Block (`i6b5-j7bu`); Bronx borough code is `X`.
  Future<List<NycClosure>> fetchBronxClosures(DateTime wallNow) async {
    final day = wallNow.toIso8601String().substring(0, 10);
    final uri = Uri.https(_host, '/resource/i6b5-j7bu.json', {
      r'$select': 'the_geom,onstreetname,fromstreetname,tostreetname,work_start_date,work_end_date,purpose',
      r'$where': "borough_code='X' AND work_start_date<='${day}T23:59:59' AND work_end_date>='${day}T00:00:00'",
      r'$limit': '5000',
    });
    final r = await _http.get(uri).timeout(const Duration(seconds: 12));
    if (r.statusCode != 200) throw http.ClientException('closures ${r.statusCode}', uri);
    return parseClosures(jsonDecode(r.body) as List);
  }

  static List<NycClosure> parseClosures(List rows) {
    final out = <NycClosure>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final mid = _midpoint(raw['the_geom']);
      final start = DateTime.tryParse('${raw['work_start_date']}');
      final end = DateTime.tryParse('${raw['work_end_date']}');
      final street = raw['onstreetname'];
      if (mid == null || start == null || end == null || street is! String) continue;
      out.add(NycClosure(
        street: street.replaceAll(RegExp(r'\s+'), ' ').trim(),
        fromStreet: '${raw['fromstreetname'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim(),
        toStreet: '${raw['tostreetname'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim(),
        start: start,
        end: end,
        purpose: '${raw['purpose'] ?? ''}'.trim(),
        lat: mid.$1,
        lng: mid.$2,
      ));
    }
    return out;
  }

  static (double, double)? _midpoint(Object? geom) {
    if (geom is! Map || geom['coordinates'] is! List) return null;
    double sx = 0, sy = 0;
    var n = 0;
    void walk(Object? o) {
      if (o is List && o.length >= 2 && o[0] is num && o[1] is num) {
        sx += (o[0] as num).toDouble();
        sy += (o[1] as num).toDouble();
        n++;
      } else if (o is List) {
        o.forEach(walk);
      }
    }
    walk(geom['coordinates']);
    return n == 0 ? null : (sy / n, sx / n);
  }

  /// Open Parking and Camera Violations (`nc67-uf89`) for one plate. The plate is sent to NYC's public API over HTTPS.
  Future<List<OpenSummons>> lookupPlate(String plate, String state) async {
    final p = sanitizePlate(plate);
    final st = state.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    if (p.isEmpty || st.length != 2) throw ArgumentError('Enter a valid plate and 2-letter state');
    final uri = Uri.https(_host, '/resource/nc67-uf89.json', {
      r'$where': "plate='$p' AND state='$st'",
      r'$order': 'issue_date DESC',
      r'$limit': '200',
    });
    final r = await _http.get(uri).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw http.ClientException('plate lookup ${r.statusCode}', uri);
    return parseSummonses(jsonDecode(r.body) as List);
  }

  /// Letters and digits only, upper-case, max 8: also keeps the value safe to embed in the query.
  static String sanitizePlate(String s) {
    final c = s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    return c.length > 8 ? '' : c;
  }

  static List<OpenSummons> parseSummonses(List rows) {
    final out = <OpenSummons>[];
    for (final raw in rows) {
      if (raw is! Map || raw['summons_number'] == null) continue;
      double d(Object? v) => double.tryParse('${v ?? ''}') ?? 0;
      out.add(OpenSummons(
        summonsNumber: '${raw['summons_number']}',
        violation: '${raw['violation'] ?? ''}',
        issued: _mdy('${raw['issue_date'] ?? ''}'),
        fine: d(raw['fine_amount']),
        penalty: d(raw['penalty_amount']),
        interest: d(raw['interest_amount']),
        reduction: d(raw['reduction_amount']),
        paid: d(raw['payment_amount']),
        amountDue: d(raw['amount_due']),
        status: '${raw['violation_status'] ?? ''}',
        county: '${raw['county'] ?? ''}',
        agency: '${raw['issuing_agency'] ?? ''}',
      ));
    }
    return out;
  }

  static DateTime? _mdy(String s) {
    final m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(s);
    return m == null ? null : DateTime.utc(int.parse(m.group(3)!), int.parse(m.group(1)!), int.parse(m.group(2)!));
  }
}

/// How much a closure matters to someone trying to park.
enum ClosureImpact { roadway, sidewalkOnly, other }

class NycClosure {
  const NycClosure({
    required this.street,
    required this.fromStreet,
    required this.toStreet,
    required this.start,
    required this.end,
    required this.purpose,
    required this.lat,
    required this.lng,
  });
  final String street, fromStreet, toStreet, purpose;
  final DateTime start, end;
  final double lat, lng;

  ClosureImpact get impact {
    final p = purpose.toUpperCase();
    if (p.contains('ROADWAY') || p.contains('CRANE') || p.contains('PARKING') || p.contains('LANE') || p.contains('CURB') || p.contains('EXCAVAT')) {
      return ClosureImpact.roadway;
    }
    if (p.contains('SIDEWALK') || p.contains('SCAFFOLD') || p.contains('SHED')) return ClosureImpact.sidewalkOnly;
    return ClosureImpact.other;
  }

  Map<String, Object?> toJson() => {
        'street': street, 'from': fromStreet, 'to': toStreet, 'start': start.toIso8601String(), 'end': end.toIso8601String(),
        'purpose': purpose, 'lat': lat, 'lng': lng,
      };

  static NycClosure fromJson(Map j) => NycClosure(
        street: j['street'] as String,
        fromStreet: j['from'] as String,
        toStreet: j['to'] as String,
        start: DateTime.parse(j['start'] as String),
        end: DateTime.parse(j['end'] as String),
        purpose: j['purpose'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
      );
}

class OpenSummons {
  const OpenSummons({
    required this.summonsNumber,
    required this.violation,
    required this.issued,
    required this.fine,
    required this.penalty,
    required this.interest,
    required this.reduction,
    required this.paid,
    required this.amountDue,
    required this.status,
    required this.county,
    required this.agency,
  });
  final String summonsNumber, violation, status, county, agency;
  final DateTime? issued;
  final double fine, penalty, interest, reduction, paid, amountDue;
  bool get isOpen => amountDue > 0;
}

/// Matches closures to curb segments by street name and proximity (a closure only applies to the block it sits on).
class ClosureMatcher {
  const ClosureMatcher._();

  static const _abbr = {
    'AVENUE': 'AVE', 'STREET': 'ST', 'ROAD': 'RD', 'BOULEVARD': 'BLVD', 'PLACE': 'PL', 'DRIVE': 'DR', 'PARKWAY': 'PKWY',
    'EXPRESSWAY': 'EXPY', 'TERRACE': 'TER', 'COURT': 'CT', 'LANE': 'LN', 'EAST': 'E', 'WEST': 'W', 'NORTH': 'N', 'SOUTH': 'S',
  };

  /// "EAST  153 STREET", "E 153 ST" and "East 153rd St" all become "E 153 ST".
  static String normalize(String s) {
    final t = s.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9 ]'), ' ').replaceAllMapped(RegExp(r'\b(\d+)(ST|ND|RD|TH)\b'), (m) => m.group(1)!);
    return t.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).map((w) => _abbr[w] ?? w).join(' ');
  }

  static double _m(double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180, dLng = (lng2 - lng1) * math.pi / 180;
    final a = math.pow(math.sin(dLat / 2), 2) + math.cos(lat1 * math.pi / 180) * math.cos(lat2 * math.pi / 180) * math.pow(math.sin(dLng / 2), 2);
    return 2 * r * math.asin(math.sqrt(a));
  }

  static List<NycClosure> affecting({
    required String segmentStreet,
    required double lat,
    required double lng,
    required Iterable<NycClosure> closures,
    required DateTime wallNow,
    double maxM = 140,
  }) {
    final want = normalize(segmentStreet);
    return [
      for (final c in closures)
        if (!wallNow.isBefore(c.start) && !wallNow.isAfter(c.end.add(const Duration(days: 1))) && normalize(c.street) == want && _m(lat, lng, c.lat, c.lng) <= maxM) c
    ];
  }
}
