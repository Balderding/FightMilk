import 'dart:math' as math;

import 'exercise.dart';
import 'units.dart';

/// Plate maths: what goes on each side of the bar, from the plates the gym has.

/// Standard plate sets (each side), heaviest first, in the unit people think in.
const defaultPlatesLb = [45.0, 35.0, 25.0, 10.0, 5.0, 2.5];
const defaultPlatesKg = [25.0, 20.0, 15.0, 10.0, 5.0, 2.5, 1.25];

/// The usual bar: 45 lb or 20 kg.
double defaultBarKg(Unit u) => u == Unit.lb ? lbToKg(45) : 20;

/// Plates per side (in the user's unit) for [totalKg] on a bar of [barKg]; nearest loadable at
/// or below the total. Returns the plates and the total they make (kg). An empty list = the bar
/// alone (or nothing on a machine).
/// A5: [pairs] = how many of each plate size you own per side (a size missing from it = plenty);
/// with it the best mix of the plates you have is found, not just the biggest first.
(List<double>, double) platesFor(double totalKg, double barKg, List<double> platesInUnit, Unit u, {Map<double, int>? pairs}) {
  final perSide = (toUnit(totalKg, u) - toUnit(barKg, u)) / 2;
  final sorted = [...platesInUnit]..sort((a, b) => b.compareTo(a));
  final out = pairs == null || pairs.isEmpty ? _greedy(perSide, sorted) : _bestOf(perSide, sorted, pairs);
  final made = toUnit(barKg, u) + 2 * out.fold<double>(0, (a, b) => a + b);
  return (out, fromUnit(made, u));
}

/// Biggest plates first, as many as fit (unlimited plates).
List<double> _greedy(double perSide, List<double> sorted) {
  final out = <double>[];
  var left = perSide;
  for (final p in sorted) {
    while (left + 1e-6 >= p) {
      out.add(p);
      left -= p;
    }
  }
  return out;
}

/// A5: the heaviest load at or under [perSide] from a limited set of plates (fewest plates on a
/// tie). Plate lists are short, so a plain search is quick.
List<double> _bestOf(double perSide, List<double> sorted, Map<double, int> pairs) {
  int? owned(double p) {
    for (final e in pairs.entries) {
      if ((e.key - p).abs() < 1e-6) return e.value;
    }
    return null;
  }

  final caps = [for (final p in sorted) owned(p) ?? (perSide / p + 1e-6).floor()];
  // the most the plates from i on can add (1-bugs 15: a branch that can neither load more nor tie
  // with fewer plates is skipped; the answer is the same, found without 200,000 steps)
  final rest = List<double>.filled(sorted.length + 1, 0);
  for (var i = sorted.length - 1; i >= 0; i--) {
    rest[i] = rest[i + 1] + math.max(0, caps[i]) * sorted[i];
  }
  var best = <double>[];
  var bestSum = 0.0;
  final cur = <double>[];
  var steps = 0;
  void go(int i, double sum) {
    if (++steps > 200000) return; // a guard; real plate sets end long before this
    if (sum > bestSum + 1e-6 || ((sum - bestSum).abs() < 1e-6 && cur.length < best.length)) {
      bestSum = sum;
      best = [...cur];
    }
    if (i >= sorted.length) return;
    final p = sorted[i];
    // (a step may go over perSide by float noise: allowed for)
    final reach = math.min(perSide + 1e-9, sum + rest[i]);
    if (reach < bestSum - 1e-6) return; // can't even tie
    if (reach <= bestSum + 1e-6) {
      // only a tie is left: it must use fewer plates, and every plate from here is at most p
      final need = ((bestSum - 1e-6 - sum) / p - 1e-9).ceil();
      if (cur.length + math.max(1, need) >= best.length) return;
    }
    final most = math.min(caps[i], ((perSide - sum) / p + 1e-6).floor());
    for (var n = most; n >= 0; n--) {
      for (var k = 0; k < n; k++) {
        cur.add(p);
      }
      go(i + 1, sum + n * p);
      cur.removeRange(cur.length - n, cur.length);
    }
  }

  if (perSide > 0) go(0, 0);
  return best;
}

