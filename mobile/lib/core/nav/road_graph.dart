import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import 'nav_geo.dart';
import 'street_names.dart';

/// A street segment (a city centerline piece). A light view onto the graph's arrays, so 100k+ segments cost no objects until
/// somebody looks at one. Direction rules live on the edges, not here.
class RoadSeg {
  RoadSeg._(this._g, this.index);
  final RoadGraph _g;
  final int index;

  int get nameIdx => _g._segName[index];
  Float64List get lat => Float64List.sublistView(_g._vLat, _g._vStart[index], _g._vStart[index + 1]);
  Float64List get lng => Float64List.sublistView(_g._vLng, _g._vStart[index], _g._vStart[index + 1]);
  double get lengthM => _g._segLen[index];
  int get mph => _g._segMph[index];

  /// true when the city has no posted speed for it and the builder used a default.
  bool get speedGuessed => _g._segFlags[index] & 1 == 1;

  /// LION road type: 1 street, 2 highway, 3 bridge, 4 tunnel, 9 ramp (meanings unverified against the data dictionary).
  int get rwType => _g._segRw[index];
  int get lanes => _g._segLanes[index];

  /// LION truck-route class code (0 = none); meaning of the codes is unverified.
  int get truckRoute => _g._segTruck[index];
  int get widthFt => _g._segWidth[index];

  /// 1 Manhattan, 2 Bronx, 3 Brooklyn, 4 Queens, 5 Staten Island.
  int get borough => _g._segBoro[index];

  /// Snow-plow priority class code (0 none, 1 C, 2 S, 3 H, 4 V). The letters' meanings are not confirmed.
  int get snowClass => _g._segSnow[index];
  String get zip => _g._segZip[index] == 0 ? '' : _g._segZip[index].toString();

  /// left low, left high, right low, right high (null when the city has none).
  List<int?> get houseRanges => [for (var k = 0; k < 4; k++) _g._segHn[index * 4 + k] < 0 ? null : _g._segHn[index * 4 + k]];
  double get mps => mph * 0.44704;
}

class SegList {
  SegList(this._g);
  final RoadGraph _g;
  int get length => _g._segName.length;
  RoadSeg operator [](int i) => RoadSeg._(_g, i);
}

/// A position snapped onto the road network.
class Snap {
  const Snap({required this.seg, required this.offsetM, required this.distM, required this.lat, required this.lng});

  /// Index into [RoadGraph.segs].
  final int seg;

  /// Metres from the segment's first vertex along its polyline.
  final double offsetM;

  /// How far the input point was from the road.
  final double distM;
  final double lat;
  final double lng;
}

/// Directed road graph for New York City, loaded from `assets/nav/nyc_roads.cwg` (built by tools/nav/build_road_graph.py).
///
/// Honest limits: no turn restrictions, no lanes, no signals. One-way direction comes from the city centerline.
class RoadGraph {
  RoadGraph._();

  late List<String> names;
  late Float64List nodeLat;
  late Float64List nodeLng;
  late Int32List eFrom;
  late Int32List eTo;
  late Int32List eSeg;
  late Uint8List eRev; // 1 = travelling against the digitised direction

  late Uint32List _segName;
  late Float32List _segLen;
  late Uint8List _segMph, _segFlags, _segRw, _segLanes, _segTruck, _segWidth, _segBoro, _segSnow;
  late Uint32List _segZip;
  late Int32List _segHn;
  late Uint32List _vStart;
  late Float64List _vLat, _vLng;

  late final SegList segs = SegList(this);
  late final List<List<int>> outEdges;
  late final List<List<int>> segEdges;
  late final Float64List eStartBearing;
  late final Float64List eEndBearing;
  late final List<String> _nameKeys;
  Map<int, List<int>>? _gridMap;
  static const double _cell = 0.002; // ~220 m

  int get nodeCount => nodeLat.length;
  int get edgeCount => eFrom.length;
  int get segCount => _segName.length;

  double? _maxMps;

