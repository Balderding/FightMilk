import 'dart:convert';
import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../domain/exercise.dart';
import '../domain/plan.dart';
import 'repo.dart';

/// Wave 2 item A3: past workouts and paused time.
///
/// - Log a workout that was done without the phone (a finished workout with a date, start and end
///   picked by hand, then its sets added one by one).
/// - Change a finished workout's date, start and end (its sets move with it).
/// - Pause a running workout: paused time is kept in kv `pause:<workout id>` as
///   `{"ms": paused so far, "since": epoch ms of a pause still running, or null}` and is left out
///   of the workout's length everywhere lengths are shown or reported.

/// How long a workout has been paused, and whether a pause is running now.
class PauseInfo {
  final int ms; // paused time already closed
  final DateTime? since; // a pause that is still running
  const PauseInfo({this.ms = 0, this.since});

  static const none = PauseInfo();

  bool get paused => since != null;

  /// All paused time up to [now] (a running pause counts up to now).
  Duration upTo(DateTime now) => Duration(milliseconds: ms + (since == null ? 0 : math.max(0, now.difference(since!).inMilliseconds)));

  Map<String, dynamic> toJson() => {'ms': ms, 'since': since?.millisecondsSinceEpoch};

  factory PauseInfo.fromJson(Map<String, dynamic> j) =>
      PauseInfo(ms: (j['ms'] as num? ?? 0).toInt(), since: j['since'] == null ? null : DateTime.fromMillisecondsSinceEpoch((j['since'] as num).toInt()));

  static PauseInfo parse(String? v) {
    if (v == null) return none;
    try {
      return PauseInfo.fromJson(jsonDecode(v) as Map<String, dynamic>);
    } catch (_) {
      return none; // a bad row counts as never paused
    }
  }
}

/// A workout's length without its paused time (never below zero).
Duration activeLength(DateTime started, DateTime end, int pausedMs) {
  final ms = end.difference(started).inMilliseconds - pausedMs;
  return Duration(milliseconds: ms < 0 ? 0 : ms);
}

/// Where a workout clock that leaves paused time out starts counting from: the start moved on by
/// all paused time up to [now] (the workout notification's chronometer, wave 3 A).
DateTime clockBase(DateTime started, PauseInfo p, DateTime now) => started.add(p.upTo(now));

/// Minutes of a finished workout without its paused time (0 when it is not finished).
int activeMinutes(DateTime started, DateTime? finished, int pausedMs) => finished == null ? 0 : activeLength(started, finished, pausedMs).inMinutes;

const _uuid = Uuid();

String pauseKey(String sessionId) => 'pause:$sessionId';

extension PastWorkouts on Repo {
  // ---- pause ----
  Future<PauseInfo> pauseOf(String sessionId) async => PauseInfo.parse(await kvGet(pauseKey(sessionId)));

  /// Starts a pause (a second pause while paused changes nothing).
  Future<PauseInfo> pauseSession(String sessionId, {DateTime? at}) async {
    final p = await pauseOf(sessionId);
    if (p.paused) return p;
    final n = PauseInfo(ms: p.ms, since: at ?? DateTime.now());
    await kvSet(pauseKey(sessionId), jsonEncode(n.toJson()));
    return n;
  }

  /// Ends a running pause; its time is added to the paused total (not paused: nothing changes).
  Future<PauseInfo> resumeSession(String sessionId, {DateTime? at}) async {
    final p = await pauseOf(sessionId);
    if (!p.paused) return p;
    final n = PauseInfo(ms: p.upTo(at ?? DateTime.now()).inMilliseconds);
    await kvSet(pauseKey(sessionId), jsonEncode(n.toJson()));
    return n;
  }

  /// Paused milliseconds of every workout that was ever paused (one query, for lists and reports).
  Future<Map<String, int>> pausedMsAll() async {
    final out = <String, int>{};
    final now = DateTime.now();
    for (final r in await db.query('kv', where: 'k LIKE ?', whereArgs: ['pause:%'])) {
      final ms = PauseInfo.parse(r['v'] as String).upTo(now).inMilliseconds;
      if (ms > 0) out[(r['k'] as String).substring(6)] = ms;
    }
    return out;
  }

  // ---- past workouts ----
  /// A finished workout done on another day, with no sets yet. It does not move the plan's
  /// rotation (the next day stays the next day); its sets move the lifts when they are added.
  Future<Session> logPastSession({required String planId, required int dayIndex, required PlanDay day, required DateTime started, required DateTime finished}) async {
    final end = finished.isAfter(started) ? finished : started.add(const Duration(minutes: 1));
    final s = Session(id: _uuid.v4(), planId: planId, dayIndex: dayIndex, day: day, started: started, finished: end);
    await db.insert('session', s.toRow());
    return s;
  }

  /// A set added to a finished workout: it is timed inside the workout, after its other sets.
  /// A cardio set (wave 3 A) gives [secs], and [meters] and [level] when known; its reps are minutes.
  Future<SetLog> addPastSet(Session ses, String exerciseId, double kg, int reps, {SetType type = SetType.work, int? secs, double? meters, double? level}) async {
    final n = Sqflite.firstIntValue(await db.rawQuery('SELECT COALESCE(MAX(ord), -1) + 1 FROM set_log WHERE session_id = ?', [ses.id])) ?? 0;
    final lastAt = Sqflite.firstIntValue(await db.rawQuery('SELECT MAX(at) FROM set_log WHERE session_id = ?', [ses.id]));
    final end = ses.finished ?? ses.started.add(const Duration(hours: 1));
    var at = lastAt == null ? ses.started.add(const Duration(minutes: 1)) : DateTime.fromMillisecondsSinceEpoch(lastAt).add(const Duration(minutes: 2));
    if (at.isAfter(end)) at = end; // a long list in a short workout: the rest share its end
    if (at.isBefore(ses.started)) at = ses.started;
    final s = SetLog(id: _uuid.v4(), sessionId: ses.id, exerciseId: exerciseId, kg: kg, reps: reps, ord: n, at: at, type: type, secs: secs, meters: meters, level: level);
    await db.insert('set_log', {...s.toJson(), 'at': at.millisecondsSinceEpoch});
    return s;
  }

  /// Moves a finished workout to a new start and end. Its sets move by the same amount as the
  /// start, and any that would land after the new end are put at the end.
  Future<Session?> setSessionTimes(String sessionId, DateTime started, DateTime finished) async {
    final old = await session(sessionId);
    if (old == null || old.finished == null) return old; // a running workout keeps its clock
    final end = finished.isAfter(started) ? finished : started.add(const Duration(minutes: 1));
    final shift = started.difference(old.started).inMilliseconds;
    await db.transaction((t) async {
      await t.update('session', {'started': started.millisecondsSinceEpoch, 'finished': end.millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [sessionId]);
      await t.rawUpdate('UPDATE set_log SET at = MIN(MAX(at + ?, ?), ?) WHERE session_id = ?',
          [shift, started.millisecondsSinceEpoch, end.millisecondsSinceEpoch, sessionId]);
    });
    return session(sessionId);
  }
}
