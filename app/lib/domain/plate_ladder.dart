import 'exercise.dart';
import 'plates.dart';
import 'units.dart';

/// Plate loader with the fewest plate changes (wave 3 D3). The warm-up ladder bends its weights
/// a little so that plates are, as far as it goes, only ever added on the way up: the plates
/// already on the bar stay on, the heaviest inside. Plates per side, in the lift's own unit.

/// One step on the way up: the weight (kg), reps, the plates on each side (heaviest first) and
/// whether it is a warm-up (false = the work sets).
class LadderStep {
  final double kg;
  final int reps;
  final List<double> stack;
  final bool warmup;
  const LadderStep(this.kg, this.reps, this.stack, {this.warmup = true});
}

int _c(double p) => (p * 100).round();

/// Plates taken off and put on (each side) to go from [a] to [b], with the heaviest inside:
/// everything past the plates both share from the inside out comes off.
(int off, int on) plateMoves(List<double> a, List<double> b) {
  var k = 0;
  while (k < a.length && k < b.length && _c(a[k]) == _c(b[k])) {
    k++;
  }
  return (a.length - k, b.length - k);
}

String _p(double v) {
  final r = (v * 100).round() / 100;
  return r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// "+20 each side", "take off 2.5, then +15 +10 each side", "no change".
String plateChange(List<double> from, List<double> to) {
  final (off, _) = plateMoves(from, to);
  final keep = from.length - off;
  final gone = from.sublist(keep), add = to.sublist(keep);
  if (gone.isEmpty && add.isEmpty) return 'no change';
  final parts = <String>[
    if (gone.isNotEmpty) 'take off ${gone.map(_p).join(', ')}',
    if (add.isNotEmpty) add.map((x) => '+${_p(x)}').join(' '),
  ];
  return '${parts.join(', then ')} each side';
}

/// Every plate stack (heaviest first) from [plates] with at most [most] (per side, in unit)
/// and at most [maxPlates] plates; [pairs] caps each size (null = plenty).
List<List<double>> _stacks(List<double> plates, double most, Map<double, int>? pairs, {int maxPlates = 8}) {
  final sizes = [...{for (final p in plates) _c(p)}]..sort((a, b) => b.compareTo(a));
  int cap(int c) {
    if (pairs != null) {
      for (final e in pairs.entries) {
        if (_c(e.key) == c) return e.value;
      }
    }
    return maxPlates;
  }

  final out = <List<double>>[];
  final cur = <int>[];
  final lim = (most * 100).round();
  void go(int i, int sum) {
    out.add([for (final c in cur) c / 100]);
    if (cur.length >= maxPlates) return;
    for (var j = i; j < sizes.length; j++) {
      final s = sizes[j];
      if (sum + s > lim) continue;
      final used = cur.where((x) => x == s).length;
      if (used >= cap(s)) continue;
      cur.add(s);
      go(j, sum + s);
      cur.removeLast();
    }
  }

  go(0, 0);
  return out;
}

/// The warm-up ladder for [workKg] picked for the fewest plate changes, then closeness to the
/// usual percentages ([warmupsFor]'s rungs): each rung may move up to 10% of the work weight.
/// The work sets may use a different mix of plates for the same weight when that saves taking
/// plates off. Falls back to the usual ladder when the lift has no bar or nothing fits.
List<LadderStep> fewestChangeLadder(double workKg, Exercise e, Unit u, {required double? barKg, required List<double> plates, Map<double, int>? pairs}) {
  // the workout screen asks on every rebuild: the same question gets the same answer from memory
  final key = '$workKg|${e.id}|${u.name}|$barKg|$plates|$pairs';
  final hit = _memo[key];
  if (hit != null) return hit;
  final r = _fewest(workKg, e, u, barKg: barKg, plates: plates, pairs: pairs);
  if (_memo.length > 64) _memo.clear();
  return _memo[key] = r;
}

final _memo = <String, List<LadderStep>>{};

List<LadderStep> _fewest(double workKg, Exercise e, Unit u, {required double? barKg, required List<double> plates, Map<double, int>? pairs}) {
  final base = warmupsFor(workKg, e, u, barKg: barKg);
  final bar = barKg ?? 0;
  if (base.isEmpty || barKg == null || plates.isEmpty) return usualLadder(workKg, e, u, barKg: barKg, plates: plates, pairs: pairs);
  final work = platesFor(workKg, bar, plates, u, pairs: pairs);
  final workSum = work.$1.fold<double>(0, (a, b) => a + b);
  final all = _stacks(plates, workSum + 1e-6, pairs);
  double kgOf(List<double> st) => fromUnit(toUnit(bar, u) + 2 * st.fold<double>(0, (a, b) => a + b), u);
  final cand = [for (final st in all) (st, kgOf(st))];
  final finals = [for (final c in cand) if ((c.$2 - work.$2).abs() < 0.01) c];
  final win = workKg * 0.10;
  // rungs: the bar stays the bar
  final rungs = [
    for (final (kg, reps) in base)
      (kg, reps, (kg - bar).abs() < 0.01 ? [for (final c in cand) if (c.$1.isEmpty) c] : [for (final c in cand) if ((c.$2 - kg).abs() <= win + 1e-6 && c.$2 < work.$2 - 0.01 && c.$2 > bar + 0.01) c]),
  ];
  if (rungs.any((r) => r.$3.isEmpty) || finals.isEmpty) return usualLadder(workKg, e, u, barKg: barKg, plates: plates, pairs: pairs);
  double step(List<double> a, List<double> b) => plateMoves(a, b).$1 * 10.0;
  double off(double kg, double target) => (kg - target).abs() / workKg * 100;
  // dynamic programming over the rungs: cost[i][j] = best cost ending at candidate j of rung i
  var cost = [for (final c in rungs[0].$3) off(c.$2, rungs[0].$1) + 0.1 * c.$1.length];
  final back = <List<int>>[];
  for (var i = 1; i < rungs.length; i++) {
    final prev = rungs[i - 1].$3, now = rungs[i].$3;
    final nc = List<double>.filled(now.length, double.infinity);
    final nb = List<int>.filled(now.length, -1);
    for (var j = 0; j < now.length; j++) {
      for (var k = 0; k < prev.length; k++) {
        if (cost[k].isInfinite || now[j].$2 <= prev[k].$2 + 0.01) continue;
        final v = cost[k] + step(prev[k].$1, now[j].$1) + off(now[j].$2, rungs[i].$1) + 0.1 * now[j].$1.length;
        if (v < nc[j]) {
          nc[j] = v;
          nb[j] = k;
        }
      }
    }
    cost = nc;
    back.add(nb);
  }
  // then the work sets: the usual plates, or the same weight with a mix that keeps plates on
  var best = double.infinity;
  var bi = -1, bf = -1;
  final last = rungs.last.$3;
  for (var k = 0; k < last.length; k++) {
    if (cost[k].isInfinite) continue;
    for (var f = 0; f < finals.length; f++) {
      final same = finals[f].$1.length == work.$1.length && plateMoves(finals[f].$1, work.$1) == (0, 0);
      final v = cost[k] + step(last[k].$1, finals[f].$1) + (same ? 0 : 5) + 0.1 * finals[f].$1.length;
      if (v < best) {
        best = v;
        bi = k;
        bf = f;
      }
    }
  }
  if (bi < 0) return usualLadder(workKg, e, u, barKg: barKg, plates: plates, pairs: pairs);
  final pick = List<int>.filled(rungs.length, 0);
  pick[rungs.length - 1] = bi;
  for (var i = rungs.length - 1; i > 0; i--) {
    pick[i - 1] = back[i - 1][pick[i]];
  }
  return [
    for (var i = 0; i < rungs.length; i++) LadderStep(rungs[i].$3[pick[i]].$2, rungs[i].$2, rungs[i].$3[pick[i]].$1),
    LadderStep(work.$2, 0, finals[bf].$1, warmup: false),
  ];
}

/// The usual ladder ([warmupsFor]) with the plates each rung takes on its own.
List<LadderStep> usualLadder(double workKg, Exercise e, Unit u, {required double? barKg, required List<double> plates, Map<double, int>? pairs}) {
  final bar = barKg ?? 0;
  List<double> st(double kg) => barKg == null ? const [] : platesFor(kg, bar, plates, u, pairs: pairs).$1;
  return [
    for (final (kg, reps) in warmupsFor(workKg, e, u, barKg: barKg)) LadderStep(kg, reps, st(kg)),
    LadderStep(barKg == null ? workKg : platesFor(workKg, bar, plates, u, pairs: pairs).$2, 0, st(workKg), warmup: false),
  ];
}

/// Plates taken off over a whole ladder (each side).
int platesTakenOff(List<LadderStep> l) {
  var n = 0;
  for (var i = 1; i < l.length; i++) {
    n += plateMoves(l[i - 1].stack, l[i].stack).$1;
  }
  return n;
}
