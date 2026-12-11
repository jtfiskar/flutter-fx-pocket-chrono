import 'dart:convert';

/// The air a Pocket Pro uses, and the weather the phone sends it.
///
/// Pocket Pro firmware 1.10.149 and later (its settings contract v26, "the
/// environmentals firmware"). Bytes in, values out: nothing here touches
/// Bluetooth. The wire contract is written up in
/// `docs/POCKET_PRO_PROTOCOL.md`.
///
/// ## Why the unit wants the phone's weather
///
/// The unit's temperature, humidity and pressure sensor sits inside its
/// case, and the case warms while the unit runs. The unit models that
/// heating, but its temperature is still an **estimate** (shown on its
/// screen as `~24°C`). Pressure is not changed by heat, and humidity is
/// corrected for it. All three go into the BC the unit works out, through
/// air density and the speed of sound, so a real air temperature from the
/// phone makes the BC better.
///
/// ## What the phone sends
///
/// One value per write to the command characteristic, `WT:` `WH:` `WP:`,
/// so each fits a 20-byte write on a link that never raised its MTU. The
/// unit keeps what it is sent until it is switched off, whatever its
/// sources are set to, and uses each value only where that quantity's
/// source is Weather Station. The write is acknowledged whether or not the
/// unit took the value: [PocketProWeatherInUse] is how to find out.
abstract final class PocketProEnvironment {
  /// The Environment service. **Its own service, not part of the Velocity
  /// Radar Service.** It sits after the firmware-update service in the
  /// attribute table, so every handle older firmware had stays where it was.
  static const String serviceUuid = '5445883a-3cab-42e5-b625-ca4e243f5a37';

  /// READ and NOTIFY, on [serviceUuid]: what the unit uses now, as the
  /// 8-byte [PocketProWeatherInUse] record.
  ///
  /// **Subscribed, not polled.** The unit notifies the current record when
  /// the phone subscribes, and again whenever it changes: it checks once a
  /// second, so the estimate is seen moving as the case warms, and within
  /// about 50 ms of a `WT:` `WH:` `WP:` value.
  ///
  /// **Empty means no record yet**, not zeros: the unit is still on its
  /// boot screen.
  static const String weatherInUseCharUuid =
      '5445883a-3cab-42e5-b625-ca4e243f5a36';

  /// READ a settings snapshot (and WRITE a change set, which this app does
  /// not do), on the Velocity Radar Service. Firmware 1.10.122 and later.
  ///
  /// Read here for one reason: a snapshot that lists the pressure and
  /// humidity sources is environmentals firmware, even when the phone cannot
  /// see the Environment service. See [settingsListAirSources].
  static const String settingsCharUuid =
      '5445883a-3cab-42e5-b625-ca4e243f5a31';

  /// Settings tags that environmentals firmware added: where the unit takes
  /// pressure and humidity from. Both are one byte.
  static const int pressureSourceTag = 0x15;
  static const int humiditySourceTag = 0x16;

  /// Ask the unit to send Service Changed for its whole attribute table to
  /// this phone.
  ///
  /// **For a phone that cached the table under older firmware.** Phones keep
  /// a bonded unit's table between connections. One that cached it before
  /// the update goes on using the old handles, which still reach the same
  /// things, but it does not see the Environment service until the unit
  /// says the table changed. The sign is a settings snapshot that lists the
  /// pressure and humidity sources ([settingsListAirSources]) on a link
  /// without the Environment service.
  ///
  /// **At most once per connection, and never to older firmware.** Plain
  /// ASCII with nothing after it: the unit compares the text's length with
  /// the write's.
  static List<int> rediscoverCommand() => ascii.encode('REDISCOVER');

  /// Whether a settings snapshot lists both [pressureSourceTag] and
  /// [humiditySourceTag], and so comes from environmentals firmware.
  ///
  /// Null when [snapshot] is not a snapshot this reader understands. Only as
  /// much of the format is read as this question needs:
  ///
  /// ```
  /// byte 0   protocol version = 1
  /// byte 1   flags (reserved)
  /// byte 2   device state
  /// byte 3   count of TLVs that follow
  /// byte 4…  [tag u8][len u8][value: len bytes], ascending tag
  /// ```
  ///
  /// A tag whose length is not what this reader expects counts as unknown,
  /// as the contract asks of every reader. Bytes after the last TLV are
  /// ignored.
  static bool? settingsListAirSources(List<int> snapshot) {
    if (snapshot.length < 4 || snapshot[0] != 1) return null;
    final int count = snapshot[3];
    int pos = 4;
    bool pressure = false;
    bool humidity = false;
    for (int i = 0; i < count; i++) {
      if (pos + 2 > snapshot.length) return null;
      final int tag = snapshot[pos];
      final int len = snapshot[pos + 1];
      pos += 2;
      if (pos + len > snapshot.length) return null;
      if (len == 1) {
        if (tag == pressureSourceTag) pressure = true;
        if (tag == humiditySourceTag) humidity = true;
      }
      pos += len;
    }
    return pressure && humidity;
  }
}

