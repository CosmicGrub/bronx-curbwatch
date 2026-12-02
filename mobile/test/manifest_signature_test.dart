import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/manifest_signature.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _clone(Object? o) => (jsonDecode(jsonEncode(o)) as Map).cast<String, Object?>();

void main() {
  // Produced by the REAL Python signer: backend/tests/gen_manifest_vectors.py (test key only).
  final fx = jsonDecode(File('test/fixtures/manifest_vectors.json').readAsStringSync()) as Map<String, Object?>;
  final pub = fx['public_key'] as String;
  final otherPub = fx['other_public_key'] as String;
  final vectors = [for (final v in fx['vectors'] as List) (v as Map).cast<String, Object?>()];
  Map<String, Object?> signed(String name) => _clone(vectors.firstWhere((v) => v['name'] == name)['signed']);

  group('canonicalise matches Python json.dumps(sort_keys, separators, ensure_ascii)', () {
    for (final v in vectors) {
      test(v['name'] as String, () {
        final body = _clone(v['signed'])..remove('signature');
        expect(canonicalise(body), v['canonical']);
      });
    }
    test('astral keys sort by code point, floats are rejected', () {
      expect(canonicalise({'\u{1F600}': 1, '￿': 2}), '{"\\uffff":2,"\\ud83d\\ude00":1}');
      expect(() => canonicalise({'a': 1.5}), throwsFormatException);
    });
  });

  group('ManifestVerifier', () {
    final v = ManifestVerifier([pub]);

    test('every Python-signed vector verifies (incl. non-ASCII boro_name)', () async {
      for (final x in vectors) {
        await v.verify(_clone(x['signed']));
      }
    });

    Future<void> expectRejected(Map<String, Object?> m, {ManifestVerifier? verifier}) =>
        expectLater((verifier ?? v).verify(m), throwsA(isA<ManifestSignatureException>()));

    test('flipped sha256 fails', () async {
      final m = signed('plain');
      ((m['packs'] as List).first as Map)['sha256'] = 'ac' * 32;
      await expectRejected(m);
    });
    test('removed signature fails when a key is pinned', () async {
      await expectRejected(signed('plain')..remove('signature'));
    });
    test('wrong key fails (unknown key_id)', () async {
      await expectRejected(signed('plain'), verifier: ManifestVerifier([otherPub]));
    });
    test('alg rsa fails', () async {
      final m = signed('plain');
      (m['signature'] as Map)['alg'] = 'rsa';
      await expectRejected(m);
    });
    test('bad base64 and wrong length fail', () async {
      final m = signed('plain');
      (m['signature'] as Map)['value'] = '!!!not base64!!!';
      await expectRejected(m);
      final m2 = signed('plain');
      (m2['signature'] as Map)['value'] = base64.encode(List.filled(63, 1));
      await expectRejected(m2);
    });
    test('extra top-level field added after signing fails', () async {
      await expectRejected(signed('plain')..['extra'] = 'x');
    });
    test('non-ASCII vector tampered fails', () async {
      final m = signed('non_ascii');
      ((m['packs'] as List).first as Map)['boro_name'] = 'Bronx cafe';
      await expectRejected(m);
    });
    test('key rotation: any pinned key matches by key_id', () async {
      await ManifestVerifier([otherPub, pub]).verify(signed('plain'));
    });
    test('FAIL CLOSED: no key pinned rejects unsigned, foreign-signed and even correctly signed documents', () async {
      for (final keys in [const <String>[], ['', '  ']]) {
        final off = ManifestVerifier(keys);
        expect(off.enabled, isFalse);
        expect(off.allowsUnsigned, isFalse, reason: 'no CURBWATCH_ALLOW_UNSIGNED_DEV define in tests');
        await expectLater(off.verify(signed('plain')..remove('signature')), throwsA(isA<ManifestSignatureException>()));
        await expectLater(off.verify(signed('plain')), throwsA(isA<ManifestSignatureException>()));
      }
    });
    test('a foreign-signed document is rejected even when the dev flag is on and another key is pinned', () async {
      final v = ManifestVerifier([otherPub], allowUnsigned: true);
      await expectLater(v.verify(signed('plain')), throwsA(isA<ManifestSignatureException>()));
      await expectLater(v.verify(signed('plain')..remove('signature')), throwsA(isA<ManifestSignatureException>()));
    });
    test('dev override: skips verification only with the flag, no key, and not in release mode', () async {
      await ManifestVerifier(const [], allowUnsigned: true, releaseMode: false).verify(signed('plain')..remove('signature'));
      final inRelease = ManifestVerifier(const [], allowUnsigned: true, releaseMode: true);
      expect(inRelease.allowsUnsigned, isFalse);
      await expectLater(inRelease.verify(signed('plain')..remove('signature')), throwsA(isA<ManifestSignatureException>()));
    });
    test('an unusable pinned key is ignored (disables, never throws on construct)', () {
      expect(ManifestVerifier(['@@@', base64.encode([1, 2, 3])]).enabled, isFalse);
    });
  });

  group('CurbWatchApi.fetchManifest', () {
    // Fixed clock inside the fixture's validity window (valid_until 2026-12-01T15:10:00Z).
    CurbWatchApi api(String body, {bool pinned = true, bool devUnsigned = false, int status = 200}) => CurbWatchApi(
          baseUrl: 'https://api.example',
          client: MockClient((r) async => http.Response(body, status, headers: {'content-type': 'application/json'})),
          verifier: ManifestVerifier(pinned ? [pub] : const [], allowUnsigned: devUnsigned),
          now: () => DateTime.utc(2026, 12, 1, 15, 5),
        );
    // The plain vector's pack row needs the fields PackInfo reads: it has them.

    test('signed manifest yields packs', () async {
      final packs = await api(jsonEncode(signed('manifest_with_freshness'))).fetchManifest();
      expect(packs.single.boroCode, 'B');
      expect(packs.single.sha256, 'ef' * 32);
    });
    test('tampered manifest throws ManifestSignatureException and returns no packs', () async {
      final m = signed('manifest_with_freshness');
      ((m['packs'] as List).first as Map)['sha256'] = 'ff' * 32;
      await expectLater(api(jsonEncode(m)).fetchManifest(), throwsA(isA<ManifestSignatureException>()));
    });
    test('unsigned manifest is rejected when pinned and when no key is pinned (fail closed)', () async {
      final unsigned = jsonEncode(signed('plain')..remove('signature'));
      await expectLater(api(unsigned).fetchManifest(), throwsA(isA<ManifestSignatureException>()));
      await expectLater(api(unsigned, pinned: false).fetchManifest(), throwsA(isA<ManifestSignatureException>()));
    });
    test('foreign-signed manifest never yields packs', () async {
      final foreign = CurbWatchApi(
        baseUrl: 'https://api.example',
        client: MockClient((r) async => http.Response(jsonEncode(signed('manifest_with_freshness')), 200)),
        verifier: ManifestVerifier([otherPub]),
        now: () => DateTime.utc(2026, 12, 1, 15, 5),
      );
      await expectLater(foreign.fetchManifest(), throwsA(isA<ManifestSignatureException>()));
    });
    test('the dev define (debug builds only) lets an unsigned manifest through', () async {
      final unsigned = jsonEncode(signed('plain')..remove('signature'));
      expect((await api(unsigned, pinned: false, devUnsigned: true).fetchManifest()).length, 1);
    });
  });
}
