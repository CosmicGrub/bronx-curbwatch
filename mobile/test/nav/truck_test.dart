import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/clearance.dart';
import 'package:bronx_curbwatch/core/nav/conditions.dart';
import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';
import 'package:bronx_curbwatch/core/nav/vehicle_profile.dart';

void main() {
  late RoadGraph g;
  late Geocoder geo;
  late ClearanceTable table;
  late ClearanceIndex index;

  setUpAll(() {
    g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
    geo = Geocoder(g);
    table = ClearanceTable.fromJsonString(File('assets/nav/clearances.json').readAsStringSync());
    index = ClearanceIndex.build(g, table);
  });

  Snap at(String q) => geo.snapFor(geo.search(q).first)!;
  Set<int> routeSegs(RoutePlan p) => {for (final e in p.edges) g.eSeg[e]};
  bool onParkwayWithoutCode(int s) => ' ${g.keyOf(s)} '.contains(' PKWY ') && g.segs[s].truckRoute == 0;

  group('LION truck_route_type codes (data dictionary 26D: 1 Limited Local, 2 Local, 3 Through)', () {
    Map<int, int> codesFor(String name) {
      final out = <int, int>{};
      for (var s = 0; s < g.segCount; s++) {
        if (g.nameOf(s) == name) out[g.segs[s].truckRoute] = (out[g.segs[s].truckRoute] ?? 0) + 1;
      }
      return out;
    }

    int dominant(Map<int, int> m) => (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;

    test('known facts: Cross Bronx and Major Deegan are Through routes, Grand Concourse is not a truck route', () {
      expect(dominant(codesFor('CROSS BRONX EXPY')), 3);
      expect(dominant(codesFor('MAJOR DEEGAN EXPY')), 3);
      expect(dominant(codesFor('BRUCKNER EXPY')), 3);
      expect(codesFor('GRAND CONC').keys.toSet(), {0});
      expect(dominant(codesFor('WESTCHESTER AVE')), 2, reason: 'a Local truck route');
      expect(dominant(codesFor('ROCKLAND AVE')), 1, reason: 'Staten Island, Limited Local');
    });
  });

  group('VehicleProfile', () {
    test('car is the default and carries no dimensions', () {
      expect(VehicleProfile.car.isTruck, isFalse);
      expect(VehicleProfile.car.requiredClearanceFt, isNull);
      expect(RouteConditions(graph: g).vehicle, VehicleProfile.car);
    });
    test('truck needs a sane height and adds a margin', () {
      final t = VehicleProfile.truck(heightFt: 13.5, lengthFt: 40, weightTons: 12);
      expect(t.isTruck, isTrue);
      expect(t.requiredClearanceFt, 14.0);
      expect(t.label(), "Truck 13'6\"");
      expect(() => VehicleProfile.truck(heightFt: 20), throwsArgumentError);
      expect(() => VehicleProfile.truck(heightFt: 3), throwsArgumentError);
    });
  });

  group('clearance data', () {
    test('asset has both sources, the caveat, and the posted tunnel limits', () {
      expect(table.records.length, greaterThan(1500));
      expect(table.caveat, contains('Guidance only'));
      expect(table.records.map((r) => r.src).toSet(), {'nbi2025', 'truckroutes2026'});
      double? ft(String n) => table.records.where((r) => r.name == n).map((r) => r.heightFt).fold<double?>(null, (a, b) => a == null || b < a ? b : a);
      expect(ft('HOLLAND TUNNEL'), closeTo(12.5, 0.01)); // H- 12'6"
      expect(ft('QUEENS MIDTOWN TUNNEL'), closeTo(12.08, 0.02)); // 12'1"
      expect(ft('LINCOLN TUNNEL'), closeTo(13.0, 0.01));
    });

    test('match quality is reported and posted bridge/tunnel limits mostly land on segments', () {
      final rep = index.report;
      // ignore: avoid_print
      print('clearance match: ${rep.summary()}');
      expect(rep.total, table.records.length);
      expect(rep.unmatched.length, rep.total - rep.matched);
      final posted = table.records.where((r) => r.kind == 'posted').length;
      final unmatchedPosted = rep.unmatched.where((id) => id.startsWith('tr:')).length;
      expect(1 - unmatchedPosted / posted, greaterThan(0.75), reason: 'posted limits sit on the city geometry');
      expect(rep.matchRate, greaterThan(0.5));
      expect(index.segmentCount, greaterThan(1000));
    });

    test('Holland Tunnel segments carry the posted 12 ft 6 in', () {
      var n = 0;
      for (var s = 0; s < g.segCount; s++) {
        if (g.nameOf(s).contains('HOLLAND TUNL') && index.minFtOf(s) != null) {
          n++;
          expect(index.minFtOf(s), lessThanOrEqualTo(12.5));
        }
      }
      expect(n, greaterThan(5));
    });

    test('a structure is tied by name AND position: a cross street is not blocked by the avenue it touches', () {
      // synthetic: low bridge on Grand Concourse, named "GRAND CONCOURSE"
      final seg = at('E 188 St & Grand Concourse');
      final p = g.pointOnSeg(seg.seg, g.polyLengthM(seg.seg) / 2);
      final t = ClearanceTable([ClearanceRecord(id: 'x1', src: 't', kind: 'under', name: 'GRAND CONCOURSE', heightFt: 10, lat: p.lat, lng: p.lng)]);
      final idx = ClearanceIndex.build(g, t);
      expect(idx.report.counts[MatchQuality.name], 1);
      for (final s in [for (var i = 0; i < g.segCount; i++) if (idx.minFtOf(i) != null) i]) {
        expect(g.keyOf(s), 'GRAND CONC');
      }
      final wrong = ClearanceTable([ClearanceRecord(id: 'x2', src: 't', kind: 'under', name: 'MORRIS AVENUE', heightFt: 10, lat: p.lat, lng: p.lng)]);
      expect(ClearanceIndex.build(g, wrong).report.counts[MatchQuality.none], 1, reason: 'name disagrees: unmatched, not guessed');
    });
  });

  group('car path is unchanged', () {
    test('blocked() and route() match the bare router for a car, even with clearance data loaded', () {
      final c = RouteConditions(graph: g)..clearanceTable = table;
      final r = c.makeRouter();
      final a = at('E 149 St & Grand Concourse'), b = at('E 188 St & Grand Concourse');
      final bare = r.route(a, b)!;
      final viaCond = c.route(r, a, b);
      expect(viaCond.status, VehicleRouteStatus.honoured);
      expect(viaCond.plan!.edges, bare.edges);
      expect(viaCond.plan!.timeS, bare.timeS);
      for (var s = 0; s < g.segCount; s += 97) {
        expect(c.blocked(g.segs[s], s), isFalse);
        expect(c.timeFactor(g.segs[s], s, null), 1.0);
      }
      c.closedSegs = {5};
      expect(c.blocked(g.segs[5], 5), isTrue);
    });

    test('a car still drives through a low structure that blocks a truck', () {
      final a = at('E 149 St & Grand Concourse'), b = at('W 181 St & Amsterdam Ave');
      final c = RouteConditions(graph: g);
      final r = c.makeRouter();
      final base = r.route(a, b)!;
      final mid = base.edges[base.edges.length ~/ 2];
      final s = g.eSeg[mid];
      final p = g.pointOnSeg(s, g.polyLengthM(s) / 2);
      c.clearanceTable = ClearanceTable([ClearanceRecord(id: 'low', src: 't', kind: 'under', name: g.nameOf(s), heightFt: 9, lat: p.lat, lng: p.lng)]);
      expect(c.route(r, a, b).plan!.edges, base.edges);
    });
  });

  group('truck routing', () {
    late RouteConditions c;
    late Router r;
    setUp(() {
      c = RouteConditions(graph: g)..clearanceTable = table;
      r = c.makeRouter();
      c.vehicle = VehicleProfile.truck(heightFt: 13.5);
    });

    test('Bronx to Washington Heights: honoured, on designated routes, no non-network stretch', () {
      final res = c.route(r, at('E 149 St & Grand Concourse'), at('W 181 St & Amsterdam Ave'));
      expect(res.status, VehicleRouteStatus.honoured);
      expect(res.offNetworkM, lessThan(1500)); // only the first and last street
      final names = routeSegs(res.plan!).map((s) => g.keyOf(s)).toSet();
      expect(names, contains('MAJOR DEEGAN EXPY'));
      expect(res.notes.join(' '), contains('Watch posted signs'));
    });

    test('a truck keeps off parkways that a car happily uses', () {
      final a = at('E 149 St & Grand Concourse'), b = at('Queens Blvd & 63 Dr');
      c.vehicle = VehicleProfile.car;
      final car = c.route(r, a, b).plan!;
      expect(routeSegs(car).any((s) => ' ${g.keyOf(s)} '.contains(' PKWY ') && g.segs[s].truckRoute == 0), isTrue, reason: 'premise: the car route uses a non-truck parkway');
      c.vehicle = VehicleProfile.truck(heightFt: 13.5);
      final res = c.route(r, a, b);
      expect(res.status, VehicleRouteStatus.honoured);
      expect(routeSegs(res.plan!).any(onParkwayWithoutCode), isFalse);
      expect(res.plan!.timeS, greaterThan(car.timeS));
    });

    test('local truck routes are not used while passing through another borough', () {
      final res = c.route(r, at('E 149 St & Grand Concourse'), at('Atlantic Ave & Flatbush Ave'));
      expect(res.hasPlan, isTrue);
      if (res.status == VehicleRouteStatus.honoured) {
        for (final s in routeSegs(res.plan!)) {
          final seg = g.segs[s];
          if (seg.truckRoute == 1 || seg.truckRoute == 2) expect({2, 3}.contains(seg.borough), isTrue, reason: '${g.nameOf(s)} borough ${seg.borough}');
        }
      }
    });

    test('a low structure on the route makes the truck go round; a shorter truck still fits', () {
      final a = at('E 149 St & Grand Concourse'), b = at('W 181 St & Amsterdam Ave');
      final base = c.route(r, a, b);
      expect(base.status, VehicleRouteStatus.honoured);
      // put a 12 ft structure on a middle designated segment of the honoured route
      final coded = [for (final e in base.plan!.edges) if (g.segs[g.eSeg[e]].truckRoute != 0) g.eSeg[e]];
      final victim = coded[coded.length ~/ 2];
      final p = g.pointOnSeg(victim, g.polyLengthM(victim) / 2);
      c.clearanceTable = ClearanceTable([ClearanceRecord(id: 'low', src: 't', kind: 'under', name: g.nameOf(victim), heightFt: 12.0, lat: p.lat, lng: p.lng)]);
      expect(c.clearances!.minFtOf(victim), 12.0);

      final tall = c.route(r, a, b);
      if (tall.hasPlan) {
        expect(routeSegs(tall.plan!), isNot(contains(victim)));
        expect(tall.plan!.timeS, greaterThanOrEqualTo(base.plan!.timeS));
      } else {
        expect(tall.status, VehicleRouteStatus.noClearRoute);
      }

      c.vehicle = VehicleProfile.truck(heightFt: 11.0); // 11'0" + 6" margin < 12'0": fits
      final short = c.route(r, a, b);
      expect(short.status, VehicleRouteStatus.honoured);
      expect(short.plan!.edges, base.plan!.edges);
    });

    test('when the only way is under a known low structure: no plan, and it says which', () {
      final a = at('E 149 St & Grand Concourse'), b = at('E 188 St & Grand Concourse');
      final s = b.seg;
      final p = g.pointOnSeg(s, g.polyLengthM(s) / 2);
      c.clearanceTable = ClearanceTable([ClearanceRecord(id: 'low', src: 't', kind: 'under', name: g.nameOf(s), heightFt: 10.0, lat: p.lat, lng: p.lng)]);
      final res = c.route(r, a, b);
      expect(res.status, VehicleRouteStatus.noClearRoute);
      expect(res.plan, isNull);
      expect(res.blockers, isNotEmpty);
      expect(res.blockers.first, contains('10.0 ft'));
      expect(res.notes.join(' '), contains('Not routing under'));
    });

    test('honest "could not honour": a destination on a parkway gets a flagged off-network route, never a silent one', () {
      int? pk;
      for (var s = 0; s < g.segCount; s++) {
        if (g.segs[s].borough == 2 && g.keyOf(s).startsWith('HENRY HUDSON PKWY') && g.segs[s].truckRoute == 0 && g.segs[s].rwType == 2) {
          pk = s;
          break;
        }
      }
      expect(pk, isNotNull);
      final m = g.pointOnSeg(pk!, g.polyLengthM(pk) / 2);
      final dest = g.snapToSegment(pk, m.lat, m.lng);
      final res = c.route(r, at('E 149 St & Grand Concourse'), dest);
      expect(res.status, VehicleRouteStatus.offNetwork);
      expect(res.plan, isNotNull);
      expect(res.offNetworkM, greaterThan(0));
      expect(res.notes.first, contains('Could not keep this route on designated NYC truck routes'));
      // and the check resets: the same conditions give a car its normal route afterwards
      c.vehicle = VehicleProfile.car;
      expect(c.route(r, at('E 149 St & Grand Concourse'), dest).status, VehicleRouteStatus.honoured);
    });

    test('no clearance data loaded: still routes, and says heights were not checked', () {
      c.clearanceTable = ClearanceTable.empty;
      final res = c.route(r, at('E 149 St & Grand Concourse'), at('W 181 St & Amsterdam Ave'));
      expect(res.status, VehicleRouteStatus.honoured);
      expect(res.notes.join(' '), contains('NOT checked'));
    });

    test('describe() mentions the truck', () {
      expect(c.describe(DateTime(2026, 12, 2, 9)), contains('Truck 13\'6"'));
    });
  });
}
