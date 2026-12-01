// ignore_for_file: deprecated_member_use
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/models/curb_models.dart';
import 'report_311_sheet.dart' show UrlOpener, openExternalUrl;
import '../../core/diagnostics/crash_log.dart';

/// Hand-off to the official ParkNYC app. CurbWatch handles no payment: it only opens the store page and, when our meter data has
/// it, copies the zone number. The Android and iOS links are the ones NYC itself publishes on portal.311.nyc.gov (KA-01238).
///
/// Verified 2026-12-01: Play `net.sharewire.Nycdot` is "ParkNYC powered by Flowbird" by "NYCDOT ITT"; iOS id1135073877 is the same app.
/// ParkMobile (`net.sharewire.parkmobilev2`) is a different service and is not what NYC points drivers to for street meters; `com.parkmobile`
/// is the unrelated EasyPark app. A look-alike "ParkNYC: Street Parking" (iOS id1642060340) is a third-party app and is deliberately NOT used.
class ParkNycHandoff {
  const ParkNycHandoff._();

  static final androidUrl = Uri.https('play.google.com', '/store/apps/details', {'id': 'net.sharewire.Nycdot'});
  static final iosUrl = Uri.https('apps.apple.com', '/us/app/parknyc/id1135073877');
  static final webUrl = Uri.https('www.parknycapp.com', '/');

  static Uri storeUrl(TargetPlatform p) => p == TargetPlatform.iOS ? iosUrl : androidUrl;

  /// The ParkNYC zone ("pay by cell") number. In the pack, `meter_zones.zone_id` is the city's `pay_by_cel` value, so a real pack
  /// has digits only; demo/fixture packs use ids like `fxm0`, which must never be shown as a zone.
  static String? zoneNumber(MeterZone? z) {
    final id = z?.zoneId.trim() ?? '';
    return RegExp(r'^\d{4,8}$').hasMatch(id) ? id : null;
  }

  static const receiptHint = 'After you pay, scan the receipt or session screen in Vault to get an expiry alert.';

  /// Copies the zone (if known), then opens the store page, falling back to the official ParkNYC site.
  static Future<bool> open({MeterZone? zone, TargetPlatform? platform, UrlOpener opener = openExternalUrl}) async {
    final z = zoneNumber(zone);
    if (z != null) await Clipboard.setData(ClipboardData(text: z));
    final p = platform ?? defaultTargetPlatform;
    if (await opener(storeUrl(p))) return true;
    return opener(webUrl);
  }
}

/// "Pay for parking" button plus the zone line and receipt hint. Shown under the meter card.
class PayForParkingButton extends StatelessWidget {
  const PayForParkingButton({super.key, required this.zone, this.opener = openExternalUrl, this.platform});
  final MeterZone? zone;
  final UrlOpener opener;
  final TargetPlatform? platform;

  @override
  Widget build(BuildContext context) {
    final z = ParkNycHandoff.zoneNumber(zone);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      FilledButton.tonalIcon(
        icon: const Icon(Icons.open_in_new),
        label: const Text('Pay for parking (ParkNYC)'),
        onPressed: () async {
          final messenger = ScaffoldMessenger.of(context);
          final ok = await ParkNycHandoff.open(zone: zone, platform: platform, opener: opener);
          messenger.showSnackBar(SnackBar(
            content: Text(ok
                ? (z != null ? 'ParkNYC zone $z copied. Pay in the ParkNYC app. ${ParkNycHandoff.receiptHint}' : 'Pay in the ParkNYC app. ${ParkNycHandoff.receiptHint}')
                : 'Could not open ParkNYC. Search "ParkNYC" in your app store.'),
          ));
        },
      ),
      const SizedBox(height: 4),
      Text(
        z != null ? 'ParkNYC zone for this block: $z (copied when you tap). CurbWatch does not take payments.' : 'CurbWatch does not take payments. Enter the zone number printed on the meter sign.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      Text(ParkNycHandoff.receiptHint, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

/// Loads the block's meter zone from the pack and shows [PayForParkingButton]. Reloads when the segment changes (other side).
class PayForParkingSection extends StatefulWidget {
  const PayForParkingSection({super.key, required this.loadZone, required this.segmentId, this.opener = openExternalUrl});
  final Future<MeterZone?> Function(String segmentId) loadZone;
  final String segmentId;
  final UrlOpener opener;

  @override
  State<PayForParkingSection> createState() => _PayForParkingSectionState();
}

class _PayForParkingSectionState extends State<PayForParkingSection> {
  MeterZone? _zone;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PayForParkingSection old) {
    super.didUpdateWidget(old);
    if (old.segmentId != widget.segmentId) {
      _zone = null;
      _load();
    }
  }

  Future<void> _load() async {
    final id = widget.segmentId;
    MeterZone? z;
    try {
      z = await widget.loadZone(id);
    } catch (e, st) {
      CrashLog.recordError('meter zone lookup', e, st); // no zone is fine: the button still works
      z = null;
    }
    if (mounted && id == widget.segmentId) setState(() => _zone = z);
  }

  @override
  Widget build(BuildContext context) => PayForParkingButton(zone: _zone, opener: widget.opener);
}
