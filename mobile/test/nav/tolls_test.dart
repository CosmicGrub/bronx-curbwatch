import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/conditions.dart';
import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';
import 'package:bronx_curbwatch/core/nav/tolls.dart';

void main() {
  late RoadGraph g;
  late Geocoder geo;
  late TollTable table;
  late RouteConditions c;
  late Router router;
  final tueNoon = DateTime(2026, 12, 1, 12);

  setUpAll(() {
    g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
    geo = Geocoder(g);
    table = TollTable.fromJsonString(File('assets/nav/tolls.json').readAsStringSync());
    c = RouteConditions(
      graph: g,
      traffic: TrafficModel.fromJsonString(File('assets/nav/speed_profile.json').readAsStringSync()),
      zone: CongestionZone.fromGraph(g),
      tollTable: table,
    );
    router = c.makeRouter();
  });

  Snap at(String q) {
    final r = geo.search(q);
    expect(r, isNotEmpty, reason: q);
    return geo.snapFor(r.first)!;
  }

  RoutePlan go(String a, String b, TollMode m, {DateTime? when}) {
    c.tollPrefs.mode = m;
    final p = router.route(at(a), at(b), when: when ?? tueNoon);
    expect(p, isNotNull, reason: '$a -> $b');
    return p!;
  }

  test('table loads with dated, sourced rates', () {
    expect(table.ratesEffective, '2026-01-04');
    expect(table.crossings.map((x) => x.id), containsAll(['rfk', 'whitestone', 'throgs', 'carey', 'qmt', 'verrazzano', 'henryhudson', 'crossbay', 'marineparkway']));
    expect(table.crossings.firstWhere((x) => x.id == 'verrazzano').ezpass, 7.46);
    expect(table.crossings.firstWhere((x) => x.id == 'henryhudson').mail, 8.87);
  });

  test('every crossing is matched to street segments in the right boroughs', () {
    final counts = c.tolls!.countsById();
    for (final x in table.crossings) {
      expect(counts[x.id] ?? 0, greaterThan(3), reason: '${x.id} matched ${counts[x.id]}');
    }
    // no segment outside a crossing's boroughs is ever matched
    for (var s = 0; s < g.segCount; s++) {
      final ci = c.tolls!.crossingOf(s);
      if (ci >= 0) expect(table.crossings[ci].boroughs, contains(g.segs[s].borough));
    }
  });

  test('congestion toll: peak, overnight, weekend hours and payment type', () {
    final cp = table.congestion;
    expect(cp.charge(DateTime(2026, 12, 1, 12), TollPayment.ezpass), 9.00); // Tue noon
    expect(cp.charge(DateTime(2026, 12, 1, 23), TollPayment.ezpass), 2.25); // Tue 11 pm
    expect(cp.charge(DateTime(2026, 12, 1, 4, 59), TollPayment.ezpass), 2.25);
    expect(cp.charge(DateTime(2026, 12, 1, 5), TollPayment.ezpass), 9.00);
    expect(cp.charge(DateTime(2026, 12, 5, 8), TollPayment.ezpass), 2.25); // Sat 8 am is still overnight
    expect(cp.charge(DateTime(2026, 12, 5, 9), TollPayment.ezpass), 9.00);
    expect(cp.charge(DateTime(2026, 12, 1, 12), TollPayment.mail), 13.50);
    expect(cp.charge(DateTime(2026, 12, 1, 23), TollPayment.mail), 3.30);
  });

  test('Verrazzano is tolled in each direction (split tolling since 2020-12-01)', () {
    c.tollPrefs.payment = TollPayment.ezpass;
    final toSI = go('4 Ave & 86 St, Brooklyn', 'Hylan Blvd & Seaview Ave, Staten Island', TollMode.ignore);
    final qSI = c.quote(toSI, tueNoon);
    expect(qSI.items.where((i) => i.label.startsWith('Verrazzano')), hasLength(1));
    expect(qSI.total, closeTo(7.46, 0.01));
    final toBk = go('Hylan Blvd & Seaview Ave, Staten Island', '4 Ave & 86 St, Brooklyn', TollMode.ignore);
    final qBk = c.quote(toBk, tueNoon);
    expect(qBk.items.where((i) => i.label.startsWith('Verrazzano')), hasLength(1));
    expect(qBk.total, closeTo(7.46, 0.01));
  });

  test('a toll is never charged twice for one crossing, and mail costs more than E-ZPass', () {
    final p = go('E 138 St & Grand Concourse', 'Astoria Blvd & 31 St, Queens', TollMode.ignore);
    c.tollPrefs.payment = TollPayment.ezpass;
    final ez = c.quote(p, tueNoon);
    c.tollPrefs.payment = TollPayment.mail;
    final mail = c.quote(p, tueNoon);
    c.tollPrefs.payment = TollPayment.ezpass;
    final names = ez.items.where((i) => !i.credit).map((i) => i.label).toList();
    expect(names.toSet().length, names.length, reason: names.join(', '));
    if (ez.hasTolls) expect(mail.total, greaterThan(ez.total));
  });

  test('avoid mode never pays more in tolls than fastest mode, and fastest is never slower', () {
    final pairs = [
      ['E 138 St & Grand Concourse', 'Astoria Blvd & 31 St, Queens'],
      ['W 42 St & 8 Ave, Manhattan', 'Jackson Ave & Vernon Blvd, Queens'],
      ['W 86 St & Broadway, Manhattan', 'Atlantic Ave & Court St, Brooklyn'],
      ['Wall St & Broad St, Manhattan', 'Atlantic Ave & Court St, Brooklyn'],
      ['E 233 St & White Plains Rd', 'Northern Blvd & Main St, Queens'],
    ];
    for (final pr in pairs) {
      final fast = go(pr[0], pr[1], TollMode.ignore);
      final cheap = go(pr[0], pr[1], TollMode.avoid);
      final qf = c.quote(fast, tueNoon), qc = c.quote(cheap, tueNoon);
      expect(qc.total, lessThanOrEqualTo(qf.total + 0.001), reason: '${pr[0]} -> ${pr[1]}: avoid ${qc.totalText} fast ${qf.totalText}');
      expect(fast.timeS, lessThanOrEqualTo(cheap.timeS + 1), reason: '${pr[0]} -> ${pr[1]}');
    }
  });

  test('avoid mode finds a toll-free way between Manhattan and Queens (Queensboro, not the tunnel)', () {
    final p = go('W 42 St & 8 Ave, Manhattan', 'Jackson Ave & Vernon Blvd, Queens', TollMode.avoid);
    final q = c.quote(p, tueNoon);
    expect(q.items.where((i) => i.label.contains('Midtown')), isEmpty);
    expect(q.items.where((i) => !i.credit && i.label != 'Congestion toll (peak)' && i.label != 'Congestion toll (overnight)'), isEmpty);
  });

  test('a tunnel credit appears only when the congestion toll is also paid, at peak, with E-ZPass', () {
    final p = go('Atlantic Ave & Court St, Brooklyn', 'Wall St & Broad St, Manhattan', TollMode.ignore);
    c.tollPrefs.payment = TollPayment.ezpass;
    final peak = c.quote(p, tueNoon);
    final night = c.quote(p, DateTime(2026, 12, 1, 23));
    final tunnel = peak.items.any((i) => i.label.contains('Carey') || i.label.contains('Midtown'));
    final cbd = peak.congestionCharged;
    expect(peak.items.any((i) => i.credit), tunnel && cbd);
    expect(night.items.any((i) => i.credit), isFalse);
    expect(peak.total, greaterThanOrEqualTo(0));
  });

  test('ignore mode adds no routing cost; balanced and avoid add cost only where a toll is paid', () {
    final p = go('W 42 St & 8 Ave, Manhattan', 'Jackson Ave & Vernon Blvd, Queens', TollMode.ignore);
    c.tollPrefs.mode = TollMode.ignore;
    var total = 0.0;
    for (var i = 1; i < p.edges.length; i++) {
      total += c.extraCost(p.edges[i - 1], p.edges[i], tueNoon);
    }
    expect(total, 0);
    c.tollPrefs.mode = TollMode.avoid;
    expect(c.extraCost(-1, p.edges.first, tueNoon), 0); // start of a route is never charged
    c.tollPrefs.mode = TollMode.balanced;
    expect(c.tollPrefs.secondsPerDollar, closeTo(180, 0.1));
  });
}
