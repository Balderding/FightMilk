import 'exercise.dart';
import 'progression.dart';
import 'training_logic.dart';
import 'units.dart';

/// Ways for the weight to go up (2026-11-30). One is the default (Settings → Progression); any
/// exercise can use its own (its plan sheet). Programs with their own lift rules keep those, and
/// bodyweight lifts keep climbing reps first.
class Method {
  final String id;
  final String name;
  final String about;
  const Method(this.id, this.name, this.about);
}

const methods = <Method>[
  Method('double', 'Steady', 'Work up to the top of the rep range on every set, then add one step and start at the bottom again (double progression).'),
  Method('slow', 'Slow', 'Like Steady, but waits for two workouts in a row at the top of the range before adding weight.'),
  Method('fast', 'Fast', 'Like Steady, but adds two steps at a time.'),
  Method('linear', 'Every workout', 'Adds one step every workout in which every set reaches the bottom of the rep range. Good for beginners and big lifts.'),
  Method('reps_first', 'Reps first, then weight', 'One more rep each workout (on every set) until the top of the range, then one step more and back to the bottom.'),
  Method('small', 'Small steps', 'Like Steady, but adds half a step (small add-on plates or magnets). Good for small muscles and machines with add-on weights.'),
  Method('percent', '+2.5% at a time', 'Like Steady, but each jump is 2.5% of the weight (at least one step), so heavy lifts take bigger jumps and light ones smaller.'),
  Method('by_feel', 'By feel', 'Uses your Easy / Good / Hard taps: all Easy adds two steps, Easy or Good adds one, Hard keeps the weight, All-out keeps it too.'),
  Method('total_reps', 'Total reps goal', 'Adds weight when the reps of all sets together reach the goal (sets × the top of the range), even if one set was short.'),
  Method('russian80', 'Russian 80%', '80% of your estimated max for 6 sets. Starts at 6×2 and adds a rep to every set each workout up to 6×6; then the max goes up 5% and it starts again at 6×2.'),
  Method('pct_max', 'Fixed % of my max', 'Every set at a fixed % of your estimated max (Settings → Progression). The max is worked out from your best sets, and goes up a step when every set reaches the top of the range.'),
  Method('waves', 'Waves (light, medium, heavy)', 'Three workouts in a row: light 70%×8, medium 80%×5, heavy 87.5%×3 of your estimated max. A good heavy day adds a step to the max and the wave starts again.'),
  Method('top_backoff', 'Top set + back-off sets', 'One heavy top set, then the other sets at 85% of it. The top set moves up when it reaches the top of the range.'),
  Method('pyramid', 'Pyramid (up)', 'Each set heavier than the last: the last set is the work weight, the ones before 7.5% lighter each. Moves up when the heaviest set reaches the top of the range.'),
  Method('reverse_pyramid', 'Reverse pyramid', 'Heaviest set first, then 10% lighter each set. Moves up when the first set reaches the top of the range.'),
  // COMPETITOR A2 / #6: the app never moves the weight; you change it yourself on the workout screen
  Method('keep', 'Keep my weights', 'The app never moves the weight: next time starts at the weight you last lifted. Change it yourself on the workout screen whenever you like. Bodyweight lifts keep their reps too.'),
  // COMPETITOR B9: today's top set sets the back-offs (JuggernautAI-style)
  Method('top_rpe', 'Top set at RPE 8 + back-offs', 'One top set at the bottom of the rep range with about 2 reps left in the tank (RPE 8), worked out from your estimated max. The back-off sets after it come from how the top set went today: 90% of what today’s max gives. Each top set updates the max.'),
];

/// #6: the only ways shown in Simple mode (any other way already picked still shows and works).
const simpleMethods = ['double', 'linear', 'keep'];

/// The ways to show: all of them, or in Simple mode the three simple ones plus [current] if it is
/// another one (so a choice made before is never hidden).
List<String> methodChoices({required bool simple, String? current}) => simple
    ? [...simpleMethods, if (current != null && methodById.containsKey(current) && !simpleMethods.contains(current)) current]
    : [for (final m in methods) m.id];

