import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:chrono_lite/models/ballistics_settings.dart';
import 'package:chrono_lite/models/drag_model.dart';
import 'package:chrono_lite/pages/ballistics_table_page.dart';
import 'package:chrono_lite/services/ballistics_settings_store.dart';
import 'package:chrono_lite/theme/app_theme.dart';

Widget _app({
  bool useFps = true,
  double mvFps = 880,
  double? initialBc,
  DragModel? initialDragModel,
  int? prefillShotCount,
}) =>
    MaterialApp(
      theme: AppTheme.darkTheme,
      home: BallisticsTablePage(
        muzzleVelocityFps: mvFps,
        bulletWeightGrains: 18.13,
        title: 'Test session',
        useFps: useFps,
        useFtLbs: true,
        initialBc: initialBc,
        initialDragModel: initialDragModel,
        prefillShotCount: prefillShotCount,
      ),
    );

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
      expect(find.textContaining('GA drag tables'), findsOneWidget);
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
      expect(find.textContaining('GA drag tables'), findsNothing);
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

    testWidgets('an unsupported drag model shows a message, not a table',
        (tester) async {
      phoneSize(tester);
      await tester.pumpWidget(_app(initialDragModel: DragModel.ga));
      await tester.pumpAndSettle();
      expect(find.textContaining('GA drag tables are not included'),
          findsOneWidget);
      expect(find.text('RANGE'), findsNothing);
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
  });
}
