import 'dart:async';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/engine/wait_then_park.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers.dart';

CurbVerdict v(Verdict verdict, {List<Finding> findings = const [], Uncertainty? u, DateTime? grace}) => CurbVerdict(
      verdict: verdict,
      headline: '',
      findings: findings,
      governing: null,
      moveBy: null,
      graceUntil: grace,
      meterPlan: null,
      fits: true,
      usableFeet: 20,
      requiredFeet: 20,
      sweeperMythLocked: false,
      uncertainty: u,
    );

Finding hard({DateTime? starts, DateTime? ends}) => Finding(severity: FindingSeverity.hard, title: 't', detail: 'd', startsAt: starts, endsAt: ends);

void main() {
  final now = wed(10);

  group('WaitThenPark.candidate', () {
    test('an allowed curb has no wait', () {
      expect(WaitThenPark.candidate(v(Verdict.allowed), now), isNull);
    });
    test('a restriction that ends in 20 minutes is a candidate at its end', () {
      final end = now.add(const Duration(minutes: 20));
      expect(WaitThenPark.candidate(v(Verdict.forbidden, findings: [hard(starts: now.subtract(const Duration(hours: 1)), ends: end)]), now), end);
    });
    test('the latest of several active ends wins', () {
      final a = now.add(const Duration(minutes: 10)), b = now.add(const Duration(minutes: 40));
      expect(WaitThenPark.candidate(v(Verdict.forbidden, findings: [hard(ends: a), hard(ends: b)]), now), b);
    });
    test('a restriction with no end time makes no promise', () {
      expect(WaitThenPark.candidate(v(Verdict.forbidden, findings: [hard(ends: null)]), now), isNull);
    });
    test('longer than an hour is not offered', () {
      expect(WaitThenPark.candidate(v(Verdict.forbidden, findings: [hard(ends: now.add(const Duration(minutes: 61)))]), now), isNull);
    });
    test('a restriction that has not started yet is not a wait', () {
      expect(WaitThenPark.candidate(v(Verdict.forbidden, findings: [hard(starts: now.add(const Duration(minutes: 5)), ends: now.add(const Duration(minutes: 50)))]), now), isNull);
    });
    test('no hard findings means no candidate', () {
      expect(WaitThenPark.candidate(v(Verdict.restricted), now), isNull);
    });
  });

  group('WaitThenPark.confirm', () {
    final legalAt = now.add(const Duration(minutes: 12, seconds: 10));
    test('confirmed only when the re-check is allowed with no uncertainty', () {
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.allowed))!.minutes, 13);
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.restricted)), isNull);
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.forbidden)), isNull);
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.allowed, u: Uncertainty.noSignData)), isNull);
    });
    test('label reads in plain words', () {
      expect(WaitInfo(legalAt: legalAt, minutes: 13).label, 'legal in about 13 min');
      expect(WaitInfo(legalAt: legalAt, minutes: 1).label, 'legal in about 1 min');
      expect(WaitInfo(legalAt: DateTime.utc(2026, 1, 1, 9, 5), minutes: 1).clock, '09:05');
    });
  });

  group('WaitThenPark.overridesFresh', () {
    final real = DateTime.utc(2026, 12, 6, 15);
    bool f({bool server = true, DateTime? at, bool failed = false}) =>
        WaitThenPark.overridesFresh(fromServer: server, checkedAt: at, refreshFailed: failed, realNow: real);
    test('fresh only if from the server and last successfully checked within 30 minutes', () {
      expect(f(at: real.subtract(const Duration(minutes: 10))), isTrue);
      expect(f(at: real.subtract(const Duration(minutes: 31))), isFalse);
      expect(f(server: false, at: real), isFalse);
    });
    test('a never-checked or failed refresh is not fresh (a re-decoded cache must not look new)', () {
      expect(f(at: null), isFalse);
      expect(f(at: real, failed: true), isFalse);
    });
    test('a check time in the future is not trusted', () {
      expect(f(at: real.add(const Duration(minutes: 5))), isFalse);
    });
  });

  group('WaitThenPark.confirm back-to-back rules', () {
    final legalAt = now.add(const Duration(minutes: 12));
    test('a grace period after the re-check refuses', () {
      final g = v(Verdict.allowed, grace: legalAt.add(const Duration(minutes: 5)));
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: g), isNull);
    });
    test('a soft rule starting soon after the curb opens refuses', () {
      final soft = Finding(severity: FindingSeverity.soft, title: 't', detail: 'd', startsAt: legalAt.add(const Duration(minutes: 10)));
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.allowed, findings: [soft])), isNull);
    });
    test('a restriction in the later re-check refuses even when the first looked clear', () {
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.allowed), later: v(Verdict.restricted)), isNull);
    });
    test('a far-off soft notice does not block the claim', () {
      final soft = Finding(severity: FindingSeverity.soft, title: 't', detail: 'd', startsAt: legalAt.add(const Duration(hours: 5)));
      expect(WaitThenPark.confirm(legalAt: legalAt, now: now, after: v(Verdict.allowed, findings: [soft]), later: v(Verdict.allowed))!.minutes, 12);
    });
  });

  group('DiscoveryController waits', () {
    const geo = '{"features":[{"geometry":{"coordinates":[-73.9265,40.8288]},"properties":{"label":"YANKEE STADIUM, Bronx, NY, USA"}}]}';
    DiscoveryController make({required bool fresh, required DateTime legalAt, Verdict afterVerdict = Verdict.allowed}) {
      final plan = ArrivalPlan();
      return DiscoveryController(
        geo: GeoSearchClient(client: MockClient((r) async => http.Response(geo, 200))),
        arrival: plan,
        nowWall: () => now,
        overridesFresh: () => fresh,
        nearSegments: (lat, lng, r, n) async => [(segment: seg(id: 'W'), distanceM: 50.0)],
        estimate: (s, at) async {
          final blocked = at.isBefore(legalAt);
          final verdict = blocked ? v(Verdict.forbidden, findings: [hard(starts: now.subtract(const Duration(hours: 1)), ends: legalAt)]) : v(afterVerdict);
          return ArrivalEstimate(verdict: verdict, likelihood: SpotLikelihood(score: 50, label: SpotLikelihood.labelFor(50), reasons: const []), arrival: at);
        },
        garagesNear: (lat, lng) async => const [],
        visibleSegments: () => const [],
      );
    }

    test('fresh data and a confirmed re-check give a wait claim', () async {
      final d = make(fresh: true, legalAt: now.add(const Duration(minutes: 15)));
      await d.search('Yankee Stadium');
      expect(d.waits['W']!.minutes, 15);
      expect(d.waitResults.single.segment.segmentId, 'W');
    });
    test('changing the stay while a search is geocoding keeps that search', () async {
      final gate = Completer<void>();
      final plan = ArrivalPlan();
      final d = DiscoveryController(
        geo: GeoSearchClient(client: MockClient((r) async {
          await gate.future;
          return http.Response(geo, 200);
        })),
        arrival: plan,
        nowWall: () => now,
        nearSegments: (lat, lng, r, n) async => [(segment: seg(id: 'W'), distanceM: 50.0)],
        estimate: (s, at) async => ArrivalEstimate(verdict: v(Verdict.allowed), likelihood: SpotLikelihood(score: 50, label: SpotLikelihood.labelFor(50), reasons: const []), arrival: at),
        garagesNear: (lat, lng) async => const [],
        visibleSegments: () => const [],
      );
      final f = d.search('Yankee Stadium');
      await Future<void>.delayed(Duration.zero);
      d.setStay(const Duration(hours: 1));
      gate.complete();
      await f;
      expect(d.stay, const Duration(hours: 1));
      expect(d.results, isNotEmpty, reason: 'the new search must not be dropped');
    });
    test('stale alerts: no claim at all', () async {
      final d = make(fresh: false, legalAt: now.add(const Duration(minutes: 15)));
      await d.search('Yankee Stadium');
      expect(d.waits, isEmpty);
    });
    test('if the curb is still restricted just after the window, no claim', () async {
      final d = make(fresh: true, legalAt: now.add(const Duration(minutes: 15)), afterVerdict: Verdict.restricted);
      await d.search('Yankee Stadium');
      expect(d.waits, isEmpty);
    });
    test('only for "arriving now": a later arrival time makes no wait claim', () async {
      final d = make(fresh: true, legalAt: now.add(const Duration(minutes: 90)));
      d.arrival.setOffset(30);
      await d.search('Yankee Stadium');
      expect(d.waits, isEmpty);
    });
  });
}