/// Where one value the unit is using came from. Two bits per value in the
/// weather flags byte.
enum PocketProWeatherSource {
  /// The unit's own sensor. For temperature that is the case sensor less
  /// the heating model: **an estimate**, which the unit shows as `~24°C`.
  /// For humidity it is the sensor's reading corrected to the temperature
  /// in use; for pressure, the sensor's reading as it is.
  sensor(0),

  /// What the phone sent since the unit was switched on.
  weatherStation(1),

  /// Typed into the unit.
  manual(2),

  /// Would come from the sensor, but no sample has been read since the unit
  /// was switched on. The value beside it is zero and means nothing.
  unavailable(3);

  const PocketProWeatherSource(this.code);
  final int code;

  static PocketProWeatherSource fromCode(int code) => values
      .firstWhere((PocketProWeatherSource s) => s.code == (code & 0x3));
}

/// The weather flags byte.
///
/// ```
/// bit 0     the temperature is air temperature (weather station or manual)
/// bits 1-2  temperature source  ┐
/// bits 3-4  humidity source     ├ each a PocketProWeatherSource code
/// bits 5-6  pressure source     ┘
/// bit 7     bits 1-6 are valid
/// ```
///
/// **Bit 7 says whether the rest can be read.** The same byte is in the
/// headers of sessions the unit saved before environmentals firmware, where
/// only bit 0 was ever set; bits 1-6 there are zero, which would otherwise
/// read as "estimate, sensor, sensor".
class PocketProWeatherFlags {
  const PocketProWeatherFlags(this.raw);

  final int raw;

  static const int _airTemperature = 0x01;
  static const int _sourcesValid = 0x80;

  /// The temperature is air temperature: from the phone or typed in. Clear
  /// for the case sensor's estimate.
  bool get airTemperature => raw & _airTemperature != 0;

  /// Whether [temperature], [humidity] and [pressure] are known.
  bool get sources => raw & _sourcesValid != 0;

  /// Null when [sources] is false.
  PocketProWeatherSource? get temperature => _at(1);
  PocketProWeatherSource? get humidity => _at(3);
  PocketProWeatherSource? get pressure => _at(5);

  PocketProWeatherSource? _at(int shift) =>
      sources ? PocketProWeatherSource.fromCode(raw >> shift) : null;

  @override
  bool operator ==(Object other) =>
      other is PocketProWeatherFlags && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;
}

/// What the unit uses right now: the weather-in-use record.
///
/// ```
/// byte 0     version = 1
/// byte 1     weather flags (PocketProWeatherFlags)
/// bytes 2-3  temperature, 0.1 °C, int16 LE
/// bytes 4-5  humidity, 0.1 %, uint16 LE
/// bytes 6-7  station pressure, 0.1 hPa, uint16 LE
/// ```
class PocketProWeatherInUse {
  const PocketProWeatherInUse({
    required this.flags,
    required this.temperatureC,
    required this.humidityPercent,
    required this.pressureHpa,
  });

  final PocketProWeatherFlags flags;

  /// As on the wire. Meaningless where the matching source is
  /// [PocketProWeatherSource.unavailable]; use the getters below.
  final double temperatureC;
  final double humidityPercent;

  /// Station pressure: the absolute pressure where the unit is.
  final double pressureHpa;

  static const int version = 1;
  static const int length = 8;

  /// Null where the source is [PocketProWeatherSource.unavailable].
  double? get temperature =>
      flags.temperature == PocketProWeatherSource.unavailable
          ? null
          : temperatureC;
  double? get humidity => flags.humidity == PocketProWeatherSource.unavailable
      ? null
      : humidityPercent;
  double? get pressure =>
      flags.pressure == PocketProWeatherSource.unavailable ? null : pressureHpa;

  /// The temperature is the case sensor's estimate, not air.
  bool get temperatureIsEstimate =>
      flags.temperature == PocketProWeatherSource.sensor;

