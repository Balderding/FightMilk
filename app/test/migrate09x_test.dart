import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// MCP plan 2026-12-02 #2: the data that FightMilk 0.9.0's and 0.9.4's OWN code wrote
/// (test/fixtures/v090.* and v094.*, made by work/old090 and work/old094 with
/// test/zz_make_fixture_test.dart from git 8958d13 and 85ca6dd) opens in today's app.
/// Covers what 0.9.5 gave new meaning to: the old speed setting (no 'method' yet) becomes a way,
/// the old per-lift 'linear' choice stays, the bodyweight lift's reps and the program's training
/// maxes (the same tm / workReps fields the methods use) read back unchanged, 0.9.4's moved
/// training day stays, logging works after, and each version's backup restores.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = <String, String>{};
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async {
    final a = (c.arguments as Map?) ?? {};
    switch (c.method) {
      case 'write':
        store[a['key'] as String] = a['value'] as String;
      case 'read':
        return store[a['key']];
      case 'deleteAll':
        store.clear();
    }
    return null;
  });
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  for (final v in ['090', '094']) {
    final ver = '${v[0]}.${v[1]}.${v[2]}';
    final expectJ = jsonDecode(File('test/fixtures/v${v}_expect.json').readAsStringSync()) as Map<String, dynamic>;

    Future<AppState> open() async {
      final dir = Directory.systemTemp.createTempSync('m$v');
      final path = '${dir.path}/workout.db';
      File('test/fixtures/v$v.db').copySync(path);
      final s = await AppState.forTest(await Repo.open(path, factory: databaseFactoryFfi), PackStore(dir.path), lib);
      await s.reload();
      return s;
    }

    group('$ver data', () {
      test('the fixture is really $ver\'s', () {
        expect(expectJ['made_by'], contains('FightMilk $ver'));
        expect((expectJ['kv'] as Map)['settings'], isNot(contains('"method"')), reason: 'written before the weight methods existed');
      });

      test('opens with nothing failing, and every value reads back as $ver wrote it', () async {
        final s = await open();
        expect(s.loadProblems, isEmpty);
        final st = s.settings;
        expect(st.progSpeed, 'fast');
        expect(st.method, 'fast', reason: 'the old Fast speed becomes the Fast way');
        expect(st.rest, 120);
        expect(st.remindDays, [2, 4]);
        expect(st.remindAt, 7 * 60 + 30);
        expect(st.warmups, isFalse);
        expect(st.missesToDrop, 2);
        expect(st.methodPct, 75);
        expect(st.askWeight, isTrue);
        expect(st.kbHidden, isFalse);
        expect(s.activeGym?.name, 'Home garage');
        expect(s.exScheme['back_squat'], 'linear');
        expect(methodFor('back_squat'), 'linear');
        expect(methodFor('bench_press'), 'fast');
        expect([for (final d in s.plan!.days) d.name], expectJ['plan_days']);
        for (final e in (expectJ['lift_state'] as Map).entries) {
          final was = jsonDecode(e.value as String) as Map;
          final now = await s.repo.lift(e.key as String);
          expect(now?.workKg, (was['work_kg'] as num).toDouble(), reason: e.key as String);
          expect(now?.misses, was['misses'], reason: e.key as String);
          expect(now?.workReps, was['work_reps'], reason: e.key as String);
          expect(now?.tm, (was['tm'] as num?)?.toDouble(), reason: e.key as String);
          expect(now?.stage, was['stage'] ?? 0, reason: e.key as String);
        }
        expect((await s.repo.lift('pull_up'))?.workReps, isNotNull, reason: 'the bodyweight lift keeps its reps');
        final counts = expectJ['counts'] as Map;
        for (final t in counts.keys) {
          expect((await s.repo.db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'], counts[t], reason: t as String);
        }
        expect((await s.repo.history()).length, expectJ['history']);
        expect(await s.repo.exNote('back_squat'), 'knees out, brace');
        expect((await s.repo.db.query('body')).single['kg'], 81.4);
        if (v == '094') expect(s.moved, {'2030-01-07': '2030-01-09'});
        await s.repo.close();
      });

      test('today\'s weights work out from $ver\'s lifts (program and back on a plan)', () async {
        final s = await open();
        // the program's % sets still come from the training max $ver saved
        var withTm = 0;
        for (final it in s.plan!.days.first.items) {
          final t = await s.targetFor(it);
          if (it.exerciseId == expectJ['program_first'] && t.tm != null) withTm++;
        }
        expect(withTm, greaterThan(0), reason: 'the program lift keeps its training max');
        // back on a plan with no program: every lift gets a weight, and a lift the program gave a
        // training max moves on from its own working weight (the methods must not read that max)
        await s.makeBuiltInPlan();
        for (final d in s.plan!.days) {
          for (final it in d.items) {
            await s.targetFor(it); // never throws
          }
        }
        final saved = {for (final e in (expectJ['lift_state'] as Map).entries) e.key as String: jsonDecode(e.value as String) as Map};
        var checked = 0;
        for (final id in ['back_squat', 'bench_press', 'deadlift', 'overhead_press']) {
          final was = saved[id]!;
          expect(was['tm'], isNotNull, reason: '$id got a training max from the program');
          final t = await s.targetFor(PlanItem(exerciseId: id, sets: 3, repLow: 5, repHigh: 8, restSec: 120));
          // its working weight on the plate step (0.9.x programs saved 72 kg; the bar step is 2.5 kg), far from the max
          expect(t.kg, closeTo((was['work_kg'] as num).toDouble(), 1.25), reason: '$id (${methodFor(id)}) starts from its working weight');
          expect(t.tm, isNull, reason: '$id: no training max outside a program');
          checked++;
        }
        expect(checked, 4);
        await s.repo.close();
      });

      test('after the update, logging and finishing work', () async {
        final s = await open();
        await s.startWorkout();
        final it = s.session!.day.items.first;
        await s.repo.logSet(s.session!.id, it.exerciseId, 60, 5, slot: liftKey(it));
        await s.finishWorkout();
        expect((await s.repo.history()).length, (expectJ['history'] as int) + 1);
        expect(await s.repo.lift(liftKey(it)), isNotNull);
        await s.repo.close();
      });

      test('$ver\'s backup restores into today\'s app', () async {
        final text = File('test/fixtures/v${v}_backup.json').readAsStringSync();
        final dir = Directory.systemTemp.createTempSync('m${v}b');
        final s = await AppState.forTest(await Repo.open('${dir.path}/n.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
        await importBackup(s.repo, text, replace: true);
        await s.reload();
        expect(s.loadProblems, isEmpty);
        expect((await s.repo.history()).length, expectJ['history']);
        expect(s.settings.method, 'fast');
        expect(s.exScheme['back_squat'], 'linear');
        expect(s.activeGym?.name, 'Home garage');
        expect((await s.repo.lift('back_squat'))?.tm, 120);
        await s.repo.close();
      });
    });
  }

  group('a bad saved setting', () {
    test('takes its own default; the others are kept; each bad one is named', () {
      final bad = <String>[];
      final st = Settings.fromJson({
        'rest': 'abc',
        'remindAt': 1095.0, // a whole number written as a double still reads
        'sound': 'loud',
        'method': 'nope',
        'progSpeed': 'fast',
        'methodPct': 200,
        'remindDays': [1, 'x', 9, 3],
        'aiOn': 'yes',
        'ai': {'kind': 'nope'},
        'steps': {'barbell_kg': 'a', 'dumbbell_kg': 1.25},
        'buzz': false,
        'missesToDrop': 0,
        'formula': 'brzycki',
      }, bad: bad);
      expect(st.rest, isNull);
      expect(st.remindAt, 1095);
      expect(st.sound, 'off'); // a bad value falls back to the default (off since 12-03)
      expect(st.method, 'fast', reason: 'an unknown way falls back to the old speed');
      expect(st.methodPct, 75);
      expect(st.remindDays, [1, 3]);
      expect(st.aiOn, isFalse);
      expect(st.ai.model, 'claude-opus-5-5');
      expect(st.steps, {'dumbbell_kg': 1.25});
      expect(st.buzz, isFalse, reason: 'a good value next to bad ones is kept');
      expect(st.missesToDrop, 2);
      expect(st.formula, 'brzycki');
      expect(bad.toSet(), {'rest', 'sound', 'method', 'methodPct', 'remindDays', 'aiOn', 'ai', 'steps', 'missesToDrop'});
    });

    test('every good saved value round-trips without a problem', () {
      final bad = <String>[];
      const s = Settings(rest: 150, sound: 'simple', remindDays: [1, 5], method: 'russian80', methodPct: 85, steps: {'barbell_kg': 1.25}, weighAt: 420);
      final back = Settings.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>, bad: bad);
      expect(bad, isEmpty);
      expect(jsonEncode(back.toJson()), jsonEncode(s.toJson()));
    });

    test('a phone with a bad setting and an unknown per-lift way opens with the rest kept', () async {
      final dir = Directory.systemTemp.createTempSync('mbad');
      final s = await AppState.forTest(await Repo.open('${dir.path}/b.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
      await s.repo.kvSet('settings', jsonEncode({...const Settings(buzz: false, rest: 150).toJson(), 'sound': 7}));
      await s.repo.kvSet('ex_prefs', jsonEncode({'scheme': {'back_squat': 'linear', 'leg_press': 'from_the_future'}}));
      await s.reload();
      expect(s.settings.buzz, isFalse);
      expect(s.settings.rest, 150);
      expect(s.settings.sound, 'off'); // the default since 12-03
      expect(s.loadProblems, ['setting "sound"']);
      expect(s.exScheme, {'back_squat': 'linear'});
      await s.repo.close();
    });
  });
}
