// ignore_for_file: deprecated_member_use
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/ui/adaptive.dart';

/// Lays the map overlays out in ONE flow so they can never cover each other:
///
///   top    : [hud] (height capped at [hudMaxFraction] of the safe area, scrolls inside the cap)
///   bottom : [panel] at the left, [actions] at the right; both get only the height the HUD left over.
///
/// The empty space between them does not take part in hit testing, so map gestures still reach the map.
/// Tested at 320x568 and 360x640 logical sizes (test/map_overlay_layout_test.dart).
class MapOverlayLayout extends StatelessWidget {
  const MapOverlayLayout({
    super.key,
    required this.hud,
    required this.panel,
    required this.actions,
    this.hudMaxFraction = 0.5,
    this.panelMaxFraction = 0.42,
    this.actionsOnLeft = false,
  });

  /// Keys so tests and tools can measure the two regions.
  static const hudKey = ValueKey('map-overlay-hud');
  static const panelKey = ValueKey('map-overlay-panel');
  static const actionsKey = ValueKey('map-overlay-actions');

  final Widget hud;
  final Widget panel;
  final Widget actions;
  final double hudMaxFraction;
  final double panelMaxFraction;

  /// Swap the sides: buttons at the left, panel at the right (left-handed use).
  final bool actionsOnLeft;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: LayoutBuilder(builder: (context, box) {
          final h = box.maxHeight.isFinite ? box.maxHeight : MediaQuery.sizeOf(context).height;
          final hudMax = h * hudMaxFraction;
          return Column(children: [
            // On a tablet or unfolded Fold the HUD is a card at the left, not a full-width bar.
            Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: hudMax, maxWidth: kOverlayCardMaxWidth * 1.4),
                child: SingleChildScrollView(key: hudKey, child: hud),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: LayoutBuilder(builder: (context, bottom) {
                final panelMax = math.max(0.0, math.min(bottom.maxHeight, h * panelMaxFraction));
                final panelW = Expanded(
                  child: Align(
                    alignment: actionsOnLeft ? Alignment.bottomRight : Alignment.bottomLeft,
                    child: ConstrainedBox(
                      key: panelKey,
                      constraints: BoxConstraints(maxHeight: panelMax, maxWidth: kOverlayCardMaxWidth),
                      child: panel,
                    ),
                  ),
                );
                // Actions scroll (anchored to the bottom) if the space left under the HUD is too short for all of them.
                final actionsW = ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: bottom.maxHeight),
                  child: SingleChildScrollView(key: actionsKey, reverse: true, child: actions),
                );
                return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  if (actionsOnLeft) ...[actionsW, const SizedBox(width: 8), panelW] else ...[panelW, const SizedBox(width: 8), actionsW],
                ]);
              }),
            ),
          ]);
        }),
      ),
    );
  }
}
