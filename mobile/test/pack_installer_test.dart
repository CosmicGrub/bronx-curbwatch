import 'dart:io';

import 'package:bronx_curbwatch/core/storage/pack_installer.dart';
import 'package:flutter_test/flutter_test.dart';

/// PackInstaller with real files and a scripted inspector/opener (no SQLite plugin in unit tests). The file CONTENT is
/// the stand-in for the database: 'OLD' is the live pack, 'GOOD' passes validation, a refusal keyword fails it.
void main() {
  late Directory dir;
  late String live;
  var closed = 0;
  var opens = 0;
  String? opened;
  var failNextOpen = 0;

  PackReport good() => const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules', 'hydrants'}, segmentCount: 12000);

  PackInstaller make({Future<void> Function(File, String)? rename, Future<void> Function()? restoreBundled, Future<PackReport> Function(String)? inspect}) => PackInstaller(
        livePath: live,
        inspect: inspect ??
            (path) async {
              final t = File(path).readAsStringSync();
              if (t == 'NOT_SQLITE') throw const FormatException('file is not a database');
              if (t == 'CORRUPT') return const PackReport(integrityOk: false, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 12000);
              if (t == 'OLDSCHEMA') return const PackReport(integrityOk: true, schemaVersion: 2, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 12000);
              if (t == 'NOTABLES') return const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta'}, segmentCount: 0);
              if (t == 'TINY') return const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 7);
              if (t == 'HALF') return const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 5000);
              return good();
            },
        closeLive: () async => closed++,
        openLive: () async {
          opens++;
          if (failNextOpen > 0) {
            failNextOpen--;
            throw StateError('cannot open');
          }
          opened = File(live).readAsStringSync();
        },
        restoreBundled: restoreBundled,
        rename: rename,
      );

  File download(String content) => File('${dir.path}/dl.db')..writeAsStringSync(content);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('packinst');
    live = '${dir.path}/seed.db';
    File(live).writeAsStringSync('OLD');
    closed = 0;
    opens = 0;
    opened = null;
    failNextOpen = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('acceptance rule', () {
    test('accepts a healthy pack and names the reason for each refusal', () {
      final i = make();
      expect(i.reject(good(), currentSegments: 12104), isNull);
      expect(i.reject(const PackReport(integrityOk: false, schemaVersion: 3, tables: {}, segmentCount: 0)), contains('integrity'));
      expect(i.reject(const PackReport(integrityOk: true, schemaVersion: 2, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 9999)), contains('schema 2'));
      expect(i.reject(const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta'}, segmentCount: 9999)), contains('curb_segments, sign_rules'));
      expect(i.reject(const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 5)), contains('only 5'));
      expect(i.reject(const PackReport(integrityOk: true, schemaVersion: 3, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 5000), currentSegments: 12104), contains('50%'));
      expect(i.reject(const PackReport(integrityOk: true, schemaVersion: 4, tables: {'meta', 'curb_segments', 'sign_rules'}, segmentCount: 20000), currentSegments: 12104), isNull, reason: 'newer schema is fine');
    });
  });

  group('install', () {
    test('good pack: installed, previous kept as .bak, no scratch file left', () async {
      await make().install(download('GOOD'), currentSegments: 12104);
      expect(File(live).readAsStringSync(), 'GOOD');
      expect(File('$live.bak').readAsStringSync(), 'OLD');
      expect(File('$live.new').existsSync(), isFalse);
      expect(opened, 'GOOD');
      expect(closed, 1);
    });

    test('a second install replaces the rollback copy with the pack it displaced', () async {
      await make().install(download('GOOD'));
      await make().install(download('GOOD2'));
      expect(File('$live.bak').readAsStringSync(), 'GOOD');
      expect(File(live).readAsStringSync(), 'GOOD2');
    });

    for (final bad in ['NOT_SQLITE', 'CORRUPT', 'OLDSCHEMA', 'NOTABLES', 'TINY', 'HALF']) {
      test('$bad is refused BEFORE the live database is closed or touched', () async {
        await expectLater(make().install(download(bad), currentSegments: 12104), throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('Pack rejected'))));
        expect(closed, 0, reason: 'live DB stays open');
        expect(opens, 0);
        expect(File(live).readAsStringSync(), 'OLD');
        expect(File('$live.new').existsSync(), isFalse);
        expect(File('$live.bak').existsSync(), isFalse);
      });
    }

    test('truncated download (zero bytes) is refused', () async {
      await expectLater(make(inspect: (p) async => throw const FormatException('empty')).install(download(''), currentSegments: 12104), throwsA(isA<PackInstallException>()));
      expect(File(live).readAsStringSync(), 'OLD');
    });

    test('new pack validates but will not open: previous pack restored and reopened', () async {
      failNextOpen = 1;
      await expectLater(make().install(download('GOOD')), throwsA(isA<PackInstallException>().having((e) => e.rolledBack, 'rolledBack', isTrue)));
      expect(File(live).readAsStringSync(), 'OLD');
      expect(opened, 'OLD', reason: 'live handle reopened on the previous pack');
      expect(File('$live.new').existsSync(), isFalse);
    });

    test('rename of the new file fails: previous pack restored', () async {
      var n = 0;
      final i = make(rename: (f, to) async {
        n++;
        if (to == live && f.path.endsWith('.new')) throw const FileSystemException('rename failed');
        await f.rename(to);
      });
      await expectLater(i.install(download('GOOD')), throwsA(isA<PackInstallException>().having((e) => e.rolledBack, 'rolledBack', isTrue)));
      expect(n, 3, reason: 'live->bak, new->live (fails), bak->live (restore)');
      expect(File(live).readAsStringSync(), 'OLD');
      expect(opened, 'OLD');
    });

    test('X-app: the FIRST rename (live -> .bak) fails: the untouched live pack is kept and reopened, never deleted', () async {
      var bundled = 0;
      final i = make(
        restoreBundled: () async {
          bundled++;
          File(live).writeAsStringSync('BUNDLED');
        },
        rename: (f, to) async {
          if (f.path == live) throw const FileSystemException('rename failed');
          await f.rename(to);
        },
      );
      await expectLater(i.install(download('GOOD')), throwsA(isA<PackInstallException>().having((e) => e.rolledBack, 'rolledBack', isTrue)));
      expect(File(live).readAsStringSync(), 'OLD', reason: 'the live pack must survive a failed first rename');
      expect(bundled, 0, reason: 'no need to fall back to the bundled seed');
      expect(opened, 'OLD');
      expect(File('$live.new').existsSync(), isFalse);
    });

    test('rollback copy also fails to open: bundled seed is the last resort, never no database', () async {
      failNextOpen = 2;
      var bundled = 0;
      final i = make(restoreBundled: () async {
        bundled++;
        File(live).writeAsStringSync('BUNDLED');
      });
      await expectLater(i.install(download('GOOD')), throwsA(isA<PackInstallException>().having((e) => e.message, 'message', contains('bundled pack was restored'))));
      expect(bundled, 1);
      expect(File(live).readAsStringSync(), 'BUNDLED');
    });

    test('every path fails: the error says so instead of pretending', () async {
      failNextOpen = 2;
      await expectLater(make().install(download('GOOD')), throwsA(isA<PackInstallException>().having((e) => e.rolledBack, 'rolledBack', isFalse)));
    });

    test('stale -wal/-shm/-journal sidecars of the old file are not attached to the new pack', () async {
      for (final s in ['-wal', '-shm', '-journal']) {
        File('$live$s').writeAsStringSync('stale');
      }
      await make().install(download('GOOD'));
      for (final s in ['-wal', '-shm', '-journal']) {
        expect(File('$live$s').existsSync(), isFalse);
      }
    });
  });
}
