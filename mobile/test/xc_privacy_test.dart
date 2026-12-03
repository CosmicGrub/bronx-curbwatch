// ignore_for_file: deprecated_member_use
// Team X-D regression tests: photo file lifecycle, export streaming and names, temp-file wipe patterns, widget lifecycle guard.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/privacy/data_export.dart';
import 'package:bronx_curbwatch/core/privacy/data_wipe.dart';
import 'package:bronx_curbwatch/core/privacy/photo_vault.dart';
import 'package:bronx_curbwatch/core/privacy/privacy_source.dart';
import 'package:bronx_curbwatch/core/privacy/temp_exports.dart';
import 'package:flutter_test/flutter_test.dart';

class _Keys implements PhotoKeyProvider {
  List<int>? k;
  @override
  Future<List<int>?> key({required bool create}) async {
    await Future<void>.delayed(const Duration(milliseconds: 2)); // lets concurrent callers interleave
    if (k == null && create) k = List<int>.generate(32, (i) => i * 3 & 0xFF);
    return k;
  }

  @override
  Future<void> destroy() async => k = null;
}

class _Source implements PrivacySource {
  _Source(this.entries);
  final List<VaultEntry> entries;
  @override
  Future<List<VaultEntry>> vault() async => entries;
  @override
  Future<List<ParkingSession>> sessions() async => const [];
  @override
  Future<Map<String, String>> settings() async => const {};
  @override
  Future<Map<String, Object?>?> vehicleProfile() async => null;
  @override
  Future<Map<String, int>> stepsByDay() async => const {};
  @override
  Future<void> wipeUserData() async {}
  @override
  Future<int> remainingUserRows() async => 0;
}

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode('PLATE-ABC1234-PIXELS'), ...List<int>.generate(400, (i) => i & 0xFF)]);

