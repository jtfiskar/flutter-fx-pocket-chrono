import 'package:flutter/material.dart';

import '../services/pocket_pro_weather.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../utils/unit_converters.dart';

/// How the air is written on screen, in the shooter's units.
class AirFormat {
  const AirFormat({required this.metric});

  /// °C and hPa; otherwise °F and inHg.
  final bool metric;

  String get temperatureUnit => metric ? '°C' : '°F';
  String get pressureUnit => metric ? 'hPa' : 'inHg';
  static const String humidityUnit = '%';

  String temperature(double c) =>
      (metric ? c : UnitConverters.celsiusToFahrenheit(c)).toStringAsFixed(1);

  String humidity(double percent) => percent.toStringAsFixed(1);

  /// Station pressure. inHg gets two decimals, about the 0.1 hPa the unit
  /// reports.
  String pressure(double hpa) => metric
      ? hpa.toStringAsFixed(1)
      : UnitConverters.hpaToInHg(hpa).toStringAsFixed(2);

  /// "21.4 °C · 56.0 % · 1003.2 hPa", of what [w] carries.
  String weather(PocketProStationWeather w) => <String>[
        if (w.temperatureC != null)
          '${temperature(w.temperatureC!)} $temperatureUnit',
        if (w.humidityPercent != null)
          '${humidity(w.humidityPercent!)} $humidityUnit',
        if (w.stationPressureHpa != null)
          '${pressure(w.stationPressureHpa!)} $pressureUnit',
      ].join(' · ');
}

/// The air a Pocket Pro uses, and the way to send it the phone's weather.
/// Shown only for a unit on environmentals firmware.
class AirCard extends StatelessWidget {
  const AirCard({
    super.key,
    required this.inUse,
    required this.canSeeInUse,
    required this.tableStale,
    required this.metric,
    this.lastSent,
    this.lastSentAt,
    this.sending = false,
    this.onToggleUnits,
    this.onSend,
  });

  /// What the unit uses now, or null while unknown.
  final PocketProWeatherInUse? inUse;

  /// Whether this phone sees the unit's record at all.
  final bool canSeeInUse;

  /// The phone cached the unit's table under older firmware, so it cannot
  /// see what the unit uses. Sending still works.
  final bool tableStale;

  final bool metric;

  /// What the last send put in the unit, and when.
  final PocketProStationWeather? lastSent;
  final DateTime? lastSentAt;

  /// A send is in flight.
  final bool sending;

  /// Tap on the values switches between metric and imperial.
  final VoidCallback? onToggleUnits;
  final VoidCallback? onSend;

