// ignore_for_file: deprecated_member_use
// Offline / data-age indicator: "no alert" must never be confused with "could not check".
import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/data_freshness.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart';
import 'package:bronx_curbwatch/features/map/curb_inspector_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';

class _Api implements CurbWatchApi {
  int calls = 0;
  bool fail = true;
  @override
  Future<Map<String, Object?>> fetchOverridesJson() async {
    calls++;
    if (fail) throw Exception('offline');
    return {'nyc_local_date': '2000-01-01'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('api.${invocation.memberName}');
}

class _Db extends CountingDb {
  @override
  Future<List<({CurbSegment segment, double distanceM})>> segmentsNear(double lat, double lng, {double radiusM = 250, int limit = 40}) async => const [];
  @override
  Future<Map<String, List<SignRule>>> rulesForSegments(Iterable<String> ids) async => const {};
  @override
  Future<Map<String, List<ConstructionPermit>>> permitsForSegments(Iterable<String> ids, DateTime wallNow) async => const {};
  @override
  Future<List<VaultEntry>> listVault({Set<VaultKind>? kinds}) async => const [];
}

final _now = DateTime.utc(2026, 12, 2, 18, 0);

AlertsStatus _st({bool live = true, DateTime? at, bool attempted = true, bool failed = false}) =>
    alertsStatus(liveDocInUse: live, checkedAt: at, nowUtc: _now, attempted: attempted, lastAttemptFailed: failed);

Widget _host(Widget child, {double scale = 1.0}) => MediaQuery(
      data: MediaQueryData(size: const Size(360, 740), textScaler: TextScaler.linear(scale)),
      child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: child))),
    );

