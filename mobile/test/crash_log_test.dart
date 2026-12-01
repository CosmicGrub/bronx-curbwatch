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
}
