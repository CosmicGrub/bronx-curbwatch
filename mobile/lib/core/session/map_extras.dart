import '../models/curb_models.dart';
import '../settings/app_settings.dart';
import '../sync/nyc_open_data.dart';

enum ExtraKind {
  closure('!', 'Street-work closure'),
  meter('M', 'Paid meter zone'),
  garage('P', 'Garage');

  const ExtraKind(this.glyph, this.label);

  /// One letter drawn on the dot, so the layer never relies on colour alone.
  final String glyph;
  final String label;
}

class ExtraPoint {
  const ExtraPoint(this.kind, this.lat, this.lng);
  final ExtraKind kind;
  final double lat, lng;
}

/// Optional map layers the user turned on in Settings. Pure data: the screen only draws what this returns.
/// None of these points feed the rule engine or change a verdict.
class MapExtras {
  MapExtras({required this.closures, required this.metersNear, required this.garagesNear});
  final List<NycClosure> Function() closures;
  final Future<List<MeterZone>> Function(double lat, double lng) metersNear;
  final Future<List<Garage>> Function(double lat, double lng) garagesNear;

  Future<List<ExtraPoint>> load(AppSettings s, double lat, double lng, {DateTime? wallNow}) async {
    final out = <ExtraPoint>[];
    if (s.layerClosures) {
      for (final c in closures()) {
        if (wallNow != null && (c.end.isBefore(wallNow) || c.start.isAfter(wallNow.add(const Duration(days: 1))))) continue;
        out.add(ExtraPoint(ExtraKind.closure, c.lat, c.lng));
      }
    }
    if (s.layerMeters) {
      for (final m in await metersNear(lat, lng)) {
        out.add(ExtraPoint(ExtraKind.meter, m.lat, m.lng));
      }
    }
    if (s.layerGarages) {
      for (final g in await garagesNear(lat, lng)) {
        out.add(ExtraPoint(ExtraKind.garage, g.lat, g.lng));
      }
    }
    return out;
  }
}