/// Bug 18: the old slow / steady / fast speed follows the default way (it is not a setting of its
/// own anywhere on screen). Program "reps first" rules and the explanations still read it.
String speedOf(String method) => method == 'slow' || method == 'fast' ? method : 'steady';

final methodById = {for (final m in methods) m.id: m};

/// The method used for one exercise: its own, or the default.
String methodFor(String exerciseId) => progressRules.scheme[exerciseId] ?? progressRules.method;

const _tmMethods = {'russian80', 'pct_max', 'waves'};

/// The method reads [methodTarget]'s `best` (the history's best max): only the max methods do,
/// so for the others a lift's whole history need not be read for it (item #6).
bool methodReadsBest(String m) => _tmMethods.contains(m) || m == 'top_rpe';
const _waves = [(0.70, 8, 'light'), (0.80, 5, 'medium'), (0.875, 3, 'heavy')];

/// True when the method sets its own sets and reps for the day (the workout is laid out by it).
bool methodSetsReps(String m) => m == 'russian80' || m == 'waves';

/// Today's weights for a lift by its method. [st] is the lift's state (null = never progressed),
/// [best] the best estimated max from its history (0 = none). Null = not a method that changes
/// the plain target; [sets] the planned number of sets.
({double? kg, int? reps, List<double?>? perSet, double? tm, String? line})? methodTarget(String m, LiftState? st, Exercise e, int sets, int lo, int hi, double best, double factor, Unit u) {
  if (e.bodyweight || e.assisted) return null; // an assisted machine's weight is help, not load: no % of a max
  double r(double x) => _round(x, e, u);
  if (_tmMethods.contains(m)) {
    final tm = st?.tm ?? (best > 0 ? best : null);
    if (tm == null) return (kg: st == null ? null : r(st.workKg * factor), reps: null, perSet: null, tm: null, line: 'No max yet: pick a weight today; the app works your max out from it');
    switch (m) {
      case 'russian80':
        final lvl = (st?.tm == null ? 2 : (st!.workReps ?? 2)).clamp(2, 6);
        return (kg: r(tm * 0.8 * factor), reps: lvl, perSet: null, tm: tm, line: 'Russian 80%: 6×$lvl at 80% of ${fmtWeight(tm, u)} ${unitLabel(u)}');
      case 'waves':
        final w = _waves[(st?.tm == null ? 0 : st!.stage) % 3];
        return (kg: r(tm * w.$1 * factor), reps: w.$2, perSet: null, tm: tm, line: 'Wave, ${w.$3} day: ${w.$2} reps at ${(w.$1 * 100).toStringAsFixed(w.$1 == 0.875 ? 1 : 0)}% of ${fmtWeight(tm, u)} ${unitLabel(u)}');
      default:
        final p = progressRules.pct / 100;
        return (kg: r(tm * p * factor), reps: null, perSet: null, tm: tm, line: '${progressRules.pct}% of your max (${fmtWeight(tm, u)} ${unitLabel(u)})');
    }
  }
  if (m == 'top_rpe') {
    // B9: the top set from the max at RPE 8; back-offs planned at 90% of it (redone after the top set)
    final tm = st?.tm ?? (best > 0 ? best : null);
    if (tm == null) return (kg: st == null ? null : r(st.workKg * factor), reps: null, perSet: null, tm: null, line: 'No max yet: pick a weight for the top set; the app works your max out from it');
    final top = r(weightFor(tm, lo) * factor);
    final ps = <double?>[for (var i = 0; i < sets; i++) i == 0 ? top : r(top * backoffShare)];
    return (kg: top, reps: lo, perSet: sets > 1 ? ps : null, tm: tm, line: 'Top set: $lo reps at RPE 8 (2 left) from your max ${fmtWeight(tm, u)} ${unitLabel(u)}; back-off sets from how it goes');
  }
  if (m == 'small' && st != null) {
    // the half step must survive to the screen (a plain target rounds it back to a whole step)
    return (kg: _roundHalf(st.workKg * factor, e, u), reps: null, perSet: null, tm: null, line: null);
  }
  if (m == 'reps_first' && st != null) {
    return (kg: r(st.workKg * factor), reps: (st.workReps ?? lo).clamp(lo, hi), perSet: null, tm: null, line: null);
  }
  if ((m == 'top_backoff' || m == 'pyramid' || m == 'reverse_pyramid') && st != null && sets > 1) {
    final w = st.workKg * factor;
    final ps = <double?>[
      for (var i = 0; i < sets; i++)
        switch (m) {
          'top_backoff' => i == 0 ? r(w) : r(w * 0.85),
          // never below half the work weight, however many sets
          'pyramid' => r(w * (1 - 0.075 * (sets - 1 - i)).clamp(0.5, 1.0)),
          _ => r(w * (1 - 0.10 * i).clamp(0.5, 1.0)),
        }
    ];
    return (kg: ps.first, reps: null, perSet: ps, tm: null, line: methodById[m]!.name);
  }
  return null;
}

