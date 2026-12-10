// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

/// iPhone 17 Pro Max, as the browser sees it: 440 x 956 CSS points in portrait (1320 x 2868 px at 3x).
/// Safe areas: portrait top 62 (Dynamic Island), bottom 34 (home indicator); landscape left and right 62, bottom 21.
/// Source for the screen size and the pixel ratio: Apple's iPhone 17 Pro Max display specification.
class IphoneSpec {
  const IphoneSpec._();
  static const double width = 440;
  static const double height = 956;
  static const double pixelRatio = 3;
  static const double cornerRadius = 62; // display corner radius in points (device bezel is larger)
  static const EdgeInsets portraitInsets = EdgeInsets.only(top: 62, bottom: 34);
  static const EdgeInsets landscapeInsets = EdgeInsets.only(left: 62, right: 62, bottom: 21);
  static const Size islandPortrait = Size(126, 37);

  static Size size(bool landscape) => landscape ? const Size(height, width) : const Size(width, height);
  static EdgeInsets insets(bool landscape) => landscape ? landscapeInsets : portraitInsets;

  /// A real phone (or anything narrower than a tablet) is shown full screen; a bigger window gets the device frame.
  static bool needsFrame(Size window) => window.shortestSide > 520;
}

/// Shows [child] full screen on a phone. On a bigger screen (desktop, iPad) it draws an iPhone 17 Pro Max at its real
/// size, scaled to fit, with the Dynamic Island, the same safe areas and a rotate button. The child sees the device's size
/// and insets through MediaQuery, so SafeArea and every layout behave as they would on the phone.
class IphoneFrame extends StatefulWidget {
  const IphoneFrame({super.key, required this.child});
  final Widget child;

  @override
  State<IphoneFrame> createState() => _IphoneFrameState();
}

class _IphoneFrameState extends State<IphoneFrame> {
  bool _landscape = false;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    if (!IphoneSpec.needsFrame(mq.size)) {
      // A real phone: Flutter web reports no safe areas, so supply the iPhone's own
      // (Dynamic Island, home indicator) unless the browser already gave some.
      if (mq.padding != EdgeInsets.zero) return widget.child;
      final land = mq.size.width > mq.size.height;
      final ins = IphoneSpec.insets(land);
      return MediaQuery(data: mq.copyWith(padding: ins, viewPadding: ins), child: widget.child);
    }
    final dev = IphoneSpec.size(_landscape);
    final inset = IphoneSpec.insets(_landscape);
    const bezel = 14.0;
    return ColoredBox(
      color: const Color(0xFF1B1B1D),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Text('iPhone 17 Pro Max  440 x 956 pt  @3x', style: TextStyle(color: Colors.white70, fontSize: 13)),
              const SizedBox(width: 12),
              Semantics(
                button: true,
                label: 'Rotate the phone',
                child: IconButton(
                  key: const ValueKey('rotate-phone'),
                  color: Colors.white,
                  tooltip: 'Rotate',
                  icon: const Icon(Icons.screen_rotation),
                  onPressed: () => setState(() => _landscape = !_landscape),
                ),
              ),
            ]),
          ),
          Expanded(
            child: Center(
              child: FittedBox(
                fit: BoxFit.contain,
                child: Container(
                  key: const ValueKey('phone-body'),
                  padding: const EdgeInsets.all(bezel),
                  decoration: BoxDecoration(color: const Color(0xFF0B0B0C), borderRadius: BorderRadius.circular(IphoneSpec.cornerRadius + bezel), border: Border.all(color: const Color(0xFF3A3A3D), width: 3)),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(IphoneSpec.cornerRadius),
                    child: SizedBox(
                      width: dev.width,
                      height: dev.height,
                      child: MediaQuery(
                        data: mq.copyWith(size: dev, padding: inset, viewPadding: inset, viewInsets: EdgeInsets.zero, devicePixelRatio: IphoneSpec.pixelRatio),
                        child: Stack(children: [
                          Positioned.fill(child: widget.child),
                          IgnorePointer(child: _island(_landscape)),
                        ]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _island(bool landscape) {
    final pill = Container(
      width: landscape ? IphoneSpec.islandPortrait.height : IphoneSpec.islandPortrait.width,
      height: landscape ? IphoneSpec.islandPortrait.width : IphoneSpec.islandPortrait.height,
      decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(20)),
    );
    return landscape ? Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 11), child: pill)) : Align(alignment: Alignment.topCenter, child: Padding(padding: const EdgeInsets.only(top: 11), child: pill));
  }
}
