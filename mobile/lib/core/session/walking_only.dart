// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'experience_mode.dart';

/// Shows [child] only while walking is allowed. If the car connects while a walking-only screen is open (for example the
/// compass "Guide me to the car" screen), the child is removed from the tree (which stops its location stream) and the route
/// closes itself. No text, no animation.
class WalkingOnly extends StatefulWidget {
  const WalkingOnly({super.key, required this.experience, required this.child});
  final ExperienceModeController experience;
  final Widget child;
  @override
  State<WalkingOnly> createState() => _WalkingOnlyState();
}

class _WalkingOnlyState extends State<WalkingOnly> {
  bool _popScheduled = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.experience,
        builder: (context, _) {
          if (widget.experience.walkingAllowed) {
            _popScheduled = false;
            return widget.child;
          }
          if (!_popScheduled) {
            _popScheduled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !widget.experience.walkingAllowed) Navigator.of(context).maybePop();
            });
          }
          return const Scaffold(body: SizedBox.shrink());
        },
      );
}