void main() {
  setUp(() => CurbL10n.use(CurbLocales.en));

  group('alertsStatus', () {
    test('fresh only when recent, live and the last attempt succeeded', () {
      expect(_st(at: _now.subtract(const Duration(minutes: 20))).kind, AlertsFreshness.fresh);
      expect(_st(at: _now.subtract(const Duration(hours: 3))).kind, AlertsFreshness.fresh);
    });
    test('older than the threshold is stale', () {
      final s = _st(at: _now.subtract(const Duration(hours: 3, minutes: 1)));
      expect(s.kind, AlertsFreshness.stale);
      expect(s.canRetry, isTrue);
      expect(s.lastChecked, _now.subtract(const Duration(hours: 3, minutes: 1)));
    });
    test('a failed last attempt is stale even when the last good check was minutes ago', () {
      expect(_st(at: _now.subtract(const Duration(minutes: 5)), failed: true).kind, AlertsFreshness.stale);
    });
    test('a rejected / statutory-fallback document is stale', () {
      expect(_st(live: false, at: _now.subtract(const Duration(minutes: 5))).kind, AlertsFreshness.stale);
    });
    test('a timestamp from the future cannot vouch for freshness', () {
      expect(_st(at: _now.add(const Duration(hours: 5))).kind, AlertsFreshness.stale);
    });
    test('never checked: checking until the first attempt ends, then neverChecked', () {
      expect(_st(attempted: false).kind, AlertsFreshness.checking);
      expect(_st(attempted: false).canRetry, isFalse);
      expect(_st().kind, AlertsFreshness.neverChecked);
      expect(_st().needsNotice, isTrue);
    });
    test('packAgeDays and labels', () {
      expect(packAgeDays('2026-11-02T12:00:00Z', _now), 30);
      expect(packAgeDays(null, _now), isNull);
      expect(packAgeDays('garbage', _now), isNull);
      expect(packAgeDays('2027-01-01T00:00:00Z', _now), 0);
      expect(packDateLabel('not a date at all'), 'not a date');
    });
  });

  group('controller records the last good check', () {
    test('failure marks stale, success stamps and persists, wipe state is "never"', () async {
      final api = _Api();
      final db = _Db();
      final c = fakeSession(db: db, api: api);
      expect(c.alertsStatusAt().kind, AlertsFreshness.checking);
      await c.refreshOverrides();
      expect(api.calls, 1);
      expect(c.alertsStatusAt().kind, AlertsFreshness.neverChecked);
      api.fail = false;
      await c.refreshOverrides();
      expect(c.overridesCheckedAt, isNotNull);
      expect(db.settings['overrides_checked_at'], isNotNull);
      expect(c.alertsStatusAt().kind, AlertsFreshness.fresh);
      expect(c.alertsStatusAt(DateTime.now().toUtc().add(const Duration(hours: 4))).kind, AlertsFreshness.stale);
      api.fail = true;
      await c.refreshOverrides();
      final s = c.alertsStatusAt();
      expect(s.kind, AlertsFreshness.stale);
      expect(s.lastChecked, c.overridesCheckedAt);
    });
  });

  group('banner', () {
    testWidgets('hidden when fresh', (t) async {
      final api = _Api()..fail = false;
      final c = fakeSession(db: _Db(), api: api);
      await c.refreshOverrides();
      await t.pumpWidget(_host(AlertsFreshnessBannerForTest(controller: c)));
      expect(find.byType(TextButton), findsNothing);
      expect(find.textContaining('not checked'), findsNothing);
    });

    testWidgets('stale: says when, has a 48 dp Retry that refreshes, is a live region, passes guidelines at 1.6x', (t) async {
      final h = t.ensureSemantics();
      final api = _Api();
      final c = fakeSession(db: _Db(), api: api);
      c.overridesCheckedAt = DateTime.now().toUtc().subtract(const Duration(hours: 8));
      c.overridesAttempted = true;
      await t.pumpWidget(_host(AlertsFreshnessBannerForTest(controller: c), scale: 1.6));
      expect(t.takeException(), isNull);
      expect(find.textContaining('Live alerts not checked: last updated '), findsOneWidget);
      expect(find.textContaining('Street signs always rule'), findsOneWidget);
      final node = t.getSemantics(find.textContaining('Live alerts not checked'));
      expect(node.hasFlag(SemanticsFlag.isLiveRegion) || _anyLive(t), isTrue);
      expect(find.text('Retry'), findsOneWidget);
      expect(t.getSize(find.byType(TextButton)).height, greaterThanOrEqualTo(48));
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(t, meetsGuideline(textContrastGuideline));
      await t.tap(find.text('Retry'));
      await t.pump();
      expect(api.calls, 1);
      h.dispose();
    });

    testWidgets('never checked shows the explicit "no alert shown does not mean no alert" text', (t) async {
      final c = fakeSession(api: _Api());
      c.overridesAttempted = true;
      await t.pumpWidget(_host(AlertsFreshnessBannerForTest(controller: c)));
      expect(find.textContaining('does not mean no alert'), findsOneWidget);
    });

    testWidgets('checking: no Retry button', (t) async {
      final c = fakeSession(api: _Api());
      await t.pumpWidget(_host(AlertsFreshnessBannerForTest(controller: c)));
      expect(find.text('Checking live city alerts...'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('translated: Spanish banner and Retry', (t) async {
      CurbL10n.use(CurbLocales.resolve('es', const []));
      final c = fakeSession(api: _Api());
      c.overridesAttempted = true;
      await t.pumpWidget(_host(AlertsFreshnessBannerForTest(controller: c)));
      expect(find.text('Reintentar'), findsOneWidget);
      expect(find.textContaining('Las alertas en vivo aún no'), findsOneWidget);
    });
  });

  group('curb sheet data-age lines', () {
    test('stale alerts and an old pack are both named; synthetic pack and unknown date are skipped', () {
      final c = fakeSession(api: _Api());
      c.overridesAttempted = true;
      c.overridesCheckedAt = _now.subtract(const Duration(hours: 9));
      c.packInfo = {'source': 'nyc-open-data', 'built_at': '2026-08-01T00:00:00Z'};
      final n = dataAgeNotes(c, nowUtc: _now);
      expect(n, hasLength(2));
      expect(n[0], startsWith('Live alerts not checked: last updated '));
      expect(n[1], contains('2026-08-01'));
      expect(n[1], contains('It may be out of date'));
      c.packInfo = {'source': 'nyc-open-data', 'built_at': '2026-11-20T00:00:00Z'};
      expect(dataAgeNotes(c, nowUtc: _now)[1], 'Street data built 2026-11-20.');
      c.packInfo = {'source': 'fixture-synthetic', 'built_at': '2026-08-01T00:00:00Z'};
      expect(dataAgeNotes(c, nowUtc: _now), hasLength(1));
      c.packInfo = {'source': 'nyc-open-data'};
      expect(dataAgeNotes(c, nowUtc: _now), hasLength(1));
    });
  });

  group('location blocked: Open settings', () {
    testWidgets('strip shows a 48 dp Open settings button that calls back; absent when not blocked', (t) async {
      var opened = 0;
      await t.pumpWidget(_host(StatusStripForTest(text: 'Location permission is blocked.', onOpenSettings: () => opened++)));
      expect(find.text('Open settings'), findsOneWidget);
      expect(t.getSize(find.byType(TextButton)).height, greaterThanOrEqualTo(48));
      await t.tap(find.text('Open settings'));
      expect(opened, 1);
      await t.pumpWidget(_host(const StatusStripForTest(text: 'Location permission is blocked.')));
      expect(find.text('Open settings'), findsNothing);
    });
    test('the label exists in all 7 languages', () {
      for (final tag in ['en', 'es', 'fr', 'ko', 'ru', 'zh', 'zh-Hant']) {
        expect(CurbL10n.forTag(tag).pinpointOpenSettings, isNotEmpty);
      }
    });
  });

  group('map key is localised', () {
    testWidgets('Korean labels, one spoken label', (t) async {
      CurbL10n.use(CurbLocales.resolve('ko', const []));
      await t.pumpWidget(_host(const MapKeyForTest(zones: true, transit: true)));
      expect(find.text('경기장 구역'), findsOneWidget);
      expect(find.text('Stadium area'), findsNothing);
    });
  });
}

bool _anyLive(WidgetTester t) {
  var found = false;
  void walk(SemanticsNode n) {
    if (n.hasFlag(SemanticsFlag.isLiveRegion)) found = true;
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }
  walk(t.binding.rootPipelineOwner.semanticsOwner!.rootSemanticsNode!);
  return found;
}
