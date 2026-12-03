// ignore_for_file: deprecated_member_use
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
