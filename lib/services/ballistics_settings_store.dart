import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/ballistics_settings.dart';

/// Persists [BallisticsSettings] in SharedPreferences as one JSON string,
/// alongside the app's other preferences.
class BallisticsSettingsStore {
  BallisticsSettingsStore._();

  static const String _key = 'ballistics_table_settings';

  /// Saved settings, or [BallisticsSettings.defaults] for [defaultUnit] on
  /// first run (or if what was saved cannot be read).
  static Future<BallisticsSettings> load({
    RangeUnit defaultUnit = RangeUnit.yards,
  }) async {
    final defaults = BallisticsSettings.defaults(unit: defaultUnit);
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return defaults;
    try {
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic>) return defaults;
      return BallisticsSettings.fromJson(json, fallback: defaults);
    } on FormatException {
      return defaults;
    }
  }

  static Future<void> save(BallisticsSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(settings.toJson()));
  }
}
