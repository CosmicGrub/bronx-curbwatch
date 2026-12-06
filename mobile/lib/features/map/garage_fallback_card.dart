// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/sync/reservation_links.dart';
import '../../core/theme/app_theme.dart';

/// Shown where curb parking is not allowed: nearest garages plus a hand-off to SpotHero or ParkWhiz.
/// The garage dataset has no prices or live availability, so none are shown.
class GarageFallbackCard extends StatelessWidget {
  const GarageFallbackCard({super.key, required this.garages, required this.lat, required this.lng, this.title = 'Garages nearby', this.reason});
  final List<GarageFit> garages;
  final double lat;
  final double lng;
  final String title;
  final String? reason;

  Future<void> _open(BuildContext context, Uri uri) async {
    final ok = await ReservationLinks.open(uri);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open the link. Check that a browser is available.')));
    }
  }

  Future<void> _chooseSite(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(
            title: Text('Find reservable parking'),
            subtitle: Text('Opens in your browser. Prices and availability are shown by the site, not by CurbWatch.'),
          ),
          ListTile(
            leading: const Icon(Icons.open_in_new),
            title: const Text('SpotHero'),
            onTap: () {
              Navigator.pop(ctx);
              _open(context, ReservationLinks.spotHero(lat, lng));
            },
          ),
          ListTile(
            leading: const Icon(Icons.open_in_new),
            title: const Text('ParkWhiz'),
            onTap: () {
              Navigator.pop(ctx);
              _open(context, ReservationLinks.parkWhiz(lat, lng));
            },
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.local_parking, size: 18),
            const SizedBox(width: 8),
            Text(title, style: theme.textTheme.titleSmall),
          ]),
          if (reason != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(reason!, style: theme.textTheme.bodySmall)),
          const SizedBox(height: 6),
          if (garages.isEmpty)
            const Text('No garages on file within range.')
          else
            for (final g in garages.take(3))
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(Icons.garage_outlined, color: g.heightOk == false ? CurbColors.forbidden : CurbColors.accent),
                title: Text(g.garage.name),
                subtitle: Text([
                  DisplayFormat.distance(g.distanceM),
                  if (g.garage.maxHeightFt != null) 'clearance ${g.garage.maxHeightFt!.toStringAsFixed(1)} ft',
                  if (g.heightOk == false) 'too tall for your vehicle',
                  if (g.suvSurchargeLikely) 'SUV surcharge likely',
                ].join(' · ')),
              ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () => _chooseSite(context),
              icon: const Icon(Icons.travel_explore),
              label: const Text('Find reservable parking'),
            ),
          ),
          Text('Garage list is from city data: no prices or live availability.', style: theme.textTheme.bodySmall?.copyWith(color: CurbColors.ink.withValues(alpha: .78))),
        ]),
      ),
    );
  }
}
