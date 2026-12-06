// ignore_for_file: deprecated_member_use
import '../../core/privacy/vault_gate.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/models/override_state.dart';
import '../../core/models/vehicle_profile.dart';
import '../../core/privacy/data_export.dart';
import '../../core/privacy/data_wipe.dart';
import '../../core/privacy/photo_vault.dart';
import '../../core/privacy/privacy_source.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';
import '../nav/nav_controller.dart' show clearNavPrefs;
import '../../core/privacy/temp_exports.dart';

/// Settings > "Your data": protection status, "Export my data" and "Delete all my data" (typed confirmation).
///
/// Honest scope (also shown in the UI): photos are encrypted at rest by the app; text in the vault (plates, OCR text) is
/// protected only by Android's per-app storage isolation and your screen lock.
class PrivacySection extends StatefulWidget {
  const PrivacySection({super.key, required this.controller, this.vault, this.source, this.shareZip, this.tempDir, this.hooks, this.auth});
  final SessionController controller;

  /// Injection points for tests; the defaults are the real services.
  final PhotoVault? vault;
  final PrivacySource? source;
  final Future<void> Function(File zip)? shareZip;
  final Future<Directory> Function()? tempDir;
  final WipeHooks? hooks;
  final DeviceAuth? auth;

  static const confirmWord = 'DELETE';

  /// Hooks that undo everything outside the database for the real app.
  static WipeHooks hooksFor(SessionController c) => WipeHooks(
        stopBackgroundWork: () async {
          await c.automation.setMotionEnabled(false);
          await c.automation.setPlateWatchEnabled(false);
          await c.automation.plateScheduler.disable(); // also covers a task left over from a mismatched flag
        },
        cancelAlarms: () async {
          await c.alarms.cancelAll();
        },
        endSession: () => c.endSession(pulse: false),
        clearSecrets: () async {
          Object? first;
          try {
            await c.profileRepo.unlock();
          } catch (e) {
            first = e; // still try the token: one failing secret must not leave the other behind
          }
          try {
            await c.clearInstallToken(); // the report token lives in the keystore, not in the database
          } catch (e) {
            first ??= e;
          }
          if (first != null) throw first;
        },
        clearCrashLog: CrashLog.clear,
        wipeNativeData: c.bridge.wipeNativeData,
        resetInMemory: () async {
          c.profile = VehicleProfile.civilianDefault;
          c.profileLocked = false;
          c.mission = Mission.parkUnattended;
          c.voiceEnabled = false;
          c.drivingMode = false;
          c.plateLookupConsent = false;
          c.settings.resetInMemory(); // the settings table was wiped: show and apply defaults
          c.alertLeadMin = 60;
          c.alertFinalMin = 15;
          c.closures = const [];
          c.overrides = OverrideState.offlineFallback(NycClock.nowWall());
          c.overridesCheckedAt = null; // the wipe removed the stored check time: say "not checked" until the next fetch
          c.overridesRefreshFailed = false;
          c.statusMessage = '';
          await clearNavPrefs(); // toll choices and any unfinished trip
          await c.refreshNearby();
        },
      );

  @override
  State<PrivacySection> createState() => _PrivacySectionState();
}

class _PrivacySectionState extends State<PrivacySection> {
  bool _busy = false;
  String _note = '';
  late final Future<bool> _protected = _vault.probe();
  bool _lockOn = false;
  String? _lockNote;
  DeviceAuth get _auth => widget.auth ?? LocalAuthDeviceAuth();

  @override
  void initState() {
    super.initState();
    _loadLock();
  }

  Future<void> _loadLock() async {
    try {
      final v = await c.db.getSetting(VaultGatePolicy.settingKey);
      if (mounted) setState(() => _lockOn = v == '1');
    } on Object catch (e, st) {
      CrashLog.recordError('vault lock: read setting', e, st);
    }
  }

  /// Turning the lock on or off both need you to pass the phone's prompt first, so someone holding your unlocked phone cannot
  /// switch it off. If the phone has no screen lock, it cannot be turned on, and an existing lock can be turned off.
  Future<void> _setLock(bool on) async {
    final a = await _auth.availability();
    if (a == AuthAvailability.unsupported) {
      if (mounted) setState(() => _lockNote = 'Could not check the phone\'s unlock prompt. Try again.');
      return;
    }
    if (a != AuthAvailability.available) {
      if (!on) {
        await c.db.setSetting(VaultGatePolicy.settingKey, '0');
        if (mounted) setState(() => _lockOn = false);
        return;
      }
      if (mounted) setState(() => _lockNote = 'Set a screen lock (PIN, pattern, password or fingerprint) in Android settings first, then try again.');
      return;
    }
    final ok = await _auth.authenticate(on ? 'Turn on the vault lock' : 'Turn off the vault lock');
    if (!ok) {
      if (mounted) setState(() => _lockNote = 'Not changed.');
      return;
    }
    await c.db.setSetting(VaultGatePolicy.settingKey, on ? '1' : '0');
    if (mounted) {
      setState(() {
        _lockOn = on;
        _lockNote = on ? 'The vault now asks for your fingerprint, face or phone PIN, and again after a minute away.' : 'Vault lock is off.';
      });
    }
  }

  SessionController get c => widget.controller;
  PhotoVault get _vault => widget.vault ?? PhotoVault.instance;
  PrivacySource get _source => widget.source ?? DbPrivacySource(c.db, c.profileRepo, userDbDir: c.db.userDbDir);

