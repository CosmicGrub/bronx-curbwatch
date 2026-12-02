// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/models/vehicle_profile.dart';
import '../../core/privacy/secure_screen.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';

/// Hardware-lock sheet: choose the vehicle, review the generated rule set, and lock it to this device.
Future<void> showProfileLockSheet(BuildContext context, SessionController c) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ProfileLockSheet(controller: c),
  );
}

class ProfileLockSheet extends StatefulWidget {
  const ProfileLockSheet({super.key, required this.controller});
  final SessionController controller;
  @override
  State<ProfileLockSheet> createState() => _ProfileLockSheetState();
}

class _ProfileLockSheetState extends State<ProfileLockSheet> {
  late VehicleProfile _p = widget.controller.profile;
  late final _plate = TextEditingController(text: _p.licensePlate);
  late final _len = TextEditingController(text: _p.lengthFeet.toStringAsFixed(1));
  late final _hgt = TextEditingController(text: _p.heightFeet.toStringAsFixed(1));
  late final _wid = TextEditingController(text: _p.widthFeet.toStringAsFixed(1));
  final _formKey = GlobalKey<FormState>();
  RuleLockInReceipt? _receipt;
  bool _busy = false;
  String? _error;

  bool get _locked => widget.controller.profileLocked;

  @override
  void dispose() {
    _plate.dispose();
    _len.dispose();
    _hgt.dispose();
    _wid.dispose();
    super.dispose();
  }

  VehicleProfile _compose() => _p.copyWith(
        lengthFeet: double.tryParse(_len.text) ?? _p.lengthFeet,
        heightFeet: double.tryParse(_hgt.text) ?? _p.heightFeet,
        widthFeet: double.tryParse(_wid.text) ?? _p.widthFeet,
        licensePlate: _plate.text.trim().toUpperCase(),
      );

  void _pickClass(VehicleClass v) => setState(() {
        _p = _p.copyWith(vehicleClass: v, lengthFeet: v.defaultLengthFeet, heightFeet: v.defaultHeightFeet, widthFeet: v.defaultWidthFeet);
        _len.text = v.defaultLengthFeet.toStringAsFixed(1);
        _hgt.text = v.defaultHeightFeet.toStringAsFixed(1);
        _wid.text = v.defaultWidthFeet.toStringAsFixed(1);
      });

  String? _num(String? v, {double min = 3, double max = 80}) {
    final d = double.tryParse(v ?? '');
    if (d == null) return 'Number';
    if (d < min || d > max) return '$min–$max';
    return null;
  }

  Future<void> _lock({bool replace = false}) async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await widget.controller.lockProfile(_compose(), replace: replace);
      if (!mounted) return;
      setState(() => _receipt = r);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlock() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unlock this device?'),
        content: const Text('Rules fall back to a default car profile until you lock a vehicle again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Unlock')),
        ],
      ),
    );
    if (ok != true) return;
    await widget.controller.unlockProfile();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => SecureScreen(child: _buildSecured(context)); // the plate is typed and shown here

  Widget _buildSecured(BuildContext context) {
    final inset = MediaQuery.of(context).viewInsets.bottom;
    if (_receipt != null) return _receiptView(context, _receipt!);
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + inset),
      child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_locked ? 'Vehicle locked to this device' : 'Lock your vehicle', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              _locked
                  ? 'To change vehicles, replace the lock below. Every curb verdict uses these dimensions.'
                  : 'Verdicts depend on your vehicle class and length. The profile is signed with a key held in the Android Keystore.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (widget.controller.profileRepo.tamperDetected) ...[
              const SizedBox(height: 8),
              _Banner(color: CurbColors.forbidden, text: 'Stored profile failed its integrity check and was reset.'),
            ],
            const SizedBox(height: 16),
            DropdownButtonFormField<VehicleClass>(
              initialValue: _p.vehicleClass,
              decoration: const InputDecoration(labelText: 'Vehicle class'),
              items: [for (final v in VehicleClass.values) DropdownMenuItem(value: v, child: Text(v.label))],
              onChanged: (v) => v == null ? null : _pickClass(v),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: _dim(_len, 'Length ft', max: 80)),
              const SizedBox(width: 8),
              Expanded(child: _dim(_hgt, 'Height ft', max: 15)),
              const SizedBox(width: 8),
              Expanded(child: _dim(_wid, 'Width ft', max: 10)),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  controller: _plate,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'Plate (Pay-by-Plate)'),
                  validator: (v) => (v ?? '').trim().isEmpty ? null : (RegExp(r'^[A-Za-z0-9]{2,8}$').hasMatch(v!.trim()) ? null : '2–8 letters/numbers'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 1,
                child: TextFormField(
                  initialValue: _p.plateState,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 2,
                  decoration: const InputDecoration(labelText: 'State', counterText: ''),
                  onChanged: (v) => _p = _p.copyWith(plateState: v.toUpperCase()),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<PermitType>(
              initialValue: _p.permitType,
              decoration: const InputDecoration(labelText: 'Permit'),
              items: [for (final v in PermitType.values) DropdownMenuItem(value: v, child: Text(v.label))],
              onChanged: (v) => setState(() => _p = _p.copyWith(permitType: v)),
            ),
            if (_error != null) ...[const SizedBox(height: 12), _Banner(color: CurbColors.forbidden, text: _error!)],
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _busy ? null : () => _lock(replace: _locked),
              icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.lock),
              label: Text(_locked ? 'Replace lock' : 'Lock to this device'),
            ),
            if (_locked) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: _unlock, icon: const Icon(Icons.lock_open), label: const Text('Unlock')),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _dim(TextEditingController c, String label, {required double max}) => TextFormField(
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label),
        validator: (v) => _num(v, max: max),
      );

  Widget _receiptView(BuildContext context, RuleLockInReceipt r) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.verified, color: CurbColors.allowed),
            const SizedBox(width: 8),
            Text('Rules locked in', style: Theme.of(context).textTheme.titleLarge),
          ]),
          const SizedBox(height: 12),
          for (final l in r.lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Padding(padding: EdgeInsets.only(top: 6, right: 8), child: Icon(Icons.circle, size: 6)),
                Expanded(child: Text(l)),
              ]),
            ),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
        ]),
      );
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.text});
  final Color color;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
        child: Row(children: [Icon(Icons.info_outline, color: color, size: 18), const SizedBox(width: 8), Expanded(child: Text(text))]),
      );
}
