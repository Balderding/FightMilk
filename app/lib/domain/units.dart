import 'exercise.dart';

enum Unit { kg, lb }

const _lbPerKg = 2.20462262;

double lbToKg(double lb) => lb / _lbPerKg;
double kgToLb(double kg) => kg * _lbPerKg;

/// Weight in the user's unit.
double toUnit(double kg, Unit u) => u == Unit.kg ? kg : kgToLb(kg);
double fromUnit(double v, Unit u) => u == Unit.kg ? v : lbToKg(v);

/// The user's own plate/dumbbell steps (Settings), in their unit. Empty = the defaults below.
final Map<(StepKind, Unit), double> stepOverrides = {};

/// Smallest weight change for this kind of equipment, in the user's unit.
double stepIn(StepKind k, Unit u) => stepOverrides[(k, u)] ?? defaultStep(k, u);

double defaultStep(StepKind k, Unit u) => switch ((k, u)) {
      (StepKind.barbell, Unit.lb) => 5,
      (StepKind.barbell, Unit.kg) => 2.5,
      (StepKind.dumbbell, Unit.lb) => 5,
      (StepKind.dumbbell, Unit.kg) => 2,
      (StepKind.machine, Unit.lb) => 10,
      (StepKind.machine, Unit.kg) => 5,
      (StepKind.cable, Unit.lb) => 5,
      (StepKind.cable, Unit.kg) => 2.5,
      (StepKind.bodyweight, Unit.lb) => 5,
      (StepKind.bodyweight, Unit.kg) => 2.5,
    };

double stepKg(StepKind k, Unit u) => fromUnit(stepIn(k, u), u);

/// #14: the weight-step choices in the user's unit, the same list in Settings and on the Plan
/// sheet; [extra] (the step the gym's plates make) is added when it is not in the list.
/// A4: a machine stack steps up 4.5 or 7 kg (15 or 20 lb), so those are in the list too.
List<double> stepChoices(Unit u, {double? extra}) {
  final l = u == Unit.lb ? [1.25, 2.5, 5.0, 10.0, 15.0, 20.0] : [0.5, 1.0, 1.25, 2.0, 2.5, 4.5, 5.0, 7.0];
  if (extra != null && extra > 0 && !l.any((x) => (x - extra).abs() < 1e-6)) l.add(extra);
  return l..sort();
}

/// #14: the smallest barbell jump a set of plates makes: the smallest plate on each side.
double? plateStep(List<double>? platesInUnit) {
  final l = [for (final x in platesInUnit ?? const <double>[]) if (x > 0) x];
  if (l.isEmpty) return null;
  return 2 * l.reduce((a, b) => a < b ? a : b);
}

/// Rounds a kg weight to the nearest step as seen in the user's unit; returns kg.
double roundToStep(double kg, StepKind k, Unit u) {
  final s = stepIn(k, u);
  // a tiny nudge so an exact half step always rounds up, not by kg->lb float error (P1-7)
  final v = (toUnit(kg, u) / s + 1e-6).round() * s;
  return fromUnit(v.toDouble(), u);
}

/// "100", "102.5", "220.5" - at most one decimal, no trailing ".0".
String fmtNum(double v) {
  final r = (v * 10).round() / 10;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(1);
}

String fmtWeight(double kg, Unit u) => fmtNum(toUnit(kg, u));

String unitLabel(Unit u) => u == Unit.kg ? 'kg' : 'lb';

// ---------- lengths (review 4, P2-1): stored in cm, shown in inches for lb users ----------

String lengthUnit(Unit u) => u == Unit.kg ? 'cm' : 'in';
double toLen(double cm, Unit u) => u == Unit.kg ? cm : cm / 2.54;
double fromLen(double v, Unit u) => u == Unit.kg ? v : v * 2.54;

/// "86 cm" or "33.9 in".
String fmtLen(double cm, Unit u) => '${fmtNum(toLen(cm, u))} ${lengthUnit(u)}';

/// "180 cm" or "5 ft 11 in".
String fmtHeight(double cm, Unit u) {
  if (u == Unit.kg) return '${cm.round()} cm';
  final inches = (cm / 2.54).round();
  return '${inches ~/ 12} ft ${inches % 12} in';
}

/// A height typed any common way, in cm: "178", "178 cm", "5'10", "5'10\"", "5 ft 10", "5 10",
/// "70 in". A bare number is cm from 100 up, else inches. Null when it is not a height
/// (100-250 cm).
double? parseHeight(String text) {
  final t = text.trim().toLowerCase().replaceAll('’', "'").replaceAll('″', '"').replaceAll(',', '.');
  final num0 = RegExp(r'^(\d{2,3}(?:\.\d)?)\s*(cm|in|inches|")?$').firstMatch(t);
  // feet need their mark (' ft feet foot) or a second number ("5 10"): a lone 5" or 6 in is inches,
  // not feet, and too short to be a height (review 5, P2-7)
  final ftIn = RegExp(r'''^(\d)\s*(?:'|ft|feet|foot)\s*(\d{1,2}(?:\.\d)?)?\s*(?:"|in|inches)?$''').firstMatch(t) ?? RegExp(r'^(\d)\s+(\d{1,2}(?:\.\d)?)\s*(?:"|in|inches)?$').firstMatch(t);
  double? cm;
  if (num0 != null) {
    final v = double.parse(num0.group(1)!);
    final unit = num0.group(2);
    cm = unit == 'cm' ? v : (unit != null || v < 100) ? v * 2.54 : v;
  } else if (ftIn != null) {
    final ft = int.parse(ftIn.group(1)!), inch = double.tryParse(ftIn.group(2) ?? '0') ?? 0;
    if (inch >= 12) return null;
    cm = (ft * 12 + inch) * 2.54;
  }
  return cm != null && cm >= 100 && cm <= 250 ? cm : null;
}

