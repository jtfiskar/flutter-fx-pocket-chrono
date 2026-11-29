import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/broadcast_data.dart';
import '../models/chronograph_device.dart';
import '../models/group_analysis.dart';
import '../models/session.dart';
import '../models/session_setup.dart';
import '../models/shot.dart';
import '../services/session_storage.dart';
import '../services/target_image_store.dart';

/// Central state management for Chrono Lite app.
///
/// Manages:
/// - Device connection state (via BLE broadcasts)
/// - Current shooting session
/// - Saved sessions history
/// - User preferences (units, bullet weight, rifle and ammo)
class AppState extends ChangeNotifier {
  AppState({TargetImageStore? imageStore})
      : imageStore = imageStore ?? TargetImageStore.instance;

  /// Where sessions' target photos live (see [setGroupAnalysis]).
  final TargetImageStore imageStore;

  // ============================================================
  // Device State
  // ============================================================

  /// Currently "connected" chronograph device (detected via broadcasts)
  ChronographDevice? _connectedDevice;

  /// Whether we're actively scanning for devices
  bool _isScanning = false;

  /// Whether a GATT chronograph link (Pocket Pro / True Ballistic) is
  /// currently up. Set by HomePage from the client's
  /// connectionStateStream. Used by [_checkDeviceLoss] so the
  /// broadcast-style 3 s lastSeen threshold doesn't mis-fire between
  /// shots while the GATT link is healthy.
  bool _isGattConnected = false;

  /// Timer for device loss detection (checks every second)
  Timer? _deviceLossTimer;

  /// Duration after which reconnection attempt is considered timed out
  static const _reconnectTimeout = Duration(seconds: 30);

  /// When device was first detected as lost (for timeout tracking)
  DateTime? _deviceLostAt;

  /// Last connected device ID (persisted for auto-reconnect)
  String? _lastConnectedDeviceId;

  // ============================================================
  // Session State
  // ============================================================

  /// Current active session (null if no session started)
  Session? _currentSession;

  /// All saved sessions from storage
  List<Session> _savedSessions = [];

  /// Last shot counter from device (for detecting new shots)
  int _lastShotCounter = -1;

  /// Last connected device ID (for detecting device changes)
  String? _lastDeviceId;

  /// Flag to prevent concurrent _recordShot calls (simple mutex). Used
  /// for the broadcast V2/D1 path where the same shot is advertised
  /// repeatedly — dropping a concurrent call is safe because the next
  /// repeat will retry.
  bool _isRecordingShot = false;

  /// Serial chain for Pocket Pro GATT shot persistence. Each NOTIFY is
  /// a unique, non-repeated event — if we used the broadcast-style
  /// mutex, a shot arriving while a previous save was still flushing
  /// would be dropped permanently. Chain ordering guarantees every
  /// notify gets persisted exactly once, in arrival order.
  Future<void> _gattShotChain = Future.value();

  // ============================================================
  // User Preferences
  // ============================================================

  /// Bullet weight in grains (for energy calculations)
  double _bulletWeightGrains = 18.0;

  /// Rifle, ammo and lot last entered. Like the bullet weight, it is kept
  /// until changed and copied into each new session.
  SessionSetup _setup = SessionSetup.none;

  /// Use FPS for velocity display (false = m/s)
  bool _useFps = true;

  /// Use ft-lbs for energy display (false = Joules)
  bool _useFtLbs = true;

  // ============================================================
  // Persistence Keys
  // ============================================================

  static const String _bulletWeightKey = 'bullet_weight_grains';
  static const String _setupRifleKey = 'setup_rifle';
  static const String _setupAmmoKey = 'setup_ammo';
  static const String _setupLotKey = 'setup_ammo_lot';
  static const String _useFpsKey = 'use_fps';
  static const String _useFtLbsKey = 'use_ftlbs';
  static const String _currentSessionIdKey = 'current_session_id';
  static const String _lastConnectedDeviceIdKey = 'last_connected_device_id';

  // ============================================================
  // Getters - Device
  // ============================================================

  ChronographDevice? get connectedDevice => _connectedDevice;
  bool get isScanning => _isScanning;

  /// Whether the connected device is reachable right now. For broadcast
  /// devices that's a recent advert (`!isLost`); for GATT chronographs
  /// it's the live link state, which is authoritative.
  bool get isConnected {
    final device = _connectedDevice;
    if (device == null) return false;
    if (!device.deviceType.isBroadcast) {
      return _isGattConnected;
    }
    return !device.isLost;
  }

