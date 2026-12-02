import 'nav_geo.dart';
import 'road_graph.dart';
import 'street_names.dart';

enum GeoKind { address, intersection, street }

class GeoResult {
  const GeoResult({required this.label, required this.lat, required this.lng, required this.kind, this.seg, this.borough = 0});
  final String label;
  final double lat;
  final double lng;
  final GeoKind kind;

  /// The street segment this result belongs to, when known. Routing snaps to it instead of "the nearest road", which at an
  /// intersection could be a ramp or a different street.
  final int? seg;

  /// 1 Manhattan, 2 Bronx, 3 Brooklyn, 4 Queens, 5 Staten Island (0 unknown).
  final int borough;
}

/// Offline address search built on the same file the router uses: street names, house-number ranges and geometry from the
/// city centerline, for all five boroughs. No network, nothing leaves the phone.
///
/// Accuracy: an address is placed by interpolation between the block's low and high numbers, pulled toward the block middle
/// because the extract does not say which way the numbers run along the geometry. It lands on the right block face, not the
/// exact lot. Blocks with no range in the data can only be found as a street. The same street name often exists in several
/// boroughs: results say which, and [near] puts the closest first.
class Geocoder {
  Geocoder(this.graph) {
    _index();
  }

  final RoadGraph graph;
  final Map<String, List<int>> _segsByKey = {};
  final Map<String, String> _display = {};
  late final List<String> _keys;
  final Map<int, Set<String>> _namesAtNode = {};

  static const Map<int, List<String>> _boroughWords = {
    1: ['MANHATTAN', 'NEW YORK'],
    2: ['THE BRONX', 'BRONX', 'BX'],
    3: ['BROOKLYN', 'BK'],
    4: ['QUEENS', 'QNS'],
    5: ['STATEN ISLAND', 'SI'],
  };

  void _index() {
    // ramp-style names are decided once per name, not once per segment (100k+ segments, ~1.7k names per borough)
    final rampName = [for (final n in graph.names) StreetNames.isRamp(n)];
    for (var s = 0; s < graph.segCount; s++) {
      final k = graph.keyOf(s);
      if (k.isEmpty) continue;
      if (rampName[graph.nameIdxOf(s)] || graph.segs[s].rwType == 9) continue; // ramps are not destinations
      (_segsByKey[k] ??= <int>[]).add(s);
      _display.putIfAbsent(k, () => StreetNames.speak(graph.nameOf(s)));
    }
    _keys = _segsByKey.keys.toList()..sort();
    for (var e = 0; e < graph.edgeCount; e++) {
      final s = graph.eSeg[e];
      final k = graph.keyOf(s);
      if (!_segsByKey.containsKey(k)) continue;
      (_namesAtNode[graph.eFrom[e]] ??= <String>{}).add(k);
      (_namesAtNode[graph.eTo[e]] ??= <String>{}).add(k);
    }
  }

