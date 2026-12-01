import 'dart:io';

import 'package:bronx_curbwatch/features/settings/settings_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// The About screen's version is a compile-time constant (settings_registry.dart). pubspec.yaml is the single source of
/// truth, so this test fails the moment the two drift (bump pubspec, forget the constants, or the reverse).
void main() {
  final m = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:[-+.\w]*?)?)\+(\d+)\s*$', multiLine: true)
      .firstMatch(File('pubspec.yaml').readAsStringSync());

  test('pubspec.yaml carries a parseable version+build', () {
    expect(m, isNotNull, reason: 'pubspec.yaml must contain "version: X.Y.Z+N"');
  });

  test('kAppVersionName / kAppBuildNumber equal pubspec version and build', () {
    expect(kAppVersionName, m!.group(1), reason: 'bump kAppVersionName in settings_registry.dart together with pubspec.yaml');
    expect(kAppBuildNumber, m.group(2), reason: 'bump kAppBuildNumber in settings_registry.dart together with pubspec.yaml');
  });

  test('the constants are the only place About reads a version from', () {
    final src = File('lib/features/settings/settings_registry.dart').readAsStringSync();
    final literals = RegExp(r"'(\d+\.\d+\.\d+)'").allMatches(src).map((x) => x.group(1)).toSet();
    expect(literals, {kAppVersionName}, reason: 'no second hard-coded version literal may exist in the registry');
  });
}
