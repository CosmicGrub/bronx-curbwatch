import 'dart:convert';
import 'dart:typed_data';

import 'nav_geo.dart';
import 'road_graph.dart';
import 'street_names.dart';

/// One structure with a vertical clearance, as built by tools/nav/build_clearances.py.
///
/// kind: `under` = the road named [name] passes beneath a bridge (NBI items 54A/54B), `over` = the road named [name] itself has
/// an overhead limit (NBI item 53), `posted` = a posted limit on a truck-network tunnel or bridge (city truck-route data).
class ClearanceRecord {
  const ClearanceRecord({required this.id, required this.src, required this.kind, required this.name, required this.heightFt, required this.lat, required this.lng, this.alt = '', this.note = ''});
  final String id, src, kind, name, alt, note;
  final double heightFt;
  final double lat, lng;

  static ClearanceRecord? fromJson(Map<String, Object?> j) {
    final h = j['h'], la = j['lat'], lo = j['lng'];
    if (h is! num || la is! num || lo is! num || j['id'] is! String) return null;
    return ClearanceRecord(
        id: j['id'] as String,
        src: (j['src'] as String?) ?? '',
        kind: (j['kind'] as String?) ?? 'under',
        name: (j['name'] as String?) ?? '',
        alt: (j['alt'] as String?) ?? '',
        note: (j['note'] as String?) ?? '',
        heightFt: h.toDouble(),
        lat: la.toDouble(),
        lng: lo.toDouble());
  }
}

class ClearanceTable {
  const ClearanceTable(this.records, {this.built = '', this.caveat = ''});
  final List<ClearanceRecord> records;
  final String built, caveat;

  static const ClearanceTable empty = ClearanceTable([]);

  static ClearanceTable fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, Object?>;
    final out = <ClearanceRecord>[];
    for (final r in (j['records'] as List? ?? const [])) {
      if (r is Map<String, Object?>) {
        final c = ClearanceRecord.fromJson(r);
        if (c != null) out.add(c);
      }
    }
    return ClearanceTable(out, built: (j['built'] as String?) ?? '', caveat: (j['caveat'] as String?) ?? '');
  }
}

/// How a structure was tied to a street segment.
enum MatchQuality {
  /// Street name agrees and the structure is on or beside the segment.
  name,

  /// The record is the city's own segment geometry (truck-route restriction), so it lies on the segment.
  geometry,

  /// The record has no usable street name (a route code): matched by position alone to the nearest highway or ramp.
  position,

  /// Could not be tied to a segment; it is NOT enforced.
  none,
}

class ClearanceMatchReport {
  ClearanceMatchReport(this.total, this.counts, this.unmatched, this.segmentsCovered);
  final int total;
  final Map<MatchQuality, int> counts;

  /// Record ids that could not be matched (not enforced).
  final List<String> unmatched;
  final int segmentsCovered;

  int get matched => total - (counts[MatchQuality.none] ?? 0);
  double get matchRate => total == 0 ? 0 : matched / total;

  String summary() => '$matched of $total structures tied to $segmentsCovered street segments '
      '(name ${counts[MatchQuality.name] ?? 0}, geometry ${counts[MatchQuality.geometry] ?? 0}, position only ${counts[MatchQuality.position] ?? 0}); '
      '${counts[MatchQuality.none] ?? 0} unmatched and not enforced';
}

/// Low structures tied to graph segments. Built once per graph (about a second for the whole city) and only when a truck is routed.
///
/// Honest limits: a structure blocks the WHOLE street segment (a block) it sits on, in both directions; matching is by name and
/// position so some structures stay unmatched; missing or stale data means a segment can be passable here and still too low.
class ClearanceIndex {
  ClearanceIndex._(this._minFt, this._byseg, this.report);

  final Float32List _minFt; // NaN = no known limit
  final Map<int, List<ClearanceRecord>> _byseg;
  final ClearanceMatchReport report;

  /// Lowest known clearance (feet) on [seg], or null.
  double? minFtOf(int seg) {
    final v = _minFt[seg];
    return v.isNaN ? null : v;
  }