void main() {
  late Directory tmp;
  late PhotoVault vault;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xcpriv');
    vault = PhotoVault(keys: _Keys(), directory: () async => Directory('${tmp.path}/vault'), rng: Random(3));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('PhotoVault file lifecycle', () {
    test('the SAME legacy photo read by many callers at once is migrated once, intact, with no temp file left', () async {
      final dir = Directory('${tmp.path}/vault')..createSync(recursive: true);
      final f = File('${dir.path}/legacy.jpg')..writeAsBytesSync(_jpeg);
      final results = await Future.wait(List.generate(12, (_) => vault.read(f.path)));
      for (final r in results) {
        expect(r, _jpeg);
      }
      expect(PhotoVault.isEncrypted(f.readAsBytesSync()), isTrue);
      expect(dir.listSync().map((e) => e.path.split('/').last).where((n) => n.endsWith('.tmp')), isEmpty);
      expect(await vault.read(f.path), _jpeg, reason: 'still readable afterwards');
    });

    test('no key: nothing is written in plain form, whatever the extension or folder name', () async {
      final noKey = PhotoVault(keys: _NoKey(), directory: () async => Directory('${tmp.path}/vault'));
      final srcDir = Directory('${tmp.path}/app.cache')..createSync();
      final src = File('${srcDir.path}/photo_without_extension')..writeAsBytesSync(_jpeg);
      await expectLater(noKey.store(src.path, 'id1'), throwsA(isA<PhotoStoreException>()));
      final png = File('${tmp.path}/shot.PNG')..writeAsBytesSync(_jpeg);
      await expectLater(noKey.store(png.path, 'id2', deleteSource: true), throwsA(isA<PhotoStoreException>()));
      expect(png.existsSync(), isFalse);
      final files = Directory('${tmp.path}/vault').existsSync() ? Directory('${tmp.path}/vault').listSync(recursive: true) : const <FileSystemEntity>[];
      expect(files, isEmpty);
    });
  });

  group('DataExporter', () {
    VaultEntry entry(String id, String? image) => VaultEntry(id: id, kind: VaultKind.summons, capturedAt: DateTime.utc(2026, 12, 1), rawText: 'r', data: const {}, imagePath: image);

    test('zip entry names cannot escape the photos/ folder and stay unique', () async {
      final a = await vault.store((File('${tmp.path}/a.jpg')..writeAsBytesSync(_jpeg)).path, 'a');
      final b = await vault.store((File('${tmp.path}/b.jpg')..writeAsBytesSync(_jpeg)).path, 'b');
      final ex = DataExporter(source: _Source([entry('../../evil', a), entry('..__evil', b), entry('ok-1', a)]), photos: vault);
      final built = await ex.build();
      for (final n in built.photos.keys) {
        expect(n, startsWith('photos/'));
        expect(n.substring(7), isNot(contains('/')));
        expect(n, isNot(contains('..')), reason: n);
      }
      expect(built.photos.keys.toSet(), hasLength(3), reason: 'two ids that sanitise alike still get distinct names');
      final f = await ex.writeZip(tmp);
      final z = ZipDecoder().decodeBytes(f.readAsBytesSync());
      expect(z.files.where((e) => e.name.contains('..')), isEmpty);
      expect(z.files.map((e) => e.name), containsAll([DataExporter.jsonName, 'photos/ok-1.jpg']));
    });

    test('streamed zip holds the same photos and JSON as the in-memory build', () async {
      final p = await vault.store((File('${tmp.path}/a.jpg')..writeAsBytesSync(_jpeg)).path, 'e1');
      final ex = DataExporter(source: _Source([entry('e1', p), entry('e2', null)]), photos: vault, now: () => DateTime.utc(2026, 12, 1, 18));
      final f = await ex.writeZip(tmp);
      final z = ZipDecoder().decodeBytes(f.readAsBytesSync());
      expect(Uint8List.fromList(z.files.firstWhere((e) => e.name == 'photos/e1.jpg').content as List<int>), _jpeg);
      final j = jsonDecode(utf8.decode(z.files.firstWhere((e) => e.name == DataExporter.jsonName).content as List<int>)) as Map;
      expect((j['vault'] as List), hasLength(2));
      expect(j['exportedAt'], '2026-12-01T18:00:00.000Z');
    });

    test('a failure while exporting removes the partial zip', () async {
      final ex = DataExporter(source: _FailingSource(), photos: vault, now: () => DateTime.utc(2026, 12, 1, 18));
      await expectLater(ex.writeZip(tmp), throwsStateError);
      expect(tmp.listSync().whereType<File>().where((e) => e.path.endsWith('.zip')), isEmpty);
    });
  });

  group('temp files the app leaves behind', () {
    test('the wipe and the launch sweep also remove OCR images and the picker\'s copies of photographed documents', () async {
      final cache = Directory('${tmp.path}/cache')..createSync();
      final doomed = ['ocr_1764552000000000.png', 'image_picker_8F2A-IMG_001.jpg', 'scaled_1000012345.jpg', 'image_picker_x.HEIC', 'dispute_1234567890.pdf', 'curbwatch_vault.csv', 'curbwatch_export_20261201.zip'];
      final kept = ['flutter_assets.txt', 'other.jpg', 'ocr_notes.txt', 'scaled.jpg'];
      for (final n in [...doomed, ...kept]) {
        File('${cache.path}/$n').writeAsBytesSync([1]);
      }
      final r = await DataWiper(source: _Source(const []), photos: vault, hooks: _hooks(), tempDir: () async => cache).wipeAll();
      expect(r.ok, isTrue, reason: '${r.failed}');
      expect(cache.listSync().map((e) => e.path.split('/').last).toSet(), kept.toSet());

      for (final n in doomed) {
        File('${cache.path}/$n').writeAsBytesSync([1]);
      }
      expect(await TempExports.sweep(cache), doomed.length);
    });
  });
}

class _NoKey implements PhotoKeyProvider {
  @override
  Future<List<int>?> key({required bool create}) async => null;
  @override
  Future<void> destroy() async {}
}

class _FailingSource extends _Source {
  _FailingSource() : super(const []);
  @override
  Future<Map<String, String>> settings() async => throw StateError('db closed');
}

WipeHooks _hooks() => WipeHooks(
      stopBackgroundWork: () async {},
      cancelAlarms: () async {},
      endSession: () async {},
      clearSecrets: () async {},
      clearCrashLog: () async {},
      resetInMemory: () async {},
      wipeNativeData: () async => true,
    );