  /// Whether we're tracking a connected device that has gone silent.
  /// For GATT chronographs this means the link is down; for V2/D1 it
  /// means no recent advertisement.
  bool get isDeviceLost {
    final device = _connectedDevice;
    if (device == null) return false;
    if (!device.deviceType.isBroadcast) {
      return !_isGattConnected;
    }
    return device.isLost;
  }

  String? get lastConnectedDeviceId => _lastConnectedDeviceId;

  /// Whether reconnection attempt has timed out (device lost for > 30 seconds)
  bool get isReconnectTimedOut {
    if (_deviceLostAt == null) return false;
    return DateTime.now().difference(_deviceLostAt!) > _reconnectTimeout;
  }

  // ============================================================
  // Getters - Session
  // ============================================================

  Session? get currentSession => _currentSession;
  List<Session> get savedSessions => _savedSessions;
  bool get hasActiveSession => _currentSession != null;

  /// Most recent shot from current session
  Shot? get lastShot => _currentSession?.lastShot;

  /// Last velocity in FPS (0 if no shots)
  double get lastVelocityFps => lastShot?.velocityFps ?? 0;

  /// Number of shots in current session
  int get shotCount => _currentSession?.shotCount ?? 0;

  /// Whether current session has statistics (2+ shots)
  bool get hasStatistics => _currentSession?.hasStatistics ?? false;

  // ============================================================
  // Getters - Statistics (from current session)
  // ============================================================

  double get averageFps => _currentSession?.averageFps ?? 0;
  double get averageMs => _currentSession?.averageMs ?? 0;
  double get extremeSpreadFps => _currentSession?.extremeSpreadFps ?? 0;
  double get standardDeviationFps => _currentSession?.standardDeviationFps ?? 0;
  double get minFps => _currentSession?.minFps ?? 0;
  double get maxFps => _currentSession?.maxFps ?? 0;

  // ============================================================
  // Getters - Preferences
  // ============================================================

  double get bulletWeightGrains => _bulletWeightGrains;
  double get bulletWeightGrams => _bulletWeightGrains * 0.0648;
  SessionSetup get setup => _setup;
  bool get useFps => _useFps;
  bool get useFtLbs => _useFtLbs;

  // ============================================================
  // Initialization
  // ============================================================

  /// Initialize state by loading saved sessions and preferences.
  Future<void> initialize() async {
    await Future.wait([
      _loadPreferences(),
      _loadSavedSessions(),
    ]);
  }

  /// Load preferences from SharedPreferences.
  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();

    _bulletWeightGrains = prefs.getDouble(_bulletWeightKey) ?? 18.0;
    _setup = SessionSetup(
      rifle: prefs.getString(_setupRifleKey),
      ammo: prefs.getString(_setupAmmoKey),
      lot: prefs.getString(_setupLotKey),
    );
    _useFps = prefs.getBool(_useFpsKey) ?? true;
    _useFtLbs = prefs.getBool(_useFtLbsKey) ?? true;
    _lastConnectedDeviceId = prefs.getString(_lastConnectedDeviceIdKey);

    // Try to restore current session if app was closed mid-session
    final currentSessionId = prefs.getString(_currentSessionIdKey);
    if (currentSessionId != null) {
      _currentSession = await SessionStorage.getSession(currentSessionId);
      if (_currentSession != null) {
        // Restore shot counter to avoid re-recording shots
        _lastShotCounter = -1; // Will sync on first broadcast
      }
    }

