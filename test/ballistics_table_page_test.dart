import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/ballistics/trajectory_solver.dart'
    show BallisticUnits;
import 'package:chrono_lite/models/ballistics_presets.dart';
import 'package:chrono_lite/models/ballistics_settings.dart';
import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/pages/ballistics_table_page.dart';
import 'package:chrono_lite/services/ballistics_settings_store.dart';
import 'package:chrono_lite/theme/app_theme.dart';

/// 1 g in grains.
const double _grPerG = 1 / 0.06479891;

Widget _app({
  bool useFps = true,
  double mvFps = 880,
  double weightGr = 18.13,
  double textScale = 1.0,
  double? initialBc,
  DragModel? initialDragModel,
  int? prefillShotCount,
}) =>
    MaterialApp(
      theme: AppTheme.darkTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: BallisticsTablePage(
        muzzleVelocityFps: mvFps,
        bulletWeightGrains: weightGr,
        title: 'Test session',
        useFps: useFps,
        useFtLbs: true,
        initialBc: initialBc,
        initialDragModel: initialDragModel,
        prefillShotCount: prefillShotCount,
      ),
    );

/// Constant-Cd settings with a match air pistol's geometry: Cd 0.56 on a
/// 4.5 mm wadcutter, sight 15.2 mm, zero 10 m, 1.2 mm @ 10 m clicks, a
/// 1 m table to 15 m. The pinned solver values in the tests below were
/// computed for these inputs.
BallisticsSettings _pistolCd() => BallisticsSettings.defaults().copyWith(
      useConstantCd: true,
      constantCd: BallisticsSettings.wadcutterCd,
      caliberM: 0.0045,
      sightHeightM: 0.0152,
      zeroRangeM: 10,
      maxRangeM: 15,
      step: 1,
      rangeUnit: RangeUnit.metres,
      metricLength: MetricLength.mm,
      holdUnit: HoldUnit.clicks,
      clickValue: 1.2,
      clickUnit: ClickUnit.mmAt10m,
      ammoTempEnabled: false,
    );

