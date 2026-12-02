import 'dart:math' as math;
import 'dart:typed_data';

import 'nav_geo.dart';
import 'road_graph.dart';

/// Hook for time- and condition-aware costs (rush hour, school zones, weather, closures). Multiplies the drive time of an
/// edge. Return 1.0 for "no change". Must be >= the router's `minTimeFactor` (1.0 unless the router is built with a lower one): the
/// router clamps to it, and the search heuristic is only valid because of that clamp. Nothing shipped speeds a road up.
typedef EdgeTimeFactor = double Function(RoadSeg seg, int segIndex, DateTime? when);

/// Return true to forbid a segment entirely (closure, truck restriction, user avoid-list).
typedef SegmentBlocked = bool Function(RoadSeg seg, int segIndex);

/// Extra cost in seconds for driving from edge [fromEdge] onto edge [toEdge] (tolls, fees). Must be >= 0 so the search stays
/// correct. [fromEdge] is -1 for the first edge of a route.
typedef EdgeExtraCost = double Function(int fromEdge, int toEdge, DateTime? when);

class RoutePlan {
  RoutePlan({
    required this.edges,
    required this.origin,
    required this.dest,
    required this.geometry,
    required this.distanceM,
    required this.timeS,
    required this.cumulativeM,
    required this.edgeGeomStart,
  });

  /// Directed edges in travel order. The first and last are only partly driven (see [origin], [dest]).
  final List<int> edges;
  final Snap origin;
  final Snap dest;
  final List<LatLngPoint> geometry;
  final double distanceM;
  final double timeS;

  /// Distance from the start of [geometry] to each vertex.
  final List<double> cumulativeM;

  /// For each edge, the index in [geometry] where it begins (its first vertex is the previous edge's last).
  final List<int> edgeGeomStart;
}

/// Turn-cost model, in seconds. Left turns cost more than right turns because they cross traffic. Numbers are a first
/// guess to be tuned from field tests; they only decide between near-equal routes.
class TurnCosts {
  const TurnCosts({this.straight = 0, this.slight = 2, this.right = 5, this.left = 12, this.sharp = 15, this.uTurn = 45, this.junction = 3});
  final double straight, slight, right, left, sharp, uTurn, junction;
}

/// Walking costs in seconds: crossing a street costs a wait for the signal, turns are nearly free, turning around is cheap.
const TurnCosts walkingTurnCosts = TurnCosts(straight: 0, slight: 0, right: 1, left: 1, sharp: 2, uTurn: 8, junction: 6);

/// Average adult walking speed, m/s (about 3 mph).
const double walkingMps = 1.34;

class Router {
  Router(this.graph, {this.timeFactor, this.blocked, this.extraCost, this.turns = const TurnCosts(), this.fixedSpeedMps, this.allowUTurns = false, this.minTimeFactor = 1.0, this.heuristicScale = 1.0})
      : assert(minTimeFactor > 0 && heuristicScale >= 0 && heuristicScale <= 1);

  /// Lowest time multiplier a [timeFactor] may apply; values below it are raised to it. The heuristic uses it, which is what makes
  /// it admissible: no edge can ever cost less than length / (fastest speed in the graph) * minTimeFactor.
  final double minTimeFactor;

  /// 1 = normal A*. 0 = plain Dijkstra (tests compare the two to prove the heuristic never changes the answer). Never above 1.
  final double heuristicScale;

  final RoadGraph graph;
  final EdgeTimeFactor? timeFactor;
  final SegmentBlocked? blocked;
  final EdgeExtraCost? extraCost;
  final TurnCosts turns;

  /// When set, every edge is travelled at this speed (walking) instead of the segment's posted speed.
  final double? fixedSpeedMps;

  /// Walking may turn around anywhere; driving may not except at dead ends.
  final bool allowUTurns;

  // Seconds per metre no edge can beat: the fastest speed in this graph (the fixed speed when walking), at the lowest time
  // factor. Turn and toll costs only add to the edge time, so a straight line at this rate never overestimates.
  double get _minSecPerM => heuristicScale * minTimeFactor / (fixedSpeedMps != null ? math.max(0.5, fixedSpeedMps!) : graph.maxMps);

  double _edgeTime(int e, DateTime? when) {
    final s = graph.eSeg[e];
    final seg = graph.segs[s];
    final f = timeFactor == null ? 1.0 : math.max(minTimeFactor, timeFactor!(seg, s, when));
    return graph.segs[s].lengthM / math.max(0.5, fixedSpeedMps ?? math.max(1.0, seg.mps)) * f;
  }

