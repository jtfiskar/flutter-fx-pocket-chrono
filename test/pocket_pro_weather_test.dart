import 'dart:convert';

import 'package:chrono_lite/services/pocket_pro_weather.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Pocket Pro environmentals protocol: the flags byte, the
/// weather-in-use record, the WT/WH/WP commands, REDISCOVER and the
/// settings check. Bytes written out by hand from the firmware's contract,
/// never built from this code's own tables.
void main() {
  group('weather flags', () {
    test('0xD5 is everything typed in', () {
      const f = PocketProWeatherFlags(0xD5);
      expect(f.sources, isTrue);
      expect(f.airTemperature, isTrue);
      expect(f.temperature, PocketProWeatherSource.manual);
      expect(f.humidity, PocketProWeatherSource.manual);
      expect(f.pressure, PocketProWeatherSource.manual);
    });

    test('0xFE is nothing read yet', () {
      const f = PocketProWeatherFlags(0xFE);
      expect(f.airTemperature, isFalse);
      expect(f.temperature, PocketProWeatherSource.unavailable);
      expect(f.humidity, PocketProWeatherSource.unavailable);
      expect(f.pressure, PocketProWeatherSource.unavailable);
    });

    test('each value has its own two bits', () {
      // Temperature from the phone (1, air), humidity on-board (0),
      // pressure manual (2): 0x80 | 2<<5 | 0<<3 | 1<<1 | 1.
      const f = PocketProWeatherFlags(0xC3);
      expect(f.temperature, PocketProWeatherSource.weatherStation);
      expect(f.humidity, PocketProWeatherSource.sensor);
      expect(f.pressure, PocketProWeatherSource.manual);
    });

    test('without bit 7 only bit 0 means anything', () {
      for (final raw in <int>[0x00, 0x01]) {
        final f = PocketProWeatherFlags(raw);
        expect(f.sources, isFalse, reason: '$raw');
        expect(f.temperature, isNull, reason: '$raw');
        expect(f.humidity, isNull, reason: '$raw');
        expect(f.pressure, isNull, reason: '$raw');
        expect(f.airTemperature, raw == 1);
      }
    });
  });

  group('weather in use', () {
    test('decodes the documented layout', () {
      final w = PocketProWeatherInUse.decode(<int>[
        1,
        0x81, // sources valid; estimate, on-board, on-board
        0xF0, 0x00, // 240 -> 24.0 C
        0x30, 0x02, // 560 -> 56.0 %
        0x30, 0x27, // 10032 -> 1003.2 hPa
      ])!;
      expect(w.temperatureC, closeTo(24.0, 1e-9));
      expect(w.humidityPercent, closeTo(56.0, 1e-9));
      expect(w.pressureHpa, closeTo(1003.2, 1e-9));
      expect(w.temperatureIsEstimate, isTrue);
      expect(w.flags.humidity, PocketProWeatherSource.sensor);
    });

    test('a negative temperature', () {
      // 0xFFDF = -33 -> -3.3 C, from the phone (0x83).
      final w = PocketProWeatherInUse.decode(
          <int>[1, 0x83, 0xDF, 0xFF, 0, 0, 0, 0])!;
      expect(w.temperatureC, closeTo(-3.3, 1e-9));
      expect(w.temperatureIsEstimate, isFalse);
    });

    test('an unavailable value is not a reading', () {
      final w =
          PocketProWeatherInUse.decode(<int>[1, 0xFE, 0, 0, 0, 0, 0, 0])!;
      expect(w.temperature, isNull);
      expect(w.humidity, isNull);
      expect(w.pressure, isNull);
    });

    test('0 % humidity from a real source is kept', () {
      // 0x80 | humidity manual (2<<3) | temperature manual (2<<1) | air.
      final w = PocketProWeatherInUse.decode(
          <int>[1, 0x95, 0xC8, 0, 0, 0, 0x30, 0x27])!;
      expect(w.humidity, 0);
    });

    test('rejects a short record or another version', () {
      expect(PocketProWeatherInUse.decode(<int>[1, 0, 0, 0, 0, 0, 0]), isNull);
      expect(
        PocketProWeatherInUse.decode(<int>[2, 0, 0, 0, 0, 0, 0, 0]),
        isNull,
      );
      expect(
        PocketProWeatherInUse.decode(<int>[1, 0x80, 0, 0, 0, 0, 0, 0, 9]),
        isNotNull,
        reason: 'a later firmware may append fields',
      );
    });

    test('an empty read is no record yet, not zeros', () {
      expect(PocketProWeatherInUse.decode(const <int>[]), isNull);
    });
  });

  test('REDISCOVER is plain ASCII with nothing after it', () {
    // The unit compares the text's length with the write's.
    expect(
      PocketProEnvironment.rediscoverCommand(),
      ascii.encode('REDISCOVER'),
    );
  });

  group('station weather commands', () {
    List<String> text(PocketProStationWeather w) =>
        w.commands().map((b) => ascii.decode(b)).toList();

    test('one value per write, temperature first', () {
      expect(
        text(const PocketProStationWeather(
          temperatureC: 21.44,
          humidityPercent: 56,
          stationPressureHpa: 1003.254,
        )),
        <String>['WT:21.4', 'WH:56.0', 'WP:1003.25'],
      );
    });

    test('every write fits a default-MTU payload, with no terminator', () {
      const w = PocketProStationWeather(
        temperatureC: -59.96,
        humidityPercent: 100,
        stationPressureHpa: 1099.999,
      );
      for (final b in w.commands()) {
        expect(b.length, lessThanOrEqualTo(20));
        expect(b, isNot(contains(0)));
      }
    });

    test("a value left out, or out of the unit's range, is not sent", () {
      expect(
        text(const PocketProStationWeather(
          temperatureC: 71,
          humidityPercent: double.nan,
          stationPressureHpa: 1013.25,
        )),
        <String>['WP:1013.25'],
      );
      expect(const PocketProStationWeather().isEmpty, isTrue);
      expect(
        const PocketProStationWeather(stationPressureHpa: 0).isEmpty,
        isTrue,
        reason: 'zero pressure is no atmosphere, and out of range',
      );
    });

    test('what is sendable is what is sent', () {
      // 480 hPa is below the unit's 500; the unit would ignore it.
      const w = PocketProStationWeather(
        temperatureC: 12,
        humidityPercent: 40,
        stationPressureHpa: 480,
      );
      expect(w.sendable.stationPressureHpa, isNull);
      expect(w.sendable.temperatureC, 12);
      expect(w.sendable.commands().length, w.commands().length);
    });

    test('never a negative zero', () {
      expect(
        text(const PocketProStationWeather(temperatureC: -0.04)),
        <String>['WT:0.0'],
      );
    });

    test('what went is reported as it went on the wire', () {
      final w = const PocketProStationWeather(
        temperatureC: 21.44,
        humidityPercent: 56.06,
        stationPressureHpa: 1003.254,
      ).leading(3);
      expect(w.temperatureC, 21.4);
      expect(w.humidityPercent, 56.1);
      expect(w.stationPressureHpa, 1003.25);
    });

    test('what a send refused partway left in the unit', () {
      const w = PocketProStationWeather(
        temperatureC: 12,
        humidityPercent: 40,
        stationPressureHpa: 1003.2,
      );
      expect(text(w.leading(0)), isEmpty);
      expect(text(w.leading(1)), <String>['WT:12.0']);
      expect(text(w.leading(2)), <String>['WT:12.0', 'WH:40.0']);
      expect(text(w.leading(3)), text(w));
      // Counted in the writes that went, which skip a value out of range.
      expect(
        text(const PocketProStationWeather(
          temperatureC: 12,
          humidityPercent: 140,
          stationPressureHpa: 1003.2,
        ).leading(2)),
        <String>['WT:12.0', 'WP:1003.20'],
      );
    });
  });

  group('settings snapshot: environmentals firmware or not', () {
    // [version 1][flags][state][count] then [tag][len][value…].
    List<int> snapshot(List<List<int>> tlvs, {int version = 1}) => <int>[
          version,
          0,
          0,
          tlvs.length,
          for (final t in tlvs) ...t,
        ];

    test('lists the pressure and humidity sources', () {
      expect(
        PocketProEnvironment.settingsListAirSources(snapshot(<List<int>>[
          <int>[0x04, 1, 0], // temperature source
          <int>[0x05, 2, 0x15, 0x00], // manual temperature, i16
          <int>[0x15, 1, 0], // pressure source
          <int>[0x16, 1, 1], // humidity source
          <int>[0x17, 2, 0x94, 0x27], // manual pressure
          <int>[0x18, 1, 50], // manual humidity
        ])),
        isTrue,
      );
    });

    test('older firmware stops before 0x15', () {
      expect(
        PocketProEnvironment.settingsListAirSources(snapshot(<List<int>>[
          <int>[0x04, 1, 0],
          <int>[0x14, 2, 0x3C, 0x00],
        ])),
        isFalse,
      );
    });

    test('one source without the other is not enough', () {
      expect(
        PocketProEnvironment.settingsListAirSources(snapshot(<List<int>>[
          <int>[0x15, 1, 0],
        ])),
        isFalse,
      );
    });

    test('a known tag of an unexpected length counts as unknown', () {
      expect(
        PocketProEnvironment.settingsListAirSources(snapshot(<List<int>>[
          <int>[0x15, 2, 0, 0],
          <int>[0x16, 1, 0],
        ])),
        isFalse,
      );
    });

    test('unknown tags are skipped by their length', () {
      expect(
        PocketProEnvironment.settingsListAirSources(snapshot(<List<int>>[
          <int>[0x15, 1, 0],
          <int>[0x16, 1, 0],
          <int>[0x40, 4, 1, 2, 3, 4],
        ])),
        isTrue,
      );
    });

    test('anything malformed is unknown, not "older firmware"', () {
      expect(PocketProEnvironment.settingsListAirSources(<int>[]), isNull);
      expect(PocketProEnvironment.settingsListAirSources(<int>[1, 0, 0]),
          isNull);
      expect(
        PocketProEnvironment.settingsListAirSources(
            snapshot(<List<int>>[], version: 2)),
        isNull,
      );
      // Count says two, one is there.
      expect(
        PocketProEnvironment.settingsListAirSources(
            <int>[1, 0, 0, 2, 0x15, 1, 0]),
        isNull,
      );
      // A length running past the end.
      expect(
        PocketProEnvironment.settingsListAirSources(<int>[1, 0, 0, 1, 0x15, 4, 0]),
        isNull,
      );
    });
  });
}
