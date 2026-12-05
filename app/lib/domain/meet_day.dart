import 'meet_prep.dart';

/// Meet Day mode (wave 3 D1): the day of the meet itself, on top of the meet count-back (B13).
/// Pure maths, no AI and no network: the warm-up room clock, the 9 attempt cards whose 2nd and
/// 3rd attempts are picked again from how the last one went, and the new maxes afterwards.
/// Timings are estimates (about a minute per attempt); the lifter shifts them by hand.

/// How an attempt went. Three kinds of good (to pick the next one) and a no lift.
enum AttemptResult { easy, good, grind, miss }

const attemptResultLabel = {
  AttemptResult.easy: 'Good, easy',
  AttemptResult.good: 'Good',
  AttemptResult.grind: 'Good, slow',
  AttemptResult.miss: 'No lift',
};

/// A meet loads in 2.5 kg steps.
double meetRound(double kg) => (kg / 2.5).roundToDouble() * 2.5;
double meetDown(double kg) => (kg / 2.5).floorToDouble() * 2.5;

/// The next attempt after attempt [n] (1 or 2) at [kg] went [r]. [planned] is the pick made
/// before the meet for the next attempt ([attemptPicks]). Rules (our own, in the usual style):
/// - no lift: take the same weight again;
/// - slow: a small step, at most the plan (2nd: about +2.5%, 3rd: +2.5 kg);
/// - good: the plan, and always at least 2.5 kg more;
/// - easy: the plan or a bigger jump (2nd: about +7%, 3rd: about +5%), whichever is more.
double nextAttempt(int n, double kg, AttemptResult r, double planned) {
  final up = kg + 2.5;
  double atLeastUp(double v) => v < up ? up : v;
  switch (r) {
    case AttemptResult.miss:
      return kg;
    case AttemptResult.grind:
      final small = n == 1 ? atLeastUp(meetDown(kg * 1.025)) : up;
      return planned >= up && small > planned ? planned : small;
    case AttemptResult.good:
      return atLeastUp(planned);
    case AttemptResult.easy:
      final big = meetRound(kg * (n == 1 ? 1.07 : 1.05));
      return atLeastUp(big > planned ? big : planned);
  }
}

/// One warm-up in the warm-up room: [kg] for [reps], [before] minutes before the opener.
typedef MeetWarmup = ({double kg, int reps, int before});

/// The warm-up ladder to an opener, as % of the opener, reps, and minutes before the opener:
/// the bar, then up to about 93% with the last one about 7 minutes before the opener.
const _ladder = [(0.0, 5, 40), (0.40, 5, 34), (0.55, 3, 29), (0.70, 2, 23), (0.80, 1, 17), (0.87, 1, 12), (0.93, 1, 7)];

/// Warm-ups for an [openerKg] on a [barKg] bar. [round] gives the weight you can load (the
/// gym's plates; 2.5 kg steps if not given). Nothing under the bar, no repeats, nothing at or
/// over the opener.
List<MeetWarmup> meetWarmups(double openerKg, double barKg, {double Function(double kg)? round}) {
  final rd = round ?? meetRound;
  final out = <MeetWarmup>[];
  for (final (p, reps, before) in _ladder) {
    final kg = p == 0 ? barKg : rd(openerKg * p);
    if (kg < barKg - 0.01 || kg >= openerKg - 0.01) continue;
    if (out.isNotEmpty && kg <= out.last.kg + 0.01) continue;
    out.add((kg: kg, reps: reps, before: before));
  }
  return out;
}

/// About a minute per attempt on the platform.
const minutesPerAttempt = 1;

/// When your opener comes: the flight starts at [flightStart] and you lift [place]th of the
/// flight in the first round, plus a manual [shift] in minutes (late: +, early: -).
DateTime openerTime(DateTime flightStart, int place, {int shift = 0}) =>
    flightStart.add(Duration(minutes: (place - 1).clamp(0, 99) * minutesPerAttempt + shift));

/// When attempt [n] (1-3) comes: one round of the flight ([lifters] attempts) after the last.
DateTime attemptTime(DateTime opener, int n, int lifters) => opener.add(Duration(minutes: (n - 1) * lifters.clamp(1, 99) * minutesPerAttempt));

/// The warm-ups with their clock times.
List<({DateTime at, double kg, int reps})> warmupSchedule(DateTime opener, List<MeetWarmup> w) => [
      for (final x in w) (at: opener.subtract(Duration(minutes: x.before)), kg: x.kg, reps: x.reps),
    ];

/// "14:05".
String hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// A flight start for each lift when only the first is known: the next lift starts after
/// three rounds of the flight and a 15-minute break (an estimate; set the real times).
int nextFlightStart(int startMins, int lifters) => startMins + 3 * lifters.clamp(1, 99) * minutesPerAttempt + 15;

/// One of the nine attempts.
class MeetAttempt {
  final String lift;
  final int n; // 1-3
  final double kg;
  final AttemptResult? result;
  const MeetAttempt(this.lift, this.n, this.kg, [this.result]);

  MeetAttempt withKg(double v) => MeetAttempt(lift, n, v, result);
  MeetAttempt withResult(AttemptResult? r) => MeetAttempt(lift, n, kg, r);

  Map<String, dynamic> toJson() => {'l': lift, 'n': n, 'kg': kg, if (result != null) 'r': result!.name};
  static MeetAttempt? fromJson(Object? j) {
    if (j is! Map) return null;
    final l = j['l'], n = j['n'], kg = j['kg'];
    if (l is! String || n is! int || kg is! num || n < 1 || n > 3) return null;
    final r = j['r'];
    return MeetAttempt(l, n, kg.toDouble(), r is String ? AttemptResult.values.where((x) => x.name == r).firstOrNull : null);
  }
}

