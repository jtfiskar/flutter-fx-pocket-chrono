import '../ballistics/atmosphere.dart';
import '../ballistics/trajectory_solver.dart';
import 'drag_model.dart';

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

/// Unit for the hold columns: an angle, or sight clicks of
/// [BallisticsSettings.clickValue] [BallisticsSettings.clickUnit].
enum HoldUnit {
  moa('MOA'),
  mrad('MIL'),
  clicks('CLK');

  const HoldUnit(this.label);
  final String label;
}

/// How a sight's click value is quoted. Match pistol and rifle sights are
/// usually quoted as the shift of the point of impact per click at a stated
/// distance ("1 click = 1.2 mm at 10 m"); scopes in MOA or mrad.
enum ClickUnit {
  mmAt10m('mm @ 10 m', 0.001 / 10),
  mmAt50m('mm @ 50 m', 0.001 / 50),
  mmAt100m('mm @ 100 m', 0.001 / 100),
  moa('MOA', BallisticUnits.radiansPerMoa),
  mrad('mrad', 0.001);

  const ClickUnit(this.label, this.radiansPerUnit);

  final String label;

  /// Angle of one unit, radians (small-angle: a shift of x mm at d m is
  /// x / 1000 / d rad).
  final double radiansPerUnit;
}

/// Path / drift unit in metric mode. At 10 m, path differences are a few
/// mm, so cm is too coarse there.
enum MetricLength {
  cm('cm', 0.01),
  mm('mm', 0.001);

  const MetricLength(this.label, this.lengthM);
  final String label;
  final double lengthM;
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

  /// When true, drag is a constant [constantCd] on a [caliberM] circle
  /// instead of [bc] against [dragModel] (see `TrajectoryInput.constantCd`).
  final bool useConstantCd;
  final double constantCd;

  /// Projectile diameter, m (constant-Cd mode only).
  final double caliberM;
  final double sightHeightM;
  final double zeroRangeM;
  final double maxRangeM;

  /// Full-value crosswind, m/s. 0 hides the drift columns.
  final double windMs;

  /// Row spacing in whole [rangeUnit]s.
  final int step;
  final RangeUnit rangeUnit;
  final HoldUnit holdUnit;

  /// Path, drift and sight-height unit when [rangeUnit] is metres.
  final MetricLength metricLength;

  /// One sight click, in [clickUnit]s. Used when [holdUnit] is clicks.
  final double clickValue;
  final ClickUnit clickUnit;

  /// When true, ICAO sea level; otherwise the four fields below.
  final bool standardAtmosphere;
  final double temperatureC;

  /// Sea-level-corrected pressure (the figure a weather report gives),
  /// hPa. Reduced to station pressure using [altitudeM].
  final double pressureHpa;

  /// Relative humidity, 0..1.
  final double humidity;
  final double altitudeM;

