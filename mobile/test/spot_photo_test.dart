import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/vault/photo_geotag.dart';
import 'package:bronx_curbwatch/core/vault/spot_photo.dart';
import 'package:flutter_test/flutter_test.dart';

VaultEntry _e(String id, VaultKind k, String? sid, DateTime at) =>
    VaultEntry(id: id, kind: k, capturedAt: at, rawText: '', data: {if (sid != null) 'sessionId': sid});

void main() {
  final t0 = DateTime.utc(2026, 12, 1, 12);
  test('a new vault kind round-trips through a database row', () {
    final e = _e('a', VaultKind.spotPhoto, 's1', t0);
    final back = VaultEntry.fromRow(e.toRow());
    expect(back.kind, VaultKind.spotPhoto);
    expect(back.data['sessionId'], 's1');
  });
  test('latestFor picks the newest photo of that session only', () {
    final l = [
      _e('old', VaultKind.spotPhoto, 's1', t0),
      _e('new', VaultKind.spotPhoto, 's1', t0.add(const Duration(minutes: 5))),
      _e('other', VaultKind.spotPhoto, 's2', t0.add(const Duration(hours: 1))),
      _e('sign', VaultKind.paperSign, 's1', t0.add(const Duration(hours: 2))),
    ];
    expect(SpotPhotos.latestFor(l, 's1')?.id, 'new');
    expect(SpotPhotos.latestFor(l, 's2')?.id, 'other');
    expect(SpotPhotos.latestFor(l, 's3'), isNull);
    expect(SpotPhotos.latestFor(l, null), isNull);
    expect(SpotPhotos.latestFor(const [], 's1'), isNull);
  });
  test('dataFor links the session and adds the place only when there is a tag', () {
    expect(SpotPhotos.dataFor('s1', null), {'sessionId': 's1'});
    final tag = PhotoGeotag(lat: 40.85, lng: -73.86, accuracyM: 8, at: t0, street: 'Main St');
    final d = SpotPhotos.dataFor('s1', tag);
    expect(d['sessionId'], 's1');
    expect(PhotoGeotag.tryParse(d['geo'])?.street, 'Main St');
  });
}
