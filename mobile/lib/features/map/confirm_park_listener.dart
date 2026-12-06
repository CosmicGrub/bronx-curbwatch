// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/session/session_controller.dart';

/// Reads the "confirm park" request left by the launcher shortcut or the Quick Settings tile. Seam for tests.
abstract class LaunchRequests {
  /// True once if the app was opened to confirm parking; false after that until the next request.
  Future<bool> takeConfirmPark();
}

class ChannelLaunchRequests implements LaunchRequests {
  static const _ch = MethodChannel('com.bronxcurbwatch/launch');
  @override
  Future<bool> takeConfirmPark() async {
    try {
      return (await _ch.invokeMethod<bool>('takeConfirmPark')) ?? false;
    } on MissingPluginException catch (_) {
      return false; // silent-ok: web, tests and iOS have no such channel, which is not an error
    } on Object catch (e, st) {
      CrashLog.recordError('launch request', e, st);
      return false;
    }
  }
}

/// Confirm-only. A shortcut or tile tap never saves anything by itself: it opens this question first, and your position is read only
/// after you answer Save. Cancel does nothing. The dialog names no street or plate, because it appears before anything is looked up.
class ConfirmParkListener extends StatefulWidget {
  const ConfirmParkListener({super.key, required this.controller, required this.child, LaunchRequests? requests, this.onSave}) : _requests = requests;
  final SessionController controller;
  final Widget child;
  final LaunchRequests? _requests;

  /// What Save does; defaults to parking at the current location. Tests replace it.
  final Future<void> Function()? onSave;

  @override
  State<ConfirmParkListener> createState() => _ConfirmParkListenerState();
}

class _ConfirmParkListenerState extends State<ConfirmParkListener> with WidgetsBindingObserver {
  LaunchRequests get _r => widget._requests ?? ChannelLaunchRequests();
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    if (_showing || !mounted) return;
    if (!await _r.takeConfirmPark() || !mounted) return;
    _showing = true;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save where you parked?'),
          content: const Text('This reads your location once to find the curb you are on.'),
          actions: [
            TextButton(key: const ValueKey('confirm-park-cancel'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(key: const ValueKey('confirm-park-save'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      );
      if (ok == true && mounted) await (widget.onSave ?? widget.controller.parkAtCurrentLocation)();
    } on Object catch (e, st) {
      CrashLog.recordError('confirm park', e, st);
    } finally {
      _showing = false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
