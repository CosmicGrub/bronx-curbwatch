// ignore_for_file: deprecated_member_use
import 'package:bronx_curbwatch/core/util/clipboard_guard.dart';
import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/sr311.dart';
import 'package:bronx_curbwatch/core/storage/sr311_store.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:bronx_curbwatch/features/map/pay_for_parking.dart';
import 'package:bronx_curbwatch/features/map/report_311_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';


List fixture311() => jsonDecode(File('test/fixtures/sr311_erm2_nwe9.json').readAsStringSync()) as List;

MeterZone zone(String id) => MeterZone(zoneId: id, segmentId: 'S1', lat: 40.85, lng: -73.88, rateCentsPerHour: 150, maxMinutes: 120);

void mockClipboard(void Function(String) onCopy) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') onCopy((call.arguments as Map)['text'] as String);
    return null;
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(ClipboardGuard.resetForTest);

  group('311 number', () {
    test('normalises portal and open-data styles', () {
      expect(Sr311Number.normalize('311-71222381'), '71222381');
      expect(Sr311Number.normalize(' 311 71222381 '), '71222381');
      expect(Sr311Number.normalize('71222381'), '71222381');
      expect(Sr311Number.normalize('3111234567'), '3111234567'); // bare number that happens to start with 311 is kept whole
      expect(Sr311Number.normalize('1234567'), '1234567');
    });
    test('rejects junk and anything that could alter a query', () {
      for (final bad in ['', '311', '12345', '12345678901', 'abc', "1234567' OR 1=1", '71222381;DROP', '311-', '7122.2381']) {
        expect(Sr311Number.normalize(bad), isNull, reason: bad);
      }
    });
  });

  group('erm2-nwe9 parsing (real rows)', () {
    test('closed request keeps the agency resolution text verbatim', () {
      final raw = fixture311();
      final l = NycOpenData.parse311(raw);
      expect(l, hasLength(3));
      final a = l.first;
      expect(a.number, '71222381');
      expect(a.isClosed, isTrue);
      expect(a.agency, 'NYPD');
      expect(a.complaintType, 'Illegal Parking');
      expect(a.descriptor, 'Blocked Hydrant');
      expect(a.address, '3915 ORLOFF AVENUE');
      expect(a.closedDate, DateTime.parse('2026-11-23T13:38:36.000'));
      expect(a.resolutionDescription, (raw.first as Map)['resolution_description']); // byte-for-byte
      expect(a.resolutionDescription, contains('observed no criminal violation'));
    });
    test('summons outcome text and open request without resolution', () {
      final l = NycOpenData.parse311(fixture311());
      expect(l[1].resolutionDescription, contains('Police issued a summons'));
      final open = l[2];
      expect(open.isClosed, isFalse);
      expect(open.status, 'In Progress');
      expect(open.resolutionDescription, isEmpty);
      expect(open.closedDate, isNull);
    });
    test('drops rows without a key and tolerates odd types', () {
      final l = NycOpenData.parse311([
        {'status': 'Open'},
        'junk',
        {'unique_key': 71222381, 'status': 'Closed', 'resolution_description': '  keep spaces  '},
      ]);
      expect(l, hasLength(1));
      expect(l.single.number, '71222381');
      expect(l.single.resolutionDescription, '  keep spaces  ');
    });
  });

  group('lookup311', () {
    test('queries erm2-nwe9 by unique_key and returns the row', () async {
      late Uri seen;
      final api = NycOpenData(client: MockClient((req) async {
        seen = req.url;
        return http.Response(jsonEncode([fixture311().first]), 200);
      }));
      final s = await api.lookup311('311-71222381');
      expect(seen.host, 'data.cityofnewyork.us');
      expect(seen.path, '/resource/erm2-nwe9.json');
      expect(seen.queryParameters[r'$where'], "unique_key='71222381'");
      expect(seen.queryParameters[r'$limit'], '1');
      expect(seen.queryParameters[r'$select'], contains('resolution_description'));
      expect(s!.number, '71222381');
    });
    test('null when not found, error when invalid or server fails', () async {
      expect(await NycOpenData(client: MockClient((_) async => http.Response('[]', 200))).lookup311('71222381'), isNull);
      expect(() => NycOpenData(client: MockClient((_) async => http.Response('[]', 200))).lookup311('x'), throwsArgumentError);
      expect(() => NycOpenData(client: MockClient((_) async => http.Response('oops', 503))).lookup311('71222381'), throwsA(isA<http.ClientException>()));
    });
  });

  group('saved 311 requests', () {
    late Map<String, String> kv;
    late Sr311Repository repo;
    setUp(() {
      kv = {};
      repo = Sr311Repository(read: (k) async => kv[k], write: (k, v) async => kv[k] = v);
    });

    test('save, de-duplicate, newest first, reject bad numbers', () async {
      expect(await repo.save('nope'), isFalse);
      expect(await repo.save('311-71222381', label: ' hydrant ', now: DateTime.utc(2026, 12, 1)), isTrue);
      expect(await repo.save('71227562', now: DateTime.utc(2026, 12, 2)), isTrue);
      expect(await repo.save('71222381'), isTrue); // again: moves to front, keeps original label and date
      final l = await repo.all();
      expect(l.map((e) => e.number), ['71222381', '71227562']);
      expect(l.first.label, 'hydrant');
      expect(l.first.savedAt, DateTime.utc(2026, 12, 1));
    });
    test('status snapshot persists and survives a round trip; delete works', () async {
      await repo.save('71222381');
      final s = NycOpenData.parse311(fixture311()).first;
      await repo.updateStatus('71222381', s, now: DateTime.utc(2026, 12, 3, 10));
      final back = (await repo.all()).single;
      expect(back.lastStatus!.resolutionDescription, s.resolutionDescription);
      expect(back.lastStatus!.isClosed, isTrue);
      expect(back.lastChecked, DateTime.utc(2026, 12, 3, 10));
      await repo.delete('71222381');
      expect(await repo.all(), isEmpty);
    });
    test('corrupt or foreign settings value never throws', () async {
      kv[Sr311Repository.key] = '{not json';
      expect(await repo.all(), isEmpty);
      kv[Sr311Repository.key] = jsonEncode([1, 'x', {'number': 'bad'}, {'number': '71222381', 'savedAt': '2026-12-01T00:00:00Z'}]);
      expect((await repo.all()).map((e) => e.number), ['71222381']);
    });
    test('keeps at most 50', () async {
      for (var i = 0; i < 60; i++) {
        await repo.save('${70000000 + i}');
      }
      expect(await repo.all(), hasLength(Sr311Repository.maxSaved));
    });
  });

  group('Report to 311 hand-off', () {
    final seg = CurbSegment(
      segmentId: 'S1', boroCode: 'B', street: 'GRANT AVENUE', fromStreet: 'EAST 162 STREET', toStreet: 'EAST 163 STREET', sideLabel: 'N', sideName: 'North',
      oppositeSegmentId: 'S2', lat: 40.8271234, lng: -73.9045678, bearingDeg: 180, lengthFt: 200, usableCurbLengthFt: 180, zoneType: 'R', isParkway: false,
      aceRoutes: const [], floodProne: false, feederM: null,
    );

    test('every type points at a verified NYC311 article on portal.311.nyc.gov', () {
      expect({for (final t in Report311Type.values) t: t.url.toString()}, {
        Report311Type.blockedHydrant: 'https://portal.311.nyc.gov/article/?kanumber=KA-01986',
        Report311Type.blockedDriveway: 'https://portal.311.nyc.gov/article/?kanumber=KA-01062',
        Report311Type.illegalParking: 'https://portal.311.nyc.gov/article/?kanumber=KA-01986',
        Report311Type.abandonedVehicle: 'https://portal.311.nyc.gov/article/?kanumber=KA-02130',
      });
    });
    test('clipboard text has street, cross streets, side and coordinates', () {
      final t = report311ClipboardText(seg);
      expect(t, contains('Street: Grant Avenue'));
      expect(t, contains('Cross streets: East 162 Street and East 163 Street'));
      expect(t, contains('Side of street: North'));
      expect(t, contains('40.827123, -73.904568'));
    });
    test('handOffTo311 copies to the clipboard then opens the page, and never submits', () async {
      String? clip;
      mockClipboard((t) => clip = t);
      Uri? opened;
      final ok = await handOffTo311(Report311Type.blockedDriveway, seg, opener: (u) async {
        opened = u;
        return true;
      });
      expect(ok, isTrue);
      expect(opened.toString(), 'https://portal.311.nyc.gov/article/?kanumber=KA-01062');
      expect(clip, contains('Cross streets: East 162 Street and East 163 Street'));
    });
    testWidgets('sheet lists the four topics and opens the chosen one', (tester) async {
      final opened = <Uri>[];
      String? clip;
      mockClipboard((t) => clip = t);
      await tester.pumpWidget(MaterialApp(
        home: Builder(builder: (ctx) => Scaffold(body: TextButton(onPressed: () => showReport311Sheet(ctx, seg, opener: (u) async { opened.add(u); return true; }), child: const Text('go')))),
      ));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      for (final l in ['Blocked fire hydrant', 'Blocked driveway', 'Illegal parking', 'Abandoned vehicle']) {
        expect(find.text(l), findsOneWidget);
      }
      expect(find.textContaining('does not file the report'), findsOneWidget);
      await tester.tap(find.text('Abandoned vehicle'));
      await tester.pumpAndSettle();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(clip, contains('Street: Grant Avenue'));
      expect(opened.single.toString(), 'https://portal.311.nyc.gov/article/?kanumber=KA-02130');
      expect(find.textContaining('Location copied'), findsOneWidget);
      ClipboardGuard.resetForTest();
    });
  });

  group('Pay for parking hand-off', () {
    test('zone number only from real numeric pay-by-cell ids', () {
      expect(ParkNycHandoff.zoneNumber(zone('200012')), '200012');
      expect(ParkNycHandoff.zoneNumber(zone('fxm0')), isNull);
      expect(ParkNycHandoff.zoneNumber(zone('')), isNull);
      expect(ParkNycHandoff.zoneNumber(null), isNull);
    });
    test('official store links', () {
      expect(ParkNycHandoff.storeUrl(TargetPlatform.android).toString(), 'https://play.google.com/store/apps/details?id=net.sharewire.Nycdot');
      expect(ParkNycHandoff.storeUrl(TargetPlatform.iOS).toString(), 'https://apps.apple.com/us/app/parknyc/id1135073877');
    });
    test('falls back to the official website when the store page cannot open', () async {
      final tried = <String>[];
      final ok = await ParkNycHandoff.open(platform: TargetPlatform.android, opener: (u) async {
        tried.add(u.toString());
        return u.host == 'www.parknycapp.com';
      });
      expect(ok, isTrue);
      expect(tried, ['https://play.google.com/store/apps/details?id=net.sharewire.Nycdot', 'https://www.parknycapp.com/']);
    });
    testWidgets('button shows zone, receipt hint and opens the store', (tester) async {
      final opened = <Uri>[];
      String? clip;
      mockClipboard((t) => clip = t);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: PayForParkingButton(zone: zone('200012'), platform: TargetPlatform.android, opener: (u) async { opened.add(u); return true; })),
      ));
      expect(find.textContaining('ParkNYC zone for this block: 200012'), findsOneWidget);
      expect(find.textContaining('scan the receipt'), findsOneWidget);
      expect(find.textContaining('does not take payments'), findsOneWidget);
      await tester.tap(find.text('Pay for parking (ParkNYC)'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(opened.single.host, 'play.google.com');
      expect(clip, '200012');
      ClipboardGuard.resetForTest(); // the 3-minute clear timer is covered in clipboard_guard_test
    });
  });

  test('rule_wrong label and existing kinds', () {
    expect(const CommunityReport('rule_wrong', 3).label, 'Rule is wrong here');
    expect(const CommunityReport('hydrant_blocked', 3).label, 'Hydrant blocked');
  });
}
