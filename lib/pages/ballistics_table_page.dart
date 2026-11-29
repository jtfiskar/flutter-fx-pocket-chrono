import 'package:flutter/material.dart';

import '../ballistics/drag_tables.dart';
import '../ballistics/trajectory_solver.dart';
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

  /// Shared by every number dialog. Owned by the page, not by each dialog
  /// call: the dialog still reads it during its exit animation, after
  /// `showDialog` has returned.
  final TextEditingController _dialogController = TextEditingController();

  TrajectoryTable? _table;
  String? _error;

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

  /// Saved settings with the session prefill laid over them.
  BallisticsSettings get _view =>
      _settings!.copyWith(bc: _bcOverride, dragModel: _modelOverride);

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

  void _recompute() {
    final s = _view;
    try {
      final solver = TrajectorySolver(TrajectoryInput(
        muzzleVelocityMs: _mvFps * BallisticUnits.metresPerFoot,
        bc: s.bc,
        dragModel: s.dragModel,
        bulletWeightGrains: widget.bulletWeightGrains,
        sightHeightM: s.sightHeightM,
        zeroRangeM: s.zeroRangeM,
        crosswindMs: s.windMs,
        atmosphere: s.atmosphere,
      ));
      _table = solver.table(
        stepM: s.step * s.rangeUnit.lengthM,
        maxRangeM: s.maxRangeM,
      );
      _error = null;
    } on BallisticsException catch (e) {
      _table = null;
      _error = e.message;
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
              _inputsCard(s),
              const SizedBox(height: 10),
              _stepRow(s),
              const SizedBox(height: 10),
              if (_bcOverride != null || _modelOverride != null) ...[
                _note(_prefillNote(), color: AppColors.info),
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
            child: _note(
              'Point-mass solution, level line of sight. Holds are in true '
              'MOA or mrad, + = hold up; wind hold is into the wind. '
              'BC is taken as referenced to the ICAO standard atmosphere. '
              'Spin drift, Coriolis and incline are not included.',
            ),
          ),
        ),
      ],
    );
  }

  /// Where the prefilled BC / drag model came from.
  /// Built from the overrides still in force, so it stops claiming a value
  /// once the user has replaced it.
  String _prefillNote() {
    final n = widget.prefillShotCount;
    final from = n == null ? '' : ' from $n shot${n == 1 ? '' : 's'}';
    final bc = _bcOverride;
    final what = bc != null
        ? 'BC ${bc.toStringAsFixed(3)} ${_view.dragModel.label}$from'
        : 'drag model ${_modelOverride!.label}';
    return 'From the chronograph: $what. Used for this session only; edit '
        'BC or drag model to use your own.';
  }

  /// Extra advice under the refusal card when the drag model has no table.
  String? _unsupportedTip(BallisticsSettings s) {
    if (hasDragTable(s.dragModel)) return null;
    final label = s.dragModel.label;
    if (_modelOverride != null) {
      return 'The chronograph fitted this BC against $label. The True '
          'Ballistic lets you choose G1, G7, RA4 or GA on the device: set it '
          'to G1 (or G7) and its BCs will work here directly. Or pick G1 or '
          'G7 above and enter a BC for that model.';
    }
    return 'Pick G1 or G7 above and enter a BC for that model.';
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

  Widget _inputsCard(BallisticsSettings s) {
    final velUnit = widget.useFps ? 'fps' : 'm/s';
    final mvShown = widget.useFps ? _mvFps : _mvFps * 0.3048;
    final lenUnit = _imperial ? 'in' : 'cm';
    final sight = _imperial
        ? s.sightHeightM / BallisticUnits.metresPerInch
        : s.sightHeightM * 100;
    final windUnit = _imperial ? 'mph' : 'm/s';
    final wind = _imperial ? s.windMs / BallisticUnits.msPerMph : s.windMs;
    final ru = s.rangeUnit.label;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          _cellRow([
            _cell('MUZZLE VEL', mvShown.toStringAsFixed(0), velUnit,
                accent: AppColors.accent,
                onTap: () => _editNumber(
                      title: 'Muzzle velocity',
                      value: mvShown,
                      suffix: velUnit,
                      min: 1,
                      max: widget.useFps ? 5000 : 1500,
                      decimals: 0,
                      apply: (v) {
                        _mvFps = widget.useFps ? v : v / 0.3048;
                        setState(_recompute);
                      },
                    )),
            _cell('BC', s.bc.toStringAsFixed(3), s.dragModel.label,
                onTap: () => _editNumber(
                      title: 'Ballistic coefficient',
                      value: s.bc,
                      suffix: s.dragModel.label,
                      min: 0.001,
                      max: 2,
                      decimals: 3,
                      // A BC is typed against the model on screen, so save
                      // that model with it (it may be the prefill's).
                      apply: (v) => _update(
                          (saved) =>
                              saved.copyWith(bc: v, dragModel: s.dragModel),
                          clearBc: true,
                          clearModel: true),
                    )),
            _cell('DRAG MODEL', s.dragModel.label, '',
                onTap: () => _pickDragModel(s)),
          ]),
          _divider(),
          _cellRow([
            _cell('SIGHT HT', sight.toStringAsFixed(_imperial ? 2 : 1),
                lenUnit,
                onTap: () => _editNumber(
                      title: 'Sight height',
                      value: sight,
                      suffix: lenUnit,
                      min: 0,
                      max: _imperial ? 10 : 25,
                      decimals: 2,
                      apply: (v) => _update((saved) => saved.copyWith(
                        sightHeightM: _imperial
                            ? v * BallisticUnits.metresPerInch
                            : v / 100,
                      )),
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
                      title: 'Crosswind (full value)',
                      value: wind,
                      suffix: windUnit,
                      min: 0,
                      max: _imperial ? 60 : 27,
                      decimals: 1,
                      apply: (v) => _update((saved) => saved.copyWith(
                        windMs: _imperial ? v * BallisticUnits.msPerMph : v,
                      )),
                    )),
            _cell('ATMOSPHERE', s.standardAtmosphere ? 'ICAO' : 'Custom', '',
                onTap: () => _editAtmosphere()),
            _cell('WEIGHT', widget.bulletWeightGrains.toStringAsFixed(1),
                'gr'),
          ]),
        ],
      ),
    );
  }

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
        _toggle<HoldUnit>(
          HoldUnit.values,
          s.holdUnit,
          (u) => u.label,
          (u) => _update((saved) => saved.copyWith(holdUnit: u)),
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
    final picked = await showDialog<DragModel>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: AppColors.surface,
        title: const Text('Drag model'),
        children: [
          for (final m in DragModel.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, m),
              child: Row(
                children: [
                  Icon(
                    m == s.dragModel
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: m == s.dragModel
                        ? AppColors.accent
                        : AppColors.textTertiary,
                  ),
                  const SizedBox(width: 12),
                  Text(
                    m.label,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _modelHint(m),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked != null && mounted) {
      // A prefilled BC belongs to the model it was fitted against: never
      // solve it as another one. Changing model drops it, falling back to
      // the saved BC.
      final dropBc = _bcOverride != null && picked != s.dragModel;
      _update((saved) => saved.copyWith(dragModel: picked),
          clearModel: true, clearBc: dropBc);
    }
  }

  static String _modelHint(DragModel m) {
    switch (m) {
      case DragModel.g1:
        return 'Flat base: pellets, slugs, most published BCs';
      case DragModel.g7:
        return 'Long boat-tail rifle bullets';
      case DragModel.ga:
        return 'Pellets — not supported yet';
      case DragModel.ra4:
        return '.22 rimfire — not supported yet';
    }
  }

  Future<void> _editAtmosphere() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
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

          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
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
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Table

  static const List<int> _flex = [10, 12, 11, 11, 11, 12, 13, 11];

  Widget _tableHeader(BallisticsSettings s, bool showWind) {
    final len = _imperial ? 'in' : 'cm';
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
    final moa = s.holdUnit == HoldUnit.moa;
    final hold = moa ? r.holdMoa : r.holdMrad;
    final windHold = moa ? r.windageHoldMoa : r.windageHoldMrad;
    final path = _imperial ? r.pathInches : r.pathCm;
    final drift = _imperial ? r.windageInches : r.windageCm;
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
          cell(_signed(path, 1), _flex[1]),
          cell(hold == null ? '—' : _signed(hold, moa ? 1 : 2), _flex[2],
              color: AppColors.accentSoft),
          if (showWind) cell(drift.toStringAsFixed(1), _flex[3]),
          if (showWind)
            cell(windHold == null ? '—' : windHold.abs().toStringAsFixed(
                moa ? 1 : 2), _flex[4]),
          cell(vel.toStringAsFixed(0), _flex[5]),
          cell(energy.toStringAsFixed(energy < 100 ? 1 : 0), _flex[6]),
          cell(r.timeS.toStringAsFixed(3), _flex[7],
              color: AppColors.textSecondary),
        ],
      ),
    );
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

  Widget _note(String text, {Color color = AppColors.textTertiary}) {
    return Text(
      text,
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