  /// True when a known clearance on [seg] is below [requiredFt].
  bool blocks(int seg, double requiredFt) {
    final v = _minFt[seg];
    return !v.isNaN && v < requiredFt;
  }

  List<ClearanceRecord> recordsOf(int seg) => _byseg[seg] ?? const [];

  /// Number of segments carrying a known limit.
  int get segmentCount => _byseg.length;

  // ---- matching ----

  static const double _nameRadiusM = 40, _positionRadiusM = 15, _geometryRadiusM = 8, _twinM = 15;
  static const double _cell = 0.0005; // about 55 m

  static ClearanceIndex build(RoadGraph g, ClearanceTable t) {
    final grid = _grid(g);
    final minFt = Float32List(g.segCount)..fillRange(0, g.segCount, double.nan);
    final bySeg = <int, List<ClearanceRecord>>{};
    final counts = <MatchQuality, int>{for (final q in MatchQuality.values) q: 0};
    final unmatched = <String>[];
    for (final r in t.records) {
      final m = _match(g, grid, r);
      counts[m.quality] = counts[m.quality]! + 1;
      if (m.quality == MatchQuality.none) {
        unmatched.add(r.id);
        continue;
      }
      for (final s in m.segs) {
        bySeg.putIfAbsent(s, () => []).add(r);
        final cur = minFt[s];
        if (cur.isNaN || r.heightFt < cur) minFt[s] = r.heightFt;
      }
    }
    return ClearanceIndex._(minFt, bySeg, ClearanceMatchReport(t.records.length, counts, unmatched, bySeg.length));
  }

  static Map<int, List<int>> _grid(RoadGraph g) {
    final grid = <int, List<int>>{};
    for (var s = 0; s < g.segCount; s++) {
      final seg = g.segs[s];
      final la = seg.lat, lo = seg.lng;
      for (var i = 0; i + 1 < la.length; i++) {
        final d = metersBetween(la[i], lo[i], la[i + 1], lo[i + 1]);
        final steps = (d / 25).ceil().clamp(1, 400);
        for (var k = 0; k <= steps; k++) {
          final t = k / steps;
          final list = grid.putIfAbsent(_key(la[i] + (la[i + 1] - la[i]) * t, lo[i] + (lo[i + 1] - lo[i]) * t), () => <int>[]);
          if (list.isEmpty || list.last != s) list.add(s);
        }
      }
    }
    return grid;
  }

  static int _key(double lat, double lng) => (lat / _cell).floor() * 1000003 + (lng / _cell).floor();

  static List<int> _near(Map<int, List<int>> grid, double lat, double lng, double radiusM) {
    final rings = (radiusM / 55).ceil();
    final ci = (lat / _cell).floor(), cj = (lng / _cell).floor();
    final seen = <int>{};
    for (var di = -rings; di <= rings; di++) {
      for (var dj = -rings; dj <= rings; dj++) {
        final l = grid[(ci + di) * 1000003 + (cj + dj)];
        if (l != null) seen.addAll(l);
      }
    }
    return seen.toList();
  }