double _round(double x, Exercise e, Unit u) {
  final own = progressRules.stepKg[e.id];
  if (own != null && own > 0) return (x / own + 1e-6).round() * own;
  return roundToStep(x, e.step, u);
}

/// Rounds to half a step (the Small steps method), as seen in the user's unit; returns kg.
double _roundHalf(double x, Exercise e, Unit u) {
  final own = progressRules.stepKg[e.id];
  if (own != null && own > 0) return (x / (own / 2) + 1e-6).round() * own / 2;
  final s = stepIn(e.step, u) / 2;
  return fromUnit((toUnit(x, u) / s + 1e-6).round() * s, u);
}

/// What the next workout looks like after this one, by the lift's method. Programs call
/// [nextLift] themselves; this is for plain plan lifts. [histBest]: the best estimated max from the
/// lift's history (as given to [methodTarget]); the max methods start from it when the lift has
/// no max of its own yet, as today's weights were worked out from it.
LiftState nextLiftBy(LiftState s, Exercise e, List<SetLog> sets, Unit u, {int? repLow, int? repHigh, double histBest = 0}) {
  if (sets.isEmpty || e.cardio) return s; // cardio (C17): nothing to work out
  final m = methodFor(e.id);
  if (m == 'keep') {
    // Keep my weights (#6): what was lifted stays, bodyweight and assisted lifts too
    final worked = sets.map((x) => x.kg).reduce((a, b) => a > b ? a : b);
    return s.copyWith(workKg: worked, misses: 0, tops: 0, why: 'Same weight: Keep my weights is on, so you move it yourself');
  }
  if (e.bodyweight) return nextLift(s, e, sets, u, repLow: repLow, repHigh: repHigh);
  final rules = progressRules;
  ProgressRules as({String? speed, String? scheme}) => ProgressRules(
      speed: speed ?? rules.speed, missesToDrop: rules.missesToDrop, dropPct: rules.dropPct, effort: rules.effort,
      scheme: scheme == null ? rules.scheme : {...rules.scheme, e.id: scheme}, stepKg: rules.stepKg, method: rules.method, pct: rules.pct);
  LiftState run(ProgressRules p) {
    final keep = progressRules;
    progressRules = p;
    try {
      return nextLift(s, e, sets, u, repLow: repLow, repHigh: repHigh);
    } finally {
      progressRules = keep;
    }
  }

  // the plain ones: the existing engine with the right speed
  switch (m) {
    case 'double':
      return run(as(speed: 'steady', scheme: 'double'));
    case 'slow':
    case 'fast':
      return run(as(speed: m, scheme: 'double'));
    case 'linear':
      return run(as(scheme: 'linear'));
  }
  final steady = as(speed: 'steady', scheme: 'double');
  if (e.assisted) return run(steady); // the max, % and pyramid methods assume load; assistance runs the plain way, reversed
  final lo = repLow ?? e.repLow, hi = repHigh ?? e.repHigh;
  final worked = sets.map((x) => x.kg).reduce((a, b) => a > b ? a : b);
  final minReps = sets.map((x) => x.reps).reduce((a, b) => a < b ? a : b);
  final step = rules.stepKg[e.id] ?? stepKg(e.step, u);
  final best = sets.fold<double>(0, (a, x) => e1rm(x.kg, x.reps) > a ? e1rm(x.kg, x.reps) : a);
  // no max of its own yet: the history's best (today was laid out from it), else today's best
  final firstTm = histBest > best ? histBest : best;
  double r(double x) => _round(x, e, u);
  String w(double kg) => '${fmtWeight(kg, u)} ${unitLabel(u)}';
  String plus(double kg) => '+${fmtWeight(kg - worked, u)} ${unitLabel(u)}';
  final drop = rules.missesToDrop.clamp(1, 9);
  LiftState miss(String what) {
    final n = s.misses + 1;
    if (n >= drop) return s.copyWith(workKg: r(worked * (1 - rules.dropPct)), misses: 0, tops: 0, why: '-${(rules.dropPct * 100).round()}%: $drop workouts in a row $what');
    return s.copyWith(workKg: worked, misses: n, tops: 0, why: 'Same weight: $what ($n of $drop before it drops)');
  }

  // the heaviest set's reps (pyramids and top sets are judged on it)
  final topReps = sets.where((x) => x.kg >= worked - 0.01).map((x) => x.reps).reduce((a, b) => a < b ? a : b);

  switch (m) {
    case 'reps_first':
      final target = (s.workReps ?? lo).clamp(lo, hi);
      if (minReps >= hi) {
        final up = r(worked + step);
        return s.copyWith(workKg: up, workReps: lo, misses: 0, why: '${plus(up)} and back to $lo reps: every set hit $hi');
      }
      if (minReps < lo) return miss('short of $lo reps');
      if (minReps >= target) return s.copyWith(workKg: worked, workReps: target + 1, misses: 0, why: 'One more rep next time: every set hit $target');
      return s.copyWith(workKg: worked, workReps: target, misses: 0, why: 'Same: aim for $target on every set (lowest was $minReps)');

    case 'small':
      if (minReps >= hi) {
        final up = _roundHalf(worked + step / 2, e, u);
        return s.copyWith(workKg: up, misses: 0, tops: 0, why: '${plus(up)} (half a step): every set hit $hi');
      }
      return run(steady);

    case 'percent':
      if (minReps >= hi) {
        final a = r(worked * 1.025);
        final up = a > worked + step - 0.01 ? a : r(worked + step);
        return s.copyWith(workKg: up, misses: 0, tops: 0, why: '${plus(up)} (2.5%): every set hit $hi');
      }
      return run(steady);

    case 'by_feel':
      final ef = [for (final x in sets) if (x.effort != null) x.effort!];
      if (ef.isEmpty || minReps < lo) return run(steady);
      if (ef.contains(4)) return s.copyWith(workKg: worked, misses: 0, why: 'Same weight: a set was all-out');
      if (ef.every((x) => x == 1)) {
        final up = r(worked + 2 * step);
        return s.copyWith(workKg: up, misses: 0, why: '${plus(up)}: every set felt easy');
      }
      if (ef.every((x) => x <= 2)) {
        final up = r(worked + step);
        return s.copyWith(workKg: up, misses: 0, why: '${plus(up)}: the sets felt easy or good');
      }
      return s.copyWith(workKg: worked, misses: 0, why: 'Same weight: a set felt hard');

    case 'total_reps':
      final total = sets.fold<int>(0, (a, x) => a + x.reps);
      final goal = sets.length * hi;
      if (total >= goal) {
        final up = r(worked + step);
        return s.copyWith(workKg: up, misses: 0, why: '${plus(up)}: $total reps in all (goal $goal)');
      }
      if (total < sets.length * lo) return miss('under ${sets.length * lo} reps in all');
      return s.copyWith(workKg: worked, misses: 0, why: 'Same weight: $total of $goal reps; get to $goal to move up');

    case 'russian80':
      final tm = s.tm ?? firstTm;
      if (s.tm == null && histBest <= 0) {
        return s.copyWith(tm: tm, workKg: r(tm * 0.8), workReps: 2, misses: 0, why: 'Russian 80%: your max works out at ${w(tm)}; next 6×2 at ${w(r(tm * 0.8))}');
      }
      // a first workout laid out from the history's max was its 6×2
      final lvl = s.tm == null ? 2 : (s.workReps ?? 2).clamp(2, 6);
      final misses = s.tm == null ? 0 : s.misses;
      final done = sets.length >= 6 && minReps >= lvl;
      if (done && lvl >= 6) {
        final t = tm * 1.05;
        return s.copyWith(tm: t, workKg: r(t * 0.8), workReps: 2, misses: 0, why: 'Russian 80%: 6×6 done, max +5% to ${w(t)}; back to 6×2 at ${w(r(t * 0.8))}');
      }
      if (done) return s.copyWith(tm: tm, workKg: r(tm * 0.8), workReps: lvl + 1, misses: 0, why: 'Russian 80%: 6×$lvl done; next 6×${lvl + 1}');
      if (misses + 1 >= 2) {
        final t = tm * 0.95;
        return s.copyWith(tm: t, workKg: r(t * 0.8), workReps: 2, misses: 0, why: 'Russian 80%: short twice, max -5% to ${w(t)}; back to 6×2');
      }
      return s.copyWith(workKg: r(tm * 0.8), workReps: lvl, misses: misses + 1, tm: tm, why: 'Russian 80%: 6×$lvl again (not every rep was done)');

    case 'pct_max':
      var tm = s.tm == null ? firstTm : (best > s.tm! ? best : s.tm!);
      final p = rules.pct / 100;
      if (s.tm != null && minReps >= hi) tm = s.tm! + step > tm ? s.tm! + step : tm;
      final kg = r(tm * p);
      return s.copyWith(tm: tm, workKg: kg, misses: 0, why: '${rules.pct}% of your max ${w(tm)}: ${w(kg)}');

    case 'waves':
      final tm0 = s.tm ?? firstTm;
      final stage = s.tm == null ? 0 : s.stage % 3;
      var tm = tm0;
      var note = '';
      if (s.tm != null && stage == 2) {
        if (minReps >= _waves[2].$2) {
          tm = tm0 + step;
          note = 'heavy day done, max +${fmtWeight(step, u)} ${unitLabel(u)}; ';
        } else {
          note = 'heavy day short, same max; ';
        }
      }
      final next = s.tm == null ? 1 : (stage + 1) % 3;
      final wv = _waves[next];
      return s.copyWith(tm: tm, stage: next, workKg: r(tm * wv.$1), workReps: wv.$2, misses: 0, why: 'Wave: ${note}next a ${wv.$3} day, ${wv.$2} reps at ${w(r(tm * wv.$1))}');

    case 'top_rpe':
      // B9: the top set (the heaviest) gives today's max; the next top set is RPE 8 from it
      final topSet = sets.reduce((a, b) => b.kg > a.kg + 0.01 || ((b.kg - a.kg).abs() <= 0.01 && b.reps > a.reps) ? b : a);
      final mx = todaysMax(topSet);
      if (mx <= 0) return run(steady);
      final next = r(weightFor(mx, lo));
      return s.copyWith(tm: mx, workKg: next, misses: 0, tops: 0, why: 'Top set: today’s max works out at ${w(mx)}; next top set ${w(next)} for $lo at RPE 8');

    case 'top_backoff':
    case 'pyramid':
    case 'reverse_pyramid':
      if (topReps >= hi) {
        final up = r(worked + step);
        return s.copyWith(workKg: up, misses: 0, why: '${plus(up)}: the heaviest set hit $hi');
      }
      if (topReps < lo) return miss('the heaviest set short of $lo reps');
      return s.copyWith(workKg: worked, misses: 0, why: 'Same weight: get the heaviest set to $hi reps (it did $topReps)');
  }
  return run(steady);
}
