import 'dart:convert';
import '../l10n/curb_l10n.dart';

enum VehicleClass {
  civilianPov,
  rentalMovingTruck,
  commercialAltered,
  commercialUnaltered,
  fhvTaxi,
  tractorTrailer;

  String get label => switch (this) {
        civilianPov => 'Civilian car / SUV',
        rentalMovingTruck => 'Rental / moving truck',
        commercialAltered => 'Commercial (altered)',
        commercialUnaltered => 'Commercial (unaltered)',
        fhvTaxi => 'FHV / Taxi',
        tractorTrailer => 'Tractor-trailer',
      };

  /// Truck-class vehicles are subject to the residential overnight truck ban.
  bool get isTruck => this == rentalMovingTruck || this == commercialAltered || this == commercialUnaltered || this == tractorTrailer;

  /// Commercial-plate vehicles are subject to the 3-hour daytime commercial parking cap.
  bool get isCommercial => isTruck;

  /// Eligible to use "commercial vehicles only" loading zones.
  bool get mayUseCommercialZones => isTruck;

  double get defaultLengthFeet => switch (this) {
        civilianPov => 15.0,
        rentalMovingTruck => 22.0,
        commercialAltered => 19.0,
        commercialUnaltered => 18.0,
        fhvTaxi => 16.0,
        tractorTrailer => 65.0,
      };

  double get defaultHeightFeet => switch (this) {
        civilianPov => 5.5,
        rentalMovingTruck => 10.5,
        commercialAltered => 8.0,
        commercialUnaltered => 7.0,
        fhvTaxi => 5.0,
        tractorTrailer => 13.5,
      };

  double get defaultWidthFeet => switch (this) {
        civilianPov => 6.0,
        rentalMovingTruck => 8.0,
        commercialAltered => 6.5,
        commercialUnaltered => 6.5,
        fhvTaxi => 6.0,
        tractorTrailer => 8.5,
      };
}

enum PermitType {
  none,
  nycPppd,
  clergyPressOfficial;

  String get label => switch (this) {
        none => 'No permit',
        nycPppd => 'NYC PPPD (disability)',
        clergyPressOfficial => 'Clergy / Press / Official',
      };
}

enum Mission {
  parkUnattended,
  activeLoading,
  quickDropOff,
  spotSniper;

  String get label => switch (this) {
        parkUnattended => CurbL10n.t.missionPark,
        activeLoading => CurbL10n.t.missionLoad,
        quickDropOff => CurbL10n.t.missionDropOff,
        spotSniper => CurbL10n.t.missionSpotSniper,
      };

  /// How far ahead a restriction start makes a currently-legal curb "restricted".
  Duration get horizon => switch (this) {
        parkUnattended => const Duration(hours: 24),
        activeLoading => const Duration(hours: 2),
        quickDropOff => const Duration(minutes: 15),
        spotSniper => const Duration(hours: 8),
      };
}

class VehicleProfile {
  const VehicleProfile({
    this.vehicleClass = VehicleClass.civilianPov,
    this.lengthFeet = 15.0,
    this.heightFeet = 5.5,
    this.widthFeet = 6.0,
    this.licensePlate = '',
    this.plateState = 'NY',
    this.permitType = PermitType.none,
  });

  final VehicleClass vehicleClass;
  final double lengthFeet;
  final double heightFeet;
  final double widthFeet;
  final String licensePlate;
  final String plateState;
  final PermitType permitType;

  /// Default profile used until the user locks a vehicle to this device.
  static const VehicleProfile civilianDefault = VehicleProfile();

  bool get hasPlate => licensePlate.trim().isNotEmpty;

  /// Pay-by-Plate display, e.g. "NY · ABC1234".
  String get payByPlate => hasPlate ? '$plateState · ${licensePlate.toUpperCase()}' : 'No plate set';

  /// Curb length required to park: vehicle length plus a 3 ft manoeuvring buffer.
  double get requiredCurbFeet => lengthFeet + 3.0;

  VehicleProfile copyWith({
    VehicleClass? vehicleClass,
    double? lengthFeet,
    double? heightFeet,
    double? widthFeet,
    String? licensePlate,
    String? plateState,
    PermitType? permitType,
  }) =>
      VehicleProfile(
        vehicleClass: vehicleClass ?? this.vehicleClass,
        lengthFeet: lengthFeet ?? this.lengthFeet,
        heightFeet: heightFeet ?? this.heightFeet,
        widthFeet: widthFeet ?? this.widthFeet,
        licensePlate: licensePlate ?? this.licensePlate,
        plateState: plateState ?? this.plateState,
        permitType: permitType ?? this.permitType,
      );