/// One row of the % table (review 2, P1-1): the plates per side in the person's unit, "the bar",
/// "below the bar", and "≈ X" when the plates make a different weight than the row's.
String plateLine(double kg, double barKg, List<double> platesInUnit, Unit u, {Map<double, int>? pairs}) {
  if (kg < barKg - 0.01) return 'below the bar';
  final pl = platesFor(kg, barKg, platesInUnit, u, pairs: pairs);
  // plates keep two decimals (1.25 kg), no trailing zeros
  String pf(double v) => v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
  final s = pl.$1.isEmpty ? 'the bar' : 'per side ${pl.$1.map(pf).join(' + ')}';
  return (toUnit(pl.$2, u) - toUnit(kg, u)).abs() > 0.05 ? '$s ≈ ${fmtWeight(pl.$2, u)}' : s;
}

/// Does this exercise get loaded with plates, and what does the bar weigh?
/// null = not plate-loaded (dumbbells, pin-loaded machines, cables, bodyweight).
/// A5: [trapKg] and [ezKg] are the gym's trap bar and EZ bar (null = not set: a trap bar counts as
/// the barbell, an EZ bar as a fixed-weight bar with no plate maths, as before).
double? barFor(Exercise e, {required double barKg, double smithKg = 0, double? trapKg, double? ezKg}) {
  if (e.equipment == Equipment.smith) return smithKg;
  if (e.equipment == Equipment.barbell) {
    if (e.id.startsWith('trap_bar')) return trapKg ?? barKg; // most trap bars weigh about the same as a bar
    if (e.id.startsWith('ez_')) return ezKg; // often a fixed-weight EZ bar
    if (e.id.contains('_ez_') && ezKg != null) return ezKg; // reverse_ez_curl: the gym's EZ bar once it is set
    return barKg;
  }
  const plateMachines = {'leg_press', 'leg_press_single', 'leg_press_calf_raise', 'hack_squat', 'pendulum_squat', 'belt_squat', 'v_squat', 'hammer_chest_press', 'iso_lateral_row', 't_bar_row', 'sled_push'};
  if (plateMachines.contains(e.id)) return 0; // the weight you log is the plates you add
  return null;
}

/// "45 + 25 + 5" (per side).
String platesText(List<double> plates) => plates.isEmpty ? 'just the bar' : plates.map(_plate).join(' + ');

/// A plate as printed on it: 1.25 stays 1.25 (fmtNum's one decimal made it 1.3).
String _plate(double v) {
  final r = (v * 100).round() / 100;
  if (r == r.roundToDouble()) return r.toInt().toString();
  return r.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// Warm-up ramp for a working weight: (kg, reps). Bar first for barbell lifts; nothing under the
/// bar; steps that round to the same weight are dropped; nothing for light work.
List<(double, int)> warmupsFor(double workKg, Exercise e, Unit u, {double? barKg}) {
  if (workKg <= 0 || e.bodyweight || e.timed) return const [];
  final bar = barKg ?? 0;
  final steps = <(double, int)>[
    if (barKg != null && barKg > 0) (bar, 10),
    (workKg * 0.4, 5),
    (workKg * 0.6, 3),
    (workKg * 0.8, 1),
  ];
  final out = <(double, int)>[];
  for (final (kg, reps) in steps) {
    final r = roundEx(kg, e, u); // A4: the lift's own step and unit
    if (r < bar - 0.01 || r >= workKg - 0.01 || r <= 0) continue;
    if (out.isNotEmpty && (out.last.$1 - r).abs() < 0.01) continue;
    out.add((r, reps));
  }
  // light lifts need less: under ~2x the bar (or 30 kg) one step is plenty
  if (workKg < (bar > 0 ? bar * 2 : 30) && out.length > 1) return [out.last];
  return out;
}

/// The weight for n reps from a 1RM: [repsAt], the active formula run backwards, the same one
/// as [e1rm] (wave 3 A: this was Epley only, so the calculator mixed formulas under Brzycki).
double weightForReps(double oneRmKg, int reps) => repsAt(oneRmKg, reps);

/// RPE chart (reps in reserve style): % of 1RM for [reps] at [rpe] (Tuchscherer-style table).
double rpePercent(int reps, double rpe) {
  // % of 1RM at RPE 10 for 1..12 reps, then 2.5-3% less per RPE step down
  const at10 = [100.0, 95.5, 92.2, 89.2, 86.3, 83.7, 81.1, 78.6, 76.2, 73.9, 70.7, 68.0];
  final r = reps.clamp(1, 12);
  return at10[r - 1] - (10 - rpe) * 3.0;
}
