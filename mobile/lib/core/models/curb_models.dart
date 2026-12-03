import 'dart:convert';
import '../l10n/curb_l10n.dart';

/// Rule precedence (34 RCNY Chapter 4 ordering used by the engine). Lower [priority] wins.
enum RuleCategory {
  noStopping('NO_STOPPING', 0),
  noStanding('NO_STANDING', 1),
  noParking('NO_PARKING', 2),
  commercialLoadingOnly('COMMERCIAL_LOADING_ONLY', 3),
  metered('METERED', 4),
  aspStreetCleaning('ASP_STREET_CLEANING', 5),
  unrestricted7Day('UNRESTRICTED_7_DAY', 6);

  const RuleCategory(this.dbName, this.priority);
  final String dbName;
  final int priority;

  /// An unrecognised category must never read as "unrestricted" (a false "legal"): it falls to the cautious side, no parking.
  static RuleCategory fromDb(String s) =>
      RuleCategory.values.firstWhere((c) => c.dbName == s, orElse: () => RuleCategory.noParking);

  String get label => switch (this) {
        noStopping => CurbL10n.t.ruleCategoryNoStopping,
        noStanding => CurbL10n.t.ruleCategoryNoStanding,
        noParking => CurbL10n.t.ruleCategoryNoParking,
        commercialLoadingOnly => CurbL10n.t.ruleCategoryCommercialLoadingOnly,
        metered => CurbL10n.t.ruleCategoryMetered,
        aspStreetCleaning => CurbL10n.t.ruleCategoryAsp,
        unrestricted7Day => CurbL10n.t.ruleCategoryUnrestricted,
      };
}

class GeoPoint {
  const GeoPoint(this.lat, this.lng);
  final double lat;
  final double lng;
  @override
  bool operator ==(Object other) => other is GeoPoint && other.lat == lat && other.lng == lng;
  @override
  int get hashCode => Object.hash(lat, lng);
  @override
  String toString() => 'GeoPoint($lat, $lng)';
}

class CurbSegment {
  const CurbSegment({
    required this.segmentId,
    required this.boroCode,
    required this.street,
    required this.fromStreet,
    required this.toStreet,
    required this.sideLabel,
    required this.sideName,
    required this.oppositeSegmentId,
    required this.lat,
    required this.lng,
    required this.bearingDeg,
    required this.lengthFt,
    required this.usableCurbLengthFt,
    required this.zoneType,
    required this.isParkway,
    required this.aceRoutes,
    required this.floodProne,
    required this.feederM,
    this.axisDeg,
  });

  final String segmentId;
  final String boroCode;
  final String street;
  final String? fromStreet;
  final String? toStreet;
  final String sideLabel; // N/S/E/W
  final String sideName; // North/South/East/West
  final String? oppositeSegmentId;
  final double lat;
  final double lng;
  final double? bearingDeg; // bearing from this curb toward the opposite curb
  final double lengthFt;
  final double usableCurbLengthFt;
  final String zoneType; // R residential, C commercial, M industrial (IBZ)
  final bool isParkway;
  final List<String> aceRoutes;
  final bool floodProne;
  final double? feederM;

  /// Direction of the street itself (0..180, no travel sense), from the signs on this block face. Null in older packs and
  /// where the signs span too little to tell. Not [bearingDeg], which points ACROSS the street to the opposite curb.
  final double? axisDeg;

  bool get isResidential => zoneType == 'R';
  bool get isIndustrialBusinessZone => zoneType == 'M';

  String get oppositeSideName => switch (sideLabel) {
        'N' => CurbL10n.t.sideSouth,
        'S' => CurbL10n.t.sideNorth,
        'E' => CurbL10n.t.sideWest,
        'W' => CurbL10n.t.sideEast,
        _ => CurbL10n.t.sideOpposite,
      };

