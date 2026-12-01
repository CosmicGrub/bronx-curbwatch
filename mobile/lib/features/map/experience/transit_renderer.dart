// ignore_for_file: curly_braces_in_flow_control_structures
import 'dart:async';

import 'package:maplibre_gl/maplibre_gl.dart';

import '../../../core/diagnostics/crash_log.dart';
import '../../../core/models/curb_models.dart';
import '../../../core/transit/transit_models.dart';
import 'transit_layers.dart';

/// Draws subway/bus/Metro-North lines, stations with labels, bus stops, bus lanes and zone name labels as runtime GeoJSON
/// layers, separate from the verdict dots so a problem here can never blank the dots. Best-effort decoration: any plugin error
/// is logged once and the map keeps working. Not device-tested (see Masterfile section 27/28).
class TransitRenderer {
  TransitRenderer(this._ctl, {this.dark = true});
  final MapLibreMapController _ctl;
  final bool dark;

  bool _installed = false;
  bool _failed = false;
  bool _installing = false;

  Future<bool> _install() async {
    if (_installed) return true;
    if (_failed) return false;
    _installing = true;
    try {
      const empty = {'type': 'FeatureCollection', 'features': <Object>[]};
      for (final s in TransitIds.sources) {
        await _ctl.addGeoJsonSource(s, empty);
      }
      await _ctl.addLineLayer(
          TransitIds.lanesSrc,
          TransitIds.lanes,
          const LineLayerProperties(
              lineColor: '#FF5A36',
              lineWidth: 4.0,
              lineOpacity: 0.85,
              lineDasharray: [2, 1.5]),
          enableInteraction: false);
      await _ctl.addLineLayer(
          TransitIds.linesSrc,
          TransitIds.linesCasing,
          LineLayerProperties(
              lineColor: dark ? '#000000' : '#FFFFFF',
              lineWidth: 5.0,
              lineOpacity: 0.55,
              lineCap: 'round',
              lineJoin: 'round'),
          minzoom: 11,
          enableInteraction: false);
      await _ctl.addLineLayer(
          TransitIds.linesSrc,
          TransitIds.lines,
          const LineLayerProperties(
              lineColor: ['get', 'color'],
              lineWidth: ['get', 'width'],
              lineOpacity: 0.95,
              lineCap: 'round',
              lineJoin: 'round'),
          minzoom: 11,
          enableInteraction: false);
      await _ctl.addCircleLayer(
          TransitIds.stopsSrc,
          TransitIds.stops,
          const CircleLayerProperties(
              circleRadius: 3.0,
              circleColor: '#7A8BA6',
              circleStrokeColor: '#FFFFFF',
              circleStrokeWidth: 1.0),
          minzoom: 15.5,
          enableInteraction: false);
      await _ctl.addCircleLayer(
          TransitIds.stationsSrc,
          TransitIds.stations,
          const CircleLayerProperties(
              circleRadius: 6.0,
              circleColor: '#FFFFFF',
              circleStrokeColor: '#101418',
              circleStrokeWidth: 2.5),
          minzoom: 12,
          enableInteraction: false);
      await _ctl.addSymbolLayer(
        TransitIds.stationsSrc,
        TransitIds.stationLabels,
        const SymbolLayerProperties(
            textField: ['get', 'label'],
            textFont: ['Noto Sans Regular'],
            textSize: 11.0,
            textColor: '#FFFFFF',
            textHaloColor: '#101418',
            textHaloWidth: 1.5,
            textAnchor: 'top',
            textOffset: [0, 0.8],
            textOptional: true),
        minzoom: 14,
        enableInteraction: false,
      );
      await _ctl.addSymbolLayer(
        TransitIds.zoneLabelsSrc,
        TransitIds.zoneLabels,
        const SymbolLayerProperties(
            textField: ['get', 'name'],
            textFont: ['Noto Sans Regular'],
            textSize: 12.0,
            textColor: '#FFFFFF',
            textHaloColor: '#101418',
            textHaloWidth: 1.8,
            textMaxWidth: 8.0),
        enableInteraction: false,
      );
      _installed = true;
      return true;
    } catch (e, st) {
      _failed =
          true; // do not retry on every camera move; the rest of the map keeps working
      CrashLog.recordError('transit layers install', e, st);
      await _removeAll();
      return false;
    }
  }

  /// Replaces what is drawn. Anything not wanted is cleared to an empty collection, so toggling a button off removes it.
  Future<void> update({
    required bool showTransit,
    required bool showZones,
    required List<TransitLine> lines,
    required List<TransitStation> stations,
    required List<BusStop> busStops,
    required List<BusLane> busLanes,
    required List<OverlayZone> zones,
  }) async {
    if (!showTransit && !showZones && !_installed)
      return; // nothing wanted and nothing drawn: do not install for nothing
    if (!await _install()) return;
    const empty = {'type': 'FeatureCollection', 'features': <Object>[]};
    try {
      await _ctl.setGeoJsonSource(
          TransitIds.linesSrc, showTransit ? buildLinesGeoJson(lines) : empty);
      await _ctl.setGeoJsonSource(TransitIds.stationsSrc,
          showTransit ? buildStationsGeoJson(stations) : empty);
      await _ctl.setGeoJsonSource(TransitIds.stopsSrc,
          showTransit ? buildStopsGeoJson(busStops) : empty);
      await _ctl.setGeoJsonSource(
          TransitIds.lanesSrc, showZones ? buildLanesGeoJson(busLanes) : empty);
      await _ctl.setGeoJsonSource(TransitIds.zoneLabelsSrc,
          showZones ? buildZoneLabelsGeoJson(zones) : empty);
    } catch (e, st) {
      CrashLog.recordError('transit layers update', e, st);
    }
  }

  Future<void> remove() async {
    if (!_installed && !_installing) return;
    await _removeAll();
  }

  Future<void> _removeAll() async {
    _installed = false;
    _installing = false;
    for (final l in TransitIds.layers) {
      try {
        await _ctl.removeLayer(l);
      } catch (_) {
        // silent-ok: the layer may already be gone after a style reload; the goal is "not there".
      }
    }
    for (final s in TransitIds.sources) {
      try {
        await _ctl.removeSource(s);
      } catch (_) {
        // silent-ok: same as above.
      }
    }
  }
}
