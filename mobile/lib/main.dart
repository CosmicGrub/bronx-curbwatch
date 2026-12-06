// ignore_for_file: deprecated_member_use
import 'features/map/confirm_park_listener.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'core/app_bootstrap.dart';
import 'core/app_bootstrap_native.dart';
import 'core/diagnostics/crash_log.dart';
import 'core/util/clipboard_guard.dart';
import 'core/session/session_controller.dart';
import 'features/map/bronx_map_screen.dart';

/// Instant boot: paint a themed shell in the first frame, then open the databases and wire services behind it.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  CrashLog.install();
  runApp(const CurbWatchApp());
}

class CurbWatchApp extends StatelessWidget {
  const CurbWatchApp({super.key});

  @override
  Widget build(BuildContext context) => const CurbWatchMaterialApp(title: 'Bronx CurbWatch', home: _Bootstrap());
}

class _Bootstrap extends StatefulWidget {
  const _Bootstrap();
  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> with WidgetsBindingObserver {
  late final _future = bootSessionController();
  SessionController? _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // After start-up, and on every return to the foreground, resolve a "car disconnected / driving ended" cue that was
    // recorded without a position (the app holds no background location; see docs/PRIVACY_POLICY.md).
    _future.then((c) {
      _controller = c;
      if (mounted) unawaited(c.onAppResumed().catchError((Object e, StackTrace st) => CrashLog.recordError('resume cue', e, st)));
    }, onError: (Object e, StackTrace st) => CrashLog.recordError('boot', e, st));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(ClipboardGuard.sweep());
    final c = _controller;
    if (c != null) unawaited(c.onAppResumed().catchError((Object e, StackTrace st) => CrashLog.recordError('resume cue', e, st)));
  }

  @override
  Widget build(BuildContext context) => BootGate(future: _future, builder: (c) => ConfirmParkListener(controller: c, child: BronxMapScreen(controller: c)));
}
