import 'package:flutter/material.dart';

import '../ballistics/drag_tables.dart';
import '../ballistics/trajectory_solver.dart';
import '../models/ballistics_presets.dart';
import '../models/ballistics_settings.dart';
import '../models/drag_model.dart';
import '../services/ballistics_settings_store.dart';
import '../theme/app_theme.dart';
import '../widgets/common/number_input_dialog.dart';

/// Trajectory (dope) table built from a session's average velocity.
///
/// Takes plain values rather than a `Session` so it does not care how
/// sessions store shots. [initialBc] / [initialDragModel] let a caller
/// prefill the BC the chronograph measured (the session's `BallisticHint`),
/// with [prefillShotCount] saying how many shots it is the mean of. A
/// prefill is session-scoped: shown and solved with, never saved unless
/// the user edits that field. When null the user's saved values are used.
class BallisticsTablePage extends StatefulWidget {
  final double muzzleVelocityFps;
  final double bulletWeightGrains;
  final String title;
  final bool useFps;
  final bool useFtLbs;
  final double? initialBc;
  final DragModel? initialDragModel;
  final int? prefillShotCount;

  const BallisticsTablePage({
    super.key,
    required this.muzzleVelocityFps,
    required this.bulletWeightGrains,
    required this.title,
    required this.useFps,
    required this.useFtLbs,
    this.initialBc,
    this.initialDragModel,
    this.prefillShotCount,
  });

  @override
  State<BallisticsTablePage> createState() => _BallisticsTablePageState();
}

class _BallisticsTablePageState extends State<BallisticsTablePage> {
  static const double _rowHeight = 30;

  /// What is saved: the user's own choices only.
  BallisticsSettings? _settings;

  /// Session-scoped prefill (e.g. the chronograph's measured BC). Shown and
  /// solved with, but never saved unless the user edits that field.
  late double? _bcOverride =
      (widget.initialBc ?? 0) > 0 ? widget.initialBc : null;
  late DragModel? _modelOverride = widget.initialDragModel;

  late double _mvFps = widget.muzzleVelocityFps;

  /// Projectile weight for this visit, grains. Starts at the session's and
  /// can be edited for what-ifs; never saved. It matters for drag only in
  /// constant-Cd mode (otherwise only for energy).
  late double _weightGr = widget.bulletWeightGrains;

  /// Shared by every number dialog. Owned by the page, not by each dialog
  /// call: the dialog still reads it during its exit animation, after
  /// `showDialog` has returned.
  final TextEditingController _dialogController = TextEditingController();

  TrajectoryTable? _table;
  String? _error;

