// ignore_for_file: deprecated_member_use
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';

/// Window width classes (Material 3 breakpoints, logical dp).
/// Galaxy Z Fold 5: cover screen ~344 dp wide (compact), unfolded ~690 dp (medium).
/// Galaxy Tab S9 FE: ~750 dp portrait (medium), ~1200 dp landscape (expanded).
enum WindowClass { compact, medium, expanded }

WindowClass windowClassFor(double widthDp) => widthDp < 600
    ? WindowClass.compact
    : (widthDp < 840 ? WindowClass.medium : WindowClass.expanded);

/// Widest a reading column, list or overlay card should get on a big screen.
const double kReadingMaxWidth = 640;
const double kOverlayCardMaxWidth = 460;

/// Keeps list and form screens at a readable width on tablets and unfolded foldables, anchored top-centre.
/// On phones and the Fold cover screen (narrower than [maxWidth]) it changes nothing.
class AdaptiveBody extends StatelessWidget {
  const AdaptiveBody(
      {super.key, required this.child, this.maxWidth = kReadingMaxWidth});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth), child: child),
      );
}

/// Navigation pane width for a window: null = full width (phone, Fold cover screen), else a left-hand pane.
double? navPaneMaxWidth(double widthDp) => windowClassFor(widthDp) == WindowClass.compact ? null : kOverlayCardMaxWidth;

/// The upcoming-turns list needs room: not on compact windows, not on short ones (landscape phones).
bool showUpcomingSteps(double widthDp, double heightDp) => windowClassFor(widthDp) != WindowClass.compact && heightDp >= 600;

/// Curb details open as a left-hand side pane (map stays visible on the right) when the window is wide and tall enough:
/// Fold 5 unfolded, Tab S9 FE. Phones, the Fold cover screen and short landscape phones keep the bottom sheet.
bool useSidePane(Size window) =>
    windowClassFor(window.width) != WindowClass.compact && window.height >= 480;

/// Height of the area below a horizontal fold when a foldable is half-open (laptop posture, e.g. Fold 5 propped up), else null.
/// The map stays above the fold; sheets are limited to the lower half so nothing sits on the hinge.
double? belowHorizontalFold(Size window, List<DisplayFeature> features) {
  for (final f in features) {
    final fold = f.type == DisplayFeatureType.hinge || f.type == DisplayFeatureType.fold;
    final horizontal = f.bounds.width > f.bounds.height;
    if (fold && horizontal && f.state == DisplayFeatureState.postureHalfOpened) {
      final below = window.height - f.bounds.bottom;
      return below >= 200 ? below : null;
    }
  }
  return null;
}

/// Width of the left side pane: normally [kOverlayCardMaxWidth], but never across a vertical hinge (Fold 5 open in book posture):
/// then it fills the left half exactly, so no text sits on the crease.
double leftPaneWidth(List<DisplayFeature> features) {
  for (final f in features) {
    final fold = f.type == DisplayFeatureType.hinge || f.type == DisplayFeatureType.fold;
    if (fold && f.bounds.height > f.bounds.width && f.bounds.left > 200 && f.bounds.left < kOverlayCardMaxWidth) {
      return f.bounds.left;
    }
  }
  return kOverlayCardMaxWidth;
}