  @override
  Widget build(BuildContext context) {
    final isCompact = Responsive.isCompact(context);
    final fmt = AirFormat(metric: metric);
    final w = inUse;
    final notes = <Widget>[
      if (tableStale)
        _note(
          "This phone remembers the unit's Bluetooth layout from older "
          "firmware, so it can't show what the unit uses. Sending still "
          'works. To see it, forget the unit in the phone\'s Bluetooth '
          'settings and connect again.',
          AppColors.warn,
        )
      else if (canSeeInUse && w == null)
        _note('Waiting for the unit…', AppColors.textTertiary),
      if (lastSent != null && lastSentAt != null)
        _note(
          'Sent ${_clock(lastSentAt!)} · ${fmt.weather(lastSent!)}',
          AppColors.textSecondary,
        ),
      if (_unusedNote(w) case final String text)
        _note(text, AppColors.warn),
    ];

    return Container(
      padding: EdgeInsets.fromLTRB(
        isCompact ? 10 : 14,
        isCompact ? 6 : 8,
        isCompact ? 6 : 8,
        isCompact ? 10 : 12,
      ),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'AIR IN USE',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textTertiary,
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              if (sending)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else
                TextButton.icon(
                  onPressed: onSend,
                  icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                  label: const Text(
                    'SEND WEATHER',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                    ),
                  ),
                ),
            ],
          ),
          GestureDetector(
            onTap: onToggleUnits,
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                Expanded(
                  child: _cell(
                    label: 'TEMP',
                    value: w?.temperature == null
                        ? null
                        : '${w!.temperatureIsEstimate ? '~' : ''}'
                            '${fmt.temperature(w.temperature!)}',
                    unit: fmt.temperatureUnit,
                    source: w?.flags.temperature,
                    isTemperature: true,
                    isCompact: isCompact,
                  ),
                ),
                _divider(),
                Expanded(
                  child: _cell(
                    label: 'HUMIDITY',
                    value: w?.humidity == null
                        ? null
                        : fmt.humidity(w!.humidity!),
                    unit: AirFormat.humidityUnit,
                    source: w?.flags.humidity,
                    isCompact: isCompact,
                  ),
                ),
                _divider(),
                Expanded(
                  child: _cell(
                    label: 'PRESSURE',
                    value: w?.pressure == null
                        ? null
                        : fmt.pressure(w!.pressure!),
                    unit: fmt.pressureUnit,
                    source: w?.flags.pressure,
                    isCompact: isCompact,
                  ),
                ),
              ],
            ),
          ),
          ...notes,
        ],
      ),
    );
  }

  /// A value the shooter sent that the unit is not using, because that
  /// quantity's source on the unit is not Weather Station: said, with where
  /// to change it, or null.
  String? _unusedNote(PocketProWeatherInUse? w) {
    final sent = lastSent;
    if (sent == null || w == null || !w.flags.sources) return null;
    final names = <String>[
      if (sent.temperatureC != null &&
          w.flags.temperature != PocketProWeatherSource.weatherStation)
        'temperature',
      if (sent.humidityPercent != null &&
          w.flags.humidity != PocketProWeatherSource.weatherStation)
        'humidity',
      if (sent.stationPressureHpa != null &&
          w.flags.pressure != PocketProWeatherSource.weatherStation)
        'pressure',
    ];
    if (names.isEmpty) return null;
    final list = names.length == 1
        ? names.first
        : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    final them = names.length == 1 ? 'it' : 'them';
    return "The unit isn't using the $list you sent. On the unit, set "
        '$them to Weather Station in Settings › Sensors › Environment.';
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';

  /// What the unit calls each source, as short as a small label allows.
  static String _sourceLabel(PocketProWeatherSource s, bool isTemperature) {
    switch (s) {
      case PocketProWeatherSource.sensor:
        // The case sensor less the heating model, for temperature.
        return isTemperature ? 'ESTIMATE' : 'ON-BOARD';
      case PocketProWeatherSource.weatherStation:
        return 'FROM PHONE';
      case PocketProWeatherSource.manual:
        return 'MANUAL';
      case PocketProWeatherSource.unavailable:
        return 'NO READING';
    }
  }

  Widget _cell({
    required String label,
    required String? value,
    required String unit,
    required PocketProWeatherSource? source,
    required bool isCompact,
    bool isTemperature = false,
  }) {
    final estimate =
        isTemperature && source == PocketProWeatherSource.sensor;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w600,
            color: AppColors.textTertiary,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                value ?? '—',
                style: TextStyle(
                  fontFamily: AppFonts.numerals,
                  fontSize: isCompact ? 20 : 22,
                  fontWeight: FontWeight.w700,
                  color: value == null
                      ? AppColors.textTertiary
                      : AppColors.textPrimary,
                  height: 1.0,
                ),
              ),
              if (value != null) ...[
                const SizedBox(width: 3),
                Text(
                  unit,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            source == null ? ' ' : _sourceLabel(source, isTemperature),
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.0,
              color: estimate ? AppColors.warn : AppColors.textTertiary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _divider() => Container(width: 1, height: 44, color: AppColors.border);

  Widget _note(String text, Color color) => Padding(
        padding: const EdgeInsets.only(top: 8, right: 6),
        child: Text(
          text,
          style: TextStyle(fontSize: 11, height: 1.35, color: color),
        ),
      );
}
