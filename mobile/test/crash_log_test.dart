import 'dart:async';
import 'dart:io';

import 'package:bronx_curbwatch/core/diagnostics/crash_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('crashlog');
    CrashLog.useFileForTesting(File('${dir.path}/log.txt'));
  });
  tearDown(() {
    CrashLog.useFileForTesting(null);
    dir.deleteSync(recursive: true);
  });

  test('recordError writes kind and message', () async {
    CrashLog.recordError('311 status lookup', StateError('boom'), StackTrace.current);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final text = await CrashLog.read();
    expect(text, contains('311 status lookup'));
    expect(text, contains('boom'));
  });

  test('plain connectivity failures are not logged', () async {
    CrashLog.recordError('x', const SocketException('offline'), null);
    CrashLog.recordError('x', TimeoutException('slow'), null);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(await CrashLog.read(), isEmpty);
    expect(CrashLog.isOfflineError(StateError('real bug')), isFalse);
  });

  test('200 concurrent records are all kept intact and in order', () async {
    await Future.wait([for (var i = 0; i < 200; i++) CrashLog.record('k$i', 'msg-$i', null)]);
    final text = await CrashLog.read();
    expect('---\n'.allMatches(text).length, 200);
    var last = -1;
    for (var i = 0; i < 200; i++) {
      final at = text.indexOf('] k$i: msg-$i\n');
      expect(at, greaterThan(last), reason: 'entry $i missing or out of order');
      last = at;
    }
  });

  test('log is rotated on entry boundaries and never exceeds the cap', () async {
    final big = 'x' * 4000;
    for (var i = 0; i < 120; i++) {
      await CrashLog.record('big$i', big, null);
    }
    final f = File('${dir.path}/log.txt');
    final total = f.lengthSync() + File('${f.path}.1').lengthSync();
    expect(total, lessThanOrEqualTo(200 * 1024 + 4200));
    final text = await CrashLog.read();
    // Every kept entry is whole: starts with '[' and ends with the separator.
    expect(text.startsWith('['), isTrue);
    expect(text.endsWith('---\n'), isTrue);
    expect(text, contains('big119'));
    expect(text, isNot(contains('big0:')));
    expect('['.allMatches(text).length, '---\n'.allMatches(text).length);
  });

  test('scrubbing still applies and an oversized entry is cut without splitting a surrogate pair', () async {
    await CrashLog.record('lookup', 'GET https://data.cityofnewyork.us/x?plate=ABC1234 failed', null);
    await CrashLog.record('emoji', '\u{1F697}' * 6000, null);
    final text = await CrashLog.read();
    expect(text, isNot(contains('ABC1234')));
    final cut = text.substring(text.indexOf('emoji:'));
    for (final u in cut.codeUnits) {
      expect(u == 0xFFFD, isFalse);
    }
    expect(cut, contains('(cut)'));
    // No lone high surrogate right before the marker.
    final i = cut.indexOf('...(cut)');
    expect(cut.codeUnitAt(i - 1) & 0xFC00, isNot(0xD800));
  });

  test('clear removes live and rotated files', () async {
    final big = 'y' * 4000;
    for (var i = 0; i < 60; i++) {
      await CrashLog.record('c$i', big, null);
    }
    await CrashLog.clear();
    expect(await CrashLog.read(), isEmpty);
    expect(File('${dir.path}/log.txt.1').existsSync(), isFalse);
  });
}