String? rowCell(WidgetTester tester, String column, String range) =>
    tester.widget<Text>(find.byKey(ValueKey('$column-$range'))).data;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// Lay out at a small phone's size (360 x 740 dp) so column overflow
  /// shows up the way it would on a device.
  void phoneSize(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2220);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  group('BallisticsSettings', () {
    test('defaults: G1, 2 yd step, yards', () {
      final d = BallisticsSettings.defaults();
      expect(d.dragModel, DragModel.g1);
      expect(d.step, 2);
      expect(d.rangeUnit, RangeUnit.yards);
      expect(d.standardAtmosphere, isTrue);
    });

    test('JSON round-trips', () {
      final s = BallisticsSettings.defaults().copyWith(
        bc: 0.245,
        dragModel: DragModel.g7,
        step: 1,
        rangeUnit: RangeUnit.metres,
        holdUnit: HoldUnit.mrad,
        windMs: 4.5,
        standardAtmosphere: false,
        temperatureC: 3,
        humidity: 0.7,
      );
      final back = BallisticsSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.toJson(), s.toJson());
    });

    test('new fields round-trip and default sensibly', () {
      final d = BallisticsSettings.defaults();
      expect(d.useConstantCd, isFalse);
      expect(d.constantCd, 0.56);
      expect(d.metricLength, MetricLength.cm);
      expect(d.ammoTempEnabled, isFalse);
      final s = d.copyWith(
        useConstantCd: true,
        constantCd: 0.61,
        caliberM: 0.00449,
        metricLength: MetricLength.mm,
        holdUnit: HoldUnit.clicks,
        clickValue: 1.2,
        clickUnit: ClickUnit.mmAt10m,
        ammoTempEnabled: true,
        mvTemperatureC: 20,
        ammoTemperatureC: -10,
        mvTempCoefficient: 0.4,
      );
      final back = BallisticsSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>);
      expect(back.toJson(), s.toJson());
      // Settings saved before these fields existed still load.
      final old = BallisticsSettings.fromJson({'bc': 0.05, 'step': 5});
      expect(old.bc, 0.05);
      expect(old.useConstantCd, isFalse);
      expect(old.clickUnit, ClickUnit.moa);
      // Non-positive Cd / caliber / click fall back.
      final bad = BallisticsSettings.fromJson(
          {'constantCd': 0, 'caliberM': -1, 'clickValue': 0});
      expect(bad.constantCd, d.constantCd);
      expect(bad.caliberM, d.caliberM);
      expect(bad.clickValue, d.clickValue);
    });

    test('click value converts to an angle', () {
      final d = BallisticsSettings.defaults();
      // 1.2 mm at 10 m = 0.12 mrad; 3 mm at 50 m = 0.06 mrad.
      expect(d.copyWith(clickValue: 1.2, clickUnit: ClickUnit.mmAt10m).clickRad,
          closeTo(1.2e-4, 1e-15));
      expect(d.copyWith(clickValue: 3, clickUnit: ClickUnit.mmAt50m).clickRad,
          closeTo(6e-5, 1e-15));
      expect(d.copyWith(clickValue: 0.1, clickUnit: ClickUnit.mrad).clickRad,
          closeTo(1e-4, 1e-15));
      expect(d.copyWith(clickValue: 0.25, clickUnit: ClickUnit.moa).clickRad,
          closeTo(0.25 * 2.908882e-4, 1e-9));
    });

    test('ammo temperature moves the muzzle velocity linearly', () {
      final d = BallisticsSettings.defaults();
      expect(d.adjustedMuzzleVelocity(327), 327); // off by default
      final on = d.copyWith(
          ammoTempEnabled: true,
          mvTemperatureC: 20,
          ammoTemperatureC: -10,
          mvTempCoefficient: 0.33);
      expect(on.adjustedMuzzleVelocity(335), closeTo(325.1, 1e-9));
    });

    test('presets fill inputs but never velocity or atmosphere', () {
      final d = BallisticsSettings.defaults()
          .copyWith(standardAtmosphere: false, temperatureC: -8);
      final rifle = BallisticsPreset.airRifle10m.applyTo(d);
      expect(rifle.useConstantCd, isTrue);
      expect(rifle.caliberM, 0.0045);
      expect(rifle.sightHeightM, 0.027);
      expect(rifle.zeroRangeM, 10);
      expect(rifle.maxRangeM, 15);
      expect(rifle.rangeUnit, RangeUnit.metres);
      expect(rifle.clickRad, closeTo(2e-5, 1e-15));
      expect(rifle.standardAtmosphere, isFalse);
      expect(rifle.temperatureC, -8);
      final rimfire = BallisticsPreset.rimfire50m.applyTo(rifle);
      expect(rimfire.useConstantCd, isFalse);
      expect(rimfire.dragModel, DragModel.ra4);
      expect(rimfire.bc, 0.112);
      expect(rimfire.zeroRangeM, 50);
      expect(rimfire.ammoTempEnabled, isTrue);

      // Scope presets keep the BC and drag model, and leave Cd mode.
      final scope = BallisticsPreset.scope100yd.applyTo(rimfire);
      expect(scope.useConstantCd, isFalse);
      expect(scope.bc, 0.112);
      expect(scope.dragModel, DragModel.ra4);
      expect(scope.sightHeightM, closeTo(0.0381, 1e-12));
      expect(scope.zeroRangeM, closeTo(91.44, 1e-9));
      expect(scope.maxRangeM, closeTo(457.2, 1e-9));
      expect(scope.step, 5);
      expect(scope.rangeUnit, RangeUnit.yards);
      expect(scope.holdUnit, HoldUnit.moa);
      expect(scope.clickRad, closeTo(0.25 * BallisticUnits.radiansPerMoa, 1e-15));
      expect(scope.ammoTempEnabled, isFalse);
      expect(scope.standardAtmosphere, isFalse);
      expect(scope.temperatureC, -8);
      final scope50 = BallisticsPreset.scope50yd.applyTo(rifle);
      expect(scope50.useConstantCd, isFalse);
      expect(scope50.zeroRangeM, closeTo(45.72, 1e-9));
      expect(scope50.maxRangeM, closeTo(91.44, 1e-9));
      expect(scope50.step, 1);

      // Chip order: generic scopes, then .22 LR, then 10 m air rifle.
      expect(BallisticsPreset.values, [
        BallisticsPreset.scope50yd,
        BallisticsPreset.scope100yd,
        BallisticsPreset.rimfire50m,
        BallisticsPreset.airRifle10m,
      ]);
      expect(BallisticsPreset.values.where((p) => p.setsBc),
          [BallisticsPreset.rimfire50m]);
    });

    test('malformed fields fall back to defaults', () {
      final s = BallisticsSettings.fromJson({
        'bc': 'oops',
        'dragModel': 'g99',
        'step': 3,
        'rangeUnit': 'furlongs',
      });
      final d = BallisticsSettings.defaults();
      expect(s.bc, d.bc);
      expect(s.dragModel, d.dragModel);
      expect(s.step, d.step);
      expect(s.rangeUnit, d.rangeUnit);
    });

    test('store survives corrupt JSON and persists saves', () async {
      SharedPreferences.setMockInitialValues(
          {'ballistics_table_settings': '{not json'});
      expect((await BallisticsSettingsStore.load()).step, 2);
      await BallisticsSettingsStore.save(
          BallisticsSettings.defaults().copyWith(step: 5));
      expect((await BallisticsSettingsStore.load()).step, 5);
    });

    test('switching units rounds zero and max range to whole units', () {
      final yd = BallisticsSettings.defaults(); // 30 yd zero, 100 yd max
      final m = yd.withRangeUnit(RangeUnit.metres);
      expect(m.zeroRangeM, 27); // 27.43 m
      expect(m.maxRangeM, 91); // 91.44 m
      expect(m.sightHeightM, yd.sightHeightM);
      final back = m.withRangeUnit(RangeUnit.yards);
      expect(back.zeroRangeM / 0.9144, closeTo(30, 1e-9)); // 29.53 yd
      expect(back.maxRangeM / 0.9144, closeTo(100, 1e-9)); // 99.52 yd
      expect(yd.withRangeUnit(RangeUnit.yards), same(yd));
      // Never rounds down to nothing.
      final tiny = yd.copyWith(zeroRangeM: 0.3, maxRangeM: 0.3);
      expect(tiny.withRangeUnit(RangeUnit.metres).zeroRangeM, 1);
    });

    test('first run follows the app velocity unit', () async {
      final s =
          await BallisticsSettingsStore.load(defaultUnit: RangeUnit.metres);
      expect(s.rangeUnit, RangeUnit.metres);
    });
  });

  group('BallisticsTablePage', () {
    testWidgets('builds a 2 yd table by default and pins the header',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      expect(find.text('BALLISTICS TABLE'), findsOneWidget);
      expect(find.text('RANGE'), findsOneWidget);
      // Rows 0, 2, 4 ... are present; odd ranges are not.
      expect(find.text('30'), findsWidgets);
      expect(find.text('4'), findsOneWidget);
      expect(find.text('3'), findsNothing);
    });

    testWidgets('step selection persists and 1 yd rows appear',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('step-1')));
      await tester.pumpAndSettle();
      expect(find.text('3'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('ballistics_table_settings')!)
          as Map<String, dynamic>;
      expect(saved['step'], 1);
    });

    testWidgets('a 1 yd table to 2000 yd is built lazily', (tester) async {
      phoneSize(tester);
      // 3000 fps, G1 0.5: reaches 2000 yd, so all 2001 rows exist in data.
      SharedPreferences.setMockInitialValues({
        'ballistics_table_settings': jsonEncode(BallisticsSettings.defaults()
            .copyWith(bc: 0.5, step: 1, maxRangeM: 2000 * 0.9144)
            .toJson()),
      });
      await tester.pumpWidget(_app(mvFps: 3000));
      await tester.pumpAndSettle();
      // Only rows near the viewport are built: a mid-table row is not.
      expect(find.byKey(const ValueKey('range-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('range-1000')), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('range-1000')),
        3000,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('range-1000')), findsOneWidget);
      // ...and by now the top rows have been dropped again.
      expect(find.byKey(const ValueKey('range-0')), findsNothing);
      expect(find.text('RANGE'), findsOneWidget, reason: 'header is pinned');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('range-2000')),
        3000,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('range-2000')), findsOneWidget);
    });

    testWidgets('off-grid max range shows as its own last row',
        (tester) async {
      phoneSize(tester);
      SharedPreferences.setMockInitialValues({
        'ballistics_table_settings': jsonEncode(BallisticsSettings.defaults()
            .copyWith(step: 5, maxRangeM: 103 * 0.9144)
            .toJson()),
      });
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('range-103')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const ValueKey('range-100')), findsOneWidget);
      expect(find.byKey(const ValueKey('range-103')), findsOneWidget);
    });

    testWidgets('zero beyond max range shows a hint', (tester) async {
      phoneSize(tester);
      SharedPreferences.setMockInitialValues({
        'ballistics_table_settings': jsonEncode(BallisticsSettings.defaults()
            .copyWith(maxRangeM: 20 * 0.9144)
            .toJson()),
      });
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      expect(find.textContaining('beyond this table'), findsOneWidget);
      expect(find.text('RANGE'), findsOneWidget);
    });

    testWidgets('a table that ends early says why', (tester) async {
      phoneSize(tester);
      // An 880 fps pellet stops moving downrange long before 2000 yd.
      SharedPreferences.setMockInitialValues({
        'ballistics_table_settings': jsonEncode(BallisticsSettings.defaults()
            .copyWith(step: 25, maxRangeM: 2000 * 0.9144)
            .toJson()),
      });
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      final note = find.textContaining('stops moving downrange');
      await tester.scrollUntilVisible(note, 500,
          scrollable: find.byType(Scrollable).first);
      expect(note, findsOneWidget);
    });

    testWidgets('unit switch rounds the zero and max inputs', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('m'));
      await tester.pumpAndSettle();
      expect(find.text('27'), findsWidgets); // zero cell (and zero row)
      expect(find.text('91'), findsOneWidget); // max range cell
    });

    testWidgets('a prefill is session-scoped and never saved',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(
          _app(initialBc: 0.245, initialDragModel: DragModel.ga));
      await tester.pumpAndSettle();
      expect(find.textContaining('From the chronograph: BC 0.245 GA'),
          findsOneWidget);
      expect(find.text('RANGE'), findsOneWidget); // GA solves now
      // Change something unrelated: this saves settings.
      await tester.tap(find.byKey(const ValueKey('step-1')));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('ballistics_table_settings')!)
          as Map<String, dynamic>;
      expect(saved['step'], 1);
      expect(saved['dragModel'], 'g1');
      expect(saved['bc'], 0.030);

      // Reopen without a prefill: the user's own model and BC are back.
      await tester.pumpWidget(Container());
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      expect(find.text('RANGE'), findsOneWidget);
      expect(find.text('0.030'), findsOneWidget);
      expect(find.textContaining('From the chronograph'), findsNothing);
    });

    String? bcCell(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('value-BC'))).data;

    Future<void> pickModel(WidgetTester tester, String label) async {
      await tester.tap(find.text('DRAG MODEL'));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(SimpleDialog), matching: find.text(label)));
      await tester.pumpAndSettle();
    }

    testWidgets('picking another model drops the prefilled BC',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(
          initialBc: 0.021,
          initialDragModel: DragModel.ga,
          prefillShotCount: 12));
      await tester.pumpAndSettle();
      expect(find.textContaining('BC 0.021 GA from 12 shots'), findsOneWidget);
      expect(bcCell(tester), '0.021');

      await pickModel(tester, 'G1');
      // The GA fit is not solved as G1: the saved BC comes back.
      expect(bcCell(tester), '0.030');
      expect(find.textContaining('From the chronograph'), findsNothing);
      expect(find.text('RANGE'), findsOneWidget);
      final saved = await BallisticsSettingsStore.load();
      expect(saved.dragModel, DragModel.g1);
      expect(saved.bc, 0.030);
    });

    testWidgets('re-picking the prefill model keeps its BC', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(
          initialBc: 0.032,
          initialDragModel: DragModel.g1,
          prefillShotCount: 3));
      await tester.pumpAndSettle();
      await pickModel(tester, 'G1');
      expect(bcCell(tester), '0.032');
      expect(find.textContaining('BC 0.032 G1 from 3 shots'), findsOneWidget);
    });

    testWidgets('re-picking a GA prefill model saves nothing', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(
          initialBc: 0.127,
          initialDragModel: DragModel.ga,
          prefillShotCount: 12));
      await tester.pumpAndSettle();
      await pickModel(tester, 'GA');
      expect(bcCell(tester), '0.127');
      expect(find.textContaining('BC 0.127 GA from 12 shots'), findsOneWidget);
      // The user's own G1 default is untouched, not relabelled as GA.
      final saved = await BallisticsSettingsStore.load();
      expect(saved.dragModel, DragModel.g1);
      expect(saved.bc, 0.030);
    });

    testWidgets('a BC typed over a prefill is saved with its model',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(
          _app(initialBc: 0.245, initialDragModel: DragModel.g7));
      await tester.pumpAndSettle();
      await tester.tap(find.text('0.245'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0.250');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      // The note no longer claims a chronograph value.
      expect(find.textContaining('From the chronograph'), findsNothing);
      final saved = await BallisticsSettingsStore.load();
      expect(saved.bc, 0.25);
      expect(saved.dragModel, DragModel.g7);
    });

    testWidgets('editing a prefilled BC saves the edit', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(initialBc: 0.245));
      await tester.pumpAndSettle();
      await tester.tap(find.text('0.245'));
      await tester.pumpAndSettle();
      // Fractional bounds keep their digits (were truncated to "0 - 2").
      expect(find.text('Range: 0.001 - 2 G1'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '0.031');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('0.031'), findsOneWidget);
      final saved = (await BallisticsSettingsStore.load()).bc;
      expect(saved, 0.031);
    });

    testWidgets('GA and RA4 prefills solve directly, no refusal',
        (tester) async {
      phoneSize(tester);
      for (final m in [DragModel.ga, DragModel.ra4]) {
        await tester.pumpWidget(Container());
        await tester.pumpWidget(_app(initialBc: 0.13, initialDragModel: m));
        await tester.pumpAndSettle();
        expect(find.text('RANGE'), findsOneWidget, reason: m.label);
        expect(find.textContaining('tables are not included'), findsNothing);
        expect(find.textContaining('set it to G1'), findsNothing);
      }
    });

    testWidgets('a prefilled BC overrides the saved one', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(
          _app(initialBc: 0.245, initialDragModel: DragModel.g7));
      await tester.pumpAndSettle();
      expect(find.text('0.245'), findsOneWidget);
      expect(find.text('G7'), findsWidgets);
    });

    testWidgets('metric users get metres by default', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(useFps: false));
      await tester.pumpAndSettle();
      expect(find.text('m'), findsWidgets);
      expect(find.text('cm'), findsWidgets);
    });
  
    Future<void> tapPreset(WidgetTester tester, String name) async {
      final chip = find.byKey(ValueKey('preset-$name'));
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    String? cellValue(WidgetTester tester, String label) =>
        tester.widget<Text>(find.byKey(ValueKey('value-$label'))).data;

    String? noteText(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(ValueKey(key))).data;

    /// A table cell (path / hold / drift / vel / time) at a range label,
    /// scrolled into view first.
    Future<String?> rowCellAt(
        WidgetTester tester, String column, String range) async {
      await tester.scrollUntilVisible(
          find.byKey(ValueKey('$column-$range')), 100,
          scrollable: find.byType(Scrollable).first);
      return rowCell(tester, column, range);
    }

    testWidgets('10 m air rifle preset: Cd, mm, clicks, 1 m to 15 m',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(
          _app(useFps: false, mvFps: 175 / 0.3048, weightGr: 0.53 * _grPerG));
      await tester.pumpAndSettle();
      await tapPreset(tester, 'airRifle10m');
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      expect(cellValue(tester, 'CD'), '0.560');
      expect(cellValue(tester, 'SIGHT HT'), '27.0');
      expect(cellValue(tester, 'CALIBER'), '4.50');
      expect(cellValue(tester, 'CLICK'), '0.2');
      expect(find.text('CLK ↑'), findsOneWidget);
      expect(find.text('mm'), findsWidgets);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('range-15')), 100,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const ValueKey('range-15')), findsOneWidget);
      expect(rowCell(tester, 'path', '10'), '0.0');

      final saved = await BallisticsSettingsStore.load();
      expect(saved.useConstantCd, isTrue);
      expect(saved.metricLength, MetricLength.mm);
      expect(saved.holdUnit, HoldUnit.clicks);
      expect(saved.clickUnit, ClickUnit.mmAt10m);
      expect(saved.zeroRangeM, 10);
      expect(saved.step, 1);
    });

    testWidgets('constant-Cd solve at 10 m, pinned (0.5 g, 150 m/s)',
        (tester) async {
      phoneSize(tester);
      await BallisticsSettingsStore.save(_pistolCd());
      await tester.pumpWidget(
          _app(useFps: false, mvFps: 150 / 0.3048, weightGr: 0.5 * _grPerG));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      expect(cellValue(tester, 'SIGHT HT'), '15.2');
      expect(cellValue(tester, 'CLICK'), '1.2');
      // Wind and velocity readout at the 10 m zero, pinned to the solver
      // (0.5 g, 150 m/s, Cd 0.56, 1.2 mm clicks).
      expect(
          noteText(tester, 'readout'),
          'At 10 m: 1 m/s crosswind drifts 3.8 mm (3.1 clicks); 1 m/s less '
          'muzzle velocity moves the impact 0.3 mm lower (0.3 clicks).');
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('range-10')), 100,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const ValueKey('range-10')), findsOneWidget);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('range-15')), 100,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const ValueKey('range-15')), findsOneWidget);
      expect(rowCell(tester, 'path', '15'), '-12.0'); // mm
      expect(rowCell(tester, 'hold', '15'), '+6.7'); // clicks up
      expect(rowCell(tester, 'path', '10'), '0.0');

      final saved = await BallisticsSettingsStore.load();
      expect(saved.useConstantCd, isTrue);
      expect(saved.metricLength, MetricLength.mm);
      expect(saved.holdUnit, HoldUnit.clicks);
      expect(saved.clickUnit, ClickUnit.mmAt10m);
      expect(saved.zeroRangeM, 10);
      expect(saved.step, 1);
    });

    testWidgets(
        'a Cd preset sets the prefill aside; a BC preset replaces it',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(
          useFps: false, initialBc: 0.012, initialDragModel: DragModel.ga));
      await tester.pumpAndSettle();
      expect(find.textContaining('From the chronograph'), findsOneWidget);
      expect(find.byKey(const ValueKey('use-session-bc')), findsNothing);
      // A constant-Cd preset wins, but the session BC stays offered.
      await tapPreset(tester, 'airRifle10m');
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      expect(cellValue(tester, 'SIGHT HT'), '27.0');
      expect(cellValue(tester, 'CLICK'), '0.2');
      expect(
          find.textContaining('From the chronograph: BC 0.012 GA. Not used'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('use-session-bc')), findsOneWidget);
      // A preset with its own BC replaces the prefill outright.
      await tapPreset(tester, 'rimfire50m');
      expect(find.textContaining('From the chronograph'), findsNothing);
      expect(cellValue(tester, 'DRAG MODEL'), 'RA4');
      expect(cellValue(tester, 'BC'), '0.112');
    });

    testWidgets('scope presets keep the chronograph BC', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(
          initialBc: 0.127,
          initialDragModel: DragModel.ga,
          prefillShotCount: 12));
      await tester.pumpAndSettle();
      await tapPreset(tester, 'scope100yd');
      expect(cellValue(tester, 'DRAG MODEL'), 'GA');
      expect(cellValue(tester, 'BC'), '0.127');
      expect(cellValue(tester, 'SIGHT HT'), '1.50');
      expect(cellValue(tester, 'ZERO'), '100');
      expect(cellValue(tester, 'MAX RANGE'), '500');
      expect(find.textContaining('BC 0.127 GA from 12 shots. Used'),
          findsOneWidget);
      // The prefill is still session-only; the geometry is saved.
      var saved = await BallisticsSettingsStore.load();
      expect(saved.dragModel, DragModel.g1);
      expect(saved.bc, 0.030);
      expect(saved.zeroRangeM, closeTo(91.44, 1e-9));
      expect(saved.step, 5);

      // From a constant-Cd preset, a scope preset goes back to the BC.
      await tapPreset(tester, 'airRifle10m');
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      await tapPreset(tester, 'scope50yd');
      expect(cellValue(tester, 'DRAG MODEL'), 'GA');
      expect(cellValue(tester, 'BC'), '0.127');
      expect(cellValue(tester, 'ZERO'), '50');
      saved = await BallisticsSettingsStore.load();
      expect(saved.useConstantCd, isFalse);
      expect(saved.step, 1);
    });

    testWidgets('a saved Cd mode survives a GA prefill; USE SESSION BC',
        (tester) async {
      phoneSize(tester);
      await BallisticsSettingsStore.save(_pistolCd());
      await tester.pumpWidget(_app(
          useFps: false,
          mvFps: 150 / 0.3048,
          weightGr: 0.5 * _grPerG,
          initialBc: 0.021,
          initialDragModel: DragModel.ga,
          prefillShotCount: 12));
      await tester.pumpAndSettle();
      // Reopening a GA session keeps the user's Cd preset.
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      expect(cellValue(tester, 'CD'), '0.560');
      expect(
          find.textContaining(
              'From the chronograph: BC 0.021 GA from 12 shots. Not used'),
          findsOneWidget);
      final cdPath = await rowCellAt(tester, 'path', '15');
      expect(cdPath, '-12.0');

      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('use-session-bc')), -100,
          scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const ValueKey('use-session-bc')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('value-DRAG MODEL')), -100,
          scrollable: find.byType(Scrollable).first);
      expect(cellValue(tester, 'DRAG MODEL'), 'GA');
      expect(cellValue(tester, 'BC'), '0.021');
      expect(find.byKey(const ValueKey('use-session-bc')), findsNothing);
      expect(find.textContaining('Used for this session only'),
          findsOneWidget);
      expect(await rowCellAt(tester, 'path', '15'), isNot(cdPath));
      // Session-only: the saved Cd mode is untouched.
      final saved = await BallisticsSettingsStore.load();
      expect(saved.useConstantCd, isTrue);
      expect(saved.dragModel, DragModel.g1);
    });

    testWidgets('.22 LR 50 m preset: RA4 0.112, ammo temperature note',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(useFps: false, mvFps: 327 / 0.3048));
      await tester.pumpAndSettle();
      await tapPreset(tester, 'rimfire50m');
      expect(cellValue(tester, 'DRAG MODEL'), 'RA4');
      expect(cellValue(tester, 'BC'), '0.112');
      expect(cellValue(tester, 'SIGHT HT'), '40.0');
      expect(find.textContaining('Ammo temperature: muzzle velocity 327.0'),
          findsOneWidget);
      await tester.scrollUntilVisible(
          find.byKey(const ValueKey('range-50')), 100,
          scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const ValueKey('range-50')), findsOneWidget);
    });

    testWidgets('.22 LR at -10 °C: cold ammo and cold air, pinned rows',
        (tester) async {
      phoneSize(tester);
      await BallisticsSettingsStore.save(
          BallisticsSettings.defaults(unit: RangeUnit.metres).copyWith(
              ammoTempEnabled: true,
              mvTemperatureC: 20,
              ammoTemperatureC: -10,
              standardAtmosphere: false,
              temperatureC: -10,
              pressureHpa: 1013.25));
      await tester.pumpWidget(_app(
          useFps: false, mvFps: 327 / 0.3048, weightGr: 2.59 * _grPerG));
      await tester.pumpAndSettle();
      await tapPreset(tester, 'rimfire50m');
      // The preset keeps the temperatures last entered.
      expect(
          noteText(tester, 'ammo-note'),
          'Ammo temperature: muzzle velocity 327.0 m/s at 20 °C → 317.1 m/s '
          'at -10 °C (0.33 m/s per °C).');
      expect(
          noteText(tester, 'readout'),
          'At 50 m: 1 m/s crosswind drifts 8.3 mm (2.8 clicks); 1 m/s less '
          'muzzle velocity moves the impact 0.7 mm lower (0.2 clicks).');
      expect(await rowCellAt(tester, 'vel', '10'), '310');
      expect(rowCell(tester, 'path', '10'), '-10.8');
      expect(rowCell(tester, 'hold', '10'), '+18.0');
      expect(await rowCellAt(tester, 'path', '50'), '0.0');
      expect(rowCell(tester, 'vel', '50'), '288');
      expect(await rowCellAt(tester, 'path', '100'), '-255.9');
      expect(rowCell(tester, 'hold', '100'), '+42.6');
      expect(rowCell(tester, 'vel', '100'), '266');
      expect(rowCell(tester, 'time', '100'), '0.347');
    });

    testWidgets('constant Cd from the drag-model picker, and back',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('value-CALIBER')), findsNothing);
      await tester.tap(find.text('DRAG MODEL'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-Cd')));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'DRAG MODEL'), 'Cd');
      expect(find.byKey(const ValueKey('value-CALIBER')), findsOneWidget);
      expect(find.text('RANGE'), findsOneWidget);
      expect((await BallisticsSettingsStore.load()).useConstantCd, isTrue);

      await tester.tap(find.text('DRAG MODEL'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('model-RA4')));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'DRAG MODEL'), 'RA4');
      expect(find.byKey(const ValueKey('value-CALIBER')), findsNothing);
      final saved = await BallisticsSettingsStore.load();
      expect(saved.useConstantCd, isFalse);
      expect(saved.dragModel, DragModel.ra4);
    });

    testWidgets('mm toggle and click holds', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(useFps: false));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('length-mm')));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'SIGHT HT'), '50.0'); // 5 cm default
      await tester.tap(find.byKey(const ValueKey('hold-clicks')));
      await tester.pumpAndSettle();
      expect(find.text('CLK ↑'), findsOneWidget);
      final saved = await BallisticsSettingsStore.load();
      expect(saved.metricLength, MetricLength.mm);
      expect(saved.holdUnit, HoldUnit.clicks);
    });

    testWidgets('weight edits are for this visit only', (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(useFps: false));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'WEIGHT'), '1.175'); // 18.13 gr in g
      await tester.tap(find.text('WEIGHT'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0.5');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'WEIGHT'), '0.500');
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('ballistics_table_settings');
      expect(raw == null || !raw.contains('eight'), isTrue);
    });

    testWidgets('in Cd mode the weight changes the table', (tester) async {
      phoneSize(tester);
      await BallisticsSettingsStore.save(_pistolCd());
      await tester.pumpWidget(
          _app(useFps: false, mvFps: 150 / 0.3048, weightGr: 0.5 * _grPerG));
      await tester.pumpAndSettle();
      expect(await rowCellAt(tester, 'path', '15'), '-12.0');
      expect(rowCell(tester, 'vel', '15'), '127');
      // Back to the top: the inputs sit above the pinned table header.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
      await tester.pumpAndSettle();
      await tester.tap(find.text('WEIGHT'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '0.3');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(cellValue(tester, 'WEIGHT'), '0.300');
      // A lighter pellet with the same Cd and caliber slows faster.
      final vel = int.parse((await rowCellAt(tester, 'vel', '15'))!);
      expect(vel, lessThan(127));
      final path = double.parse(rowCell(tester, 'path', '15')!);
      expect(path, lessThan(-12.0));
    });

    testWidgets('yards mode shows sensitivity in fps/°F and edits in it',
        (tester) async {
      phoneSize(tester);
      await BallisticsSettingsStore.save(BallisticsSettings.defaults()
          .copyWith(standardAtmosphere: false, ammoTempEnabled: true));
      await tester.pumpWidget(_app());
      await tester.pumpAndSettle();
      await tester.tap(find.text('ATMOSPHERE'));
      await tester.pumpAndSettle();
      final sens = find.text('SENSITIVITY');
      await tester.ensureVisible(sens);
      await tester.pumpAndSettle();
      // 0.33 m/s per °C = 0.60 fps per °F.
      expect(cellValue(tester, 'SENSITIVITY'), '0.60');
      expect(find.text('fps/°F'), findsOneWidget);
      expect(find.text('m/s/°C'), findsNothing);
      await tester.tap(sens);
      await tester.pumpAndSettle();
      expect(find.text('Velocity change per °F'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '1.00');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      // 1 fps/°F = 0.3048 m/s per 5/9 °C = 0.54864 m/s/°C.
      expect((await BallisticsSettingsStore.load()).mvTempCoefficient,
          closeTo(0.54864, 1e-9));
      expect(cellValue(tester, 'SENSITIVITY'), '1.00');
    });

    for (final scale in [1.0, 1.3]) {
      testWidgets(
          'atmosphere and click sheets fit 360 dp at text scale $scale',
          (tester) async {
        phoneSize(tester);
        // The tallest atmosphere sheet: custom air and ammo temperature.
        await BallisticsSettingsStore.save(
            BallisticsSettings.defaults(unit: RangeUnit.metres).copyWith(
                standardAtmosphere: false,
                temperatureC: -10,
                ammoTempEnabled: true,
                mvTemperatureC: 20,
                ammoTemperatureC: -10));
        await tester.pumpWidget(_app(useFps: false, textScale: scale));
        await tester.pumpAndSettle();
        // A RenderFlex overflow fails the test on its own.
        await tester.tap(find.text('ATMOSPHERE'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // The last cells scroll into view and can be edited.
        for (final label in ['AMMO TEMP', 'SENSITIVITY']) {
          final f = find.text(label);
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          final r = tester.getRect(f);
          expect(r.bottom, lessThanOrEqualTo(740));
          expect(r.top, greaterThanOrEqualTo(0));
        }
        await tester.tap(find.text('SENSITIVITY'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '0.40');
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect((await BallisticsSettingsStore.load()).mvTempCoefficient, 0.4);
        Navigator.of(tester.element(find.text('Standard atmosphere'))).pop();
        await tester.pumpAndSettle();

        // Click sheet: all five units on screen and selectable.
        await tester.tap(find.text('CLICK'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final u in ClickUnit.values) {
          final f = find.byKey(ValueKey('click-${u.name}'));
          expect(f, findsOneWidget);
          final r = tester.getRect(f);
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(360));
        }
        await tester.tap(find.byKey(const ValueKey('click-mrad')));
        await tester.pumpAndSettle();
        expect((await BallisticsSettingsStore.load()).clickUnit,
            ClickUnit.mrad);
      });
    }
  });
}
