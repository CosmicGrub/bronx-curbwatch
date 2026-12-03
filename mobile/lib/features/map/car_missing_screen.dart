// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/location/tow_pound.dart';
import '../../core/session/session_controller.dart';
import '../../core/location/walk_back.dart';
import '../../core/ui/adaptive.dart';

/// "Car not there?": what the city says to do when you come back and the car is gone. Everything shown is static text copied
/// from nyc.gov (dated on screen) plus links to the city's own lookup; the app never sends the plate or location anywhere.
class CarMissingScreen extends StatelessWidget {
  const CarMissingScreen({super.key, required this.controller});
  final SessionController controller;

  Future<void> _open(Uri u) =>
      launchUrl(u, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final s = controller.session;
    const p = TowPound.bronx;
    return Scaffold(
      appBar: AppBar(title: const Text('Car not there?')),
      body: AdaptiveBody(child: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text('First, check you are at the right spot.', style: t.titleMedium),
          const SizedBox(height: 4),
          const Text(
              'Compare with your spot photo and the street name on your parking record. Then:'),
          const SizedBox(height: 12),
          Text('1. Find out if it was towed', style: t.titleMedium),
          const Text(
              'Call 311 or use the city\'s towed-vehicle lookup (you type your plate there, not here).'),
          Wrap(spacing: 8, children: [
            TextButton.icon(
                onPressed: () =>
                    launchUrl(Uri(scheme: 'tel', path: TowPound.phone311)),
                icon: const Icon(Icons.call),
                label: const Text('Call 311')),
            TextButton.icon(
                onPressed: () => _open(TowPound.findTowedUri),
                icon: const Icon(Icons.open_in_new),
                label: const Text('City lookup')),
          ]),
          const SizedBox(height: 8),
          Text('2. If it was towed: the Bronx tow pound', style: t.titleMedium),
          Card(
            child: ListTile(
              leading: const Icon(Icons.local_shipping),
              title: Text(p.address),
              subtitle: Text(
                  '${p.hours.join('\n')}\nClosed: ${TowPound.closedOn}.\nBring: ${TowPound.bring.join(', ')}.'),
              isThreeLine: true,
              trailing: IconButton(
                tooltip: 'Directions to the tow pound',
                icon: const Icon(Icons.directions),
                onPressed: () => _open(Uri.parse(
                    'https://www.google.com/maps/dir/?api=1&destination=${Uri.encodeComponent(p.address)}')),
              ),
            ),
          ),
          Wrap(spacing: 8, children: [
            TextButton(
                onPressed: () => _open(TowPound.retrieveUri),
                child: const Text('How to retrieve a car')),
            TextButton(
                onPressed: () => _open(TowPound.nypdTowPoundsUri),
                child: const Text('Official pound hours')),
          ]),
          const SizedBox(height: 8),
          Text('Good to know', style: t.titleMedium),
          for (final n in TowPound.notes)
            Padding(
                padding: const EdgeInsets.only(top: 6), child: Text('• $n')),
          if (s != null) ...[
            const SizedBox(height: 12),
            Text('Where you parked', style: t.titleMedium),
            const Text(
                'Your parking record and spot photo are in the Vault under "My spots". They can help if you dispute a ticket or tow.'),
            TextButton.icon(
                // On wheels the maps hand-off asks for driving directions, never walking ones.
                onPressed: () => WalkBack.openDirections(s.lat, s.lng,
                    mode: controller.experience.walkingAllowed
                        ? TravelMode.walk
                        : TravelMode.drive),
                icon: const Icon(Icons.map),
                label: const Text('Open the spot in a maps app')),
          ],
          const SizedBox(height: 12),
          Text(
              'Information copied from nyc.gov on ${TowPound.verified}. The city\'s pages win if anything has changed.',
              style: t.bodySmall),
        ]),
      )),
    );
  }
}