/// Estimated one-rep max (Epley).
/// 'epley' (default) or 'brzycki' (Settings → Progression).
String e1rmFormula = 'epley';

/// The weight for [reps] reps from a 1-rep max: the active formula run backwards (review 2, P2-2).
double repsAt(double max, int reps) {
  if (reps <= 1) return max;
  if (e1rmFormula == 'brzycki' && reps < 37) return max * (37 - reps) / 36;
  return max / (1 + reps / 30);
}

double e1rm(double kg, int reps) {
  if (reps <= 0) return 0; // a missed rep is not a lift (review 2, P1-2)
  if (reps == 1) return kg;
  if (e1rmFormula == 'brzycki' && reps < 37) return kg * 36 / (37 - reps);
  return kg * (1 + reps / 30);
}

// ---------- A4 (wave 2): a unit and a step for one exercise ----------

/// One exercise's own weight unit (kg plates with lb machines), set from the exercise prefs.
/// Missing = the app's unit.
final Map<String, Unit> exerciseUnits = {};

/// One exercise's own weight step in kg (a machine stack of 4.5 or 7 kg), set from the exercise
/// prefs. Missing = the usual step for its equipment.
final Map<String, double> exerciseSteps = {};

/// The unit [e] is shown and rounded in: its own, or the app's [u].
Unit unitOfEx(Exercise e, Unit u) => exerciseUnits[e.id] ?? u;

/// The smallest weight change for [e] in kg: its own step, or the usual for its equipment in its unit.
double stepOfEx(Exercise e, Unit u) => exerciseSteps[e.id] ?? stepKg(e.step, unitOfEx(e, u));

/// Rounds [kg] for [e]: to a multiple of its own step when it has one (13.5 kg on a 4.5 kg
/// stack stays 13.5), else to the usual step in its unit. Returns kg.
double roundEx(double kg, Exercise e, Unit u) {
  final own = exerciseSteps[e.id];
  if (own == null || own <= 0) return roundToStep(kg, e.step, unitOfEx(e, u));
  return (kg / own + 1e-6).round() * own;
}

// ---------- A4 (wave 2): body measurements in their own units ----------

/// Body weight: kilos, pounds or stone (stone shows as "12 st 4 lb").
enum BodyUnit { kg, lb, st }

/// The body-weight unit from the setting ('' = the same as the weights).
BodyUnit bodyUnitOf(String setting, Unit u) => switch (setting) {
      'kg' => BodyUnit.kg,
      'lb' => BodyUnit.lb,
      'st' => BodyUnit.st,
      _ => u == Unit.kg ? BodyUnit.kg : BodyUnit.lb,
    };

/// The length unit from the setting ('' = cm with kg, inches with lb), as the [Unit] the length
/// helpers take (kg = cm, lb = inches).
Unit lenUnitOf(String setting, Unit u) => switch (setting) {
      'cm' => Unit.kg,
      'in' => Unit.lb,
      _ => u,
    };

/// Body weight as a number in [b] (stone as a decimal: for charts).
double toBody(double kg, BodyUnit b) => switch (b) {
      BodyUnit.kg => kg,
      BodyUnit.lb => kgToLb(kg),
      BodyUnit.st => kgToLb(kg) / 14,
    };

double fromBody(double v, BodyUnit b) => switch (b) {
      BodyUnit.kg => v,
      BodyUnit.lb => lbToKg(v),
      BodyUnit.st => lbToKg(v * 14),
    };

String bodyLabel(BodyUnit b) => switch (b) { BodyUnit.kg => 'kg', BodyUnit.lb => 'lb', BodyUnit.st => 'st' };

/// "86.2 kg", "190 lb", "13 st 8 lb" (stone with whole pounds; "13 st" when even).
String fmtBody(double kg, BodyUnit b) {
  if (b != BodyUnit.st) return '${fmtNum(toBody(kg, b))} ${bodyLabel(b)}';
  final lb = kgToLb(kg).round();
  final st = lb ~/ 14, rest = lb % 14;
  return rest == 0 ? '$st st' : '$st st $rest lb';
}

/// A change in body weight ("1.2 kg", "3 lb", "5 lb" for stone users: small changes read in pounds).
String fmtBodyChange(double kg, BodyUnit b) => b == BodyUnit.st ? '${fmtNum(kgToLb(kg))} lb' : '${fmtNum(toBody(kg, b))} ${bodyLabel(b)}';

/// A body weight typed in [b], in kg; null when it does not read. Stone takes "12 4", "12st 4",
/// "12 st 4 lb" or a decimal "12.5".
double? parseBody(String text, BodyUnit b) {
  final t = text.trim().toLowerCase().replaceAll(',', '.');
  if (b != BodyUnit.st) {
    final v = double.tryParse(t);
    return v == null ? null : fromBody(v, b);
  }
  final m = RegExp(r'^(\d+(?:\.\d+)?)\s*(?:st|stone)?\s*(?:(\d+(?:\.\d+)?)\s*(?:lb|lbs|pounds)?)?$').firstMatch(t);
  if (m == null) return null;
  final st = double.parse(m.group(1)!);
  final lb = m.group(2) == null ? 0.0 : double.parse(m.group(2)!);
  if (lb >= 14) return null;
  return lbToKg(st * 14 + lb);
}
