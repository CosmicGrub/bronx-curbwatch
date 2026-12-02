// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'package:flutter/material.dart';

import '../../core/session/session_controller.dart';
import '../../core/transit/transit_context.dart';

/// "Transit here": nearest station and walk, bus stop, bus lane and camera notes for a place. Informational only; it never
/// changes a verdict. Shows nothing while loading or when the transit pack is missing or nothing is near.
class TransitNotesView extends StatefulWidget {
  const TransitNotesView(
      {super.key,
      required this.controller,
      required this.lat,
      required this.lng,
      this.maxNotes = 4});
  final SessionController controller;
  final double lat;
  final double lng;
  final int maxNotes;
  @override
  State<TransitNotesView> createState() => _TransitNotesViewState();
}

class _TransitNotesViewState extends State<TransitNotesView> {
  late Future<List<TransitNote>> _f = _load();

  Future<List<TransitNote>> _load() =>
      widget.controller.transitNotesFor(widget.lat, widget.lng);

  @override
  void didUpdateWidget(covariant TransitNotesView old) {
    super.didUpdateWidget(old);
    if (old.lat != widget.lat || old.lng != widget.lng) _f = _load();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller.experience,
      builder: (context, _) => _notes(context),
    );
  }

  Widget _notes(BuildContext context) {
    final walking = widget.controller.experience.walkingAllowed;
    return FutureBuilder<List<TransitNote>>(
      future: _f,
      builder: (context, snap) {
        final notes = snap.data;
        if (notes == null || notes.isEmpty) return const SizedBox.shrink();
        final t = Theme.of(context).textTheme.bodySmall;
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final n in notes.take(widget.maxNotes))
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(_icon(n),
                          size: 16,
                          semanticLabel: n.caution ? 'Caution' : 'Transit'),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(n.textFor(walkingAllowed: walking),
                              style: t)),
                    ]),
              ),
          ]),
        );
      },
    );
  }

  static IconData _icon(TransitNote n) {
    switch (n.kind) {
      case TransitNoteKind.station:
        return Icons.directions_subway;
      case TransitNoteKind.busStop:
        return Icons.directions_bus;
      case TransitNoteKind.busLane:
        return Icons.alt_route;
      case TransitNoteKind.camera:
        return Icons.videocam;
    }
  }
}
