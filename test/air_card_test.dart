import 'package:chrono_lite/services/pocket_pro_weather.dart';
import 'package:chrono_lite/theme/app_theme.dart';
import 'package:chrono_lite/widgets/air_card.dart';
import 'package:chrono_lite/widgets/send_weather_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

PocketProWeatherInUse record(int flags, {int tenthsC = 240}) =>
    PocketProWeatherInUse.decode(<int>[
      1,
      flags,
      tenthsC & 0xFF,
      (tenthsC >> 8) & 0xFF,
      0x30, 0x02, // 56.0 %
      0x30, 0x27, // 1003.2 hPa
    ])!;

Widget host(Widget child) => MaterialApp(
      theme: AppTheme.darkTheme,
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  group('AirCard', () {
    testWidgets('the estimate shows as the unit shows it', (tester) async {
      await tester.pumpWidget(host(AirCard(
        inUse: record(0x81), // estimate, on-board, on-board
        canSeeInUse: true,
        tableStale: false,
        metric: true,
      )));

      expect(find.text('~24.0'), findsOneWidget);
      expect(find.text('ESTIMATE'), findsOneWidget);
      expect(find.text('ON-BOARD'), findsNWidgets(2));
      expect(find.text('56.0'), findsOneWidget);
      expect(find.text('1003.2'), findsOneWidget);
    });

    testWidgets('imperial: °F and station inHg', (tester) async {
      await tester.pumpWidget(host(AirCard(
        inUse: record(0xA3), // phone, on-board, phone
        canSeeInUse: true,
        tableStale: false,
        metric: false,
      )));

      expect(find.text('75.2'), findsOneWidget); // 24.0 °C
      expect(find.text('29.62'), findsOneWidget); // 1003.2 hPa
      expect(find.text('°F'), findsOneWidget);
      expect(find.text('inHg'), findsOneWidget);
      expect(find.text('FROM PHONE'), findsNWidgets(2));
    });

    testWidgets('a value with no reading is a dash', (tester) async {
      await tester.pumpWidget(host(AirCard(
        inUse: record(0xFE),
        canSeeInUse: true,
        tableStale: false,
        metric: true,
      )));
      expect(find.text('—'), findsNWidgets(3));
      expect(find.text('NO READING'), findsNWidgets(3));
    });

    testWidgets('waiting, and a stale table, are said', (tester) async {
      await tester.pumpWidget(host(const AirCard(
        inUse: null,
        canSeeInUse: true,
        tableStale: false,
        metric: true,
      )));
      expect(find.text('Waiting for the unit…'), findsOneWidget);

      await tester.pumpWidget(host(const AirCard(
        inUse: null,
        canSeeInUse: false,
        tableStale: true,
        metric: true,
      )));
      expect(find.textContaining('forget the unit'), findsOneWidget);
      expect(find.text('SEND WEATHER'), findsOneWidget);
    });

    testWidgets('what was sent and is not used says where to change it',
        (tester) async {
      await tester.pumpWidget(host(AirCard(
        // Temperature from the phone; humidity and pressure on-board.
        inUse: record(0x83),
        canSeeInUse: true,
        tableStale: false,
        metric: true,
        lastSent: const PocketProStationWeather(
          temperatureC: 21.4,
          humidityPercent: 56,
          stationPressureHpa: 1003.2,
        ),
        lastSentAt: DateTime(2026, 12, 11, 9, 5),
      )));

      expect(find.text('Sent 09:05 · 21.4 °C · 56.0 % · 1003.2 hPa'),
          findsOneWidget);
      expect(
        find.textContaining("isn't using the humidity and pressure you sent"),
        findsOneWidget,
      );
      expect(find.textContaining('Settings › Sensors › Environment'),
          findsOneWidget);
    });

    testWidgets('nothing to say when the unit uses what was sent',
        (tester) async {
      await tester.pumpWidget(host(AirCard(
        inUse: record(0x83),
        canSeeInUse: true,
        tableStale: false,
        metric: true,
        lastSent: const PocketProStationWeather(temperatureC: 21.4),
        lastSentAt: DateTime(2026, 12, 11, 9, 5),
      )));
      expect(find.textContaining("isn't using"), findsNothing);
    });

    testWidgets('tapping the values switches units; SEND opens', (tester) async {
      var toggles = 0;
      var sends = 0;
      await tester.pumpWidget(host(AirCard(
        inUse: record(0x81),
        canSeeInUse: true,
        tableStale: false,
        metric: true,
        onToggleUnits: () => toggles++,
        onSend: () => sends++,
      )));
      await tester.tap(find.text('56.0'));
      await tester.tap(find.text('SEND WEATHER'));
      expect(toggles, 1);
      expect(sends, 1);
    });

    testWidgets('fits a 320-wide phone at a large text size', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(host(Padding(
        padding: const EdgeInsets.all(16),
        child: AirCard(
          inUse: record(0xC3),
          canSeeInUse: true,
          tableStale: false,
          metric: false,
          lastSent: const PocketProStationWeather(
            temperatureC: 21.4,
            humidityPercent: 56,
            stationPressureHpa: 1003.2,
          ),
          lastSentAt: DateTime(2026, 12, 11, 9, 5),
        ),
      )));
      expect(tester.takeException(), isNull);
    });
  });

  group('SendWeatherDialog', () {
    Future<PocketProStationWeather?> open(
      WidgetTester tester, {
      required bool metric,
      PocketProStationWeather? initial,
      Map<String, String> type = const <String, String>{},
    }) async {
      PocketProStationWeather? result;
      var popped = false;
      await tester.pumpWidget(host(Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showDialog<PocketProStationWeather>(
              context: context,
              builder: (_) =>
                  SendWeatherDialog(metric: metric, initial: initial),
            );
            popped = true;
          },
          child: const Text('open'),
        ),
      )));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      for (final e in type.entries) {
        await tester.enterText(find.byKey(Key('send-weather-${e.key}')), e.value);
      }
      await tester.pump();
      if (tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed ==
          null) {
        return null;
      }
      await tester.tap(find.text('SEND'));
      await tester.pumpAndSettle();
      expect(popped, isTrue);
      return result;
    }

    testWidgets('metric goes as typed', (tester) async {
      final w = await open(tester, metric: true, type: <String, String>{
        'temperature': '-3,5',
        'humidity': '56',
        'pressure': '1003.2',
      });
      expect(w!.temperatureC, -3.5);
      expect(w.humidityPercent, 56);
      expect(w.stationPressureHpa, 1003.2);
    });

    testWidgets('imperial is converted to the unit\'s own units',
        (tester) async {
      final w = await open(tester, metric: false, type: <String, String>{
        'temperature': '70.5',
        'pressure': '29.92',
      });
      expect(w!.temperatureC, closeTo(21.39, 0.01));
      expect(w.humidityPercent, isNull, reason: 'left empty: not sent');
      expect(w.stationPressureHpa, closeTo(1013.21, 0.01));
      expect(
        w.commands().map(String.fromCharCodes),
        <String>['WT:21.4', 'WP:1013.21'],
      );
    });

    testWidgets('nothing typed, or anything out of range, cannot be sent',
        (tester) async {
      expect(await open(tester, metric: true), isNull);
      expect(find.text('SEND'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      expect(
        await open(tester, metric: true, type: <String, String>{
          'temperature': '20',
          'pressure': '101.3', // kPa, not hPa
        }),
        isNull,
      );
      expect(find.text('500 to 1100 hPa'), findsOneWidget);
    });

    testWidgets('a field left as it was sends the value it was filled from',
        (tester) async {
      // 500 hPa shows as 14.76 inHg, which is 499.8 hPa read back.
      final w = await open(
        tester,
        metric: false,
        initial: const PocketProStationWeather(
          temperatureC: 21.4,
          stationPressureHpa: 500,
        ),
        type: <String, String>{'humidity': '40'},
      );
      expect(w!.stationPressureHpa, 500);
      expect(w.temperatureC, 21.4);
      expect(w.humidityPercent, 40);
    });

    testWidgets('a stray character stays in sight and stops the send',
        (tester) async {
      expect(
        await open(tester, metric: true, type: <String, String>{
          'temperature': '12-',
          'humidity': '5x6',
        }),
        isNull,
      );
      expect(find.text('12-'), findsOneWidget);
      expect(find.text('5x6'), findsOneWidget, reason: 'nothing dropped');
      expect(find.text('Not a number'), findsNWidgets(2));
    });

    testWidgets('a pasted value is taken as it is, never changed into '
        'another number', (tester) async {
      // A typographic minus, as copied from a weather page.
      final w = await open(tester, metric: true, type: <String, String>{
        'temperature': '\u22125',
      });
      expect(w!.temperatureC, -5);

      await tester.pumpWidget(const SizedBox());
      expect(
        await open(tester, metric: true, type: <String, String>{
          'humidity': '-10',
        }),
        isNull,
        reason: 'not sent as 10 %',
      );
      expect(find.text('0 to 100 %'), findsOneWidget);
    });

    testWidgets('survives its link going: what it started from is kept',
        (tester) async {
      PocketProStationWeather? lastSent =
          const PocketProStationWeather(stationPressureHpa: 500);
      PocketProStationWeather? result;
      // Rebuilding the app above the Navigator rebuilds every route's page,
      // which runs showDialog's builder again.
      final app = ValueNotifier<int>(0);
      addTearDown(app.dispose);
      await tester.pumpWidget(ValueListenableBuilder<int>(
        valueListenable: app,
        builder: (_, __, ___) => host(Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<PocketProStationWeather>(
                context: context,
                // Read again whenever the route rebuilds, as the home
                // page's builder reads the client's last send.
                builder: (_) =>
                    SendWeatherDialog(metric: false, initial: lastSent),
              );
            },
            child: const Text('open'),
          ),
        )),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // The link drops; then the app rebuilds.
      lastSent = null;
      app.value++;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('SEND'));
      await tester.pumpAndSettle();
      expect(result!.stationPressureHpa, 500);
    });

    testWidgets('starts from what was sent last', (tester) async {
      final w = await open(
        tester,
        metric: false,
        initial: const PocketProStationWeather(
          temperatureC: 21.4,
          stationPressureHpa: 1003.2,
        ),
      );
      expect(find.text('70.5'), findsNothing, reason: 'the dialog is closed');
      // Shown as 70.5 °F and 29.62 inHg, and sent as what was sent before.
      expect(w!.temperatureC, 21.4);
      expect(w.stationPressureHpa, 1003.2);
    });
  });
}