  String get displayName {
    final from = fromStreet ?? '';
    final to = toStreet ?? '';
    final span = (from.isNotEmpty && to.isNotEmpty) ? ' · $from → $to' : '';
    return '${_title(street)}$span';
  }

  factory CurbSegment.fromRow(Map<String, Object?> r) => CurbSegment(
        segmentId: r['segment_id'] as String,
        boroCode: r['boro_code'] as String,
        street: r['street'] as String,
        fromStreet: r['from_street'] as String?,
        toStreet: r['to_street'] as String?,
        sideLabel: r['side_label'] as String,
        sideName: r['side_name'] as String,
        oppositeSegmentId: r['opposite_segment_id'] as String?,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        bearingDeg: (r['bearing_deg'] as num?)?.toDouble(),
        lengthFt: (r['length_ft'] as num).toDouble(),
        usableCurbLengthFt: (r['usable_curb_length_ft'] as num).toDouble(),
        zoneType: (r['zone_type'] as String?) ?? 'R',
        isParkway: ((r['is_parkway'] as num?) ?? 0) != 0,
        aceRoutes: ((r['ace_routes'] as String?) ?? '').split(',').where((s) => s.isNotEmpty).toList(),
        floodProne: ((r['flood_prone'] as num?) ?? 0) != 0,
        feederM: (r['feeder_m'] as num?)?.toDouble(),
        axisDeg: (r['axis_deg'] as num?)?.toDouble(),
      );

  static String _title(String s) => s
      .toLowerCase()
      .split(' ')
      .map((w) => w.isEmpty ? w : (RegExp(r'^\d').hasMatch(w) ? w : w[0].toUpperCase() + w.substring(1)))
      .join(' ');
}

class SignRule {
  const SignRule({
    required this.ruleId,
    required this.segmentId,
    required this.category,
    required this.daysMask,
    required this.startMin,
    required this.endMin,
    required this.maxStayMin,
    required this.isPaid,
    required this.schoolDaysOnly,
    required this.permitExempt,
    required this.rawText,
  });

  final String ruleId;
  final String segmentId;
  final RuleCategory category;
  final int daysMask; // Mon = bit0 .. Sun = bit6
  final int startMin;
  final int endMin; // 1440 == midnight
  final int? maxStayMin;
  final bool isPaid;
  final bool schoolDaysOnly;
  final Set<String> permitExempt;
  final String rawText;

  bool appliesOnWeekday(int dartWeekday) => (daysMask >> (dartWeekday - 1)) & 1 == 1;

  factory SignRule.fromRow(Map<String, Object?> r) => SignRule(
        ruleId: r['rule_id'] as String,
        segmentId: r['segment_id'] as String,
        category: RuleCategory.fromDb(r['category'] as String),
        daysMask: r['days_mask'] as int,
        startMin: r['start_min'] as int,
        endMin: r['end_min'] as int,
        maxStayMin: r['max_stay_min'] as int?,
        isPaid: ((r['is_paid'] as num?) ?? 0) != 0,
        schoolDaysOnly: ((r['school_days_only'] as num?) ?? 0) != 0,
        permitExempt: ((r['permit_exempt'] as String?) ?? '').split(',').where((s) => s.isNotEmpty).toSet(),
        rawText: r['raw_text'] as String,
      );
}

class MeterZone {
  const MeterZone({
    required this.zoneId,
    required this.segmentId,
    required this.lat,
    required this.lng,
    required this.rateCentsPerHour,
    required this.maxMinutes,
  });
  final String zoneId;
  final String? segmentId;
  final double lat;
  final double lng;
  final int? rateCentsPerHour;
  final int? maxMinutes;

  factory MeterZone.fromRow(Map<String, Object?> r) => MeterZone(
        zoneId: r['zone_id'] as String,
        segmentId: r['segment_id'] as String?,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        rateCentsPerHour: r['rate_cents_hr'] as int?,
        maxMinutes: r['max_minutes'] as int?,
      );
}

