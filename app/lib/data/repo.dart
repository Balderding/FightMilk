import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../domain/exercise.dart';
import '../domain/library.dart';
import '../domain/plan.dart';
import '../domain/program.dart';
import '../domain/methods.dart';
import '../domain/progression.dart';
import '../domain/units.dart';
import '../meals/meal_repo.dart';

/// One workout. [day] is the day as actually worked (today-only swaps and AI tweaks live here,
/// not in the plan).
/// What a finished program workout changed, for the person to see.
class FinishNotes {
  final List<String> notes = [];
  final List<(String, String)> climbs = []; // ladder: (from, to)
}

class Session {
  final String id;
  final String planId;
  final int dayIndex;
  final PlanDay day;
  final DateTime started;
  final DateTime? finished;
  final String note;

  const Session({required this.id, required this.planId, required this.dayIndex, required this.day, required this.started, this.finished, this.note = ''});

  Map<String, dynamic> toRow() => {
        'id': id,
        'plan_id': planId,
        'day_index': dayIndex,
        'day': jsonEncode(day.toJson()),
        'started': started.millisecondsSinceEpoch,
        'finished': finished?.millisecondsSinceEpoch,
        'note': note,
      };

  factory Session.fromRow(Map<String, Object?> r) => Session(
        id: r['id'] as String,
        planId: r['plan_id'] as String,
        dayIndex: r['day_index'] as int,
        day: PlanDay.fromJson(jsonDecode(r['day'] as String) as Map<String, dynamic>),
        started: DateTime.fromMillisecondsSinceEpoch(r['started'] as int),
        finished: r['finished'] == null ? null : DateTime.fromMillisecondsSinceEpoch(r['finished'] as int),
        note: (r['note'] ?? '') as String,
      );
}

/// Everything the app stores, on the phone only. One SQLite file.
class Repo {
  final Database db;
  static const _uuid = Uuid();

  Repo._(this.db);

  static Future<Repo> open(String path, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(path,
        options: OpenDatabaseOptions(
          version: 5,
          onUpgrade: (db, from, to) async {
            if (from < 2) await _v2(db);
            if (from < 3) await _v3(db);
            if (from < 4) await _v4(db);
            if (from < 5) await _v5(db);
          },
          onCreate: (db, v) async {
            await db.execute('CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)');
            await db.execute('CREATE TABLE plan (id TEXT PRIMARY KEY, json TEXT NOT NULL, active INTEGER NOT NULL, created INTEGER NOT NULL)');
            await db.execute('CREATE TABLE lift_state (exercise_id TEXT PRIMARY KEY, json TEXT NOT NULL)');
            await db.execute('CREATE TABLE session (id TEXT PRIMARY KEY, plan_id TEXT NOT NULL, day_index INTEGER NOT NULL, day TEXT NOT NULL, '
                'started INTEGER NOT NULL, finished INTEGER, note TEXT NOT NULL DEFAULT "")');
            await db.execute('CREATE TABLE set_log (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, exercise_id TEXT NOT NULL, kg REAL NOT NULL, '
                'reps INTEGER NOT NULL, ord INTEGER NOT NULL, at INTEGER NOT NULL)');
            await db.execute('CREATE INDEX set_by_session ON set_log(session_id)');
            await db.execute('CREATE INDEX set_by_ex ON set_log(exercise_id)');
            await _v2(db);
            await _v3(db);
            await _v4(db);
            await _v5(db);
          },
        ));
    return Repo._(db);
  }

