import 'exercise.dart';
import 'library.dart';
import 'plan.dart';
import 'units.dart';
import 'volume.dart';

/// Group I of wave 2 (2026-12-03): per-muscle feedback after a session (B10) and the end-of-block
/// review (B12). All worked out on the phone; nothing here needs the AI.

// ---------- B10: per-muscle feedback ----------

/// Pump: 0 low, 1 OK, 2 great. Soreness going into today: 0 none or healed early, 1 healed just
/// in time, 2 still sore. Joints: true = achy or sore.
class MuscleAnswer {
  final int pump, sore;
  final bool joints;
  const MuscleAnswer({this.pump = 1, this.sore = 1, this.joints = false});
}

const pumpWords = ['Low', 'OK', 'Great'];
const soreWords = ['Not sore', 'Just healed', 'Still sore'];

/// One set more (1), the same (0) or one fewer (-1) per workout for this muscle, from one answer.
/// Hurting joints or still sore: fewer. Healed early and a pump that was not great: more. The
/// untouched answer (OK pump, just healed, joints fine) changes nothing.
int feedbackDelta(MuscleAnswer a) {
  if (a.joints || a.sore == 2) return -1;
  if (a.sore == 0 && a.pump < 2) return 1;
  return 0;
}

/// The most a muscle's sets per workout move away from the plan through feedback.
const feedbackMax = 2;

/// A muscle's change from feedback: [off] sets per workout from week [from] on; [prev] before it.
class MuscleAdj {
  final int off, prev, from;
  const MuscleAdj(this.off, this.prev, this.from);

  /// The change that applies in [week].
  int at(int week) => week >= from ? off : prev;

  Map<String, dynamic> toJson() => {'off': off, 'prev': prev, 'from': from};

  static MuscleAdj? fromJson(Object? j) {
    if (j is! Map) return null;
    final o = j['off'], p = j['prev'], f = j['from'];
    if (o is! int || p is! int || f is! int) return null;
    return MuscleAdj(o.clamp(-feedbackMax, feedbackMax), p.clamp(-feedbackMax, feedbackMax), f);
  }
}

/// The new changes after feedback given in [week]: each answered muscle moves at most one set
/// per workout, from next week on (the weekly cap). A second answer in the same week replaces the
/// first one (it starts again from the change before it), so a muscle trained twice a week still
/// moves one set at most.
Map<String, MuscleAdj> applyFeedback(Map<String, MuscleAdj> old, Map<String, MuscleAnswer> answers, int week) {
  final out = {...old};
  for (final e in answers.entries) {
    final cur = old[e.key];
    final base = cur == null ? 0 : (cur.from == week + 1 ? cur.prev : cur.at(week));
    final off = (base + feedbackDelta(e.value)).clamp(-feedbackMax, feedbackMax);
    if (cur == null && off == 0) continue;
    out[e.key] = MuscleAdj(off, base, week + 1);
  }
  return out;
}

/// The muscle a plan item counts for: its exercise's first main muscle.
String? mainMuscle(PlanItem it, Library lib) {
  final e = lib.byId(it.exerciseId);
  return e == null || e.primary.isEmpty ? null : muscleOf(e.primary.first);
}

/// Can feedback (or a block review) change this item's sets? Plain items only (an effort target
/// like "3x8@rpe8" counts as plain): per-set targets, % sets and a second slot of a lift belong
/// to their program.
bool _plain(PlanItem it) => it.evenSets && it.tier.isEmpty;

/// A day with the changes per muscle [offs] made: the last plain exercise of each muscle in the
/// day gets the sets (1-10). Muscles with no plain exercise in the day are left alone.
PlanDay withMuscleSets(PlanDay d, Map<String, int> offs, Library lib) {
  if (offs.values.every((v) => v == 0)) return d;
  final items = [...d.items];
  for (final m in offs.entries) {
    if (m.value == 0) continue;
    for (var i = items.length - 1; i >= 0; i--) {
      if (!_plain(items[i]) || mainMuscle(items[i], lib) != m.key) continue;
      items[i] = items[i].withSets((items[i].sets + m.value).clamp(1, 10));
      break;
    }
  }
  return d.copyWith(items: items);
}