class ConstructionPermit {
  const ConstructionPermit({
    required this.permitId,
    required this.segmentId,
    required this.street,
    required this.start,
    required this.end,
    required this.purpose,
  });
  final String permitId;
  final String segmentId;
  final String? street;
  final DateTime start; // NYC wall-clock (naive)
  final DateTime end;
  final String? purpose;

  /// Pack timestamps are UTC ISO strings; permits are stored as NYC wall clock for the engine.
  factory ConstructionPermit.fromRow(Map<String, Object?> r, DateTime Function(DateTime utc) toWall) =>
      ConstructionPermit(
        permitId: r['permit_id'] as String,
        segmentId: r['segment_id'] as String,
        street: r['street'] as String?,
        start: toWall(DateTime.parse(r['start_ts'] as String)),
        end: toWall(DateTime.parse(r['end_ts'] as String)),
        purpose: r['purpose'] as String?,
      );
}

class LinkAnchor {
  const LinkAnchor({required this.anchorId, required this.bssid, required this.lat, required this.lng, required this.segmentId});
  final String anchorId;
  final String? bssid;
  final double lat;
  final double lng;
  final String? segmentId;

  factory LinkAnchor.fromRow(Map<String, Object?> r) => LinkAnchor(
        anchorId: r['anchor_id'] as String,
        bssid: (r['bssid'] as String?)?.toLowerCase(),
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        segmentId: r['segment_id'] as String?,
      );
}

class Garage {
  const Garage({
    required this.garageId,
    required this.name,
    required this.address,
    required this.lat,
    required this.lng,
    required this.maxHeightFt,
    required this.suvSurcharge,
    required this.capacity,
  });
  final String garageId;
  final String name;
  final String? address;
  final double lat;
  final double lng;
  final double? maxHeightFt; // null = not published
  final bool? suvSurcharge; // null = unknown
  final int? capacity;

  factory Garage.fromRow(Map<String, Object?> r) => Garage(
        garageId: r['garage_id'] as String,
        name: r['name'] as String,
        address: r['address'] as String?,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        maxHeightFt: (r['max_height_ft'] as num?)?.toDouble(),
        suvSurcharge: r['suv_surcharge'] == null ? null : (r['suv_surcharge'] as num) != 0,
        capacity: r['capacity'] as int?,
      );
}

class OverlayZone {
  OverlayZone({required this.overlayId, required this.kind, required this.name, required this.polygon});
  final String overlayId;
  final String kind; // IBZ | STADIUM | ...
  final String name;
  final List<GeoPoint> polygon;

  factory OverlayZone.fromRow(Map<String, Object?> r) {
    final raw = jsonDecode(r['polygon_json'] as String) as List;
    return OverlayZone(
      overlayId: r['overlay_id'] as String,
      kind: r['kind'] as String,
      name: r['name'] as String,
      polygon: [for (final p in raw) GeoPoint((p[0] as num).toDouble(), (p[1] as num).toDouble())],
    );
  }

  bool contains(double lat, double lng) {
    var inside = false;
    final n = polygon.length;
    for (var i = 0; i < n; i++) {
      final a = polygon[i];
      final b = polygon[(i + 1) % n];
      if ((a.lat > lat) != (b.lat > lat)) {
        final xAt = (b.lng - a.lng) * (lat - a.lat) / (b.lat - a.lat) + a.lng;
        if (lng < xAt) inside = !inside;
      }
    }
    return inside;
  }
}

class TransitStop {
  const TransitStop({required this.stopId, required this.name, required this.kind, required this.lat, required this.lng});
  final String stopId;
  final String name;
  final String kind;
  final double lat;
  final double lng;

  factory TransitStop.fromRow(Map<String, Object?> r) => TransitStop(
        stopId: r['stop_id'] as String,
        name: r['name'] as String,
        kind: r['kind'] as String,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
      );
}

enum SessionSource { manual, bluetooth, carAction, motion }

