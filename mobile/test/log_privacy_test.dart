import 'dart:io';

import 'package:bronx_curbwatch/core/diagnostics/crash_log.dart';
import 'package:bronx_curbwatch/core/diagnostics/safe_error.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:bronx_curbwatch/core/sync/plate_watch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _Env implements PlateWatchEnv {
  _Env(this.error);
  final Object error;
  final settings = <String, String>{plateWatchSettingKey: '1', plateLookupConsentKey: '1'};
  @override
  Future<String?> getSetting(String key) async => settings[key];
  @override
  Future<void> setSetting(String key, String value) async => settings[key] = value;
  @override
  Future<({String plate, String state})?> savedPlate() async => (plate: 'SECRET77', state: 'NY');
  @override
  Future<List<OpenSummons>> lookup(String plate, String state) async => throw error;
  @override
  Future<void> notify(String title, String body) async {}
  @override
  DateTime now() => DateTime.utc(2026, 12, 1);
}

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('logprivacy');
    CrashLog.useFileForTesting(File('${dir.path}/log.txt'));
  });
  tearDown(() {
    CrashLog.useFileForTesting(null);
    dir.deleteSync(recursive: true);
  });

  Future<String> logText() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return CrashLog.read();
  }

  final plateUri = Uri.https('data.cityofnewyork.us', '/resource/nc67-uf89.json', {r'$where': "plate='SECRET77' AND state='NY'"});

  test('safeErrorText strips URLs, query strings and SoQL plate fragments', () {
    final cases = [
      'ClientException: plate lookup 500, uri=$plateUri',
      "plate='SECRET77' AND state='NY'",
      'failed ?\$where=plate%3D%27SECRET77%27',
      'Exception: Connection refused (OS Error), address = data.cityofnewyork.us, uri: https://data.cityofnewyork.us/x?plate=SECRET77',
    ];
    for (final c in cases) {
      expect(safeErrorText(c), isNot(contains('SECRET77')), reason: c);
    }
    expect(safeErrorText(StateError('boom')), contains('boom'));
  });

  test('X-app: sqflite exception text (sql + bound args holding a plate or a location) is redacted', () {
    const e = "DatabaseException(UNIQUE constraint failed: sessions.id) sql 'INSERT INTO sessions (id, plate, lat, lng) VALUES (?, ?, ?, ?)' args [s1, SECRET77, 40.8448, -73.8648]";
    final out = safeErrorText(e);
    expect(out, isNot(contains('SECRET77')));
    expect(out, isNot(contains('40.8448')));
    expect(out, contains('UNIQUE constraint failed'));
  });

  test('plate watch: a plate-bearing ClientException never reaches the log', () async {
    final env = _Env(http.ClientException('plate lookup 500', plateUri));
    expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.failed);
    final t = await logText();
    expect(t, contains('plate watch'));
    expect(t, contains('ClientException'), reason: 'type only');
    expect(t, isNot(contains('SECRET77')));
    expect(t, isNot(contains('nc67-uf89')));
  });

  test('plate watch: a non-http exception carrying the plate URL is scrubbed too', () async {
    final env = _Env(HttpException('bad', uri: plateUri));
    await PlateWatchRunner(env).run();
    expect(await logText(), isNot(contains('SECRET77')));
  });

  test('vault plate lookup path: real client failure logged via recordError has no plate', () async {
    final client = MockClient((req) async => http.Response('err', 500));
    Object? caught;
    try {
      await NycOpenData(client: client).lookupPlate('SECRET77', 'NY');
    } catch (e) {
      caught = e;
    }
    expect(caught, isNotNull);
    expect('$caught', contains('SECRET77'), reason: 'precondition: the raw exception does embed the plate');
    // exactly what receipt_vault_screen does in its catch block, for a ClientException and for a non-offline wrapper
    CrashLog.recordError('plate lookup', caught!, StackTrace.current);
    CrashLog.recordError('plate lookup', HttpException('wrapped: $caught'), StackTrace.current);
    CrashLog.recordError('plate lookup', StateError('wrapped: $caught'), StackTrace.current);
    final t = await logText();
    expect(t, contains('plate lookup'));
    expect(t, isNot(contains('SECRET77')));
  });

  test('CrashLog.record itself scrubs messages and stacks', () async {
    await CrashLog.record('x', 'failed at $plateUri', StackTrace.fromString('frame https://data.cityofnewyork.us/a?plate=SECRET77'));
    expect(await CrashLog.read(), isNot(contains('SECRET77')));
  });
}
