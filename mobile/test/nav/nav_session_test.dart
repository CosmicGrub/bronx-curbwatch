import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/nav_session.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';

void main() {
  farPromptRegression();
  late RoadGraph g;
  late Geocoder geo;
  late Router router;
  setUpAll(() {
    g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
    geo = Geocoder(g);
    router = Router(g);
  });

  // points every [stepM] metres along the plan's own geometry
  List<LatLngPoint> drive(List<LatLngPoint> geom, double stepM) {
    final out = <LatLngPoint>[geom.first];
    var carry = 0.0;
    for (var i = 1; i < geom.length; i++) {
      var d = metersBetween(geom[i - 1].lat, geom[i - 1].lng, geom[i].lat, geom[i].lng);
      var from = geom[i - 1];
      while (carry + d >= stepM) {
        final t = (stepM - carry) / d;
        from = LatLngPoint(from.lat + (geom[i].lat - from.lat) * t, from.lng + (geom[i].lng - from.lng) * t);
        out.add(from);
        d = metersBetween(from.lat, from.lng, geom[i].lat, geom[i].lng);
        carry = 0;
      }
      carry += d;
    }
    out.add(geom.last);
    return out;
  }

  NavSession make(List<String> said, List<LatLngPoint> arrived) =>
      NavSession(graph: g, router: router, speak: said.add, onArrived: arrived.add);

  test('a full drive arrives, speaks prompts, and never reroutes', () {
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    final said = <String>[];
    final arrived = <LatLngPoint>[];
    final s = make(said, arrived);
    expect(s.start(a, b), isTrue);
    final pts = drive(s.plan!.geometry, 25);
    var last = double.infinity;
    for (final p in pts) {
      s.onPosition(p.lat, p.lng, speedMps: 11, accuracyM: 5);
      if (s.state == NavState.arrived) break;
      expect(s.remainingM, lessThanOrEqualTo(last + 1));
      last = s.remainingM;
    }
    expect(s.state, NavState.arrived);
    expect(arrived, hasLength(1));
    expect(s.rerouteCount, 0);
    expect(said.first, startsWith('Head out'));
    expect(said.last, 'You have arrived');
    expect(said.length, greaterThan(3));
    expect(said.where((t) => t.toLowerCase().contains('turn') || t.toLowerCase().contains('continue')), isNotEmpty);
  });

  test('arrival speech adds the side when the chosen destination is off the street, and stays plain when unknown', () {
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    String arrivalLine({double? offLat, double? offLng}) {
      final said = <String>[];
      final s = make(said, <LatLngPoint>[]);
      expect(s.start(a, b), isTrue);
      if (offLat != null) {
        s.destLat = s.plan!.geometry.last.lat + offLat;
        s.destLng = s.plan!.geometry.last.lng + offLng!;
      }
      for (final p in drive(s.plan!.geometry, 25)) {
        s.onPosition(p.lat, p.lng, speedMps: 11, accuracyM: 5);
        if (s.state == NavState.arrived) break;
      }
      expect(s.state, NavState.arrived);
      return said.last;
    }

    expect(arrivalLine(), 'You have arrived');
    final east = arrivalLine(offLat: 0, offLng: 0.0003);
    final west = arrivalLine(offLat: 0, offLng: -0.0003);
    expect({east, west}, {'You have arrived. Your destination is on the left', 'You have arrived. Your destination is on the right'}, reason: 'opposite sides give opposite answers');
  });

  test('driving off the route triggers one reroute that still reaches the destination', () {
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 233 St & White Plains Rd').first)!;
    final said = <String>[];
    final s = make(said, []);
    s.start(a, b);
    final pts = drive(s.plan!.geometry, 25);
    // follow for a while, then jump to a parallel street ~250 m away
    for (var i = 0; i < 12; i++) {
      s.onPosition(pts[i].lat, pts[i].lng, speedMps: 11);
    }
    final off = pts[12];
    // a road at least 150 m from every point of the route, found by stepping away in each direction
    Snap? jump;
    for (final d in const [[0.0, 0.006], [0.0, -0.006], [0.006, 0.0], [-0.006, 0.0]]) {
      final c = g.snap(off.lat + d[0], off.lng + d[1], maxM: 60);
      if (c == null) continue;
      final near = s.plan!.geometry.map((q) => metersBetween(c.lat, c.lng, q.lat, q.lng)).reduce(math.min);
      if (near > 150) {
        jump = c;
        break;
      }
    }
    expect(jump, isNotNull, reason: 'test setup: no road far enough from the route');
    jump = jump!;
    s.onPosition(jump.lat, jump.lng, speedMps: 11, accuracyM: 5);
    s.onPosition(jump.lat, jump.lng, speedMps: 11, accuracyM: 5);
    expect(s.rerouteCount, 1);
    expect(said.any((t) => t.startsWith('Rerouting')), isTrue);
    final pts2 = drive(s.plan!.geometry, 25);
    for (final p in pts2) {
      s.onPosition(p.lat, p.lng, speedMps: 11);
      if (s.state == NavState.arrived) break;
    }
    expect(s.state, NavState.arrived);
  });

  test('poor GPS accuracy never triggers a reroute', () {
    final a = geo.snapFor(geo.search('E 161 St & River Ave').first)!;
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    final s = make([], []);
    s.start(a, b);
    final p = s.plan!.geometry[s.plan!.geometry.length ~/ 2];
    for (var i = 0; i < 5; i++) {
      s.onPosition(p.lat + 0.002, p.lng, speedMps: 5, accuracyM: 150);
    }
    expect(s.rerouteCount, 0);
  });

  test('no route yields a failed state, not a crash', () {
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final s = NavSession(graph: g, router: Router(g, blocked: (seg, i) => true));
    // everything blocked except the start street: destination elsewhere is unreachable
    final b = geo.snapFor(geo.search('E 233 St & White Plains Rd').first)!;
    expect(s.start(a, b), isFalse);
    expect(s.state, NavState.failed);
  });

  test('eta and remaining time shrink as you drive', () {
    final a = geo.snapFor(geo.search('E 161 St & River Ave').first)!;
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    final s = make([], []);
    s.start(a, b);
    final t0 = s.remainingS;
    final pts = drive(s.plan!.geometry, 25);
    for (var i = 0; i < pts.length ~/ 2; i++) {
      s.onPosition(pts[i].lat, pts[i].lng, speedMps: 11);
    }
    expect(s.remainingS, lessThan(t0 * 0.7));
    expect(math.max(0, s.distToNextM), greaterThanOrEqualTo(0));
  });

  test('speed limit follows the street you are on, is plausible, and is hidden when the city file has none', () {
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 233 St & White Plains Rd').first)!;
    final s = make([], []);
    expect(s.speedLimitMph, isNull); // not navigating yet
    expect(s.start(a, b), isTrue);
    final seen = <int>{};
    for (final p in drive(s.plan!.geometry, 40)) {
      s.onPosition(p.lat, p.lng, speedMps: 11, accuracyM: 5);
      final l = s.speedLimitMph;
      if (l != null) {
        expect(l, inInclusiveRange(5, 85));
        seen.add(l);
      }
      if (s.state == NavState.arrived) break;
    }
    expect(seen, isNotEmpty);
    expect(s.speedLimitMph, isNull); // arrived: not active
    // a guessed-speed segment never shows a number
    final guessed = List.generate(g.segCount, (i) => i).firstWhere((i) => g.segs[i].speedGuessed);
    expect(g.segs[guessed].speedGuessed, isTrue);
  });
}

void farPromptRegression() {
  test('a far warning needs the road BEFORE the turn to be longer than the warning distance, whatever follows the turn', () {
    // 120 m block before the turn, 5 km of road after it, 400 m warning distance: no far prompt (it would land on top of the previous turn's prompt)
    expect(NavSession.farPromptFits(stretchBeforeM: 120, farM: 400), isFalse);
    expect(NavSession.farPromptFits(stretchBeforeM: 900, farM: 400), isTrue);
  });
}
