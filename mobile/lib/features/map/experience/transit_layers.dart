import '../../../core/models/curb_models.dart';
import '../../../core/transit/transit_models.dart';

/// Layer/source ids for the transit and zone drawing (all added at runtime as GeoJSON, so a style reload simply drops them
/// and the renderer re-adds them).
class TransitIds {
  const TransitIds._();
  static const linesSrc = 'cw-tr-lines-src';
  static const stationsSrc = 'cw-tr-stations-src';
  static const stopsSrc = 'cw-tr-stops-src';
  static const lanesSrc = 'cw-tr-lanes-src';
  static const zoneLabelsSrc = 'cw-tr-zonelabels-src';
  static const linesCasing = 'cw-tr-lines-casing';
  static const lines = 'cw-tr-lines';
  static const lanes = 'cw-tr-lanes';
  static const stops = 'cw-tr-stops';
  static const stations = 'cw-tr-stations';
  static const stationLabels = 'cw-tr-station-labels';
  static const zoneLabels = 'cw-tr-zone-labels';
  static const sources = [
    linesSrc,
    stationsSrc,
    stopsSrc,
    lanesSrc,
    zoneLabelsSrc
  ];
  static const layers = [
    linesCasing,
    lines,
    lanes,
    stops,
    stations,
    stationLabels,
    zoneLabels
  ];
}

/// Colour-blind-aware set (Okabe-Ito) for subway routes. Our own colours on purpose: MTA bullets, logos and its map need a
/// licence, so lines are told apart by these colours plus a text label, never by borrowed artwork.
const List<String> kSubwayPalette = [
  '#E69F00',
  '#56B4E9',
  '#009E73',
  '#F0E442',
  '#0072B2',
  '#D55E00',
  '#CC79A7',
  '#BBBBBB'
];

String lineColorFor(TransitLine l) {
  switch (l.kind) {
    case 'bus-sbs':
      return '#2E9BFF';
    case 'bus-express':
      return '#9B7BFF';
    case 'bus-local':
      return '#7A8BA6';
    case 'metro-north':
      return '#C77DFF';
    default:
      var h = 0;
      for (final c in l.routeId.codeUnits) {
        h = (h * 31 + c) & 0x7fffffff;
      }
      return kSubwayPalette[h % kSubwayPalette.length];
  }
}

double lineWidthFor(TransitLine l) =>
    l.kind == 'subway' ? 3.5 : (l.kind == 'bus-sbs' ? 2.5 : 1.6);

Map<String, dynamic> _fc(List<Map<String, dynamic>> f) =>
    {'type': 'FeatureCollection', 'features': f};

Map<String, dynamic> _point(
        double lat, double lng, Map<String, Object?> props) =>
    {
      'type': 'Feature',
      'properties': props,
      'geometry': {
        'type': 'Point',
        'coordinates': [lng, lat],
      },
    };

Map<String, dynamic> _line(
        List<List<double>> coords, Map<String, Object?> props) =>
    {
      'type': 'Feature',
      'properties': props,
      'geometry': {
        'type': 'LineString',
        'coordinates': [
          for (final p in coords) [p[1], p[0]]
        ], // GeoJSON order is [lng, lat]
      },
    };

/// Lines with fewer than two points are skipped (never drawn as a dot).
Map<String, dynamic> buildLinesGeoJson(Iterable<TransitLine> lines,
        {bool buses = true}) =>
    _fc([
      for (final l in lines)
        if (l.coords.length >= 2 && (buses || !l.kind.startsWith('bus')))
          _line(l.coords, {
            'route': l.routeId,
            'kind': l.kind,
            'color': lineColorFor(l),
            'width': lineWidthFor(l)
          }),
    ]);

Map<String, dynamic> buildStationsGeoJson(Iterable<TransitStation> stations) =>
    _fc([
      for (final s in stations)
        _point(s.lat, s.lng, {
          'name': s.name,
          'label':
              s.routes.isEmpty ? s.name : '${s.name} (${s.routes.join(' ')})'
        }),
    ]);

Map<String, dynamic> buildStopsGeoJson(Iterable<BusStop> stops) => _fc([
      for (final b in stops) _point(b.lat, b.lng, {'name': b.name})
    ]);

Map<String, dynamic> buildLanesGeoJson(Iterable<BusLane> lanes) => _fc([
      for (final l in lanes)
        if (l.coords.length >= 2) _line(l.coords, {'street': l.street}),
    ]);

/// One label point per zone, at the centroid of its outline (average of the vertices; zones are small and convex enough).
Map<String, dynamic> buildZoneLabelsGeoJson(Iterable<OverlayZone> zones) =>
    _fc([
      for (final z in zones)
        if (z.polygon.isNotEmpty)
          _point(
            z.polygon.map((p) => p.lat).reduce((a, b) => a + b) /
                z.polygon.length,
            z.polygon.map((p) => p.lng).reduce((a, b) => a + b) /
                z.polygon.length,
            {'name': z.name, 'kind': z.kind},
          ),
    ]);

/// Words for each zone kind, used by the tap sheet and the legend. Honest about what the zone changes.
class ZoneInfo {
  const ZoneInfo(this.title, this.body);
  final String title;
  final String body;

  static ZoneInfo of(OverlayZone z) {
    switch (z.kind) {
      case 'STADIUM':
        return ZoneInfo('${z.name} area',
            'Game days bring parking lockouts around the stadium (about 3 hours before to 5 hours after a game). The app checks the game schedule when it is online. Check posted signs.');
      case 'IBZ':
        return ZoneInfo('${z.name} (industrial business zone)',
            'An industrial area. Trucks may park here overnight where residential areas ban them; cars follow the posted signs. The outline is approximate: the exact boundary is not in this data.');
      default:
        return ZoneInfo(z.name, 'A special area. Check posted signs.');
    }
  }
}