/// An active (or finished) parking session. All instants are real instants (UTC); the engine
/// converts to NYC wall-clock through [NycClock].
class ParkingSession {
  ParkingSession({
    required this.id,
    required this.segmentId,
    required this.lat,
    required this.lng,
    required this.startedAt,
    required this.source,
    this.paidUntil,
    this.paidZoneLat,
    this.paidZoneLng,
    this.plate,
    this.endedAt,
    this.sideFlipped = false,
  });

  final String id;
  String segmentId;
  double lat;
  double lng;
  final DateTime startedAt;
  final SessionSource source;
  DateTime? paidUntil;
  double? paidZoneLat;
  double? paidZoneLng;
  String? plate;
  DateTime? endedAt;
  bool sideFlipped;

  bool get isActive => endedAt == null;

  Map<String, Object?> toRow() => {
        'id': id,
        'segment_id': segmentId,
        'lat': lat,
        'lng': lng,
        'started_at': startedAt.toUtc().millisecondsSinceEpoch,
        'source': source.name,
        'paid_until': paidUntil?.toUtc().millisecondsSinceEpoch,
        'paid_zone_lat': paidZoneLat,
        'paid_zone_lng': paidZoneLng,
        'plate': plate,
        'ended_at': endedAt?.toUtc().millisecondsSinceEpoch,
        'side_flipped': sideFlipped ? 1 : 0,
      };

  factory ParkingSession.fromRow(Map<String, Object?> r) => ParkingSession(
        id: r['id'] as String,
        segmentId: r['segment_id'] as String,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        startedAt: DateTime.fromMillisecondsSinceEpoch(r['started_at'] as int, isUtc: true),
        source: SessionSource.values.firstWhere((s) => s.name == r['source'], orElse: () => SessionSource.manual),
        paidUntil: r['paid_until'] == null ? null : DateTime.fromMillisecondsSinceEpoch(r['paid_until'] as int, isUtc: true),
        paidZoneLat: (r['paid_zone_lat'] as num?)?.toDouble(),
        paidZoneLng: (r['paid_zone_lng'] as num?)?.toDouble(),
        plate: r['plate'] as String?,
        endedAt: r['ended_at'] == null ? null : DateTime.fromMillisecondsSinceEpoch(r['ended_at'] as int, isUtc: true),
        sideFlipped: ((r['side_flipped'] as num?) ?? 0) != 0,
      );
}

enum VaultKind { muniReceipt, parkNycReceipt, paperSign, summons, spotPhoto, parkRecord }

/// A scanned artefact kept offline in the vault. `data` holds the parsed fields as JSON.
class VaultEntry {
  VaultEntry({
    required this.id,
    required this.kind,
    required this.capturedAt,
    required this.rawText,
    required this.data,
    this.imagePath,
    this.resolved = false,
  });
  final String id;
  final VaultKind kind;
  final DateTime capturedAt; // real instant
  final String rawText;
  final Map<String, Object?> data;
  final String? imagePath;
  bool resolved;

  Map<String, Object?> toRow() => {
        'id': id,
        'kind': kind.name,
        'captured_at': capturedAt.toUtc().millisecondsSinceEpoch,
        'raw_text': rawText,
        'data_json': jsonEncode(data),
        'image_path': imagePath,
        'resolved': resolved ? 1 : 0,
      };

  factory VaultEntry.fromRow(Map<String, Object?> r) => VaultEntry(
        id: r['id'] as String,
        kind: VaultKind.values.firstWhere((k) => k.name == r['kind']),
        capturedAt: DateTime.fromMillisecondsSinceEpoch(r['captured_at'] as int, isUtc: true),
        rawText: r['raw_text'] as String,
        data: (jsonDecode(r['data_json'] as String) as Map).cast<String, Object?>(),
        imagePath: r['image_path'] as String?,
        resolved: ((r['resolved'] as num?) ?? 0) != 0,
      );
}
