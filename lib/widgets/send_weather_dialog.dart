import 'package:flutter/material.dart';

import '../services/pocket_pro_weather.dart';
import '../theme/app_theme.dart';
import '../utils/unit_converters.dart';
import 'air_card.dart';

/// Asks for the weather to send a Pocket Pro: air temperature, humidity
/// and station pressure, each optional. Pops a [PocketProStationWeather] in
/// the unit's own units (°C, %, hPa), or nothing when cancelled.
class SendWeatherDialog extends StatefulWidget {
  const SendWeatherDialog({super.key, required this.metric, this.initial});

  /// °C and hPa; otherwise °F and inHg.
  final bool metric;

  /// Filled in to start with: what was sent last.
  final PocketProStationWeather? initial;

  @override
  State<SendWeatherDialog> createState() => _SendWeatherDialogState();
}

class _SendWeatherDialogState extends State<SendWeatherDialog> {
  late final TextEditingController _temperature;
  late final TextEditingController _humidity;
  late final TextEditingController _pressure;

  /// [SendWeatherDialog.initial] as the dialog opened. **Kept here, not
  /// read from the widget again**: the route's builder runs again on a
  /// rebuild, and by then the link that knew what was sent may be gone.
  late final PocketProStationWeather? _start;

  /// The text each field started with, from [_start].
  /// **A field left as it was sends the value it was filled from**, not
  /// its rounded text read back: 500 hPa shows as 14.76 inHg, which is
  /// below 500 hPa again, and 1003.25 hPa shows as 1003.3.
  late final String _temperatureStart;
  late final String _humidityStart;
  late final String _pressureStart;

  AirFormat get _fmt => AirFormat(metric: widget.metric);

  @override
  void initState() {
    super.initState();
    final w = _start = widget.initial;
    _temperatureStart =
        w?.temperatureC == null ? '' : _fmt.temperature(w!.temperatureC!);
    _humidityStart =
        w?.humidityPercent == null ? '' : _fmt.humidity(w!.humidityPercent!);
    _pressureStart = w?.stationPressureHpa == null
        ? ''
        : _fmt.pressure(w!.stationPressureHpa!);
    _temperature = TextEditingController(text: _temperatureStart);
    _humidity = TextEditingController(text: _humidityStart);
    _pressure = TextEditingController(text: _pressureStart);
  }

  @override
  void dispose() {
    _temperature.dispose();
    _humidity.dispose();
    _pressure.dispose();
    super.dispose();
  }

  /// A typed or pasted number, or null. Takes a decimal comma, as many
  /// keyboards give one, and a typographic minus (U+2212), as text copied
  /// from a weather page often has. Anything else that is not a number
  /// stays null, and the field says so: nothing is dropped from what was
  /// entered to make a number of it.
  static double? _number(String text) => double.tryParse(
      text.trim().replaceAll(',', '.').replaceAll('\u2212', '-'));

  double? get _temperatureC {
    if (_temperatureStart.isNotEmpty && _temperature.text == _temperatureStart) {
      return _start!.temperatureC;
    }
    final v = _number(_temperature.text);
    if (v == null) return null;
    return widget.metric ? v : UnitConverters.fahrenheitToCelsius(v);
  }

  double? get _humidityPercent {
    if (_humidityStart.isNotEmpty && _humidity.text == _humidityStart) {
      return _start!.humidityPercent;
    }
    return _number(_humidity.text);
  }

  double? get _pressureHpa {
    if (_pressureStart.isNotEmpty && _pressure.text == _pressureStart) {
      return _start!.stationPressureHpa;
    }
    final v = _number(_pressure.text);
    if (v == null) return null;
    return widget.metric ? v : UnitConverters.inHgToHpa(v);
  }

  /// Null when [text] is empty or the value is one the unit takes.
  static String? _error(String text, double? value, double lo, double hi,
      String range) {
    if (text.trim().isEmpty) return null;
    if (value == null) return 'Not a number';
    if (!value.isFinite || value < lo || value > hi) return range;
    return null;
  }

  String? get _temperatureError => _error(
        _temperature.text,
        _temperatureC,
        PocketProStationWeather.minTemperatureC,
        PocketProStationWeather.maxTemperatureC,
        widget.metric ? '−60 to 70 °C' : '−76 to 158 °F',
      );

  String? get _humidityError => _error(
        _humidity.text,
        _humidityPercent,
        PocketProStationWeather.minHumidityPercent,
        PocketProStationWeather.maxHumidityPercent,
        '0 to 100 %',
      );

  String? get _pressureError => _error(
        _pressure.text,
        _pressureHpa,
        PocketProStationWeather.minPressureHpa,
        PocketProStationWeather.maxPressureHpa,
        widget.metric ? '500 to 1100 hPa' : '14.77 to 32.48 inHg',
      );

  /// What would be sent, or null while a field is wrong or all are empty.
  PocketProStationWeather? get _weather {
    if (_temperatureError != null ||
        _humidityError != null ||
        _pressureError != null) {
      return null;
    }
    final w = PocketProStationWeather(
      temperatureC: _temperatureC,
      humidityPercent: _humidityPercent,
      stationPressureHpa: _pressureHpa,
    );
    return w.isEmpty ? null : w.sendable;
  }

  @override
  Widget build(BuildContext context) {
    final weather = _weather;
    return AlertDialog(
      backgroundColor: AppColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text(
        'Send weather',
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'The unit uses each value where its source is Weather Station, '
              'until it is switched off. Leave a field empty to keep what '
              'the unit has.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
            const SizedBox(height: 14),
            _field(
              key: const Key('send-weather-temperature'),
              label: 'Air temperature',
              controller: _temperature,
              suffix: _fmt.temperatureUnit,
              error: _temperatureError,
              signed: true,
            ),
            const SizedBox(height: 10),
            _field(
              key: const Key('send-weather-humidity'),
              label: 'Relative humidity',
              controller: _humidity,
              suffix: AirFormat.humidityUnit,
              error: _humidityError,
            ),
            const SizedBox(height: 10),
            _field(
              key: const Key('send-weather-pressure'),
              label: 'Station pressure',
              controller: _pressure,
              suffix: _fmt.pressureUnit,
              error: _pressureError,
            ),
            const SizedBox(height: 6),
            const Text(
              'What a barometer reads where you are, not the sea-level '
              'pressure in weather reports.',
              style: TextStyle(fontSize: 11, color: AppColors.textTertiary),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text(
            'Cancel',
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
        ElevatedButton(
          onPressed:
              weather == null ? null : () => Navigator.pop(context, weather),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: AppColors.background,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: const Text(
            'SEND',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  Widget _field({
    required Key key,
    required String label,
    required TextEditingController controller,
    required String suffix,
    required String? error,
    bool signed = false,
  }) {
    return TextField(
      key: key,
      controller: controller,
      keyboardType: TextInputType.numberWithOptions(
        decimal: true,
        signed: signed,
      ),
      // **No input filter.** One that rejects a whole edit empties the
      // field, and an empty field is a value quietly not sent; one that
      // drops characters turns a pasted -10 % into 10 %. The keyboard keeps
      // typing to numbers; whatever arrives otherwise stays in sight, and
      // the field says what is wrong with it.
      style: const TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 16,
        color: AppColors.textPrimary,
      ),
      decoration: InputDecoration(
        labelText: label,
        suffixText: suffix,
        errorText: error,
        isDense: true,
        filled: true,
        fillColor: AppColors.surfaceElevated,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.primary, width: 2),
        ),
      ),
      onChanged: (_) => setState(() {}),
    );
  }
}
