import 'dart:convert';

/// Rows of the transit pack (`bronx_transit.db`, built by `backend/etl/build_transit_pack.py`). Plain data, no logic that
/// touches a verdict. Source: MTA open data; the app does not state or imply the data is accurate, complete or timely.
class TransitStation {
  const TransitStation(
      {required this.complexId,
      required this.name,
      required this.lat,
      required this.lng,
      required this.routes,
      required this.kind,
      required this.ada});
  final String complexId;
  final String name;
  final double lat;
  final double lng;
  final List<String> routes;
  final String kind; // subway | sir | metro-north
  final int ada; // 0 none or unknown, 1 fully accessible, 2 partially

  factory TransitStation.fromRow(Map<String, Object?> r) => TransitStation(
        complexId: '${r['complex_id']}',
        name: '${r['name']}',
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        routes: ('${r['routes'] ?? ''}')
            .split(' ')
            .where((e) => e.isNotEmpty)
            .toList(),
        kind: '${r['kind']}',
        ada: (r['ada'] as num?)?.toInt() ?? 0,
      );

  String get adaText =>
      ada == 1 ? 'step-free' : (ada == 2 ? 'partly step-free' : '');
}

class TransitEntrance {
  const TransitEntrance(
      {required this.id,
      required this.complexId,
      required this.lat,
      required this.lng,
      required this.entry,
      required this.exit});
  final String id;
  final String complexId;
  final double lat;
  final double lng;
  final bool entry;
  final bool exit;

  factory TransitEntrance.fromRow(Map<String, Object?> r) => TransitEntrance(
        id: '${r['id']}',
        complexId: '${r['complex_id']}',
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        entry: ((r['entry'] as num?) ?? 1) != 0,
        exit: ((r['exit'] as num?) ?? 1) != 0,
      );
}

class TransitLine {
  const TransitLine(
      {required this.routeId,
      required this.shapeId,
      required this.kind,
      required this.name,
      required this.coords});
  final String routeId;
  final String shapeId;
  final String kind; // subway | bus-local | bus-sbs | bus-express | metro-north
  final String name;
  final List<List<double>> coords; // [[lat, lng], ...]

  factory TransitLine.fromRow(Map<String, Object?> r) => TransitLine(
        routeId: '${r['route_id']}',
        shapeId: '${r['shape_id']}',
        kind: '${r['kind']}',
        name: '${r['name'] ?? r['route_id']}',
        coords: parseCoords('${r['coords']}'),
      );
}

class BusStop {
  const BusStop(
      {required this.stopId,
      required this.name,
      required this.lat,
      required this.lng,
      required this.routes});
  final String stopId;
  final String name;
  final double lat;
  final double lng;
  final List<String> routes;

  factory BusStop.fromRow(Map<String, Object?> r) => BusStop(
        stopId: '${r['stop_id']}',
        name: '${r['name']}',
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        routes: ('${r['routes'] ?? ''}')
            .split(' ')
            .where((e) => e.isNotEmpty)
            .toList(),
      );
}

class BusLane {
  const BusLane(
      {required this.segmentId,
      required this.street,
      required this.lat,
      required this.lng,
      required this.coords,
      required this.hours});
  final String segmentId;
  final String street;
  final double lat;
  final double lng;
  final List<List<double>> coords;
  final String hours;

  factory BusLane.fromRow(Map<String, Object?> r) => BusLane(
        segmentId: '${r['segment_id']}',
        street: '${r['street'] ?? ''}',
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        coords: parseCoords('${r['coords']}'),
        hours: '${r['hours'] ?? ''}',
      );
}

class AceRoute {
  const AceRoute(
      {required this.route, required this.status, required this.startDate});
  final String route; // as published, e.g. Bx12-SBS
  final String status; // fining | warning | unknown
  final String startDate;

  /// Status for `now`, worked out from the published start date so a shipped pack never goes stale: before start + 60 days
  /// it is the warning period, after that fines are likely. Falls back to the stored status when the date cannot be read.
  /// The date is the published implementation date, not a confirmed fines date.
  String statusAt(DateTime now) {
    final d = DateTime.tryParse(startDate);
    if (d == null) return status;
    return now.isBefore(d.add(const Duration(days: 60))) ? 'warning' : 'fining';
  }

  factory AceRoute.fromRow(Map<String, Object?> r) => AceRoute(
      route: '${r['route']}',
      status: '${r['status']}',
      startDate: '${r['start_date'] ?? ''}');

  /// "BX12-SBS", "bx12 sbs", "Bx12" all become BX12 so bus-stop route names match the published list.
  static String normalize(String route) => route
      .toUpperCase()
      .replaceAll(RegExp(r'[\s-]*(SBS|LTD|\+)$'), '')
      .replaceAll(RegExp(r'\s+'), '');
}

List<List<double>> parseCoords(String json) {
  try {
    final raw = jsonDecode(json) as List;
    return [
      for (final p in raw) [(p[0] as num).toDouble(), (p[1] as num).toDouble()]
    ];
  } catch (_) {
    // silent-ok: a malformed shape is simply not drawn; the rest of the pack still loads.
    return const [];
  }
}
