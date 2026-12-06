import 'package:bronx_curbwatch/core/util/clipboard_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late String clip;
  late DateTime t;
  setUp(() {
    clip = '';
    t = DateTime(2026, 12, 6, 12);
    ClipboardGuard.resetForTest();
    ClipboardGuard.read = () async => clip;
    ClipboardGuard.write = (s) async => clip = s;
    ClipboardGuard.now = () => t;
  });

  test('our text is removed once its time is up', () async {
    await ClipboardGuard.copy('Street: X', after: const Duration(minutes: 3));
    expect(clip, 'Street: X');
    t = t.add(const Duration(minutes: 2));
    await ClipboardGuard.sweep();
    expect(clip, 'Street: X', reason: 'not yet expired');
    t = t.add(const Duration(minutes: 2));
    await ClipboardGuard.sweep();
    expect(clip, '');
    expect(ClipboardGuard.armed, isFalse);
  });

  test('something the person copied since is never cleared', () async {
    await ClipboardGuard.copy('Street: X', after: const Duration(minutes: 1));
    clip = 'my own note';
    t = t.add(const Duration(minutes: 5));
    await ClipboardGuard.sweep();
    expect(clip, 'my own note');
  });

  test('a failing clipboard read is swallowed and disarms', () async {
    await ClipboardGuard.copy('a', after: const Duration(minutes: 1));
    ClipboardGuard.read = () async => throw StateError('background read refused');
    t = t.add(const Duration(minutes: 2));
    await ClipboardGuard.sweep();
    expect(ClipboardGuard.armed, isFalse);
  });

  test('sweep with nothing armed does nothing', () async {
    clip = 'keep';
    await ClipboardGuard.sweep();
    expect(clip, 'keep');
  });
}
