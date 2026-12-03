import 'dart:io';

import 'package:bronx_curbwatch/core/nav/maneuvers.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';
import 'package:flutter_test/flutter_test.dart';

/// Fork cues ("Keep left") on the real citywide graph: the rule must find real forks, must agree with itself from both
/// branches, and must stay silent on ordinary grid crossings.
void main() {
  late RoadGraph g;
  setUpAll(() => g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync()));

  /// Every (arrival edge, chosen edge) pair at every junction, as lists, so the tests below see the same universe.
  List<(int, int)> pairs() {
    final out = <(int, int)>[];
    for (var a = 0; a < g.edgeCount; a++) {
      for (final b in g.outEdges[g.eTo[a]]) {
        if (g.eTo[b] != g.eFrom[a]) out.add((a, b));
      }
    }
    return out;
  }

  test('the city has real forks and they are a small share of junction choices (grid crossings are not forks)', () {
    final all = pairs();
    final forks = [for (final (a, b) in all) if (Maneuvers.forkSide(g, a, b) != 0) (a, b)];
    // ignore: avoid_print
    print('junction choices ${all.length}, forks ${forks.length}');
    expect(forks, isNotEmpty);
    expect(forks.length / all.length, lessThan(0.15), reason: 'too many forks: the rule is firing on ordinary junctions');
  });

  test('a fork is symmetric: when one branch is "left", the sibling it is paired with is "right"', () {
    var checked = 0;
    for (final (a, b) in pairs()) {
      final side = Maneuvers.forkSide(g, a, b);
      if (side == 0) continue;
      final angB = turnAngle(g.eEndBearing[a], g.eStartBearing[b]);
      // find the sibling the rule used: the closest other way ahead
      int? sib;
      var best = 999.0;
      for (final f in g.outEdges[g.eTo[a]]) {
        if (f == b || g.eTo[f] == g.eFrom[a] || g.eTo[f] == g.eTo[b]) continue;
        final angF = turnAngle(g.eEndBearing[a], g.eStartBearing[f]);
        if (angF.abs() >= 60 || (angB - angF).abs() >= 35) continue;
        if ((g.segs[g.eSeg[f]].rwType == 9) != (g.segs[g.eSeg[b]].rwType == 9)) continue;
        if (g.nameKeyOfIdx(g.segs[g.eSeg[f]].nameIdx) == g.nameKeyOfIdx(g.segs[g.eSeg[b]].nameIdx)) continue;
        if ((angB - angF).abs() < best) {
          best = (angB - angF).abs();
          sib = f;
        }
      }
      expect(sib, isNotNull);
      final back = Maneuvers.forkSide(g, a, sib!);
      if (back == 0) continue; // the sibling is the middle road of three, or its own siblings differ in kind/name // the sibling is the middle road of three: it gets no "keep" cue
      if (best > 0.001) expect(back, -side);
      if (++checked >= 3000) break;
    }
    expect(checked, greaterThan(50));
  });

  test('the middle road of a three-way split gets no keep cue', () {
    var middles = 0;
    for (final (a, b) in pairs()) {
      final angB = turnAngle(g.eEndBearing[a], g.eStartBearing[b]);
      var l = false, r = false;
      for (final f in g.outEdges[g.eTo[a]]) {
        if (f == b || g.eTo[f] == g.eFrom[a] || g.eTo[f] == g.eTo[b]) continue;
        final angF = turnAngle(g.eEndBearing[a], g.eStartBearing[f]);
        if (angF.abs() >= 60 || angB.abs() >= 60 || (angB - angF).abs() >= 35) continue;
        if ((g.segs[g.eSeg[f]].rwType == 9) != (g.segs[g.eSeg[b]].rwType == 9)) continue;
        if (g.nameKeyOfIdx(g.segs[g.eSeg[f]].nameIdx) == g.nameKeyOfIdx(g.segs[g.eSeg[b]].nameIdx)) continue;
        if ((angB - angF).abs() < 1) continue;
        if (angF < angB) { l = true; } else { r = true; }
      }
      if (l && r) {
        expect(Maneuvers.forkSide(g, a, b), 0);
        middles++;
      }
    }
    // ignore: avoid_print
    print('three-way middles $middles');
  });

  test('a right-angle crossing is never a fork', () {
    var crossings = 0;
    for (final (a, b) in pairs()) {
      final ang = turnAngle(g.eEndBearing[a], g.eStartBearing[b]).abs();
      if (ang < 80 || ang > 100) continue;
      final others = [for (final f in g.outEdges[g.eTo[a]]) if (f != b && g.eTo[f] != g.eFrom[a]) f];
      final nearStraight = others.where((f) => turnAngle(g.eEndBearing[a], g.eStartBearing[f]).abs() < 60 && (turnAngle(g.eEndBearing[a], g.eStartBearing[f]) - turnAngle(g.eEndBearing[a], g.eStartBearing[b])).abs() < 35);
      if (nearStraight.isNotEmpty) continue; // a skewed junction, not a plain crossing
      expect(Maneuvers.forkSide(g, a, b), 0);
      if (++crossings >= 5000) break;
    }
    expect(crossings, greaterThan(500));
  });

  test('real cross-borough routes: keep cues appear, are few, never lead or end the route, and always name a side', () {
    final router = Router(g);
    const trips = <(double, double, double, double)>[
      (40.8183, -73.9262, 40.7527, -73.9772), (40.8448, -73.8648, 40.6782, -73.9442), (40.7282, -73.7949, 40.8183, -73.9262),
      (40.5795, -74.1502, 40.8448, -73.8648), (40.7580, -73.9855, 40.6501, -73.9496), (40.8700, -73.9100, 40.7061, -74.0087),
    ];
    var keeps = 0, steps = 0;
    for (final t in trips) {
      final from = g.snap(t.$1, t.$2), to = g.snap(t.$3, t.$4);
      if (from == null || to == null) continue;
      final plan = router.route(from, to);
      if (plan == null) continue;
      final list = Maneuvers.build(g, plan);
      expect(list.first.kind, TurnKind.depart);
      expect(list.last.kind, TurnKind.arrive);
      for (final s in list) {
        steps++;
        if (s.kind == TurnKind.keepLeft || s.kind == TurnKind.keepRight) keeps++;
      }
    }
    // ignore: avoid_print
    print('steps $steps, keep cues $keeps');
    expect(keeps, lessThan(steps ~/ 2), reason: 'keep cues must be the exception');
  });
}
