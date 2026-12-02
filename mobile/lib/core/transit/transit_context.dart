import '../location/geo_utils.dart';
import '../session/experience_mode.dart';
import 'transit_models.dart';

enum TransitNoteKind { station, busStop, busLane, camera }

/// One plain-language line about the transit around a spot. [caution] lines are things that can get a car ticketed.
class TransitNote {
  const TransitNote(this.kind, this.text, {this.caution = false, this.wheelsText});
  final TransitNoteKind kind;
  final String text;

  /// The same note without any walking reference, shown while the app is in the on-wheels experience (Android Auto / CarPlay
  /// connected). Null when [text] has no walking reference.
  final String? wheelsText;

  /// The line to show: [wheelsText] when [walkingAllowed] is false and one exists, otherwise [text].
  String textFor({required bool walkingAllowed}) => walkingAllowed ? text : (wheelsText ?? text);
  final bool caution;
}

/// "What does transit mean for this spot": nearest station and entrance with a walking time, bus stops, bus lanes and camera
/// status. Pure and unit-tested; it only produces notes for the screen and NEVER changes a parking verdict (a bus stop point is
/// not the legal no-standing zone, which is defined by the posted signs; the notes say so).
class TransitContext {
  TransitContext._();

  static const busStopRadiusM = 25.0;
  static const busLaneRadiusM = 20.0;
  static const aceRouteRadiusM = 60.0;
  static const stationRadiusM = 1200.0;

  /// The camera fine ladder published by the MTA (checked 2026-12-01): $50, $100, $150, $200, then $250 each, per 12 months.
  static const fineText = r'$50 the first time, rising to $250';
  static const checked = '2026-12-01';

  static List<TransitNote> compute({
    required double lat,
    required double lng,
    required List<TransitStation> stations,
    required List<TransitEntrance> entrances,
    required List<BusStop> busStops,
    required List<BusLane> busLanes,
    required List<AceRoute> ace,
    DateTime? now,
    required double metersPerMinute,
  }) {
    final notes = <TransitNote>[];

    // Nearest entrance (entry allowed) to a station; fall back to the station point when the pack has no entrance for it.
    TransitStation? bestStation;
    var bestDist = double.infinity;
    String? where;
    final byComplex = {for (final s in stations) s.complexId: s};
    for (final e in entrances) {
      if (!e.entry) continue;
      final d = haversineM(lat, lng, e.lat, e.lng);
      if (d < bestDist && byComplex[e.complexId] != null) {
        bestDist = d;
        bestStation = byComplex[e.complexId];
        where = 'entrance';
      }
    }
    for (final s in stations) {
      final d = haversineM(lat, lng, s.lat, s.lng);
      final hasEntrance =
          entrances.any((e) => e.complexId == s.complexId && e.entry);
      if (!hasEntrance && d < bestDist) {
        bestDist = d;
        bestStation = s;
        where = 'station';
      }
    }
    if (bestStation != null && bestDist <= stationRadiusM) {
      final mins = (bestDist / metersPerMinute).ceil().clamp(1, 99);
      final routes = bestStation.routes.isEmpty
          ? ''
          : ' (${bestStation.routes.join(' ')})';
      final ada =
          bestStation.adaText.isEmpty ? '' : ' ${_cap(bestStation.adaText)}.';
      notes.add(TransitNote(TransitNoteKind.station,
          'Nearest ${bestStation.kind == 'metro-north' ? 'Metro-North' : 'subway'}: ${bestStation.name}$routes, $where ${_dist(bestDist)} away, about $mins min walk in a straight line.$ada',
          wheelsText:
              'Nearest ${bestStation.kind == 'metro-north' ? 'Metro-North' : 'subway'}: ${bestStation.name}$routes, $where ${DriveText.distance(bestDist)} away.$ada'));
    }

    final nearStops = [
      for (final b in busStops)
        if (haversineM(lat, lng, b.lat, b.lng) <= busStopRadiusM) b
    ];
    if (nearStops.isNotEmpty) {
      final routes = {for (final b in nearStops) ...b.routes}.toList()..sort();
      notes.add(TransitNote(TransitNoteKind.busStop,
          'A bus stop is within ${busStopRadiusM.round()} m${routes.isEmpty ? '' : ' (${routes.join(' ')})'}. A bus stop is No Standing: do not wait or park in it. The exact length is on the posted sign, not in this data.',
          caution: true));
    }

    final nearLane = busLanes
        .where((l) =>
            haversineM(lat, lng, l.lat, l.lng) <= busLaneRadiusM ||
            _nearLine(lat, lng, l.coords, busLaneRadiusM))
        .toList();
    if (nearLane.isNotEmpty) {
      final hours = nearLane
          .map((l) => l.hours)
          .firstWhere((h) => h.isNotEmpty, orElse: () => '');
      notes.add(TransitNote(TransitNoteKind.busLane,
          'A bus lane runs along this block${hours.isEmpty ? '' : ' ($hours)'}. Stopping in it can be ticketed; check the posted signs for the hours.',
          caution: true));
    }

    // Camera status for the routes serving stops right here (wider radius: a bus lane camera route may stop a block away).
    final aceByRoute = {for (final a in ace) AceRoute.normalize(a.route): a};
    final wide = [
      for (final b in busStops)
        if (haversineM(lat, lng, b.lat, b.lng) <= aceRouteRadiusM) b
    ];
    final fining = <String>{};
    final warning = <String>{};
    for (final b in wide) {
      for (final r in b.routes) {
        final a = aceByRoute[AceRoute.normalize(r)];
        if (a == null) continue;
        final st = a.statusAt(now ?? DateTime.now());
        if (st == 'fining') {
          fining.add(a.route);
        } else if (st == 'warning') {
          warning.add(a.route);
        }
      }
    }
    if (fining.isNotEmpty) {
      notes.add(TransitNote(TransitNoteKind.camera,
          'Bus cameras are in use on ${(fining.toList()..sort()).join(', ')}. Fines are likely but not confirmed: the data gives a start date, not a fines date, so check the route on the MTA site ($fineText; data checked $checked). Blocking a stop or lane, or double parking, can be photographed by a passing bus.',
          caution: true));
    }
    if (warning.isNotEmpty) {
      notes.add(TransitNote(TransitNoteKind.camera,
          'Bus cameras on ${(warning.toList()..sort()).join(', ')} are in the warning period (no fines yet, MTA list checked $checked).'));
    }
    return notes;
  }

  static String _cap(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';
  static String _dist(double m) => m < 1000
      ? '${(m / 10).round() * 10} m'
      : '${(m / 1000).toStringAsFixed(1)} km';

  static bool _nearLine(
      double lat, double lng, List<List<double>> pts, double radiusM) {
    for (final p in pts) {
      if (haversineM(lat, lng, p[0], p[1]) <= radiusM) return true;
    }
    return false;
  }
}
