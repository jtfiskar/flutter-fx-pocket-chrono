import '../ballistics/trajectory_solver.dart' show BallisticUnits;
import 'ballistics_settings.dart';
import 'drag_model.dart';

/// One-tap starting points: two generic scoped setups, then metric match
/// disciplines. A preset fills the table inputs (sight height, zero, range,
/// step, units, click value, and for some the drag) and, like any edit on
/// the page, saves them, replacing the user's saved sight height and zero.
/// It never touches the muzzle velocity or projectile weight, which come
/// from the session, the crosswind, or the atmosphere. Every value can be
/// edited after.
///
/// The scope presets keep the BC and drag model in use (the chronograph's
/// measured BC, or the user's own); see [setsBc].
///
/// Sources for each number are given next to it. Where only one maker's
/// figure was found it is used as "typical" and says so; sights vary, so
/// users should enter their own sight height and click value.
enum BallisticsPreset {
  scope50yd('Scope 50 yd'),
  scope100yd('Scope 100 yd'),
  rimfire50m('.22 LR 50 m'),
  airRifle10m('10 m air rifle');

  const BallisticsPreset(this.label);

  final String label;

  /// One line describing what the preset assumes, for the picker.
  String get summary => switch (this) {
        scope50yd => 'Air rifle or rimfire scope: sight 1.5 in, zero 50 yd, '
            'to 100 yd in 1 yd steps, 1/4 MOA clicks; keeps your BC',
        scope100yd => 'Hunting rifle or AR-15 scope: sight 1.5 in (AR-15 '
            'about 2.6 in), zero 100 yd, to 500 yd in 5 yd steps, '
            '1/4 MOA clicks; keeps your BC',
        airRifle10m => '4.5 mm wadcutter, Cd ${_cd(BallisticsSettings.wadcutterCd)}, '
            'sight 27 mm, zero 10 m, clicks 0.2 mm @ 10 m',
        rimfire50m => 'RA4 BC 0.112 (40 gr round nose), sight 40 mm, '
            'zero 50 m, clicks 3 mm @ 50 m',
      };

  static String _cd(double cd) => cd.toStringAsFixed(2);

  /// Whether the preset brings its own BC and drag model, replacing a
  /// chronograph prefill. The scope presets do not: they solve with the BC
  /// in use. A constant-Cd preset does not either; it sets the prefill aside
  /// and leaves it offered ("Use session BC").
  bool get setsBc => this == rimfire50m;

  BallisticsSettings _scope(BallisticsSettings s,
      {required int zeroYd, required int maxYd, required int step}) {
    return s.copyWith(
      // Back to the BC and drag model from a constant-Cd preset.
      useConstantCd: false,
      // 1.5 in: a typical low-mounted scope over the bore. AR-15s with
      // their straight stock sit about 2.6 in. Users should measure theirs.
      sightHeightM: 1.5 * BallisticUnits.metresPerInch,
      zeroRangeM: zeroYd * BallisticUnits.metresPerYard,
      maxRangeM: maxYd * BallisticUnits.metresPerYard,
      step: step,
      rangeUnit: RangeUnit.yards,
      holdUnit: HoldUnit.moa,
      // 1/4 MOA per click: the usual hunting-scope turret.
      clickValue: 0.25,
      clickUnit: ClickUnit.moa,
      ammoTempEnabled: false,
    );
  }

  BallisticsSettings applyTo(BallisticsSettings s) {
    switch (this) {
      case scope50yd:
        return _scope(s, zeroYd: 50, maxYd: 100, step: 1);
      case scope100yd:
        return _scope(s, zeroYd: 100, maxYd: 500, step: 5);
      case airRifle10m:
        return s.copyWith(
          useConstantCd: true,
          constantCd: BallisticsSettings.wadcutterCd,
          // ISSF 10 m pellets are 4.5 mm (.177).
          caliberM: 0.0045,
          // Feinwerkbau 800 manual: "Sight height from barrel centre
          // approx. mm 27 (40-60*)" (40-60 mm with the Vario risers).
          sightHeightM: 0.027,
          zeroRangeM: 10,
          maxRangeM: 15,
          step: 1,
          rangeUnit: RangeUnit.metres,
          metricLength: MetricLength.mm,
          holdUnit: HoldUnit.clicks,
          // FWB 800 diopter "approx. 0.2 mm per click" at 10 m; Centra SPY
          // Long and Walther LG500 "Diopter Match" also 0.2 mm @ 10 m.
          clickValue: 0.2,
          clickUnit: ClickUnit.mmAt10m,
          ammoTempEnabled: false,
        );
      case rimfire50m:
        return s.copyWith(
          useConstantCd: false,
          // ELEY: "The ballistic coefficient of ELEY .22LR ammunition is
          // 0.112, using the RA4 drag model" (40 gr lead round nose).
          bc: 0.112,
          dragModel: DragModel.ra4,
          // Lapua and SK trajectory tables assume "Visierlinie 40 mm über
          // der Laufseelenachse"; no biathlon or match-rifle maker
          // publishes one.
          sightHeightM: 0.040,
          zeroRangeM: 50,
          maxRangeM: 100,
          step: 1,
          rangeUnit: RangeUnit.metres,
          metricLength: MetricLength.mm,
          holdUnit: HoldUnit.clicks,
          // A 50 m match or biathlon diopter. Biathlon diopters are commonly
          // quoted as 3 mm @ 50 m per click
          // (Gehmann 590-B biathlon listing; Anschütz's official chart for
          // its 8012 diopter gives 2.74-3.43 mm @ 50 m for 750-600 mm
          // sight length).
          clickValue: 3,
          clickUnit: ClickUnit.mmAt50m,
          // Powder temperature matters for .22 LR: switch the correction
          // on with the temperatures last entered (neutral from first-run
          // defaults, 20 °C / 20 °C). The note above the table shows the
          // correction in force.
          ammoTempEnabled: true,
        );
    }
  }
}