/// Everything about the day, kept in kv 'meet_day' (only on the phone, not in backups).
class MeetDay {
  final Map<String, int> start; // lift -> its flight's start, minutes after midnight
  final int lifters; // lifters in the flight
  final int place; // your place in the flight's first round (1 = first)
  final int shift; // minutes the day runs late (+) or early (-)
  final Map<String, double> max; // the 1-rep max going in, kg
  final List<MeetAttempt> attempts; // 9: squat 1-3, bench 1-3, deadlift 1-3

  const MeetDay({required this.start, this.lifters = 12, this.place = 1, this.shift = 0, required this.max, required this.attempts});

  /// A new day from the 1-rep maxes: the openers, seconds and thirds of [attemptPicks]; the
  /// squat flight at [squatStart] (minutes after midnight) and the others after it.
  factory MeetDay.fresh(Map<String, double> max, {int squatStart = 10 * 60, int lifters = 12}) {
    final b = nextFlightStart(squatStart, lifters), d = nextFlightStart(b, lifters);
    return MeetDay(
      start: {'back_squat': squatStart, 'bench_press': b, 'deadlift': d},
      lifters: lifters,
      max: max,
      attempts: [
        for (final l in meetLifts)
          if (max[l] != null) ...[
            MeetAttempt(l, 1, attemptPicks(max[l]!).opener),
            MeetAttempt(l, 2, attemptPicks(max[l]!).second),
            MeetAttempt(l, 3, attemptPicks(max[l]!).third),
          ],
      ],
    );
  }

  MeetDay copyWith({Map<String, int>? start, int? lifters, int? place, int? shift, Map<String, double>? max, List<MeetAttempt>? attempts}) => MeetDay(
        start: start ?? this.start,
        lifters: lifters ?? this.lifters,
        place: place ?? this.place,
        shift: shift ?? this.shift,
        max: max ?? this.max,
        attempts: attempts ?? this.attempts,
      );

  MeetAttempt? attempt(String lift, int n) => attempts.where((a) => a.lift == lift && a.n == n).firstOrNull;

  /// Records how attempt [n] of [lift] went and picks the next one of that lift again.
  MeetDay record(String lift, int n, AttemptResult? r) {
    final cur = attempt(lift, n);
    if (cur == null) return this;
    var l = [for (final a in attempts) a.lift == lift && a.n == n ? a.withResult(r) : a];
    final next = attempt(lift, n + 1);
    if (r != null && next != null && next.result == null && max[lift] != null) {
      final p = attemptPicks(max[lift]!);
      final planned = n == 1 ? p.second : p.third;
      l = [for (final a in l) a.lift == lift && a.n == n + 1 ? a.withKg(nextAttempt(n, cur.kg, r, planned)) : a];
    }
    return copyWith(attempts: l);
  }

  MeetDay setKg(String lift, int n, double kg) => copyWith(attempts: [for (final a in attempts) a.lift == lift && a.n == n ? a.withKg(kg < 0 ? 0 : kg) : a]);

  /// The next attempt to take (the first with no result), or null when all are done.
  MeetAttempt? get next => attempts.where((a) => a.result == null).firstOrNull;

  /// Flight start of [lift] as a time on [day].
  DateTime flightStart(String lift, DateTime day) {
    final m = start[lift] ?? 10 * 60;
    return DateTime(day.year, day.month, day.day, m ~/ 60, m % 60);
  }

  DateTime openerAt(String lift, DateTime day) => openerTime(flightStart(lift, day), place, shift: shift);

  Map<String, dynamic> toJson() => {
        'start': start,
        'lifters': lifters,
        'place': place,
        'shift': shift,
        'max': max,
        'attempts': [for (final a in attempts) a.toJson()],
      };

  /// Null for anything broken (then the screen starts a fresh day).
  static MeetDay? fromJson(Object? j) {
    try {
      if (j is! Map) return null;
      final st = <String, int>{for (final e in (j['start'] as Map).entries) e.key as String: (e.value as num).toInt()};
      final mx = <String, double>{for (final e in (j['max'] as Map).entries) e.key as String: (e.value as num).toDouble()};
      final at = [for (final a in (j['attempts'] as List)) MeetAttempt.fromJson(a)];
      if (at.any((a) => a == null)) return null;
      return MeetDay(
        start: st,
        lifters: ((j['lifters'] as num?) ?? 12).toInt().clamp(1, 99),
        place: ((j['place'] as num?) ?? 1).toInt().clamp(1, 99),
        shift: ((j['shift'] as num?) ?? 0).toInt().clamp(-120, 240),
        max: mx,
        attempts: [for (final a in at) a!],
      );
    } catch (_) {
      return null;
    }
  }
}

/// The best good attempt of each lift (kg); lifts with none are left out.
Map<String, double> meetBests(List<MeetAttempt> l) {
  final out = <String, double>{};
  for (final a in l) {
    if (a.result == null || a.result == AttemptResult.miss) continue;
    if (a.kg > (out[a.lift] ?? 0)) out[a.lift] = a.kg;
  }
  return out;
}

/// The meet total (kg), or null until every lift has a good attempt.
double? meetTotal(List<MeetAttempt> l) {
  final b = meetBests(l);
  if (!meetLifts.every(b.containsKey)) return null;
  return meetLifts.fold<double>(0, (a, x) => a + b[x]!);
}

/// The new 1-rep max to offer for a lift after the meet: the best good attempt, or the max it
/// came in with when that was higher (a bad day does not lower a max on its own).
double? newMaxAfter(String lift, List<MeetAttempt> l, double? before) {
  final b = meetBests(l)[lift];
  if (b == null) return null;
  return before != null && before > b ? before : b;
}
