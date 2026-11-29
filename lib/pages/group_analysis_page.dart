import 'dart:math';

import 'package:flutter/material.dart';

import '../ballistics/trajectory_solver.dart' show BallisticUnits;
import '../models/group_analysis.dart';
import '../theme/app_theme.dart';
import '../widgets/common/number_input_dialog.dart';
import '../widgets/group_analysis_card.dart' show GroupUnits;

/// The four steps, in the FX app's order.
enum _Step {
  aim(
      'AIM',
      'Tap the point you aimed at (optional). Rotate if the photo '
          'is sideways.'),
  scale(
      'SCALE',
      'Tap two points a known distance apart, such as grid '
          'lines or a ruler, then enter that distance.'),
  range(
      'RANGE',
      'Enter the distance to the target. Marker size only '
          'changes how impacts are drawn.'),
  impacts(
      'IMPACTS',
      'Tap the centre of each hole. Long-press a marker to '
          'remove it. Pinch to zoom.');

  const _Step(this.label, this.hint);
  final String label;
  final String hint;
}

/// Marker diameters offered, inches: common airgun and rimfire calibres.
const List<double> _markerCalibresIn = [
  0.177,
  0.20,
  0.22,
  0.25,
  0.30,
  0.357,
  0.45,
  0.50,
];

/// Mark a group on a target photo: aim point, two-point scale, range and
/// impacts, with the results updating as you go. Pops with the edited
/// [GroupAnalysis] on SAVE, or null if left without saving.
///
/// Every point is placed by a tap on the image (pinch-zoom for
/// precision) and stored in image pixels, so zoom and rotation never move
/// what was marked.
class GroupAnalysisPage extends StatefulWidget {
  final GroupAnalysis initial;
  final ImageProvider image;
  final GroupUnits units;
  final String? title;

  const GroupAnalysisPage({
    super.key,
    required this.initial,
    required this.image,
    required this.units,
    this.title,
  });

  @override
  State<GroupAnalysisPage> createState() => _GroupAnalysisPageState();
}

class _GroupAnalysisPageState extends State<GroupAnalysisPage> {
  late GroupAnalysis _a = widget.initial;
  _Step _step = _Step.aim;
  bool _dirty = false;
  final _zoom = TransformationController();

  /// Pointers down now, and the most down at once since the last time
  /// none were (see the Listener in [_target]).
  int _pointersDown = 0;
  int _maxPointers = 0;
  final _dialogController = TextEditingController();

  /// Screen pixels per view pixel at zoom 1; set on each layout.
  double _fit = 1;

  GroupUnits get _u => widget.units;

  @override
  void initState() {
    super.initState();
    // Opening an analysis that is already set up goes straight to the
    // impacts; a fresh photo starts at the beginning.
    if (_a.pixelsPerMetre != null && _a.rangeM != null) _step = _Step.impacts;
  }

  @override
  void dispose() {
    _zoom.dispose();
    _dialogController.dispose();
    super.dispose();
  }

  void _update(GroupAnalysis next) => setState(() {
        _a = next;
        _dirty = true;
      });

  // ------------------------------------------------------------ gestures

