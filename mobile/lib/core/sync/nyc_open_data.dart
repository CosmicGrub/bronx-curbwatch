import 'dart:async' show TimeoutException;
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math' as math;

import '../privacy/network_ledger.dart';
import 'package:http/http.dart' as http;

import '../models/sr311.dart';

/// Direct, key-less client for public NYC Open Data (Socrata) datasets, so these features work with no CurbWatch server.
class NycOpenData {
  NycOpenData({http.Client? client}) : _http = client ?? LedgerClient();
  final http.Client _http;
  static const _host = 'data.cityofnewyork.us';

  /// Rows requested for a plate lookup. `issue_date` is a text column (MM/DD/YYYY) in this dataset, so the server cannot sort by
  /// date; rows are sorted here after parsing. When exactly this many come back the list may be cut off.
  static const plateLimit = 200;

  /// What to tell the user for a failed lookup, by cause. (`CrashLog.isOfflineError` counts every `ClientException` as offline,
  /// but this class also throws one for an HTTP error status, which is a server problem, not a connection problem.)
  static String failureMessage(Object e) {
    if (e is ArgumentError) return 'That plate, state or request number does not look valid. Check it and try again.';
    if (e is TimeoutException) return 'NYC Open Data took too long to answer. Try again in a moment.';
    if (e is SocketException) return 'No connection. Check your internet and try again.';
    if (e is http.ClientException) {
      final m = e.message;
      if (RegExp(r'\b429\b').hasMatch(m)) return 'NYC Open Data is busy. Try again in a few minutes.';
      if (RegExp(r'\b[45]\d\d\b').hasMatch(m) || m.startsWith('unexpected response')) return 'NYC Open Data did not answer properly. Try again later.';
      return 'No connection. Check your internet and try again.';
    }
    return 'Lookup failed. Try again later.';
  }

  /// Socrata answers errors with a JSON object (and proxies with HTML); anything that is not a JSON array is a failed request,
  /// reported as one calm exception type instead of a cast error.
  static List _rows(String body, Uri uri) {
    final Object? j;
    try {
      j = jsonDecode(body);
    } on FormatException {
      throw http.ClientException('unexpected response (not JSON)', uri);
    }
    if (j is! List) throw http.ClientException('unexpected response (not a list)', uri);
    return j;
  }