  double _turnCost(int a, int b) {
    final ang = turnAngle(graph.eEndBearing[a], graph.eStartBearing[b]);
    final abs = ang.abs();
    final sameStreet = graph.eSeg[a] == graph.eSeg[b] || graph.segs[graph.eSeg[a]].nameIdx == graph.segs[graph.eSeg[b]].nameIdx;
    if (abs < 20) return sameStreet ? turns.straight : turns.junction;
    if (abs < 45) return turns.junction + turns.slight;
    if (abs < 135) return turns.junction + (ang > 0 ? turns.right : turns.left);
    if (abs < 165) return turns.junction + turns.sharp;
    return turns.uTurn;
  }

  bool _isUTurn(int a, int b) => graph.eSeg[a] == graph.eSeg[b] && graph.eRev[a] != graph.eRev[b];

  /// Cheapest route from [from] to [to], or null when there is none. [heading] (compass degrees) and [speedMps] only break the
  /// tie between the two directions of a two-way street at the start: driving against the heading costs a 60 s penalty.
  RoutePlan? route(Snap from, Snap to, {double? heading, double speedMps = 0, DateTime? when}) {
    final E = graph.edgeCount;
    final g = Float64List(E)..fillRange(0, E, double.infinity);
    final prev = Int32List(E)..fillRange(0, E, -1);
    final closed = Uint8List(E);
    final heap = _Heap();

    final destSeg = to.seg;
    final destLen = graph.polyLengthM(destSeg);
    double partialToDest(int e) {
      final len = graph.edgeLengthM(e);
      final scale = destLen == 0 ? 1.0 : len / destLen;
      final off = graph.eRev[e] == 0 ? to.offsetM : destLen - to.offsetM;
      return _edgeTime(e, when) * (off * scale / math.max(1.0, len)).clamp(0.0, 1.0);
    }

    double h(int e) => metersBetween(graph.nodeLat[graph.eTo[e]], graph.nodeLng[graph.eTo[e]], to.lat, to.lng) * _minSecPerM;

    double bestTotal = double.infinity;
    int bestLast = -1; // edge we were on when we reached the destination segment
    int bestFirstOnlyEdge = -1;

    bool blockedSeg(int s) => blocked != null && blocked!(graph.segs[s], s);
    final originLen = graph.polyLengthM(from.seg);
    for (final e in graph.segEdges[from.seg]) {
      final len = graph.edgeLengthM(e);
      final scale = originLen == 0 ? 1.0 : len / originLen;
      final remainOff = graph.eRev[e] == 0 ? (originLen - from.offsetM) : from.offsetM;
      final frac = (remainOff * scale / math.max(1.0, len)).clamp(0.0, 1.0);
      var cost = _edgeTime(e, when) * frac;
      if (heading != null && speedMps > 2.0) {
        final dir = graph.eStartBearing[e];
        if (turnAngle(heading, dir).abs() > 100) cost += 60;
      }
      // Destination on the same segment, ahead of us in this direction: drive straight there.
      if (from.seg == to.seg) {
        final ahead = graph.eRev[e] == 0 ? to.offsetM >= from.offsetM : to.offsetM <= from.offsetM;
        if (ahead) {
          final d = (to.offsetM - from.offsetM).abs();
          final t = _edgeTime(e, when) * (d * scale / math.max(1.0, len)).clamp(0.0, 1.0);
          if (heading != null && speedMps > 2.0 && turnAngle(heading, graph.eStartBearing[e]).abs() > 100) {
            // still allowed, just penalised
            if (t + 60 < bestTotal) {
              bestTotal = t + 60;
              bestFirstOnlyEdge = e;
            }
          } else if (t < bestTotal) {
            bestTotal = t;
            bestFirstOnlyEdge = e;
          }
        }
      }
      if (cost < g[e]) {
        g[e] = cost;
        heap.push(cost + h(e), e);
      }
    }

    while (heap.isNotEmpty) {
      final top = heap.pop();
      final e = top.id;
      if (closed[e] == 1) continue;
      if (top.key >= bestTotal) break;
      closed[e] = 1;
      final node = graph.eTo[e];
      final outs = graph.outEdges[node];
      final deadEnd = outs.length == 1 && _isUTurn(e, outs[0]);
      for (final f in outs) {
        final fs = graph.eSeg[f];
        if (blockedSeg(fs) && fs != from.seg) continue;
        if (_isUTurn(e, f) && !deadEnd && !allowUTurns) continue;
        final tc = _turnCost(e, f) + (extraCost == null ? 0.0 : math.max(0.0, extraCost!(e, f, when)));
        if (fs == destSeg) {
          final total = g[e] + tc + partialToDest(f);
          if (total < bestTotal) {
            bestTotal = total;
            bestLast = e;
            bestFirstOnlyEdge = f;
          }
        }
        if (closed[f] == 1) continue;
        final ng = g[e] + tc + _edgeTime(f, when);
        if (ng < g[f]) {
          g[f] = ng;
          prev[f] = e;
          heap.push(ng + h(f), f);
        }
      }
    }
    if (bestFirstOnlyEdge < 0) return null;

    final edges = <int>[];
    if (bestLast >= 0) {
      edges.add(bestFirstOnlyEdge);
      var c = bestLast;
      while (c >= 0) {
        edges.add(c);
        c = prev[c];
      }
      final rev = edges.reversed.toList();
      edges
        ..clear()
        ..addAll(rev);
    } else {
      edges.add(bestFirstOnlyEdge);
    }
    return _assemble(edges, from, to, when);
  }

