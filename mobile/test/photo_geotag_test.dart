import 'dart:async';

import 'package:bronx_curbwatch/core/location/positioning_fusion_engine.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/vault/photo_geotag.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

FusedFix fix({double acc = 12, bool ambiguous = false, CurbSegment? segment, double lat = 40.8448, double lng = -73.8648}) => FusedFix(
    lat: lat, lng: lng, accuracyM: acc, segment: segment, segmentDistanceM: 4, method: FixMethod.gpsOnly, confidence: 0.9,
    ambiguous: ambiguous, anchor: null, candidates: const []);

void main() {
  final t = DateTime.utc(2026, 12, 1, 14);
  const g = PhotoGeotagger();

  group('PhotoGeotagger.capture', () {
    test('an accurate, unambiguous fix records the place, the block and the street', () async {
      final s = seg(id: 'S9');
      final tag = (await g.capture(() async => fix(segment: s), now: () => t))!;
      expect(tag.segmentId, 'S9');
      expect(tag.street, s.street);
      expect(tag.lat, 40.8448);
      expect(tag.at, t);
    });

    test('an ambiguous side keeps the street but not the block', () async {
      final tag = (await g.capture(() async => fix(segment: seg(id: 'S9'), ambiguous: true), now: () => t))!;
      expect(tag.segmentId, isNull);
      expect(tag.street, isNotNull);
    });

    test('a 40 m fix names the street but not the block (it could be the opposite curb)', () async {
      final tag = (await g.capture(() async => fix(acc: 40, segment: seg(id: 'S9')), now: () => t))!;
      expect(tag.segmentId, isNull);
      expect(tag.street, isNotNull);
    });

    test('a rough fix (80 m) keeps the coordinates only, with no block or street', () async {
      final tag = (await g.capture(() async => fix(acc: 80, segment: seg(id: 'S9')), now: () => t))!;
      expect(tag.segmentId, isNull);
      expect(tag.street, isNull);
      expect(tag.label, contains('rough'));
    });

    test('a fix worse than 150 m is dropped: a wrong pin is worse than none', () async {
      expect(await g.capture(() async => fix(acc: 400)), isNull);
    });

    test('no fix, a thrown error, or a slow GPS all give null and never block saving', () async {
      expect(await g.capture(() async => null), isNull);
      expect(await g.capture(() async => throw StateError('no permission')), isNull);
      final slow = PhotoGeotagger(timeout: const Duration(milliseconds: 20));
      expect(await slow.capture(() => Completer<FusedFix?>().future), isNull);
    });

    test('non-finite values are rejected', () async {
      expect(await g.capture(() async => fix(lat: double.nan)), isNull);
      expect(await g.capture(() async => fix(acc: double.infinity)), isNull);
    });
  });

  group('PhotoGeotag storage', () {
    test('round trips through the vault entry JSON and reads back from a VaultEntry', () async {
      final tag = (await g.capture(() async => fix(segment: seg(id: 'S9')), now: () => t))!;
      final e = VaultEntry(id: 'v1', kind: VaultKind.paperSign, capturedAt: t, rawText: '', data: {'geo': tag.toJson()});
      final back = PhotoGeotag.of(e)!;
      expect(back.segmentId, 'S9');
      expect(back.lat, tag.lat);
      expect(back.at, t);
    });

    test('old entries and malformed data are "no geotag", never an error', () {
      expect(PhotoGeotag.tryParse(null), isNull);
      expect(PhotoGeotag.tryParse('x'), isNull);
      expect(PhotoGeotag.tryParse({'lat': 40.8, 'lng': -73.8}), isNull);
      expect(PhotoGeotag.tryParse({'lat': 95, 'lng': 0, 'acc_m': 5, 'at': '2026-12-01T14:00:00Z'}), isNull);
      expect(PhotoGeotag.tryParse({'lat': 40.8, 'lng': -73.8, 'acc_m': 5, 'at': 'bad'}), isNull);
    });

    test('labels: street when known, rounded coordinates otherwise', () {
      expect(PhotoGeotag(lat: 40.8, lng: -73.8, accuracyM: 10, at: t, street: 'WEBSTER AVE').label, 'Taken near WEBSTER AVE');
      expect(PhotoGeotag(lat: 40.84481, lng: -73.86481, accuracyM: 10, at: t).label, 'Taken at 40.8448, -73.8648');
    });
  });

  group('geotagPhotos setting', () {
    test('defaults on, survives JSON, resets with the Privacy section', () {
      expect(const AppSettings().geotagPhotos, isTrue);
      expect(AppSettings.parse(const {}).settings.geotagPhotos, isTrue);
      final off = const AppSettings(geotagPhotos: false);
      expect(AppSettings.parse(off.toJson()).settings.geotagPhotos, isFalse);
      expect(off.resetFields(AppSettings.fieldsBySection[SettingsSection.privacy]!).geotagPhotos, isTrue);
    });
  });
}
