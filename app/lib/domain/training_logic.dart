import 'exercise.dart';
import 'units.dart';

/// Training logic of wave 2, group H (competitor gaps B7, B8, B9, B11). Plain functions, no
/// state: the screens and AppState call them, each behind its own switch or way.

// ---------- B7: effort targets ----------

/// Reps left in the tank that one logged set shows: its RPE when one was saved (10 = none left),
/// else its effort tap (Easy about 4, Good 2, Hard 1, All-out 0); null when neither is known.
double? leftOf(SetLog x) => x.rpe != null ? (10 - x.rpe!).clamp(0, 6).toDouble() : leftOfEffort(x.effort);

/// The effort tap (1 easy, 2 good, 3 hard, 4 all-out) as reps left in the tank.
double? leftOfEffort(int? effort) => switch (effort) { 1 => 4, 2 => 2, 3 => 1, 4 => 0, _ => null };

/// B7: a block that gets harder week by week. Reps left in the tank for week [week] of the plan
/// (1 = first): about 3 in the block's first week, down to 0-1 (0.5 here) in its last hard week.
/// With deloads every [deloadEvery] weeks the block is that long and its last week is the deload
/// (null: no effort target that week). With deloads off a block is 5 hard weeks.
double? blockLeftFor(int week, int deloadEvery) {
  final len = deloadEvery > 0 ? deloadEvery : 5;
  final hard = deloadEvery > 0 ? deloadEvery - 1 : 5;
  final w = (week - 1) % len;
  if (w >= hard) return null; // the deload week
  if (hard <= 1) return 2;
  final t = 3 - 2.5 * w / (hard - 1);
  return t < 1 ? 0.5 : t.roundToDouble();
}

/// "2 reps left in the tank", "0-1 reps left in the tank".
String leftWords(double t) => t < 1 ? '0-1 reps left in the tank' : (t.round() == 1 ? '1 rep left in the tank' : '${t.round()} reps left in the tank');

// ---------- B8: the next set moves up as well as down ----------

/// One step up (+1), down (-1) or none (0) for the next set after a set of [reps] in the range
/// [lo]-[hi]. [left]: reps left in the tank (from an effort tap or an RPE), [target]: the reps left
/// the set aimed for (B7), null when not known.
/// - past the top of the range: up, unless the set was harder than its target
/// - with a target: 2+ more left than it asked: up; 2+ fewer (and not past the range): down
/// - with no target: an Easy set in the range: up (All-out and short is the old rule, kept apart)
int nextSetNudge({required int reps, required int lo, required int hi, double? left, double? target}) {
  if (reps > hi) return left != null && target != null && left < target ? 0 : 1;
  if (left == null) return 0;
  if (target != null) {
    final t = target < 1 ? 0.5 : target;
    if (left >= t + 2 && reps >= lo) return 1;
    if (left <= t - 2) return -1;
    return 0;
  }
  return left >= 4 && reps >= lo ? 1 : 0;
}

// ---------- B9: a top set at RPE 8 and back-off sets ----------

/// Reps left the top set aims for (RPE 8).
const topLeft = 2;

/// The back-off sets' share of the top set's weight that today's max gives.
const backoffShare = 0.9;

/// The weight for [reps] with [left] reps left in the tank from an estimated max (kg): the max
/// formula run backwards (Epley or Brzycki, as set).
double weightFor(double maxKg, int reps, {int left = topLeft}) {
  final f = e1rm(1, reps + left);
  return f <= 0 ? 0 : maxKg / f;
}

/// Today's estimated max from the top set: its weight for its reps plus the reps left (from the
/// RPE or effort tap; [topLeft] when not told). 0 for a set with no reps.
double todaysMax(SetLog top, {double? left}) {
  if (top.reps <= 0 || top.kg <= 0) return 0;
  final l = (left ?? leftOf(top) ?? topLeft.toDouble()).round().clamp(0, 6);
  return e1rm(top.kg, top.reps + l);
}

/// The back-off weight (kg, not rounded) from today's top set: [backoffShare] of the weight that
/// today's max gives for [reps] at RPE 8.
double backoffKg(SetLog top, int reps, {double? left}) => weightFor(todaysMax(top, left: left), reps) * backoffShare;

// ---------- B11: one lift's estimated max falls ----------

/// The best estimated max of each workout of a lift, oldest first, from its counted sets.
List<double> sessionBests(List<SetLog> sets) {
  final order = <String>[];
  final best = <String, double>{};
  for (final x in sets) {
    if (!x.counts || x.reps <= 0 || x.kg <= 0) continue;
    if (!best.containsKey(x.sessionId)) order.add(x.sessionId);
    final v = e1rm(x.kg, x.reps);
    if (v > (best[x.sessionId] ?? 0)) best[x.sessionId] = v;
  }
  return [for (final k in order) best[k]!];
}

/// B11: the lift's estimated max fell two workouts in a row, by 3% or more in all: time for a
/// lighter week for it, before reps start being missed. [bests]: oldest first, today last.
bool maxFalling(List<double> bests) {
  if (bests.length < 3) return false;
  final a = bests[bests.length - 3], b = bests[bests.length - 2], c = bests.last;
  return a > 0 && b < a - 0.01 && c < b - 0.01 && c <= a * 0.97;
}