  /// Version 2: set types, effort, RPE, notes, rest, sides, time/distance; body weight log;
  /// pinned notes per exercise. Old rows keep working (everything new has a default).
  static Future<void> _v2(Database db) async {
    for (final c in [
      "type TEXT NOT NULL DEFAULT 'work'",
      'effort INTEGER',
      'rpe REAL',
      "note TEXT NOT NULL DEFAULT ''",
      'rest INTEGER',
      "side TEXT NOT NULL DEFAULT ''",
      'secs INTEGER',
      'meters REAL',
    ]) {
      await db.execute('ALTER TABLE set_log ADD COLUMN $c');
    }
    await db.execute("CREATE TABLE body (id TEXT PRIMARY KEY, at INTEGER NOT NULL, kg REAL, fat REAL, json TEXT NOT NULL DEFAULT '{}')");
    await db.execute('CREATE TABLE ex_note (exercise_id TEXT PRIMARY KEY, note TEXT NOT NULL)');
  }

  /// Version 3: the plan slot of each set (the same exercise twice in a day). Old rows keep null,
  /// which counts as the exercise itself, as before.
  static Future<void> _v3(Database db) => db.execute('ALTER TABLE set_log ADD COLUMN slot TEXT');

  /// Version 4 (wave 2 C17): a cardio machine's level (or a treadmill's speed). Old rows keep null.
  static Future<void> _v4(Database db) => db.execute('ALTER TABLE set_log ADD COLUMN level REAL');

  /// Version 5 (Meal Plan, 2026-12-05): foods, food choices, saved meals, the food diary and
  /// targets over time. Only new tables (see MealRepo.createTables): no old row changes.
  static Future<void> _v5(Database db) => MealRepo.createTables(db);

  /// The Meal Plan's reads and writes on this database.
  MealRepo get meals => MealRepo(db);

  Future<void> close() => db.close();

