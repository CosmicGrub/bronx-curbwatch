import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/appearance.dart';
import 'package:bronx_curbwatch/core/settings/display_format.dart';
import 'package:flutter_test/flutter_test.dart';

import '../fake_session.dart';

void main() {
  setUp(DisplayFormat.reset);
  tearDown(() {
    DisplayFormat.reset();
    AppHaptics.enabled = false;
  });

  test('saved settings are loaded and applied at start-up', () async {
    final db = CountingDb()
      ..settings['s1.defaultArrivalMin'] = '30'
      ..settings['s1.speechRate'] = '0.8'
      ..settings['s1.timeFormat'] = '"h24"';
    final c = fakeSession(db: db);
    final ap = AppearanceNotifier();
    c.appearanceTarget = ap;
    await c.attachSettings();
    expect(c.arrival.offsetMin, 30);
    expect(c.voice.rate, 0.8);
    expect(DisplayFormat.timeFormat, TimeFormat.h24);
    expect(ap.value.timeFormat, TimeFormat.h24);
  });

  test('changes apply live: appearance, formatters, haptics, voice rate and default arrival, with no restart', () async {
    final c = fakeSession();
    final ap = AppearanceNotifier();
    c.appearanceTarget = ap;
    await c.attachSettings();
    expect(c.arrival.offsetMin, 0);
    await c.settings.update((s) => s.copyWith(themeMode: AppThemeMode.light, units: UnitSystem.imperial, haptics: true, speechRate: 0.9, defaultArrivalMin: 60, colorBlindSafe: true));
    expect(ap.value.themeMode, AppThemeMode.light);
    expect(ap.value.colorBlindSafe, isTrue);
    expect(DisplayFormat.units, UnitSystem.imperial);
    expect(AppHaptics.enabled, isTrue);
    expect(c.voice.rate, 0.9);
    expect(c.arrival.offsetMin, 60);
    await c.settings.resetAll();
    expect(ap.value, AppSettings.defaults);
    expect(DisplayFormat.units, UnitSystem.standard);
    expect(AppHaptics.enabled, isFalse);
    expect(c.voice.rate, 0.5);
  });

  test('quiet hours exposed to the alert scheduler follow the settings', () async {
    final c = fakeSession();
    await c.attachSettings();
    expect(c.quietHours.enabled, isFalse);
    await c.settings.update((s) => s.copyWith(quietHoursEnabled: true, quietStartMin: 60, quietEndMin: 120));
    expect(c.quietHours.enabled, isTrue);
    expect((c.quietHours.startMin, c.quietHours.endMin, c.quietHours.appliesToCritical), (60, 120, false));
  });

  test('ticket and hearing reminders can be turned off and arm nothing', () async {
    final c = fakeSession();
    await c.attachSettings();
    await c.settings.update((s) => s.copyWith(ticketReminders: false, hearingReminders: false));
    expect(await c.armTicketReminders('123', DateTime.utc(2030, 1, 1)), 0);
    expect(await c.armHearingReminders('123', DateTime.utc(2030, 1, 1)), 0);
  });
}