  static _Match _match(RoadGraph g, Map<int, List<int>> grid, ClearanceRecord r) {
    if (r.kind == 'posted') {
      // geometry of the city's own centerline: take segments on the point that are highways, bridges, tunnels or ramps
      final out = <int>[];
      for (final s in _near(grid, r.lat, r.lng, 10)) {
        final rw = g.segs[s].rwType;
        if (rw != 2 && rw != 3 && rw != 4 && rw != 9) continue;
        final d = g.snapToSegment(s, r.lat, r.lng).distM;
        if (d > _geometryRadiusM) continue;
        out.add(s);
      }
      return out.isEmpty ? const _Match(MatchQuality.none, []) : _Match(MatchQuality.geometry, out);
    }
    final want = _Sig.of(r.name);
    final scored = <(int, double)>[];
    final usable = want.usable;
    for (final s in _near(grid, r.lat, r.lng, usable ? _nameRadiusM : _positionRadiusM)) {
      final d = g.snapToSegment(s, r.lat, r.lng).distM;
      if (d > (usable ? _nameRadiusM : _positionRadiusM)) continue;
      if (usable) {
        if (_Sig.of(g.nameOf(s)).agrees(want)) scored.add((s, d));
      } else {
        final rw = g.segs[s].rwType;
        if (rw == 2 || rw == 9) scored.add((s, d));
      }
    }
    if (scored.isEmpty) return const _Match(MatchQuality.none, []);
    // no usable name: only trust the position when exactly one highway or ramp is that close (otherwise the bridge could be the road on top)
    if (!usable && scored.length != 1) return const _Match(MatchQuality.none, []);
    scored.sort((a, b) => a.$2.compareTo(b.$2));
    final keep = [for (var i = 0; i < scored.length; i++) if (i == 0 || scored[i].$2 <= _twinM) scored[i].$1];
    return _Match(usable ? MatchQuality.name : MatchQuality.position, keep);
  }
}

class _Match {
  const _Match(this.quality, this.segs);
  final MatchQuality quality;
  final List<int> segs;
}

/// Street-name signature for fuzzy agreement between a structure's feature name and a centerline name.
class _Sig {
  _Sig(this.words, this.dirs, this.usable);
  final Set<String> words;
  final Set<String> dirs;
  final bool usable;

  static const _generic = {'ST', 'AVE', 'BLVD', 'BLD', 'BVD', 'RD', 'PL', 'DR', 'EXPY', 'PKWY', 'CT', 'LN', 'TER', 'HWY', 'BRG', 'PLZ', 'SQ', 'CIR', 'WAY', 'TPKE', 'TURNPIKE', 'PROMENADE', 'OF', 'THE', 'AND'};
  static const _dir = {'E', 'W', 'N', 'S'};
  static const _expand = {'PT': 'POINT', 'HTS': 'HEIGHTS', 'MT': 'MOUNT', 'FT': 'FORT', 'CTR': 'CENTER', 'ISL': 'ISLAND'};

  // State route reference codes ("RTE I95", "907M907MX5M14086", "95I 95IX1M21019", "478IX"): they name no street.
  static final RegExp _routeCode = RegExp(r'^(RTE|ROUTE)\b|^\d{2,3}[A-Z]{1,2}(\s?\d{2,3}[A-Z]{1,2}X?\d*[A-Z]?\d*|X\d*[A-Z]?\d*)?$');
  static final RegExp _ordinalTok = RegExp(r'^\d+(ST|ND|RD|TH)$');

  static _Sig of(String raw) {
    final up = raw.toUpperCase().trim();
    final key = StreetNames.key(up);
    final words = <String>{}, dirs = <String>{};
    for (var t in key.split(' ')) {
      if (t.isEmpty) continue;
      t = _expand[t] ?? t;
      if (_dir.contains(t)) {
        dirs.add(t);
      } else if (!_generic.contains(t) && t.length > 1) {
        words.add(t);
      }
    }
    final first = up.split(RegExp(r'\s+')).first;
    final isCode = up.isEmpty || (_routeCode.hasMatch(up) || _routeCode.hasMatch(first)) && !_ordinalTok.hasMatch(first);
    return _Sig(words, dirs, !isCode && words.isNotEmpty);
  }

  /// Every word of [want] is in this name (the structure's field is often cut at 25 characters, so a last word that is a prefix
  /// counts), and a direction (E/W) that both names carry must be the same.
  bool agrees(_Sig want) {
    if (!want.usable) return false;
    if (dirs.isNotEmpty && want.dirs.isNotEmpty && dirs.intersection(want.dirs).isEmpty) return false;
    for (final w in want.words) {
      if (words.contains(w)) continue;
      if (w.length >= 3 && words.any((x) => x.startsWith(w) || w.startsWith(x) && x.length >= 4)) continue;
      return false;
    }
    return true;
  }
}
