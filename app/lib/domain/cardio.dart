import 'exercise.dart';
import 'library.dart';
import 'plan.dart';
import 'units.dart';

/// Cardio machines (wave 2 C17): treadmill, exercise bike, rowing machine, elliptical.
///
/// A cardio set is stored as an ordinary [SetLog] with no weight: [SetLog.reps] = whole minutes,
/// [SetLog.secs] = the exact time, [SetLog.meters] = the distance, [SetLog.level] = the machine's
/// level (the treadmill: its speed in km/h). The exercise is bodyweight and timed with the
/// pseudo-muscle 'cardio', so it adds nothing to strength numbers: no weight, no est. 1RM, no
/// plates, no muscle sets, no progression. Its records are the longest and the farthest.

const _mPerMile = 1609.344;

/// Distances in km for kg users, miles for lb users (the same choice as the weight unit).
String distUnit(Unit u) => u == Unit.kg ? 'km' : 'mi';

/// Metres in the user's distance unit.
double toDist(double meters, Unit u) => u == Unit.kg ? meters / 1000 : meters / _mPerMile;

/// The user's distance unit back to metres.
double fromDist(double v, Unit u) => u == Unit.kg ? v * 1000 : v * _mPerMile;

/// Distance with up to 2 decimals: "3.25 km".
String fmtDist(double meters, Unit u) {
  final v = (toDist(meters, u) * 100).round() / 100;
  final t = v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
  return '$t ${distUnit(u)}';
}

/// The treadmill's level field is its speed; the other machines have a level.
bool levelIsSpeed(Exercise e) => e.id == 'treadmill';

/// The name of the level field: "Speed (km/h)", "Level", "Damper / level".
String levelLabel(Exercise e, Unit u) => levelIsSpeed(e) ? 'Speed (${u == Unit.kg ? 'km/h' : 'mph'})' : (e.id == 'rowing_machine' ? 'Damper / level' : 'Level');

/// A stored level in the unit shown (the treadmill's km/h become mph for lb users).
double levelShown(double level, Exercise e, Unit u) => levelIsSpeed(e) && u == Unit.lb ? level * 1000 / _mPerMile : level;

/// A shown level back to what is stored.
double levelStored(double shown, Exercise e, Unit u) => levelIsSpeed(e) && u == Unit.lb ? shown * _mPerMile / 1000 : shown;

/// The step of the level field: 0.5 km/h on a treadmill, 1 on the others.
double levelStep(Exercise e) => levelIsSpeed(e) ? 0.5 : 1;

/// "25:00".
String fmtMinSec(int secs) => '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';

/// Seconds of a cardio set (its exact time, else its minutes).
int cardioSecs(SetLog x) => x.secs ?? x.reps * 60;

/// One cardio set in words: "25:00 · 4.2 km · level 8", "30:00 · 5 km · 10 km/h".
String cardioSetText(SetLog x, Exercise e, Unit u) {
  final parts = <String>[fmtMinSec(cardioSecs(x))];
  if ((x.meters ?? 0) > 0) parts.add(fmtDist(x.meters!, u));
  if (x.level != null && x.level! > 0) {
    parts.add(levelIsSpeed(e) ? '${fmtNum(levelShown(x.level!, e, u))} ${u == Unit.kg ? 'km/h' : 'mph'}' : 'level ${fmtNum(x.level!)}');
  }
  return parts.join(' · ');
}

/// Cardio done in one stretch of time: how many sets, minutes and metres.
class CardioTotal {
  final int sessions, sets, secs;
  final double meters;
  const CardioTotal({this.sessions = 0, this.sets = 0, this.secs = 0, this.meters = 0});
  bool get isEmpty => sets == 0;
  int get minutes => (secs / 60).round();
}

/// Cardio from [from] (inclusive) to [to] (exclusive).
CardioTotal cardioTotal(List<SetLog> log, Library lib, DateTime from, DateTime to) {
  final ses = <String>{};
  var sets = 0, secs = 0;
  var m = 0.0;
  for (final x in log) {
    if (x.at == null || x.at!.isBefore(from) || !x.at!.isBefore(to) || !x.counts) continue;
    if (lib.byId(x.exerciseId)?.cardio != true) continue;
    ses.add(x.sessionId);
    sets++;
    secs += cardioSecs(x);
    m += x.meters ?? 0;
  }
  return CardioTotal(sessions: ses.length, sets: sets, secs: secs, meters: m);
}

/// Each of the last [weeks] weeks (7 days each, the last ending today), oldest first.
List<CardioTotal> cardioWeeks(List<SetLog> log, Library lib, DateTime now, int weeks) {
  final end = DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
  return [
    for (var w = weeks - 1; w >= 0; w--) cardioTotal(log, lib, end.subtract(Duration(days: 7 * (w + 1))), end.subtract(Duration(days: 7 * w))),
  ];
}

/// "3 sessions · 75 min · 18.2 km" (no distance part when none was logged).
String cardioTotalText(CardioTotal t, Unit u) =>
    '${t.sessions} ${t.sessions == 1 ? 'workout' : 'workouts'} · ${t.minutes} min${t.meters > 0 ? ' · ${fmtDist(t.meters, u)}' : ''}';

/// A spoken / plain summary of the cardio weeks, for reports and TalkBack.
String cardioWeeksSummary(List<CardioTotal> weeks, Unit u) {
  if (weeks.every((w) => w.isEmpty)) return 'No cardio logged in these weeks.';
  final last = weeks.last;
  final all = weeks.fold<int>(0, (a, w) => a + w.secs);
  final avg = (all / 60 / weeks.length).round();
  return 'This week: ${last.isEmpty ? 'no cardio yet' : cardioTotalText(last, u)}. Average over ${weeks.length} weeks: $avg min a week.';
}

/// What follows a plan's reps: " min" for cardio, " s" for holds, nothing for reps.
String repsSuffix(Exercise e) => e.cardio ? ' min' : (e.timed ? ' s' : '');

/// A cardio machine in a plan or today: one stretch of 20 minutes.
PlanItem cardioItem(Exercise e) => PlanItem(exerciseId: e.id, sets: 1, repLow: 20, repHigh: 20, restSec: 120);
