import '../ballistics/atmosphere.dart';
import '../ballistics/drag_model.dart';
import '../ballistics/trajectory_solver.dart';

/// Distance unit the ballistics table is laid out in. Also picks the unit
/// for sight height and drop (in / cm) and for wind (mph / m/s).
enum RangeUnit {
  yards('yd', BallisticUnits.metresPerYard),
  metres('m', 1.0);

  const RangeUnit(this.label, this.lengthM);

  final String label;

  /// Length of one unit, m.
  final double lengthM;
}

/// Angular unit for the hold columns.
enum HoldUnit {
  moa('MOA'),
  mrad('MIL');

  const HoldUnit(this.label);
  final String label;
}

/// The user's ballistics-table inputs, persisted between visits. Lengths
/// are stored in SI so switching [rangeUnit] never loses precision.
///
/// Muzzle velocity and projectile weight are deliberately absent: they
/// come from the session the table is opened from.
class BallisticsSettings {
  /// Ballistic coefficient, lb/in², against [dragModel].
  final double bc;
  final DragModel dragModel;
  final double sightHeightM;
  final double zeroRangeM;
  final double maxRangeM;

  /// Full-value crosswind, m/s. 0 hides the drift columns.
  final double windMs;

  /// Row spacing in whole [rangeUnit]s.
  final int step;
  final RangeUnit rangeUnit;
  final HoldUnit holdUnit;

  /// When true, ICAO sea level; otherwise the four fields below.
  final bool standardAtmosphere;
  final double temperatureC;

  /// Sea-level-corrected pressure (the figure a weather report gives),
  /// hPa. Reduced to station pressure using [altitudeM].
  final double pressureHpa;

  /// Relative humidity, 0..1.
  final double humidity;
  final double altitudeM;

  const BallisticsSettings({
    required this.bc,
    required this.dragModel,
    required this.sightHeightM,
    required this.zeroRangeM,
    required this.maxRangeM,
    required this.windMs,
    required this.step,
    required this.rangeUnit,
    required this.holdUnit,
    required this.standardAtmosphere,
    required this.temperatureC,
    required this.pressureHpa,
    required this.humidity,
    required this.altitudeM,
  });

  /// Step choices offered in the UI, in [rangeUnit]s.
  static const List<int> stepChoices = [1, 2, 5, 10, 25];

  /// First-run defaults, sized for a .22 pellet (this app's main users are
  /// FX airgun chronograph owners): G1 0.030, 2 in sight height, 30 yd zero,
  /// 100 yd table in 2 yd steps.
  factory BallisticsSettings.defaults({RangeUnit unit = RangeUnit.yards}) {
    final yd = unit == RangeUnit.yards;
    return BallisticsSettings(
      bc: 0.030,
      dragModel: DragModel.g1,
      sightHeightM: yd ? 2.0 * BallisticUnits.metresPerInch : 0.05,
      zeroRangeM: yd ? 30 * BallisticUnits.metresPerYard : 30,
      maxRangeM: yd ? 100 * BallisticUnits.metresPerYard : 100,
      windMs: 0,
      step: 2,
      rangeUnit: unit,
      holdUnit: yd ? HoldUnit.moa : HoldUnit.mrad,
      standardAtmosphere: true,
      temperatureC: Atmosphere.standardTemperatureC,
      pressureHpa: Atmosphere.standardPressureHpa,
      humidity: 0,
      altitudeM: 0,
    );
  }

  Atmosphere get atmosphere => standardAtmosphere
      ? Atmosphere.icao
      : Atmosphere.fromSeaLevelPressure(
          temperatureC: temperatureC,
          seaLevelPressureHpa: pressureHpa,
          altitudeM: altitudeM,
          relativeHumidity: humidity,
        );