  Map<String, Object?> toJson() => {
        'vehicleClass': vehicleClass.name,
        'lengthFeet': lengthFeet,
        'heightFeet': heightFeet,
        'widthFeet': widthFeet,
        'licensePlate': licensePlate,
        'plateState': plateState,
        'permitType': permitType.name,
      };

  String toCanonicalJson() => jsonEncode(toJson());

  factory VehicleProfile.fromJson(Map<String, Object?> j) => VehicleProfile(
        vehicleClass: VehicleClass.values.firstWhere((c) => c.name == j['vehicleClass'], orElse: () => VehicleClass.civilianPov),
        lengthFeet: (j['lengthFeet'] as num?)?.toDouble() ?? 15.0,
        heightFeet: (j['heightFeet'] as num?)?.toDouble() ?? 5.5,
        widthFeet: (j['widthFeet'] as num?)?.toDouble() ?? 6.0,
        licensePlate: (j['licensePlate'] as String?) ?? '',
        plateState: (j['plateState'] as String?) ?? 'NY',
        permitType: PermitType.values.firstWhere((p) => p.name == j['permitType'], orElse: () => PermitType.none),
      );

  @override
  bool operator ==(Object other) => other is VehicleProfile && other.toCanonicalJson() == toCanonicalJson();
  @override
  int get hashCode => toCanonicalJson().hashCode;

  /// Validation used by the lock sheet. Returns null when valid.
  String? validate() {
    if (lengthFeet < 6 || lengthFeet > 75) return 'Length must be between 6 and 75 ft';
    if (heightFeet < 3 || heightFeet > 14.5) return 'Height must be between 3 and 14.5 ft';
    if (widthFeet < 4 || widthFeet > 9) return 'Width must be between 4 and 9 ft';
    final p = licensePlate.trim();
    if (p.isNotEmpty && !RegExp(r'^[A-Za-z0-9 \-]{2,8}$').hasMatch(p)) return 'Plate must be 2-8 letters/numbers';
    if (!RegExp(r'^[A-Z]{2}$').hasMatch(plateState)) return 'Plate state must be a 2-letter code';
    return null;
  }
}

/// The "Rule Lock-In Receipt" shown after locking a vehicle: exactly which rules the engine will enforce.
class RuleLockInReceipt {
  RuleLockInReceipt({required this.profile, required this.lockedAt, required this.lines});
  final VehicleProfile profile;
  final DateTime lockedAt;
  final List<String> lines;

  factory RuleLockInReceipt.forProfile(VehicleProfile p, DateTime lockedAt) {
    final lines = <String>[
      'Vehicle: ${p.vehicleClass.label} · ${p.lengthFeet.toStringAsFixed(1)} ft L × ${p.heightFeet.toStringAsFixed(1)} ft H × ${p.widthFeet.toStringAsFixed(1)} ft W',
      'Curb fit: a curb must offer at least ${p.requiredCurbFeet.toStringAsFixed(1)} ft usable (length + 3 ft).',
      'Hydrants: 15 ft clearance each side is removed from every curb.',
      'Grace: +5 min after a restriction starts or a meter expires (34 RCNY § 4-08).',
    ];
    if (p.vehicleClass.isTruck) {
      lines.add('Truck ban: no parking on residential streets 9:00 PM – 5:00 AM (Hunts Point & Port Morris IBZ excepted).');
    }
    if (p.vehicleClass.isCommercial) {
      lines.add('Commercial cap: 3-hour maximum while parked 5:00 AM – 9:00 PM.');
      lines.add('Commercial-only loading zones are available to this vehicle (loading/unloading only).');
    } else {
      lines.add('Commercial-only loading zones are NOT available to this vehicle.');
    }
    if (p.vehicleClass == VehicleClass.tractorTrailer) {
      lines.add('Tractor-trailer: barred from residential curbs at all hours.');
    }
    if (p.vehicleClass != VehicleClass.civilianPov && p.vehicleClass != VehicleClass.fhvTaxi) {
      lines.add('Parkways: commercial vehicles are barred from NYC parkway curbs.');
    }
    switch (p.permitType) {
      case PermitType.none:
        break;
      case PermitType.nycPppd:
        lines.add('PPPD permit: signs that exempt disability-permit vehicles are honoured.');
      case PermitType.clergyPressOfficial:
        lines.add('Clergy/Press/Official permit: signs that exempt authorised vehicles are honoured.');
    }
    lines.add('Pay-by-Plate: ${p.payByPlate}.');
    return RuleLockInReceipt(profile: p, lockedAt: lockedAt, lines: lines);
  }
}
