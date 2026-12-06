import 'dart:convert';

import '../domain/meet_day.dart';
import '../domain/meet_prep.dart';
import '../domain/plates.dart';
import '../domain/units.dart';
import '../ui/app_state.dart';
import 'log_query.dart' show LogAnswer, logDay;

/// Meet Day mode for the AI (wave 3 F3). Read-only look-ups (open Meet Day, the next attempt,
/// the warm-up times) answered on the phone from the saved day, and one write tool: record how
/// an attempt went, only while Meet Day mode is running. The write goes through the usual
/// Ask me first / Auto and Undo, like every other AI change. Nothing is sent anywhere.
///
///   ASK: meet_day                          what Meet Day mode shows now (with a button to open it)
///   ASK: meet_next                         the next attempt: weight, plates, about when
///   ASK: meet_warmups [squat|bench|deadlift]   the warm-up room times to that lift's opener
///   DO: meet record squat|bench|deadlift 1|2|3 easy|good|slow|miss

/// Thrown for a meet tool line the app refuses (tools.dart turns it into its own error).
class MeetToolError implements Exception {
  final String why;
  MeetToolError(this.why);
  @override
  String toString() => why;
}

const _liftByWord = {'squat': 'back_squat', 'back_squat': 'back_squat', 'bench': 'bench_press', 'bench_press': 'bench_press', 'deadlift': 'deadlift'};
const _liftName = {'back_squat': 'Squat', 'bench_press': 'Bench', 'deadlift': 'Deadlift'};
const _resultByWord = {
  'easy': AttemptResult.easy,
  'good': AttemptResult.good,
  'slow': AttemptResult.grind,
  'grind': AttemptResult.grind,
  'miss': AttemptResult.miss,
  'no_lift': AttemptResult.miss,
  'fail': AttemptResult.miss,
};

String _nth(int n) => switch (n) { 1 => 'opener', 2 => '2nd attempt', _ => '3rd attempt' };

/// The tools as the AI reads them (in the tool list).
String meetToolHelp() => '''
Meet Day mode (the day of a powerlifting meet). Look-ups, one line each, answered on the phone:
ASK: meet_day                          open Meet Day mode and say where the day stands
ASK: meet_next                         the next attempt: weight, plates, about when
ASK: meet_warmups [squat|bench|deadlift]   warm-up times to that lift's opener (none = the lift of the next attempt)
DO: meet record squat|bench|deadlift <1-3> easy|good|slow|miss   how an attempt went (only while Meet Day mode is running; the next attempt is picked again)
''';

// ---------------------------------------------------------------- the saved day

Future<MeetDay?> _savedDay(AppState s) async {
  try {
    final v = await s.repo.kvGet('meet_day');
    return v == null ? null : MeetDay.fromJson(jsonDecode(v));
  } catch (_) {
    return null;
  }
}

Future<DateTime?> _meetDate(AppState s) async {
  try {
    final v = await s.repo.kvGet('meet');
    final ms = v == null ? null : (jsonDecode(v) as Map)['date'] as int?;
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  } catch (_) {
    return null;
  }
}