  /// Fastest speed any segment of this graph is driven at, m/s (posted or guessed). The search heuristic divides by this, so it
  /// is exactly as optimistic as the data allows and never more.
  double get maxMps => _maxMps ??= () {
        var m = 1;
        for (var i = 0; i < _segMph.length; i++) {
          if (_segMph[i] > m) m = _segMph[i];
        }
        return m * 0.44704;
      }();

  static const _noteNoTurnRestrictions = 'Routes are built from the city street centerline. Turn restrictions, lanes and signals are not in the data.';
  String get dataNote => _noteNoTurnRestrictions;

  static Future<RoadGraph> loadAsset({AssetBundle? bundle, String path = 'assets/nav/nyc_roads.cwg'}) async {
    final data = await (bundle ?? rootBundle).load(path);
    return fromBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  }

  /// Reads the CWG1 format (see tools/nav/build_road_graph.py `write_cwg`).
  static RoadGraph fromBytes(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    if (bytes.length < 28 || String.fromCharCodes(bytes.sublist(0, 4)) != 'CWG1') {
      throw const FormatException('Not a CurbWatch road file (CWG1)');
    }
    var o = 4;
    int u32() {
      final v = bd.getUint32(o, Endian.little);
      o += 4;
      return v;
    }

    final nNames = u32(), nNodes = u32(), nSegs = u32(), nEdges = u32(), nVerts = u32();
    final g = RoadGraph._();
    final names = <String>[];
    for (var i = 0; i < nNames; i++) {
      final len = bd.getUint16(o, Endian.little);
      o += 2;
      names.add(String.fromCharCodes(bytes.sublist(o, o + len)));
      o += len;
    }
    g.names = names;
    g.nodeLat = Float64List(nNodes);
    g.nodeLng = Float64List(nNodes);
    for (var i = 0; i < nNodes; i++) {
      g.nodeLng[i] = bd.getInt32(o, Endian.little) / 1e6;
      g.nodeLat[i] = bd.getInt32(o + 4, Endian.little) / 1e6;
      o += 8;
    }
    Uint32List readU32(int n) {
      final out = Uint32List(n);
      for (var i = 0; i < n; i++) {
        out[i] = bd.getUint32(o + i * 4, Endian.little);
      }
      o += n * 4;
      return out;
    }

    Int32List readI32(int n) {
      final out = Int32List(n);
      for (var i = 0; i < n; i++) {
        out[i] = bd.getInt32(o + i * 4, Endian.little);
      }
      o += n * 4;
      return out;
    }

    Uint8List readU8(int n) {
      final out = Uint8List.fromList(bytes.sublist(o, o + n));
      o += n;
      return out;
    }

    g._segName = readU32(nSegs);
    final len = Float32List(nSegs);
    for (var i = 0; i < nSegs; i++) {
      len[i] = bd.getFloat32(o + i * 4, Endian.little);
    }
    o += nSegs * 4;
    g._segLen = len;
    g._segMph = readU8(nSegs);
    g._segFlags = readU8(nSegs);
    g._segRw = readU8(nSegs);
    g._segLanes = readU8(nSegs);
    g._segTruck = readU8(nSegs);
    g._segWidth = readU8(nSegs);
    g._segBoro = readU8(nSegs);
    g._segSnow = readU8(nSegs);
    g._segZip = readU32(nSegs);
    g._segHn = readI32(nSegs * 4);
    g._vStart = readU32(nSegs + 1);
    final lon = readI32(nVerts), lat = readI32(nVerts);
    g._vLng = Float64List(nVerts);
    g._vLat = Float64List(nVerts);
    for (var i = 0; i < nVerts; i++) {
      g._vLng[i] = lon[i] / 1e6;
      g._vLat[i] = lat[i] / 1e6;
    }
    g.eFrom = Int32List.fromList(readU32(nEdges));
    g.eTo = Int32List.fromList(readU32(nEdges));
    g.eSeg = Int32List.fromList(readU32(nEdges));
    g.eRev = readU8(nEdges);
    g._finish();
    return g;
  }

