// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/dispute.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/verdict_hero.dart';
import 'package:bronx_curbwatch/features/settings/language_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fake_session.dart';
import '../helpers.dart';

Map<String, dynamic> _arb(String name) => jsonDecode(File('lib/l10n/$name.arb').readAsStringSync()) as Map<String, dynamic>;

/// ARB file stem for a registry tag: es -> app_es, zh-Hans -> app_zh, zh-Hant -> app_zh_Hant.
String _stem(CurbLocale l) => switch (l.tag) {
      'zh-Hans' => 'app_zh',
      'zh-Hant' => 'app_zh_Hant',
      _ => 'app_${l.tag.replaceAll('-', '_')}',
    };

Set<String> _args(String msg) => {for (final m in RegExp(r'(?<![\w=])\{(\w+)(?:\}|,)').allMatches(msg)) m.group(1)!};

CurbVerdict _verdict(DateTime? moveBy) => CurbVerdict(
      verdict: moveBy == null ? Verdict.allowed : Verdict.restricted,
      headline: 'x',
      findings: const [],
      governing: null,
      moveBy: moveBy,
      graceUntil: null,
      meterPlan: null,
      fits: true,
      usableFeet: 100,
      requiredFeet: 18,
      sweeperMythLocked: false,
    );

void main() {
  final shipped = [for (final l in CurbLocales.all) if (CurbLocales.isShipped(l) && l.tag != 'en') l];
  final en = _arb('app_en');
  final safetyKeys = [for (final k in en.keys) if (!k.startsWith('@') && (en['@$k'] as Map?)?['x-safety'] == true) k];
  final allKeys = [for (final k in en.keys) if (!k.startsWith('@')) k];

  setUp(() => CurbL10n.configure(''));
  tearDown(() => CurbL10n.configure(''));

  group('shipped languages are complete and honest', () {
    test('shippedTags are exactly the languages that have an ARB file (plus English)', () {
      final files = Directory('lib/l10n').listSync().map((e) => e.path.split('/').last).where((n) => n.startsWith('app_') && n.endsWith('.arb')).map((n) => n.substring(0, n.length - 4)).toSet();
      expect(files, {'app_en', for (final l in shipped) _stem(l)}, reason: 'an ARB file without a shipped tag (or the reverse) is a half-shipped language');
    });

    for (final l in shipped) {
      test('${l.tag}: has every key including all ${safetyKeys.length} safety keys, no empty text', () {
        final a = _arb(_stem(l));
        for (final k in allKeys) {
          expect(a[k], isA<String>(), reason: '${l.tag} lacks $k');
          expect((a[k] as String).trim(), isNotEmpty, reason: '${l.tag} empty $k');
        }
        for (final k in safetyKeys) {
          expect(a.containsKey(k), isTrue, reason: 'safety key $k missing in ${l.tag}');
        }
      });

      test('${l.tag}: placeholders match English, digits are Western', () {
        final a = _arb(_stem(l));
        for (final k in allKeys) {
          expect(_args(a[k] as String), _args(en[k] as String), reason: '${l.tag}.$k');
          expect(RegExp('[٠-٩۰-۹০-৯०-९]').hasMatch(a[k] as String), isFalse, reason: '${l.tag}.$k has non-Western digits');
        }
      });

      test('${l.tag}: is flagged as a machine translation, never reviewed or certified', () {
        final rows = File('../tools/i18n/REVIEW_STATUS.csv').readAsLinesSync().where((r) => r.contains('lib/l10n/${_stem(l)}.arb'));
        expect(rows, isNotEmpty);
        for (final r in rows) {
          expect(r.split(',').any((c) => c == 'machine'), isTrue, reason: r);
          expect(r.contains('reviewed') && !r.contains('safety_strings_reviewed'), isFalse);
          expect(l.badge, isNot(LangBadge.original));
        }
      });

      test('${l.tag}: the English-governs note is present and the do-not-translate names survive', () {
        final a = _arb(_stem(l));
        expect((a['englishGovernsNote'] as String).length, greaterThan(10));
        expect(a['appName'], 'Bronx CurbWatch');
        expect(a['alarmTicketBody'], isNot(en['alarmTicketBody']));
      });
    }
  });

  group('English default is unchanged', () {
    test('no setting means English text', () {
      expect(CurbL10n.current.tag, 'en');
      expect(CurbColors.labelForVerdict(Verdict.allowed), 'No restriction found');
      expect(CurbColors.labelForVerdict(Verdict.restricted), 'Restricted soon');
      expect(CurbColors.labelForVerdict(Verdict.forbidden), 'No parking');
      expect(RuleCategory.noStanding.label, 'No Standing');
      expect(DisputeStageProbe.paid, 'Paid');
      expect(Citations.grace, '34 RCNY § 4-08 (5-minute grace)');
    });
    test('unknown, empty and unshipped values fall back to English', () {
      for (final v in ['', 'en', 'xx', 'yi', 'ar', 'en-XS']) {
        CurbL10n.configure(v);
        expect(CurbL10n.current.tag, 'en', reason: v);
      }
    });
  });

  group('language switching', () {
    test('verdict words and categories follow the language, verdicts never change', () {
      nycClockInit();
      final base = _eval();
      for (final l in shipped) {
        CurbL10n.configure(l.tag);
        expect(CurbColors.labelForVerdict(Verdict.forbidden), isNot('No parking'), reason: l.tag);
        final v = _eval();
        expect((v.verdict, v.moveBy, v.graceUntil, v.findings.length), (base.verdict, base.moveBy, base.graceUntil, base.findings.length), reason: l.tag);
        expect(v.headline, isNot(base.headline), reason: l.tag);
      }
    });

    test('sign words always keep the English wording beside the translation', () {
      for (final l in shipped) {
        CurbL10n.configure(l.tag);
        expect(RuleCategory.noStopping.label, contains('NO STOPPING'), reason: l.tag);
        expect(RuleCategory.noStanding.label, contains('NO STANDING'), reason: l.tag);
        expect(RuleCategory.noParking.label, contains('NO PARKING'), reason: l.tag);
      }
    });

    test('notification titles and bodies switch language, times and numbers stay as formatted', () {
      nycClockInit();
      final now = wed(12);
      List<PlannedAlarm> plan() => AlarmPlanner.plan(
          session: ParkingSession(id: 's', segmentId: 'S1', lat: 40.85, lng: -73.88, startedAt: NycClock.toInstant(now), source: SessionSource.manual, paidUntil: NycClock.toInstant(wed(13))),
          verdict: _verdict(wed(18)),
          permits: const [],
          wallNow: now);
      final english = plan();
      for (final l in shipped) {
        CurbL10n.configure(l.tag);
        final p = plan();
        expect(p.map((a) => a.kind), english.map((a) => a.kind), reason: 'same alarms in ${l.tag}');
        expect(p.map((a) => a.whenWall), english.map((a) => a.whenWall), reason: 'same moments in ${l.tag}');
        for (var i = 0; i < p.length; i++) {
          expect(p[i].title, isNot(english[i].title), reason: '${l.tag} ${p[i].kind}');
          expect(p[i].title.trim(), isNotEmpty);
        }
        expect(p.firstWhere((a) => a.kind == AlarmKind.meterWarn15).title, contains('15'));
      }
    });
  });

  group('picker and notes', () {
    testWidgets('picker lists English, every shipped language by its own name, device language and the machine-translation notice', (t) async {
      final c = fakeSession();
      await c.settings.load();
      await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: LanguagePicker(controller: c)))));
      expect(find.text('English'), findsOneWidget);
      expect(find.text('Use device language'), findsOneWidget);
      for (final l in shipped) {
        expect(find.byKey(ValueKey('lang-${l.tag}')), findsOneWidget, reason: l.tag);
      }
      expect(find.byKey(const ValueKey('lang-yi')), findsNothing, reason: 'unshipped languages are hidden');
      expect(find.textContaining('machine-made and not certified'), findsOneWidget);
      expect(find.textContaining('Dictionary-checked machine translation'), findsWidgets);
      expect(find.textContaining('Reviewed'), findsNothing);
      expect(find.textContaining('Certified'), findsNothing);
      await t.tap(find.byKey(const ValueKey('lang-es')));
      await t.pumpAndSettle();
      expect(c.settings.value.langOverride, 'es');
      CurbL10n.configure(c.settings.value.langOverride);
      await t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: LanguagePicker(controller: c)))));
      expect(find.text('Idioma'), findsOneWidget);
      expect(find.textContaining('Translations are machine-made and not certified'), findsOneWidget, reason: 'English notice stays beside the translated one');
      await t.tap(find.byKey(const ValueKey('lang-en')));
      await t.pumpAndSettle();
      expect(c.settings.value.langOverride, '');
    });

    testWidgets('verdict hero shows the English-governs note only when a translation is active', (t) async {
      nycClockInit();
      final v = _eval();
      Future<void> pump() => t.pumpWidget(MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: VerdictHero(verdict: v, nowWall: wed(12))))));
      await pump();
      expect(find.byKey(const ValueKey('english-governs')), findsNothing, reason: 'English users see no change');
      for (final l in shipped) {
        CurbL10n.configure(l.tag);
        await pump();
        expect(find.byKey(const ValueKey('english-governs')), findsOneWidget, reason: l.tag);
        expect(find.text('Machine translation. If it differs from the English, the English is correct.'), findsOneWidget, reason: '${l.tag}: English sentence is shown too');
        expect(find.byKey(const ValueKey('verdict-answer')), findsOneWidget);
      }
    });
  });

  test('langOverride validation accepts shipped tags and repairs junk', () {
    expect(const AppSettings(langOverride: 'es').langOverride, 'es');
    expect(CurbLocales.resolve('device', const [Locale('es', 'US')]).tag, 'es');
    expect(CurbLocales.resolve('device', [Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant', countryCode: 'TW')]).tag, 'zh-Hant');
    expect(CurbLocales.resolve('device', const [Locale('zh', 'CN')]).tag, 'zh-Hans');
    expect(CurbLocales.resolve('device', const [Locale('de')]).tag, 'en');
  });
}

// Tiny local helpers so this file reads on its own.
void nycClockInit() => NycClock.ensureInitialized();

class DisputeStageProbe {
  static String get paid => DisputeStage.paid.label;
}

CurbVerdict _eval() => RuleEvaluator.evaluate(EvalInput(
    segment: seg(), rules: [rule(RuleCategory.noParking, start: 480, end: 1080)], profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: wed(12), overrides: quiet(wed(12)), overlays: const []));