  /// Open Data timestamps carry no zone (`2026-11-26T00:00:00.000`): they are NYC wall-clock values. Keep the digits as they
  /// are in a UTC-flagged container (the rule engine's convention) so comparisons do not shift with the phone's time zone.
  /// Also reads the app's own cache, which writes that same container with a trailing `Z`.
  static DateTime? parseWall(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final d = DateTime.tryParse(raw.trim());
    if (d == null) return null;
    return DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
  }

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
    return parseClosures(_rows(r.body, uri));
  }

  static List<NycClosure> parseClosures(List rows) {
    final out = <NycClosure>[];
    for (final raw in rows) {
      if (raw is! Map) continue;
      final mid = _midpoint(raw['the_geom']);
      final start = parseWall(raw['work_start_date'] is String ? raw['work_start_date'] as String : null);
      final end = parseWall(raw['work_end_date'] is String ? raw['work_end_date'] as String : null);
      final street = raw['onstreetname'];
      if (mid == null || start == null || end == null || street is! String || end.isBefore(start)) continue;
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
    if (n == 0) return null;
    final lat = sy / n, lng = sx / n;
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) return null; // malformed geometry
    return (lat, lng);
  }

  /// Open Parking and Camera Violations (`nc67-uf89`) for one plate. The plate is sent to NYC's public API over HTTPS.
  Future<List<OpenSummons>> lookupPlate(String plate, String state) async {
    final p = sanitizePlate(plate);
    final st = state.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
    if (p.isEmpty || st.length != 2) throw ArgumentError('Enter a valid plate and 2-letter state');
    final uri = Uri.https(_host, '/resource/nc67-uf89.json', {
      r'$where': "plate='$p' AND state='$st'",
      r'$order': 'summons_number DESC',
      r'$limit': '$plateLimit',
    });
    final r = await _http.get(uri).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw http.ClientException('plate lookup ${r.statusCode}', uri);
    final out = parseSummonses(_rows(r.body, uri));
    out.sort((a, b) => (b.issued ?? DateTime.utc(1970)).compareTo(a.issued ?? DateTime.utc(1970)));
    return out;
  }

  /// One 311 service request from `erm2-nwe9` (311 Service Requests from 2020 to Present) by its request number (`unique_key`).
  /// Returns null when Open Data has no such request yet (new requests can take a day to appear). Only the number is sent.
  Future<ServiceRequestStatus?> lookup311(String number) async {
    final n = Sr311Number.normalize(number);
    if (n == null) throw ArgumentError('Enter the 311 request number (7 to 10 digits)');
    final uri = Uri.https(_host, '/resource/erm2-nwe9.json', {
      r'$select': 'unique_key,created_date,closed_date,due_date,agency,agency_name,complaint_type,descriptor,incident_address,status,resolution_description,resolution_action_updated_date',
      r'$where': "unique_key='$n'",
      r'$limit': '1',
    });
    final r = await _http.get(uri).timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw http.ClientException('311 lookup ${r.statusCode}', uri);
    final l = parse311(_rows(r.body, uri));
    return l.isEmpty ? null : l.first;
  }

  static List<ServiceRequestStatus> parse311(List rows) {
    final out = <ServiceRequestStatus>[];
    String s(Object? v) => v == null ? '' : '$v';
    for (final raw in rows) {
      if (raw is! Map || raw['unique_key'] == null) continue;
      out.add(ServiceRequestStatus(
        number: s(raw['unique_key']),
        status: s(raw['status']).trim(),
        agency: s(raw['agency']).trim(),
        agencyName: s(raw['agency_name']).trim(),
        complaintType: s(raw['complaint_type']).trim(),
        descriptor: s(raw['descriptor']).trim(),
        address: s(raw['incident_address']).replaceAll(RegExp(r'\s+'), ' ').trim(),
        resolutionDescription: s(raw['resolution_description']), // verbatim: never trimmed, summarised or reworded
        createdDate: DateTime.tryParse(s(raw['created_date'])),
        closedDate: DateTime.tryParse(s(raw['closed_date'])),
        dueDate: DateTime.tryParse(s(raw['due_date'])),
        resolutionUpdated: DateTime.tryParse(s(raw['resolution_action_updated_date'])),
      ));
    }
    return out;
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
      double d(Object? v) {
        final x = double.tryParse('${v ?? ''}') ?? 0;
        return x.isFinite ? x : 0; // "NaN" / "Infinity" parse as doubles: never let them reach a total
      }
      final day = _mdy('${raw['issue_date'] ?? ''}');
      final at = day == null ? null : parseViolationTime('${raw['violation_time'] ?? ''}');
      out.add(OpenSummons(
        summonsNumber: '${raw['summons_number']}',
        violation: '${raw['violation'] ?? ''}',
        issued: day == null || at == null ? day : day.add(Duration(minutes: at)),
        issuedTimeKnown: at != null,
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

  /// `MM/DD/YYYY`, only when it is a real calendar date (13/45/2026 would otherwise roll over into a different day).
  static DateTime? _mdy(String s) {
    final m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})$').firstMatch(s.trim());
    if (m == null) return null;
    final y = int.parse(m.group(3)!), mo = int.parse(m.group(1)!), d = int.parse(m.group(2)!);
    if (y < 1990 || y > 2100) return null;
    final dt = DateTime.utc(y, mo, d);
    return dt.month == mo && dt.day == d ? dt : null;
  }

  /// `violation_time` as published by DOF: `1145P`, `0945A`, `12:05P`, `1200A`. Returns minutes after midnight, or null when it
  /// is not a valid 12-hour time (hour 1-12, minutes 0-59; `0xxxA` is accepted as the data uses `0030A`).
  static int? parseViolationTime(String raw) {
    final m = RegExp(r'^(\d{1,2}):?(\d{2})\s*([AP])M?$').firstMatch(raw.trim().toUpperCase());
    if (m == null) return null;
    final h = int.parse(m.group(1)!), mi = int.parse(m.group(2)!);
    if (h > 12 || mi > 59) return null;
    final pm = m.group(3) == 'P';
    return (h % 12 + (pm ? 12 : 0)) * 60 + mi;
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
        start: NycOpenData.parseWall(j['start'] as String) ?? (throw const FormatException('closure start')),
        end: NycOpenData.parseWall(j['end'] as String) ?? (throw const FormatException('closure end')),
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
    this.issuedTimeKnown = false,
  });
  final String summonsNumber, violation, status, county, agency;

  /// NYC wall-clock issue moment (UTC-flagged container). The clock part is real only when [issuedTimeKnown].
  final DateTime? issued;
  final bool issuedTimeKnown;
  final double fine, penalty, interest, reduction, paid, amountDue;
  bool get isOpen => amountDue > 0;

  /// The fine itself in cents, without penalty and interest. `amount_due` already contains penalty and interest, and the
  /// judgment shield adds its own late penalty, so importing `amount_due` as the fine would count the penalty twice.
  int get baseFineCents {
    final base = amountDue - penalty - interest;
    return ((base > 0 ? base : amountDue) * 100).round();
  }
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