  RoutePlan _assemble(List<int> edges, Snap from, Snap to, DateTime? when) {
    final geo = <LatLngPoint>[];
    void add(Iterable<LatLngPoint> pts) {
      for (final p in pts) {
        if (geo.isEmpty || geo.last != p) geo.add(p);
      }
    }

    final originLen = graph.polyLengthM(from.seg);
    final destLen = graph.polyLengthM(to.seg);
    final edgeStart = <int>[];
    for (var i = 0; i < edges.length; i++) {
      final e = edges[i];
      final s = graph.eSeg[e];
      final rev = graph.eRev[e] == 1;
      List<LatLngPoint> pts;
      if (i == 0 && i == edges.length - 1 && s == from.seg && s == to.seg) {
        pts = graph.subPolyline(s, from.offsetM, to.offsetM);
        if (rev) pts = pts.reversed.toList();
      } else if (i == 0 && s == from.seg) {
        pts = rev ? graph.subPolyline(s, 0, from.offsetM).reversed.toList() : graph.subPolyline(s, from.offsetM, originLen);
      } else if (i == edges.length - 1 && s == to.seg) {
        pts = rev ? graph.subPolyline(s, to.offsetM, destLen).reversed.toList() : graph.subPolyline(s, 0, to.offsetM);
      } else {
        pts = graph.edgePoints(e);
      }
      edgeStart.add(geo.isEmpty ? 0 : geo.length - 1);
      add(pts);
    }
    final cum = <double>[0];
    for (var i = 1; i < geo.length; i++) {
      cum.add(cum.last + metersBetween(geo[i - 1].lat, geo[i - 1].lng, geo[i].lat, geo[i].lng));
    }
    var t = 0.0;
    for (var i = 0; i < edges.length; i++) {
      t += _edgeTime(edges[i], when);
      if (i > 0) t += _turnCost(edges[i - 1], edges[i]);
    }
    // First and last edges are partial: scale their time by the fraction driven.
    final total = cum.last;
    final fullM = edges.fold<double>(0, (a, e) => a + graph.edgeLengthM(e));
    final timeS = fullM <= 0 ? t : t * (total / fullM).clamp(0.05, 1.0);
    return RoutePlan(edges: edges, origin: from, dest: to, geometry: geo, distanceM: total, timeS: timeS, cumulativeM: cum, edgeGeomStart: edgeStart);
  }
}

class _HeapItem {
  _HeapItem(this.key, this.id);
  final double key;
  final int id;
}

class _Heap {
  final List<_HeapItem> _a = [];
  bool get isNotEmpty => _a.isNotEmpty;

  void push(double key, int id) {
    _a.add(_HeapItem(key, id));
    var i = _a.length - 1;
    while (i > 0) {
      final p = (i - 1) >> 1;
      if (_a[p].key <= _a[i].key) break;
      final t = _a[p];
      _a[p] = _a[i];
      _a[i] = t;
      i = p;
    }
  }

  _HeapItem pop() {
    final top = _a.first;
    final last = _a.removeLast();
    if (_a.isNotEmpty) {
      _a[0] = last;
      var i = 0;
      while (true) {
        final l = 2 * i + 1, r = l + 1;
        var m = i;
        if (l < _a.length && _a[l].key < _a[m].key) m = l;
        if (r < _a.length && _a[r].key < _a[m].key) m = r;
        if (m == i) break;
        final t = _a[m];
        _a[m] = _a[i];
        _a[i] = t;
        i = m;
      }
    }
    return top;
  }
}
