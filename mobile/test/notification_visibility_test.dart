import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Lock-screen guard: every Android notification built in Dart must say `visibility: ...private`
/// explicitly, and nothing may be `public` (street names and times must stay off the lock screen).
void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('no notification is public', () {
    for (final f in files) {
      expect(f.readAsStringSync().contains('NotificationVisibility.public'), isFalse, reason: f.path);
      expect(f.readAsStringSync().contains('NotificationVisibility.secret'), isFalse, reason: f.path);
    }
  });

  test('every static AndroidNotificationDetails declares private visibility', () {
    final re = RegExp(r'AndroidNotificationDetails\(([\s\S]*?)\n\s*\);');
    var seen = 0;
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in re.allMatches(src)) {
        seen++;
        final body = m.group(1)!;
        expect(body.contains('visibility:'), isTrue, reason: '${f.path}: ${body.split('\n').first}');
        expect(body.contains('NotificationVisibility.private') || body.contains('.visibility'), isTrue, reason: f.path);
      }
    }
    expect(seen, greaterThanOrEqualTo(4));
  });

  test('the move-by notice is an ordinary private ongoing notification, never a Live Update', () {
    final src = File('lib/core/notifications/alarm_scheduler.dart').readAsStringSync();
    final m = RegExp(r"'curb_ongoing'[\s\S]*?\n\s*\);").firstMatch(src)!.group(0)!;
    expect(m.contains('NotificationVisibility.private'), isTrue);
    expect(m.contains('ongoing: true'), isTrue);
    for (final f in files) {
      final t = f.readAsStringSync();
      expect(t.contains('requestPromotedOngoing') || t.contains('ProgressStyle') || t.contains('LiveUpdate'), isFalse, reason: f.path);
    }
  });
}