    notifyListeners();
  }

  /// Load all saved sessions from storage.
  Future<void> _loadSavedSessions() async {
    _savedSessions = await SessionStorage.loadAllSessions();
    notifyListeners();
  }

  // ============================================================
  // Session Management
  // ============================================================

  /// Start a new session.
  ///
  /// If there's an existing session with shots, it will be saved first.
  /// Returns true if successful, false if previous session save failed.
  Future<bool> startNewSession() async {
    // Auto-save current session if it has shots
    if (_currentSession != null && _currentSession!.shotCount > 0) {
      final saved = await SessionStorage.saveSession(_currentSession!);
      if (!saved) {
        // Failed to save current session - abort to prevent data loss
        debugPrint('Error: Failed to save current session, aborting new session');
        notifyListeners();
        return false;
      }
      await _loadSavedSessions();
    }

    // Create new session with unique ID
    final sessionId = DateTime.now().millisecondsSinceEpoch.toString();
    _currentSession = Session(
      id: sessionId,
      createdAt: DateTime.now(),
      bulletWeightGrains: _bulletWeightGrains,
      shots: [],
      setup: _setup,
    );

    // Reset shot counter for new session
    _lastShotCounter = -1;

    // Save current session ID for recovery
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_currentSessionIdKey, sessionId);

    notifyListeners();
    return true;
  }

  /// Clear current session without saving.
  Future<void> clearCurrentSession() async {
    _currentSession = null;
    _lastShotCounter = -1;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_currentSessionIdKey);

    notifyListeners();
  }

  /// Record a new shot with the given velocity.
  ///
  /// Called internally when a new shot is detected from device broadcasts.
  /// [previousCounter] is the counter value before this shot, used for revert on failure.
  /// Returns true if shot was successfully recorded and persisted.
  Future<bool> _recordShot(double velocityFps, int previousCounter) async {
    // Prevent concurrent recording (could happen with rapid broadcasts)
    if (_isRecordingShot) {
      debugPrint('Warning: Shot recording already in progress, skipping');
      // Revert counter so this shot can be retried
      _lastShotCounter = previousCounter;
      return false;
    }

    _isRecordingShot = true;
    try {
      if (_currentSession == null) {
        // Auto-start session on first shot
        await startNewSession();
      }

      // Add shot to session
      final previousSession = _currentSession;
      _currentSession = _currentSession!.addShot(velocityFps);

      // Auto-save session after each shot
      final saved = await SessionStorage.saveSession(_currentSession!);

      if (!saved) {
        // Persistence failed - revert session state AND counter
        debugPrint('Warning: Failed to persist shot, reverting state');
        _currentSession = previousSession;
        _lastShotCounter = previousCounter;
        notifyListeners(); // Notify to remove ghost shot from UI
        return false;
      }

      // Refresh saved sessions list so history page shows updates
      await _loadSavedSessions();

      notifyListeners();
      return true;
    } finally {
      _isRecordingShot = false;
    }
  }

  /// Record a shot manually (for demo/testing purposes).
  ///
  /// Unlike _recordShot which is called from BLE broadcasts,
  /// this method doesn't track shot counters.
  Future<bool> recordShot(double velocityFps) async {
    return _recordShot(velocityFps, -1);
  }

  /// Delete a saved session by ID, and its target photo if it has one.
  Future<void> deleteSession(String sessionId) async {
    // Storage, not the in-memory list: that can lag behind a save.
    final stored = await SessionStorage.getSession(sessionId);
    final images = {
      stored?.groupAnalysis?.imagePath,
      if (_currentSession?.id == sessionId)
        _currentSession!.groupAnalysis?.imagePath,
    };
    await SessionStorage.deleteSession(sessionId);
    // A deleted current session is re-saved by its next shot (existing
    // behaviour); it must not come back pointing at a deleted image.
    if (_currentSession?.id == sessionId) {
      _currentSession = _currentSession!.withGroupAnalysis(null);
    }
    for (final path in images) {
      await imageStore.delete(path);
    }
    await _loadSavedSessions();
  }

  /// Attach [analysis] to session [sessionId], replace its analysis, or
  /// (null) remove it. When the image changes or goes, the old file is
  /// deleted once the session is saved without it. Returns false if the
  /// session is unknown or could not be saved; nothing changes then.
  ///
  /// The current session is updated in memory first, as
  /// [_attachDownrange] does, so a shot persisted meanwhile carries the
  /// analysis rather than overwriting it.
  Future<bool> setGroupAnalysis(
      String sessionId, GroupAnalysis? analysis) async {
    final isCurrent = _currentSession?.id == sessionId;
    final base = isCurrent
        ? _currentSession
        : await SessionStorage.getSession(sessionId);
    if (base == null) return false;
    final oldImage = base.groupAnalysis?.imagePath;
    final updated = base.withGroupAnalysis(analysis);
    if (isCurrent) _currentSession = updated;
    if (!await SessionStorage.saveSession(updated)) {
      if (isCurrent && _currentSession?.id == sessionId) {
        _currentSession = _currentSession!.withGroupAnalysis(base.groupAnalysis);
      }
      notifyListeners();
      return false;
    }
    if (oldImage != null && oldImage != analysis?.imagePath) {
      await imageStore.delete(oldImage);
    }
    await _loadSavedSessions();
    return true;
  }

  /// Get a saved session by ID.
  Session? getSavedSession(String sessionId) {
    try {
      return _savedSessions.firstWhere((s) => s.id == sessionId);
    } catch (e) {
      return null;
    }
  }

  // ============================================================
  // Device Connection (via Broadcasts)
  // ============================================================

  /// Set scanning state.
  void setScanning(bool scanning) {
    _isScanning = scanning;
    notifyListeners();
  }

  /// Process a broadcast data packet from a scan result.
  ///
  /// This is called from the BLE scanning code when a valid chronograph
  /// broadcast is detected.
  ///
  /// [remoteId] - Bluetooth device ID
  /// [name] - Device name from advertisement
  /// [rssi] - Signal strength
  /// [broadcastData] - Parsed broadcast data
  void processBroadcast(
    String remoteId,
    String name,
    int rssi,
    BroadcastData broadcastData,
  ) {
    if (!broadcastData.isValid) return;

    // Check if this is a different device or device was lost
    final isDeviceChange = _lastDeviceId != null && _lastDeviceId != remoteId;
    final wasLost = _connectedDevice?.isLost ?? false;

    // Update connected device info
    _connectedDevice = ChronographDevice(
      remoteId: remoteId,
      name: name.isNotEmpty ? name : broadcastData.deviceName,
      deviceType: broadcastData.uuidVersion == 4
          ? ChronographDeviceType.pocketD1
          : ChronographDeviceType.pocketV2,
      rssi: rssi,
      batteryPercent: broadcastData.batteryPercent,
      signalStrength: broadcastData.signalStrength,
      firmwareVersion: broadcastData.firmwareVersion,
      lastSeen: DateTime.now(),
    );

    // Ensure device loss timer is running (creates once, checks every second)
    _ensureDeviceLossTimer();

    // Reset shot counter sync on device change or after device was lost
    // This prevents false shots when switching devices or after reconnection
    if (isDeviceChange || wasLost) {
      _lastShotCounter = -1;
    }
    _lastDeviceId = remoteId;

    // Detect new shot by shot counter change
    // Note: If no session exists, _recordShot will auto-start one
    final newCounter = broadcastData.shotCounter;
    if (_lastShotCounter >= 0 && broadcastData.velocityFps > 0) {
      final counterDelta = newCounter - _lastShotCounter;

      // Determine if this is a valid shot:
      // - counterDelta > 0: normal increment (1 or more shots)
      // - 16-bit counter wrap: previous counter near max AND new counter small
      // - Any other negative delta: device reset/reboot, skip recording
      //
      // Wrap detection: Only treat as wrap if previous counter was >= 65000
      // AND new counter is < 1000. This prevents ghost shots from device
      // reboots (e.g., 50000 -> 0 is a reset, not a wrap).
      //
      // Note: If counter jumps by >1, we record only 1 shot since we only
      // have velocity for the current broadcast. Missed shots are logged.
      final isWrap = _lastShotCounter >= 65000 && newCounter < 1000;
      final isValidShot = counterDelta > 0 || isWrap;

      if (isValidShot) {
        if (counterDelta > 1) {
          debugPrint('Warning: Shot counter jumped by $counterDelta, '
              'recording 1 shot (missing velocity for ${counterDelta - 1} shots)');
        }

        // Optimistically update counter IMMEDIATELY to prevent duplicate shots
        // from repeated advertisements while async save is in progress
        final previousCounter = _lastShotCounter;
        _lastShotCounter = newCounter;

        // Record shot async - will revert counter on failure
        _recordShot(broadcastData.velocityFps.toDouble(), previousCounter).catchError((error) {
          debugPrint('Error recording shot: $error');
          // Revert counter so next broadcast can retry
          _lastShotCounter = previousCounter;
          notifyListeners();
          return false; // Return value for catchError
        });

        // Notify with optimistic state (shot added, counter updated)
        notifyListeners();
        return;
      }
      // Small negative delta: device reset - just sync counter below
    }

    // Update shot counter (initial sync or device reset)
    _lastShotCounter = newCounter;

    notifyListeners();
  }

  /// Ensure the device loss timer is running. Called on each broadcast.
  void _ensureDeviceLossTimer() {
    // Clear lost timestamp - device is back
    _deviceLostAt = null;

    // Only create timer if not already running
    if (_deviceLossTimer == null || !_deviceLossTimer!.isActive) {
      _deviceLossTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _checkDeviceLoss(),
      );
    }
  }

  /// Check if device is lost and notify listeners.
  void _checkDeviceLoss() {
    final device = _connectedDevice;
    if (device == null) {
      _deviceLossTimer?.cancel();
      _deviceLossTimer = null;
      return;
    }

    // GATT chronographs aren't broadcast — between shots there are no
    // packets, so the broadcast-style 3 s lastSeen threshold would
    // constantly mis-fire. Use the platform GATT connection state as
    // the truth instead: while the link is up, refresh lastSeen and
    // clear any pending lost timestamp.
    if (_isGattConnected && !device.deviceType.isBroadcast) {
      _connectedDevice = device.update(lastSeen: DateTime.now());
      _deviceLostAt = null;
      return;
    }

    final isLost = device.isLost;

    // Track when device was first lost
    if (isLost && _deviceLostAt == null) {
      _deviceLostAt = DateTime.now();
    }

    // Notify listeners so UI updates
    if (isLost) {
      notifyListeners();
    }
  }

  /// Fallback display name for a GATT chronograph whose advertisement
  /// carried no usable name.
  static String _gattFallbackName(ChronographDeviceType type) {
    return type == ChronographDeviceType.trueBallistic
        ? 'FX True Ballistic'
        : 'FX Pocket Pro';
  }

  /// Update the GATT chronograph connection state. Call from HomePage
  /// when the client's connectionStateStream emits.
  ///
  /// When transitioning to [connected]=true, optional [remoteId] and
  /// [name] populate `_connectedDevice` immediately as a placeholder
  /// device of [deviceType], so the status bar reads "connected" before
  /// the first shot arrives. The device is later refined in
  /// [processGattVelocity] when shots actually fire.
  void setGattConnected(
    bool connected, {
    String? remoteId,
    String? name,
    ChronographDeviceType deviceType = ChronographDeviceType.pocketPro,
  }) {
    final deviceChanged =
        connected && remoteId != null && _connectedDevice?.remoteId != remoteId;
    if (_isGattConnected == connected && !deviceChanged) return;

    _isGattConnected = connected;

    if (connected) {
      if (remoteId != null && (deviceChanged || _connectedDevice == null)) {
        _connectedDevice = ChronographDevice(
          remoteId: remoteId,
          name: (name == null || name.isEmpty)
              ? _gattFallbackName(deviceType)
              : name,
          deviceType: deviceType,
          rssi: 0,
          batteryPercent: 0,
          signalStrength: null,
          lastSeen: DateTime.now(),
        );
        _lastDeviceId = remoteId;
        _lastShotCounter = -1;
      } else if (_connectedDevice != null &&
          !_connectedDevice!.deviceType.isBroadcast) {
        // Same device re-connected after an outage. The status bar
        // derives loss from lastSeen, which is stale by now — refresh it
        // so the notifyListeners below renders "connected", not "Lost".
        _connectedDevice = _connectedDevice!.update(lastSeen: DateTime.now());
      }
      _ensureDeviceLossTimer();
      _deviceLostAt = null;
    } else {
      // Link dropped — start the reconnect-timeout clock so the UI
      // can transition reconnecting → lost.
      _deviceLostAt ??= DateTime.now();
    }
    notifyListeners();
  }

  /// Refresh telemetry on the connected GATT chronograph once the
  /// client has read it (True Ballistic exposes battery and firmware
  /// as one-shot reads during connect; the Pocket Pro exposes neither).
  void updateGattDeviceInfo({int? batteryPercent, String? firmwareVersion}) {
    final device = _connectedDevice;
    if (device == null || device.deviceType.isBroadcast) return;
    if (batteryPercent == null && firmwareVersion == null) return;
    _connectedDevice = device.update(
      batteryPercent: batteryPercent,
      firmwareVersion: firmwareVersion,
    );
    notifyListeners();
  }

  /// Process a velocity reading from a GATT chronograph NOTIFY packet
  /// (Pocket Pro or True Ballistic).
  ///
  /// Each notify is exactly one shot (firmware emits per-shot), so
  /// unlike [processBroadcast] there's no shot-counter discipline —
  /// we just record the velocity directly.
  ///
  /// [bc] is stored with the shot when the packet carried one: the True
  /// Ballistic passes its fit with [dragModelId], the Pocket Pro its BC
  /// with [pocketProBcType]. A BC that fails [Shot.plausibleBc] (not
  /// finite, not positive, above 2.0, or zero at storage precision) is
  /// dropped together with its drag model.
  void processGattVelocity({
    required String remoteId,
    required String name,
    required double fps,
    ChronographDeviceType deviceType = ChronographDeviceType.pocketPro,
    int? batteryPercent,
    String? firmwareVersion,
    double? bc,
    int? dragModelId,
    int? pocketProBcType,
  }) {
    if (fps <= 0) return;
    final keptBc = Shot.plausibleBc(bc);
    final fit = keptBc == null
        ? null
        : (
            bc: keptBc,
            dragModelId: dragModelId,
            pocketProBcType: pocketProBcType,
          );

    final isDeviceChange = _lastDeviceId != null && _lastDeviceId != remoteId;

    _connectedDevice = ChronographDevice(
      remoteId: remoteId,
      name: name.isNotEmpty ? name : _gattFallbackName(deviceType),
      deviceType: deviceType,
      rssi: 0, // not exposed over GATT
      // Pocket Pro exposes no battery in VRS; True Ballistic reads it
      // once during connect.
      batteryPercent: batteryPercent ?? 0,
      signalStrength: null,
      firmwareVersion: firmwareVersion,
      lastSeen: DateTime.now(),
    );

    _ensureDeviceLossTimer();

    if (isDeviceChange) {
      _lastShotCounter = -1;
    }
    _lastDeviceId = remoteId;

    // One notify = one shot. Persist on a serial chain instead of
    // through _recordShot — the broadcast-style _isRecordingShot mutex
    // would silently drop rapid-fire shots since GATT notifies don't
    // repeat. Capture the session and the arrival time so a queued shot
    // can't be misfiled if the user starts a new session before it
    // persists, and so its timestamp reflects when it was fired rather
    // than when the storage write got its turn.
    final arrivalSession = _currentSession;
    final arrivalTime = DateTime.now();
    _gattShotChain = _gattShotChain.then(
        (_) => _persistGattShot(fps, arrivalSession, arrivalTime, fit));

    notifyListeners();
  }

  /// How long after a GATT shot its downrange string may arrive and still
  /// be attached to it. The True Ballistic sends the string right after
  /// the shot packet (upstream's protocol notes; observed on device
  /// replays, not yet on a live shot with a BC fit); anything later
  /// belongs to no shot we can name.
  static const downrangeAttachWindow = Duration(seconds: 2);

  /// Attach fitted downrange velocities from the True Ballistic's "3rd
  /// party interface" characteristic to the shot just recorded.
  ///
  /// The string carries no shot id, so it is matched on time and speed:
  /// the current session's last shot must have arrived within
  /// [downrangeAttachWindow] before it, have no downrange values yet, and
  /// have a muzzle velocity within max(2 fps, 0.5 %) of [muzzleFps] (the
  /// string's 0 m field, the fit's muzzle velocity; it differed from the
  /// Doppler peak by 0.2 to 0.3 fps over 4 readings on a real unit).
  /// Anything else is dropped
  /// rather than attached to the wrong shot. A string with neither
  /// downrange value, as sent after a failed fit or a replay from the
  /// device menu, stores nothing.
  ///
  /// This relies on the order `…1624` then `…162B`: documented upstream,
  /// and seen as the delivery order on 3 of 3 device replays, but not yet
  /// on a live shot with a BC fit (and delivery order is not proof of the
  /// firmware's timing). If a string ever arrived before its
  /// own shot packet, it would be checked against the previous shot; the
  /// velocity match is what keeps it from attaching there unless the two
  /// shots are within that tolerance of each other.
  void processGattDownrange({
    required double muzzleFps,
    double? velocity50mFps,
    double? velocity100mFps,
  }) {
    if (velocity50mFps == null && velocity100mFps == null) return;
    final arrivalTime = DateTime.now();
    // Queued on the same chain as shot persistence, so it runs after any
    // shot whose packet arrived before this string.
    _gattShotChain = _gattShotChain.then((_) => _attachDownrange(
          muzzleFps,
          velocity50mFps,
          velocity100mFps,
          arrivalTime,
        ));
  }

  Future<void> _attachDownrange(
    double muzzleFps,
    double? velocity50mFps,
    double? velocity100mFps,
    DateTime arrivalTime,
  ) async {
    try {
      final session = _currentSession;
      final last = session?.lastShot;
      if (session == null || last == null) return;
      final age = arrivalTime.difference(last.timestamp);
      if (age.isNegative || age > downrangeAttachWindow) return;
      if (last.velocity50mFps != null || last.velocity100mFps != null) {
        return;
      }
      // 0.5 % or 2 fps, whichever is larger: the fit and the Doppler peak
      // agreed to 0.2-0.3 fps over 4 readings on a real unit. Kept tight
      // because the string has no shot id and the order is observed only
      // on device replays, not yet on a live shot with a BC fit.
      final tolerance = max(2.0, last.velocityFps * 0.005);
      if ((last.velocityFps - muzzleFps).abs() > tolerance) return;

      final updated = session.copyWith(shots: [
        ...session.shots.sublist(0, session.shots.length - 1),
        last.withDownrange(
          velocity50mFps: velocity50mFps,
          velocity100mFps: velocity100mFps,
        ),
      ]);
      _currentSession = updated;
      if (!await SessionStorage.saveSession(updated)) {
        debugPrint('Warning: Failed to persist downrange velocities');
        if (identical(_currentSession, updated)) _currentSession = session;
        notifyListeners();
        return;
      }
      await _loadSavedSessions();
      notifyListeners();
    } catch (e) {
      debugPrint('Error attaching downrange velocities: $e');
    }
  }

  /// Persist one GATT chronograph shot. Called serially via
  /// [_gattShotChain] so concurrent notifies are queued, not dropped.
  ///
  /// [arrivalSession] is the session that was current when the shot's
  /// notification arrived. Normally it still is by the time this runs;
  /// if the user switched sessions while the shot sat in the queue, the
  /// shot is appended to the session it arrived under (already flushed
  /// to storage by [startNewSession]) instead of the new one.
  Future<void> _persistGattShot(
    double velocityFps,
    Session? arrivalSession,
    DateTime arrivalTime,
    _GattFit? fit,
  ) async {
    try {
      if (arrivalSession != null && _currentSession?.id != arrivalSession.id) {
        // Re-load the stored copy — an earlier queued shot may already
        // have appended to it, and this captured snapshot predates that.
        final stored = await SessionStorage.getSession(arrivalSession.id);
        final target = (stored ?? arrivalSession).addShot(
          velocityFps,
          timestamp: arrivalTime,
          bc: fit?.bc,
          dragModelId: fit?.dragModelId,
          pocketProBcType: fit?.pocketProBcType,
        );
        if (await SessionStorage.saveSession(target)) {
          await _loadSavedSessions();
          notifyListeners();
        } else {
          debugPrint('Warning: Failed to persist queued GATT shot');
        }
        return;
      }

      if (_currentSession == null) {
        await startNewSession();
      }
      final previousSession = _currentSession;
      _currentSession = _currentSession!.addShot(
        velocityFps,
        timestamp: arrivalTime,
        bc: fit?.bc,
        dragModelId: fit?.dragModelId,
        pocketProBcType: fit?.pocketProBcType,
      );
      final saved = await SessionStorage.saveSession(_currentSession!);
      if (!saved) {
        debugPrint('Warning: Failed to persist GATT chronograph shot');
        _currentSession = previousSession;
        notifyListeners();
        return;
      }
      await _loadSavedSessions();
      notifyListeners();
    } catch (e) {
      debugPrint('Error persisting GATT chronograph shot: $e');
    }
  }

  /// Disconnect from device (stop tracking broadcasts / GATT link).
  void disconnectDevice() {
    _isGattConnected = false;
    _deviceLossTimer?.cancel();
    _deviceLossTimer = null;
    _connectedDevice = null;
    _lastShotCounter = -1;
    _lastDeviceId = null;
    _deviceLostAt = null;
    notifyListeners();
  }

  /// Clean up resources. Call when AppState is no longer needed.
  @override
  void dispose() {
    _deviceLossTimer?.cancel();
    _deviceLossTimer = null;
    super.dispose();
  }

  /// Set last connected device ID (persisted for auto-reconnect).
  /// Pass null to clear the saved device ID.
  Future<void> setLastConnectedDeviceId(String? deviceId) async {
    _lastConnectedDeviceId = deviceId;
    final prefs = await SharedPreferences.getInstance();
    if (deviceId != null) {
      await prefs.setString(_lastConnectedDeviceIdKey, deviceId);
    } else {
      await prefs.remove(_lastConnectedDeviceIdKey);
    }
  }

  // ============================================================
  // Preference Methods
  // ============================================================

  /// Set bullet weight in grains.
  Future<void> setBulletWeight(double grains) async {
    _bulletWeightGrains = grains.clamp(1.0, 1000.0);

    // Update current session if one exists
    if (_currentSession != null) {
      _currentSession = _currentSession!.copyWith(
        bulletWeightGrains: _bulletWeightGrains,
      );
      await SessionStorage.saveSession(_currentSession!);
    }

    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_bulletWeightKey, _bulletWeightGrains);
  }

  /// Set the rifle, ammo and lot being shot: kept for new sessions until
  /// changed, and applied to the current session if there is one. Returns
  /// false if the current session could not be saved (the setup is still
  /// kept, and the session's next shot saves it).
  Future<bool> setSetup(SessionSetup setup) async {
    _setup = setup;
    var saved = true;
    final current = _currentSession;
    if (current != null) {
      // In memory first, as [setBulletWeight] does, so a shot persisted
      // meanwhile carries the new setup rather than overwriting it.
      _currentSession = current.copyWith(setup: setup);
      saved = await SessionStorage.saveSession(_currentSession!);
      if (saved) await _loadSavedSessions();
    }
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    Future<void> put(String key, String? value) => value == null
        ? prefs.remove(key)
        : prefs.setString(key, value);
    await put(_setupRifleKey, setup.rifle);
    await put(_setupAmmoKey, setup.ammo);
    await put(_setupLotKey, setup.lot);
    return saved;
  }

  /// Correct the setup recorded on session [sessionId]. For the current
  /// session this is [setSetup] (it is what is being shot now); for any
  /// other it changes that session only. Returns false if the session is
  /// unknown or could not be saved; nothing changes then.
  Future<bool> setSessionSetup(String sessionId, SessionSetup setup) async {
    if (_currentSession?.id == sessionId) return setSetup(setup);
    final stored = await SessionStorage.getSession(sessionId);
    if (stored == null) return false;
    final saved =
        await SessionStorage.saveSession(stored.copyWith(setup: setup));
    if (saved) await _loadSavedSessions();
    return saved;
  }

  /// Toggle velocity unit (FPS / m/s).
  Future<void> toggleVelocityUnit() async {
    _useFps = !_useFps;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_useFpsKey, _useFps);
  }

  /// Toggle energy unit (ft-lbs / Joules).
  Future<void> toggleEnergyUnit() async {
    _useFtLbs = !_useFtLbs;
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_useFtLbsKey, _useFtLbs);
  }

  // ============================================================
  // Formatting Helpers
  // ============================================================

  /// Format velocity for display based on current unit preference.
  /// Whole units in both fps and m/s, as before velocities became doubles.
  String formatVelocity(double fps) {
    if (_useFps) {
      return fps.toStringAsFixed(0);
    } else {
      return (fps * 0.3048).toStringAsFixed(0);
    }
  }

  /// Format average velocity for display.
  String formatAverageVelocity(double avgFps) {
    if (_useFps) {
      return avgFps.toStringAsFixed(0);
    } else {
      return (avgFps * 0.3048).toStringAsFixed(0);
    }
  }

  /// Format extreme spread for display.
  String formatExtremeSpread(double esFps) {
    if (_useFps) {
      return esFps.toStringAsFixed(0);
    } else {
      return (esFps * 0.3048).toStringAsFixed(0);
    }
  }

  /// Format standard deviation for display.
  String formatStandardDeviation(double sdFps) {
    if (_useFps) {
      return sdFps.toStringAsFixed(1);
    } else {
      return (sdFps * 0.3048).toStringAsFixed(1);
    }
  }

  /// Format energy for display based on current unit preference.
  String formatEnergy(double fps) {
    if (_useFtLbs) {
      final ftLbs = (_bulletWeightGrains * fps * fps) / 450240.0;
      return ftLbs.toStringAsFixed(1);
    } else {
      final grams = _bulletWeightGrains * 0.0648;
      final ms = fps * 0.3048;
      final joules = (grams * ms * ms) / 2000.0;
      return joules.toStringAsFixed(1);
    }
  }

  /// Get velocity unit label.
  String get velocityUnitLabel => _useFps ? 'fps' : 'm/s';

  /// Get energy unit label.
  String get energyUnitLabel => _useFtLbs ? 'ft-lbs' : 'J';
}

/// A GATT shot's BC fit, carried from [AppState.processGattVelocity] to
/// the persistence chain.
typedef _GattFit = ({double bc, int? dragModelId, int? pocketProBcType});