  // ---- key/value ----
  Future<String?> kvGet(String k) async {
    final r = await db.query('kv', where: 'k = ?', whereArgs: [k]);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  Future<void> kvSet(String k, String v) => db.insert('kv', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);

  // ---- profile ----
  Future<Profile?> profile() async {
    final s = await kvGet('profile');
    return s == null ? null : Profile.fromJson(jsonDecode(s) as Map<String, dynamic>);
  }

  Future<void> saveProfile(Profile p) => kvSet('profile', jsonEncode(p.toJson()));

  // ---- plans ----
  Future<Plan?> activePlan() async {
    final r = await db.query('plan', where: 'active = 1', limit: 1);
    return r.isEmpty ? null : Plan.fromJson(jsonDecode(r.first['json'] as String) as Map<String, dynamic>);
  }

  /// Saves (insert or replace). With [makeActive] the previous active plan is kept as an old plan.
  Future<void> savePlan(Plan p, {bool makeActive = true}) async {
    await db.transaction((t) async {
      if (makeActive) await t.update('plan', {'active': 0});
      final existing = await t.query('plan', columns: ['active'], where: 'id = ?', whereArgs: [p.id]);
      final active = makeActive ? 1 : (existing.isEmpty ? 0 : existing.first['active'] as int);
      await t.insert('plan', {'id': p.id, 'json': jsonEncode(p.toJson()), 'active': active, 'created': p.created.millisecondsSinceEpoch},
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<List<Plan>> oldPlans() async {
    final r = await db.query('plan', where: 'active = 0', orderBy: 'created DESC');
    return [for (final x in r) Plan.fromJson(jsonDecode(x['json'] as String) as Map<String, dynamic>)];
  }

  Future<void> restorePlan(String id) => db.transaction((t) async {
        await t.update('plan', {'active': 0});
        await t.update('plan', {'active': 1}, where: 'id = ?', whereArgs: [id]);
      });

  Future<void> deletePlan(String id) => db.delete('plan', where: 'id = ? AND active = 0', whereArgs: [id]);

  Future<int?> lastDayIndex(String planId) async {
    final s = await kvGet('last_day:$planId');
    return s == null ? null : int.parse(s);
  }

  Future<void> setLastDayIndex(String planId, int i) => kvSet('last_day:$planId', '$i');

  // ---- sessions ----
  Future<Session?> openSession() async {
    final r = await db.query('session', where: 'finished IS NULL', orderBy: 'started DESC', limit: 1);
    return r.isEmpty ? null : Session.fromRow(r.first);
  }

  Future<Session> startSession(Plan plan, int dayIndex, PlanDay day) async {
    final s = Session(id: _uuid.v4(), planId: plan.id, dayIndex: dayIndex, day: day, started: DateTime.now());
    await db.insert('session', s.toRow());
    return s;
  }

  Future<void> updateSessionDay(String id, PlanDay day) => db.update('session', {'day': jsonEncode(day.toJson())}, where: 'id = ?', whereArgs: [id]);

  Future<void> setSessionNote(String id, String note) => db.update('session', {'note': note}, where: 'id = ?', whereArgs: [id]);

  Future<Session?> session(String id) async {
    final r = await db.query('session', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : Session.fromRow(r.first);
  }

  Future<void> discardSession(String id) => db.transaction((t) async {
        await t.delete('set_log', where: 'session_id = ?', whereArgs: [id]);
        await t.delete('session', where: 'id = ?', whereArgs: [id]);
        // wave 3 E: the workout's own flags, paused time and catch-up rows go with it (no Undo keeps them)
        await t.delete('kv', where: 'k IN (?, ?, ?)', whereArgs: ['flags:$id', 'pause:$id', 'catchup:$id']);
      });

  /// Ends a workout: applies progression to each exercise done and moves the rotation on.
  /// A workout with no sets is thrown away and the rotation stays where it was.
  /// [excuse]: a bad day: lifts that would miss or drop stay where they were.
  /// [deload]: a lighter week: nothing moves.
  /// [program]: the rules of a program plan; its lifts move by those rules (see program.dart).
  Future<FinishNotes> finishSession(String id, Library lib, Unit unit, {bool excuse = false, bool deload = false, ProgramInfo? program}) async {
    final out = FinishNotes();
    final s = await session(id);
    if (s == null || s.finished != null) return out; // finishing twice changes nothing
    final all = await setsFor(id);
    if (all.isEmpty) {
      await discardSession(id);
      return out;
    }
    final sets = [for (final x in all) if (x.counts) x]; // warm-ups and drop sets don't move the weights
    final byEx = <String, List<SetLog>>{};
    for (final x in sets) {
      (byEx[x.key] ??= []).add(x); // by plan slot: main and supplement sets of one lift stay apart
    }
    final updates = <LiftState>[];
    for (final entry in byEx.entries) {
      final e = lib.byId(entry.key.split('#').first);
      if (e == null) continue;
      if (!e.bodyweight && entry.value.every((x) => x.kg <= 0)) continue; // 0 kg on a weighted lift: no weight to start from
      final item = s.day.items.where((i) => liftKey(i) == entry.key).firstOrNull ?? s.day.items.where((i) => i.exerciseId == e.id).firstOrNull;
      final rule = item == null ? null : ruleFor(program, item);
      if (rule != null && item != null) {
        if (deload) continue;
        final top = entry.value.map((x) => x.kg).reduce((a, b) => a > b ? a : b);
        final key = liftKey(item);
        final tk = item.tmOf.isNotEmpty ? item.tmOf : key;
        if (rule.kind == 'tm') {
          if (tk != key && item.bump.isEmpty) continue; // sets from another lift's max: nothing of its own moves
          final prev = await lift(tk) ?? LiftState(exerciseId: tk, workKg: top);
          final st = programNext(prev, rule, e, entry.value, item.specs, unitOfEx(e, unit), bump: item.bump, basis: program?.basis ?? 'tm90');
          final nx = st.state.copyWith(exerciseId: tk, why: st.note ?? 'Program rule (${rule.kind}): training max kept');
          if (excuse && ((nx.tm ?? 0) < (prev.tm ?? 0) - 0.01 || nx.misses > prev.misses)) {
            updates.add(prev);
            continue;
          }
          updates.add(nx);
          if (st.note != null) out.notes.add(st.note!);
          continue;
        }
        final prev = await lift(key) ?? LiftState(exerciseId: key, workKg: top, workReps: e.bodyweight ? item.repLow : null);
        final st = programNext(prev, rule, e, entry.value, item.specs, unitOfEx(e, unit), bump: item.bump, basis: program?.basis ?? 'tm90');
        final nx = st.state.copyWith(exerciseId: key, why: st.note ?? 'Program rule (${rule.kind}): same weight');
        final back = st.climbTo != null && rule.ladder.indexOf(st.climbTo!) < rule.ladder.indexOf(e.id);
        if (excuse && (nx.misses > prev.misses || nx.workKg < prev.workKg - 0.01 || nx.stage != prev.stage || back)) {
          updates.add(prev);
          continue;
        }
        updates.add(nx);
        if (st.note != null) out.notes.add(st.note!);
        if (st.climbTo != null) out.climbs.add((e.id, st.climbTo!));
        continue;
      }
      final prev = await lift(entry.key) ??
          LiftState(exerciseId: entry.key, workKg: entry.value.map((x) => x.kg).reduce((a, b) => a > b ? a : b), workReps: e.bodyweight ? (item?.repLow ?? e.repLow) : null);
      final nx = nextLiftBy(prev, e, entry.value, unitOfEx(e, unit), repLow: item?.repLow, repHigh: item?.repHigh, histBest: await bestMax(e.id));
      if (deload) {
        // the deload week does not move the weights; a lift seen first in a deload starts at the real weight
        if (await lift(entry.key) == null && !e.bodyweight) updates.add(prev.copyWith(workKg: roundEx(prev.workKg / 0.9, e, unit)));
        continue;
      }
      updates.add(excuse && (nx.misses > prev.misses || nx.workKg < prev.workKg - 0.01) ? prev.copyWith(why: 'Bad day: kept at the same weight') : nx);
    }
    // all or nothing: a kill half-way can't progress some lifts and leave the workout open
    await db.transaction((t) async {
      for (final u in updates) {
        await t.insert('lift_state', {'exercise_id': u.exerciseId, 'json': jsonEncode(u.toJson())}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await t.update('session', {'finished': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);
      await t.insert('kv', {'k': 'last_day:${s.planId}', 'v': '${s.dayIndex}'}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    return out;
  }

  Future<List<Session>> history({int limit = 500}) async {
    final r = await db.query('session', where: 'finished IS NOT NULL', orderBy: 'started DESC', limit: limit);
    return [for (final x in r) Session.fromRow(x)];
  }

  /// Finished workouts as (id, started, finished), oldest first, without the day's JSON: cheap
  /// with years of history (item #6). [since]: only those started then or later.
  Future<List<(String, DateTime, DateTime)>> workoutTimes({DateTime? since}) async {
    final r = await db.query('session',
        columns: ['id', 'started', 'finished'],
        where: since == null ? 'finished IS NOT NULL' : 'finished IS NOT NULL AND started >= ?',
        whereArgs: since == null ? null : [since.millisecondsSinceEpoch],
        orderBy: 'started');
    return [
      for (final x in r) (x['id'] as String, DateTime.fromMillisecondsSinceEpoch(x['started'] as int), DateTime.fromMillisecondsSinceEpoch(x['finished'] as int))
    ];
  }

  /// How many of the newest [within] finished workouts were done on plan [planId]: the same
  /// count as `history(limit: within)` filtered by plan, without reading the days (item #6).
  /// Finished workouts of the plan (of the newest [within]) that move its week. A workout not in
  /// the plan (day -1: History -> Add a past workout -> Another workout) does not (wave 3 A:
  /// logging old free workouts jumped the plan a week on and could start a deload early).
  Future<int> finishedOn(String planId, {int within = 500}) async =>
      Sqflite.firstIntValue(await db.rawQuery(
          'SELECT COUNT(*) FROM (SELECT plan_id, day_index FROM session WHERE finished IS NOT NULL ORDER BY started DESC LIMIT ?) WHERE plan_id = ? AND day_index >= 0',
          [within, planId])) ??
      0;

  Future<void> deleteSession(String id) => discardSession(id);

  // ---- sets ----
  Future<SetLog> logSet(String sessionId, String exerciseId, double kg, int reps,
      {SetType type = SetType.work, int? rest, String side = '', int? secs, double? meters, double? level, String note = '', String? slot}) async {
    final n = Sqflite.firstIntValue(await db.rawQuery('SELECT COALESCE(MAX(ord), -1) + 1 FROM set_log WHERE session_id = ?', [sessionId])) ?? 0;
    final s = SetLog(
        id: _uuid.v4(), sessionId: sessionId, exerciseId: exerciseId, kg: kg, reps: reps, ord: n, at: DateTime.now(), type: type, rest: rest, side: side, secs: secs, meters: meters, level: level, note: note, slot: slot == exerciseId ? null : slot);
    await db.insert('set_log', {...s.toJson(), 'at': s.at!.millisecondsSinceEpoch});
    return s;
  }

  /// A cardio set's time, distance and level (C17); its reps stay the whole minutes.
  Future<void> updateCardio(String id, int secs, double? meters, double? level) =>
      db.update('set_log', {'secs': secs, 'reps': (secs / 60).round(), 'meters': meters, 'level': level}, where: 'id = ?', whereArgs: [id]);

  Future<void> updateSet(String id, double kg, int reps) => db.update('set_log', {'kg': kg, 'reps': reps}, where: 'id = ?', whereArgs: [id]);

  /// Type, effort, RPE, note or side of a set already logged.
  Future<void> updateSetInfo(String id, {SetType? type, int? effort, bool clearEffort = false, double? rpe, bool clearRpe = false, String? note, String? side}) => db.update(
      'set_log',
      {
        if (type != null) 'type': type.name,
        if (effort != null || clearEffort) 'effort': effort,
        if (rpe != null || clearRpe) 'rpe': rpe,
        if (note != null) 'note': note,
        if (side != null) 'side': side,
      },
      where: 'id = ?',
      whereArgs: [id]);

  // ---- body weight ----
  Future<void> logBody(double kg, {double? fat, DateTime? at}) =>
      db.insert('body', {'id': _uuid.v4(), 'at': (at ?? DateTime.now()).millisecondsSinceEpoch, 'kg': kg, 'fat': fat});

  /// Weigh-ins, newest first: (id, when, kg, body fat %).
  Future<List<(String, DateTime, double?, double?)>> bodyLog() async => [
        for (final r in await db.query('body', orderBy: 'at DESC'))
          (r['id'] as String, DateTime.fromMillisecondsSinceEpoch(r['at'] as int), (r['kg'] as num?)?.toDouble(), (r['fat'] as num?)?.toDouble())
      ];

  Future<void> deleteBody(String id) => db.delete('body', where: 'id = ?', whereArgs: [id]);

  // ---- pinned exercise notes ----
  Future<String> exNote(String exerciseId) async {
    final r = await db.query('ex_note', where: 'exercise_id = ?', whereArgs: [exerciseId]);
    return r.isEmpty ? '' : r.first['note'] as String;
  }

  Future<void> setExNote(String exerciseId, String note) => note.trim().isEmpty
      ? db.delete('ex_note', where: 'exercise_id = ?', whereArgs: [exerciseId])
      : db.insert('ex_note', {'exercise_id': exerciseId, 'note': note.trim()}, conflictAlgorithm: ConflictAlgorithm.replace);

  /// Undo a delete: the same set back, with its id and order.
  Future<void> restoreSet(SetLog s) => db.insert('set_log', {...s.toJson(), 'at': (s.at ?? DateTime.now()).millisecondsSinceEpoch}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> deleteSet(String id) => db.delete('set_log', where: 'id = ?', whereArgs: [id]);

  Future<List<SetLog>> setsFor(String sessionId) async {
    final r = await db.query('set_log', where: 'session_id = ?', whereArgs: [sessionId], orderBy: 'ord');
    return [for (final x in r) SetLog.fromJson(x)];
  }

  /// Every set as (workout, exercise, kg, reps, note), by workout and then its order: the History
  /// list in one read, not one [setsFor] per workout (wave 3 B).
  Future<List<Map<String, Object?>>> setLines() => db.rawQuery('SELECT session_id, exercise_id, kg, reps, note FROM set_log ORDER BY session_id, ord');

  /// How many times [setsOf] ran (tests check Progress does not re-read on every rebuild).
  static int setsOfCalls = 0;

  /// The best estimated max of a lift over all its counted sets (0 = none).
  Future<double> bestMax(String exerciseId) async {
    var b = 0.0;
    for (final x in await setsOf(exerciseId)) {
      if (x.counts && x.reps > 0 && e1rm(x.kg, x.reps) > b) b = e1rm(x.kg, x.reps);
    }
    return b;
  }

  /// All finished sets of one exercise, oldest first.
  Future<List<SetLog>> setsOf(String exerciseId) async {
    setsOfCalls++;
    final r = await db.rawQuery(
        'SELECT s.* FROM set_log s JOIN session w ON w.id = s.session_id WHERE s.exercise_id = ? AND w.finished IS NOT NULL ORDER BY s.at',
        [exerciseId]);
    return [for (final x in r) SetLog.fromJson(x)];
  }

  /// Finished sets since [since], oldest first (for weekly totals and the AI's "last 2 weeks").
  Future<List<SetLog>> setsSince(DateTime since) async {
    final r = await db.rawQuery(
        'SELECT s.* FROM set_log s JOIN session w ON w.id = s.session_id WHERE s.at >= ? AND w.finished IS NOT NULL ORDER BY s.at',
        [since.millisecondsSinceEpoch]);
    return [for (final x in r) SetLog.fromJson(x)];
  }

  /// The sets of the finished workouts started on or after [from], oldest first (item #6: a
  /// week report reads its own weeks, not all history).
  Future<List<SetLog>> setsOfWorkoutsSince(DateTime from) async {
    final r = await db.rawQuery(
        // the workouts first, then their sets by the set_by_session index (no scan of all sets)
        'SELECT s.* FROM set_log s WHERE s.session_id IN (SELECT id FROM session WHERE started >= ? AND finished IS NOT NULL) ORDER BY s.at',
        [from.millisecondsSinceEpoch]);
    return [for (final x in r) SetLog.fromJson(x)];
  }

  // The counted sets in SQL: as [SetLog.counts], not a warm-up or drop set (an unknown type reads
  // as a work set, so it counts too).
  static const _counts = "s.type NOT IN ('warmup', 'drop')";

  /// Weight x reps of every counted finished set since [since], in kg, summed by SQLite (item #6;
  /// its sum may differ from a Dart fold in the last bits).
  Future<double> liftedKgSince(DateTime since) async {
    final r = await db.rawQuery(
        'SELECT TOTAL(s.kg * s.reps) v FROM set_log s JOIN session w ON w.id = s.session_id WHERE s.at >= ? AND w.finished IS NOT NULL AND $_counts',
        [since.millisecondsSinceEpoch]);
    return (r.first['v'] as num? ?? 0).toDouble();
  }

  /// The best counted weight with reps of each of [ids] since [since] (finished sets; 0 = none).
  Future<Map<String, double>> topKgSince(List<String> ids, DateTime since) async {
    final r = await db.rawQuery(
        'SELECT s.exercise_id e, MAX(s.kg) v FROM set_log s JOIN session w ON w.id = s.session_id '
        'WHERE s.exercise_id IN (${List.filled(ids.length, '?').join(', ')}) AND s.at >= ? AND w.finished IS NOT NULL AND s.reps > 0 AND $_counts GROUP BY s.exercise_id',
        [...ids, since.millisecondsSinceEpoch]);
    final got = {for (final x in r) x['e'] as String: (x['v'] as num? ?? 0).toDouble()};
    return {for (final id in ids) id: (got[id] ?? 0) > 0 ? got[id]! : 0.0};
  }

  /// Exercise ids that have any finished sets.
  /// How many times [loggedExercises] ran (tests check Progress reads it once per history change).
  static int loggedExercisesCalls = 0;

  Future<List<String>> loggedExercises() async {
    loggedExercisesCalls++;
    final r = await db.rawQuery('SELECT s.exercise_id, COUNT(*) n FROM set_log s JOIN session w ON w.id = s.session_id '
        'WHERE w.finished IS NOT NULL GROUP BY s.exercise_id ORDER BY n DESC');
    return [for (final x in r) x['exercise_id'] as String];
  }

  /// The previous finished session's sets of an exercise ("last time").
  Future<List<SetLog>> lastTime(String exerciseId, {String? notSession}) async {
    final r = await db.rawQuery(
        'SELECT s.session_id FROM set_log s JOIN session w ON w.id = s.session_id WHERE s.exercise_id = ? AND w.finished IS NOT NULL '
        'AND s.session_id != ? ORDER BY s.at DESC LIMIT 1',
        [exerciseId, notSession ?? '']);
    if (r.isEmpty) return [];
    final sid = r.first['session_id'] as String;
    return [for (final x in await setsFor(sid)) if (x.exerciseId == exerciseId) x];
  }

  /// Works the lift state out again from all finished workouts (after a set or workout in
  /// history was changed or deleted). [exerciseIds] are exercise ids; each one's second slots
  /// ("id#T2", "id#B", wave 3 A: they were never worked out again) are rebuilt with it.
  /// All new states are worked out first and then written in one transaction, so a failure
  /// half-way leaves every lift as it was; a lift no longer in the library keeps its state.
  Future<void> rebuildLifts(Iterable<String> exerciseIds, Library lib, Unit unit) async {
    final ids = {for (final id in exerciseIds) id.split('#').first}.toList();
    if (ids.isEmpty) return;
    final q = List.filled(ids.length, '?').join(', ');
    // every key these lifts were logged or saved under
    final keys = <String>{
      ...ids,
      for (final r in await db.rawQuery('SELECT DISTINCT slot FROM set_log WHERE exercise_id IN ($q) AND slot IS NOT NULL', ids)) r['slot'] as String,
      for (final r in await db.rawQuery('SELECT exercise_id FROM lift_state WHERE ${[for (final _ in ids) 'exercise_id LIKE ?'].join(' OR ')}', [for (final id in ids) '$id#%']))
        r['exercise_id'] as String,
    }..removeWhere((k) => !ids.contains(k.split('#').first));
    // two reads, not one per workout: every finished set of these lifts, and the workouts' flags
    final rows = await db.rawQuery(
        'SELECT s.*, w.id AS w_id, w.plan_id AS w_plan, w.day_index AS w_di, w.day AS w_day, w.started AS w_st, w.finished AS w_fin, w.note AS w_note '
        'FROM set_log s JOIN session w ON s.session_id = w.id WHERE s.exercise_id IN ($q) AND w.finished IS NOT NULL ORDER BY w.started, s.ord',
        ids);
    final sessions = <String, Session>{};
    final bySession = <String, List<SetLog>>{};
    for (final r in rows) {
      final sid = r['w_id'] as String;
      sessions[sid] ??= Session.fromRow({'id': sid, 'plan_id': r['w_plan'], 'day_index': r['w_di'], 'day': r['w_day'], 'started': r['w_st'], 'finished': r['w_fin'], 'note': r['w_note']});
      (bySession[sid] ??= []).add(SetLog.fromJson({for (final e in r.entries) if (!e.key.startsWith('w_')) e.key: e.value}));
    }
    final flagsOf = {
      for (final r in await db.query('kv', where: "k LIKE 'flags:%'"))
        (r['k'] as String).substring(6): r['v'] as String,
    };
    final news = <String, LiftState?>{};
    for (final id in keys) {
      final e = lib.byId(id.split('#').first);
      if (e == null) continue; // not in the library any more: its state stays as it is
      final old = await lift(id); // a program's training max and stage are kept, the weights are worked out again
      LiftState? st;
      var runBest = 0.0; // the best estimated max before each replayed workout
      for (final ses in sessions.values) {
        final sets = [for (final x in bySession[ses.id]!) if (x.key == id && x.counts) x]; // its own slot only
        if (sets.isEmpty) continue;
        final item = ses.day.items.where((i) => liftKey(i) == id).firstOrNull ?? ses.day.items.where((i) => i.exerciseId == e.id).firstOrNull;
        final fl = flagsOf[ses.id];
        final flags = fl == null ? const <String, dynamic>{} : jsonDecode(fl) as Map<String, dynamic>;
        final top = sets.map((x) => x.kg).reduce((a, b) => a > b ? a : b);
        if (flags['deload'] == true) {
          // a deload was done at about 90%: it starts the lift at the real weight and moves nothing
          st ??= LiftState(exerciseId: id, workKg: e.bodyweight ? top : roundEx(top / 0.9, e, unit), workReps: e.bodyweight ? (item?.repLow ?? e.repLow) : null);
          continue;
        }
        st ??= LiftState(exerciseId: id, workKg: top, workReps: e.bodyweight ? (item?.repLow ?? e.repLow) : null);
        final nx = nextLiftBy(st, e, sets, unitOfEx(e, unit), repLow: item?.repLow, repHigh: item?.repHigh, histBest: runBest);
        for (final x in sets) {
          if (x.reps > 0 && e1rm(x.kg, x.reps) > runBest) runBest = e1rm(x.kg, x.reps);
        }
        st = flags['excuse'] == true && (nx.misses > st.misses || nx.workKg < st.workKg - 0.01) ? st : nx;
      }
      // a program's max and stage are kept; the max methods (Russian 80%, waves, % of max) worked theirs out again
      const own = {'russian80', 'waves', 'pct_max', 'top_rpe'};
      if (st != null && old != null && (old.tm != null || old.stage != 0) && !own.contains(methodFor(e.id))) st = st.copyWith(tm: old.tm, stage: old.stage);
      news[id] = st;
    }
    // all or nothing (wave 3 A): the old states go only when the new ones are written
    await db.transaction((t) async {
      for (final n in news.entries) {
        await t.delete('lift_state', where: 'exercise_id = ?', whereArgs: [n.key]);
        final st = n.value;
        if (st != null) await t.insert('lift_state', {'exercise_id': st.exerciseId, 'json': jsonEncode(st.toJson())}, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  Future<void> setSessionDayIndex(String id, int i) => db.update('session', {'day_index': i}, where: 'id = ?', whereArgs: [id]);

  // ---- lift state ----
  Future<LiftState?> lift(String exerciseId) async {
    final r = await db.query('lift_state', where: 'exercise_id = ?', whereArgs: [exerciseId]);
    return r.isEmpty ? null : LiftState.fromJson(jsonDecode(r.first['json'] as String) as Map<String, dynamic>);
  }

  Future<void> saveLift(LiftState s) =>
      db.insert('lift_state', {'exercise_id': s.exerciseId, 'json': jsonEncode(s.toJson())}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<List<LiftState>> allLifts() async => [
        for (final x in await db.query('lift_state')) LiftState.fromJson(jsonDecode(x['json'] as String) as Map<String, dynamic>)
      ];

  // ---- everything ----
  Future<void> wipe() => db.transaction((t) async {
        for (final tb in ['kv', 'plan', 'lift_state', 'session', 'set_log', 'body', 'ex_note', ...MealRepo.tables]) {
          await t.delete(tb);
        }
      });
}
