import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bronx_curbwatch/core/nav/live_feeds.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/tolls.dart';
import 'package:bronx_curbwatch/features/nav/nav_controller.dart';

class FakePositions implements NavPositionSource {
  FakePositions(this.start);
  NavFix? start;
  final ctl = StreamController<NavFix>.broadcast();
  @override
  Future<NavFix?> current() async => start;
  @override
  Stream<NavFix> stream() => ctl.stream;
}

void main() {
  late NavData data;
  setUpAll(() => data = NavData(RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync()),
      tolls: TollTable.fromJsonString(File('assets/nav/tolls.json').readAsStringSync()),
      feeds: LiveFeeds(client: MockClient((_) async => http.Response('[]', 200)))));

  Future<NavController> ready(FakePositions p, List<String> said, {TollPrefsStore? store}) async {
    final c = NavController(positions: p, speak: said.add, loader: () async => data, tollStore: store ?? MemoryTollPrefsStore());
    await c.init();
    return c;
  }

  test('search → preview → guide → arrive, with voice, and park hand-off point', () async {
    final said = <String>[];
    final p = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 0));
    final c = await ready(p, said);
    expect(c.phase, NavPhase.search);
    c.search('E 188 St & Grand Concourse');
    expect(c.results, isNotEmpty);
    await c.choose(c.results.first);
    expect(c.phase, NavPhase.preview);
    expect(routeSummary(c.previewPlan!), contains('min'));
    c.start();
    expect(c.phase, NavPhase.guiding);
    final geom = c.session!.plan!.geometry;
    for (var i = 0; i < geom.length; i++) {
      p.ctl.add(NavFix(geom[i].lat, geom[i].lng, speedMps: 10, accuracyM: 5));
      await Future<void>.delayed(Duration.zero);
      if (c.phase == NavPhase.arrived) break;
    }
    expect(c.phase, NavPhase.arrived);
    expect(said, isNotEmpty);
    expect(said.last, 'You have arrived');
    c.end();
    expect(c.phase, NavPhase.search);
    c.dispose();
  });

  test('mute silences voice but guidance continues', () async {
    final said = <String>[];
    final p = FakePositions(const NavFix(40.8183, -73.9262));
    final c = await ready(p, said);
    c.search('E 188 St & Grand Concourse');
    await c.choose(c.results.first);
    c.toggleMute();
    c.start();
    final geom = c.session!.plan!.geometry;
    for (final g in geom) {
      p.ctl.add(NavFix(g.lat, g.lng, speedMps: 10, accuracyM: 5));
      await Future<void>.delayed(Duration.zero);
    }
    expect(said, isEmpty);
    expect(c.phase, NavPhase.arrived);
    c.dispose();
  });

  test('no location gives a clear message, not a crash', () async {
    final c = await ready(FakePositions(null), []);
    c.search('Grand Concourse');
    await c.choose(c.results.first);
    expect(c.phase, NavPhase.search);
    expect(c.error, contains('location'));
    c.dispose();
  });

  test('a fix far from any street is explained', () async {
    final c = await ready(FakePositions(const NavFix(40.70, -74.10)), []); // in New York Harbour / Newark Bay
    c.search('Grand Concourse');
    await c.choose(c.results.first);
    expect(c.error, isNotNull);
    expect(c.phase, NavPhase.search);
    c.dispose();
  });

  test('loader failure becomes an error phase', () async {
    final c = NavController(positions: FakePositions(null), loader: () async => throw Exception('x'));
    await c.init();
    expect(c.phase, NavPhase.error);
    c.dispose();
  });

  test('routes work from anywhere in the city: Staten Island to the Bronx', () async {
    final c = await ready(FakePositions(const NavFix(40.6437, -74.0736)), []);
    c.search('E 188 St & Grand Concourse');
    await c.choose(c.results.first);
    expect(c.phase, NavPhase.preview, reason: c.error);
    expect(c.previewPlan!.distanceM, greaterThan(20000));
    c.dispose();
    expect(metersBetween(40.6437, -74.0736, c.previewPlan!.origin.lat, c.previewPlan!.origin.lng), lessThan(250));
  });

  test('toll prices show in the preview, a cheaper route is offered, and choices are remembered and re-route', () async {
    final store = MemoryTollPrefsStore();
    // Midtown Manhattan to Long Island City: the fastest way is the Queens Midtown Tunnel (toll)
    final p = FakePositions(const NavFix(40.7569, -73.9903, speedMps: 0));
    final c = await ready(p, [], store: store);
    data.conditions.tollPrefs
      ..mode = TollMode.ignore
      ..payment = TollPayment.ezpass;
    c.search('Jackson Ave & Vernon Blvd, Queens');
    await c.choose(c.results.first);
    expect(c.phase, NavPhase.preview);
    expect(c.quote.hasTolls, isTrue);
    final fastTotal = c.quote.total;
    expect(c.cheaperPlan, isNotNull);
    expect(c.cheaperQuote!.total, lessThan(fastTotal));
    expect(c.cheaperExtraS, greaterThan(0));
    c.useCheaperRoute();
    expect(c.quote.total, lessThan(fastTotal));
    expect(c.cheaperPlan, isNull);

    // choosing "avoid" is stored and the route refreshes
    await c.setTolls(mode: TollMode.avoid);
    expect(store.mode, 'avoid');
    expect(c.phase, NavPhase.preview);
    await c.setTolls(payment: TollPayment.mail);
    expect(store.pay, 'mail');

    // a new controller reads the saved choice back
    final c2 = await ready(p, [], store: store);
    expect(c2.tollPrefs!.mode, TollMode.avoid);
    expect(c2.tollPrefs!.payment, TollPayment.mail);
    data.conditions.tollPrefs
      ..mode = TollMode.balanced
      ..payment = TollPayment.ezpass;
    c.dispose();
    c2.dispose();
  });
}
