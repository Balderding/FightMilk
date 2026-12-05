import 'package:flutter/material.dart';

import '../domain/exercise.dart';
import '../domain/units.dart';
import 'app_state.dart';
import 'widgets.dart';

/// A4/A5 (wave 2): one lift's own unit, weight step and bar, on the Plan sheet.
/// The choices live in [LiftKit] until the sheet is saved ([LiftKit.save]).
class LiftKit {
  Unit? unit; // null = the app's unit
  double? stepKg; // null = the usual step for the equipment
  double? barKg; // null = the gym's bar for it
  final Unit? unitBefore;
  final double? stepBefore, barBefore;

  LiftKit({this.unit, this.stepKg, this.barKg})
      : unitBefore = unit,
        stepBefore = stepKg,
        barBefore = barKg;

  factory LiftKit.of(AppState s, String exerciseId) => LiftKit(
        unit: switch (s.exUnit[exerciseId]) { 'kg' => Unit.kg, 'lb' => Unit.lb, _ => null },
        stepKg: s.exStep[exerciseId],
        barKg: s.exBar[exerciseId],
      );

  /// Writes only what changed, so an untouched lift keeps exactly what it had.
  Future<void> save(AppState s, String exerciseId) async {
    if (unit != unitBefore) await s.setExUnit(exerciseId, unit);
    if (stepKg != stepBefore) await s.setExStep(exerciseId, stepKg);
    if (barKg != barBefore) await s.setExBar(exerciseId, barKg);
  }
}

/// Typed numbers ("4.5", "7,5") in a unit; null when it does not read or is not above zero.
double? readPositive(String text) {
  final v = double.tryParse(text.trim().replaceAll(',', '.'));
  return v == null || v <= 0 || v > 1000 ? null : v;
}

/// The sheet's rows: weights in, weight step (with your own number), and the bar.
class LiftKitRows extends StatefulWidget {
  final AppState s;
  final Exercise? e;
  final LiftKit kit;
  final double? plateStep; // the step the gym's plates make (barbell lifts), in the app's unit
  const LiftKitRows({super.key, required this.s, required this.e, required this.kit, this.plateStep});
  @override
  State<LiftKitRows> createState() => _LiftKitRowsState();
}

class _LiftKitRowsState extends State<LiftKitRows> {
  LiftKit get k => widget.kit;
  final _step = TextEditingController();
  final _bar = TextEditingController();
  bool _ownStep = false, _ownBar = false;

  Unit get _u => k.unit ?? widget.s.unit;

  @override
  void initState() {
    super.initState();
    final opts = _stepOpts;
    _ownStep = k.stepKg != null && !opts.any((o) => (fromUnit(o, _u) - k.stepKg!).abs() < 1e-6);
    if (_ownStep) _step.text = fmtNum2(toUnit(k.stepKg!, _u));
    _ownBar = k.barKg != null;
    if (_ownBar) _bar.text = fmtNum2(toUnit(k.barKg!, _u));
  }

  @override
  void dispose() {
    _step.dispose();
    _bar.dispose();
    super.dispose();
  }

  List<double> get _stepOpts => stepChoices(_u, extra: _u == widget.s.unit ? widget.plateStep : null);

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final e = widget.e;
    final app = s.unit;
    // the same list as Settings (machine stacks of 4.5/7 kg included), plus "Other"
    final all = _stepOpts;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Q('Weights in (this lift)'),
      Pills<Unit?>(
        key: const Key('exUnitPills'),
        values: const [null, Unit.kg, Unit.lb],
        label: (v) => v == null ? 'Same as the app (${unitLabel(app)})' : unitLabel(v),
        selected: {k.unit},
        onTap: (v) => setState(() {
          k.unit = v;
          // the typed step and bar stay in kg; they are shown again in the new unit
          if (_ownStep && k.stepKg != null) _step.text = fmtNum2(toUnit(k.stepKg!, _u));
          // a step picked from the pills was one of the old unit's (2.5 kg is 5.51 lb): unless the
          // new unit has the same pill, go back to the usual step (wave 3 A)
          if (!_ownStep && k.stepKg != null && !_stepOpts.any((o) => (fromUnit(o, _u) - k.stepKg!).abs() < 1e-6)) k.stepKg = null;
          if (_ownBar && k.barKg != null) _bar.text = fmtNum2(toUnit(k.barKg!, _u));
        }),
      ),
      const Dim('For a lb machine in a kg gym (or the other way round). Its targets, steps and plates use this unit.', size: 12),
      const Q('Weight step for this lift'),
      Pills<double?>(
        key: const Key('exStepPills'),
        values: [null, ...all.map((o) => fromUnit(o, _u)), -1],
        label: (v) => v == null ? 'The usual' : (v < 0 ? 'Other' : '${fmtNum2(toUnit(v, _u))} ${unitLabel(_u)}'),
        selected: {_ownStep ? -1 : k.stepKg},
        onTap: (v) => setState(() {
          if (v != null && v < 0) {
            _ownStep = true;
            k.stepKg = _typedStep();
          } else {
            _ownStep = false;
            k.stepKg = v;
          }
        }),
      ),
      if (_ownStep)
        TextField(
          key: const Key('exStepField'),
          controller: _step,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(isDense: true, labelText: 'Step', suffixText: unitLabel(_u), helperText: 'A stack that goes up 4.5 or 7 at a time, a 1 kg micro plate pair...'),
          onChanged: (_) => setState(() => k.stepKg = _typedStep()),
        ),
      if (e != null && !e.bodyweight && !e.timed) ...[
        const Q('Bar for this lift'),
        Pills<bool>(
          key: const Key('exBarPills'),
          values: const [false, true],
          label: (v) => v ? 'My own bar weight' : _usualBarText(),
          selected: {_ownBar},
          onTap: (v) => setState(() {
            _ownBar = v;
            k.barKg = v ? _typedBar() : null;
          }),
        ),
        if (_ownBar)
          TextField(
            key: const Key('exBarField'),
            controller: _bar,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(isDense: true, labelText: 'The bar weighs', suffixText: unitLabel(_u), helperText: 'A trap bar, an EZ bar, a cambered bar... 0 for a machine you load with plates.'),
            onChanged: (_) => setState(() => k.barKg = _typedBar()),
          ),
        if (_ownBar) const Dim('This lift then shows plates per side on this bar.', size: 12),
      ],
    ]);
  }

  double? _typedStep() {
    final v = readPositive(_step.text);
    return v == null ? null : fromUnit(v, _u);
  }

  double? _typedBar() {
    final t = _bar.text.trim().replaceAll(',', '.');
    final v = double.tryParse(t);
    if (v == null || v < 0 || v > 500) return null;
    return fromUnit(v, _u);
  }

  String _usualBarText() {
    final s = widget.s;
    final e = widget.e!;
    final b = s.gymBarOf(e);
    if (b == null) return 'No plate maths';
    return b == 0 ? 'Plates only' : "The gym's (${fmtWeight(b, _u)} ${unitLabel(_u)})";
  }
}

/// Up to two decimals, no trailing zeros: 4.5, 1.25, 7.
String fmtNum2(double v) => v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
