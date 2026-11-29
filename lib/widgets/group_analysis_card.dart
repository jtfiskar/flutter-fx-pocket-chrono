import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ballistics/trajectory_solver.dart' show BallisticUnits;
import '../models/group_analysis.dart';
import '../models/session.dart';
import '../pages/group_analysis_page.dart';
import '../providers/app_state.dart';
import '../services/target_image_store.dart';
import '../theme/app_theme.dart';

/// Display units for group analysis, following the app's velocity unit:
/// fps → inches, yards and MOA first; m/s → millimetres, metres and mil
/// first. Both angles are always shown, as in the FX app's summary.
class GroupUnits {
  final bool imperial;
  const GroupUnits({required this.imperial});

  String get lengthLabel => imperial ? 'in' : 'mm';
  String get rangeLabel => imperial ? 'yd' : 'm';

  double lengthFromM(double m) =>
      imperial ? m / BallisticUnits.metresPerInch : m * 1000;
  double lengthToM(double v) =>
      imperial ? v * BallisticUnits.metresPerInch : v / 1000;
  double rangeFromM(double m) =>
      imperial ? m / BallisticUnits.metresPerYard : m;
  double rangeToM(double v) => imperial ? v * BallisticUnits.metresPerYard : v;

  /// Inches to 0.01, millimetres to 0.1; "—" when unknown.
  String length(double? m) {
    if (m == null) return '—';
    return lengthFromM(m).abs().toStringAsFixed(imperial ? 2 : 1);
  }

  /// Whole yards / metres, or one decimal when fractional.
  String range(double? m) {
    if (m == null) return '—';
    return _trim(rangeFromM(m).toStringAsFixed(1));
  }

  /// Primary angle (MOA or mil) of [lengthM] at the result's range,
  /// unsigned; MOA to 0.1, mil to 0.01.
  String angle(GroupResult r, double? lengthM) => _angle(r, lengthM, imperial);

  /// The other angle.
  String altAngle(GroupResult r, double? lengthM) =>
      _angle(r, lengthM, !imperial);

  String get angleLabel => imperial ? 'MOA' : 'MIL';
  String get altAngleLabel => imperial ? 'MIL' : 'MOA';

  static String _angle(GroupResult r, double? lengthM, bool moa) {
    final v = moa ? r.moa(lengthM) : r.mrad(lengthM);
    if (v == null) return '—';
    return v.abs().toStringAsFixed(moa ? 1 : 2);
  }

  /// True when a formatted value reads as zero ("0.0", "0.00"): a
  /// correction label next to it would point at noise.
  static bool readsAsZero(String formatted) => double.tryParse(formatted) == 0;

  static String _trim(String s) =>
      s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
}

/// Group analysis block on the session detail page: an entry tile to
/// attach a target photo, or the results with edit / replace / remove.
class GroupAnalysisSection extends StatelessWidget {
  final Session session;
  final AppState appState;
  final PickTargetImage pickImage;

  const GroupAnalysisSection({
    super.key,
    required this.session,
    required this.appState,
    required this.pickImage,
  });

  GroupUnits get _units => GroupUnits(imperial: appState.useFps);

  @override
  Widget build(BuildContext context) {
    final analysis = session.groupAnalysis;
    return analysis == null ? _entry(context) : _results(context, analysis);
  }