  /// Quick readouts at the zero range: drift per unit of crosswind and the
  /// impact shift for a unit drop in muzzle velocity. Null when unsolvable.
  _Readout? _readout;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _dialogController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final s = await BallisticsSettingsStore.load(
      defaultUnit: widget.useFps ? RangeUnit.yards : RangeUnit.metres,
    );
    if (!mounted) return;
    setState(() {
      _settings = s;
      _recompute();
    });
  }

  /// Session-only choice to solve with the chronograph's BC even though the
  /// user saved constant-Cd mode ("Use session BC"). Never saved.
  bool _preferPrefill = false;

  bool get _hasPrefill => _bcOverride != null || _modelOverride != null;

  /// Whether the session prefill is what the table is solved with. A saved
  /// constant-Cd mode (e.g. the 10 m air-pistol preset) wins over a
  /// chronograph BC unless the user picks "Use session BC" for this visit.
  bool get _prefillInUse =>
      _hasPrefill && (!_settings!.useConstantCd || _preferPrefill);

  /// Saved settings with the session prefill laid over them when it is in
  /// use. A prefill is a BC against a drag model, so it then also switches
  /// off constant-Cd mode.
  BallisticsSettings get _view {
    if (!_prefillInUse) return _settings!;
    return _settings!.copyWith(
      bc: _bcOverride,
      dragModel: _modelOverride,
      useConstantCd: false,
    );
  }

  /// Apply [change] to the saved settings and persist them. Editing BC or
  /// drag model ([clearBc] / [clearModel]) replaces that prefill, so the
  /// user's value is what gets saved and shown.
  void _update(
    BallisticsSettings Function(BallisticsSettings saved) change, {
    bool clearBc = false,
    bool clearModel = false,
  }) {
    final next = change(_settings!);
    setState(() {
      _settings = next;
      if (clearBc) _bcOverride = null;
      if (clearModel) _modelOverride = null;
      _recompute();
    });
    BallisticsSettingsStore.save(next);
  }

  /// Session (or edited) muzzle velocity, m/s, before any ammo-temperature
  /// correction.
  double get _measuredMvMs => _mvFps * BallisticUnits.metresPerFoot;

  TrajectoryInput _input(BallisticsSettings s,
      {double? muzzleVelocityMs, double? crosswindMs}) {
    return TrajectoryInput(
      muzzleVelocityMs:
          muzzleVelocityMs ?? s.adjustedMuzzleVelocity(_measuredMvMs),
      bc: s.bc,
      dragModel: s.dragModel,
      constantCd: s.useConstantCd ? s.constantCd : null,
      caliberM: s.useConstantCd ? s.caliberM : null,
      bulletWeightGrains: _weightGr,
      sightHeightM: s.sightHeightM,
      zeroRangeM: s.zeroRangeM,
      crosswindMs: crosswindMs ?? s.windMs,
      atmosphere: s.atmosphere,
    );
  }

  void _recompute() {
    final s = _view;
    try {
      final solver = TrajectorySolver(_input(s));
      _table = solver.table(
        stepM: s.step * s.rangeUnit.lengthM,
        maxRangeM: s.maxRangeM,
      );
      _error = null;
      _readout = _computeReadout(s, solver);
    } on BallisticsException catch (e) {
      _table = null;
      _error = e.message;
      _readout = null;
    }
  }

  /// Drift at the zero range for one unit of full-value crosswind (1 m/s,
  /// or 1 mph in yards mode), and how far the impact at the zero range
  /// moves when muzzle velocity is one unit (1 m/s or 1 fps, following the
  /// app's velocity setting) lower with the sights unchanged: the bore
  /// angle that zeroes the slower load, minus this one, times the range.
  _Readout? _computeReadout(BallisticsSettings s, TrajectorySolver solver) {
    try {
      final zero = s.zeroRangeM;
      final windUnitMs = s.imperial ? BallisticUnits.msPerMph : 1.0;
      final drift = TrajectorySolver(_input(s, crosswindMs: windUnitMs))
          .solveAt([zero]).rows;
      final mv = s.adjustedMuzzleVelocity(_measuredMvMs);
      final mvUnitMs = widget.useFps ? BallisticUnits.metresPerFoot : 1.0;
      if (drift.isEmpty || mv - mvUnitMs <= 0) return null;
      final slower =
          TrajectorySolver(_input(s, muzzleVelocityMs: mv - mvUnitMs));
      final shiftM = -(slower.launchAngleRad - solver.launchAngleRad) * zero;
      return _Readout(
        rangeM: zero,
        driftPerWindUnitM: drift.first.windageM,
        shiftPerMvUnitM: shiftM,
      );
    } on BallisticsException {
      return null;
    }
  }

  bool get _imperial => _settings!.rangeUnit == RangeUnit.yards;

  @override
  Widget build(BuildContext context) {
    final s = _settings;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            _topNav(context),
            Expanded(
              child: s == null
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.accent,
                      ),
                    )
                  : _body(_view),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topNav(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: AppColors.textPrimary),
            onPressed: () => Navigator.pop(context),
          ),
          Expanded(
            child: Column(
              children: [
                const Text(
                  'BALLISTICS TABLE',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textTertiary,
                    letterSpacing: 1.4,
                  ),
                ),
                Text(
                  widget.title,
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
          // Balances the back button so the title stays centred.
          const SizedBox(width: 48),
        ],
      ),
    );
  }

  Widget _body(BallisticsSettings s) {
    final table = _table;
    final showWind = s.windMs != 0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              _presetRow(),
              const SizedBox(height: 10),
              _inputsCard(s),
              const SizedBox(height: 10),
              _stepRow(s),
              const SizedBox(height: 10),
              if (s.ammoTempEnabled) ...[
                _note(_ammoTempNote(s),
                    color: AppColors.info, key: const ValueKey('ammo-note')),
                const SizedBox(height: 10),
              ],
              if (_readout != null) ...[
                _note(_readoutNote(s, _readout!),
                    key: const ValueKey('readout')),
                const SizedBox(height: 10),
              ],
              if (_hasPrefill) ...[
                _prefillBanner(),
                const SizedBox(height: 10),
              ],
              if (s.zeroRangeM > s.maxRangeM * (1 + 1e-9)) ...[
                _note(
                  'Zero is ${_rangeText(s.zeroRangeM)} ${s.rangeUnit.label}, '
                  'beyond this table\'s ${_rangeText(s.maxRangeM)} '
                  '${s.rangeUnit.label}. The trajectory is still zeroed at '
                  '${_rangeText(s.zeroRangeM)} ${s.rangeUnit.label}.',
                  color: AppColors.info,
                ),
                const SizedBox(height: 10),
              ],
            ]),
          ),
        ),
        if (_error != null)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverToBoxAdapter(
              child: _errorCard(_error!, tip: _unsupportedTip(s)),
            ),
          )
        else if (table != null) ...[
          SliverPersistentHeader(
            pinned: true,
            delegate: _HeaderDelegate(_tableHeader(s, showWind)),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverFixedExtentList(
              itemExtent: _rowHeight,
              delegate: SliverChildBuilderDelegate(
                (context, i) => _tableRow(s, table.rows[i], showWind),
                childCount: table.rows.length,
              ),
            ),
          ),
          if (!table.complete)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              sliver: SliverToBoxAdapter(
                child: _note(_endNote(s, table), color: AppColors.warn),
              ),
            ),
        ],
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          sliver: SliverToBoxAdapter(
            child: _note(_footnote(s)),
          ),
        ),
      ],
    );
  }

  String _footnote(BallisticsSettings s) {
    final drag = s.useConstantCd
        ? 'Constant Cd ${s.constantCd.toStringAsFixed(3)} on a '
            '${(s.caliberM * 1000).toStringAsFixed(2)} mm circle, so drag '
            'also depends on the projectile weight. '
        : 'BC is taken as referenced to the ICAO standard atmosphere. ';
    return 'Point-mass solution, level line of sight. Holds are in true '
        'MOA, mrad or sight clicks, + = hold (or dial) up. Crosswind blows '
        'from the left: drift is to the right and the wind hold is to the '
        'left, into the wind. $drag'
        'Spin drift, Coriolis and incline are not included.';
  }

  /// The powder-temperature correction in force.
  String _ammoTempNote(BallisticsSettings s) {
    final measured = _measuredMvMs;
    final adjusted = s.adjustedMuzzleVelocity(measured);
    final f = widget.useFps;
    String v(double ms) => f
        ? '${(ms / BallisticUnits.metresPerFoot).toStringAsFixed(0)} fps'
        : '${ms.toStringAsFixed(1)} m/s';
    final coeff = s.imperial
        ? '${(s.mvTempCoefficient / BallisticUnits.metresPerFoot * 5 / 9).toStringAsFixed(2)} fps/°F'
        : '${s.mvTempCoefficient.toStringAsFixed(2)} m/s per °C';
    return 'Ammo temperature: muzzle velocity ${v(measured)} at '
        '${_tempText(s.mvTemperatureC)} → ${v(adjusted)} at '
        '${_tempText(s.ammoTemperatureC)} ($coeff).';
  }

  String _tempText(double c) => _imperial
      ? '${(c * 9 / 5 + 32).toStringAsFixed(0)} °F'
      : '${c.toStringAsFixed(0)} °C';

  /// Wind and velocity sensitivity at the zero range.
  String _readoutNote(BallisticsSettings s, _Readout r) {
    final at = '${_rangeText(r.rangeM)} ${s.rangeUnit.label}';
    final windUnit = s.imperial ? '1 mph' : '1 m/s';
    final mvUnit = widget.useFps ? '1 fps' : '1 m/s';
    final angle = r.rangeM > 0 ? r.driftPerWindUnitM / r.rangeM : 0.0;
    final shiftAngle = r.rangeM > 0 ? r.shiftPerMvUnitM / r.rangeM : 0.0;
    return 'At $at: $windUnit crosswind drifts '
        '${_lengthText(s, r.driftPerWindUnitM)} ${s.lengthUnitLabel} '
        '(${_angleText(s, angle)}); $mvUnit less muzzle velocity moves the '
        'impact ${_lengthText(s, r.shiftPerMvUnitM.abs())} '
        '${s.lengthUnitLabel} ${r.shiftPerMvUnitM <= 0 ? 'lower' : 'higher'} '
        '(${_angleText(s, shiftAngle.abs())}).';
  }

  /// [m] in the table's length unit, with sensible decimals.
  String _lengthText(BallisticsSettings s, double m) {
    final v = m / s.lengthUnitM;
    return v.toStringAsFixed(v.abs() < 10 ? (s.imperial ? 2 : 1) : 0);
  }

  /// An angle (radians) in the selected hold unit, labelled.
  String _angleText(BallisticsSettings s, double rad) {
    switch (s.holdUnit) {
      case HoldUnit.moa:
        return '${(rad / BallisticUnits.radiansPerMoa).toStringAsFixed(2)} MOA';
      case HoldUnit.mrad:
        return '${(rad * 1000).toStringAsFixed(2)} mrad';
      case HoldUnit.clicks:
        return '${(rad / s.clickRad).toStringAsFixed(1)} clicks';
    }
  }

  /// Where the prefilled BC / drag model came from.
  /// Built from the overrides still in force, so it stops claiming a value
  /// once the user has replaced it.
  String _prefillNote() {
    final n = widget.prefillShotCount;
    final from = n == null ? '' : ' from $n shot${n == 1 ? '' : 's'}';
    final bc = _bcOverride;
    final model = _modelOverride ?? _settings!.dragModel;
    final what = bc != null
        ? 'BC ${bc.toStringAsFixed(3)} ${model.label}$from'
        : 'drag model ${_modelOverride!.label}';
    if (!_prefillInUse) {
      return 'From the chronograph: $what. Not used: your saved '
          'constant-Cd mode is on.';
    }
    return 'From the chronograph: $what. Used for this session only; edit '
        'BC or drag model to use your own.';
  }

  /// The prefill note, plus a "Use session BC" action when a saved
  /// constant-Cd mode is overriding it.
  Widget _prefillBanner() {
    final note = _note(_prefillNote(), color: AppColors.info);
    if (_prefillInUse) return note;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: note),
        TextButton(
          key: const ValueKey('use-session-bc'),
          onPressed: () => setState(() {
            _preferPrefill = true;
            _recompute();
          }),
          child: const Text('USE SESSION BC'),
        ),
      ],
    );
  }

  /// Extra advice under the refusal card when the drag model has no table.
  /// Every current `DragModel` has one; this stays for any model added to
  /// the enum later without a table.
  String? _unsupportedTip(BallisticsSettings s) {
    if (s.useConstantCd || hasDragTable(s.dragModel)) return null;
    final supported = DragModel.values.where(hasDragTable).map((m) => m.label);
    return 'Pick ${supported.join(', ')} or Cd above and enter a value for '
        'that model.';
  }

  /// Why the table stops short of the max range.
  String _endNote(BallisticsSettings s, TrajectoryTable table) {
    final u = s.rangeUnit.label;
    final max = '${_rangeText(s.maxRangeM)} $u';
    final last = table.rows.isEmpty
        ? '0 $u'
        : '${_rangeText(table.rows.last.rangeM)} $u';
    switch (table.end) {
      case TrajectoryEnd.timeLimit:
        return 'Table stops at ${TrajectorySolver.maxTimeS.toStringAsFixed(0)}'
            ' s of flight time (last row $last), before reaching $max.';
      case TrajectoryEnd.stalled:
        return 'The projectile stops moving downrange before $max; the '
            'table ends at $last.';
      case TrajectoryEnd.complete:
        return '';
    }
  }

  // ---------------------------------------------------------------------
  // Inputs

  /// Preset chips: fill the inputs for a discipline (see
  /// [BallisticsPreset]). A preset replaces any chronograph prefill, since
  /// it chooses the drag model.
  Widget _presetRow() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          const Text(
            'PRESET',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: AppColors.textTertiary,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(width: 6),
          for (final p in BallisticsPreset.values) ...[
            Tooltip(
              message: p.summary,
              child: GestureDetector(
                key: ValueKey('preset-${p.name}'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  // A preset that picks a BC replaces the prefill; a
                  // constant-Cd preset leaves it offered ("Use session BC").
                  final picksBc = !p.applyTo(_settings!).useConstantCd;
                  _preferPrefill = false;
                  _update((saved) => p.applyTo(saved),
                      clearBc: picksBc, clearModel: picksBc);
                },
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Text(
                    p.label,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
    );
  }

  Widget _inputsCard(BallisticsSettings s) {
    final velUnit = widget.useFps ? 'fps' : 'm/s';
    final mvShown = widget.useFps ? _mvFps : _mvFps * 0.3048;
    final lenUnit = s.lengthUnitLabel;
    final sight = s.sightHeightM / s.lengthUnitM;
    final windUnit = _imperial ? 'mph' : 'm/s';
    final wind = _imperial ? s.windMs / BallisticUnits.msPerMph : s.windMs;
    final ru = s.rangeUnit.label;
    // Weight in grams in metres mode (pellets are sold by the gram).
    final grams = !_imperial;
    final weightShown =
        grams ? _weightGr * BallisticUnits.kgPerGrain * 1000 : _weightGr;
    final cdMode = s.useConstantCd;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          _cellRow([
            _cell('MUZZLE VEL', mvShown.toStringAsFixed(widget.useFps ? 0 : 1),
                velUnit,
                accent: AppColors.accent,
                onTap: () => _editNumber(
                      title: 'Muzzle velocity',
                      value: mvShown,
                      suffix: velUnit,
                      min: 1,
                      max: widget.useFps ? 5000 : 1500,
                      decimals: 1,
                      apply: (v) {
                        _mvFps = widget.useFps ? v : v / 0.3048;
                        setState(_recompute);
                      },
                    )),
            if (cdMode)
              _cell('CD', s.constantCd.toStringAsFixed(3), 'const',
                  onTap: () => _editNumber(
                        title: 'Drag coefficient (constant)',
                        value: s.constantCd,
                        suffix: 'Cd',
                        min: 0.01,
                        max: 3,
                        decimals: 3,
                        apply: (v) =>
                            _update((saved) => saved.copyWith(constantCd: v)),
                      ))
            else
              _cell('BC', s.bc.toStringAsFixed(3), s.dragModel.label,
                  onTap: () => _editNumber(
                        title: 'Ballistic coefficient',
                        value: s.bc,
                        suffix: s.dragModel.label,
                        min: 0.001,
                        max: 2,
                        decimals: 3,
                        // A BC is typed against the model on screen, so
                        // save that model with it (it may be the prefill's).
                        apply: (v) => _update(
                            (saved) => saved.copyWith(
                                bc: v,
                                dragModel: s.dragModel,
                                useConstantCd: false),
                            clearBc: true,
                            clearModel: true),
                      )),
            _cell('DRAG MODEL', cdMode ? 'Cd' : s.dragModel.label, '',
                onTap: () => _pickDragModel(s)),
          ]),
          _divider(),
          _cellRow([
            _cell('SIGHT HT', _sightText(s, sight), lenUnit,
                onTap: () => _editNumber(
                      title: 'Sight height',
                      value: sight,
                      suffix: lenUnit,
                      min: 0,
                      max: 0.25 / s.lengthUnitM,
                      decimals: 2,
                      apply: (v) => _update((saved) =>
                          saved.copyWith(sightHeightM: v * s.lengthUnitM)),
                    )),
            _cell('ZERO', _rangeText(s.zeroRangeM), ru,
                onTap: () => _editNumber(
                      title: 'Zero range',
                      value: s.zeroRangeM / s.rangeUnit.lengthM,
                      suffix: ru,
                      min: 1,
                      max: 2000,
                      decimals: 1,
                      apply: (v) => _update((saved) =>
                          saved.copyWith(zeroRangeM: v * s.rangeUnit.lengthM)),
                    )),
            _cell('MAX RANGE', _rangeText(s.maxRangeM), ru,
                onTap: () => _editNumber(
                      title: 'Maximum range',
                      value: s.maxRangeM / s.rangeUnit.lengthM,
                      suffix: ru,
                      min: 1,
                      max: 2000,
                      decimals: 0,
                      apply: (v) => _update((saved) =>
                          saved.copyWith(maxRangeM: v * s.rangeUnit.lengthM)),
                    )),
          ]),
          _divider(),
          _cellRow([
            _cell('CROSSWIND', wind.toStringAsFixed(wind < 10 ? 1 : 0),
                windUnit,
                onTap: () => _editNumber(
                      title: 'Crosswind from the left (full value)',
                      value: wind,
                      suffix: windUnit,
                      min: 0,
                      max: _imperial ? 60 : 27,
                      decimals: 1,
                      apply: (v) => _update((saved) => saved.copyWith(
                        windMs: _imperial ? v * BallisticUnits.msPerMph : v,
                      )),
                    )),
            _cell('ATMOSPHERE', s.standardAtmosphere ? 'ICAO' : 'Custom',
                s.ammoTempEnabled ? '+ammo' : '',
                onTap: () => _editAtmosphere()),
            _cell('WEIGHT', weightShown.toStringAsFixed(grams ? 3 : 1),
                grams ? 'g' : 'gr',
                accent: cdMode ? AppColors.accentSoft : null,
                onTap: () => _editNumber(
                      title: 'Projectile weight (this visit only)',
                      value: weightShown,
                      suffix: grams ? 'g' : 'gr',
                      min: grams ? 0.01 : 0.1,
                      max: grams ? 100 : 1500,
                      decimals: grams ? 3 : 1,
                      apply: (v) {
                        _weightGr = grams
                            ? v / 1000 / BallisticUnits.kgPerGrain
                            : v;
                        setState(_recompute);
                      },
                    )),
          ]),
          _divider(),
          _cellRow([
            _cell('CLICK', _trim(s.clickValue.toStringAsFixed(3)),
                s.clickUnit.label,
                onTap: () => _editClick()),
            if (cdMode)
              _cell('CALIBER', (s.caliberM * 1000).toStringAsFixed(2), 'mm',
                  onTap: () => _editNumber(
                        title: 'Caliber (diameter)',
                        value: s.caliberM * 1000,
                        suffix: 'mm',
                        min: 1,
                        max: 20,
                        decimals: 2,
                        apply: (v) =>
                            _update((saved) => saved.copyWith(caliberM: v / 1000)),
                      )),
          ]),
        ],
      ),
    );
  }

  /// Sight height in the table's length unit: mm to 1 decimal, cm and in
  /// to 2.
  String _sightText(BallisticsSettings s, double v) => v.toStringAsFixed(
      !s.imperial && s.metricLength == MetricLength.mm ? 1 : 2);

  Widget _cellRow(List<Widget> cells) {
    final children = <Widget>[];
    for (var i = 0; i < cells.length; i++) {
      if (i > 0) children.add(Container(width: 1, color: AppColors.border));
      children.add(Expanded(child: cells[i]));
    }
    return IntrinsicHeight(child: Row(children: children));
  }

  Widget _divider() => Container(height: 1, color: AppColors.border);

  Widget _cell(String label, String value, String unit,
      {Color? accent, VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: const TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textTertiary,
                      letterSpacing: 1.2,
                    ),
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: 3),
                  const Icon(Icons.edit, size: 9, color: AppColors.textMuted),
                ],
              ],
            ),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    value,
                    key: ValueKey('value-$label'),
                    style: TextStyle(
                      fontFamily: AppFonts.numerals,
                      fontSize: 20,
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
          ],
        ),
      ),
    );
  }

  Widget _stepRow(BallisticsSettings s) {
    return Wrap(
      spacing: 6,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'STEP',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: AppColors.textTertiary,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(width: 6),
            _toggle<int>(
              BallisticsSettings.stepChoices,
              s.step,
              (v) => '$v',
              (v) => _update((saved) => saved.copyWith(step: v)),
              keyOf: (v) => ValueKey('step-$v'),
            ),
          ],
        ),
        _toggle<RangeUnit>(
          RangeUnit.values,
          s.rangeUnit,
          (u) => u.label,
          (u) => _update((saved) => saved.withRangeUnit(u)),
        ),
        if (!s.imperial)
          _toggle<MetricLength>(
            MetricLength.values,
            s.metricLength,
            (u) => u.label,
            (u) => _update((saved) => saved.copyWith(metricLength: u)),
            keyOf: (u) => ValueKey('length-${u.name}'),
          ),
        _toggle<HoldUnit>(
          HoldUnit.values,
          s.holdUnit,
          (u) => u.label,
          (u) => _update((saved) => saved.copyWith(holdUnit: u)),
          keyOf: (u) => ValueKey('hold-${u.name}'),
        ),
      ],
    );
  }

  /// Compact segmented toggle in the app's chip style.
  Widget _toggle<T>(List<T> values, T selected, String Function(T) label,
      ValueChanged<T> onSelected, {Key Function(T)? keyOf}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.border),
      ),
      padding: const EdgeInsets.all(2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final v in values)
            GestureDetector(
              key: keyOf?.call(v),
              behavior: HitTestBehavior.opaque,
              onTap: () => onSelected(v),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: v == selected
                      ? AppColors.accent.withValues(alpha: 0.18)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  label(v),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: v == selected
                        ? AppColors.accent
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// A single selectable pill, styled like one option of [_toggle], for
  /// choices that must wrap.
  Widget _chip(String label,
      {required bool selected, required VoidCallback onTap, Key? key}) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? AppColors.accent.withValues(alpha: 0.18)
              : AppColors.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
              color: selected ? AppColors.accent : AppColors.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: selected ? AppColors.accent : AppColors.textSecondary,
          ),
        ),
      ),
    );
  }

  Future<void> _editNumber({
    required String title,
    required double value,
    required String suffix,
    required double min,
    required double max,
    required int decimals,
    required void Function(double) apply,
  }) async {
    _dialogController.text = _trim(value.toStringAsFixed(decimals));
    final result = await showDialog<double>(
      context: context,
      builder: (_) => NumberInputDialog(
        title: title,
        controller: _dialogController,
        suffix: suffix,
        minValue: min,
        maxValue: max,
        allowDecimal: decimals > 0,
      ),
    );
    if (result != null && mounted) apply(result);
  }

  Future<void> _pickDragModel(BallisticsSettings s) async {
    Widget option(Object value, String label, String hint, bool selected) {
      return SimpleDialogOption(
        key: ValueKey('model-$label'),
        onPressed: () => Navigator.pop(context, value),
        child: Row(
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              size: 18,
              color: selected ? AppColors.accent : AppColors.textTertiary,
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 34,
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                hint,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textTertiary,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final picked = await showDialog<Object>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Drag model'),
        children: [
          for (final m in DragModel.values)
            option(m, m.label, _modelHint(m),
                !s.useConstantCd && m == s.dragModel),
          option(_constantCdChoice, 'Cd',
              'Constant drag coefficient: flat-nosed match wadcutters at '
                  '10 m speeds', s.useConstantCd),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    if (picked == _constantCdChoice) {
      // Constant Cd wins over a prefill, which stays offered as "Use
      // session BC".
      _preferPrefill = false;
      _update((saved) => saved.copyWith(useConstantCd: true));
      return;
    }
    if (picked is DragModel) {
      // Re-picking the model already shown changes nothing. On a prefilled
      // visit it must not save the prefill's model under the user's own BC.
      if (!s.useConstantCd && picked == s.dragModel) return;
      // A prefilled BC belongs to the model it was fitted against: never
      // solve it as another one. Changing model drops it, falling back to
      // the saved BC.
      final dropBc =
          _bcOverride != null && picked != (_modelOverride ?? s.dragModel);
      _update(
          (saved) => saved.copyWith(dragModel: picked, useConstantCd: false),
          clearModel: true,
          clearBc: dropBc);
    }
  }

  /// Sentinel for the constant-Cd entry in the drag-model picker.
  static const Object _constantCdChoice = Object();

  static String _modelHint(DragModel m) {
    switch (m) {
      case DragModel.g1:
        return 'Flat base: slugs, many published pellet BCs';
      case DragModel.g7:
        return 'Long boat-tail rifle bullets';
      case DragModel.ga:
        return 'Airgun diabolo pellets (ChairGun GA, round-nosed)';
      case DragModel.ra4:
        return '.22 LR rimfire, lead round nose';
    }
  }

  /// Body of a bottom sheet: scrolls when taller than the screen (small
  /// phones, large text) and stays clear of the keyboard.
  Widget _sheetBody(BuildContext sheetContext, Widget child) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
          16, 0, 16, 24 + MediaQuery.viewInsetsOf(sheetContext).bottom),
      child: child,
    );
  }

  /// Click value and how it is quoted (mm at 10/50/100 m, MOA, mrad).
  Future<void> _editClick() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final s = _settings!;
          void apply(
              BallisticsSettings Function(BallisticsSettings saved) change) {
            _update(change);
            setSheetState(() {});
          }

          return _sheetBody(sheetContext, Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Sight click value',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary),
                ),
                const SizedBox(height: 10),
                // One chip per unit in a Wrap, so the five options reflow
                // onto more lines on a 360 dp phone or with large text.
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final u in ClickUnit.values)
                      _chip(
                        u.label,
                        selected: u == s.clickUnit,
                        key: ValueKey('click-${u.name}'),
                        onTap: () =>
                            apply((saved) => saved.copyWith(clickUnit: u)),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: _cellRow([
                    _cell('ONE CLICK', _trim(s.clickValue.toStringAsFixed(3)),
                        s.clickUnit.label,
                        onTap: () => _editNumber(
                              title: 'One click',
                              value: s.clickValue,
                              suffix: s.clickUnit.label,
                              min: 0.001,
                              max: 100,
                              decimals: 3,
                              apply: (v) => apply(
                                  (saved) => saved.copyWith(clickValue: v)),
                            )),
                  ]),
                ),
                const SizedBox(height: 10),
                _note(
                  'Choose CLK in the hold toggle to show holds as clicks. '
                  'Match sights quote the point-of-impact shift per click '
                  'at a distance, e.g. Steyr LP10 1.2 mm @ 10 m, FWB 800 '
                  'diopter 0.2 mm @ 10 m, biathlon diopters about '
                  '3 mm @ 50 m. Check your sight\'s manual; on many pistols '
                  'it also depends on the sight radius.',
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _editAtmosphere() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final s = _settings!;
          final temp = _imperial
              ? s.temperatureC * 9 / 5 + 32
              : s.temperatureC;
          final pressure =
              _imperial ? s.pressureHpa / 33.8638866667 : s.pressureHpa;
          final altitude = _imperial ? s.altitudeM / 0.3048 : s.altitudeM;
          void apply(
              BallisticsSettings Function(BallisticsSettings saved) change) {
            _update(change);
            setSheetState(() {});
          }

          return _sheetBody(sheetContext, Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Standard atmosphere',
                    style: TextStyle(color: AppColors.textPrimary),
                  ),
                  subtitle: const Text(
                    'ICAO sea level: 15 °C, 1013.25 hPa, dry',
                    style: TextStyle(
                        fontSize: 12, color: AppColors.textTertiary),
                  ),
                  value: s.standardAtmosphere,
                  onChanged: (v) =>
                      apply((saved) => saved.copyWith(standardAtmosphere: v)),
                ),
                if (!s.standardAtmosphere) ...[
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      children: [
                        _cellRow([
                          _cell('TEMP', temp.toStringAsFixed(0),
                              _imperial ? '°F' : '°C',
                              onTap: () => _editNumber(
                                    title: 'Temperature',
                                    value: temp,
                                    suffix: _imperial ? '°F' : '°C',
                                    min: -40,
                                    max: _imperial ? 140 : 60,
                                    decimals: 1,
                                    apply: (v) => apply((saved) => saved.copyWith(
                                      temperatureC:
                                          _imperial ? (v - 32) * 5 / 9 : v,
                                    )),
                                  )),
                          _cell('HUMIDITY',
                              (s.humidity * 100).toStringAsFixed(0), '%',
                              onTap: () => _editNumber(
                                    title: 'Relative humidity',
                                    value: s.humidity * 100,
                                    suffix: '%',
                                    min: 0,
                                    max: 100,
                                    decimals: 0,
                                    apply: (v) =>
                                        apply((saved) => saved.copyWith(humidity: v / 100)),
                                  )),
                        ]),
                        _divider(),
                        _cellRow([
                          _cell(
                              'PRESSURE',
                              pressure.toStringAsFixed(_imperial ? 2 : 0),
                              _imperial ? 'inHg' : 'hPa',
                              onTap: () => _editNumber(
                                    title: 'Pressure (sea-level)',
                                    value: pressure,
                                    suffix: _imperial ? 'inHg' : 'hPa',
                                    min: _imperial ? 20 : 680,
                                    max: _imperial ? 32 : 1085,
                                    decimals: 2,
                                    apply: (v) => apply((saved) => saved.copyWith(
                                      pressureHpa:
                                          _imperial ? v * 33.8638866667 : v,
                                    )),
                                  )),
                          _cell('ALTITUDE', altitude.toStringAsFixed(0),
                              _imperial ? 'ft' : 'm',
                              onTap: () => _editNumber(
                                    title: 'Altitude',
                                    value: altitude,
                                    suffix: _imperial ? 'ft' : 'm',
                                    min: _imperial ? -1000 : -300,
                                    max: _imperial ? 15000 : 4500,
                                    decimals: 0,
                                    apply: (v) => apply((saved) => saved.copyWith(
                                      altitudeM: _imperial ? v * 0.3048 : v,
                                    )),
                                  )),
                        ]),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  _note(
                    'Pressure is the sea-level figure a weather report '
                    'gives; it is reduced to your altitude. If you have '
                    'station (absolute) pressure, e.g. from a Kestrel, '
                    'enter it with altitude 0.',
                  ),
                ],
                const SizedBox(height: 8),
                SwitchListTile(
                  key: const ValueKey('ammo-temp-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Ammo temperature correction',
                    style: TextStyle(color: AppColors.textPrimary),
                  ),
                  subtitle: const Text(
                    'Powder ammunition (.22 LR): shift the muzzle velocity '
                    'from the temperature it was measured at',
                    style: TextStyle(
                        fontSize: 12, color: AppColors.textTertiary),
                  ),
                  value: s.ammoTempEnabled,
                  onChanged: (v) =>
                      apply((saved) => saved.copyWith(ammoTempEnabled: v)),
                ),
                if (s.ammoTempEnabled) ...[
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: _cellRow([
                      _tempCell('MV MEASURED AT', 'Temperature the velocity was measured at', s.mvTemperatureC,
                          (c) => apply((saved) =>
                              saved.copyWith(mvTemperatureC: c))),
                      _tempCell('AMMO TEMP', 'Ammunition temperature when shooting', s.ammoTemperatureC,
                          (c) => apply((saved) =>
                              saved.copyWith(ammoTemperatureC: c))),
                      _sensitivityCell(s, apply),
                    ]),
                  ),
                  const SizedBox(height: 10),
                  _note(
                    'Default 0.33 m/s per °C (0.60 fps/°F) is derived from Lapua: Polar '
                    'Biathlon is loaded to 335 m/s at +20 °C and leaves the '
                    'muzzle at about 325 m/s at -5 to -15 °C. No maker '
                    'publishes a per-degree figure and it varies by lot; '
                    'measure your own if you can. Air temperature for the '
                    'speed of sound and density is set above.',
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  /// Velocity change per degree: m/s per °C stored; shown and edited in
  /// fps per °F in yards mode, beside the °F temperatures.
  Widget _sensitivityCell(BallisticsSettings s,
      void Function(BallisticsSettings Function(BallisticsSettings)) apply) {
    // 1 m/s per °C = (1 / 0.3048) fps per (9/5 °F).
    const fpsPerFPerMsPerC = 1 / BallisticUnits.metresPerFoot * 5 / 9;
    final shown =
        _imperial ? s.mvTempCoefficient * fpsPerFPerMsPerC : s.mvTempCoefficient;
    final unit = _imperial ? 'fps/°F' : 'm/s/°C';
    return _cell('SENSITIVITY', shown.toStringAsFixed(2), unit,
        onTap: () => _editNumber(
              title: _imperial
                  ? 'Velocity change per °F'
                  : 'Velocity change per °C',
              value: shown,
              suffix: unit,
              min: 0,
              max: _imperial ? 10 : 5,
              decimals: 2,
              apply: (v) => apply((saved) => saved.copyWith(
                  mvTempCoefficient: _imperial ? v / fpsPerFPerMsPerC : v)),
            ));
  }

  /// A temperature cell (°C stored, °F shown in yards mode).
  Widget _tempCell(String label, String title, double c,
      void Function(double c) apply) {
    final shown = _imperial ? c * 9 / 5 + 32 : c;
    final unit = _imperial ? '°F' : '°C';
    return _cell(label, shown.toStringAsFixed(0), unit,
        onTap: () => _editNumber(
              title: title,
              value: shown,
              suffix: unit,
              min: -40,
              max: _imperial ? 140 : 60,
              decimals: 1,
              apply: (v) => apply(_imperial ? (v - 32) * 5 / 9 : v),
            ));
  }

  // ---------------------------------------------------------------------
  // Table

  static const List<int> _flex = [10, 12, 11, 11, 11, 12, 13, 11];

  Widget _tableHeader(BallisticsSettings s, bool showWind) {
    final len = s.lengthUnitLabel;
    final cols = <(String, String, int)>[
      ('RANGE', s.rangeUnit.label, _flex[0]),
      ('PATH', len, _flex[1]),
      ('HOLD', '${s.holdUnit.label} ↑', _flex[2]),
      if (showWind) ('DRIFT', len, _flex[3]),
      if (showWind) ('WIND', s.holdUnit.label, _flex[4]),
      ('VEL', widget.useFps ? 'fps' : 'm/s', _flex[5]),
      ('ENERGY', widget.useFtLbs ? 'ft-lbs' : 'J', _flex[6]),
      ('TIME', 's', _flex[7]),
    ];
    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(
            bottom: BorderSide(color: AppColors.borderStrong),
          ),
          borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
        ),
        child: Row(
          children: [
            for (final (title, unit, flex) in cols)
              Expanded(
                flex: flex,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: 0.8,
                      ),
                    ),
                    Text(
                      unit,
                      maxLines: 1,
                      style: const TextStyle(
                        fontFamily: AppFonts.mono,
                        fontSize: 8,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _tableRow(BallisticsSettings s, TrajectoryRow r, bool showWind) {
    // Label from the row's own range: the max-range and zero rows can sit
    // off the step grid (e.g. 103 yd on a 5 yd table).
    final units = r.rangeM / s.rangeUnit.lengthM;
    final whole = (units - units.round()).abs() < 1e-6;
    final range = units.round();
    final onGrid = whole && range % s.step == 0;
    final label = whole ? '$range' : units.toStringAsFixed(1);
    final (hold, windHold, holdDecimals) = _holds(s, r);
    final path = r.pathM / s.lengthUnitM;
    final drift = r.windageM / s.lengthUnitM;
    final vel = widget.useFps ? r.velocityFps : r.velocityMs;
    final energy = widget.useFtLbs ? r.energyFtLbs : r.energyJ;

    // Readability bands: with fine steps, every 10th unit is shaded and
    // every 50th is accented; with coarse steps, every 50th / 100th.
    final fine = s.step < 10;
    final shaded = onGrid && range % (fine ? 10 : 50) == 0;
    final major = onGrid && range % (fine ? 50 : 100) == 0 && range > 0;
    final isZero =
        (r.rangeM - s.zeroRangeM).abs() < 1e-6 * s.rangeUnit.lengthM + 1e-9;

    final color = isZero
        ? AppColors.accentBand
        : shaded
            ? AppColors.surfaceElevated
            : AppColors.surface;
    final weight = shaded ? FontWeight.w700 : FontWeight.w400;
    final numStyle = TextStyle(
      fontFamily: AppFonts.numerals,
      fontSize: 14,
      fontWeight: weight,
      color: AppColors.textPrimary,
    );

    Widget cell(String text, int flex, {Color? color, Key? key}) => Expanded(
          flex: flex,
          child: Text(
            text,
            key: key,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.fade,
            softWrap: false,
            style: color == null ? numStyle : numStyle.copyWith(color: color),
          ),
        );

    return Container(
      decoration: BoxDecoration(
        color: color,
        border: const Border(
          bottom: BorderSide(color: AppColors.border, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          cell(label, _flex[0],
              key: ValueKey('range-$label'),
              color: isZero || major ? AppColors.accent : null),
          cell(_signed(path, 1), _flex[1], key: ValueKey('path-$label')),
          cell(hold == null ? '—' : _signed(hold, holdDecimals), _flex[2],
              color: AppColors.accentSoft, key: ValueKey('hold-$label')),
          if (showWind)
            cell(drift.toStringAsFixed(1), _flex[3],
                key: ValueKey('drift-$label')),
          if (showWind)
            cell(windHold == null
                ? '—'
                : windHold.abs().toStringAsFixed(holdDecimals), _flex[4]),
          cell(vel.toStringAsFixed(0), _flex[5], key: ValueKey('vel-$label')),
          cell(energy.toStringAsFixed(energy < 100 ? 1 : 0), _flex[6]),
          cell(r.timeS.toStringAsFixed(3), _flex[7],
              color: AppColors.textSecondary, key: ValueKey('time-$label')),
        ],
      ),
    );
  }

  /// Elevation and wind holds of [r] in the selected unit, and the
  /// decimals to show them with. Null at the muzzle.
  (double?, double?, int) _holds(BallisticsSettings s, TrajectoryRow r) {
    switch (s.holdUnit) {
      case HoldUnit.moa:
        return (r.holdMoa, r.windageHoldMoa, 1);
      case HoldUnit.mrad:
        return (r.holdMrad, r.windageHoldMrad, 2);
      case HoldUnit.clicks:
        final click = s.clickRad;
        double? clicks(double? mrad) => mrad == null ? null : mrad / 1000 / click;
        return (clicks(r.holdMrad), clicks(r.windageHoldMrad), 1);
    }
  }

  Widget _errorCard(String message, {String? tip}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 18, color: AppColors.danger),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
                if (tip != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    tip,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textTertiary,
                      height: 1.4,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _note(String text, {Color color = AppColors.textTertiary, Key? key}) {
    return Text(
      text,
      key: key,
      style: TextStyle(fontSize: 11, color: color, height: 1.4),
    );
  }

  String _rangeText(double metres) =>
      _trim((metres / _settings!.rangeUnit.lengthM).toStringAsFixed(1));

  static String _signed(double v, int decimals) {
    final text = v.toStringAsFixed(decimals);
    // Avoid "-0.0" and give positive values an explicit sign.
    if (double.parse(text) == 0) return (0).toStringAsFixed(decimals);
    return v > 0 ? '+$text' : text;
  }

  static String _trim(String s) =>
      s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

class _HeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  _HeaderDelegate(this.child);

  static const double _height = 40;

  @override
  double get minExtent => _height;

  @override
  double get maxExtent => _height;

  @override
  Widget build(
          BuildContext context, double shrinkOffset, bool overlapsContent) =>
      SizedBox(height: _height, child: child);

  @override
  bool shouldRebuild(_HeaderDelegate oldDelegate) =>
      oldDelegate.child != child;
}

/// See `_BallisticsTablePageState._computeReadout`.
class _Readout {
  /// Range the readout is for (the zero range), m.
  final double rangeM;

  /// Drift for one unit of full-value crosswind, m (positive = downwind).
  final double driftPerWindUnitM;

  /// Impact shift for one unit less muzzle velocity, sights unchanged, m
  /// (negative = lower).
  final double shiftPerMvUnitM;

  const _Readout({
    required this.rangeM,
    required this.driftPerWindUnitM,
    required this.shiftPerMvUnitM,
  });
}
