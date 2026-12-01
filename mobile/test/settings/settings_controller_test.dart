import 'dart:convert';

import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/settings_controller.dart';
import 'package:bronx_curbwatch/core/settings/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';

class MemStore implements SettingsStore {
  final Map<String, String> m = {};
  bool failWrites = false;
  @override
  Future<String?> read(String key) async => m[key];
  @override
  Future<void> write(String key, String value) async {
    if (failWrites) throw StateError('disk full');
    m[key] = value;
  }
}

SettingsController make(MemStore s, [List<String>? log]) => SettingsController(store: s, logProblem: (m) => log?.add(m));

void main() {
  test('namespaced keys: only s1.* rows are written, never legacy keys', () async {
    final s = MemStore();
    final c = make(s);
    await c.load();
    await c.update((v) => v.copyWith(highContrast: true));
    expect(s.m['s1.highContrast'], 'true');
    expect(s.m['s1.v'], '1');
    expect(s.m.keys.every((k) => k.startsWith('s1.')), isTrue);
  });

  test('changes apply live: listeners fire before the write finishes, and persist across a reload', () async {
    final s = MemStore();
    final c = make(s);
    await c.load();
    var n = 0;
    c.addListener(() => n++);
    final f = c.update((v) => v.copyWith(walkSpeed: WalkSpeed.fast, textScale: 1.4));
    expect(c.value.walkSpeed, WalkSpeed.fast); // visible immediately
    expect(n, 1);
    await f;
    final c2 = make(s);
    await c2.load();
    expect(c2.value.walkSpeed, WalkSpeed.fast);
    expect(c2.value.textScale, 1.4);
  });

  test('a no-op update does not notify or write', () async {
    final s = MemStore();
    final c = make(s);
    await c.load();
    await c.flush();
    s.m.clear();
    var n = 0;
    c.addListener(() => n++);
    await c.update((v) => v);
    expect(n, 0);
    expect(s.m, isEmpty);
  });

  test('writes are ordered: rapid updates end with the last value', () async {
    final s = MemStore();
    final c = make(s);
    await c.load();
    for (final x in [1.0, 1.1, 1.2, 1.3]) {
      unawaited(c.update((v) => v.copyWith(textScale: x)));
    }
    await c.flush();
    expect(jsonDecode(s.m['s1.textScale']!), 1.3);
  });

  test('corrupt stored values fall back to defaults and are logged without the raw value', () async {
    final s = MemStore()
      ..m['s1.walkSpeed'] = '"ludicrous-speed-secret"'
      ..m['s1.textScale'] = '{not json'
      ..m['s1.highContrast'] = 'true'
      ..m['s1.futureKey'] = '1';
    final log = <String>[];
    final c = make(s, log);
    await c.load();
    expect(c.value.walkSpeed, WalkSpeed.normal);
    expect(c.value.textScale, isNull);
    expect(c.value.highContrast, isTrue);
    expect(log.length, 2);
    expect(log.join(), isNot(contains('ludicrous')));
    expect(log.join(), contains('walkSpeed'));
  });

  test('a failing store never throws: values stay in memory and the failure is logged', () async {
    final s = MemStore()..failWrites = true;
    final log = <String>[];
    final c = make(s, log);
    await c.load();
    await c.update((v) => v.copyWith(haptics: true));
    expect(c.value.haptics, isTrue);
    expect(log.any((m) => m.contains('could not save')), isTrue);
  });

  test('missing rows (fresh install or an older app version) load the defaults and stamp the version', () async {
    final s = MemStore();
    final c = make(s);
    await c.load();
    expect(c.value, AppSettings.defaults);
    await c.flush();
    expect(s.m['s1.v'], '1');
  });

  group('reset', () {
    test('section reset only changes that section', () async {
      final c = make(MemStore());
      await c.load();
      await c.update((v) => v.copyWith(highContrast: true, walkSpeed: WalkSpeed.slow, layerMeters: true));
      await c.resetSection(SettingsSection.accessibility);
      expect(c.value.highContrast, isFalse);
      expect(c.value.walkSpeed, WalkSpeed.slow);
      expect(c.value.layerMeters, isTrue);
    });

    test('global reset restores every default and persists them', () async {
      final s = MemStore();
      final c = make(s);
      await c.load();
      await c.update((v) => v.copyWith(highContrast: true, walkSpeed: WalkSpeed.slow, vehicleLengthOverrideFt: 30, vehicleLabel: 'Van'));
      await c.resetAll();
      expect(c.value, AppSettings.defaults);
      final c2 = make(s);
      await c2.load();
      expect(c2.value, AppSettings.defaults);
    });

    test('resetInMemory (after Delete all my data) shows defaults without touching the store', () async {
      final s = MemStore();
      final c = make(s);
      await c.load();
      await c.update((v) => v.copyWith(haptics: true));
      s.m.clear();
      c.resetInMemory();
      expect(c.value, AppSettings.defaults);
      expect(s.m, isEmpty);
    });
  });

  group('export and import', () {
    test('export holds settings only: no plate, photo, ticket, location or secret fields', () async {
      final c = make(MemStore());
      await c.load();
      final text = c.exportJson();
      final j = jsonDecode(text) as Map<String, Object?>;
      expect(j['app'], 'bronx-curbwatch-settings');
      expect(j['version'], 1);
      final keys = (j['settings'] as Map).keys.cast<String>().toSet();
      expect(keys, AppSettings.allFields.toSet());
      // Only on/off switches may mention tickets, hearings or photos (ticket/hearing reminders; whether photos are geotagged);
      // nothing identifies a plate, a photo, a place or a secret.
      const allowed = {'ticketReminders', 'hearingReminders', 'geotagPhotos', 'parkRecord'};
      for (final bad in ['plate', 'photo', 'ticket', 'summons', 'lat', 'lng', 'token', 'secret', 'key', 'vin']) {
        expect(keys.where((k) => !allowed.contains(k) && k.toLowerCase().contains(bad)), isEmpty, reason: bad);
      }
    });

    test('export then import on another install reproduces the settings', () async {
      final a = make(MemStore());
      await a.load();
      await a.update((v) => v.copyWith(themeMode: AppThemeMode.light, units: UnitSystem.metric, textScale: 1.25, vehicleLengthOverrideFt: 18.5, vehicleLabel: 'Blue Civic', layerGarages: true));
      final b = make(MemStore());
      await b.load();
      final r = await b.importJson(a.exportJson());
      expect(r.ok, isTrue);
      expect(b.value, a.value);
    });

    test('garbage, wrong app and newer versions are rejected and change nothing', () async {
      final c = make(MemStore());
      await c.load();
      await c.update((v) => v.copyWith(haptics: true));
      for (final bad in ['not json', '[]', '{"app":"other","version":1,"settings":{}}', '{"app":"bronx-curbwatch-settings","version":99,"settings":{}}', '{"app":"bronx-curbwatch-settings","version":1}']) {
        final r = await c.importJson(bad);
        expect(r.ok, isFalse, reason: bad);
      }
      expect(c.value.haptics, isTrue);
    });

    test('partial file changes only the keys it names; unknown keys ignored; invalid values repaired and logged', () async {
      final log = <String>[];
      final c = make(MemStore(), log);
      await c.load();
      await c.update((v) => v.copyWith(haptics: true));
      final r = await c.importJson(jsonEncode({
        'app': 'bronx-curbwatch-settings',
        'version': 1,
        'settings': {'walkSpeed': 'fast', 'textScale': 50, 'mystery': true, 'plate': 'ABC1234'},
      }));
      expect(r.ok, isTrue);
      expect(c.value.walkSpeed, WalkSpeed.fast);
      expect(c.value.textScale, AppSettings.maxTextScale);
      expect(c.value.haptics, isTrue, reason: 'not in the file, so unchanged');
      expect(r.ignored, unorderedEquals(['mystery', 'plate']));
      expect(r.repaired, isNotEmpty);
      expect(log.join(), isNot(contains('ABC1234')));
    });
  });
}

void unawaited(Future<void> f) {}
