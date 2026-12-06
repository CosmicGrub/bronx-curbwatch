// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';

import '../diagnostics/crash_log.dart';

/// What the phone can offer for unlocking the vault.
enum AuthAvailability { available, noScreenLock, unsupported }

/// Seam over the system unlock prompt so the gate can be tested without a phone.
abstract class DeviceAuth {
  Future<AuthAvailability> availability();

  /// True only when the person passed the system prompt (biometric, or the phone's PIN, pattern or password).
  Future<bool> authenticate(String reason);
}

class LocalAuthDeviceAuth implements DeviceAuth {
  LocalAuthDeviceAuth([LocalAuthentication? auth]) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  @override
  Future<AuthAvailability> availability() async {
    try {
      if (!await _auth.isDeviceSupported()) return AuthAvailability.noScreenLock;
      return AuthAvailability.available;
    } on Object catch (e, st) {
      CrashLog.recordError('vault gate: availability', e, st);
      return AuthAvailability.unsupported;
    }
  }

  @override
  Future<bool> authenticate(String reason) async {
    try {
      // biometricOnly is false on purpose: the phone's own PIN, pattern or password is the fallback, so a changed or
      // unreadable fingerprint can never lock you out of your own records.
      return await _auth.authenticate(localizedReason: reason);
    } on LocalAuthException catch (e) {
      if (e.code != LocalAuthExceptionCode.userCanceled) {
        CrashLog.recordError('vault gate: authenticate', e, StackTrace.current);
      }
      return false;
    } on Object catch (e, st) {
      CrashLog.recordError('vault gate: authenticate', e, st);
      return false;
    }
  }
}

/// How long the vault stays open after you leave the app, and the one setting that turns the gate on.
class VaultGatePolicy {
  VaultGatePolicy({this.relockAfter = const Duration(seconds: 60)});
  static const settingKey = 'vault_lock_enabled';
  final Duration relockAfter;
  Duration? _leftAt;
  bool _open = false;

  bool get isOpen => _open;
  void markOpen() {
    _open = true;
    _leftAt = null;
  }

  /// Times are readings of a monotonic clock (a Stopwatch), so changing the phone's date or clock cannot keep the vault open.
  void markLeft(Duration at) => _leftAt ??= at;

  /// Called when the app comes back to the front: closes the vault if you were away longer than [relockAfter].
  void markReturned(Duration at) {
    final l = _leftAt;
    _leftAt = null;
    if (l != null && at - l >= relockAfter) _open = false;
  }

  void lock() {
    _open = false;
    _leftAt = null;
  }
}

/// Wraps the vault. When the lock is off it shows the child untouched. When on, it asks the system prompt first, and re-asks after the
/// app was in the background longer than the policy allows. It never traps: if the phone has no screen lock any more, it says so and
/// offers to turn the vault lock off. "Delete all my data" lives in Settings and is not behind this gate.
class VaultGate extends StatefulWidget {
  const VaultGate({super.key, required this.enabled, required this.auth, required this.child, required this.onTurnOff, VaultGatePolicy? policy, Duration Function()? monotonic})
      : _policy = policy,
        _monotonic = monotonic;
  final bool enabled;
  final DeviceAuth auth;
  final Widget child;
  final Future<void> Function() onTurnOff;
  final VaultGatePolicy? _policy;
  final Duration Function()? _monotonic;

  @override
  State<VaultGate> createState() => _VaultGateState();
}

class _VaultGateState extends State<VaultGate> with WidgetsBindingObserver {
  late final VaultGatePolicy _p = widget._policy ?? VaultGatePolicy();
  final Stopwatch _sw = Stopwatch()..start();
  Duration _now() => (widget._monotonic ?? () => _sw.elapsed)();
  AuthAvailability _avail = AuthAvailability.available;
  bool _asking = false;
  bool _declined = false;
  bool _forcedOff = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.enabled) _ask();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (!widget.enabled) return;
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      _p.markLeft(_now());
    } else if (s == AppLifecycleState.resumed) {
      _p.markReturned(_now());
      if (!_p.isOpen && mounted) {
        // Close anything the vault opened above this page (photo dialogs, sheets, the 311 tracker), so a relock hides them too.
        Navigator.of(context).popUntil((r) => r == ModalRoute.of(context));
        setState(() {});
        _ask();
      }
    }
  }

  Future<void> _ask() async {
    if (_asking || _p.isOpen) return;
    _asking = true;
    final a = await widget.auth.availability();
    if (!mounted) return;
    if (a != AuthAvailability.available) {
      setState(() {
        _avail = a;
        _asking = false;
      });
      return;
    }
    final ok = await widget.auth.authenticate('Unlock your vault');
    if (!mounted) return;
    if (ok) _p.markOpen();
    setState(() {
      _avail = a;
      _declined = !ok;
      _asking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || _forcedOff || _p.isOpen) return widget.child;
    final theme = Theme.of(context);
    final noLock = _avail == AuthAvailability.noScreenLock;
    final unavailable = _avail != AuthAvailability.available;
    return Scaffold(
      appBar: AppBar(title: const Text('Vault locked')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.lock_outline, size: 40),
              const SizedBox(height: 12),
              Text(
                  noLock
                      ? 'This phone has no screen lock set up, so the vault cannot be locked.'
                      : unavailable
                          ? 'Could not check the phone\'s unlock prompt. Try again.'
                      : (_declined ? 'Not unlocked. Your records are still here.' : 'Unlock with your fingerprint, face, or phone PIN.'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge),
              const SizedBox(height: 16),
              if (!noLock) FilledButton(key: const ValueKey('vault-unlock'), onPressed: _asking ? null : _ask, child: Text(unavailable ? 'Try again' : 'Unlock')),
              if (noLock)
                FilledButton(
                  key: const ValueKey('vault-turn-off'),
                  onPressed: () async {
                    await widget.onTurnOff();
                    if (mounted) setState(() => _forcedOff = true);
                  },
                  child: const Text('Turn off vault lock'),
                ),
              const SizedBox(height: 8),
              TextButton(key: const ValueKey('vault-back'), onPressed: () => Navigator.maybePop(context), child: const Text('Go back')),
            ]),
          ),
        ),
      ),
    );
  }
}