  /// Null for anything malformed or of another version, and for the empty
  /// read of a unit that has no record yet: unknown, never zeros. Longer
  /// than [length] is accepted, since a later firmware may append fields.
  static PocketProWeatherInUse? decode(List<int> b) {
    if (b.length < length || b[0] != version) return null;
    int u16(int i) => (b[i] & 0xFF) | ((b[i + 1] & 0xFF) << 8);
    int i16(int i) {
      final int v = u16(i);
      return v >= 0x8000 ? v - 0x10000 : v;
    }

    return PocketProWeatherInUse(
      flags: PocketProWeatherFlags(b[1] & 0xFF),
      temperatureC: i16(2) / 10.0,
      humidityPercent: u16(4) / 10.0,
      pressureHpa: u16(6) / 10.0,
    );
  }
}

/// The weather the phone sends, in the units the unit takes: °C, % and
/// **station** hPa. A value left null is not sent, and the unit keeps
/// whatever it had for it.
class PocketProStationWeather {
  const PocketProStationWeather({
    this.temperatureC,
    this.humidityPercent,
    this.stationPressureHpa,
  });

  final double? temperatureC;
  final double? humidityPercent;

  /// The absolute pressure where the shooter stands, as a barometer there
  /// reads it. **Never the sea-level figure a weather report quotes**: at
  /// 300 m those differ by about 35 hPa.
  final double? stationPressureHpa;

  /// The unit's own limits. A value outside them is ignored by the unit,
  /// and is not sent from here either.
  static const double minTemperatureC = -60;
  static const double maxTemperatureC = 70;
  static const double minHumidityPercent = 0;
  static const double maxHumidityPercent = 100;
  static const double minPressureHpa = 500;
  static const double maxPressureHpa = 1100;

  /// Whether there is anything in range to send.
  bool get isEmpty => commands().isEmpty;

  /// This weather with every value [commands] would leave out left out.
  PocketProStationWeather get sendable => PocketProStationWeather(
        temperatureC: _in(temperatureC, minTemperatureC, maxTemperatureC)
            ? temperatureC
            : null,
        humidityPercent:
            _in(humidityPercent, minHumidityPercent, maxHumidityPercent)
                ? humidityPercent
                : null,
        stationPressureHpa:
            _in(stationPressureHpa, minPressureHpa, maxPressureHpa)
                ? stationPressureHpa
                : null,
      );

  /// The values the first [count] of [commands] carry, as they went on the
  /// wire (rounded to the decimals sent), and nothing else: what the unit
  /// holds of this weather when a write after them failed.
  PocketProStationWeather leading(int count) {
    final PocketProStationWeather s = sendable;
    int left = count;
    double? take(double? v, int places) {
      if (v == null || left <= 0) return null;
      left--;
      return double.parse(_fixed(v, places));
    }

    final double? t = take(s.temperatureC, _temperaturePlaces);
    final double? h = take(s.humidityPercent, _humidityPlaces);
    final double? p = take(s.stationPressureHpa, _pressurePlaces);
    return PocketProStationWeather(
      temperatureC: t,
      humidityPercent: h,
      stationPressureHpa: p,
    );
  }

  /// The writes for the command characteristic, temperature first.
  ///
  /// **Plain ASCII with no terminator**: the unit refuses a write whose text
  /// is shorter than the write. **At most three decimals**, which the unit's
  /// parser enforces; one is sent for temperature and humidity, the
  /// precision the unit shows, and two for pressure. A value out of range or
  /// not finite is left out.
  List<List<int>> commands() => <List<int>>[
        if (_in(temperatureC, minTemperatureC, maxTemperatureC))
          ascii.encode('WT:${_fixed(temperatureC!, _temperaturePlaces)}'),
        if (_in(humidityPercent, minHumidityPercent, maxHumidityPercent))
          ascii.encode('WH:${_fixed(humidityPercent!, _humidityPlaces)}'),
        if (_in(stationPressureHpa, minPressureHpa, maxPressureHpa))
          ascii.encode('WP:${_fixed(stationPressureHpa!, _pressurePlaces)}'),
      ];

  static const int _temperaturePlaces = 1;
  static const int _humidityPlaces = 1;
  static const int _pressurePlaces = 2;

  static bool _in(double? v, double lo, double hi) =>
      v != null && v.isFinite && v >= lo && v <= hi;

  /// Fixed decimals, and never `-0.0`: the unit takes it, but a negative
  /// zero in a log reads as a bug.
  static String _fixed(double v, int places) {
    final String s = v.toStringAsFixed(places);
    return double.parse(s) == 0 ? 0.toStringAsFixed(places) : s;
  }
}