  void _finish() {
    final out = List.generate(nodeCount, (_) => <int>[]);
    final se = List.generate(segCount, (_) => <int>[]);
    for (var e = 0; e < edgeCount; e++) {
      out[eFrom[e]].add(e);
      se[eSeg[e]].add(e);
    }
    outEdges = out;
    segEdges = se;
    eStartBearing = Float64List(edgeCount);
    eEndBearing = Float64List(edgeCount);
    for (var e = 0; e < edgeCount; e++) {
      eStartBearing[e] = _edgeBearing(e, fromStart: true);
      eEndBearing[e] = _edgeBearing(e, fromStart: false);
    }
    _nameKeys = [for (final n in names) StreetNames.key(n)];
  }

  /// Bearing of the first (or last) ~20 m of an edge in travel direction, without allocating.
  double _edgeBearing(int e, {required bool fromStart}) {
    final s = eSeg[e];
    final a = _vStart[s], b = _vStart[s + 1] - 1; // first and last vertex index of the segment
    final rev = eRev[e] == 1;
    // walk from the travel-start (or travel-end) vertex toward the other end
    final startsAtA = fromStart ? !rev : rev;
    final step = startsAtA ? 1 : -1;
    var i = startsAtA ? a : b;
    final lastI = startsAtA ? b : a;
    final pLat = _vLat[i], pLng = _vLng[i];
    var acc = 0.0;
    var j = i;
    while (j != lastI) {
      final n = j + step;
      acc += metersBetween(_vLat[j], _vLng[j], _vLat[n], _vLng[n]);
      j = n;
      if (acc >= 20) break;
    }
    final b0 = bearingBetween(pLat, pLng, _vLat[j], _vLng[j]);
    // for the end of an edge we want the direction of travel INTO the end vertex, so reverse the sampled direction
    if (fromStart) return b0;
    return (b0 + 180) % 360;
  }

  /// Vertices of an edge in travel direction.
  List<LatLngPoint> edgePoints(int e) {
    final s = eSeg[e];
    final out = <LatLngPoint>[for (var i = _vStart[s]; i < _vStart[s + 1]; i++) LatLngPoint(_vLat[i], _vLng[i])];
    return eRev[e] == 1 ? out.reversed.toList() : out;
  }

  double edgeLengthM(int e) => _segLen[eSeg[e]];