  /// Powder-temperature correction of the muzzle velocity (cartridge
  /// ammunition such as .22 LR; irrelevant for air guns). When on, the
  /// session's velocity, taken as measured at [mvTemperatureC], is moved
  /// by [mvTempCoefficient] m/s per °C to [ammoTemperatureC].
  final bool ammoTempEnabled;
  final double mvTemperatureC;
  final double ammoTemperatureC;
  final double mvTempCoefficient;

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
    this.useConstantCd = false,
    this.constantCd = wadcutterCd,
    this.caliberM = 0.0045,
    this.metricLength = MetricLength.cm,
    this.clickValue = 1.0,
    this.clickUnit = ClickUnit.moa,
    this.ammoTempEnabled = false,
    this.mvTemperatureC = 20,
    this.ammoTemperatureC = 20,
    this.mvTempCoefficient = lapuaTempCoefficient,
  });

  /// Default constant Cd for flat-nosed 4.5 mm wadcutters: 0.56, the
  /// flat-head pellet in N. Ladommatos, "Influence of air rifle pellet
  /// geometry on aerodynamic drag", Proc. IMechE Part P 235(4), 257-276
  /// (online 2 Apr 2019, issue Dec 2021), doi:10.1177/1754337119831107,
  /// Table 3 (0.561, wind tunnel at Ma 0.58,
  /// 4.2 % uncertainty; open copy
  /// https://web.archive.org/web/20200309192824id_/https://discovery.ucl.ac.uk/id/eprint/10072258/1/Influence%20of%20air%20rifle%20pellet...pdf).
  /// It is one measured pellet, not a match brand; see the PR notes for the
  /// spread (about ±0.07) and why Cd is near constant at 120-180 m/s.
  static const double wadcutterCd = 0.56;

  /// .22 LR muzzle-velocity temperature sensitivity, m/s per °C: 0.33,
  /// derived (not published as such) from Lapua/Nammo's statement that
  /// Polar Biathlon is loaded to V2.5 = 335 m/s at +20 °C and leaves the
  /// muzzle "around that 325 m/s" at -5 to -15 °C, i.e. 10 m/s over
  /// ~30 °C. Quoted in a Nammo sales manager's reply reproduced in
  /// https://s3.eu-west-1.amazonaws.com/storage.quickbutik.com/stores/18670y/files/BilagorBallisticdata.pdf.
  /// No ammunition maker publishes a per-degree figure; ELEY declines to.
  static const double lapuaTempCoefficient = 0.33;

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

  /// Muzzle velocity to solve with for a session velocity of [measuredMs],
  /// after the optional powder-temperature correction.
  double adjustedMuzzleVelocity(double measuredMs) => ammoTempEnabled
      ? measuredMs + mvTempCoefficient * (ammoTemperatureC - mvTemperatureC)
      : measuredMs;

  /// One click, radians.
  double get clickRad => clickValue * clickUnit.radiansPerUnit;

  /// Yards mode: path, drift and sight height in inches, wind in mph.
  /// Otherwise those use [metricLength] and m/s.
  bool get imperial => rangeUnit == RangeUnit.yards;

  /// Display unit for path, drift and sight height, m per unit.
  double get lengthUnitM =>
      imperial ? BallisticUnits.metresPerInch : metricLength.lengthM;

  String get lengthUnitLabel => imperial ? 'in' : metricLength.label;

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
    bool? useConstantCd,
    double? constantCd,
    double? caliberM,
    MetricLength? metricLength,
    double? clickValue,
    ClickUnit? clickUnit,
    bool? ammoTempEnabled,
    double? mvTemperatureC,
    double? ammoTemperatureC,
    double? mvTempCoefficient,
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
      useConstantCd: useConstantCd ?? this.useConstantCd,
      constantCd: constantCd ?? this.constantCd,
      caliberM: caliberM ?? this.caliberM,
      metricLength: metricLength ?? this.metricLength,
      clickValue: clickValue ?? this.clickValue,
      clickUnit: clickUnit ?? this.clickUnit,
      ammoTempEnabled: ammoTempEnabled ?? this.ammoTempEnabled,
      mvTemperatureC: mvTemperatureC ?? this.mvTemperatureC,
      ammoTemperatureC: ammoTemperatureC ?? this.ammoTemperatureC,
      mvTempCoefficient: mvTempCoefficient ?? this.mvTempCoefficient,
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
        'useConstantCd': useConstantCd,
        'constantCd': constantCd,
        'caliberM': caliberM,
        'metricLength': metricLength.name,
        'clickValue': clickValue,
        'clickUnit': clickUnit.name,
        'ammoTempEnabled': ammoTempEnabled,
        'mvTemperatureC': mvTemperatureC,
        'ammoTemperatureC': ammoTemperatureC,
        'mvTempCoefficient': mvTempCoefficient,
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

    bool flag(String key, bool def) {
      final v = json[key];
      return v is bool ? v : def;
    }

    /// A positive finite number, else [def].
    double pos(String key, double def) {
      final v = dbl(key, def);
      return v > 0 ? v : def;
    }

    final step = json['step'];
    return BallisticsSettings(
      bc: dbl('bc', d.bc),
      dragModel: enumOr(DragModel.values, 'dragModel', d.dragModel),
      sightHeightM: dbl('sightHeightM', d.sightHeightM),
      zeroRangeM: dbl('zeroRangeM', d.zeroRangeM),
      maxRangeM: dbl('maxRangeM', d.maxRangeM),
      windMs: dbl('windMs', d.windMs),
      step: step is int && stepChoices.contains(step) ? step : d.step,
      rangeUnit: enumOr(RangeUnit.values, 'rangeUnit', d.rangeUnit),
      holdUnit: enumOr(HoldUnit.values, 'holdUnit', d.holdUnit),
      standardAtmosphere: flag('standardAtmosphere', d.standardAtmosphere),
      temperatureC: dbl('temperatureC', d.temperatureC),
      pressureHpa: dbl('pressureHpa', d.pressureHpa),
      humidity: dbl('humidity', d.humidity),
      altitudeM: dbl('altitudeM', d.altitudeM),
      useConstantCd: flag('useConstantCd', d.useConstantCd),
      constantCd: pos('constantCd', d.constantCd),
      caliberM: pos('caliberM', d.caliberM),
      metricLength:
          enumOr(MetricLength.values, 'metricLength', d.metricLength),
      clickValue: pos('clickValue', d.clickValue),
      clickUnit: enumOr(ClickUnit.values, 'clickUnit', d.clickUnit),
      ammoTempEnabled: flag('ammoTempEnabled', d.ammoTempEnabled),
      mvTemperatureC: dbl('mvTemperatureC', d.mvTemperatureC),
      ammoTemperatureC: dbl('ammoTemperatureC', d.ammoTemperatureC),
      mvTempCoefficient: dbl('mvTempCoefficient', d.mvTempCoefficient),
    );
  }
}
