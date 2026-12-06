// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bronx_curbwatch/core/privacy/network_ledger.dart';
import 'package:bronx_curbwatch/features/settings/network_ledger_screen.dart';

void main() {
  late NetworkLedger ledger;
  setUp(() => ledger = NetworkLedger(clock: () => DateTime.utc(2026, 12, 2, 10, 17, 42)));

  LedgerClient clientFor(MockClient m) => LedgerClient(inner: m, ledger: ledger);

  test('a declared host is sent and logged with size, purpose and the minute, never the URL', () async {
    final c = clientFor(MockClient((r) async => http.Response('x' * 500, 200)));
    final r = await c.get(Uri.https('api.weather.gov', '/points/40.8,-73.9', {'secret': 'plate-ABC123'}));
    expect(r.statusCode, 200);
    final e = ledger.entries.single;
    expect(e.host, 'api.weather.gov');
    expect(e.purpose, contains('Weather'));
    expect(e.bytesIn, 500);
    expect(e.at, DateTime.utc(2026, 12, 2, 10, 17)); // seconds cut
    final dump = '${e.host}${e.purpose}${e.method}${e.errorType}';
    expect(dump.contains('plate'), isFalse);
    expect(dump.contains('40.8'), isFalse);
  });

  test('an undeclared host is refused before anything is sent, and the refusal is logged', () async {
    var sent = 0;
    final c = clientFor(MockClient((r) async {
      sent++;
      return http.Response('', 200);
    }));
    await expectLater(c.get(Uri.https('evil.example.com', '/x')), throwsA(isA<UndeclaredHostException>()));
    expect(sent, 0);
    expect(ledger.entries.single.blocked, isTrue);
  });

  test('plain http is refused even for a declared host', () async {
    final c = clientFor(MockClient((r) async => http.Response('', 200)));
    await expectLater(c.get(Uri.http('api.weather.gov', '/x')), throwsA(isA<UndeclaredHostException>()));
  });

  test('a look-alike host is not declared', () async {
    final c = clientFor(MockClient((r) async => http.Response('', 200)));
    for (final h in ['api.weather.gov.evil.com', 'evilapi.weather.gov', 'weather.gov']) {
      await expectLater(c.get(Uri.https(h, '/')), throwsA(isA<UndeclaredHostException>()), reason: h);
    }
  });

  test('a redirect to an undeclared host is refused at that hop', () async {
    final c = clientFor(MockClient((r) async => r.url.host == 'api.weather.gov' ? http.Response('', 302, headers: {'location': 'https://evil.example.com/x'}) : http.Response('bad', 200)));
    await expectLater(c.get(Uri.https('api.weather.gov', '/a')), throwsA(isA<UndeclaredHostException>()));
    expect(ledger.entries.any((e) => e.host == 'evil.example.com' && e.blocked), isTrue);
  });

  test('a redirect between declared hosts is followed and both hops are logged', () async {
    final c = clientFor(MockClient((r) async => r.url.host == 'api.weather.gov' ? http.Response('', 302, headers: {'location': 'https://data.cityofnewyork.us/y'}) : http.Response('ok', 200)));
    final r = await c.get(Uri.https('api.weather.gov', '/a'));
    expect(r.body, 'ok');
    expect(ledger.entries.map((e) => e.host), ['api.weather.gov', 'data.cityofnewyork.us']);
  });

  test('a non-default port on a declared host is refused', () async {
    final c = clientFor(MockClient((r) async => http.Response('', 200)));
    await expectLater(c.get(Uri.parse('https://api.weather.gov:8443/x')), throwsA(isA<UndeclaredHostException>()));
    final ok = await c.get(Uri.parse('https://api.weather.gov:443/x'));
    expect(ok.statusCode, 200);
  });

  test('a 307 on a POST resends the same body to the declared host', () async {
    String? seen;
    final c = clientFor(MockClient((r) async {
      if (r.url.host == 'api.weather.gov') return http.Response('', 307, headers: {'location': 'https://data.cityofnewyork.us/y'});
      seen = r.body;
      return http.Response('ok', 200);
    }));
    final r = await c.post(Uri.https('api.weather.gov', '/a'), body: 'payload');
    expect(r.body, 'ok');
    expect(seen, 'payload');
  });

  test('a 302 on a POST becomes a GET without the body', () async {
    String? method;
    String? seen;
    final c = clientFor(MockClient((r) async {
      if (r.url.host == 'api.weather.gov') return http.Response('', 302, headers: {'location': 'https://data.cityofnewyork.us/y'});
      method = r.method;
      seen = r.body;
      return http.Response('ok', 200);
    }));
    await c.post(Uri.https('api.weather.gov', '/a'), body: 'payload');
    expect(method, 'GET');
    expect(seen, '');
  });

  test('authorization and cookie headers are not carried to a different host', () async {
    Map<String, String>? h;
    final c = clientFor(MockClient((r) async {
      if (r.url.host == 'api.weather.gov') return http.Response('', 302, headers: {'location': 'https://data.cityofnewyork.us/y'});
      h = r.headers;
      return http.Response('ok', 200);
    }));
    await c.get(Uri.https('api.weather.gov', '/a'), headers: {'Authorization': 'x', 'Cookie': 'y', 'X-Install-Token': 't', 'Accept': 'z'});
    expect(h!.keys.map((k) => k.toLowerCase()), isNot(contains('x-install-token')));
    expect(h!.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
    expect(h!.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    expect(h!['Accept'] ?? h!['accept'], 'z');
  });

  test('a body read that is abandoned is still recorded', () async {
    final c = clientFor(MockClient.streaming((r, _) async => http.StreamedResponse(Stream.fromIterable([List.filled(10, 1), List.filled(10, 1)]), 200)));
    final res = await c.send(http.Request('GET', Uri.https('api.weather.gov', '/a')));
    final sub = res.stream.listen((_) {});
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(ledger.entries.where((e) => e.host == 'api.weather.gov'), isNotEmpty);
  });

  test('a transport failure is logged by type only and rethrown', () async {
    final c = clientFor(MockClient((r) async => throw const SocketException('secret detail 10.0.0.1')));
    await expectLater(c.get(Uri.https('api.weather.gov', '/a')), throwsA(isA<SocketException>()));
    final e = ledger.entries.single;
    expect(e.errorType, 'SocketException');
    expect(e.status, isNull);
  });

  test('allowHost accepts a bare hostname only', () {
    ledger.allowHost('api.example.org', 'pack service');
    ledger.allowHost('bad/host', 'x');
    ledger.allowHost('host:8080', 'x');
    ledger.allowHost('u@host', 'x');
    ledger.allowHost('', 'x');
    expect(ledger.purposeFor('api.example.org'), 'pack service');
    expect(ledger.purposeFor('bad/host'), isNull);
    expect(ledger.allDeclared.keys.toSet().difference(NetworkLedger.declaredHosts.keys.toSet()), {'api.example.org'});
  });

  test('the ring keeps only the newest entries and clear keeps declared hosts', () async {
    final small = NetworkLedger(capacity: 5, clock: () => DateTime.utc(2026, 1, 1));
    final c = LedgerClient(inner: MockClient((r) async => http.Response('', 200)), ledger: small);
    for (var i = 0; i < 12; i++) {
      await c.get(Uri.https('api.weather.gov', '/$i'));
    }
    expect(small.entries.length, 5);
    small.allowHost('api.example.org', 'x');
    small.clear();
    expect(small.entries, isEmpty);
    expect(small.purposeFor('api.example.org'), 'x');
  });

  test('declared hosts are all in the documented exceptions register or are first-party data hosts', () {
    final reg = File('../tools/audit/host_exceptions.txt').readAsStringSync();
    for (final h in NetworkLedger.outOfBand.keys) {
      expect(reg.contains(h), isTrue, reason: '$h must be documented');
    }
    for (final h in NetworkLedger.declaredHosts.keys) {
      expect(h.contains('/') || h.contains(':'), isFalse);
    }
  });

  group('guard: no code outside the ledger makes its own network client', () {
    test('no http.Client(), HttpClient(), top-level http.get/post or IOClient in lib/', () {
      final bad = <String>[];
      final pat = RegExp(r'http\.Client\(\)|\bHttpClient\(|\bIOClient\(|\bhttp\.(get|post|put|head|delete|patch|read|readBytes)\(');
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('privacy/network_ledger.dart')) continue;
        final lines = const LineSplitter().convert(f.readAsStringSync());
        for (var i = 0; i < lines.length; i++) {
          final l = lines[i].trimLeft();
          if (l.startsWith('//')) continue;
          if (pat.hasMatch(l)) bad.add('${f.path}:${i + 1}');
        }
      }
      expect(bad, isEmpty, reason: 'route all network use through LedgerClient: $bad');
    });
  });

  group('screen', () {
    testWidgets('shows declared hosts, the out-of-band map host, and no blocked attempts when clean', (t) async {
      await t.pumpWidget(MaterialApp(home: NetworkLedgerScreen(ledger: ledger)));
      expect(find.byKey(const ValueKey('declared-api.weather.gov')), findsOneWidget);
      expect(find.byKey(const ValueKey('oob-tiles.openfreemap.org')), findsOneWidget);
      expect(find.byKey(const ValueKey('no-blocked')), findsOneWidget);
      expect(find.byKey(const ValueKey('no-entries')), findsOneWidget);
    });
    testWidgets('lists a request and a blocked attempt, and Clear empties the list', (t) async {
      final c = clientFor(MockClient((r) async => http.Response('hello', 200)));
      await t.runAsync(() async {
        await c.get(Uri.https('api.weather.gov', '/a'));
        try {
          await c.get(Uri.https('evil.example.com', '/'));
        } on UndeclaredHostException {
          // expected
        }
      });
      await t.pumpWidget(MaterialApp(home: NetworkLedgerScreen(ledger: ledger)));
      expect(find.textContaining('evil.example.com'), findsWidgets);
      expect(find.byKey(const ValueKey('no-blocked')), findsNothing);
      await t.scrollUntilVisible(find.byKey(const ValueKey('ledger-clear')), 300);
      await t.tap(find.byKey(const ValueKey('ledger-clear')));
      await t.pump();
      expect(find.byKey(const ValueKey('no-entries')), findsOneWidget);
    });
  });
}
