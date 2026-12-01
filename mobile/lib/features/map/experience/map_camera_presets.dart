/// Camera presets for the 2D / 2.5D map experience (Team M scaffold; not wired into the screen yet).
///
/// Tilt is the only thing that makes the map "2.5D": MapLibre renders the same vector tiles with a pitched camera.
/// Values are goals to be tuned on a phone; nothing here has been measured on a device.
enum MapViewMode { flat, tilt, drive }

class CameraPreset {
  const CameraPreset({required this.mode, required this.pitch, required this.zoom, required this.headingUp, required this.animationMs});
  final MapViewMode mode;
  final double pitch; // degrees, 0 = straight down, MapLibre allows up to 60 (85 with maxPitch)
  final double zoom;
  final bool headingUp; // rotate the map so travel direction points up (only meaningful with a live heading)
  final int animationMs;
}

class MapCameraPresets {
  const MapCameraPresets._();
  static const flat = CameraPreset(mode: MapViewMode.flat, pitch: 0, zoom: 15.5, headingUp: false, animationMs: 450);
  static const tilt = CameraPreset(mode: MapViewMode.tilt, pitch: 45, zoom: 16.0, headingUp: false, animationMs: 600);
  static const drive = CameraPreset(mode: MapViewMode.drive, pitch: 58, zoom: 17.0, headingUp: true, animationMs: 700);

  static CameraPreset of(MapViewMode m) => switch (m) { MapViewMode.flat => flat, MapViewMode.tilt => tilt, MapViewMode.drive => drive };

  /// Animation length for a preset change. Zero when the user or the phone asked for reduced motion.
  static int durationMs(CameraPreset p, {required bool reduceMotion}) => reduceMotion ? 0 : p.animationMs;

  /// Cycles Flat -> Tilt -> Drive -> Flat for a single "view" button.
  static MapViewMode next(MapViewMode m) => MapViewMode.values[(m.index + 1) % MapViewMode.values.length];
}
