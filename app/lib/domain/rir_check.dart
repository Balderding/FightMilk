import 'dart:convert';

import 'exercise.dart';

/// "How honest is your RIR?" (wave 3 D4). Off by default. About every 4 weeks, on the last set of
/// a safe lift (a machine, a cable or dumbbells: never a barbell, never bodyweight), the lifter
/// stops where they usually would, guesses the reps left, then goes on to failure (stopping on
/// form breakdown) and types how many more came. The gap is kept per kind of lift (upper or
/// lower body); its average is the personal bias: most people have about 1 rep more in the tank
/// than they think, some 3 or more. Local rules only.

class RirCheck {
  final DateTime at;
  final String exerciseId;
  final String kind; // 'upper' | 'lower'
  final int guess; // reps they thought were left
  final int extra; // reps they then did
  const RirCheck(this.at, this.exerciseId, this.kind, this.guess, this.extra);

  /// Reps more than they thought (negative: fewer).
  int get error => extra - guess;

  Map<String, dynamic> toJson() => {'at': at.millisecondsSinceEpoch, 'ex': exerciseId, 'k': kind, 'g': guess, 'x': extra};
  static RirCheck? fromJson(Object? j) {
    if (j is! Map) return null;
    final at = j['at'], ex = j['ex'], k = j['k'], g = j['g'], x = j['x'];
    if (at is! int || ex is! String || (k != 'upper' && k != 'lower') || g is! int || x is! int || g < 0 || x < 0) return null;
    return RirCheck(DateTime.fromMillisecondsSinceEpoch(at), ex, k as String, g, x);
  }
}

/// Days between checks.
const rirCheckEvery = 28;

const _lowerM = {'quads', 'hamstrings', 'glutes', 'calves', 'adductors'};

/// 'lower' for leg lifts, else 'upper'.
String rirKind(Exercise e) => _lowerM.contains(e.primary.first) ? 'lower' : 'upper';

/// Safe to take to failure alone: a machine, a cable or dumbbells, with a weight.
bool rirCheckSafe(Exercise e) =>
    const {Equipment.machine, Equipment.cable, Equipment.dumbbell}.contains(e.equipment) && !e.bodyweight && !e.timed && !e.cardio && !e.assisted;

/// No check yet, or the last one [rirCheckEvery] days or more ago.
bool rirCheckDue(List<RirCheck> l, DateTime now) {
  if (l.isEmpty) return true;
  final last = l.map((x) => x.at).reduce((a, b) => a.isAfter(b) ? a : b);
  return now.difference(last).inDays >= rirCheckEvery;
}

/// The average gap of the last 3 checks of [kind] (all kinds when it has none), or null.
double? rirBias(List<RirCheck> l, String kind) {
  var mine = l.where((x) => x.kind == kind).toList();
  if (mine.isEmpty) mine = [...l];
  if (mine.isEmpty) return null;
  mine.sort((a, b) => a.at.compareTo(b.at));
  final last = mine.length > 3 ? mine.sublist(mine.length - 3) : mine;
  return last.fold<int>(0, (a, x) => a + x.error) / last.length;
}

/// What one check showed, in plain words.
String rirResultText(int guess, int extra) {
  final d = extra - guess;
  final said = 'You said ${guess == 1 ? '1 rep' : '$guess reps'} left and did $extra more';
  if (d.abs() <= 1) return '$said: spot on (within a rep). Your effort taps can be trusted.';
  if (d > 0) return '$said: you stop about $d reps earlier than you think. Most people do; many stop about 1 early.';
  return '$said: you had about ${-d} fewer left than you thought. Take the "reps left" targets a little easier.';
}

/// The hint next to a reps-left target ([aim]) from the bias, or null when it is within a rep.
String? rirAimHint(double? bias, double? aim) {
  if (bias == null || bias.abs() < 1.5) return null;
  final b = bias.round();
  if (aim == null) return b > 0 ? 'Your checks: you stop about $b reps earlier than you think.' : 'Your checks: you have about ${-b} fewer reps left than you think.';
  final feel = (aim - b).clamp(0, 10).round();
  return b > 0
      ? 'Your checks: you stop about $b reps early, so go until it feels like $feel left.'
      : 'Your checks: you have about ${-b} fewer left than you think, so stop when it feels like $feel left.';
}

/// The Progress → Effort line for one kind of lift ('upper' or 'lower', wave 3 F2): the average
/// gap of its last 3 checks, in plain words. Null when that kind has no check yet.
String? rirEffortLine(List<RirCheck> l, String kind) {
  final mine = l.where((x) => x.kind == kind).toList();
  if (mine.isEmpty) return null;
  final b = rirBias(mine, kind)!.round();
  final part = kind == 'lower' ? 'lower-body' : 'upper-body';
  if (b.abs() <= 1) return 'Your "reps left" is about right on $part lifts (within a rep).';
  if (b > 0) return 'You stop about $b reps early on $part lifts.';
  return 'You have about ${-b} fewer reps left than you think on $part lifts.';
}

String encodeRirChecks(List<RirCheck> l) => jsonEncode([for (final x in l) x.toJson()]);

/// Bad rows are left out; a broken value reads as none.
List<RirCheck> decodeRirChecks(String? v) {
  if (v == null) return [];
  try {
    final j = jsonDecode(v);
    if (j is! List) return [];
    return [for (final x in j) RirCheck.fromJson(x)].whereType<RirCheck>().toList();
  } catch (_) {
    return [];
  }
}