  void _onTap(Offset local) {
    final p = _a.fromView(_toView(local));
    switch (_step) {
      case _Step.aim:
        _update(_a.copyWith(aimPoint: p));
      case _Step.scale:
        final a = _a.scaleA, b = _a.scaleB;
        if (a == null) {
          _update(_a.copyWith(scaleA: p));
          return;
        }
        // With B unset the tap places B; with both set it moves the nearer
        // one. Either way it must stay clear of the point that stays put.
        final moveA = b != null && p.distanceTo(a) <= p.distanceTo(b);
        final other = moveA ? b : a;
        if (p.distanceTo(other) < GroupAnalysis.minScalePixels) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(
              content: Text('Too close to the other scale point. Use two '
                  'points far apart; zoom in to place them precisely.'),
            ));
          return;
        }
        _update(moveA ? _a.copyWith(scaleA: p) : _a.copyWith(scaleB: p));
      case _Step.range:
        break;
      case _Step.impacts:
        _update(_a.copyWith(impacts: [..._a.impacts, p]));
    }
  }

  void _onLongPress(Offset local) {
    if (_step != _Step.impacts || _a.impacts.isEmpty) return;
    final v = _toView(local);
    // 24 logical px on screen, whatever the zoom.
    final reach = 24 / (_fit * _zoomScale);
    var best = -1;
    var bestD = double.infinity;
    for (var i = 0; i < _a.impacts.length; i++) {
      final d = _a.toView(_a.impacts[i]).distanceTo(v);
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    if (best >= 0 && bestD <= reach) {
      _update(_a.copyWith(impacts: [..._a.impacts]..removeAt(best)));
    }
  }

  TargetPoint _toView(Offset local) {
    final x = (local.dx / _fit).clamp(0.0, _a.viewWidth.toDouble());
    final y = (local.dy / _fit).clamp(0.0, _a.viewHeight.toDouble());
    return TargetPoint(x, y);
  }

  double get _zoomScale => _zoom.value.getMaxScaleOnAxis();

  void _rotate(int by) {
    _zoom.value = Matrix4.identity();
    _update(_a.copyWith(quarterTurns: (_a.quarterTurns + by + 4) % 4));
  }

  // ------------------------------------------------------------- dialogs

  Future<double?> _number({
    required String title,
    required double? value,
    required String suffix,
    required double min,
    required double max,
  }) {
    _dialogController.text = value == null ? '' : _trim(value);
    return showDialog<double>(
      context: context,
      builder: (_) => NumberInputDialog(
        title: title,
        controller: _dialogController,
        suffix: suffix,
        minValue: min,
        maxValue: max,
      ),
    );
  }

  static String _trim(double v) {
    var s = v.toStringAsFixed(2);
    if (s.contains('.')) {
      while (s.endsWith('0')) {
        s = s.substring(0, s.length - 1);
      }
      if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Future<void> _editReference() async {
    final r = _a.referenceLengthM;
    final v = await _number(
      title: 'Distance between points',
      value: r == null ? null : _u.lengthFromM(r),
      suffix: _u.lengthLabel,
      min: _roundUp(_u.lengthFromM(GroupAnalysis.minReferenceM)),
      max: _roundDown(_u.lengthFromM(GroupAnalysis.maxReferenceM)),
    );
    if (v != null && mounted) {
      _update(_a.copyWith(referenceLengthM: _u.lengthToM(v)));
    }
  }

  Future<void> _editRange() async {
    final r = _a.rangeM;
    final v = await _number(
      title: 'Distance to target',
      value: r == null ? null : _u.rangeFromM(r),
      suffix: _u.rangeLabel,
      min: _roundUp(_u.rangeFromM(GroupAnalysis.minRangeM)),
      max: _roundDown(_u.rangeFromM(GroupAnalysis.maxRangeM)),
    );
    if (v != null && mounted) _update(_a.copyWith(rangeM: _u.rangeToM(v)));
  }

  static double _roundUp(double v) => (v * 10).ceil() / 10;
  static double _roundDown(double v) => (v * 10).floor() / 10;

  Future<void> _pickMarker() async {
    final picked = await showDialog<double>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Impact marker size'),
        children: [
          for (final c in _markerCalibresIn)
            SimpleDialogOption(
              onPressed: () =>
                  Navigator.pop(context, c * BallisticUnits.metresPerInch),
              child: Text(_calibre(c)),
            ),
        ],
      ),
    );
    if (picked != null && mounted) {
      _update(_a.copyWith(markerDiameterM: picked));
    }
  }

  static String _calibre(double inches) {
    final s = inches.toStringAsFixed(3);
    var t = s.substring(1); // ".177"
    while (t.endsWith('0') && t.length > 3) {
      t = t.substring(0, t.length - 1);
    }
    return t;
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.surface,
        title: const Text(
          'Discard changes?',
          style: TextStyle(color: AppColors.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'Discard',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.pop(context);
  }

  // --------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        // The number dialogs bring up the keyboard; the dialog moves out of
        // its way by itself, and shrinking the page under it would only
        // squeeze the photo to nothing and overflow the controls.
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: Column(
            children: [
              _topNav(),
              _stepTabs(),
              Expanded(child: _target()),
              _stats(),
              _controls(),
              _navRow(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topNav() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.close, color: AppColors.textPrimary),
            onPressed: () => Navigator.maybePop(context),
          ),
          Expanded(
            child: Column(
              children: [
                const Text(
                  'GROUP ANALYSIS',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textTertiary,
                    letterSpacing: 1.4,
                  ),
                ),
                Text(
                  widget.title ?? '',
                  style: const TextStyle(
                    fontFamily: AppFonts.numerals,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    height: 1.1,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _stepTabs() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          for (final s in _Step.values)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => setState(() => _step = s),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    decoration: BoxDecoration(
                      color: s == _step
                          ? AppColors.accentBand
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: s == _step
                            ? AppColors.accentLine
                            : AppColors.border,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '${s.index + 1} ${s.label}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: s == _step
                            ? AppColors.accent
                            : AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _target() {
    return LayoutBuilder(builder: (context, c) {
      final vw = _a.viewWidth.toDouble();
      final vh = _a.viewHeight.toDouble();
      _fit = min(c.maxWidth / vw, c.maxHeight / vh);
      // Counts fingers over the whole target area. A stationary
      // two-finger tap (a pinch that never moved) can still end in a tap
      // on the image; with more than one pointer down it must not place
      // a point.
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) {
          if (_pointersDown == 0) _maxPointers = 0;
          _pointersDown++;
          _maxPointers = max(_maxPointers, _pointersDown);
        },
        onPointerUp: (_) => _pointersDown = max(0, _pointersDown - 1),
        onPointerCancel: (_) => _pointersDown = max(0, _pointersDown - 1),
        child: ClipRect(
          child: InteractiveViewer(
            transformationController: _zoom,
            minScale: 1,
            maxScale: 16,
            child: Center(
              child: SizedBox(
                width: vw * _fit,
                height: vh * _fit,
                child: GestureDetector(
                  key: const Key('group-target'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) {
                    if (_maxPointers <= 1) _onTap(d.localPosition);
                  },
                  onLongPressStart: (d) {
                    if (_maxPointers <= 1) _onLongPress(d.localPosition);
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      RotatedBox(
                        quarterTurns: _a.quarterTurns,
                        child: Image(
                          image: widget.image,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                          errorBuilder: (context, error, stack) => const Center(
                            child: Text(
                              'Image unavailable',
                              style: TextStyle(color: AppColors.textTertiary),
                            ),
                          ),
                        ),
                      ),
                      AnimatedBuilder(
                        animation: _zoom,
                        builder: (context, _) => CustomPaint(
                          painter: _OverlayPainter(
                            analysis: _a,
                            fit: _fit,
                            zoom: _zoomScale,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _stats() {
    final r = _a.result;
    final u = _u;
    String offset(double? m, ScopeCorrection? c) {
      if (m == null) return '—';
      final v = r.rangeM == null
          ? '${u.length(m)} ${u.lengthLabel}'
          : '${u.angle(r, m)} ${u.angleLabel}';
      final shown = r.rangeM == null ? u.length(m) : u.angle(r, m);
      return c == null || GroupUnits.readsAsZero(shown) ? v : '$v ${c.label}';
    }

    Widget cell(String label, String value) => Expanded(
          child: Column(
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 8,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textTertiary,
                  letterSpacing: 1.1,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontFamily: AppFonts.mono,
                  fontSize: 11,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
        );

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          cell('SHOTS', '${r.shots}'),
          cell(
              'GROUP',
              r.extremeSpreadM == null
                  ? '—'
                  : '${u.length(r.extremeSpreadM)} ${u.lengthLabel}'),
          cell(
              'MEAN RAD',
              r.meanRadiusM == null
                  ? '—'
                  : '${u.length(r.meanRadiusM)} ${u.lengthLabel}'),
          cell('ELEV', offset(r.elevationM, r.elevationCorrection)),
          cell('WIND', offset(r.windageM, r.windageCorrection)),
        ],
      ),
    );
  }

  Widget _controls() {
    final buttons = switch (_step) {
      _Step.aim => [
          _button(Icons.rotate_left, 'ROTATE', () => _rotate(-1)),
          _button(Icons.rotate_right, 'ROTATE', () => _rotate(1)),
          _button(
              Icons.close,
              'CLEAR AIM',
              _a.aimPoint == null
                  ? null
                  : () => _update(_a.copyWith(clearAim: true))),
        ],
      _Step.scale => [
          _button(
            Icons.straighten,
            _a.referenceLengthM == null
                ? 'SET LENGTH'
                : '${_trim(_u.lengthFromM(_a.referenceLengthM!))} '
                    '${_u.lengthLabel}',
            _editReference,
            key: const Key('group-reference'),
          ),
          _button(
              Icons.restart_alt,
              'RESET POINTS',
              _a.scaleA == null
                  ? null
                  : () => _update(_a.copyWith(clearScale: true))),
        ],
      _Step.range => [
          _button(
            Icons.social_distance,
            _a.rangeM == null
                ? 'SET RANGE'
                : '${_u.range(_a.rangeM)} ${_u.rangeLabel}',
            _editRange,
            key: const Key('group-range'),
          ),
          _button(
            Icons.radio_button_unchecked,
            _a.markerDiameterM == null
                ? 'MARKER'
                : _calibre(_a.markerDiameterM! / BallisticUnits.metresPerInch),
            _pickMarker,
          ),
        ],
      _Step.impacts => [
          _button(
              Icons.undo,
              'UNDO',
              _a.impacts.isEmpty
                  ? null
                  : () => _update(_a.copyWith(
                      impacts: _a.impacts.sublist(0, _a.impacts.length - 1)))),
          _button(
              Icons.clear_all,
              'CLEAR',
              _a.impacts.isEmpty
                  ? null
                  : () => _update(_a.copyWith(impacts: const []))),
        ],
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _step.hint,
            style:
                const TextStyle(fontSize: 11, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (var i = 0; i < buttons.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                Expanded(child: buttons[i]),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _button(IconData icon, String label, VoidCallback? onPressed,
      {Key? key}) {
    return OutlinedButton.icon(
      key: key,
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  Widget _navRow() {
    final last = _step == _Step.impacts;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _step.index == 0
                  ? null
                  : () => setState(() => _step = _Step.values[_step.index - 1]),
              child: const Text('BACK'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ElevatedButton(
              onPressed: last
                  ? () => Navigator.pop(context, _a)
                  : () => setState(() => _step = _Step.values[_step.index + 1]),
              child: Text(last ? 'SAVE' : 'NEXT'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Aim point, scale line and impacts over the photo. Marks keep a fixed
/// size on screen whatever the zoom, except impacts drawn at a chosen
/// calibre, which scale with the photo like the holes they cover.
class _OverlayPainter extends CustomPainter {
  final GroupAnalysis analysis;
  final double fit;
  final double zoom;

  _OverlayPainter({
    required this.analysis,
    required this.fit,
    required this.zoom,
  });

  Offset _screen(TargetPoint p) {
    final v = analysis.toView(p);
    return Offset(v.x * fit, v.y * fit);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final k = 1 / zoom; // logical px at the current zoom
    final a = analysis;

    // Scale line.
    final sa = a.scaleA, sb = a.scaleB;
    final scalePaint = Paint()
      ..color = AppColors.info
      ..strokeWidth = 2 * k
      ..style = PaintingStyle.stroke;
    if (sa != null && sb != null) {
      canvas.drawLine(_screen(sa), _screen(sb), scalePaint);
    }
    for (final (p, label) in [(sa, 'A'), (sb, 'B')]) {
      if (p == null) continue;
      final o = _screen(p);
      canvas.drawRect(Rect.fromCenter(center: o, width: 10 * k, height: 10 * k),
          scalePaint);
      _label(canvas, label, o + Offset(8 * k, -18 * k), AppColors.info, k);
    }

    // Impacts.
    final ppm = a.pixelsPerMetre;
    final marker = a.markerDiameterM;
    final radius = ppm != null && marker != null
        ? max(marker * ppm * fit / 2, 3 * k)
        : 7 * k;
    final fill = Paint()..color = AppColors.accent.withValues(alpha: 0.35);
    final ring = Paint()
      ..color = AppColors.accent
      ..strokeWidth = 1.5 * k
      ..style = PaintingStyle.stroke;
    for (final p in a.impacts) {
      final o = _screen(p);
      canvas.drawCircle(o, radius, fill);
      canvas.drawCircle(o, radius, ring);
    }

    // Group centre.
    if (a.impacts.length >= 2) {
      final c = GroupGeometry.centroid(a.impacts)!;
      final o = _screen(c);
      final p = Paint()
        ..color = AppColors.good
        ..strokeWidth = 2 * k;
      canvas.drawLine(o - Offset(6 * k, 6 * k), o + Offset(6 * k, 6 * k), p);
      canvas.drawLine(o - Offset(6 * k, -6 * k), o + Offset(6 * k, -6 * k), p);
    }

    // Aim point.
    final aim = a.aimPoint;
    if (aim != null) {
      final o = _screen(aim);
      final p = Paint()
        ..color = AppColors.danger
        ..strokeWidth = 1.5 * k
        ..style = PaintingStyle.stroke;
      canvas.drawCircle(o, 12 * k, p);
      canvas.drawLine(o - Offset(20 * k, 0), o + Offset(20 * k, 0), p);
      canvas.drawLine(o - Offset(0, 20 * k), o + Offset(0, 20 * k), p);
    }
  }

  void _label(Canvas canvas, String text, Offset at, Color color, double k) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
            color: color, fontSize: 12 * k, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(_OverlayPainter old) =>
      old.analysis != analysis || old.fit != fit || old.zoom != zoom;
}
