import 'dart:math';

/// Air the projectile flies through: density (sets drag) and speed of sound
/// (sets Mach, which indexes the drag table).
///
/// The default is the ICAO standard atmosphere at sea level: 15 °C,
/// 1013.25 hPa, dry air, density 1.2250 kg/m³ (0.07647 lb/ft³). BCs are
/// treated as referenced to that standard, which is JBM's default and the
/// convention Applied Ballistics / Berger publish BCs in (verified against
/// JBM output in `test/trajectory_solver_test.dart`). A BC quoted against
/// the older Army Standard Metro atmosphere (59 °F, 29.53 inHg, 78 % RH)
/// should be converted first with [bcFromArmyStandardMetro].
class Atmosphere {
  /// Air temperature, °C.
  final double temperatureC;

  /// Station (absolute) pressure at the firing point, hPa.
  final double pressureHpa;

  /// Relative humidity, 0..1.
  final double relativeHumidity;

  const Atmosphere({
    required this.temperatureC,
    required this.pressureHpa,
    this.relativeHumidity = 0,
  });

  /// ICAO standard atmosphere at sea level.
  static const Atmosphere icao = Atmosphere(
    temperatureC: standardTemperatureC,
    pressureHpa: standardPressureHpa,
  );

  static const double standardTemperatureC = 15.0;
  static const double standardPressureHpa = 1013.25;

  /// Air density of the Army Standard Metro atmosphere, lb/ft³.
  static const double armyStandardMetroDensityLbFt3 = 0.0751265;

  /// Convert a BC quoted against Army Standard Metro (older G1 data, and
  /// BCs JBM's library tags "ASM") to the ICAO reference this solver uses.
  /// The same bullet has a ~1.8 % lower BC under ICAO.
  static double bcFromArmyStandardMetro(double bc) =>
      bc * armyStandardMetroDensityLbFt3 / icao.densityLbFt3;

  /// ICAO standard atmosphere at [altitudeM] above sea level (troposphere,
  /// lapse rate 6.5 °C/km), dry air.
  factory Atmosphere.standardAtAltitude(double altitudeM) {
    return Atmosphere(
      temperatureC: standardTemperatureC - 0.0065 * altitudeM,
      pressureHpa: standardPressureHpa * _stationPressureRatio(altitudeM),
    );
  }

  /// Build from a sea-level-corrected pressure (the "barometer" figure a
  /// weather report gives) and the firing point's altitude. The pressure is
  /// reduced to station pressure with the ICAO barometric formula. At
  /// altitude 0 this is the same as the default constructor.
  factory Atmosphere.fromSeaLevelPressure({
    required double temperatureC,
    required double seaLevelPressureHpa,
    double altitudeM = 0,
    double relativeHumidity = 0,
  }) {
    return Atmosphere(
      temperatureC: temperatureC,
      pressureHpa: seaLevelPressureHpa * _stationPressureRatio(altitudeM),
      relativeHumidity: relativeHumidity,
    );
  }

  static double _stationPressureRatio(double altitudeM) =>
      pow(1 - 2.25577e-5 * altitudeM, 5.25588).toDouble();

  static const double _rDry = 287.05; // J/(kg·K)
  static const double _rVapour = 461.495; // J/(kg·K)
  static const double _gamma = 1.4;

  double get _kelvin => temperatureC + 273.15;

  /// Saturation vapour pressure over water, Pa (Magnus–Tetens, Alduchov &
  /// Eskridge 1996 coefficients).
  double get _saturationVapourPressurePa =>
      610.94 * exp(17.625 * temperatureC / (temperatureC + 243.04));

  /// Air density, kg/m³, treating humid air as a mix of dry air and water
  /// vapour (each an ideal gas at its partial pressure).
  double get densityKgM3 {
    final p = pressureHpa * 100;
    final e = relativeHumidity.clamp(0.0, 1.0) * _saturationVapourPressurePa;
    return (p - e) / (_rDry * _kelvin) + e / (_rVapour * _kelvin);
  }

  /// Speed of sound in dry air at [temperatureC], m/s. Humidity changes it
  /// by well under 0.5 %, which moves Mach (and so the drag table lookup)
  /// by less than the tables' own precision.
  double get speedOfSoundMs => sqrt(_gamma * _rDry * _kelvin);

  /// Density in lb/ft³, the unit most US calculators print.
  double get densityLbFt3 => densityKgM3 * 0.0624279606;

  /// True when this is the ICAO sea-level standard.
  bool get isStandard =>
      temperatureC == standardTemperatureC &&
      pressureHpa == standardPressureHpa &&
      relativeHumidity == 0;

  @override
  String toString() =>
      'Atmosphere(${temperatureC.toStringAsFixed(1)} °C, '
      '${pressureHpa.toStringAsFixed(1)} hPa, '
      '${(relativeHumidity * 100).toStringAsFixed(0)} % RH)';
}
