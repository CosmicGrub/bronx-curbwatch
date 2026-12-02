import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/maneuvers.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';
import 'package:bronx_curbwatch/core/nav/street_names.dart';

void main() {
  late RoadGraph g;
  late Geocoder geo;
  late Router router;

  var loadMs = 0, indexMs = 0;
  setUpAll(() {
    final sw = Stopwatch()..start();
    g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
    loadMs = sw.elapsedMilliseconds;
    sw.reset();
    geo = Geocoder(g);
    indexMs = sw.elapsedMilliseconds;
    router = Router(g);
  });

  test('load time is reported and sane (VM debug build, desktop CPU; phones will be slower)', () {
    // ignore: avoid_print
    print("graph decode $loadMs ms, geocoder index $indexMs ms");
    expect(loadMs, lessThan(8000));
    expect(indexMs, lessThan(8000));
  });

  test('graph covers all five boroughs', () {
    expect(g.segCount, greaterThan(100000));
    expect(g.edgeCount, greaterThan(150000));
  });

  test('heuristic is admissible: A* finds the same cost as plain Dijkstra on real trips, with traffic, weather and tolls-style extras', () {
    // The old fixed 70 mph guess was only safe by luck. The heuristic now divides by the graph's own fastest speed, so a
    // straight line can never overestimate. Proof by comparison: heuristicScale 0 is Dijkstra, which has no heuristic to be wrong.
    final fastest = g.maxMps;
    expect(fastest, greaterThan(10));
    // ignore: avoid_print
    print('graph fastest speed ${(fastest / 0.44704).round()} mph');
    double tf(RoadSeg seg, int i, DateTime? when) => (seg.rwType == 2 ? 2.4 : 1.0) * (i % 7 == 0 ? 1.8 : 1.0);
    double extra(int a, int b, DateTime? when) => b % 11 == 0 ? 90.0 : 0.0;
    final when = DateTime(2026, 12, 2, 17, 30);
    final pairs = <(double, double, double, double)>[
      (40.8183, -73.9262, 40.7527, -73.9772), (40.8448, -73.8648, 40.6782, -73.9442), (40.7282, -73.7949, 40.8183, -73.9262),
      (40.5795, -74.1502, 40.8448, -73.8648), (40.7580, -73.9855, 40.6501, -73.9496), (40.8700, -73.9100, 40.7061, -74.0087),
    ];
    for (final cond in [(null, null), (tf, extra)]) {
      final a = Router(g, timeFactor: cond.$1, extraCost: cond.$2);
      final d = Router(g, timeFactor: cond.$1, extraCost: cond.$2, heuristicScale: 0);
      for (final p in pairs) {
        final from = g.snap(p.$1, p.$2), to = g.snap(p.$3, p.$4);
        if (from == null || to == null) continue;
        final pa = a.route(from, to, when: when), pd = d.route(from, to, when: when);
        expect(pa == null, pd == null);
        if (pa != null) expect(pa.timeS, closeTo(pd!.timeS, 0.01), reason: 'A* must never be worse than Dijkstra for $p');
      }
    }
  });

  test('a timeFactor below the router floor is raised to it, so the heuristic cannot be undercut', () {
    final cheat = Router(g, timeFactor: (seg, i, when) => 0.05);
    final plain = Router(g);
    final from = g.snap(40.8183, -73.9262)!, to = g.snap(40.7527, -73.9772)!;
    expect(cheat.route(from, to)!.timeS, closeTo(plain.route(from, to)!.timeS, 0.01));
  });

  test('routes cross borough lines: Bronx to Manhattan, Brooklyn, Queens, Staten Island', () {
    final from = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    // points picked by coordinates so the test does not depend on name matching in other boroughs
    final targets = {
      'Manhattan (Times Sq)': [40.7580, -73.9855, 10000.0, 30000.0],
      'Brooklyn (Barclays)': [40.6826, -73.9754, 15000.0, 45000.0],
      'Queens (Flushing)': [40.7570, -73.8300, 12000.0, 40000.0],
      'Staten Island (St George)': [40.6437, -74.0736, 25000.0, 80000.0],
    };
    targets.forEach((name, t) {
      final to = g.snap(t[0], t[1])!;
      final plan = router.route(from, to);
      expect(plan, isNotNull, reason: 'no route to $name');
      expect(plan!.distanceM, greaterThan(t[2]), reason: name);
      expect(plan.distanceM, lessThan(t[3]), reason: name);
    });
  });

  test('street names: key and speech', () {
    expect(StreetNames.key('East 149th Street'), StreetNames.key('E  149 ST'));
    expect(StreetNames.speak('E  149 ST'), 'East 149th Street');
    expect(StreetNames.speak('ST PAULS PL'), 'Saint Pauls Place');
    expect(StreetNames.speak('E  151 ST'), 'East 151st Street');
    expect(StreetNames.speak('W  172 ST'), 'West 172nd Street');
    expect(StreetNames.speak('E  183 ST'), 'East 183rd Street');
    expect(StreetNames.speak('E  111 ST'), 'East 111th Street');
    expect(StreetNames.isRamp('BRUCKNER EP WB EN SHERIDAN BL'), isTrue);
    expect(StreetNames.isRamp('HONE AVE'), isFalse);
  });

  test('geocoder finds streets, intersections and addresses', () {
    expect(geo.search('Grand Concourse').first.kind, GeoKind.street);
    final x = geo.search('E 149 St & Grand Concourse');
    expect(x, isNotEmpty);
    expect(x.first.kind, GeoKind.intersection);
    expect(metersBetween(x.first.lat, x.first.lng, 40.8183, -73.9262), lessThan(400)); // 149 St and Grand Concourse
    final a = geo.search('2501 Hone Ave');
    expect(a, isNotEmpty);
    expect(a.first.kind, GeoKind.address);
    expect(geo.suggestStreets('grand c'), isNotEmpty);
  });

  test('geocoder is borough-aware', () {
    final all = geo.search('Broadway', limit: 20);
    final boros = all.map((r) => r.borough).toSet();
    expect(boros.length, greaterThan(2)); // Broadway exists in several boroughs
    final bk = geo.search('Broadway, Brooklyn');
    expect(bk.every((r) => r.borough == 3), isTrue);
    expect(bk, isNotEmpty);
    final near = geo.search('Broadway', near: const LatLngPoint(40.8448, -73.8648));
    expect(near.first.borough, 2); // nearest to a Bronx point
    final a = geo.search('350 5th Ave, Manhattan');
    expect(a, isNotEmpty);
    expect(a.first.borough, 1);
    expect(metersBetween(a.first.lat, a.first.lng, 40.7484, -73.9857), lessThan(800)); // Empire State Building
  });

  Snap snapAt(double lat, double lng) {
    final s = g.snap(lat, lng);
    expect(s, isNotNull, reason: 'no road near $lat,$lng');
    return s!;
  }

  test('routes across the Bronx and respects one-way streets', () {
    final a = geo.search('E 149 St & Grand Concourse').first;
    final b = geo.search('E 233 St & White Plains Rd').first;
    final plan = router.route(geo.snapFor(a)!, geo.snapFor(b)!);
    expect(plan, isNotNull);
    expect(plan!.distanceM, greaterThan(8000));
    expect(plan.distanceM, lessThan(25000));
    expect(plan.timeS, greaterThan(600));
    // never drives an edge against its direction: every edge in the plan exists as a directed edge by construction;
    // check consecutive edges join at a node
    for (var i = 1; i < plan.edges.length; i++) {
      expect(g.eTo[plan.edges[i - 1]], g.eFrom[plan.edges[i]]);
    }
    expect(plan.cumulativeM.last, closeTo(plan.distanceM, 0.01));
  });

  test('steps start with depart, end with arrive, and legs add up', () {
    final a = geo.search('E 161 St & River Ave').first;
    final b = geo.search('E 188 St & Grand Concourse').first;
    final plan = router.route(geo.snapFor(a)!, geo.snapFor(b)!)!;
    final steps = Maneuvers.build(g, plan);
    expect(steps.first.kind, TurnKind.depart);
    expect(steps.last.kind, TurnKind.arrive);
    final sum = steps.fold<double>(0, (t, s) => t + s.legM);
    expect(sum, closeTo(plan.distanceM, 1));
    for (var i = 1; i < steps.length; i++) {
      expect(steps[i].alongM, greaterThanOrEqualTo(steps[i - 1].alongM));
    }
    for (final s in steps) {
      expect(NavText.instruction(s), isNotEmpty);
    }
  });

  test('destination on the same street ahead is a direct short route', () {
    final s = geo.search('Grand Concourse').first;
    final from = snapAt(s.lat, s.lng);
    final p = g.pointOnSeg(from.seg, g.polyLengthM(from.seg) * 0.9);
    final to = snapAt(p.lat, p.lng);
    final plan = router.route(from, to);
    expect(plan, isNotNull);
    expect(plan!.distanceM, lessThan(2000));
  });

  test('a blocked street is avoided', () {
    final a = geo.search('E 149 St & Grand Concourse').first;
    final b = geo.search('E 161 St & River Ave').first;
    final base = router.route(geo.snapFor(a)!, geo.snapFor(b)!)!;
    final mid = g.eSeg[base.edges[base.edges.length ~/ 2]];
    final blockedRouter = Router(g, blocked: (seg, i) => i == mid);
    final alt = blockedRouter.route(geo.snapFor(a)!, geo.snapFor(b)!);
    expect(alt, isNotNull);
    expect(alt!.edges.map((e) => g.eSeg[e]), isNot(contains(mid)));
  });

  test('rush hour factor slows highways and changes time, not distance validity', () {
    final a = geo.search('E 149 St & Grand Concourse').first;
    final b = geo.search('E 233 St & White Plains Rd').first;
    final fast = router.route(geo.snapFor(a)!, geo.snapFor(b)!)!;
    final slow = Router(g, timeFactor: (seg, i, when) => seg.rwType == 2 ? 3.0 : 1.0)
        .route(geo.snapFor(a)!, geo.snapFor(b)!)!;
    expect(slow.timeS, greaterThanOrEqualTo(fast.timeS - 1));
  });

  test('distance and duration text', () {
    expect(NavText.distance(30), '100 ft');
    expect(NavText.distance(200), '0.1 mi');
    expect(NavText.distance(1609), '1.0 mi');
    expect(NavText.duration(30), '<1 min');
    expect(NavText.duration(3900), '1 h 5 min');
  });
}
