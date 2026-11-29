/// Application configuration constants.
///
/// Compile-time flags for enabling/disabling features.
class AppConfig {
  /// Enable demo mode for testing without a physical chronograph.
  ///
  /// Off by default so release builds never ship the DEMO button. Turn it
  /// on at build time: `flutter run --dart-define=DEMO_MODE=true`.
  static const bool kDemoMode =
      bool.fromEnvironment('DEMO_MODE', defaultValue: false);

  // Demo mode velocity configuration (airgun)
  static const int demoMinVelocityFps = 800;
  static const int demoMaxVelocityFps = 950;
  static const double demoStdDevPercent = 1.5;
}
