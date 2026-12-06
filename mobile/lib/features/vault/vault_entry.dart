// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/privacy/vault_gate.dart';
import '../../core/session/session_controller.dart';
import 'receipt_vault_screen.dart';

/// The one way into the vault. Reads the lock setting each time, so turning it on or off applies at once.
Future<void> openVault(BuildContext context, SessionController c, {DeviceAuth? auth}) async {
  var enabled = false;
  try {
    enabled = await c.db.getSetting(VaultGatePolicy.settingKey) == '1';
  } on Object catch (e, st) {
    CrashLog.recordError('vault lock: read setting', e, st);
    enabled = true; // if the setting cannot be read, stay locked rather than open
  }
  if (!context.mounted) return;
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => VaultGate(
        enabled: enabled,
        auth: auth ?? LocalAuthDeviceAuth(),
        onTurnOff: () => c.db.setSetting(VaultGatePolicy.settingKey, '0'),
        child: ReceiptVaultScreen(controller: c),
      ),
    ),
  );
}
