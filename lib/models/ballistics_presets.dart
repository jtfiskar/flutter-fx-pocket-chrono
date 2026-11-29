import 'ballistics_settings.dart';
import 'drag_model.dart';

/// One-tap starting points for metric match disciplines. A preset fills the
/// table inputs (drag, sight height, zero, range, step, units, click value)
/// and, like any edit on the page, saves them, replacing the user's saved
/// BC / Cd, sight height and zero. It never touches the muzzle velocity or
/// projectile weight, which come from the session, the crosswind, or the
/// atmosphere. Every value can be edited after.
///
/// Sources for each number are given next to it. Where only one maker's
/// figure was found it is used as "typical" and says so; sights vary, so
/// users should enter their own sight height and click value.
enum BallisticsPreset {
  airPistol10m('10 m air pistol'),
  airRifle10m('10 m air rifle'),
  biathlon50m('Biathlon .22 LR 50 m');

  const BallisticsPreset(this.label);

  final String label;

  /// One line describing what the preset assumes, for the picker.
  String get summary => switch (this) {
        airPistol10m => '4.5 mm wadcutter, Cd ${_cd(BallisticsSettings.wadcutterCd)}, '
            'sight 15.2 mm, zero 10 m, clicks 1.2 mm @ 10 m',
        airRifle10m => '4.5 mm wadcutter, Cd ${_cd(BallisticsSettings.wadcutterCd)}, '
            'sight 27 mm, zero 10 m, clicks 0.2 mm @ 10 m',
        biathlon50m => 'RA4 BC 0.112 (40 gr round nose), sight 40 mm, '
            'zero 50 m, clicks 3 mm @ 50 m',
      };

  static String _cd(double cd) => cd.toStringAsFixed(2);

  BallisticsSettings applyTo(BallisticsSettings s) {
    switch (this) {
      case airPistol10m:
        return s.copyWith(
          useConstantCd: true,
          constantCd: BallisticsSettings.wadcutterCd,
          // ISSF 10 m pellets are 4.5 mm (.177).
          caliberM: 0.0045,
          // Feinwerkbau P8X manual: "Sight height from barrel centre
          // approx. mm 15,2" (the only match-pistol figure found; the
          // Steyr, Morini, Walther and Pardini manuals give none).
          sightHeightM: 0.0152,
          zeroRangeM: 10,
          maxRangeM: 15,
          step: 1,
          rangeUnit: RangeUnit.metres,
          metricLength: MetricLength.mm,
          holdUnit: HoldUnit.clicks,
          // Steyr LP10 manual: "One notch of the elevation screw changes
          // the impact position by 1,2 mm at a target distance of 10 m."
          // Others: Morini CM162EI 1.5 mm (elev.) / 1 mm (wind), FWB P8X
          // and P11 about 2 mm, Pardini K12 1.8 mm, Walther LP400 1 mm.
          clickValue: 1.2,
          clickUnit: ClickUnit.mmAt10m,
          ammoTempEnabled: false,
        );
      case airRifle10m:
        return s.copyWith(
          useConstantCd: true,
          constantCd: BallisticsSettings.wadcutterCd,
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
      case biathlon50m:
        return s.copyWith(
          useConstantCd: false,
          // ELEY: "The ballistic coefficient of ELEY .22LR ammunition is
          // 0.112, using the RA4 drag model" (40 gr lead round nose).
          bc: 0.112,
          dragModel: DragModel.ra4,
          // Lapua and SK trajectory tables assume "Visierlinie 40 mm über
          // der Laufseelenachse"; no biathlon-rifle maker publishes one.
          sightHeightM: 0.040,
          zeroRangeM: 50,
          maxRangeM: 100,
          step: 1,
          rangeUnit: RangeUnit.metres,
          metricLength: MetricLength.mm,
          holdUnit: HoldUnit.clicks,
          // Biathlon diopters are commonly quoted as 3 mm @ 50 m per click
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
