import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/units.dart';

/// The 17 ways the weight goes up (methods.dart): each one does what its `about` text promises.
void main() {
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final bench = lib.byId('bench_press')!; // barbell: 2.5 kg / 5 lb
  final pull = lib.byId('pull_up')!; // bodyweight
  const lo = 5, hi = 8;

  tearDown(() {
    progressRules = const ProgressRules();
    e1rmFormula = 'epley';
    stepOverrides.clear();
  });

  List<SetLog> sets(List<int> reps, double kg, {List<int?>? effort, String id = 'bench_press'}) =>
      [for (var i = 0; i < reps.length; i++) SetLog(exerciseId: id, kg: kg, reps: reps[i], effort: effort?[i])];
  List<SetLog> n(int count, double kg, int reps) => sets(List.filled(count, reps), kg);
  LiftState st(double kg, {double? tm, int? reps, int stage = 0, int misses = 0, int tops = 0}) =>
      LiftState(exerciseId: 'bench_press', workKg: kg, tm: tm, workReps: reps, stage: stage, misses: misses, tops: tops);
  LiftState go(String m, LiftState s, List<SetLog> x, {Unit u = Unit.kg, double hist = 0, int pct = 75}) {
    progressRules = ProgressRules(method: m, pct: pct);
    return nextLiftBy(s, bench, x, u, repLow: lo, repHigh: hi, histBest: hist);
  }

  double lb(double v) => lbToKg(v);
  Matcher inLb(double v) => closeTo(lbToKg(v), 1e-6);
  ({double? kg, int? reps, List<double?>? perSet, double? tm, String? line})? target(String m, LiftState? s, {int n = 3, double best = 0, Unit u = Unit.kg, int pct = 75}) {
    progressRules = ProgressRules(method: m, pct: pct);
    return methodTarget(m, s, bench, n, lo, hi, best, 1, u);
  }

  test('every method has a unique id, a name and its promise', () {
    expect(methods.length, 17); // 'keep' (Keep my weights) since batch C #6, 'top_rpe' since wave 2 B9
    expect(methodById.length, 17);
    for (final m in methods) {
      expect(m.name, isNotEmpty);
      expect(m.about, isNotEmpty);
    }
  });

  test('double (Steady): up one step at the top, stays in range, two misses drop 10%', () {
    expect(go('double', st(100), n(3, 100, 8)).workKg, 102.5);
    final same = go('double', st(100), n(3, 100, 6));
    expect(same.workKg, 100);
    expect(same.misses, 0);
    final m1 = go('double', st(100), sets([8, 8, 4], 100));
    expect(m1.workKg, 100);
    expect(m1.misses, 1);
    expect(go('double', m1, sets([8, 8, 4], 100)).workKg, 90);
    // lb: one 5 lb step
    expect(go('double', st(lb(225)), n(3, lb(225), 8), u: Unit.lb).workKg, inLb(230));
    expect(go('double', st(lb(225)), n(3, lb(225), 6), u: Unit.lb).workKg, inLb(225));
  });

  test('slow waits for two top workouts; fast adds two steps', () {
    final once = go('slow', st(100), n(3, 100, 8));
    expect(once.workKg, 100);
    expect(once.tops, 1);
    expect(go('slow', once, n(3, 100, 8)).workKg, 102.5);
    expect(go('slow', once, n(3, 100, 6)).tops, 0, reason: 'not two in a row');
    expect(go('slow', st(lb(225), tops: 1), n(3, lb(225), 8), u: Unit.lb).workKg, inLb(230));
    expect(go('fast', st(100), n(3, 100, 8)).workKg, 105);
    expect(go('fast', st(100), n(3, 100, 7)).workKg, 100);
    expect(go('fast', st(100, misses: 1), n(3, 100, 4)).workKg, 90);
    expect(go('fast', st(lb(225)), n(3, lb(225), 8), u: Unit.lb).workKg, inLb(235));
  });

  test('linear: a step every workout at the bottom of the range', () {
    expect(go('linear', st(100), n(3, 100, 5)).workKg, 102.5);
    expect(go('linear', st(100), n(3, 100, 8)).workKg, 102.5);
    final miss = go('linear', st(100), sets([5, 5, 4], 100));
    expect(miss.workKg, 100);
    expect(miss.misses, 1);
    expect(go('linear', miss, sets([5, 5, 4], 100)).workKg, 90);
    expect(go('linear', st(lb(135)), n(3, lb(135), 5), u: Unit.lb).workKg, inLb(140));
  });

  test('reps_first: one more rep on every set, then a step and back to the bottom', () {
    var s = go('reps_first', st(100), n(3, 100, 5));
    expect(s.workKg, 100);
    expect(s.workReps, 6);
    expect(target('reps_first', s)!.reps, 6);
    s = go('reps_first', s, sets([6, 6, 5], 100));
    expect(s.workReps, 6, reason: 'a set short of the target: same target');
    expect(s.workKg, 100);
    s = go('reps_first', s, n(3, 100, 6));
    expect(s.workReps, 7);
    s = go('reps_first', s, n(3, 100, 7));
    expect(s.workReps, 8);
    s = go('reps_first', s, n(3, 100, 8));
    expect(s.workKg, 102.5);
    expect(s.workReps, lo);
    expect(target('reps_first', s)!.kg, 102.5);
    final m1 = go('reps_first', s, sets([5, 5, 3], 102.5));
    expect(m1.misses, 1);
    expect(m1.workKg, 102.5);
    expect(go('reps_first', m1, sets([5, 5, 3], 102.5)).workKg, 92.5);
    final l = go('reps_first', st(lb(225), reps: 8), n(3, lb(225), 8), u: Unit.lb);
    expect(l.workKg, inLb(230));
  });

  test('small: half a step, and the half step reaches the screen', () {
    final s = go('small', st(100), n(3, 100, 8));
    expect(s.workKg, 101.25);
    expect(target('small', s)!.kg, 101.25, reason: 'a plain target would round it back to 102.5');
    expect(go('small', st(100), n(3, 100, 6)).workKg, 100);
    final m1 = go('small', st(100), sets([8, 8, 4], 100));
    expect(m1.misses, 1);
    expect(go('small', m1, sets([8, 8, 4], 100)).workKg, 90);
    final l = go('small', st(lb(225)), n(3, lb(225), 8), u: Unit.lb);
    expect(l.workKg, inLb(227.5));
    expect(target('small', l, u: Unit.lb)!.kg, inLb(227.5));
    // the lift's own step (1 kg): half of it
    progressRules = const ProgressRules(method: 'small', stepKg: {'bench_press': 1.0});
    expect(nextLiftBy(st(50), bench, n(3, 50, 8), Unit.kg, repLow: lo, repHigh: hi).workKg, 50.5);
  });

  test('percent: 2.5% of the weight, at least one step', () {
    expect(go('percent', st(100), n(3, 100, 8)).workKg, 102.5);
    expect(go('percent', st(200), n(3, 200, 8)).workKg, 205);
    expect(go('percent', st(150), n(3, 150, 8)).workKg, 155);
    expect(go('percent', st(40), n(3, 40, 8)).workKg, 42.5, reason: 'at least one step');
    expect(go('percent', st(100), n(3, 100, 6)).workKg, 100);
    final m1 = go('percent', st(100), sets([8, 8, 4], 100));
    expect(go('percent', m1, sets([8, 8, 4], 100)).workKg, 90);
    expect(go('percent', st(lb(400)), n(3, lb(400), 8), u: Unit.lb).workKg, inLb(410));
    expect(go('percent', st(lb(95)), n(3, lb(95), 8), u: Unit.lb).workKg, inLb(100));
  });

  test('by_feel: Easy/Good/Hard/All-out taps', () {
    expect(go('by_feel', st(100), sets([6, 6, 6], 100, effort: [1, 1, 1])).workKg, 105);
    expect(go('by_feel', st(100), sets([6, 6, 6], 100, effort: [1, 2, 1])).workKg, 102.5);
    expect(go('by_feel', st(100), sets([6, 6, 6], 100, effort: [2, 2, 2])).workKg, 102.5);
    expect(go('by_feel', st(100), sets([6, 6, 6], 100, effort: [1, 3, 2])).workKg, 100);
    expect(go('by_feel', st(100), sets([8, 8, 8], 100, effort: [1, 1, 4])).workKg, 100);
    // no taps: Steady
    expect(go('by_feel', st(100), n(3, 100, 8)).workKg, 102.5);
    expect(go('by_feel', st(100), n(3, 100, 6)).workKg, 100);
    // short of the range: a miss, whatever the taps
    final m1 = go('by_feel', st(100), sets([6, 6, 3], 100, effort: [1, 1, 1]));
    expect(m1.workKg, 100);
    expect(m1.misses, 1);
    expect(go('by_feel', m1, sets([6, 6, 3], 100, effort: [1, 1, 1])).workKg, 90);
    expect(go('by_feel', st(lb(225)), sets([6, 6, 6], lb(225), effort: [1, 1, 1]), u: Unit.lb).workKg, inLb(235));
  });

  test('total_reps: all sets together reach sets x top', () {
    expect(go('total_reps', st(100), n(3, 100, 8)).workKg, 102.5);
    expect(go('total_reps', st(100), sets([10, 8, 6], 100)).workKg, 102.5, reason: 'one set short, total 24');
    final same = go('total_reps', st(100), sets([8, 8, 7], 100));
    expect(same.workKg, 100);
    expect(same.misses, 0);
    final m1 = go('total_reps', st(100), sets([5, 5, 4], 100));
    expect(m1.misses, 1);
    expect(go('total_reps', m1, sets([5, 5, 4], 100)).workKg, 90);
    expect(go('total_reps', st(lb(225)), sets([9, 8, 7], lb(225)), u: Unit.lb).workKg, inLb(230));
  });

  test('russian80: 6x2 up to 6x6, then max +5% and back to 6x2 (kg)', () {
    // no max yet: today's sets find it
    expect(target('russian80', null)!.kg, isNull);
    var s = go('russian80', st(100), n(3, 100, 3));
    expect(s.tm, closeTo(110, 1e-9));
    expect(s.workReps, 2);
    expect(s.workKg, 87.5);
    var t = target('russian80', s)!;
    expect(t.kg, 87.5);
    expect(t.reps, 2);
    expect(methodSetsReps('russian80'), isTrue);
    for (var lvl = 2; lvl < 6; lvl++) {
      s = go('russian80', s, n(6, 87.5, lvl));
      expect(s.workReps, lvl + 1);
      expect(s.tm, closeTo(110, 1e-9));
      expect(target('russian80', s)!.reps, lvl + 1);
    }
    s = go('russian80', s, n(6, 87.5, 6));
    expect(s.tm, closeTo(115.5, 1e-9));
    expect(s.workReps, 2);
    expect(s.workKg, 92.5);
    t = target('russian80', s)!;
    expect(t.kg, 92.5);
    expect(t.reps, 2);
  });

  test('russian80: two misses take the max down 5%; 5 sets is not 6', () {
    final s = st(88, tm: 110, reps: 4);
    final m1 = go('russian80', s, sets([4, 4, 4, 4, 4, 3], 87.5));
    expect(m1.workReps, 4);
    expect(m1.misses, 1);
    expect(m1.tm, 110);
    final m2 = go('russian80', m1, sets([4, 4, 4, 4, 3, 3], 87.5));
    expect(m2.tm, closeTo(104.5, 1e-9));
    expect(m2.workReps, 2);
    expect(m2.misses, 0);
    expect(m2.workKg, 82.5); // 83.6 -> 82.5
    final five = go('russian80', s, n(5, 87.5, 4));
    expect(five.workReps, 4);
    expect(five.misses, 1);
    // a done workout clears a miss
    expect(go('russian80', m1, n(6, 87.5, 4)).misses, 0);
  });

  test('russian80 in lb', () {
    var s = LiftState(exerciseId: 'bench_press', workKg: lb(240), tm: lb(300), workReps: 6);
    s = go('russian80', s, n(6, lb(240), 6), u: Unit.lb);
    expect(toUnit(s.tm!, Unit.lb), closeTo(315, 1e-6));
    expect(s.workKg, inLb(250)); // 252 lb -> 250
    expect(target('russian80', s, u: Unit.lb)!.kg, inLb(250));
  });

  test('russian80: a first workout laid out from the history max keeps that max', () {
    final t = target('russian80', null, best: 125)!;
    expect(t.kg, 100);
    expect(t.reps, 2);
    final first = LiftState(exerciseId: 'bench_press', workKg: 100, misses: 1);
    final s = go('russian80', first, n(6, 100, 2), hist: 125);
    expect(s.tm, 125, reason: 'not the 6x2 at 80%, which works out ~15% lower');
    expect(s.workReps, 3, reason: 'that workout was the 6x2');
    expect(s.workKg, 100);
    // short on the first one: one miss only (misses from the old method do not count)
    final short = go('russian80', first, sets([2, 2, 2, 2, 2, 1], 100), hist: 125);
    expect(short.tm, 125);
    expect(short.misses, 1);
    expect(short.workReps, 2);
  });

  test('pct_max: a fixed % of the max, the max rises a step at the top, never on its own', () {
    expect(target('pct_max', null)!.kg, isNull);
    final t = target('pct_max', st(70, tm: 100))!;
    expect(t.kg, 75);
    expect(t.tm, 100);
    expect(target('pct_max', st(70, tm: 100), pct: 80)!.kg, 80);
    // first: the max from today's sets
    final f = go('pct_max', st(75), n(3, 75, 8));
    expect(f.tm, closeTo(95, 1e-9));
    // top of the range: one step on the max
    final up = go('pct_max', st(75, tm: 100), n(3, 75, 8));
    expect(up.tm, 102.5);
    expect(up.workKg, 77.5); // 76.875
    // in the range: same max, many times over
    var s = st(75, tm: 100);
    for (var i = 0; i < 5; i++) {
      s = go('pct_max', s, n(3, 75, 6));
      expect(s.tm, 100);
      expect(s.workKg, 75);
    }
    // a short day never lowers the max
    expect(go('pct_max', st(75, tm: 100), n(3, 75, 2)).tm, 100);
    // a big set lifts the max to it
    expect(go('pct_max', st(75, tm: 100), [...n(2, 75, 8), ...n(1, 90, 8)]).tm, closeTo(114, 1e-9));
    // lb
    final l = go('pct_max', LiftState(exerciseId: 'bench_press', workKg: lb(225), tm: lb(300)), n(3, lb(225), 8), u: Unit.lb);
    expect(toUnit(l.tm!, Unit.lb), closeTo(305, 1e-6));
    expect(l.workKg, inLb(230)); // 228.75 -> 230
    // laid out from the history max: keeps it
    expect(go('pct_max', st(75), n(3, 75, 6), hist: 100).tm, 100);
  });

  test('waves: light 70%x8, medium 80%x5, heavy 87.5%x3; a good heavy day adds a step', () {
    var s = st(70, tm: 100);
    var t = target('waves', s)!;
    expect((t.kg, t.reps), (70.0, 8));
    s = go('waves', s, n(3, 70, 8));
    expect(s.stage, 1);
    t = target('waves', s)!;
    expect((t.kg, t.reps), (80.0, 5));
    expect(s.workKg, 80);
    s = go('waves', s, n(3, 80, 5));
    expect(s.stage, 2);
    t = target('waves', s)!;
    expect((t.kg, t.reps), (87.5, 3));
    final short = go('waves', s, sets([3, 3, 2], 87.5));
    expect(short.tm, 100);
    expect(short.stage, 0);
    expect(short.workKg, 70);
    s = go('waves', s, n(3, 87.5, 3));
    expect(s.tm, 102.5);
    expect(s.stage, 0);
    expect(s.workKg, 72.5); // 71.75
    expect(target('waves', s)!.reps, 8);
    // light and medium days never move the max, even when short
    expect(go('waves', st(70, tm: 100), n(3, 70, 4)).tm, 100);
    expect(methodSetsReps('waves'), isTrue);
  });

  test('waves: first workout and lb', () {
    // no max yet: today's sets find it, the wave goes on with the medium day
    final f = go('waves', st(100), n(3, 100, 5));
    expect(f.tm, closeTo(100 * (1 + 5 / 30), 1e-9));
    expect(f.stage, 1);
    // laid out (light) from the history max: keeps it
    final h = go('waves', st(70), n(3, 70, 8), hist: 100);
    expect(h.tm, 100);
    expect(h.stage, 1);
    expect(h.workKg, 80);
    // lb heavy day: one 5 lb step
    final l = go('waves', LiftState(exerciseId: 'bench_press', workKg: lb(262.5), tm: lb(300), stage: 2), n(3, lb(265), 3), u: Unit.lb);
    expect(toUnit(l.tm!, Unit.lb), closeTo(305, 1e-6));
    expect(l.workKg, inLb(215)); // 213.5 -> 215
  });

  test('top_backoff: top set, the rest at 85%; up when the top set hits the top', () {
    final t = target('top_backoff', st(100))!;
    expect(t.perSet, [100, 85, 85]);
    expect(t.kg, 100);
    expect(target('top_backoff', st(100), n: 1), isNull, reason: 'one set: a plain target');
    expect(go('top_backoff', st(100), [...n(1, 100, 8), ...n(2, 85, 5)]).workKg, 102.5);
    expect(go('top_backoff', st(100), [...n(1, 100, 6), ...n(2, 85, 10)]).workKg, 100);
    final m1 = go('top_backoff', st(100), [...n(1, 100, 4), ...n(2, 85, 10)]);
    expect(m1.misses, 1);
    expect(go('top_backoff', m1, [...n(1, 100, 4), ...n(2, 85, 10)]).workKg, 90);
    expect(target('top_backoff', st(lb(200)), u: Unit.lb)!.perSet, [inLb(200), inLb(170), inLb(170)]);
  });

  test('pyramid: lightest first, 7.5% steps up to the work weight', () {
    final t = target('pyramid', st(100))!;
    expect(t.perSet, [85, 92.5, 100]);
    expect(go('pyramid', st(100), [...n(1, 85, 8), ...n(1, 92.5, 8), ...n(1, 100, 8)]).workKg, 102.5);
    expect(go('pyramid', st(100), [...n(1, 85, 12), ...n(1, 92.5, 10), ...n(1, 100, 7)]).workKg, 100);
    final m1 = go('pyramid', st(100), [...n(1, 85, 8), ...n(1, 92.5, 8), ...n(1, 100, 4)]);
    expect(m1.misses, 1);
    expect(target('pyramid', st(lb(200)), u: Unit.lb)!.perSet, [inLb(170), inLb(185), inLb(200)]);
  });

  test('reverse_pyramid: heaviest first, 10% lighter each', () {
    final t = target('reverse_pyramid', st(100))!;
    expect(t.perSet, [100, 90, 80]);
    expect(t.kg, 100);
    expect(go('reverse_pyramid', st(100), [...n(1, 100, 8), ...n(1, 90, 6), ...n(1, 80, 6)]).workKg, 102.5);
    expect(go('reverse_pyramid', st(100), [...n(1, 100, 7), ...n(1, 90, 10), ...n(1, 80, 12)]).workKg, 100);
    final m1 = go('reverse_pyramid', st(100), [...n(1, 100, 3), ...n(1, 90, 8), ...n(1, 80, 8)]);
    expect(go('reverse_pyramid', m1, [...n(1, 100, 3), ...n(1, 90, 8), ...n(1, 80, 8)]).workKg, 90);
    expect(target('reverse_pyramid', st(lb(200)), u: Unit.lb)!.perSet, [inLb(200), inLb(180), inLb(160)]);
    expect(go('reverse_pyramid', st(lb(200)), [...n(1, lb(200), 8), ...n(1, lb(180), 8)], u: Unit.lb).workKg, inLb(205));
  });

  test('the per-exercise method wins over the default; run() puts the rules back', () {
    progressRules = const ProgressRules(method: 'double', scheme: {'bench_press': 'fast'});
    expect(methodFor('bench_press'), 'fast');
    expect(methodFor('squat'), 'double');
    final before = progressRules;
    expect(nextLiftBy(st(100), bench, n(3, 100, 8), Unit.kg, repLow: lo, repHigh: hi).workKg, 105);
    expect(identical(progressRules, before), isTrue);
    progressRules = const ProgressRules(method: 'fast', scheme: {'bench_press': 'linear'});
    expect(nextLiftBy(st(100), bench, n(3, 100, 5), Unit.kg, repLow: lo, repHigh: hi).workKg, 102.5);
    // the default 'linear' reaches the engine even with no per-exercise entry
    progressRules = const ProgressRules(method: 'linear');
    expect(nextLiftBy(st(100), bench, n(3, 100, 5), Unit.kg, repLow: lo, repHigh: hi).workKg, 102.5);
    expect(progressRules.scheme, isEmpty, reason: 'the swap did not leak');
    // methods outside the plain set leave the global alone too
    for (final m in methods) {
      progressRules = ProgressRules(method: m.id);
      final b = progressRules;
      nextLiftBy(st(100, tm: 100), bench, n(6, 100, 8), Unit.kg, repLow: lo, repHigh: hi);
      expect(identical(progressRules, b), isTrue, reason: m.id);
    }
  });

  test('bodyweight lifts keep climbing reps first, whatever the method (Keep my weights keeps them too)', () {
    for (final m in methods) {
      if (m.id == 'keep') {
        // batch C #6: the one way that never moves anything; its reps stay put (batch_c_test)
        progressRules = const ProgressRules(method: 'keep');
        expect(nextLiftBy(LiftState(exerciseId: 'pull_up', workKg: 0, workReps: 6), pull, sets([6, 6, 6], 0, id: 'pull_up'), Unit.kg, repLow: 6, repHigh: 10).workReps, 6);
        continue;
      }
      progressRules = ProgressRules(method: m.id);
      expect(methodTarget(m.id, LiftState(exerciseId: 'pull_up', workKg: 0, workReps: 6, tm: 100), pull, 3, 6, 10, 100, 1, Unit.kg), isNull, reason: m.id);
      final s = nextLiftBy(LiftState(exerciseId: 'pull_up', workKg: 0, workReps: 6), pull, sets([6, 6, 6], 0, id: 'pull_up'), Unit.kg, repLow: 6, repHigh: 10);
      expect(s.workReps, 7, reason: m.id);
      expect(s.workKg, 0, reason: m.id);
    }
  });

  test('no sets: nothing changes', () {
    final s = st(100, tm: 100);
    for (final m in methods) {
      progressRules = ProgressRules(method: m.id);
      expect(identical(nextLiftBy(s, bench, const [], Unit.kg), s), isTrue, reason: m.id);
    }
  });
}