  Widget _entry(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.center_focus_strong,
                  size: 18, color: AppColors.accent),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'GROUP ANALYSIS',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: 1.4,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Measure the group on a photo of the target',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _sourceButtons(context),
        ],
      ),
    );
  }

  Widget _sourceButtons(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => _attach(context, TargetImageSource.gallery),
            icon: const Icon(Icons.photo_library_outlined, size: 16),
            label: const Text('PHOTOS'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => _attach(context, TargetImageSource.camera),
            icon: const Icon(Icons.photo_camera_outlined, size: 16),
            label: const Text('CAMERA'),
          ),
        ),
      ],
    );
  }

  Widget _results(BuildContext context, GroupAnalysis analysis) {
    final r = analysis.result;
    final u = _units;
    final scaled = analysis.pixelsPerMetre != null;
    final hasAim = analysis.aimPoint != null;
    final meta = r.rangeM == null
        ? 'range not set'
        : '@ ${u.range(r.rangeM)} ${u.rangeLabel}';

    final rows = <Widget>[
      _row([
        _cell('SHOTS', '${r.shots}', ''),
        _cell('GROUP', u.length(r.extremeSpreadM), u.lengthLabel,
            accent: AppColors.accentSoft,
            sub: r.extremeSpreadM == null || r.rangeM == null
                ? null
                : '${u.angle(r, r.extremeSpreadM)} ${u.angleLabel}'
                    ' · ${u.altAngle(r, r.extremeSpreadM)} ${u.altAngleLabel}'),
        _cell('MEAN RADIUS', u.length(r.meanRadiusM), u.lengthLabel,
            accent: AppColors.good),
      ]),
      _divider(),
      _row([
        _cell('WIDTH', u.length(r.widthM), u.lengthLabel),
        _cell('HEIGHT', u.length(r.heightM), u.lengthLabel),
      ]),
    ];
    if (hasAim && scaled && r.shots > 0) {
      rows
        ..add(_divider())
        ..add(_row([
          _offsetCell('ELEVATION', r, r.elevationM, r.elevationCorrection),
          _offsetCell('WINDAGE', r, r.windageM, r.windageCorrection),
        ]));
    }

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
            child: Row(
              children: [
                const Text(
                  'GROUP ANALYSIS',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    letterSpacing: 1.4,
                  ),
                ),
                const Spacer(),
                Text(
                  meta,
                  style: const TextStyle(
                    fontFamily: AppFonts.mono,
                    fontSize: 10,
                    color: AppColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          if (!scaled)
            const Padding(
              padding: EdgeInsets.fromLTRB(14, 8, 14, 0),
              child: Text(
                'Set the scale to measure the group.',
                style: TextStyle(fontSize: 11, color: AppColors.warn),
              ),
            ),
          ...rows,
          Container(height: 1, color: AppColors.border),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: () => _edit(context, analysis),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('EDIT'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _chooseReplacement(context),
                    icon: const Icon(Icons.swap_horiz, size: 16),
                    label: const Text('REPLACE'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _remove(context),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.danger,
                    ),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('REMOVE'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _offsetCell(
    String label,
    GroupResult r,
    double? m,
    ScopeCorrection? correction,
  ) {
    final u = _units;
    final hasRange = r.rangeM != null;
    final shown = hasRange ? u.angle(r, m) : u.length(m);
    final sub = [
      if (hasRange) '${u.altAngle(r, m)} ${u.altAngleLabel}',
      '${u.length(m)} ${u.lengthLabel}',
      if (correction != null && !GroupUnits.readsAsZero(shown))
        'SCOPE ${correction.label}',
    ].join(' · ');
    return _cell(
      label,
      shown,
      hasRange ? u.angleLabel : u.lengthLabel,
      sub: sub,
    );
  }

  Widget _row(List<Widget> cells) {
    final children = <Widget>[];
    for (var i = 0; i < cells.length; i++) {
      if (i > 0) children.add(Container(width: 1, color: AppColors.border));
      children.add(Expanded(child: cells[i]));
    }
    return IntrinsicHeight(child: Row(children: children));
  }

  Widget _divider() => Container(height: 1, color: AppColors.border);

  Widget _cell(String label, String value, String unit,
      {Color? accent, String? sub}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: AppColors.textTertiary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          // Shrinks rather than overflows on a narrow phone.
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontFamily: AppFonts.numerals,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: accent ?? AppColors.textPrimary,
                    height: 1.0,
                  ),
                ),
                if (unit.isNotEmpty) ...[
                  const SizedBox(width: 3),
                  Text(
                    unit,
                    style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (sub != null) ...[
            const SizedBox(height: 4),
            Text(
              sub,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: AppFonts.mono,
                fontSize: 9,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- flows

  Future<void> _chooseReplacement(BuildContext context) async {
    final source = await showDialog<TargetImageSource>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Replace photo'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'The impacts, scale and aim point marked on the current '
              'photo are discarded.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, TargetImageSource.gallery),
            child: const Text('Choose from photos'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, TargetImageSource.camera),
            child: const Text('Take a photo'),
          ),
        ],
      ),
    );
    if (source != null && context.mounted) {
      await _attach(context, source);
    }
  }

  /// Pick a photo, copy it into the store and open the wizard on it.
  /// Nothing is saved unless the wizard is saved: on cancel or failure
  /// the copied file is deleted and any existing analysis is untouched.
  Future<void> _attach(BuildContext context, TargetImageSource source) async {
    final store = appState.imageStore;
    final String? picked;
    try {
      picked = await pickImage(source);
    } on PlatformException catch (e) {
      if (context.mounted) _snack(context, _pickerError(e, source));
      return;
    } catch (e) {
      if (context.mounted) _snack(context, 'Could not open the photo picker.');
      return;
    }
    if (picked == null) return;

    final StoredTargetImage stored;
    try {
      stored = await store.import(picked, session.id);
    } catch (e) {
      if (context.mounted) _snack(context, 'Could not read that image.');
      return;
    } finally {
      // The store has its own copy now (or the import failed).
      await store.discardPickerOutput(picked);
    }
    if (!context.mounted) {
      await store.delete(stored.relativePath);
      return;
    }
    final previous = session.groupAnalysis;
    final fresh = GroupAnalysis(
      imagePath: stored.relativePath,
      imageWidth: stored.width,
      imageHeight: stored.height,
      // Not tied to the photo, so worth keeping across a replacement.
      rangeM: previous?.rangeM,
      markerDiameterM: previous?.markerDiameterM,
    );
    final saved = await _openWizard(context, fresh);
    if (saved == null || !await appState.setGroupAnalysis(session.id, saved)) {
      await store.delete(stored.relativePath);
      if (saved != null && context.mounted) {
        _snack(context, 'Could not save the group analysis.');
      }
    }
  }

  Future<void> _edit(BuildContext context, GroupAnalysis analysis) async {
    final saved = await _openWizard(context, analysis);
    if (saved == null) return;
    if (!await appState.setGroupAnalysis(session.id, saved) &&
        context.mounted) {
      _snack(context, 'Could not save the group analysis.');
    }
  }

  /// A sentence for the user, not an exception dump.
  static String _pickerError(PlatformException e, TargetImageSource source) {
    switch (e.code) {
      case 'already_active':
        return 'The photo picker is already open.';
      case 'camera_access_denied':
        return 'Camera access is turned off for this app.';
      case 'photo_access_denied':
        return 'Photo access is turned off for this app.';
      case 'no_available_camera':
        return 'No camera is available.';
      default:
        return source == TargetImageSource.camera
            ? 'Could not open the camera.'
            : 'Could not open the photo picker.';
    }
  }

  /// Null if the image cannot be opened (the caller then cleans up).
  Future<GroupAnalysis?> _openWizard(
      BuildContext context, GroupAnalysis analysis) async {
    final ImageProvider image;
    try {
      image = await appState.imageStore.image(analysis.imagePath);
    } catch (e) {
      if (context.mounted) _snack(context, 'Could not open the photo.');
      return null;
    }
    if (!context.mounted) return null;
    return Navigator.push<GroupAnalysis>(
      context,
      MaterialPageRoute(
        builder: (_) => GroupAnalysisPage(
          initial: analysis,
          image: image,
          units: _units,
          title: session.displayTitle,
        ),
      ),
    );
  }

  Future<void> _remove(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text(
          'Remove photo?',
          style: TextStyle(color: AppColors.textPrimary),
        ),
        content: const Text(
          'The target photo and its group analysis are deleted.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Remove',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!await appState.setGroupAnalysis(session.id, null) && context.mounted) {
      _snack(context, 'Could not remove the photo.');
    }
  }

  void _snack(BuildContext context, String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}
