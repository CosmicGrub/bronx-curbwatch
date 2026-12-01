import 'dart:ui' show Brightness;

/// Which OpenFreeMap-hosted style to show. Both are the unmodified public styles from tiles.openfreemap.org (the same
/// host the app already uses), so nothing is customised or self-hosted. Night uses the `dark` style so the map stops
/// being a bright slab on a dark app.
class MapBasemap {
  const MapBasemap._();
  static const day = 'https://tiles.openfreemap.org/styles/liberty';
  static const night = 'https://tiles.openfreemap.org/styles/dark';
  static String styleFor(Brightness b) => b == Brightness.dark ? night : day;
}
