// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'l10n/curb_l10n.dart';
import 'l10n/curb_locales.dart';
import 'l10n/framework_delegates.dart';
import 'settings/app_settings.dart';
import 'settings/appearance.dart';
import 'theme/app_theme.dart';
import 'theme/sun.dart';

/// Shared start-up pieces for the phone app (`main.dart`) and the browser preview (`main_web.dart`).
///
/// This file is web-safe on purpose: it imports no plugin, `dart:io` or SQLite code, so the browser preview can use it.
/// The native wiring (databases, notifications, car bridge) lives in `app_bootstrap_native.dart`.

/// The single MaterialApp configuration: English (US) by default, translations behind the Language setting, dark theme, no debug banner.
class CurbWatchMaterialApp extends StatefulWidget {
  const CurbWatchMaterialApp({super.key, required this.title, required this.home, this.appearance, this.clock});
  final String title;
  final Widget home;

  /// Live appearance settings (theme, contrast, text size...). Defaults to the app-wide notifier.
  final AppearanceNotifier? appearance;

  /// Clock for the sunset-to-sunrise mode (tests inject one). Defaults to the real time.
  final DateTime Function()? clock;

  @override
  State<CurbWatchMaterialApp> createState() => _CurbWatchMaterialAppState();
}

class _CurbWatchMaterialAppState extends State<CurbWatchMaterialApp> with WidgetsBindingObserver {
  AppearanceNotifier get _a => widget.appearance ?? AppearanceNotifier.instance;
  String _sig = '';
  Timer? _sunTimer;
  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _a.addListener(_changed);
  }

  @override
  void dispose() {
    _sunTimer?.cancel();
    _a.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() => _changed();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _changed(); // timers do not run in the background: re-evaluate day/night on return
  }

  /// In Day and night mode, rebuild and tell listeners (the map) at the next sunrise or sunset; otherwise no timer at all.
  void _scheduleSun(AppSettings s) {
    _sunTimer?.cancel();
    _sunTimer = null;
    if (s.themeMode != AppThemeMode.auto) return;
    final next = SunClock.nextChange(_now().toUtc());
    final wait = next == null ? const Duration(hours: 1) : next.difference(_now().toUtc()) + const Duration(seconds: 5);
    _sunTimer = Timer(wait.isNegative ? const Duration(minutes: 1) : (wait > const Duration(hours: 6) ? const Duration(hours: 6) : wait), () {
      if (!mounted) return;
      // Set the palette BEFORE telling listeners, so the map sees the new brightness when it is notified.
      CurbColors.palette = paletteFor(_a.value, WidgetsBinding.instance.platformDispatcher.platformBrightness, now: _now());
      _a.notifyAppearanceChanged();
      setState(() {});
    });
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Colours are read from [CurbColors] in many widgets that do not depend on the Theme, so when the palette changes
  /// every element is marked dirty once (Flutter's documented "rebuild all children" recipe). State is preserved.
  void _rebuildAll() {
    void visit(Element e) {
      e.markNeedsBuild();
      e.visitChildren(visit);
    }

    if (mounted) (context as Element).visitChildren(visit);
  }

  @override
  Widget build(BuildContext context) {
    final s = _a.value;
    final palette = paletteFor(s, WidgetsBinding.instance.platformDispatcher.platformBrightness, now: _now());
    CurbColors.palette = palette;
    applyGlobalSettings(s, now: _now());
    _scheduleSun(s);
    final sig = '${palette.signature}|${s.listDensity.name}|${s.units.name}|${s.timeFormat.name}|${CurbL10n.current.tag}';
    if (sig != _sig) {
      final first = _sig.isEmpty;
      _sig = sig;
      if (!first) WidgetsBinding.instance.addPostFrameCallback((_) => _rebuildAll());
    }
    return MaterialApp(
      title: widget.title,
      debugShowCheckedModeBanner: false,
      // English (US) unless the user picked another language in Settings (CurbL10n follows the langOverride setting).
      locale: CurbL10n.current.locale,
      supportedLocales: CurbLocales.supportedLocales,
      localizationsDelegates: [AppLocalizations.delegate, ...frameworkDelegates],
      theme: buildAppTheme(palette: palette, highContrast: s.highContrast, compact: s.listDensity == ListDensity.compact, reduceMotion: s.reduceMotion),
      themeAnimationDuration: s.reduceMotion ? Duration.zero : kThemeAnimationDuration,
      builder: (context, child) => MediaQuery(data: applyAccessibility(MediaQuery.of(context), s), child: child ?? const SizedBox.shrink()),
      home: widget.home,
    );
  }
}

/// Shows a spinner while [future] runs, [builder] with the result, or a calm "could not start" screen with the error.
/// Used so the first frame paints immediately and the heavy start-up work happens behind it.
class BootGate<T> extends StatelessWidget {
  const BootGate({super.key, required this.future, required this.builder});
  final Future<T> future;
  final Widget Function(T value) builder;

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
        future: future,
        builder: (context, snap) {
          if (snap.hasData) return builder(snap.data as T);
          if (snap.hasError) return BootFailureScreen(error: snap.error!);
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        },
      );
}

class BootFailureScreen extends StatelessWidget {
  const BootFailureScreen({super.key, required this.error});
  final Object error;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.error_outline, size: 48, color: CurbColors.forbidden),
              const SizedBox(height: 12),
              const Text('CurbWatch could not start', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text('$error', textAlign: TextAlign.center),
            ]),
          ),
        ),
      );
}
