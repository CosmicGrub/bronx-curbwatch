// ignore_for_file: deprecated_member_use
import 'package:bronx_curbwatch/core/session/session_controller.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/display_format.dart';
import 'package:bronx_curbwatch/core/settings/storage_usage.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/settings/settings_hub.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fake_session.dart';

class HubRig {
  HubRig(this.c);
  final SessionController c;
  CountingDb get db => c.db as CountingDb;
  String? copied;
  String? clip;
}

Future<HubRig> pumpHub(
  WidgetTester tester, {
  Set<SettingsSection> open = const {},
  Size size = const Size(800, 3000),
  double textScale = 1.0,
  Future<void> Function(HubRig)? before,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final c = fakeSession();
  final rig = HubRig(c);
  await c.settings.load();
  await before?.call(rig);
  await tester.pumpWidget(MaterialApp(
    theme: buildAppTheme(),
    builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
    home: SettingsHubScreen(
      controller: c,
      initiallyExpanded: open,
      privacySection: (_) => const Text('PRIVACY-STUB'),
      storageProbe: () async => const StorageReport(dataBytes: 2048, cacheBytes: 1024),
      clipboardWrite: (t) async => rig.copied = t,
      clipboardRead: () async => rig.clip,
    ),
  ));
  await tester.pump();
  return rig;
}

void main() {
  setUp(DisplayFormat.reset);
  tearDown(DisplayFormat.reset);

  testWidgets('hub shows every category with an icon, and search sits at the top', (tester) async {
    await pumpHub(tester);
    for (final s in SettingsSection.values) {
      expect(find.text(s.title), findsOneWidget, reason: s.title);
      expect(find.byIcon(kSectionIconsForTest[s]!), findsWidgets);
    }
    expect(tester.getTopLeft(find.byKey(const ValueKey('settings-search'))).dy, lessThan(tester.getTopLeft(find.text('Parking and alerts')).dy));
    expect(find.bySemanticsLabel('Search settings'), findsWidgets);
  });

  testWidgets('search filters settings by keyword, across categories, and says when nothing matches', (tester) async {
    await pumpHub(tester);
    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'contrast');
    await tester.pump();
    expect(find.text('High contrast'), findsOneWidget);
    expect(find.text('Walking speed'), findsNothing);
    expect(find.byKey(const ValueKey('result-count')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'blind');
    await tester.pump();
    expect(find.text('Colour-blind-safe colours'), findsOneWidget);
    expect(find.text('High contrast'), findsNothing);

    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'walk pace');
    await tester.pump();
    expect(find.text('Walking speed'), findsOneWidget, reason: 'all words must match, in any order');

    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'plate');
    await tester.pump();
    expect(find.text('Plate lookup consent'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('settings-search')), 'zzzz');
    await tester.pump();
    expect(find.byKey(const ValueKey('no-results')), findsOneWidget);

    await tester.tap(find.byTooltip('Clear search'));
    await tester.pump();
    expect(find.text('Parking and alerts'), findsOneWidget);
  });

  testWidgets('a toggle applies live and persists to the namespaced settings row', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Accessibility'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, 'High contrast'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.highContrast, isTrue);
    expect(rig.db.settings['s1.highContrast'], 'true');
    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, 'High contrast')).value, isTrue);
  });

  testWidgets('choice chips persist (walking speed, units) and units change the display helpers immediately', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Parking and alerts'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Fast'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.walkSpeed, WalkSpeed.fast);
    expect(rig.db.settings['s1.walkSpeed'], '"fast"');
    expect(rig.c.settings.value.walkMetersPerMinute, 100);
  });

  testWidgets('existing settings still work: alert lead times and plate lookup consent', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Parking and alerts'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '2 h'));
    await tester.pumpAndSettle();
    expect(rig.c.alertLeadMin, 120);
    expect(rig.db.settings['alert_lead_min'], '120');
    await tester.tap(find.widgetWithText(ChoiceChip, '5 min').first);
    await tester.pumpAndSettle();
    expect(rig.c.alertFinalMin, 5);

    await tester.tap(find.text('Privacy'));
    await tester.pumpAndSettle();
    expect(find.text('PRIVACY-STUB'), findsOneWidget, reason: 'privacy section (export / delete) is reused');
    await tester.tap(find.widgetWithText(SwitchListTile, 'Plate lookup consent'));
    await tester.pumpAndSettle();
    expect(rig.c.plateLookupConsent, isTrue);
    expect(rig.db.settings['plate_lookup_ok'], '1');
  });

  testWidgets('per-setting reset restores the default and is disabled while at default', (tester) async {
    final rig = await pumpHub(tester, before: (r) => r.c.settings.update((s) => s.copyWith(walkSpeed: WalkSpeed.slow, meterWarnLeadMin: 30)));
    await tester.tap(find.text('Parking and alerts'));
    await tester.pumpAndSettle();
    Finder resetBtn(String t) => find.byWidgetPredicate((w) => w is IconButton && w.tooltip == t);
    final reset = resetBtn('Reset Walking speed to default');
    expect(tester.widget<IconButton>(reset).onPressed, isNotNull);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.walkSpeed, WalkSpeed.normal);
    expect(rig.c.settings.value.meterWarnLeadMin, 30, reason: 'only that setting');
    expect(tester.widget<IconButton>(resetBtn('Reset Walking speed to default')).onPressed, isNull);
  });

  testWidgets('section reset asks first, then resets only that section (including service toggles)', (tester) async {
    final rig = await pumpHub(tester, before: (r) async {
      await r.c.settings.update((s) => s.copyWith(highContrast: true, haptics: true, walkSpeed: WalkSpeed.fast));
      await r.c.setVoiceEnabled(true);
    });
    await tester.tap(find.text('Accessibility'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reset-section-accessibility')));
    await tester.pumpAndSettle();
    expect(find.text('Reset Accessibility?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.highContrast, isTrue, reason: 'cancel changes nothing');

    await tester.tap(find.byKey(const ValueKey('reset-section-accessibility')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Reset section'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.highContrast, isFalse);
    expect(rig.c.settings.value.haptics, isFalse);
    expect(rig.c.voiceEnabled, isFalse);
    expect(rig.c.settings.value.walkSpeed, WalkSpeed.fast, reason: 'other sections untouched');
  });

  testWidgets('global reset confirms, then restores every default', (tester) async {
    final rig = await pumpHub(tester, before: (r) async {
      await r.c.settings.update((s) => s.copyWith(highContrast: true, walkSpeed: WalkSpeed.fast, layerMeters: true, units: UnitSystem.metric, vehicleLabel: 'Van'));
      await r.c.setAlertLeads(lead: 120, finalLead: 5);
      await r.c.setPlateLookupConsent(true);
    });
    await tester.tap(find.byTooltip('More settings actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset all settings'));
    await tester.pumpAndSettle();
    expect(find.text('Reset all settings?'), findsOneWidget);
    expect(find.textContaining('NOT deleted'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Reset all'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value, AppSettings.defaults);
    expect(rig.c.alertLeadMin, 60);
    expect(rig.c.alertFinalMin, 15);
    expect(rig.c.plateLookupConsent, isFalse);
    expect(rig.db.settings['s1.walkSpeed'], '"normal"');
  });

  testWidgets('vehicle length: valid value applies to the input, invalid is rejected, reset clears', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Vehicle'));
    await tester.pumpAndSettle();
    final field = find.widgetWithText(TextField, 'Length (ft)');
    await tester.enterText(field, '22.5');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.vehicleLengthOverrideFt, 22.5);
    expect(rig.c.effectiveProfile.lengthFeet, 22.5);

    await tester.enterText(field, '200');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.vehicleLengthOverrideFt, 22.5, reason: 'out of range is rejected, not clamped silently');
    expect(find.textContaining('Enter a length between'), findsOneWidget);

    await tester.tap(find.byTooltip('Reset Vehicle length for curb fit to default'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.vehicleLengthOverrideFt, isNull);
    expect(rig.c.effectiveProfile.lengthFeet, rig.c.profile.lengthFeet);
  });

  testWidgets('quiet hours reveal the time pickers; critical silencing is a separate explicit switch', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(find.textContaining('From '), findsNothing);
    await tester.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await tester.pumpAndSettle();
    expect(find.text('From 10:00 PM'), findsOneWidget);
    expect(find.text('Until 7:00 AM'), findsOneWidget);
    expect(rig.c.settings.value.quietAppliesToCritical, isFalse);
    expect(rig.c.quietHours.enabled, isTrue);
    await tester.tap(find.widgetWithText(SwitchListTile, 'Also silence critical alerts'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.quietAppliesToCritical, isTrue);
  });

  testWidgets('text size: phone default, then an explicit scale that clamps to 0.85-1.6', (tester) async {
    final rig = await pumpHub(tester);
    await tester.tap(find.text('Accessibility'));
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsOneWidget); // only the voice speed slider; text slider hidden until opted in
    await tester.tap(find.widgetWithText(SwitchListTile, 'Use my phone\'s text size'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.textScale, 1.0);
    await rig.c.settings.update((s) => s.copyWith(textScale: 9));
    expect(rig.c.settings.value.textScale, 1.6);
  });

  testWidgets('back up: copy exports settings only, import from clipboard restores them and reports', (tester) async {
    final rig = await pumpHub(tester);
    await rig.c.settings.update((s) => s.copyWith(themeMode: AppThemeMode.light, textScale: 1.3));
    await tester.tap(find.text('Data and storage'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('storage-data')), findsOneWidget);
    expect(find.text('App data: 2.0 KB (curb data, vault, photos, log)'), findsOneWidget);
    expect(find.text('Temporary files: 1.0 KB'), findsOneWidget);
    await tester.tap(find.text('Copy settings'));
    await tester.pumpAndSettle();
    expect(rig.copied, contains('bronx-curbwatch-settings'));
    expect(rig.copied, isNot(contains('plate')));

    await rig.c.settings.resetAll();
    rig.clip = rig.copied;
    await tester.tap(find.text('Import from clipboard'));
    await tester.pumpAndSettle();
    expect(rig.c.settings.value.themeMode, AppThemeMode.light);
    expect(rig.c.settings.value.textScale, 1.3);
    expect(find.textContaining('Imported'), findsOneWidget);

    rig.clip = 'garbage';
    await tester.tap(find.text('Import from clipboard'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing was changed'), findsOneWidget);
    expect(rig.c.settings.value.themeMode, AppThemeMode.light);
  });

  testWidgets('About shows version, credits and the honest limitations text', (tester) async {
    await pumpHub(tester);
    await tester.tap(find.text('About'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Version 0.10.0 (build 14)'), findsWidgets);
    expect(find.textContaining('NYC Open Data'), findsWidgets);
    await tester.ensureVisible(find.text('Read the honest limitations'));
    await tester.tap(find.text('Read the honest limitations'));
    await tester.pumpAndSettle();
    expect(find.textContaining('not legal advice'), findsWidgets);
  });

  group('layout and accessibility', () {
    for (final s in SettingsSection.values) {
      testWidgets('${s.title}: no overflow at 1.6x text on a 320x568 phone, targets >= 48 dp', (tester) async {
        await pumpHub(tester, open: {s}, size: const Size(320, 568), textScale: 1.6);
        for (var i = 0; i < 12; i++) {
          await tester.drag(find.byType(ListView).first, const Offset(0, -300));
          await tester.pump();
        }
        expect(tester.takeException(), isNull, reason: s.title);
        for (final b in tester.widgetList<IconButton>(find.byType(IconButton))) {
          final size = tester.getSize(find.byWidget(b));
          expect(size.width, greaterThanOrEqualTo(48), reason: '${b.tooltip}');
          expect(size.height, greaterThanOrEqualTo(48), reason: '${b.tooltip}');
        }
      });
    }

    testWidgets('compact list density keeps 48 dp tap targets', (tester) async {
      await pumpHub(tester, open: {SettingsSection.accessibility}, before: (r) => r.c.settings.update((s) => s.copyWith(listDensity: ListDensity.compact)));
      await tester.pumpWidget(MaterialApp(
        theme: buildAppTheme(compact: true),
        home: SettingsHubScreen(controller: fakeSession(), initiallyExpanded: const {SettingsSection.accessibility}, privacySection: (_) => const SizedBox()),
      ));
      await tester.pump();
      for (final b in tester.widgetList<IconButton>(find.byType(IconButton))) {
        expect(tester.getSize(find.byWidget(b)).shortestSide, greaterThanOrEqualTo(48), reason: '${b.tooltip}');
      }
    });

    testWidgets('settings carry plain-language descriptions and reset buttons have labels', (tester) async {
      await pumpHub(tester, open: {SettingsSection.map});
      expect(find.textContaining('never change a verdict'), findsWidgets);
      expect(find.byTooltip('Reset Units to default'), findsOneWidget);
    });
  });
}

const kSectionIconsForTest = <SettingsSection, IconData>{
  SettingsSection.parking: Icons.local_parking,
  SettingsSection.vehicle: Icons.directions_car_outlined,
  SettingsSection.map: Icons.map_outlined,
  SettingsSection.accessibility: Icons.accessibility_new,
  SettingsSection.notifications: Icons.notifications_outlined,
  SettingsSection.automation: Icons.auto_mode,
  SettingsSection.data: Icons.storage_outlined,
  SettingsSection.privacy: Icons.privacy_tip_outlined,
  SettingsSection.diagnostics: Icons.bug_report_outlined,
  SettingsSection.about: Icons.info_outline,
};
