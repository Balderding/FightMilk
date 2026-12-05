import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/log_ask.dart';
import 'package:workout/ai/log_query.dart';
import 'package:workout/ai/tools.dart' show toolHelp;
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/coach_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 D2: Ask your log. Questions answered on the phone from the database (read only).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final now = DateTime(2026, 12, 4, 12); // a Friday
  final profile = Profile(goal: Goal.strength, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  group('reading the question (no model)', () {
    LogQuery? p(String q, {Unit u = Unit.kg, List<String> logged = const []}) => parseLogQuestion(q, lib, u, now, logged: logged);

    test('when did I last squat 140', () {
      final q = p('When did I last squat 140?')!;
      expect((q.tool, q.exerciseId, q.kg, q.reps, q.period.id), (LogTool.lastTime, 'back_squat', 140.0, null, 'all'));
      final r = p('last time I benched 100 kg for 5?')!;
      expect((r.tool, r.exerciseId, r.kg, r.reps), (LogTool.lastTime, 'bench_press', 100.0, 5));
      final x = p('when did i last squat 140x3')!;
      expect((x.kg, x.reps), (140.0, 3));
    });
    test('pounds for a pound user, kilos when said', () {
      expect(p('when did I last bench 225?', u: Unit.lb)!.kg, closeTo(lbToKg(225), 1e-9));
      expect(p('when did I last bench 100 kg?', u: Unit.lb)!.kg, 100);
    });
    test('best, heaviest, est. max, a month, a year', () {
      final b = p('best bench this year')!;
      expect((b.tool, b.exerciseId, b.metric, b.period.id), (LogTool.best, 'bench_press', 'weight', 'this_year'));
      final m = p('Best bench in March?')!;
      expect((m.period.from, m.period.to), (DateTime(2026, 3), DateTime(2026, 4)));
      expect(p('what is my best estimated 1rm deadlift?')!.metric, 'e1rm');
      expect(p('heaviest squat in 2025?')!.period.from, DateTime(2025));
    });
    test('sets of a muscle or a lift', () {
      final c = p('how many sets of chest last week')!;
      expect((c.tool, c.muscle, c.exerciseId, c.period.id), (LogTool.countSets, 'chest', null, 'last_week'));
      expect(c.period.from, DateTime(2026, 11, 23));
      expect(c.period.to, DateTime(2026, 11, 30));
      final b = p('How many sets of back squat this month?')!;
      expect((b.exerciseId, b.muscle), ('back_squat', null), reason: 'a full lift name wins over the muscle word in it');
    });
    test('trend, every drop, most improved, every time at a weight', () {
      final t = p('show every time my deadlift went down')!;
      expect((t.tool, t.exerciseId, t.period.id), (LogTool.trend, 'deadlift', 'all'));
      expect(p('Which lift improved most this year?')!.tool, LogTool.mostImproved);
      final f = p('How many times did I bench 100 or more?')!;
      expect((f.tool, f.kg), (LogTool.findSets, 100.0));
    });
    test('a lift you log wins for a short word', () {
      expect(p('best bench?', logged: ['db_bench_press'])!.exerciseId, 'db_bench_press');
      expect(p('best bench?', logged: ['bench_press', 'db_bench_press'])!.exerciseId, 'bench_press');
    });
    test('requests and advice questions are not log questions', () {
      for (final q in [
        'Set me up a chest, shoulders and arms workout for today.',
        'My bench has been stuck for 3 weeks. What should I change?',
        'What can I do instead of squats if my knees hurt?',
        'I only have 30 minutes today.',
        'log 100x8',
        'how many sets?',
      ]) {
        expect(p(q), isNull, reason: q);
      }
    });
    test('tool lines from an AI', () {
      final a = parseAskLine('ASK: best bench_press e1rm this_year', lib, Unit.kg, now)!;
      expect((a.tool, a.exerciseId, a.metric, a.period.id), (LogTool.best, 'bench_press', 'e1rm', 'this_year'));
      final b = parseAskLine('ASK: last_time back_squat 315 3', lib, Unit.lb, now)!;
      expect(b.kg, closeTo(lbToKg(315), 1e-9));
      expect(b.reps, 3);
      expect(parseAskLine('ASK: count_sets chest last_week', lib, Unit.kg, now)!.muscle, 'chest');
      expect(parseAskLine('ASK: drop_table sets', lib, Unit.kg, now), isNull);
      expect(parseAskLine('DO: deload on', lib, Unit.kg, now), isNull);
      expect(LogQuery(LogTool.best, periodById('this_year', now)!, exerciseId: 'bench_press').askLine(Unit.kg), 'ASK: best bench_press weight this_year');
    });
    test('the grammar and the help list the read-only tools; the AI tool list has them', () {
      final g = logGrammar(['back_squat', 'db_fly']);
      for (final w in ['"last_time "', '"best "', '"count_sets "', '"trend "', '"find_sets "', '"most_improved "', '"db_fly"', '"last_week"', '"march"']) {
        expect(g, contains(w));
      }
      expect(toolHelp(lib), contains('ASK: last_time'));
    });
    test('the model may word an answer only with the numbers it was given', () {
      const facts = 'Last time: Tue 24 Nov, 10 days ago: Back squat 142.5 kg × 3.';
      expect(numbersFromFacts('You squatted 142.5 kg for 3 on 24 Nov, 10 days ago.', facts), isTrue);
      expect(numbersFromFacts('You squatted 145 kg for 3.', facts), isFalse);
      expect(numbersFromFacts('', facts), isFalse);
    });
    test('the look-up code only reads: no writes, no network', () {
      for (final f in ['lib/ai/log_query.dart', 'lib/ai/log_ask.dart']) {
        final src = File(f).readAsStringSync();
        for (final bad in ['insert(', 'update(', 'delete(', 'execute(', 'kvSet', 'package:http', 'dart:io', 'INSERT', 'UPDATE', 'DELETE']) {
          expect(src.contains(bad), isFalse, reason: '$f has $bad');
        }
      }
    });
  });

  /// Five workouts (one not finished) with a warm-up set among them.
  Future<AppState> seeded(DatabaseFactory f) async {
    final dir = Directory.systemTemp.createTempSync('w3d2');
    final s = await AppState.forTest(await Repo.open('${dir.path}/a.db', factory: f), PackStore(dir.path), lib);
    await s.saveProfile(profile);
    final db = s.repo.db;
    var n = 0;
    Future<void> ses(String id, DateTime at, List<(String, double, int, String)> sets, {bool done = true}) async {
      await db.insert('session', {
        'id': id,
        'plan_id': 'p',
        'day_index': 0,
        'day': jsonEncode({'name': 'A', 'items': []}),
        'started': at.millisecondsSinceEpoch,
        'finished': done ? at.add(const Duration(hours: 1)).millisecondsSinceEpoch : null,
        'note': '',
      });
      for (final (ex, kg, reps, type) in sets) {
        n++;
        await db.insert('set_log', {'id': 'x$n', 'session_id': id, 'exercise_id': ex, 'kg': kg, 'reps': reps, 'ord': n, 'at': at.add(Duration(minutes: n)).millisecondsSinceEpoch, 'type': type});
      }
    }

    await ses('s4', DateTime(2025, 6, 10, 18), [('back_squat', 150, 1, 'work')]);
    await ses('s1', DateTime(2026, 11, 3, 18), [('back_squat', 140, 5, 'work'), ('back_squat', 140, 5, 'work'), ('bench_press', 100, 5, 'work')]);
    await ses('s2', DateTime(2026, 11, 24, 18), [('back_squat', 120, 5, 'warmup'), ('back_squat', 142.5, 3, 'work'), ('bench_press', 102.5, 5, 'work'), ('db_fly', 20, 12, 'work')]);
    await ses('s3', DateTime(2026, 12, 1, 18), [('bench_press', 105, 3, 'work'), ('back_squat', 130, 5, 'work')]);
    await ses('s5', DateTime(2026, 12, 3, 18), [('back_squat', 200, 1, 'work')], done: false); // not finished: never counted
    return s;
  }

  group('answers from the database', () {
    late AppState s;
    setUp(() async => s = await seeded(databaseFactoryFfi));
    tearDown(() => s.repo.close());

    Future<Map<String, int>> counts() async => {
          for (final t in ['session', 'set_log', 'kv', 'plan', 'lift_state']) t: ((await s.repo.db.rawQuery('SELECT COUNT(*) n FROM $t')).first['n'] as int),
        };

    test('each kind of question, with the AI off; nothing written', () async {
      expect(s.settings.aiOn, isFalse);
      final before = await counts();
      Future<LogAnswer> ask(String q) async => (await answerLogQuestion(s, q, now: now))!;

      final a = await ask('When did I last squat 140?');
      expect(a.text, 'Last time: Tue 24 Nov, 10 days ago: Back squat 142.5 kg × 3. Before that: Tue 3 Nov (140 kg × 5), Tue 10 Jun 2025 (150 kg × 1).');
      expect(a.lookedFor, 'I looked for: the last time, Back squat, 140 kg or more, any reps.');
      expect(a.workouts.single.$1, 's2');

      expect((await ask('best bench this year')).text, 'Heaviest Bench press this year: 105 kg × 3, on Tue 1 Dec.');
      expect((await ask('how many sets of chest last week?')).text, startsWith('2 sets for chest last week: '));
      expect((await ask('How many sets of back squat this month?')).text, '1 set of Back squat this month, in 1 workout.');
      final tr = await ask('show every time my squat went down');
      expect(tr.text, contains('over 4 workouts'));
      expect(tr.text, contains('It went down 2 times'));
      expect((await ask('How many times did I bench 100 or more?')).text, startsWith('3 workouts with Bench press at 100 kg or more all time: Tue 1 Dec (105 kg × 3)'));
      expect((await ask('Which lift improved most this year?')).text, startsWith('Most improved this year'));
      expect((await ask('when did I last squat 300?')).text, 'No Back squat at 300 kg or more in your log.');
      expect(await answerLogQuestion(s, 'Set me up a leg day', now: now), isNull);
      expect(await counts(), before, reason: 'read only');
    });

    test('ASK lines in an AI reply are looked up here and taken out of the reply', () async {
      final (rest, l) = await runAskLines(s, 'SAY: Let me look.\nASK: best bench_press weight all', now: now);
      expect(rest, 'SAY: Let me look.');
      expect(l.single.text, 'Heaviest Bench press all time: 105 kg × 3, on Tue 1 Dec.');
    });

  });

  group('Ask AI screen', () {
    testWidgets('with the AI off it answers a log question and says what it looked for', (t) async {
      late AppState s;
      await t.runAsync(() async => s = await seeded(databaseFactoryFfiNoIsolate));
      t.view.physicalSize = const Size(1080, 2600);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: CoachScreen(s: s)));
      await t.tap(find.text('How many sets of chest last week?'));
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.textContaining('I looked for: sets, for chest, last week.'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.repo.close());
    });
  });
}
