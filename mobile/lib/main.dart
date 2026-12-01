// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'core/app_bootstrap.dart';
import 'core/app_bootstrap_native.dart';
import 'core/diagnostics/crash_log.dart';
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

class _BootstrapState extends State<_Bootstrap> {
  late final _future = bootSessionController();

  @override
  Widget build(BuildContext context) => BootGate(future: _future, builder: (c) => BronxMapScreen(controller: c));
}
