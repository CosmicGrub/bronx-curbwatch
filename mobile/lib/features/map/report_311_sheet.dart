// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models/curb_models.dart';
import '../../core/diagnostics/crash_log.dart';

typedef UrlOpener = Future<bool> Function(Uri url);

/// Opens [url] in the browser (or the matching app). Never throws.
Future<bool> openExternalUrl(Uri url) async {
  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (e, st) {
    CrashLog.recordError('open external link', e, st); // callers show a calm "could not open" message
    return false;
  }
}

/// What the user can report to 311 from the curb inspector. CurbWatch never submits anything: the 311 API needs a key we do not
/// have, so this only opens the official NYC311 information page for the topic (it has the "Report" button) and puts the location
/// on the clipboard.
enum Report311Type {
  blockedHydrant('Blocked fire hydrant', 'KA-01986', Icons.fire_hydrant_alt, 'Illegal Parking (covers vehicles blocking a fire hydrant)'),
  blockedDriveway('Blocked driveway', 'KA-01062', Icons.garage_outlined, 'Blocked Driveway'),
  illegalParking('Illegal parking', 'KA-01986', Icons.no_crash_outlined, 'Illegal Parking'),
  abandonedVehicle('Abandoned vehicle', 'KA-02130', Icons.car_crash_outlined, 'Abandoned Vehicle');

  const Report311Type(this.label, this.article, this.icon, this.portalTitle);
  final String label;

  /// NYC311 knowledge-article number. Each page was fetched on 2026-12-01 and carries the matching title; the form behind its
  /// "Report" button is a dynamic Power Apps flow with no stable deep link, so the article page is the verified entry point.
  final String article;
  final IconData icon;
  final String portalTitle;

  Uri get url => Uri.https('portal.311.nyc.gov', '/article/', {'kanumber': article});
}

/// Text the user can paste into the 311 form. Coordinates are the centre of the block face, not the phone's GPS fix.
String report311ClipboardText(CurbSegment s, {String Function(String)? titleCase}) {
  String t(String x) => titleCase != null ? titleCase(x) : _title(x);
  final from = (s.fromStreet ?? '').trim();
  final to = (s.toStreet ?? '').trim();
  final cross = from.isNotEmpty && to.isNotEmpty
      ? '${t(from)} and ${t(to)}'
      : from.isNotEmpty
          ? t(from)
          : to.isNotEmpty
              ? t(to)
              : 'not on file';
  return 'Street: ${t(s.street)}\n'
      'Cross streets: $cross\n'
      'Side of street: ${s.sideName}\n'
      'Block location (lat, lng): ${s.lat.toStringAsFixed(6)}, ${s.lng.toStringAsFixed(6)}';
}

String _title(String s) => s
    .toLowerCase()
    .split(' ')
    .map((w) => w.isEmpty ? w : (RegExp(r'^\d').hasMatch(w) ? w : w[0].toUpperCase() + w.substring(1)))
    .join(' ');

/// Copies the location and opens the 311 page. Returns true when the browser was launched.
Future<bool> handOffTo311(Report311Type type, CurbSegment seg, {UrlOpener opener = openExternalUrl}) async {
  await Clipboard.setData(ClipboardData(text: report311ClipboardText(seg)));
  return opener(type.url);
}

Future<void> showReport311Sheet(BuildContext context, CurbSegment seg, {UrlOpener opener = openExternalUrl}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Report to 311', style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            'CurbWatch does not file the report. Pick a topic: we copy this block\'s street, cross streets and coordinates, then open the official NYC311 page where you submit it yourself. Paste the location into the form.',
            style: Theme.of(ctx).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          for (final t in Report311Type.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(t.icon),
              title: Text(t.label),
              subtitle: Text('NYC311: ${t.portalTitle}'),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () async {
                final messenger = ScaffoldMessenger.of(context);
                Navigator.pop(ctx);
                final ok = await handOffTo311(t, seg, opener: opener);
                messenger.showSnackBar(SnackBar(
                  duration: const Duration(seconds: 8),
                  content: Text(ok
                      ? 'Location copied. Paste it into the 311 form. Save your request number in Vault > 311 to track it.'
                      : 'Location copied, but the 311 page could not open. Go to portal.311.nyc.gov or call 311.'),
                ));
              },
            ),
          const SizedBox(height: 4),
          Text('311 forms can be down for maintenance. You can always call 311 (212-639-9675 outside NYC).', style: Theme.of(ctx).textTheme.bodySmall),
        ]),
      ),
    ),
  );
}
