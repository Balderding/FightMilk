import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// Wave 3 A (MCP's must, 2026-12-04): no backup a user holds is ever lost. Backups written by the
/// released 0.12.0 (test/fixtures/v0120_*, made by tool/make_v0120_fixture_test.dart on git
/// a38c7d8, with a free past workout = day -1, which 0.12.0 itself refused to restore) and by
/// 0.8.0, 0.9.0 and 0.9.4 restore with every row unchanged, by Replace and by Merge.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const tables = ['plan', 'lift_state', 'session', 'set_log', 'body', 'ex_note'];
  const keyOf = {'plan': 'id', 'lift_state': 'exercise_id', 'session': 'id', 'set_log': 'id', 'body': 'id', 'ex_note': 'exercise_id'};

  Future<Repo> fresh(String tag) async => Repo.open('${Directory.systemTemp.createTempSync(tag).path}/r.db', factory: databaseFactoryFfi);

  /// Every row of the file is in the database with the same values (columns the file does not
  /// have may only hold their empty default).
  Future<void> sameRows(Repo r, Map<String, dynamic> j, {bool planActive = true}) async {
    for (final t in tables) {
      final rows = (j[t] as List?) ?? const [];
      final db = {for (final x in await r.db.query(t)) x[keyOf[t]]: x};
      expect(db.length, rows.length, reason: '$t: as many rows as the file');
      for (final row in rows.cast<Map<String, dynamic>>()) {
        final got = db[row[keyOf[t]]];
        expect(got, isNotNull, reason: '$t ${row[keyOf[t]]} came back');
        for (final f in row.keys) {
          if (t == 'plan' && f == 'active' && !planActive) continue;
          expect(got![f], row[f], reason: '$t ${row[keyOf[t]]}.$f');
        }
        for (final f in got!.keys.where((f) => !row.containsKey(f))) {
          expect(got[f] == null || got[f] == '', isTrue, reason: '$t.$f is empty when the file has no such field');
        }
      }
    }
    final kv = {for (final x in await r.db.query('kv')) x['k']: x['v']};
    for (final row in (j['kv'] as List).cast<Map<String, dynamic>>()) {
      expect(kv[row['k']], row['v'], reason: 'setting ${row['k']}');
    }
  }

  for (final v in ['080', '090', '094', '0120']) {
    final ver = v == '0120' ? '0.12.0' : '${v[0]}.${v[1]}.${v[2]}';
    final text = File('test/fixtures/v${v}_backup.json').readAsStringSync();
    final j = jsonDecode(text) as Map<String, dynamic>;
    group('a $ver backup', () {
      test('Replace: every row comes back unchanged, and the app opens it', () async {
        final r = await fresh('bc$v');
        await importBackup(r, text, replace: true);
        await sameRows(r, j);
        final s = await AppState.forTest(r, PackStore(Directory.systemTemp.createTempSync('bcp$v').path), lib);
        await s.reload();
        expect(s.loadProblems, isEmpty);
        expect((await r.history(limit: 100000)).length, (j['session'] as List).where((x) => x['finished'] != null).length);
        await r.close();
      });

      test('Merge into an empty phone: the same rows', () async {
        final r = await fresh('bm$v');
        await importBackup(r, text, replace: false);
        await sameRows(r, j);
        await r.close();
      });

      test('a backup made by today\'s app of the restored data restores the same again', () async {
        final r = await fresh('bt$v');
        await importBackup(r, text, replace: true);
        final again = await exportBackup(r);
        final r2 = await fresh('bt2$v');
        await importBackup(r2, again, replace: true);
        await sameRows(r2, j);
        await r.close();
        await r2.close();
      });
    });
  }

  group('0.12.0 data with a free past workout (day -1)', () {
    final e = jsonDecode(File('test/fixtures/v0120_expect.json').readAsStringSync()) as Map<String, dynamic>;

    test('the fixture is really 0.12.0\'s and holds a day -1 workout', () {
      expect(e['made_by'], contains('FightMilk 0.12.0'));
      expect(e['user_version'], 4);
      expect(e['day_index'], contains(-1));
      final j = jsonDecode(File('test/fixtures/v0120_backup.json').readAsStringSync()) as Map;
      expect(j['schema'], 3, reason: '0.12.0 wrote schema 3');
      expect([for (final x in j['session'] as List) x['day_index']], contains(-1));
    });

    test('the 0.12.0 database opens; its backup restores the free workout with its sets', () async {
      final dir = Directory.systemTemp.createTempSync('bdb');
      File('test/fixtures/v0120.db').copySync('${dir.path}/w.db');
      final s = await AppState.forTest(await Repo.open('${dir.path}/w.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
      await s.reload();
      expect(s.loadProblems, isEmpty);
      expect((await s.repo.history(limit: 100000)).length, e['history']);
      final r = await fresh('bfree');
      await importBackup(r, await exportBackup(s.repo), replace: true);
      final free = await r.session(e['free_session'] as String);
      expect(free?.dayIndex, -1);
      expect(await r.setsFor(free!.id), hasLength(2));
      await s.repo.close();
      await r.close();
    });

    test('a free past workout logged in today\'s app backs up and restores; a day below -1 is still refused', () async {
      final dir = Directory.systemTemp.createTempSync('bnew');
      final s = await AppState.forTest(await Repo.open('${dir.path}/n.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)])]));
      final ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: -1, day: const PlanDay(name: 'Workout', items: []), started: DateTime(2026, 11, 1, 18), finished: DateTime(2026, 11, 1, 19));
      await s.repo.addPastSet(ses, 'bench_press', 60, 8);
      final file = await exportBackup(s.repo);
      final r = await fresh('bnew2');
      await importBackup(r, file, replace: true);
      expect((await r.session(ses.id))?.dayIndex, -1);
      // a hand-made file with day -2 is still damaged
      final j = jsonDecode(file) as Map<String, dynamic>;
      (j['session'] as List).first['day_index'] = -2;
      j.remove('sha256');
      j['format'] = 1;
      await expectLater(importBackup(await fresh('bnew3'), jsonEncode(j), replace: true), throwsA(isA<BackupError>()));
      await s.repo.close();
      await r.close();
    });
  });
}
