import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// flutter_secure_storage holds the database key, the photo key, the report token and the profile-lock secret. Per the
/// package changelog, 10.0 made resetOnError default to true (an unreadable key store wipes it) and 11.0 makes data written
/// by the old algorithms unusable unless the app went through 10 first. See docs/MASTERFILE.md section 41b.
void main() {
  test('flutter_secure_storage stays on a safe path: ^9 now; a move to 10+ needs resetOnError off and an on-device check first', () {
    final pub = File('pubspec.yaml').readAsStringSync();
    final m = RegExp(r'flutter_secure_storage:\s*\^?(\d+)\.').firstMatch(pub);
    expect(m, isNotNull);
    final major = int.parse(m!.group(1)!);
    expect(major, lessThanOrEqualTo(10), reason: 'going straight to 11 makes old keys unreadable; upgrade through 10 first');
    if (major >= 10) {
      final src = File('lib/core/storage/device_profile_repository.dart').readAsStringSync();
      expect(src, contains('resetOnError: false'), reason: 'the 10.x default wipes the store on a read error, taking the vault key with it');
      expect(src, contains('migrateOnAlgorithmChange'));
    }
  });
}