  /// When the vault lock is on, anything that reads the whole vault out (the export) needs the same prompt as opening it.
  Future<bool> _passesLock() async {
    if (!_lockOn) return true;
    final a = await _auth.availability();
    if (a == AuthAvailability.noScreenLock) return true; // nothing to ask with, and the lock cannot be on without one
    if (a == AuthAvailability.unsupported) {
      if (mounted) setState(() => _note = 'Could not check the phone\'s unlock prompt. Try again.');
      return false;
    }
    final ok = await _auth.authenticate('Export your data');
    if (!ok && mounted) setState(() => _note = 'Export cancelled. Nothing was shared.');
    return ok;
  }

  Future<void> _export() async {
    if (!await _passesLock()) return;
    setState(() {
      _busy = true;
      _note = 'Preparing your export...';
    });
    try {
      final dir = await (widget.tempDir ?? getTemporaryDirectory)();
      final f = await DataExporter(source: _source, photos: _vault).writeZip(dir);
      try {
        await (widget.shareZip ?? _share)(f);
      } finally {
        if (widget.shareZip == null) await TempExports.deleteAfterShare(f); // tests keep the file to inspect it
      }
      if (mounted) setState(() => _note = 'Export ready. It contains plates, locations and photos, so share it only with people you trust.');
    } catch (e, st) {
      CrashLog.recordError('export my data', e, st);
      if (mounted) setState(() => _note = 'Could not create the export. Nothing was changed. Details are in Diagnostics below.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<void> _share(File f) => Share.shareXFiles([XFile(f.path, mimeType: 'application/zip')], subject: 'My CurbWatch data');

  Future<void> _delete() async {
    final ok = await showDialog<bool>(context: context, builder: (_) => const TypedConfirmDialog(word: PrivacySection.confirmWord));
    if (ok != true || !mounted) return;
    setState(() {
      _busy = true;
      _note = 'Deleting...';
    });
    try {
      final report = await DataWiper(
        source: _source,
        photos: _vault,
        hooks: widget.hooks ?? PrivacySection.hooksFor(c),
        tempDir: widget.tempDir ?? getTemporaryDirectory,
      ).wipeAll();
      if (mounted) {
        setState(() => _note = report.ok
            ? 'All your data was deleted from this phone (${report.photosDeleted} photo${report.photosDeleted == 1 ? '' : 's'}). Lock your vehicle again from the map screen to keep using personal alerts.'
            : 'Most of your data was deleted, but ${report.failed.length} step${report.failed.length == 1 ? '' : 's'} could not finish (${report.failed.keys.join(', ')}). Try again, or clear the app storage in Android settings.');
      }
    } catch (e, st) {
      CrashLog.recordError('delete my data', e, st);
      if (mounted) setState(() => _note = 'Deleting did not finish. Try again, or clear the app storage in Android settings.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Semantics(header: true, child: Text('Your data', style: t.titleSmall)),
      const SizedBox(height: 4),
      const Text('Plates, photos and tickets stay on this phone. You can take a copy or erase everything at any time.'),
      const SizedBox(height: 8),
      FutureBuilder<bool>(
        future: _protected,
        builder: (context, snap) {
          final done = snap.connectionState == ConnectionState.done;
          final enc = snap.data == true;
          final text = !done ? 'Checking photo protection...' : (_vault.protection ?? (enc ? 'Photos are encrypted on this phone.' : 'Secure storage is unavailable, so new photos are not saved until it works again.'));
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(!done ? Icons.hourglass_empty : (enc ? Icons.lock_outline : Icons.warning_amber_rounded), size: 18, color: !done ? null : (enc ? CurbColors.allowed : CurbColors.restricted)),
            const SizedBox(width: 8),
            Expanded(child: Text(text, key: const ValueKey('photo-protection'))),
          ]);
        },
      ),
      const SizedBox(height: 4),
      Text('This is app-level encryption for photos only. It does not replace your phone\'s screen lock, and it does not cover the text in the vault.', style: t.bodySmall),
      SwitchListTile(
        key: const ValueKey('vault-lock-switch'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Lock the vault'),
        subtitle: Text(_lockNote ?? 'Ask for your fingerprint, face or phone PIN before opening the vault. Delete all my data never needs it.'),
        value: _lockOn,
        onChanged: _busy ? null : _setLock,
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(onPressed: _busy ? null : _export, icon: const Icon(Icons.download_outlined), label: const Text('Export my data')),
        OutlinedButton.icon(
          onPressed: _busy ? null : _delete,
          style: OutlinedButton.styleFrom(foregroundColor: CurbColors.forbidden, side: BorderSide(color: CurbColors.forbidden)),
          icon: const Icon(Icons.delete_forever_outlined),
          label: const Text('Delete all my data'),
        ),
      ]),
      if (_note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Semantics(liveRegion: true, child: Text(_note, key: const ValueKey('privacy-note'), style: t.bodySmall))),
    ]);
  }
}

/// "Type DELETE to confirm" dialog. The destructive button stays disabled until the word matches (case-insensitive).
class TypedConfirmDialog extends StatefulWidget {
  const TypedConfirmDialog({super.key, required this.word});
  final String word;
  @override
  State<TypedConfirmDialog> createState() => _TypedConfirmDialogState();
}

class _TypedConfirmDialogState extends State<TypedConfirmDialog> {
  final _text = TextEditingController();
  bool get _match => _text.text.trim().toUpperCase() == widget.word.toUpperCase();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Delete all my data?'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('This erases your vault and photos, parking history, vehicle profile and plate, settings, saved 311 numbers, the anonymous report token and the diagnostic log, and cancels all alarms and background checks. It cannot be undone.'),
            const SizedBox(height: 12),
            TextField(
              controller: _text,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(labelText: 'Type ${widget.word} to confirm'),
              onChanged: (_) => setState(() {}),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: _match ? () => Navigator.pop(context, true) : null,
            style: FilledButton.styleFrom(backgroundColor: CurbColors.forbidden, foregroundColor: Colors.white),
            child: const Text('Delete everything'),
          ),
        ],
      );
}
