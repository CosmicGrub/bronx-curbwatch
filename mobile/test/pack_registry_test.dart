import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:bronx_curbwatch/core/storage/pack_registry.dart';

void main() {
  late Directory d;
  late PackRegistry r;
  setUp(() {
    d = Directory.systemTemp.createTempSync('packs');
    r = PackRegistry(d.path);
  });
  tearDown(() => d.deleteSync(recursive: true));

  void install(String l) => File(r.pathFor(l)).writeAsBytesSync([1]);

  test('graph borough numbers map to pack letters; unknown maps to null', () {
    expect([1, 2, 3, 4, 5].map(PackRegistry.letterForGraphBorough), ['M', 'B', 'K', 'Q', 'R']);
    expect(PackRegistry.letterForGraphBorough(0), isNull);
    expect(PackRegistry.letterForGraphBorough(9), isNull);
  });

  test('file names match the pack builder', () {
    final py = File('../backend/etl/ingest_and_parse.py').readAsStringSync();
    for (final e in PackRegistry.fileNames.entries) {
      expect(py, contains('"${e.key}": "${e.value}"'));
    }
  });

  test('nothing installed: choose falls back to the Bronx pack', () {
    expect(r.installed(), isEmpty);
    expect(r.choose(wanted: 'M', current: 'B'), 'B');
  });

  test('chooses the wanted borough only when its pack is installed', () {
    install('B');
    install('M');
    expect(r.installed(), ['B', 'M']);
    expect(r.choose(wanted: 'M', current: 'B'), 'M');
    expect(r.choose(wanted: 'K', current: 'M'), 'M'); // Brooklyn not installed: stay on the current pack
    expect(r.choose(wanted: null, current: 'B'), 'B');
  });
}