  BallisticsSettings copyWith({
    double? bc,
    DragModel? dragModel,
    double? sightHeightM,
    double? zeroRangeM,
    double? maxRangeM,
    double? windMs,
    int? step,
    RangeUnit? rangeUnit,
    HoldUnit? holdUnit,
    bool? standardAtmosphere,
    double? temperatureC,
    double? pressureHpa,
    double? humidity,
    double? altitudeM,
  }) {
    return BallisticsSettings(
      bc: bc ?? this.bc,
      dragModel: dragModel ?? this.dragModel,
      sightHeightM: sightHeightM ?? this.sightHeightM,
      zeroRangeM: zeroRangeM ?? this.zeroRangeM,
      maxRangeM: maxRangeM ?? this.maxRangeM,
      windMs: windMs ?? this.windMs,
      step: step ?? this.step,
      rangeUnit: rangeUnit ?? this.rangeUnit,
      holdUnit: holdUnit ?? this.holdUnit,
      standardAtmosphere: standardAtmosphere ?? this.standardAtmosphere,
      temperatureC: temperatureC ?? this.temperatureC,
      pressureHpa: pressureHpa ?? this.pressureHpa,
      humidity: humidity ?? this.humidity,
      altitudeM: altitudeM ?? this.altitudeM,
    );
  }

  /// Switch the table to [unit], rounding zero and max range to the
  /// nearest whole [unit] (at least 1) so a 30 yd zero reads 27 m, not
  /// 27.4 m. Sight height and wind keep their exact values.
  BallisticsSettings withRangeUnit(RangeUnit unit) {
    if (unit == rangeUnit) return this;
    double snap(double m) =>
        (m / unit.lengthM).round().clamp(1, 1 << 30) * unit.lengthM;
    return copyWith(
      rangeUnit: unit,
      zeroRangeM: snap(zeroRangeM),
      maxRangeM: snap(maxRangeM),
    );
  }

  Map<String, dynamic> toJson() => {
        'bc': bc,
        'dragModel': dragModel.name,
        'sightHeightM': sightHeightM,
        'zeroRangeM': zeroRangeM,
        'maxRangeM': maxRangeM,
        'windMs': windMs,
        'step': step,
        'rangeUnit': rangeUnit.name,
        'holdUnit': holdUnit.name,
        'standardAtmosphere': standardAtmosphere,
        'temperatureC': temperatureC,
        'pressureHpa': pressureHpa,
        'humidity': humidity,
        'altitudeM': altitudeM,
      };

  /// Lenient: any missing or malformed field falls back to [fallback]'s.
  factory BallisticsSettings.fromJson(
    Map<String, dynamic> json, {
    BallisticsSettings? fallback,
  }) {
    final d = fallback ?? BallisticsSettings.defaults();
    double dbl(String key, double def) {
      final v = json[key];
      return v is num && v.isFinite ? v.toDouble() : def;
    }

    T enumOr<T extends Enum>(List<T> values, String key, T def) {
      final v = json[key];
      for (final e in values) {
        if (e.name == v) return e;
      }
      return def;
    }

    final step = json['step'];
    return BallisticsSettings(
      bc: dbl('bc', d.bc),
      dragModel: DragModel.fromName(json['dragModel'] as String?) ??
          d.dragModel,
      sightHeightM: dbl('sightHeightM', d.sightHeightM),
      zeroRangeM: dbl('zeroRangeM', d.zeroRangeM),
      maxRangeM: dbl('maxRangeM', d.maxRangeM),
      windMs: dbl('windMs', d.windMs),
      step: step is int && stepChoices.contains(step) ? step : d.step,
      rangeUnit: enumOr(RangeUnit.values, 'rangeUnit', d.rangeUnit),
      holdUnit: enumOr(HoldUnit.values, 'holdUnit', d.holdUnit),
      standardAtmosphere: json['standardAtmosphere'] is bool
          ? json['standardAtmosphere'] as bool
          : d.standardAtmosphere,
      temperatureC: dbl('temperatureC', d.temperatureC),
      pressureHpa: dbl('pressureHpa', d.pressureHpa),
      humidity: dbl('humidity', d.humidity),
      altitudeM: dbl('altitudeM', d.altitudeM),
    );
  }
}
