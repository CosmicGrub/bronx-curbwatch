import 'dart:async';

import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:bronx_curbwatch/core/util/bounded_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_session.dart';
import 'helpers.dart';

const _geo = '{"features":[{"geometry":{"coordinates":[-73.9265,40.8288]},"properties":{"label":"YANKEE STADIUM, Bronx, NY, USA","name":"YANKEE STADIUM"}}]}';

DiscoveryController _wired(CountingDb db, {List<CurbSegment>? visible, int count = 30}) {
  final c = fakeSession(db: db);
  final segs = [for (var i = 0; i < count; i++) seg(id: 'S$i')];
  final svc = DiscoveryService(c);
  return DiscoveryController(
    geo: GeoSearchClient(client: MockClient((r) async => http.Response(_geo, 200))),
    arrival: ArrivalPlan(),
    nowWall: () => wed(12),
    nearSegments: (lat, lng, r, n) async => [for (var i = 0; i < segs.length; i++) (segment: segs[i], distanceM: 10.0 + i)],
    estimate: (s, at) => svc.estimate(s, at),
    estimatorFor: svc.estimatorFor,
    garagesNear: (a, b) async => const [],
    visibleSegments: () => visible ?? segs,
  );
}

void main() {
  test('evaluating 30 curbs one by one now reads the vault once (cached while nothing changes)', () async {
    final db = CountingDb();
    final svc = DiscoveryService(fakeSession(db: db));
    for (var i = 0; i < 30; i++) {
      await svc.estimate(seg(id: 'S$i'), wed(12));
    }
    expect(db.vaultReads, 1);
  });

  test('a vault write invalidates the cached paper-sign rules; a different minute does too', () async {
    final db = CountingDb();
    final c = fakeSession(db: db);
    final h = c.mission.horizon;
    await c.buildTempRules(wed(12), h);
    await c.buildTempRules(wed(12), h);
    expect(db.vaultReads, 1);
    db.vaultRevision++; // what putVault / deleteVault do
    await c.buildTempRules(wed(12), h);
    expect(db.vaultReads, 2);
    await c.buildTempRules(wed(12).add(const Duration(minutes: 5)), h);
    expect(db.vaultReads, 3);
  });

  test('a destination search over 30 candidate curbs reads the vault exactly once', () async {
    final db = CountingDb();
    final d = _wired(db);
    addTearDown(d.dispose);
    await d.search('Yankee Stadium');
    expect(d.results, hasLength(30));
    expect(db.vaultReads, 1);
    expect(db.ruleReads, 30, reason: 'per-curb rule reads are unchanged; only the vault read is shared');
  });

  test('re-ranking after an arrival change is again one vault read, not 30', () async {
    final db = CountingDb();
    final d = _wired(db);
    addTearDown(d.dispose);
    await d.search('Yankee Stadium');
    expect(db.vaultReads, 1);
    d.arrival.setOffset(30);
    await pumpEventQueue(times: 50);
    expect(db.vaultReads, 2);
    expect(d.results, hasLength(30));
  });

  test('turning the likelihood layer on over 30 visible curbs reads the vault once', () async {
    final db = CountingDb();
    final d = _wired(db);
    addTearDown(d.dispose);
    d.setLayer(true);
    await pumpEventQueue(times: 50);
    expect(d.scores, hasLength(30));
    expect(db.vaultReads, 1);
  });

  test('a stale search is cancelled between waves and its results are dropped (latest wins)', () async {
    final db = CountingDb();
    final c = fakeSession(db: db);
    var firstEstimates = 0;
    final gate = Completer<void>();
    var calls = 0;
    final d = DiscoveryController(
      geo: GeoSearchClient(client: MockClient((r) async => http.Response(_geo, 200))),
      arrival: ArrivalPlan(),
      nowWall: () => wed(12),
      nearSegments: (lat, lng, r, n) async => [for (var i = 0; i < 30; i++) (segment: seg(id: 'S$i'), distanceM: 10.0 + i)],
      estimate: (s, at) async {
        final mine = ++calls;
        if (mine <= DiscoveryController.maxConcurrentEstimates) {
          firstEstimates++;
          await gate.future; // the first wave of the first search stalls here
        }
        return DiscoveryService(c).estimate(s, at);
      },
      garagesNear: (a, b) async => const [],
      visibleSegments: () => const [],
    );
    addTearDown(d.dispose);
    final first = d.search('Yankee one');
    await pumpEventQueue(times: 20);
    expect(firstEstimates, DiscoveryController.maxConcurrentEstimates);
    final second = d.search('Yankee two');
    gate.complete();
    await Future.wait([first, second]);
    await pumpEventQueue(times: 50);
    // First search: only its first wave ever ran (4). Second search: all 30. So 34 total, not 60.
    expect(calls, DiscoveryController.maxConcurrentEstimates + 30);
    expect(d.results, hasLength(30));
    expect(d.searching, isFalse);
  });

  test('estimates never exceed the concurrency bound', () async {
    var inFlight = 0, peak = 0;
    final d = DiscoveryController(
      geo: GeoSearchClient(client: MockClient((r) async => http.Response(_geo, 200))),
      arrival: ArrivalPlan(),
      nowWall: () => wed(12),
      nearSegments: (lat, lng, r, n) async => [for (var i = 0; i < 30; i++) (segment: seg(id: 'S$i'), distanceM: 10.0 + i)],
      estimate: (s, at) async {
        inFlight++;
        if (inFlight > peak) peak = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        inFlight--;
        return DiscoveryService(fakeSession()).estimate(s, at);
      },
      garagesNear: (a, b) async => const [],
      visibleSegments: () => const [],
    );
    addTearDown(d.dispose);
    await d.search('Yankee Stadium');
    expect(peak, lessThanOrEqualTo(DiscoveryController.maxConcurrentEstimates));
    expect(peak, greaterThan(1), reason: 'it is actually parallel');
    expect(d.results, hasLength(30));
  });

  group('boundedMap', () {
    test('keeps input order and respects the limit', () async {
      var inFlight = 0, peak = 0;
      final r = await boundedMap<int, int>([for (var i = 0; i < 10; i++) i], 3, (i) async {
        inFlight++;
        if (inFlight > peak) peak = inFlight;
        await Future<void>.delayed(Duration(milliseconds: 10 - i));
        inFlight--;
        return i * 2;
      });
      expect(r, [for (var i = 0; i < 10; i++) i * 2]);
      expect(peak, 3);
    });

    test('one failing item yields null and is reported; the rest complete', () async {
      final errs = <int>[];
      final r = await boundedMap<int, int>([1, 2, 3], 2, (i) async => i == 2 ? throw StateError('x') : i, onItemError: (i, e, s) => errs.add(i));
      expect(r, [1, null, 3]);
      expect(errs, [2]);
    });

    test('cancelled before a wave returns null and starts no further work', () async {
      var started = 0;
      var stop = false;
      final r = await boundedMap<int, int>([for (var i = 0; i < 10; i++) i], 2, (i) async {
        started++;
        stop = true;
        return i;
      }, cancelled: () => stop);
      expect(r, isNull);
      expect(started, 2);
    });
  });
}
