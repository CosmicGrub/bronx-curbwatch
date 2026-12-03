// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/release/release_notes.dart';
import '../../core/ui/adaptive.dart';

String _label(ChangeKind k) => switch (k) {
      ChangeKind.added => 'New',
      ChangeKind.improved => 'Better',
      ChangeKind.fixed => 'Fixed',
      ChangeKind.headsUp => 'Good to know',
    };

IconData _icon(ChangeKind k) => switch (k) {
      ChangeKind.added => Icons.add_circle_outline,
      ChangeKind.improved => Icons.trending_up,
      ChangeKind.fixed => Icons.build_circle_outlined,
      ChangeKind.headsUp => Icons.info_outline,
    };

/// One version's notes. Used by the full screen and by the one-time dialog.
class ReleaseNoteView extends StatelessWidget {
  const ReleaseNoteView({super.key, required this.note, this.compact = false});
  final ReleaseNote note;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Semantics(header: true, child: Text('Version ${note.version}', style: t.titleMedium)),
      Text('${note.headline} (${note.date})', style: t.bodyMedium),
      const SizedBox(height: 8),
      for (final c in note.changes)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            label: '${_label(c.kind)}: ${c.text}',
            excludeSemantics: true,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(_icon(c.kind), size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text.rich(TextSpan(children: [TextSpan(text: '${_label(c.kind)}. ', style: const TextStyle(fontWeight: FontWeight.w700)), TextSpan(text: c.text)]))),
            ]),
          ),
        ),
    ]);
  }
}

class WhatsNewScreen extends StatelessWidget {
  const WhatsNewScreen({super.key, this.notes = kReleaseNotes});
  final List<ReleaseNote> notes;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('What\'s new')),
        body: AdaptiveBody(child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: notes.length,
          separatorBuilder: (_, __) => const Divider(height: 32),
          itemBuilder: (_, i) => ReleaseNoteView(note: notes[i]),
        )),
      );
}

/// Shows the notes for every build newer than the last one seen, once. Safe to call on every launch.
Future<void> showWhatsNewIfNeeded(BuildContext context, {required int currentBuild, required Future<int?> Function() lastSeen, required Future<void> Function(int) markSeen, List<ReleaseNote> all = kReleaseNotes}) async {
  final seen = await lastSeen();
  if (seen != null && seen >= currentBuild) return;
  final fresh = notesSince(seen, all: all).where((n) => n.build <= currentBuild).toList();
  await markSeen(currentBuild); // mark first: a crash in the dialog must not make it reappear forever
  if (fresh.isEmpty || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('What\'s new'),
      content: SingleChildScrollView(child: ReleaseNoteView(note: fresh.first, compact: true)),
      actions: [
        if (fresh.length > 1)
          TextButton(onPressed: () { Navigator.pop(ctx); Navigator.push(context, MaterialPageRoute<void>(builder: (_) => WhatsNewScreen(notes: fresh))); }, child: const Text('See earlier changes')),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Got it')),
      ],
    ),
  );
}