/// Meet Day mode is running: a day was saved in it (something set or recorded), and the meet,
/// when a date is set, is today, yesterday or tomorrow (an old meet's day does not count).
bool meetDayRunning(MeetDay? d, DateTime? meet, DateTime now) {
  if (d == null || d.attempts.isEmpty) return false;
  if (meet == null) return true;
  final days = DateTime(meet.year, meet.month, meet.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  return days.abs() <= 1;
}

class _Seen {
  final MeetDay? day;
  final DateTime? meet;
  const _Seen(this.day, this.meet);
}

final _seen = Expando<_Seen>();

/// Reads the saved day once before an AI reply is checked (checking is not async). The change
/// itself reads the day again when it runs, so it never works on an old copy.
Future<void> warmMeetTools(AppState s) async => _seen[s] = _Seen(await _savedDay(s), await _meetDate(s));

/// Which attempt a record may set: it exists, has no result yet, and the one before it has one.
String? _whyNot(MeetDay d, String lift, int n) {
  final a = d.attempt(lift, n);
  if (a == null) return 'Meet Day has no ${_liftName[lift]} ${_nth(n)} (no max for it).';
  if (a.result != null) return 'the ${_liftName[lift]} ${_nth(n)} already has a result (change it in Meet Day mode).';
  if (n > 1 && d.attempt(lift, n - 1)?.result == null) return 'record the ${_liftName[lift]} ${_nth(n - 1)} first.';
  return null;
}

/// The checked change for "meet record <lift> <n> <result>" ([w] = the words after "meet").
/// [run] reads the day again and records on it; Undo puts the day back (AppAction.meet).
(String says, Future<void> Function(AppState s) run) meetRecord(List<String> w, AppState s, {DateTime? now}) {
  if (w.isEmpty || w.first != 'record') throw MeetToolError('write it as: meet record squat 1 good');
  if (w.length < 4) throw MeetToolError('write it as: meet record squat|bench|deadlift 1|2|3 easy|good|slow|miss');
  final lift = _liftByWord[w[1]];
  if (lift == null) throw MeetToolError('the lift is squat, bench or deadlift.');
  final n = int.tryParse(w[2]);
  if (n == null || n < 1 || n > 3) throw MeetToolError('the attempt is 1, 2 or 3.');
  final r = _resultByWord[w[3]];
  if (r == null) throw MeetToolError('how it went is easy, good, slow or miss.');
  final at = now ?? DateTime.now();
  final seen = _seen[s];
  if (seen == null || !meetDayRunning(seen.day, seen.meet, at)) throw MeetToolError('Meet Day mode is not running, so no attempt can be recorded. Open it from Today on the day of the meet.');
  final why = _whyNot(seen.day!, lift, n);
  if (why != null) throw MeetToolError(why);
  final kg = seen.day!.attempt(lift, n)!.kg;
  final after = seen.day!.record(lift, n, r);
  final next = n < 3 ? after.attempt(lift, n + 1) : null;
  // the words before ':' name the attempt, so two records in one reply are both kept (tidyActions)
  final says = 'Meet Day ${_liftName[lift]} ${_nth(n)} (${fmtNum(kg)} kg): ${attemptResultLabel[r]}${next == null ? '' : '; ${_nth(n + 1)} now ${fmtNum(next.kg)} kg'}';
  _seen[s] = _Seen(after, seen.meet); // a 2nd line in the same reply may record the next attempt
  Future<void> run(AppState s) async {
    final d = await _savedDay(s);
    if (!meetDayRunning(d, await _meetDate(s), now ?? DateTime.now())) throw StateError('Meet Day mode is not running any more.');
    final no = _whyNot(d!, lift, n);
    if (no != null) throw StateError(no);
    final nd = d.record(lift, n, r);
    await s.repo.kvSet('meet_day', jsonEncode(nd.toJson()));
    _seen[s] = _Seen(nd, _seen[s]?.meet);
  }

  return (says, run);
}

// ---------------------------------------------------------------- the look-ups

enum MeetLook { day, next, warmups }

/// An ASK line for Meet Day ("ASK: meet_next"), or null when it is not one: (look, lift id or null).
(MeetLook, String?)? parseMeetAsk(String line) {
  final m = RegExp(r'^\s*ASK:\s*(meet_day|meet_next|meet_warmups)(?:\s+([a-z_]+))?\s*$', caseSensitive: false).firstMatch(line);
  if (m == null) return null;
  final look = switch (m[1]!.toLowerCase()) { 'meet_day' => MeetLook.day, 'meet_next' => MeetLook.next, _ => MeetLook.warmups };
  return (look, m[2] == null ? null : _liftByWord[m[2]!.toLowerCase()]);
}

/// The same look-ups from everyday words, with no model ("open meet day", "what is my next
/// attempt", "warm-up times for bench"). Null for anything else, so other questions go on as
/// before.
(MeetLook, String?)? parseMeetQuestion(String q) {
  final t = q.toLowerCase();
  // "the squat opener went well, record it" is a change for the AI, not a look-up
  if (RegExp(r'\b(record|log|went|was|missed|made)\b').hasMatch(t)) return null;
  String? lift;
  for (final e in {'squat': 'back_squat', 'bench': 'bench_press', 'deadlift': 'deadlift'}.entries) {
    if (t.contains(e.key)) lift = e.value;
  }
  final meetish = RegExp(r'\bmeet\b|\bopener\b|\bflight\b|\battempts?\b').hasMatch(t);
  if (RegExp(r'\bwarm[\s-]?ups?\b').hasMatch(t) && meetish) return (MeetLook.warmups, lift);
  if (RegExp(r'\bnext attempt\b|\bmy opener\b|\bnext lift at the meet\b').hasMatch(t)) return (MeetLook.next, null);
  if (RegExp(r'\bmeet[\s-]day\b').hasMatch(t)) return (MeetLook.day, null);
  return null;
}

String _kg(AppState s, double kg) => s.unit == Unit.lb ? '${fmtNum(kg)} kg (${fmtWeight(kg, Unit.lb)} lb)' : '${fmtNum(kg)} kg';

String _plates(AppState s, String lift, double kg) {
  final e = s.lib.byId(lift);
  final pl = e == null ? null : s.platesOn(e, kg);
  if (pl == null) return '';
  return pl.$1.isEmpty ? 'the bar' : 'per side ${platesText(pl.$1)}';
}

/// The saved day, or the one Meet Day mode would start with (from your maxes), as the screen does.
Future<MeetDay> _dayToShow(AppState s) async {
  final d = await _savedDay(s);
  if (d != null && d.attempts.isNotEmpty) return d;
  final max = <String, double>{};
  for (final id in meetLifts) {
    final m = await s.guessMax(id, basis: '1rm');
    if (m != null && m > 0) max[id] = m;
  }
  return MeetDay.fresh(max);
}

String _nextLine(AppState s, MeetDay d, DateTime now) {
  final a = d.next;
  if (a == null) {
    final total = meetTotal(d.attempts);
    return 'All attempts are done.${total == null ? '' : ' Total ${_kg(s, total)}.'}';
  }
  final at = attemptTime(d.openerAt(a.lift, now), a.n, d.lifters);
  final pl = _plates(s, a.lift, a.kg);
  return 'Next: ${_liftName[a.lift]} ${_nth(a.n)}, ${_kg(s, a.kg)}${pl.isEmpty ? '' : ' ($pl)'}, at about ${hhmm(at)}.';
}

/// Answers a Meet Day look-up from the saved day (read only). [now] for tests.
Future<LogAnswer> meetLookUp(AppState s, MeetLook look, String? lift, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final d = await _dayToShow(s);
  if (d.attempts.isEmpty) {
    return LogAnswer('Meet Day mode needs your squat, bench and deadlift maxes. Log them, or open Meet Day mode and set the attempts there.', '', const [], true);
  }
  switch (look) {
    case MeetLook.next:
      return LogAnswer(_nextLine(s, d, at), '', const [], true);
    case MeetLook.warmups:
      final l = lift ?? d.next?.lift ?? meetLifts.firstWhere((x) => d.attempt(x, 1) != null);
      final opener = d.attempt(l, 1);
      if (opener == null) return LogAnswer('Meet Day has no ${_liftName[l]} attempts (no max for it).', '', const [], true);
      final e = s.lib.byId(l);
      final bar = e == null ? 20.0 : (s.barOf(e) ?? 20.0);
      final o = d.openerAt(l, at);
      double round(double kg) {
        final pl = e == null ? null : s.platesOn(e, kg);
        return pl?.$2 ?? meetRound(kg);
      }

      final rows = warmupSchedule(o, meetWarmups(opener.kg, bar, round: round));
      if (rows.isEmpty) return LogAnswer('${_liftName[l]}: no warm-ups below an opener of ${_kg(s, opener.kg)}.', '', const [], true);
      return LogAnswer(
          '${_liftName[l]} warm-ups to the opener (${_kg(s, opener.kg)} at about ${hhmm(o)}): ${rows.map((r) => '${hhmm(r.at)} ${fmtNum(r.kg)} kg × ${r.reps}').join('; ')}. Times are estimates; shift them in Meet Day mode when the day runs late.',
          '',
          const [],
          true);
    case MeetLook.day:
      final meet = await _meetDate(s);
      final flights = [for (final l in meetLifts) if (d.attempt(l, 1) != null) '${_liftName[l]} ${hhmm(d.flightStart(l, at))}'].join(', ');
      return LogAnswer(
          'Meet Day mode${meet == null ? ' (no meet date set)' : ': meet on ${logDay(meet, at)}'}. Flights: $flights${d.shift == 0 ? '' : ' (running ${d.shift.abs()} min ${d.shift > 0 ? 'late' : 'early'})'}. ${_nextLine(s, d, at)}',
          '',
          const [],
          true);
  }
}
