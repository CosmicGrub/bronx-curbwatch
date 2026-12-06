import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:bronx_curbwatch/core/sync/manifest_signature.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class Clock {
  DateTime t = DateTime.utc(2026, 12, 1, 12);
  DateTime call() => t;
  void advance(int s) => t = t.add(Duration(seconds: s));
}

http.Response _r(int s, {String body = '{}', Map<String, String> h = const {}}) => http.Response(body, s, headers: h);

CurbWatchApi _api(Clock c, Future<http.Response> Function(http.Request) h, {Duration cap = const Duration(minutes: 10)}) =>
    CurbWatchApi(baseUrl: 'https://api.example', client: MockClient(h), now: c.call, verifier: ManifestVerifier(const [], allowUnsigned: true), downloadCap: cap, retryJitter: 0);

void main() {
  group('Retry-After parsing', () {
    test('header seconds, JSON fallback, default 60, clamped 1..600', () {
      expect(CurbWatchApi.parseRetryAfter({'retry-after': '12'}, null).inSeconds, 12);
      expect(CurbWatchApi.parseRetryAfter({}, '{"retry_after_seconds": 7}').inSeconds, 7);
      expect(CurbWatchApi.parseRetryAfter({}, 'oops').inSeconds, 60);
      expect(CurbWatchApi.parseRetryAfter({'retry-after': '0'}, null).inSeconds, 1);
      expect(CurbWatchApi.parseRetryAfter({'retry-after': '99999'}, null).inSeconds, 600);
      expect(CurbWatchApi.parseRetryAfter({'retry-after': 'Wed, 21 Oct 2026 07:28:00 GMT'}, '{"retry_after_seconds": 5}').inSeconds, 5);
    });
  });

  group('429 handling on GET endpoints', () {
    test('throws RateLimitedException, then blocks that endpoint without a request until Retry-After passes', () async {
      final c = Clock();
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return calls == 1 ? _r(429, h: {'retry-after': '30'}) : _r(200, body: '{"ok":1}');
      });
      await expectLater(api.fetchOverridesJson(), throwsA(isA<RateLimitedException>().having((e) => e.retryAfter.inSeconds, 'secs', 30)));
      expect(calls, 1);
      for (var i = 0; i < 5; i++) {
        await expectLater(api.fetchOverridesJson(), throwsA(isA<RateLimitedException>()));
      }
      expect(calls, 1, reason: 'no retry storm while blocked');
      c.advance(31);
      expect(await api.fetchOverridesJson(), {'ok': 1});
      expect(calls, 2);
    });

    test('blocks are per endpoint: manifest 429 does not block overrides', () async {
      final c = Clock();
      final api = _api(c, (req) async => req.url.path.contains('manifest') ? _r(429, h: {'retry-after': '60'}) : _r(200, body: '{"a":1}'));
      await expectLater(api.fetchManifest(), throwsA(isA<RateLimitedException>()));
      expect(await api.fetchOverridesJson(), {'a': 1});
    });

    test('reportsFor / recentDepartures return empty without a request while blocked', () async {
      final c = Clock();
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return _r(429, body: '{"retry_after_seconds": 20}');
      });
      expect(await api.reportsFor('S1'), isEmpty);
      expect(await api.reportsFor('S1'), isEmpty);
      expect(await api.recentDepartures('S1'), isNull);
      expect(await api.recentDepartures('S1'), isNull);
      expect(calls, 2, reason: 'one per endpoint group, then blocked');
    });

    test('other 4xx is permanent (PermanentHttpException) and sets no block', () async {
      final c = Clock();
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return _r(413);
      });
      await expectLater(api.fetchDelta('B', c.t), throwsA(isA<PermanentHttpException>().having((e) => e.status, 'status', 413)));
      await expectLater(api.fetchDelta('B', c.t), throwsA(isA<PermanentHttpException>()));
      expect(calls, 2, reason: 'not blocked, but nothing retries it automatically');
    });
  });

  group('writes', () {
    test('postDeparture on 429 drops the ping and sends no more until the window passes', () async {
      final c = Clock();
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return _r(429, h: {'retry-after': '45'});
      });
      await api.postDeparture('S1');
      await api.postDeparture('S2');
      await api.postDeparture('S3');
      expect(calls, 1);
      c.advance(46);
      await api.postDeparture('S4');
      expect(calls, 2);
    });

    test('postReport distinguishes daily limit from per-IP rate limit', () async {
      final c = Clock();
      var daily = true;
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return daily ? _r(429, body: '{"detail":"daily report limit reached"}') : _r(429, body: '{"detail":"rate limit exceeded","retry_after_seconds":15}', h: {'retry-after': '15'});
      });
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      expect(calls, 1);
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      expect(calls, 1, reason: 'daily cap blocks locally until the next UTC day');
      daily = false;
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      c.t = DateTime.utc(2026, 12, 2, 0, 0, 1);
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'slow_down');
      final n = calls;
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'slow_down');
      expect(calls, n, reason: 'blocked locally, no request');
      c.advance(16);
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'slow_down');
      expect(calls, n + 1);
    });

    test('postReport: 202 accepted; other 4xx returns null and is not retried', () async {
      final c = Clock();
      var status = 202;
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return _r(status);
      });
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'accepted');
      status = 422;
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), isNull);
      expect(calls, 2);
    });
  });

  group('unified 429 handling (pulse and reports go through _check)', () {
    test('every pulse/report endpoint honours 429 + Retry-After once, then stays blocked locally', () async {
      final c = Clock();
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        return _r(429, h: {'retry-after': '30'});
      });
      expect(await api.recentDepartures('S1'), isNull);
      expect(calls, 1);
      await api.postDeparture('S1');
      expect(await api.recentDepartures('S1'), isNull);
      expect(calls, 1, reason: 'pulse group blocked by the first 429');
      expect(await api.reportsFor('S1'), isEmpty);
      expect(calls, 2);
      expect(await api.reportsFor('S1'), isEmpty);
      expect(calls, 2);
      expect(api.blockedFor('pulse').inSeconds, inInclusiveRange(29, 30));
      c.advance(31);
      await api.postDeparture('S1');
      expect(calls, 3);
    });

    test('status table: success parses, other 4xx/5xx give the documented fallback and never block', () async {
      final c = Clock();
      var status = 200;
      var calls = 0;
      final api = _api(c, (req) async {
        calls++;
        if (status == 200) return _r(200, body: req.url.path.contains('pulse') ? '{"departures":3}' : '{"confirmed":[{"kind":"sign_missing","count":2}]}');
        return _r(status);
      });
      expect(await api.recentDepartures('S1'), 3);
      expect((await api.reportsFor('S1')).single.count, 2);
      for (final s in [400, 404, 413, 500, 503]) {
        status = s;
        expect(await api.recentDepartures('S1'), isNull, reason: '$s');
        expect(await api.reportsFor('S1'), isEmpty, reason: '$s');
        expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), isNull, reason: '$s');
        await api.postDeparture('S1');
      }
      expect(api.blockedFor('pulse'), Duration.zero);
      expect(api.blockedFor('reports'), Duration.zero);
      expect(calls, 2 + 5 * 4);
      status = 204;
      await api.postDeparture('S1');
    });

    test('jitter stretches the wait by at most 20% and is applied to the block window', () async {
      final c = Clock();
      final api = CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async => _r(429, h: {'retry-after': '100'})),
          now: c.call,
          verifier: ManifestVerifier(const [], allowUnsigned: true),
          random: _FixedRandom(0.5));
      await api.postDeparture('S1');
      expect(api.blockedFor('pulse').inSeconds, inInclusiveRange(109, 110)); // 100 s + 50% of 20%
      final max = CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async => _r(429, h: {'retry-after': '100'})),
          now: c.call,
          verifier: ManifestVerifier(const [], allowUnsigned: true),
          random: _FixedRandom(0.999999));
      await max.postDeparture('S1');
      expect(max.blockedFor('pulse').inSeconds, lessThanOrEqualTo(120));
    });

    test('daily report cap is persisted across a restart and clears at the next UTC midnight', () async {
      final c = Clock();
      final store = _MemCapStore();
      var calls = 0;
      CurbWatchApi make() => CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async {
            calls++;
            return _r(429, body: '{"detail":"daily report limit reached"}');
          }),
          now: c.call,
          verifier: ManifestVerifier(const [], allowUnsigned: true),
          capStore: store,
          retryJitter: 0);
      expect(await make().postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      await Future<void>.delayed(Duration.zero);
      expect(store.data['reports'], DateTime.utc(2026, 12, 2).millisecondsSinceEpoch);
      expect(calls, 1);
      final relaunched = make(); // new process, same store
      expect(await relaunched.postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      expect(await relaunched.reportsFor('S1'), isEmpty);
      expect(calls, 1, reason: 'no request after restart while the daily cap holds');
      c.t = DateTime.utc(2026, 12, 2, 0, 0, 5);
      expect(await make().postReport('S1', 'rule_wrong', 'abcdefgh'), 'limited');
      expect(calls, 2, reason: 'a new day sends one request again');
    });

    test('a broken cap store never breaks reporting', () async {
      final c = Clock();
      final api = CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async => _r(202)),
          now: c.call,
          verifier: ManifestVerifier(const [], allowUnsigned: true),
          capStore: _MemCapStore(fail: true));
      expect(await api.postReport('S1', 'rule_wrong', 'abcdefgh'), 'accepted');
    });
  });

  group('downloadPack', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('dl'));
    tearDown(() => dir.deleteSync(recursive: true));
    PackInfo info(List<int> data) => PackInfo(
        boroCode: 'B', boroName: 'Bronx', bytes: data.length, sha256: hash.sha256.convert(data).toString(), downloadPath: '/x', builtAt: null);

    CurbWatchApi streaming(Stream<List<int>> Function() body, {int status = 200, Duration cap = const Duration(minutes: 10), Map<String, String> h = const {}}) {
      final c = Clock();
      return CurbWatchApi(
        baseUrl: 'https://api.example',
        client: _Streaming(status, body, h),
        now: c.call,
        verifier: ManifestVerifier(const [], allowUnsigned: true),
        downloadCap: cap,
        retryJitter: 0,
      );
    }

    test('good download verifies and keeps the file', () async {
      final data = utf8.encode('pack-bytes' * 100);
      final f = File('${dir.path}/p.db');
      final out = await streaming(() => Stream.value(data)).downloadPack(info(data), f);
      expect(out.existsSync(), isTrue);
    });

    test('a server sending more than the declared size is cut off and nothing is kept', () async {
      final declared = utf8.encode('x' * 100);
      final f = File('${dir.path}/big.db');
      final big = Stream<List<int>>.fromIterable([for (var i = 0; i < 5; i++) utf8.encode('x' * 100)]);
      await expectLater(streaming(() => big).downloadPack(info(declared), f), throwsA(isA<PackIntegrityException>()));
      expect(f.existsSync(), isFalse);
    });

    test('a borough code that is not one of the five letters never reaches the URL', () async {
      final data = utf8.encode('abc');
      final bad = PackInfo(boroCode: '../x', boroName: 'X', bytes: data.length, sha256: hash.sha256.convert(data).toString(), downloadPath: '/x', builtAt: null);
      await expectLater(streaming(() => Stream.value(data)).downloadPack(bad, File('${dir.path}/b.db')), throwsA(isA<PackIntegrityException>()));
    });

    test('non-200 deletes a stale partial target', () async {
      final f = File('${dir.path}/p.db')..writeAsStringSync('partial');
      await expectLater(streaming(() => const Stream.empty(), status: 500).downloadPack(info([1]), f), throwsA(isA<HttpException>()));
      expect(f.existsSync(), isFalse);
    });

    test('429 on download throws RateLimitedException and deletes the target', () async {
      final f = File('${dir.path}/p.db')..writeAsStringSync('partial');
      await expectLater(
          streaming(() => Stream.value(utf8.encode('{"retry_after_seconds": 9}')), status: 429).downloadPack(info([1]), f),
          throwsA(isA<RateLimitedException>().having((e) => e.retryAfter.inSeconds, 'secs', 9)));
      expect(f.existsSync(), isFalse);
    });

    test('total-time cap aborts a slow trickle and deletes the partial file', () async {
      final data = List.filled(10, 7);
      Stream<List<int>> trickle() async* {
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          yield [7];
        }
      }

      final f = File('${dir.path}/p.db');
      await expectLater(streaming(trickle, cap: const Duration(milliseconds: 80)).downloadPack(info(data), f), throwsA(isA<TimeoutException>()));
      expect(f.existsSync(), isFalse);
    });

    test('stream error mid-download deletes the partial file', () async {
      Stream<List<int>> broken() async* {
        yield [1, 2, 3];
        throw const SocketException('reset');
      }

      final f = File('${dir.path}/p.db');
      await expectLater(streaming(broken).downloadPack(info([1, 2, 3, 4]), f), throwsA(isA<SocketException>()));
      expect(f.existsSync(), isFalse);
    });

    test('size and hash mismatches delete the file', () async {
      final data = utf8.encode('abc');
      final f = File('${dir.path}/p.db');
      await expectLater(streaming(() => Stream.value(data)).downloadPack(info([1, 2]), f), throwsA(isA<PackIntegrityException>()));
      expect(f.existsSync(), isFalse);
      final wrongHash = PackInfo(boroCode: 'B', boroName: 'Bronx', bytes: 3, sha256: '00' * 32, downloadPath: '/x', builtAt: null);
      await expectLater(streaming(() => Stream.value(data)).downloadPack(wrongHash, f), throwsA(isA<PackIntegrityException>()));
      expect(f.existsSync(), isFalse);
    });
  });

  group('GeoSearchClient 429', () {
    test('429 gives a distinct slow-down message and a cooldown with no request, then recovers', () async {
      final c = Clock();
      var calls = 0;
      final client = GeoSearchClient(
        now: c.call,
        client: MockClient((r) async {
          calls++;
          return calls == 1 ? _r(429) : _r(200, body: '{"features":[]}');
        }),
      );
      final first = await client.search('Yankee Stadium');
      expect(first.error, GeoSearchError.rateLimited);
      expect(first.message, contains('Slow down'));
      expect(first.message, isNot(contains('unavailable')));
      for (var i = 0; i < 3; i++) {
        expect((await client.search('Yankee Stadium')).error, GeoSearchError.rateLimited);
      }
      expect(calls, 1);
      c.advance(11);
      expect((await client.search('Yankee Stadium')).ok, isTrue);
      expect(calls, 2);
    });
  });
}

class _FixedRandom implements Random {
  _FixedRandom(this.v);
  final double v;
  @override
  double nextDouble() => v;
  @override
  bool nextBool() => v > 0.5;
  @override
  int nextInt(int max) => (v * max).floor();
}

class _MemCapStore implements DailyCapStore {
  _MemCapStore({this.fail = false});
  final bool fail;
  final Map<String, int> data = {};
  @override
  Future<Map<String, int>> load() async => fail ? throw StateError('load') : Map.of(data);
  @override
  Future<void> save(Map<String, int> m) async {
    if (fail) throw StateError('save');
    data
      ..clear()
      ..addAll(m);
  }
}

class _Streaming extends http.BaseClient {
  _Streaming(this.status, this.body, this.headers);
  final int status;
  final Stream<List<int>> Function() body;
  final Map<String, String> headers;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async => http.StreamedResponse(body(), status, headers: headers);
}