  /// Splits a trailing borough ("2501 Hone Ave, Bronx" / "... Brooklyn") off a query.
  ({String text, int borough}) _splitBorough(String raw) {
    final up = raw.toUpperCase().replaceAll(',', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    for (final entry in _boroughWords.entries) {
      for (final w in entry.value) {
        if (up.endsWith(' $w') && up.length > w.length + 1) {
          return (text: up.substring(0, up.length - w.length - 1).trim(), borough: entry.key);
        }
      }
    }
    return (text: raw.trim(), borough: 0);
  }

  /// Street names starting with (or containing every word of) [query], for autocomplete.
  List<String> suggestStreets(String query, {int limit = 8}) {
    final q = StreetNames.key(_splitBorough(query).text);
    if (q.isEmpty) return const [];
    final starts = <String>[], contains = <String>[];
    final words = q.split(' ');
    for (final k in _keys) {
      if (k.startsWith(q)) {
        starts.add(k);
      } else if (words.every(k.contains)) {
        contains.add(k);
      }
      if (starts.length >= limit) break;
    }
    return [for (final k in [...starts, ...contains].take(limit)) _display[k]!];
  }

  /// Search by "2501 Hone Ave", "E 149 St & Grand Concourse", or just a street name; add a borough to narrow
  /// ("12 Broadway, Brooklyn"). Best match first; with [near], closest first.
  List<GeoResult> search(String query, {int limit = 8, LatLngPoint? near}) {
    final split = _splitBorough(query);
    final raw = split.text;
    if (raw.isEmpty) return const [];
    var results = <GeoResult>[];

    final inter = RegExp(r'\s(?:&|AND|AT|@)\s', caseSensitive: false).firstMatch(raw);
    if (inter != null) {
      final a = StreetNames.key(raw.substring(0, inter.start)), b = StreetNames.key(raw.substring(inter.end));
      results = _intersections(a, b, split.borough);
    }
    if (results.isEmpty) {
      final m = RegExp(r'^(\d+)(?:-\d+)?\s+(.+)$').firstMatch(raw);
      if (m != null) results = _address(int.parse(m.group(1)!), StreetNames.key(m.group(2)!), split.borough);
    }
    if (results.isEmpty) {
      final key = StreetNames.key(raw);
      final keys = _segsByKey.containsKey(key) ? [key] : _keys.where((k) => k.startsWith(key)).take(limit).toList();
      for (final k in keys) {
        final byBoro = <int, List<int>>{};
        for (final s in _segsByKey[k]!) {
          (byBoro[graph.segs[s].borough] ??= <int>[]).add(s);
        }
        for (final entry in byBoro.entries) {
          if (split.borough != 0 && entry.key != split.borough) continue;
          final s = entry.value[entry.value.length ~/ 2];
          final p = graph.pointOnSeg(s, graph.polyLengthM(s) / 2);
          results.add(GeoResult(
              label: '${_display[k]}, ${RoadGraph.boroughNames[entry.key]}', lat: p.lat, lng: p.lng, kind: GeoKind.street, seg: s, borough: entry.key));
        }
      }
    }
    if (near != null) {
      results.sort((x, y) => metersBetween(near.lat, near.lng, x.lat, x.lng).compareTo(metersBetween(near.lat, near.lng, y.lat, y.lng)));
    }
    return results.take(limit).toList();
  }

  List<GeoResult> _address(int number, String key, int borough) {
    final out = <GeoResult>[];
    final keys = _segsByKey.containsKey(key) ? [key] : _keys.where((k) => k.startsWith(key)).take(3).toList();
    for (final k in keys) {
      for (final s in _segsByKey[k]!) {
        final seg = graph.segs[s];
        if (borough != 0 && seg.borough != borough) continue;
        final r = seg.houseRanges; // lLow lHigh rLow rHigh
        for (var side = 0; side < 2; side++) {
          final lo = r[side * 2], hi = r[side * 2 + 1];
          if (lo == null || hi == null || hi == 0) continue;
          final a = lo < hi ? lo : hi, b = lo < hi ? hi : lo;
          if (number < a || number > b) continue;
          if (a.isEven != number.isEven) continue; // wrong side of the street for this parity
          final frac = b == a ? 0.5 : (number - a) / (b - a);
          final len = graph.polyLengthM(s);
          final off = len * (0.5 + (frac - 0.5) / 3);
          final p = graph.pointOnSeg(s, off);
          out.add(GeoResult(
              label: '$number ${_display[k]}, ${graph.boroughOf(s)}', lat: p.lat, lng: p.lng, kind: GeoKind.address, seg: s, borough: seg.borough));
          break;
        }
      }
    }
    return out;
  }

  List<GeoResult> _intersections(String a, String b, int borough) {
    final ka = _segsByKey.containsKey(a) ? [a] : _keys.where((k) => k.startsWith(a)).take(5).toList();
    final kb = _segsByKey.containsKey(b) ? [b] : _keys.where((k) => k.startsWith(b)).take(5).toList();
    final out = <GeoResult>[];
    final seen = <String>{};
    for (final entry in _namesAtNode.entries) {
      for (final x in ka) {
        if (!entry.value.contains(x)) continue;
        for (final y in kb) {
          if (x == y || !entry.value.contains(y)) continue;
          int? segOnX;
          for (final e in graph.outEdges[entry.key]) {
            if (graph.keyOf(graph.eSeg[e]) == x) segOnX = graph.eSeg[e];
          }
          segOnX ??= _segsByKey[x]!.first;
          final bo = graph.segs[segOnX].borough;
          if (borough != 0 && bo != borough) continue;
          final id = '$x|$y|${entry.key}';
          if (!seen.add(id)) continue;
          out.add(GeoResult(
              label: '${_display[x]} & ${_display[y]}, ${RoadGraph.boroughNames[bo]}',
              lat: graph.nodeLat[entry.key],
              lng: graph.nodeLng[entry.key],
              kind: GeoKind.intersection,
              seg: segOnX,
              borough: bo));
        }
      }
    }
    return out;
  }

  /// The road position a result means: its own segment when known, otherwise the nearest road.
  Snap? snapFor(GeoResult r) => r.seg != null ? graph.snapToSegment(r.seg!, r.lat, r.lng) : graph.snap(r.lat, r.lng);

  /// Nearest named street to a point, for "you are on ..." text.
  String? streetAt(double lat, double lng) {
    final s = graph.snap(lat, lng, maxM: 60);
    if (s == null) return null;
    final raw = graph.nameOf(s.seg);
    return StreetNames.isRamp(raw, rwType: graph.segs[s.seg].rwType) ? null : StreetNames.speak(raw);
  }
}
