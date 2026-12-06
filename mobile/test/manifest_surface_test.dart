import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the app's entry points and backup posture. Adding an exported component, or loosening backup,
/// must be a deliberate change that updates this test (see research/COUNCIL_REVIEW.md, item C7).
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  final rules = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();

  final comp = RegExp(r'<(activity-alias|activity|service|receiver|provider)\b([\s\S]*?)(/>|>)');
  final components = [
    for (final m in comp.allMatches(manifest))
      (kind: m.group(1)!, attrs: m.group(2)!, name: RegExp(r'android:name="([^"]+)"').firstMatch(m.group(2)!)?.group(1))
  ];

  test('every component declares android:exported explicitly', () {
    expect(components.length, greaterThan(5));
    for (final c in components) {
      expect(c.attrs.contains('android:exported='), isTrue, reason: '${c.kind} ${c.name}');
    }
  });

  test('only the known entry points are exported', () {
    final exported = {
      for (final c in components)
        if (c.attrs.contains('android:exported="true"')) c.name
    };
    // .ParkTileService (wave A2, council D2): the Quick Settings tile must be exported for the system to bind it; it is protected by
    // BIND_QUICK_SETTINGS_TILE (checked below), has a fixed label, and only opens the app's own confirmation.
    expect(exported, {'.MainActivity', 'ViewPermissionUsageActivity', '.auto.CurbWatchCarAppService', '.ParkTileService'});
  });

  test('the permission-usage alias is protected by the system permission', () {
    final alias = components.firstWhere((c) => c.kind == 'activity-alias');
    expect(alias.attrs.contains('android:permission="android.permission.START_VIEW_PERMISSION_USAGE"'), isTrue);
  });

  test('the Quick Settings tile can only be bound by the system and carries no state', () {
    final tile = components.firstWhere((c) => c.name == '.ParkTileService');
    expect(tile.attrs.contains('android:permission="android.permission.BIND_QUICK_SETTINGS_TILE"'), isTrue);
    final src = File('android/app/src/main/kotlin/com/bronxcurbwatch/ParkTileService.kt').readAsStringSync();
    expect(src.contains('unlockAndRun'), isTrue, reason: 'acts only on an unlocked phone');
    for (final banned in ['lat', 'lng', 'displayName', 'plate', 'subtitle']) {
      expect(src.contains(banned), isFalse, reason: 'tile must not carry $banned');
    }
  });

  test('shortcut labels name no street, plate or position', () {
    final strings = File('android/app/src/main/res/values/strings.xml').readAsStringSync();
    for (final k in ['shortcut_park_short', 'shortcut_park_long', 'tile_park_label']) {
      final v = RegExp('name="$k">([^<]*)<').firstMatch(strings)!.group(1)!;
      expect(RegExp(r'\d').hasMatch(v), isFalse, reason: k);
      expect(RegExp(r'\b(street|st|ave|avenue|blvd|road|rd)\b', caseSensitive: false).hasMatch(v), isFalse, reason: k);
    }
    final sc = File('android/app/src/main/res/xml/shortcuts.xml').readAsStringSync();
    expect(sc.contains('CONFIRM_PARK'), isTrue);
    expect(sc.contains('targetPackage="com.bronxcurbwatch"'), isTrue);
  });

  test('no content provider is declared (nothing to share data through)', () {
    expect(components.where((c) => c.kind == 'provider'), isEmpty);
  });

  test('backup is off everywhere', () {
    expect(manifest.contains('android:allowBackup="false"'), isTrue);
    expect(manifest.contains('android:fullBackupContent="false"'), isTrue);
    expect(manifest.contains('android:dataExtractionRules="@xml/data_extraction_rules"'), isTrue);
    for (final section in ['cloud-backup', 'device-transfer']) {
      final block = RegExp('<$section>([\\s\\S]*?)</$section>').firstMatch(rules)!.group(1)!;
      for (final d in ['root', 'file', 'database', 'sharedpref', 'external']) {
        expect(block.contains('domain="$d" path="."'), isTrue, reason: '$section excludes $d');
      }
      expect(block.contains('<include'), isFalse, reason: '$section must not include anything');
    }
  });

  test('the app is not debuggable and does not allow cleartext traffic', () {
    expect(manifest.contains('android:debuggable="true"'), isFalse);
    expect(manifest.contains('usesCleartextTraffic="true"'), isFalse);
  });
}
