// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/privacy/network_ledger.dart';

/// Settings > Network activity. Everything the app has sent since it started: which declared host, why, how much, when to the
/// minute. It never shows addresses searched, positions, plates or any URL, because none of that is recorded.
class NetworkLedgerScreen extends StatefulWidget {
  const NetworkLedgerScreen({super.key, NetworkLedger? ledger}) : _ledger = ledger;
  final NetworkLedger? _ledger;
  @override
  State<NetworkLedgerScreen> createState() => _NetworkLedgerScreenState();
}

class _NetworkLedgerScreenState extends State<NetworkLedgerScreen> {
  NetworkLedger get _l => widget._ledger ?? NetworkLedger.instance;

  static String _bytes(int b) => b < 1024 ? '$b B' : (b < 1024 * 1024 ? '${(b / 1024).toStringAsFixed(1)} KB' : '${(b / 1048576).toStringAsFixed(1)} MB');
  static String _t(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')} UTC';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totals = _l.totals();
    final entries = _l.entries.reversed.take(60).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Network activity')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Since the app started. Kept in memory only; it is gone when the app closes or you delete your data. Addresses, places and plates are never recorded here.',
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 14),
        Text('Places this app is allowed to contact', style: theme.textTheme.titleSmall),
        for (final e in _l.allDeclared.entries)
          ListTile(
            key: ValueKey('declared-${e.key}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(e.key),
            subtitle: Text(totals[e.key] == null ? '${e.value}. No requests yet.' : '${e.value}. ${totals[e.key]!.requests} requests, ${_bytes(totals[e.key]!.bytesIn)} received, ${_bytes(totals[e.key]!.bytesOut)} sent.'),
          ),
        for (final e in NetworkLedger.outOfBand.entries)
          ListTile(key: ValueKey('oob-${e.key}'), dense: true, contentPadding: EdgeInsets.zero, title: Text(e.key), subtitle: Text(e.value)),
        const SizedBox(height: 10),
        Text('Blocked attempts', style: theme.textTheme.titleSmall),
        Builder(builder: (_) {
          final b = _l.entries.where((e) => e.blocked).toList();
          if (b.isEmpty) return const Padding(padding: EdgeInsets.only(top: 4), child: Text('None. Nothing tried to reach an undeclared host.', key: ValueKey('no-blocked')));
          return Column(children: [for (final e in b.reversed.take(20)) ListTile(dense: true, contentPadding: EdgeInsets.zero, title: Text(e.host), subtitle: Text('${_t(e.at)}: refused, not sent'))]);
        }),
        const SizedBox(height: 10),
        Text('Recent requests', style: theme.textTheme.titleSmall),
        if (entries.isEmpty) const Padding(padding: EdgeInsets.only(top: 4), child: Text('No requests yet.', key: ValueKey('no-entries'))),
        for (final e in entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('${e.host}  ${e.status ?? (e.blocked ? "refused" : "failed")}'),
            subtitle: Text('${_t(e.at)}  ${e.purpose}  ${_bytes(e.bytesIn)} in, ${_bytes(e.bytesOut)} out${e.errorType == null ? '' : '  (${e.errorType})'}'),
          ),
        const SizedBox(height: 10),
        OutlinedButton(key: const ValueKey('ledger-clear'), onPressed: () => setState(_l.clear), child: const Text('Clear this list')),
      ]),
    );
  }
}
