// ignore_for_file: deprecated_member_use
// Team X-C hostile-input regression tests: Open Data parsing and queries, summons parsing and the checklist wording,
// vault reminders, export correctness. Each test names the defect it pins.
import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/dispute.dart';
import 'package:bronx_curbwatch/core/models/sr311.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/ocr/ticket_defect_auditor.dart';
import 'package:bronx_curbwatch/core/session/closures_service.dart';
import 'package:bronx_curbwatch/core/session/paper_sign_rules.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/vault/dispute_exporter.dart';
import 'package:bronx_curbwatch/features/vault/receipt_vault_screen.dart';
import 'package:bronx_curbwatch/features/vault/sr311_tracker_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_session.dart';
import 'helpers.dart';

NycOpenData _api(Future<http.Response> Function(http.Request) h) => NycOpenData(client: MockClient(h));

void main() {
  group('Open Data requests (SoQL injection, encoding, state validation)', () {
    test('plate and state are reduced to letters/digits before they reach the query', () async {
      late Uri seen;
      final api = _api((r) async {
        seen = r.url;
        return http.Response('[]', 200);
      });
      await api.lookupPlate("a'OR 1=1", ' n y ');
      expect(seen.host, 'data.cityofnewyork.us');
      final where = seen.queryParameters[r'$where']!;
      expect(where, "plate='AOR11' AND state='NY'");
      expect(RegExp("'").allMatches(where), hasLength(4), reason: 'only the four quotes we wrote');
      expect(seen.queryParameters[r'$limit'], '${NycOpenData.plateLimit}');
    });

    test('unsafe or invalid input is rejected before any request is made', () async {
      var calls = 0;
      final api = _api((r) async {
        calls++;
        return http.Response('[]', 200);
      });
      for (final bad in [('', 'NY'), ('ABC123456', 'NY'), ('ABC123', 'NYC'), ('ABC123', 'N'), ('ABC123', '12'), ("'; DROP", 'NY')]) {
        if (bad.$1 == "'; DROP") continue; // sanitises to a valid plate ("DROP"); covered above
        await expectLater(api.lookupPlate(bad.$1, bad.$2), throwsArgumentError, reason: '$bad');
      }
      expect(calls, 0);
    });

    test('311 numbers: only digits ever reach the query', () async {
      expect(Sr311Number.normalize("1234567' OR 1=1--"), isNull);
      expect(Sr311Number.normalize('١٢٣٤٥٦٧٨'), isNull, reason: 'non-ASCII digits are not accepted');
      expect(Sr311Number.normalize('1234567890123'), isNull, reason: 'too long');
      expect(Sr311Number.normalize('123456'), isNull, reason: 'too short');
      late Uri seen;
      final api = _api((r) async {
        seen = r.url;
        return http.Response('[]', 200);
      });
      expect(await api.lookup311('311-71222381'), isNull);
      expect(seen.queryParameters[r'$where'], "unique_key='71222381'");
      await expectLater(api.lookup311("71222381' OR '1'='1"), throwsArgumentError);
    });

    test('an error object, HTML or an empty body is one calm ClientException, not a TypeError', () async {
      for (final body in ['{"error":true,"message":"query.soql.no-such-column"}', '<html>captive portal</html>', '']) {
        final api = _api((r) async => http.Response(body, 200));
        await expectLater(api.lookupPlate('ABC123', 'NY'), throwsA(isA<http.ClientException>()), reason: body);
        await expectLater(api.fetchBronxClosures(DateTime.utc(2026, 12, 1)), throwsA(isA<http.ClientException>()), reason: body);
        await expectLater(api.lookup311('71222381'), throwsA(isA<http.ClientException>()), reason: body);
      }
    });

    test('failure messages name the real cause (an HTTP 500 is not "no connection")', () {
      expect(NycOpenData.failureMessage(http.ClientException('plate lookup 429', Uri())), contains('busy'));
      expect(NycOpenData.failureMessage(http.ClientException('plate lookup 500', Uri())), contains('did not answer properly'));
      expect(NycOpenData.failureMessage(http.ClientException('unexpected response (not JSON)', Uri())), contains('did not answer properly'));
      expect(NycOpenData.failureMessage(http.ClientException('Connection failed', Uri())), contains('No connection'));
      expect(NycOpenData.failureMessage(const SocketException('x')), contains('No connection'));
      expect(NycOpenData.failureMessage(ArgumentError('x')), contains('does not look valid'));
    });
  });

  group('Open Data rows (malformed, partial, impossible values)', () {
    test('impossible calendar dates and NaN amounts do not roll over or poison totals', () {
      final s = NycOpenData.parseSummonses([
        {'summons_number': '1', 'issue_date': '13/45/2026', 'amount_due': '50'},
        {'summons_number': '2', 'issue_date': '02/30/2026', 'amount_due': 'NaN', 'fine_amount': 'Infinity'},
        {'summons_number': '3', 'issue_date': '12/01/2026', 'amount_due': '65', 'penalty_amount': '-Infinity'},
        {'summons_number': null, 'issue_date': '12/01/2026'},
        'not a map',
      ]);
      expect(s, hasLength(3));
      expect(s[0].issued, isNull);
      expect(s[1].issued, isNull);
      expect(s[1].amountDue, 0);
      expect(s[1].fine, 0);
      expect(s[1].isOpen, isFalse);
      expect(s[2].issued, DateTime.utc(2026, 12, 1));
      expect(s[2].penalty, 0);
    });

    test("violation_time like '1145P' gives the real clock time, and garbage keeps the time unknown", () {
      int? t(String x) => NycOpenData.parseViolationTime(x);
      expect(t('1145P'), 23 * 60 + 45);
      expect(t('0945A'), 9 * 60 + 45);
      expect(t('1200A'), 0);
      expect(t('1200P'), 12 * 60);
      expect(t('12:05p'), 12 * 60 + 5);
      expect(t('0030A'), 30);
      expect(t('1360P'), isNull, reason: 'minute 60');
      expect(t('1345P'), isNull, reason: 'hour 13 on a 12-hour clock');
      expect(t(''), isNull);
      expect(t('1145'), isNull);
      final row = {'summons_number': '9', 'issue_date': '10/05/2026', 'violation_time': '1145P', 'amount_due': '65'};
      final a = NycOpenData.parseSummonses([row]).single;
      expect(a.issued, DateTime.utc(2026, 10, 5, 23, 45));
      expect(a.issuedTimeKnown, isTrue);
      final b = NycOpenData.parseSummonses([{...row, 'violation_time': '9999X'}]).single;
      expect(b.issued, DateTime.utc(2026, 10, 5));
      expect(b.issuedTimeKnown, isFalse);
    });

    test('plate lookup is sorted by real date (issue_date is a text column, the server cannot sort it)', () async {
      final api = _api((r) async {
        expect(r.url.queryParameters[r'$order'], 'summons_number DESC');
        return http.Response(
            jsonEncode([
              {'summons_number': '1', 'issue_date': '12/30/2025', 'amount_due': '1'},
              {'summons_number': '2', 'issue_date': '01/02/2026', 'amount_due': '1'},
              {'summons_number': '3', 'issue_date': '11/15/2026', 'amount_due': '1'},
            ]),
            200);
      });
      final l = await api.lookupPlate('ABC123', 'NY');
      expect(l.map((s) => s.summonsNumber), ['3', '2', '1']);
    });

    test('importing a summons uses the fine, not amount_due (which already holds penalty and interest)', () {
      final s = NycOpenData.parseSummonses([
        {'summons_number': '1', 'issue_date': '01/02/2026', 'fine_amount': '65', 'penalty_amount': '10', 'interest_amount': '2.5', 'amount_due': '77.5'}
      ]).single;
      expect(s.baseFineCents, 6500);
      final unknownBreakdown = NycOpenData.parseSummonses([
        {'summons_number': '2', 'issue_date': '01/02/2026', 'penalty_amount': '100', 'amount_due': '50'}
      ]).single;
      expect(unknownBreakdown.baseFineCents, 5000, reason: 'never drops below what is actually due');
    });

    test('closure dates keep their digits whatever the phone time zone is, and bad rows are dropped', () {
      final good = {
        'the_geom': {'coordinates': [[[-73.9, 40.8], [-73.902, 40.802]]]},
        'onstreetname': 'GRANT AVENUE', 'work_start_date': '2026-11-26T00:00:00.000', 'work_end_date': '2026-12-26T00:00:00.000', 'purpose': 'ROADWAY',
      };
      final rows = [
        good,
        {...good, 'work_end_date': '2026-11-01T00:00:00.000'}, // ends before it starts
        {...good, 'the_geom': {'coordinates': [[[-740.0, 400.0]]]}}, // impossible coordinates
        {...good, 'work_start_date': 5}, // not a string
        {...good, 'onstreetname': 12},
      ];
      final c = NycOpenData.parseClosures(rows);
      expect(c, hasLength(1));
      expect(c.single.start, DateTime.utc(2026, 11, 26));
      expect(c.single.start.isUtc, isTrue, reason: 'wall-clock container, so it never shifts with the device zone');
      expect(c.single.end, DateTime.utc(2026, 12, 26));
      expect(NycClosure.fromJson(c.single.toJson()).start, c.single.start);
      expect(NycClosure.fromJson({...c.single.toJson(), 'start': '2026-11-26T00:00:00.000'}).start, DateTime.utc(2026, 11, 26), reason: 'old cache format');
    });
  });

  group('TicketParser: dates and time', () {
    final captured = DateTime.utc(2026, 12, 2, 12);
    TicketFields parse(String t) => TicketParser.parse(t, captured);

    test('an impossible OCR date is skipped; the next real date is used', () {
      final f = parse('SUMMONS NO 1234567890\n13/45/2026\nISSUE 11/30/2026 TIME 10:15 AM');
      expect(f.issuedWall, DateTime.utc(2026, 11, 30, 10, 15));
      expect(f.issueDateRead, isTrue);
    });

    test('no usable date: the scan time stands in, flagged as not read', () {
      final f = parse('SUMMONS NO 1234567890\n02/30/2026\n31/12/2026');
      expect(f.issuedWall, captured);
      expect(f.issueDateRead, isFalse);
      expect(f.issueTimeKnown, isFalse);
    });

    test('a future-dated typo is not accepted as the issue date', () {
      expect(parse('12/02/2027 TIME 10:15 AM').issueDateRead, isFalse);
      expect(parse('12/03/2026').issueDateRead, isTrue, reason: 'one day ahead (time zone / clock skew) is tolerated');
      expect(parse('12/09/2026').issueDateRead, isFalse);
    });

    test('a labelled issue date wins over an earlier hearing or print date', () {
      final f = parse('HEARING 01/15/2027\nPRINTED 12/01/2026\nISSUE DATE: 11/20/2026');
      expect(f.issuedWall!.day, 20);
      expect(f.issuedWall!.month, 11);
    });

    test('a nonsense clock time keeps the date but marks the time unknown', () {
      final f = parse('11/20/2026 TIME 25:99 PM');
      expect(f.issueDateRead, isTrue);
      expect(f.issueTimeKnown, isFalse);
      expect(f.issuedWall, DateTime.utc(2026, 11, 20));
    });

    test('JSON from a damaged vault row never throws', () {
      final f = TicketFields.fromJson({'violationCode': 'abc', 'issuedWall': 'not a date', 'fineCents': '65', 'plate': 12, 'confidence': 'x'});
      expect(f.violationCode, isNull);
      expect(f.issuedWall, isNull);
      expect(f.issueDateRead, isFalse);
      expect(f.fineCents, isNull);
      expect(f.plate, isNull);
      final round = TicketFields.fromJson(TicketFields(issuedWall: DateTime.utc(2026, 1, 2), issueDateRead: true, issueTimeKnown: false).toJson());
      expect(round.issueTimeKnown, isFalse);
      expect(round.issueDateRead, isTrue);
    });
  });

  group('Ticket checklist: honesty and wording', () {
    final profile = VehicleProfile.civilianDefault.copyWith(licensePlate: 'ABC1234', plateState: 'NY');
    TicketFields ticket({String plate = 'ABC1234', bool dateRead = true, bool timeKnown = true, int code = 37}) => TicketFields(
          summonsNumber: '1234567890',
          plate: plate,
          plateState: 'NY',
          make: 'HONDA',
          bodyType: 'SDN',
          violationCode: code,
          issuedWall: wed(10, 15),
          timeFirstObserved: '10:15 AM',
          meterNumber: '2043117',
          fineCents: 6500,
          issueDateRead: dateRead,
          issueTimeKnown: timeKnown,
        );
    AuditContext ctx({List<ReceiptCoverage> receipts = const []}) => AuditContext(profile: profile, overrides: quiet(wed(10)), userMake: 'Honda', userBodyType: 'SDN', receiptCoverages: receipts, ruleActiveAtIssue: true);
    DefectFinding pt(AuditResult r, int n) => r.findings.firstWhere((f) => f.point == n);
    final covering = ReceiptCoverage(plate: 'ABC1234', start: wed(9), expires: wed(11), meterNumber: '2043117');

    test('when the issue date was never read, receipt and suspension checks say unknown (no verdict on a made-up date)', () {
      final r = TicketDefectAuditor.audit(ticket(dateRead: false, code: 21), ctx(receipts: [covering]));
      expect(pt(r, 5).status, DefectStatus.unknown);
      expect(pt(r, 6).status, DefectStatus.unknown);
      expect(pt(r, 6).detail, contains('not read'));
      expect(r.hasGrounds, isFalse);
    });

    test('when only the clock time is unknown, the receipt check is unknown but a date-based check still runs', () {
      final r = TicketDefectAuditor.audit(ticket(timeKnown: false, code: 21), ctx(receipts: [covering]));
      expect(pt(r, 5).status, DefectStatus.unknown);
      expect(pt(r, 6).status, DefectStatus.clear);
    });

    test('a look-alike plate (O/0, I/1, B/8) is "may be a misread", not a flagged mismatch', () {
      for (final p in ['ABC1Z34', 'A8C1234', 'ABCI234']) {
        final f = pt(TicketDefectAuditor.audit(ticket(plate: p), ctx()), 4);
        expect(f.status, DefectStatus.unknown, reason: p);
        expect(f.detail, contains('misread'));
      }
      expect(pt(TicketDefectAuditor.audit(ticket(plate: 'XYZ9999'), ctx()), 4).status, DefectStatus.found);
      expect(pt(TicketDefectAuditor.audit(ticket(plate: 'ABC1244'), ctx()), 4).status, DefectStatus.found, reason: '3 vs 4 is not a look-alike pair');
    });

    test('the wording is a checklist: no legal conclusion, no "defense" claim, a not-legal-advice disclaimer', () {
      for (final n in [0, 1, 3]) {
        final r = AuditResult(findings: [
          for (var i = 0; i < 7; i++) DefectFinding(point: i + 1, title: 't', status: i < n ? DefectStatus.found : DefectStatus.clear, detail: 'd', citation: 'c'),
        ]);
        expect(r.recommendation.toLowerCase(), isNot(contains('defense')));
        expect(r.recommendation.toLowerCase(), isNot(contains('statutory')));
        expect(r.recommendation.toLowerCase(), isNot(contains('should dispute')));
        expect(r.recommendation.toLowerCase(), isNot(contains('you will')));
      }
      expect(AuditResult.disclaimer.toLowerCase(), contains('not legal advice'));
      final none = AuditResult(findings: const []);
      expect(none.recommendation, contains('does not mean the ticket is valid'));
    });

    test('R9 was not built: no dismissal odds, success rates or win predictions anywhere in the ticket code or text', () {
      final files = [
        'lib/core/ocr/ticket_defect_auditor.dart',
        'lib/core/models/dispute.dart',
        'lib/features/vault/dispute_exporter.dart',
        'lib/features/vault/receipt_vault_screen.dart',
        'lib/features/vault/sr311_tracker_screen.dart',
      ];
      final bad = RegExp(r'\b(odds|dismissal rate|success rate|win rate|likely to (win|succeed|be dismissed)|chance of (winning|success)|%\s*(chance|likely)|will (win|be dismissed))\b', caseSensitive: false);
      for (final f in files) {
        final src = File(f).readAsStringSync().replaceAll(RegExp(r'//[^\n]*'), '');
        expect(bad.hasMatch(src), isFalse, reason: '$f must not predict an outcome');
      }
    });
  });

  group('services: damaged rows and caches', () {
    test('a corrupt closures cache does not stop the refresh (and is rewritten)', () async {
      final db = CountingDb();
      db.settings[ClosuresService.closuresKey] = '{not json';
      db.settings[ClosuresService.closuresAtKey] = DateTime.now().toUtc().subtract(const Duration(days: 2)).toIso8601String();
      var calls = 0;
      final svc = ClosuresService(db: db, openData: _api((r) async {
        calls++;
        return http.Response('[]', 200);
      }));
      await svc.refresh();
      expect(calls, 1, reason: 'before the fix the decode threw first and the fetch never ran');
      expect(db.settings[ClosuresService.closuresKey], '[]');
    });

    test('one damaged paper-sign row is skipped, the good ones still apply', () {
      VaultEntry sign(String id, Map<String, Object?> ts) => VaultEntry(id: id, kind: VaultKind.paperSign, capturedAt: DateTime.utc(2026, 12, 1), rawText: 'NO PARKING', data: {'segmentId': 'S1', 'tempSign': ts});
      final good = {'validFrom': wed(0).toIso8601String(), 'validTo': DateTime.utc(2026, 12, 4).toIso8601String(), 'category': RuleCategory.noParking.dbName, 'daysMask': 0x7F, 'startMin': 480, 'endMin': 1080};
      final m = PaperSignRules.build([
        sign('bad-date', {...good, 'validTo': 'tomorrow-ish'}),
        sign('bad-cat', {...good, 'category': null}),
        sign('bad-mask', {...good, 'daysMask': '127'}),
        sign('ok', good),
      ], wed(12), const Duration(hours: 3));
      expect(m['S1'], hasLength(1));
      expect(m['S1']!.single.ruleId, 'tmp-ok');
    });
  });

  group('exports', () {
    VaultEntry summons({String id = 'u1', String plate = 'ABC1234'}) => VaultEntry(
          id: id,
          kind: VaultKind.summons,
          capturedAt: DateTime.utc(2026, 12, 1),
          rawText: 'x',
          data: {'ticket': TicketFields(summonsNumber: '1234567890', plate: plate, meterNumber: '2043117', fineCents: 6500, issuedWall: wed(10)).toJson()},
        );

    test('the CSV includes plate, meter and fine for summonses (they live under `ticket`)', () {
      final csv = DisputeExporter.vaultCsv([summons()]);
      final row = csv.trim().split('\n').last;
      expect(row, contains('"ABC1234"'));
      expect(row, contains('"2043117"'));
      expect(row, contains('"6500"'));
    });

    test('CSV fields that look like spreadsheet formulas are neutralised', () {
      final csv = DisputeExporter.vaultCsv([summons(plate: '=HYPERLINK("http://x")')]);
      expect(csv, contains('"\'=HYPERLINK(""http://x"")"'));
    });

    test('file names built from a summons number cannot traverse folders', () {
      expect(DisputeExporter.safeFileId('../../etc/passwd'), 'etcpasswd');
      expect(DisputeExporter.safeFileId('1234567890'), '1234567890');
      expect(DisputeExporter.safeFileId('a/b\\c:d'), 'abcd');
      expect(DisputeExporter.safeFileId('x' * 100).length, 40);
      expect(DisputeExporter.safeFileId(''), isNotEmpty);
    });

    test('a dispute packet attaches only receipts from the ticket day (+-1 day) for the same plate', () {
      VaultEntry receipt(String id, DateTime expires, {String? plate}) => VaultEntry(
          id: id,
          kind: VaultKind.muniReceipt,
          capturedAt: DateTime.utc(2026, 12, 1),
          rawText: '',
          data: {'expiresWall': expires.toIso8601String(), if (plate != null) 'plate': plate});
      final t = TicketFields(plate: 'ABC1234', issuedWall: wed(10), issueDateRead: true);
      final picked = DisputeExporter.supportingFor(t, [
        receipt('same-day', wed(11), plate: 'ABC1234'),
        receipt('no-plate', wed(11)),
        receipt('next-day', wed(11).add(const Duration(days: 1)), plate: 'ABC1234'),
        receipt('last-month', wed(11).subtract(const Duration(days: 30)), plate: 'ABC1234'),
        receipt('other-car', wed(11), plate: 'ZZZ9999'),
      ]);
      expect(picked.map((e) => e.id), ['same-day', 'no-plate', 'next-day']);
      expect(DisputeExporter.supportingFor(TicketFields(issuedWall: wed(10), issueDateRead: false), [receipt('x', wed(11))]), isEmpty, reason: 'no real issue date, so nothing is guessed');
    });
  });

  group('vault screen behaviour', () {
    testWidgets('closing a ticket as paid cancels its deadline and hearing reminders', (t) async {
      final alarms = _RecAlarms();
      final db = _VaultDb([summons2('u1', '1234567890'), summons2('u2', null)]);
      final c = fakeSession(db: db, alarms: alarms);
      await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: ReceiptVaultScreen(controller: c)));
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(find.text('Tickets'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Dispute status').first);
      await t.pumpAndSettle();
      expect(find.text('Dispute status'), findsWidgets);
      await t.tap(find.byType(DropdownButtonFormField<DisputeStage>));
      await t.pumpAndSettle();
      await t.tap(find.text('Paid').last);
      await t.pumpAndSettle();
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'closing the sheet must not use a disposed controller');
      expect(alarms.cancelled, containsAll(['ticket:1234567890', 'hearing:1234567890']));
      expect(db.deleted, isEmpty);
    });

    testWidgets('the 311 "Save number" dialog closes without a disposed-controller error, and saves', (t) async {
      final db = _VaultDb(const []);
      final c = fakeSession(db: db, api: null);
      await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: Sr311TrackerScreen(controller: c)));
      await t.tap(find.text('Save number'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, '311-71222381');
      await t.tap(find.text('Save'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      expect(t.takeException(), isNull);
      await t.pumpAndSettle();
      expect(db.settings['sr311_saved'], contains('71222381'));
    });
  });
}

VaultEntry summons2(String id, String? number) => VaultEntry(
      id: id,
      kind: VaultKind.summons,
      capturedAt: DateTime.utc(2026, 12, 1),
      rawText: '',
      data: {'ticket': TicketFields(summonsNumber: number, issuedWall: DateTime.utc(2026, 11, 20, 10), fineCents: 6500).toJson()},
    );

class _VaultDb extends CountingDb {
  _VaultDb(this.entries);
  final List<VaultEntry> entries;
  final deleted = <String>[];
  @override
  Future<List<VaultEntry>> listVault({Set<VaultKind>? kinds}) async => List.of(entries);
  @override
  Future<void> putVault(VaultEntry e) async {}
  @override
  Future<void> deleteVault(String id) async {
    deleted.add(id);
    entries.removeWhere((e) => e.id == id);
  }
}

class _RecAlarms implements AlarmScheduler {
  final cancelled = <String>[];
  @override
  Future<void> cancelForSession(String sessionId) async => cancelled.add(sessionId);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('alarms.${invocation.memberName}');
}
