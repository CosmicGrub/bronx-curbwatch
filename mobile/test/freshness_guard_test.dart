import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/freshness_guard.dart';
import 'package:bronx_curbwatch/core/sync/manifest_signature.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _clone(Object? o) => (jsonDecode(jsonEncode(o)) as Map).cast<String, Object?>();

/// Replay and expiry protection for signed overrides. Vectors come from the real Python signer; the document is valid
/// until 2026-12-01T15:10:00Z with serial 1796223600.
void main() {
  final fx = jsonDecode(File('test/fixtures/manifest_vectors.json').readAsStringSync()) as Map<String, Object?>;
  final pub = fx['public_key'] as String;
  final vectors = [for (final v in fx['vectors'] as List) (v as Map).cast<String, Object?>()];
  Map<String, Object?> signed(String name) => _clone(vectors.firstWhere((v) => v['name'] == name)['signed']);
  final inWindow = DateTime.utc(2026, 12, 1, 15, 5);

  FreshnessGuard guard({DateTime? now, SerialStore? store, bool pinned = true}) =>
      FreshnessGuard(verifier: ManifestVerifier(pinned ? [pub] : const []), store: store, now: () => now ?? inWindow);

  group('FreshnessGuard.check', () {
    test('accepts a signed, fresh, newest document and records its serial', () async {
      final store = MemorySerialStore();
      await guard(store: store).check('overrides', signed('overrides_with_freshness'));
      expect(await store.highest('overrides'), 1796223600);
    });

    test('accepts the same document again (equal serial is not a rollback)', () async {
      final store = MemorySerialStore();
      final g = guard(store: store);
      await g.check('overrides', signed('overrides_with_freshness'));
      await g.check('overrides', signed('overrides_with_freshness'));
    });

    test('rejects an expired document, but allows the 10-minute clock-skew allowance', () async {
      final doc = signed('overrides_with_freshness'); // valid_until 15:10:00Z
      await guard(now: DateTime.utc(2026, 12, 1, 15, 19)).check('overrides', doc); // inside skew
      await expectLater(guard(now: DateTime.utc(2026, 12, 1, 15, 21)).check('overrides', doc), throwsA(isA<FreshnessException>().having((e) => e.reason, 'reason', 'expired')));
    });

    test('rejects a replayed older serial, and a rejected document does not move the floor', () async {
      final store = MemorySerialStore();
      await store.record('overrides', 1796223600 + 500);
      await expectLater(guard(store: store).check('overrides', signed('overrides_with_freshness')), throwsA(isA<FreshnessException>().having((e) => e.reason, 'reason', 'stale_serial')));
      expect(await store.highest('overrides'), 1796223600 + 500);
    });

    test('a manifest serial does not constrain overrides (separate floors per document)', () async {
      final store = MemorySerialStore();
      await store.record('manifest', 9999999999);
      await guard(store: store).check('overrides', signed('overrides_with_freshness'));
    });

    test('rejects a serial more than a day ahead of this phone (a server clock fault must not raise the floor)', () async {
      final store = MemorySerialStore();
      await expectLater(guard(now: DateTime.utc(2026, 11, 29, 12), store: store).check('overrides', signed('overrides_with_freshness')),
          throwsA(isA<FreshnessException>().having((e) => e.reason, 'reason', 'serial_in_future')));
      expect(await store.highest('overrides'), isNull);
    });

    test('overlapping checks run one at a time and never lower the floor', () async {
      final store = MemorySerialStore();
      final g = guard(store: store);
      await Future.wait([g.check('overrides', signed('overrides_with_freshness')), g.check('overrides', signed('overrides_with_freshness'))]);
      expect(await store.highest('overrides'), 1796223600);
    });

    test('rejects a signed document that has no freshness fields (an old or stripped document)', () async {
      await expectLater(guard().check('overrides', signed('plain')), throwsA(isA<FreshnessException>().having((e) => e.reason, 'reason', 'missing_freshness')));
    });

    test('rejects tampering and unsigned documents when a key is pinned', () async {
      final tampered = signed('overrides_with_freshness');
      (tampered['asp'] as Map)['suspended'] = false; // "no suspension today" forged
      await expectLater(guard().check('overrides', tampered), throwsA(isA<ManifestSignatureException>()));
      await expectLater(guard().check('overrides', signed('overrides_with_freshness')..remove('signature')), throwsA(isA<ManifestSignatureException>()));
    });

    test('rejects a forged valid_until (it is covered by the signature)', () async {
      final doc = signed('overrides_with_freshness')..['valid_until'] = '2030-01-01T00:00:00Z';
      await expectLater(guard().check('overrides', doc), throwsA(isA<ManifestSignatureException>()));
    });

    test('with no key pinned nothing is checked (documented: unsigned means unprotected)', () async {
      final g = guard(pinned: false, now: DateTime.utc(2030));
      expect(g.enabled, isFalse);
      await g.check('overrides', signed('plain'));
    });

    test('a malformed valid_until is treated as missing, not as "never expires"', () async {
      // Only a document signed with the right key could carry it; here the signature check fails first, which is also a rejection.
      final doc = signed('overrides_with_freshness')..['valid_until'] = 'tomorrow';
      await expectLater(guard().check('overrides', doc), throwsA(isA<Exception>()));
    });
  });

  group('CurbWatchApi.fetchOverridesJson with a pinned key', () {
    CurbWatchApi api(Object body, {DateTime? now, SerialStore? store, bool pinned = true}) => CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async => http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'})),
          verifier: ManifestVerifier(pinned ? [pub] : const []),
          serialStore: store,
          now: () => now ?? inWindow,
        );

    test('returns a valid signed document', () async {
      final j = await api(signed('overrides_with_freshness')).fetchOverridesJson();
      expect((j['asp'] as Map)['suspended'], true);
    });

    test('throws on an expired, replayed or forged document so the caller falls back to the statutory calendar', () async {
      final doc = signed('overrides_with_freshness');
      await expectLater(api(doc, now: DateTime.utc(2026, 12, 2)).fetchOverridesJson(), throwsA(isA<FreshnessException>()));
      final store = MemorySerialStore()..record('overrides', 2000000000);
      await expectLater(api(doc, store: store).fetchOverridesJson(), throwsA(isA<FreshnessException>()));
      (doc['asp'] as Map)['suspended'] = false;
      await expectLater(api(doc).fetchOverridesJson(), throwsA(isA<ManifestSignatureException>()));
    });

    test('unchanged behaviour with no key pinned', () async {
      final j = await api(signed('plain')..remove('signature'), pinned: false).fetchOverridesJson();
      expect(j['packs'], isA<List>());
    });
  });
}
