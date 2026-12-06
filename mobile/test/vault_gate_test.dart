// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/privacy/vault_gate.dart';
import 'package:bronx_curbwatch/features/settings/privacy_section.dart';

import 'fake_session.dart';

class FakeAuth implements DeviceAuth {
  FakeAuth({this.avail = AuthAvailability.available, this.result = true});
  AuthAvailability avail;
  bool result;
  final reasons = <String>[];
  @override
  Future<AuthAvailability> availability() async => avail;
  @override
  Future<bool> authenticate(String reason) async {
    reasons.add(reason);
    return result;
  }
}

void main() {
  group('VaultGatePolicy', () {
    const t0 = Duration(minutes: 10);
    test('starts closed, opens, stays open for a short absence', () {
      final p = VaultGatePolicy();
      expect(p.isOpen, isFalse);
      p.markOpen();
      p.markLeft(t0);
      p.markReturned((t0 + const Duration(seconds: 30)));
      expect(p.isOpen, isTrue);
    });
    test('closes after the allowed absence, exactly at the limit', () {
      final p = VaultGatePolicy()..markOpen();
      p.markLeft(t0);
      p.markReturned((t0 + const Duration(seconds: 60)));
      expect(p.isOpen, isFalse);
    });
    test('the first departure counts, not later duplicates', () {
      final p = VaultGatePolicy()..markOpen();
      p.markLeft(t0);
      p.markLeft((t0 + const Duration(seconds: 50)));
      p.markReturned((t0 + const Duration(seconds: 70)));
      expect(p.isOpen, isFalse);
    });
    test('returning without having left changes nothing', () {
      final p = VaultGatePolicy()..markOpen();
      p.markReturned(t0);
      expect(p.isOpen, isTrue);
    });
    test('lock closes at once', () {
      final p = VaultGatePolicy()..markOpen();
      p.lock();
      expect(p.isOpen, isFalse);
    });
  });

  group('VaultGate widget', () {
    Widget host(FakeAuth a, {bool enabled = true, VaultGatePolicy? policy, Future<void> Function()? off, Duration Function()? clock}) => MaterialApp(
        home: VaultGate(enabled: enabled, auth: a, policy: policy, monotonic: clock, onTurnOff: off ?? () async {}, child: const Scaffold(body: Text('SECRET'))));

    testWidgets('lock off: child shown, no prompt', (t) async {
      final a = FakeAuth();
      await t.pumpWidget(host(a, enabled: false));
      await t.pump();
      expect(find.text('SECRET'), findsOneWidget);
      expect(a.reasons, isEmpty);
    });
    testWidgets('lock on and prompt passed: child shown', (t) async {
      final a = FakeAuth();
      await t.pumpWidget(host(a));
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsOneWidget);
      expect(a.reasons, ['Unlock your vault']);
    });
    testWidgets('prompt refused: child never built, retry works', (t) async {
      final a = FakeAuth(result: false);
      await t.pumpWidget(host(a));
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsNothing);
      expect(find.text('Not unlocked. Your records are still here.'), findsOneWidget);
      a.result = true;
      await t.tap(find.byKey(const ValueKey('vault-unlock')));
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsOneWidget);
    });
    testWidgets('no screen lock: says so, offers to turn the lock off, then shows the child', (t) async {
      var off = 0;
      final a = FakeAuth(avail: AuthAvailability.noScreenLock);
      await t.pumpWidget(host(a, off: () async => off++));
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsNothing);
      expect(a.reasons, isEmpty); // never prompts when it cannot
      await t.tap(find.byKey(const ValueKey('vault-turn-off')));
      await t.pumpAndSettle();
      expect(off, 1);
      expect(find.text('SECRET'), findsOneWidget);
    });
    testWidgets('a long absence locks again on return', (t) async {
      var now = const Duration(minutes: 10);
      final a = FakeAuth();
      await t.pumpWidget(host(a, clock: () => now));
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now += const Duration(minutes: 5);
      a.result = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsNothing);
      expect(a.reasons.length, 2);
    });
    testWidgets('relock closes dialogs the vault opened above the gate', (t) async {
      var now = const Duration(minutes: 10);
      final a = FakeAuth();
      await t.pumpWidget(MaterialApp(
        home: VaultGate(
          enabled: true,
          auth: a,
          monotonic: () => now,
          onTurnOff: () async {},
          child: Builder(builder: (ctx) => Scaffold(body: TextButton(onPressed: () => showDialog<void>(context: ctx, builder: (_) => const AlertDialog(title: Text('PHOTO'))), child: const Text('open')))),
        ),
      ));
      await t.pumpAndSettle();
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('PHOTO'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now += const Duration(minutes: 2);
      a.result = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('PHOTO'), findsNothing);
      expect(find.text('open'), findsNothing);
    });
    testWidgets('a plugin error is not treated as "no screen lock": no turn-off, retry offered', (t) async {
      final a = FakeAuth(avail: AuthAvailability.unsupported);
      await t.pumpWidget(host(a));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('vault-turn-off')), findsNothing);
      expect(find.text('Try again'), findsOneWidget);
    });
    testWidgets('a short absence does not ask again', (t) async {
      var now = const Duration(minutes: 10);
      final a = FakeAuth();
      await t.pumpWidget(host(a, clock: () => now));
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now += const Duration(seconds: 10);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('SECRET'), findsOneWidget);
      expect(a.reasons.length, 1);
    });
  });

  group('settings switch', () {
    Future<(FakeAuth, dynamic)> pump(WidgetTester t, FakeAuth a) async {
      final c = fakeSession();
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: PrivacySection(controller: c, auth: a)))));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      return (a, c);
    }

    Future<String?> stored(WidgetTester t, dynamic c) async {
      final v = await t.runAsync<String?>(() => (c.db.getSetting(VaultGatePolicy.settingKey) as Future<String?>));
      return v;
    }

    testWidgets('turning on needs the prompt, then stores 1', (t) async {
      final (a, c) = await pump(t, FakeAuth());
      await t.tap(find.byKey(const ValueKey('vault-lock-switch')));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      expect(a.reasons, ['Turn on the vault lock']);
      expect(await stored(t, c), '1');
    });
    testWidgets('a refused prompt leaves it off', (t) async {
      final (a, c) = await pump(t, FakeAuth(result: false));
      await t.tap(find.byKey(const ValueKey('vault-lock-switch')));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      expect(await stored(t, c), isNull);
      expect(find.text('Not changed.'), findsOneWidget);
      expect(a.reasons.length, 1);
    });
    testWidgets('export asks for the prompt while the lock is on, and shares nothing if refused', (t) async {
      final c = fakeSession();
      await t.runAsync(() => c.db.setSetting(VaultGatePolicy.settingKey, '1'));
      final a = FakeAuth(result: false);
      final shared = <File>[];
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: PrivacySection(controller: c, auth: a, shareZip: (f) async => shared.add(f))))));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await t.pump();
      await t.tap(find.text('Export my data'));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
      await t.pump();
      expect(a.reasons, ['Export your data']);
      expect(shared, isEmpty);
      expect(find.text('Export cancelled. Nothing was shared.'), findsOneWidget);
    });
    testWidgets('no screen lock: cannot turn on, explains why', (t) async {
      final (_, c) = await pump(t, FakeAuth(avail: AuthAvailability.noScreenLock));
      await t.tap(find.byKey(const ValueKey('vault-lock-switch')));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      expect(await stored(t, c), isNull);
      expect(find.textContaining('Set a screen lock'), findsOneWidget);
    });
  });

  group('platform wiring (read from the project files)', () {
    test('MainActivity is a FragmentActivity, which the system prompt needs', () {
      final k = File('android/app/src/main/kotlin/com/bronxcurbwatch/MainActivity.kt').readAsStringSync();
      expect(k.contains('class MainActivity : FlutterFragmentActivity()'), isTrue);
    });
    test('manifest asks for biometric use and nothing stronger', () {
      final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(m.contains('android.permission.USE_BIOMETRIC'), isTrue);
      expect(m.contains('USE_FINGERPRINT'), isFalse);
    });
    test('a confirm request older than 45 seconds is dropped (native)', () {
      final k = File('android/app/src/main/kotlin/com/bronxcurbwatch/MainActivity.kt').readAsStringSync();
      expect(k.contains('45_000L'), isTrue);
      expect(k.contains('SystemClock.elapsedRealtime'), isTrue);
    });
    test('the gate allows the phone PIN as a fallback (biometricOnly is never set)', () {
      final s = File('lib/core/privacy/vault_gate.dart').readAsStringSync();
      expect(s.contains('biometricOnly: true'), isFalse);
    });
    test('the vault is only opened through openVault', () {
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('vault_entry.dart')) continue;
        final src = f.readAsStringSync();
        if (RegExp(r'ReceiptVaultScreen\(\s*controller').hasMatch(src) && !f.path.endsWith('receipt_vault_screen.dart')) bad.add(f.path);
      }
      expect(bad, isEmpty);
    });
  });
}
