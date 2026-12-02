import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/live_feeds.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/nav_session.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';
import 'package:bronx_curbwatch/features/nav/nav_controller.dart';

class _Pos implements NavPositionSource {
  _Pos(this.start);
  NavFix? start;
  final ctl = StreamController<NavFix>.broadcast();
  @override
  Future<NavFix?> current() async => start;
  @override
  Stream<NavFix> stream() => ctl.stream;
}

void main() {
  late RoadGraph g;
  late Geocoder geo;
  late Router r;
  late NavData data;

  setUpAll(() {
    g = RoadGraph.fromBytes(File('assets/nav/nyc_walk.cwg').readAsBytesSync());
    geo = Geocoder(g);
    data = NavData.walking(g, feeds: LiveFeeds(client: MockClient((_) async => http.Response('[]', 200))));
    r = data.router;
  });

  Snap at(String q) {
    final res = geo.search(q);
    expect(res, isNotEmpty, reason: q);
    return geo.snapFor(res.first)!;
  }

  RoutePlan? walk(String a, String b) => r.route(at(a), at(b));

  test('the walking graph is bigger than the driving one in paths, and drops highways and ramps', () {
    expect(g.segCount, greaterThan(100000));
    var bad = 0;
    for (var s = 0; s < g.segCount; s++) {
      final rw = g.segs[s].rwType;
      if (rw == 2 || rw == 9 || rw == 8 || rw == 10 || rw == 13 || rw == 14) bad++;
    }
    expect(bad, 0);
    var paths = 0;
    for (var s = 0; s < g.segCount; s++) {
      if (g.segs[s].rwType == 6) paths++;
    }
    expect(paths, greaterThan(3000)); // park paths, greenways
  });

  test('walking speed: time is distance at about 3 mph plus waits at crossings', () {
    final p = walk('E 149 St & Grand Concourse', 'E 188 St & Grand Concourse')!;
    expect(p.timeS, greaterThanOrEqualTo(p.distanceM / walkingMps - 1));
    expect(p.timeS, lessThan(p.distanceM / walkingMps * 1.6));
    expect(p.distanceM, inInclusiveRange(4800, 6500)); // straight line is 4.9 km, so a walk along the Concourse is a little more
  });

  test('you can walk between the four mainland boroughs over pedestrian bridges and paths', () {
    final pairs = [
      ['E 138 St & Grand Concourse', 'W 125 St & Broadway, Manhattan'], // Bronx -> Manhattan
      ['Atlantic Ave & Court St, Brooklyn', 'Wall St & Broad St, Manhattan'], // Brooklyn -> Manhattan
      ['Astoria Blvd & 31 St, Queens', 'E 86 St & 2 Ave, Manhattan'], // Queens -> Manhattan
      ['E 138 St & Grand Concourse', 'Astoria Blvd & 31 St, Queens'], // Bronx -> Queens
    ];
    for (final pr in pairs) {
      final p = walk(pr[0], pr[1]);
      expect(p, isNotNull, reason: '${pr[0]} -> ${pr[1]}');
      expect(p!.distanceM, greaterThan(500));
    }
  });

  test('Staten Island has no walkable link to the rest of the city, but you can walk within it', () {
    expect(walk('Hylan Blvd & Seaview Ave, Staten Island', 'Atlantic Ave & Court St, Brooklyn'), isNull);
    expect(walk('Victory Blvd & Bay St, Staten Island', 'Hylan Blvd & Seaview Ave, Staten Island'), isNotNull);
  });

  test('a walking route never uses a highway, a ramp or a vehicle-only bridge roadway', () {
    final routes = [
      walk('Atlantic Ave & Court St, Brooklyn', 'Wall St & Broad St, Manhattan')!,
      walk('Astoria Blvd & 31 St, Queens', 'E 86 St & 2 Ave, Manhattan')!,
      walk('E 138 St & Grand Concourse', 'Astoria Blvd & 31 St, Queens')!,
    ];
    for (final p in routes) {
      for (final e in p.edges) {
        final s = g.eSeg[e];
        final rw = g.segs[s].rwType;
        expect([1, 3, 5, 6, 7], contains(rw), reason: g.nameOf(s));
        if (rw == 3) {
          final n = g.nameOf(s).toUpperCase();
          final ped = ['PED', 'BIKE', 'PATH', 'WALK', 'FOOT', 'GREENWAY'].any(n.contains);
          final vehicleOnly = ['QUEENSBORO', 'WILLIAMSBURG', 'MANHATTAN BRG', 'BROOKLYN BRG', 'KENNEDY', 'VERRAZZANO', 'WHITESTONE', 'THROGS', 'EXPY', 'PKWY'].any(n.contains);
          expect(!vehicleOnly || ped, isTrue, reason: n);
        }
      }
    }
  });

  test('turning around is allowed on foot', () {
    final a = at('E 149 St & Grand Concourse');
    final p = r.route(a, a);
    expect(p, isNotNull);
  });

  test('simulated walk: arrives, speaks short-range prompts, says walking not driving', () {
    final a = at('E 149 St & Grand Concourse'), b = at('E 161 St & Grand Concourse');
    final said = <String>[];
    final arrived = <LatLngPoint>[];
    final s = NavSession(graph: g, router: r, speak: said.add, onArrived: arrived.add, profile: NavProfile.walk);
    expect(s.start(a, b), isTrue);
    final geom = s.plan!.geometry;
    var carry = 0.0;
    final pts = <LatLngPoint>[geom.first];
    for (var i = 1; i < geom.length; i++) {
      final d = metersBetween(geom[i - 1].lat, geom[i - 1].lng, geom[i].lat, geom[i].lng);
      carry += d;
      if (carry >= 10) {
        pts.add(geom[i]);
        carry = 0;
      }
    }
    pts.add(geom.last);
    for (final p in pts) {
      s.onPosition(p.lat, p.lng, speedMps: 1.4, accuracyM: 5);
      if (s.state == NavState.arrived) break;
    }
    expect(s.state, NavState.arrived);
    expect(arrived, hasLength(1));
    expect(said.first, anyOf(startsWith('Head out'), startsWith('Start walking')));
    expect(said.where((t) => t.toLowerCase().contains('driv')), isEmpty);
    expect(s.rerouteCount, 0);
  });

  test('controller on foot: walk to the car, no tolls, no Park-here, honest message for an island', () async {
    final p = _Pos(const NavFix(40.8183, -73.9262, speedMps: 1.2));
    final c = NavController(positions: p, walking: true, loader: () async => data, tollStore: MemoryTollPrefsStore());
    await c.init();
    expect(c.phase, NavPhase.search);
    await c.chooseAt('My car', 40.8230, -73.9250);
    expect(c.phase, NavPhase.preview, reason: c.error);
    expect(c.quote.hasTolls, isFalse);
    expect(c.conditionsNote, isEmpty);
    expect(routeSummary(c.previewPlan!), contains('min'));
    c.start();
    expect(c.phase, NavPhase.guiding);
    c.end();
    // from the Bronx to a Staten Island address: no walk, said plainly
    c.search('Hylan Blvd & Seaview Ave, Staten Island');
    await c.choose(c.results.first);
    expect(c.phase, NavPhase.search);
    expect(c.error, contains('No walking route'));
    c.dispose();
  });
}
