import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/keep_awake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reference counted: screen stays on until the last holder releases', () async {
    final calls = <Object?>[];
    const ch = MethodChannel('test/screen');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add((c.method, (c.arguments as Map)['on']));
      return null;
    });
    final k = KeepAwake(channel: ch, supported: () => true);
    await k.acquire();
    await k.acquire();
    await k.release();
    expect(calls, [('setKeepOn', true)]);
    await k.release();
    expect(calls, [('setKeepOn', true), ('setKeepOn', false)]);
    await k.release(); // extra release is harmless
    expect(k.holders, 0);
  });

  test('unsupported platform and missing native half never throw', () async {
    final off = KeepAwake(supported: () => false);
    await off.acquire();
    await off.release();
    final missing = KeepAwake(channel: const MethodChannel('test/none'), supported: () => true);
    await missing.acquire();
    await missing.release();
    expect(missing.holders, 0);
  });
}