  void _ensureGrid() {
    if (_gridMap != null) return;
    final grid = <int, List<int>>{};
    for (var s = 0; s < segCount; s++) {
      for (var i = _vStart[s]; i + 1 < _vStart[s + 1]; i++) {
        final d = metersBetween(_vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
        final steps = (d / 40).ceil().clamp(1, 1000);
        for (var k = 0; k <= steps; k++) {
          final t = k / steps;
          final la = _vLat[i] + (_vLat[i + 1] - _vLat[i]) * t, lo = _vLng[i] + (_vLng[i + 1] - _vLng[i]) * t;
          final list = grid.putIfAbsent(_cellKey(la, lo), () => <int>[]);
          if (list.isEmpty || list.last != s) list.add(s);
        }
      }
    }
    _gridMap = grid;
  }

  /// Builds the position index now (about half a second for the whole city); otherwise the first [snap] does it.
  void warmUp() => _ensureGrid();

  /// Nearest road within [maxM] metres.
  Snap? snap(double lat, double lng, {double maxM = 250}) {
    _ensureGrid();
    final grid = _gridMap!;
    final ci = (lat / _cell).floor(), cj = (lng / _cell).floor();
    final rings = (maxM / 200).ceil() + 1;
    Snap? best;
    var bestRank = double.infinity;
    final seen = <int>{};
    for (var di = -rings; di <= rings; di++) {
      for (var dj = -rings; dj <= rings; dj++) {
        final list = grid[(ci + di) * 100000 + (cj + dj)];
        if (list == null) continue;
        for (final s in list) {
          if (!seen.add(s)) continue;
          final c = _snapToSeg(s, lat, lng);
          // Prefer ordinary streets over ramps and highways when two roads are nearly equally close (a destination
          // or a parked car is almost never "on" a ramp).
          final rw = _segRw[s];
          final rank = c.distM + (rw == 9 ? 30 : rw == 2 ? 15 : 0);
          if (best == null || rank < bestRank) {
            best = c;
            bestRank = rank;
          }
        }
      }
    }
    if (best == null || best.distM > maxM) return null;
    return best;
  }

  /// Snap a point onto one specific segment (used when the caller already knows which street it means).
  Snap snapToSegment(int seg, double lat, double lng) => _snapToSeg(seg, lat, lng);

  Snap _snapToSeg(int s, double lat, double lng) {
    final a = _vStart[s], b = _vStart[s + 1];
    var bestD = double.infinity, bestOff = 0.0, bLat = _vLat[a], bLng = _vLng[a];
    var run = 0.0;
    for (var i = a; i + 1 < b; i++) {
      final len = metersBetween(_vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
      final p = projectOnSegment(lat, lng, _vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
      if (p.distM < bestD) {
        bestD = p.distM;
        bestOff = run + p.t * len;
        bLat = _vLat[i] + (_vLat[i + 1] - _vLat[i]) * p.t;
        bLng = _vLng[i] + (_vLng[i + 1] - _vLng[i]) * p.t;
      }
      run += len;
    }
    return Snap(seg: s, offsetM: bestOff, distM: bestD, lat: bLat, lng: bLng);
  }

  /// Polyline length in metres (the scale [Snap.offsetM] uses).
  double polyLengthM(int seg) {
    var t = 0.0;
    for (var i = _vStart[seg]; i + 1 < _vStart[seg + 1]; i++) {
      t += metersBetween(_vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
    }
    return t;
  }

  /// Point [offsetM] metres along segment [seg] from its first vertex.
  LatLngPoint pointOnSeg(int seg, double offsetM) {
    final a = _vStart[seg], b = _vStart[seg + 1];
    var rem = offsetM;
    for (var i = a; i + 1 < b; i++) {
      final len = metersBetween(_vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
      if (rem <= len || i == b - 2) {
        final t = len == 0 ? 0.0 : (rem / len).clamp(0.0, 1.0);
        return LatLngPoint(_vLat[i] + (_vLat[i + 1] - _vLat[i]) * t, _vLng[i] + (_vLng[i + 1] - _vLng[i]) * t);
      }
      rem -= len;
    }
    return LatLngPoint(_vLat[b - 1], _vLng[b - 1]);
  }

  /// Sub-polyline of [seg] between two offsets (either order), in increasing-offset order.
  List<LatLngPoint> subPolyline(int seg, double fromOff, double toOff) {
    final a = _vStart[seg], b = _vStart[seg + 1];
    final lo = fromOff < toOff ? fromOff : toOff, hi = fromOff < toOff ? toOff : fromOff;
    final out = <LatLngPoint>[pointOnSeg(seg, lo)];
    var run = 0.0;
    for (var i = a; i + 1 < b; i++) {
      run += metersBetween(_vLat[i], _vLng[i], _vLat[i + 1], _vLng[i + 1]);
      if (run > lo && run < hi) out.add(LatLngPoint(_vLat[i + 1], _vLng[i + 1]));
    }
    out.add(pointOnSeg(seg, hi));
    return out;
  }

  static const boroughNames = ['', 'Manhattan', 'The Bronx', 'Brooklyn', 'Queens', 'Staten Island'];
  String boroughOf(int seg) => boroughNames[_segBoro[seg].clamp(0, 5)];

  int nameIdxOf(int seg) => _segName[seg];

  String nameOf(int seg) => names[_segName[seg]];
  String keyOf(int seg) => _nameKeys[_segName[seg]];
  String nameKeyOfIdx(int nameIdx) => _nameKeys[nameIdx];

  static int _cellKey(double lat, double lng) => (lat / _cell).floor() * 100000 + (lng / _cell).floor();
}
