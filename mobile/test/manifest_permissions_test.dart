import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  test('CAMERA is not declared: photos use the system camera app and the app never asks for it at run time', () {
    // Declaring it without requesting it makes ACTION_IMAGE_CAPTURE throw a SecurityException on Android 6+. If a future
    // in-app camera is added, request the permission at run time in the same change and update this test.
    expect(manifest.contains('android.permission.CAMERA'), isFalse);
    expect(Directory('lib').existsSync(), isTrue);
    final asksAtRunTime = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).any((f) {
      final t = f.readAsStringSync();
      return t.contains('Permission.camera');
    });
    expect(asksAtRunTime, isFalse, reason: 'a runtime camera request needs the manifest entry');
  });
}