/// The muscles a finished workout trained (main muscles of the exercises with counted sets),
/// in the usual muscle order.
List<String> trainedMuscles(Iterable<SetLog> sets, Library lib) {
  final got = <String>{};
  for (final x in sets) {
    if (!x.counts) continue;
    final e = lib.byId(x.exerciseId);
    if (e != null && e.primary.isNotEmpty) got.add(muscleOf(e.primary.first));
  }
  return [for (final m in volumeMuscles) if (got.contains(m)) m];
}

// ---------- B12: end-of-block review ----------

/// Weeks in one block of [plan]: a program's own weeks, else the deload rhythm, else 5.
int blockWeeks(Plan plan, int deloadEvery) => plan.weeksPerCycle > 1 ? plan.weeksPerCycle : (deloadEvery > 0 ? deloadEvery : 5);

/// Did the week that just started begin a new block (so the last one ended)?
bool blockJustEnded(int weekBefore, int week, int len) => week > weekBefore && week > 1 && (week - 1) % len == 0;

/// One lift in the review: the best estimated max early in the block and late in it.
class LiftReview {
  final String id;
  final double? first, last; // kg, null = no sets in that half
  const LiftReview(this.id, this.first, this.last);

  /// Gain in %, or null without both halves.
  double? get gainPct => first == null || last == null || first! <= 0 ? null : (last! - first!) / first! * 100;

  /// Under 1% better over a whole block (or worse): it has stopped moving.
  bool get stalled => (gainPct ?? 1) < 1;
}

/// The plain lifts of [plan] (each exercise once, in plan order) with their progress over the
/// block from [from] to [to]: the first half against the second half.
List<LiftReview> reviewLifts(Plan plan, List<SetLog> log, Library lib, DateTime from, DateTime to) {
  final mid = from.add(Duration(milliseconds: to.difference(from).inMilliseconds ~/ 2));
  final ids = <String>[];
  for (final d in plan.days) {
    for (final it in d.items) {
      final e = lib.byId(it.exerciseId);
      // assisted machines leave out (wave 3 A): more help is a bigger number, so a gain read as a stall
      if (_plain(it) && e != null && !e.timed && !e.assisted && !ids.contains(it.exerciseId)) ids.add(it.exerciseId);
    }
  }
  final best1 = <String, double>{}, best2 = <String, double>{};
  for (final x in log) {
    if (!x.counts || x.at == null || x.at!.isBefore(from) || x.at!.isAfter(to) || !ids.contains(x.exerciseId)) continue;
    final v = e1rm(x.kg, x.reps);
    if (v <= 0) continue;
    final b = x.at!.isBefore(mid) ? best1 : best2;
    if (v > (b[x.exerciseId] ?? 0)) b[x.exerciseId] = v;
  }
  return [for (final id in ids) LiftReview(id, best1[id], best2[id])];
}

/// The suggested change in sets per workout for each muscle at the end of a block: what feedback
/// learned in the block (the change in force now). Without feedback, nothing.
Map<String, int> learnedSets(Map<String, MuscleAdj> adj, int week) => {for (final e in adj.entries) if (e.value.at(week) != 0) e.key: e.value.at(week)};

/// The plan after a block review: [sets] per muscle baked into every day (the last plain exercise
/// of the muscle in each day), and each lift in [rotate] swapped for its new exercise everywhere
/// it is a plain item. The slot keeps its sets, reps, rest and note.
Plan reviewedPlan(Plan plan, Map<String, int> sets, Map<String, String> rotate, Library lib) {
  PlanDay one(PlanDay d) {
    final x = withMuscleSets(d, sets, lib);
    return x.copyWith(items: [for (final it in x.items) _plain(it) && rotate.containsKey(it.exerciseId) ? it.copyWith(exerciseId: rotate[it.exerciseId]) : it]);
  }

  final days = [for (final d in plan.days) one(d)];
  return plan.copyWith(days: days, userEdited: true, source: plan.source == 'built-in' ? 'mine' : plan.source);
}
