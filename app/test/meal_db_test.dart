import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/meal_repo.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// Meal Plan data (research 4 sections 1 and 5): database v5, the migration from v4, and the
/// repo: logging, totals, edit, delete with Undo, copy, targets over time, averages, history.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  Future<Repo> fresh(String tag) async => Repo.open('${Directory.systemTemp.createTempSync(tag).path}/r.db', factory: databaseFactoryFfi);

  Future<Set<String>> names(Database db, String type) async => {for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = ?", [type])) r['name'] as String};

  group('database v5', () {
    test('a fresh database is v5 with the five meal tables and their indexes', () async {
      final r = await fresh('m5');
      expect((await r.db.rawQuery('PRAGMA user_version')).first['user_version'], 5);
      expect(await names(r.db, 'table'), containsAll(MealRepo.tables));
      expect(await names(r.db, 'index'), containsAll(['meal_by_day', 'meal_by_food', 'meal_by_at', 'target_by_day']));
      await r.close();
    });

    for (final v in ['080', '090', '094', '0120', '0130']) {
      test('the $v database (v4 or older) upgrades to v5: every old row unchanged, meal tables empty', () async {
        final dir = Directory.systemTemp.createTempSync('mig$v');
        final path = '${dir.path}/w.db';
        File('test/fixtures/v$v.db').copySync(path);
        // the rows as the old app left them, read without the app's upgrade
        final raw = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
        final oldVersion = (await raw.rawQuery('PRAGMA user_version')).first['user_version'] as int;
        final oldTables = (await names(raw, 'table')).where((t) => !t.startsWith('sqlite_') && t != 'android_metadata').toList()..sort();
        final before = {for (final t in oldTables) t: await raw.query(t, orderBy: 'rowid')};
        await raw.close();
        expect(oldVersion, lessThan(5));
        expect(oldTables.toSet().intersection(MealRepo.tables.toSet()), isEmpty);

        final r = await Repo.open(path, factory: databaseFactoryFfi);
        expect((await r.db.rawQuery('PRAGMA user_version')).first['user_version'], 5);
        for (final t in oldTables) {
          final after = await r.db.query(t, orderBy: 'rowid');
          expect(after.length, before[t]!.length, reason: '$t row count');
          for (var i = 0; i < after.length; i++) {
            final b = before[t]![i];
            for (final f in b.keys) {
              expect(after[i][f], b[f], reason: '$t row $i.$f');
            }
          }
        }
        for (final t in MealRepo.tables) {
          expect(await r.db.query(t), isEmpty, reason: '$t starts empty');
        }
        final s = await AppState.forTest(r, PackStore(dir.path), lib);
        await s.reload();
        expect(s.loadProblems, isEmpty);
        // and the new tables work on the upgraded file
        await r.meals.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'Oats', grams: 80, kcal: 300, p: 10));
        expect((await r.meals.dayTotals('2026-12-01')).kcal, 300);
        await r.close();
      });
    }

    test('wipe empties the meal tables too', () async {
      final r = await fresh('mw');
      await r.meals.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'Oats', kcal: 300));
      await r.meals.setTarget(MealTarget(fromDay: '2026-12-01', kcal: 2200));
      await r.wipe();
      for (final t in MealRepo.tables) {
        expect(await r.db.query(t), isEmpty, reason: t);
      }
      await r.close();
    });
  });

  group('day keys', () {
    test('real days only', () {
      expect(parseDay('2026-12-05'), DateTime(2026, 12, 5));
      expect(parseDay('2026-13-40'), isNull);
      expect(parseDay('2026-02-30'), isNull);
      expect(parseDay('2026-1-5'), isNull);
      expect(parseDay('x'), isNull);
      expect(addDays('2026-12-31', 1), '2027-01-01');
      expect(addDays('2026-03-01', -1), '2026-02-28');
      expect(dayKey(DateTime(2026, 3, 9, 23, 59)), '2026-03-09');
    });

    test('an entry logged at 23:59 stays on its day after midnight and a time-zone change', () async {
      final r = await fresh('mk');
      final late = DateTime(2026, 11, 30, 23, 59);
      await r.meals.log(MealEntry(day: dayKey(late), slot: 'snack', at: late, name: 'Yoghurt', kcal: 120));
      // the day is the stored key: an `at` read in another zone (simulated: a later time) changes nothing
      final e = (await r.meals.day('2026-11-30')).single;
      expect(e.day, '2026-11-30');
      expect(await r.meals.day('2026-12-01'), isEmpty);
      await r.meals.update(e.copyWith(at: late.add(const Duration(hours: 9))));
      expect((await r.meals.day('2026-11-30')).single.name, 'Yoghurt');
      await r.close();
    });
  });

  group('logging, totals, edit, delete, Undo', () {
    test('day totals = the sum of the entries; slot order kept', () async {
      final r = await fresh('mt');
      final m = r.meals;
      await m.log(MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), name: 'Rice', grams: 200, kcal: 260, p: 5, c: 56, f: 0.6));
      await m.log(MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), name: 'Oats', grams: 80, kcal: 300, p: 10, c: 54, f: 6, fiber: 8));
      await m.log(MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), name: 'Milk', grams: 250, kcal: 160, p: 8, c: 12, f: 9));
      await m.log(MealEntry(day: '2026-12-01', slot: 'snack', at: DateTime(2026, 12, 1, 16), name: 'Quick add', kcal: 200, source: 'quick'));
      final d = await m.day('2026-12-01');
      expect([for (final e in d) e.name], ['Oats', 'Milk', 'Rice', 'Quick add']);
      expect([for (final e in d) e.ord], [0, 1, 0, 0]);
      final t = await m.dayTotals('2026-12-01');
      expect(t.kcal, closeTo(920, 1e-9));
      expect(t.p, closeTo(23, 1e-9));
      expect(t.c, closeTo(122, 1e-9));
      expect(t.f, closeTo(15.6, 1e-9));
      expect(t.fiber, closeTo(8, 1e-9));
      expect(t.entries, 4);
      expect(d.last.grams, isNull, reason: 'a quick add has no grams');
      expect((await m.dayTotals('2026-12-02')).entries, 0);
      await r.close();
    });

    test('bad entries are refused before anything is written', () async {
      final r = await fresh('mbad');
      final ok = MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'Oats', kcal: 300);
      for (final bad in [
        ok.copyWith(day: '2026-13-40'),
        ok.copyWith(slot: 'brunch'),
        ok.copyWith(kcal: -1),
        ok.copyWith(kcal: 99999),
        ok.copyWith(p: double.nan),
        ok.copyWith(confidence: 1.5),
        ok.copyWith(day: '1989-12-31'),
        ok.copyWith(day: dayKey(DateTime.now().add(const Duration(days: 400)))),
        ok.copyWith(at: DateTime.now().add(const Duration(days: 3))),
      ]) {
        expect(() => r.meals.logAll([ok, bad]), throwsArgumentError, reason: '$bad');
      }
      expect(await r.db.query('meal_entry'), isEmpty);
      await r.close();
    });

    test('edit: a new amount scales the snapshot; a move to another day moves its totals; Undo puts it back', () async {
      final r = await fresh('me');
      final m = r.meals;
      final e = await m.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), foodId: 'b:1', name: 'Chicken', grams: 100, kcal: 165, p: 31, c: 0, f: 3.6));
      await m.log(MealEntry(day: '2026-12-02', slot: 'lunch', at: DateTime(2026, 12, 2, 12), name: 'Soup', kcal: 90));
      final before = await m.update(e.scaledTo(150));
      expect(before!.grams, 100);
      var t = await m.dayTotals('2026-12-01');
      expect(t.kcal, closeTo(247.5, 1e-9));
      expect(t.p, closeTo(46.5, 1e-9));
      // move to the next day: it goes to the end of that slot
      await m.update(e.scaledTo(150).copyWith(day: '2026-12-02'));
      expect((await m.dayTotals('2026-12-01')).entries, 0);
      final d2 = await m.day('2026-12-02');
      expect([for (final x in d2) x.name], ['Soup', 'Chicken']);
      expect(d2.last.ord, 1);
      // Undo of the edits: the first state again
      await m.putBack(before);
      t = await m.dayTotals('2026-12-01');
      expect(t.kcal, 165);
      expect((await m.entry(e.id!))!.ord, e.ord);
      expect((await m.dayTotals('2026-12-02')).kcal, 90);
      await r.close();
    });

    test('a quick add (no grams) keeps its numbers when re-amounted', () {
      final q = MealEntry(day: '2026-12-01', slot: 'snack', at: DateTime(2026, 12, 1), name: 'Cake', kcal: 400);
      expect(q.scaledTo(50).kcal, 400);
    });

    test('editing or hiding a food never changes old entries', () async {
      final r = await fresh('mf');
      final m = r.meals;
      final food = await m.saveFood(MyFood(id: m.newFoodId(), name: 'My bread', kcal100: 250, p100: 9, c100: 48, f100: 3, portions: const [FoodPortion('1 slice', 40)]));
      await m.log(food.entry('2026-12-01', 'breakfast', 80, portion: '1 slice', qty: 2));
      await m.saveFood(MyFood(id: food.id, name: 'My bread (new recipe)', kcal100: 300, p100: 10, c100: 50, f100: 6, created: food.created));
      await m.hideFood(food.id);
      final e = (await m.day('2026-12-01')).single;
      expect(e.name, 'My bread');
      expect(e.kcal, closeTo(200, 1e-9));
      expect(e.foodId, food.id);
      expect(await m.myFoods(), isEmpty, reason: 'hidden from the list');
      expect((await m.myFoods(hidden: true)).single.name, 'My bread (new recipe)', reason: 'hidden, never deleted');
      await m.hideFood(food.id, hidden: false);
      expect(await m.myFoods(), hasLength(1));
      expect(() => m.saveFood(MyFood(id: 'x', name: 'Fat', kcal100: 900, f100: 150)), throwsArgumentError);
      await r.close();
    });

    test('delete -> totals drop; Undo -> the same id, order and totals', () async {
      final r = await fresh('md');
      final m = r.meals;
      final a = await m.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'A', kcal: 100));
      final b = await m.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'B', kcal: 200));
      await m.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'C', kcal: 300));
      final gone = await m.delete(b.id!);
      expect(gone.single.name, 'B');
      expect((await m.dayTotals('2026-12-01')).kcal, 400);
      await m.restoreMeals(gone);
      final d = await m.day('2026-12-01');
      expect([for (final x in d) x.name], ['A', 'B', 'C']);
      expect(d[1].id, b.id);
      expect(d[1].ord, b.ord);
      expect((await m.dayTotals('2026-12-01')).kcal, 600);
      expect(a.ord, 0);
      await r.close();
    });

    test('a photo batch is deleted and restored together', () async {
      final r = await fresh('mb');
      final m = r.meals;
      final batch = m.newBatch();
      final l = await m.logAll([
        MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), name: 'Steak', grams: 200, kcal: 500, p: 50, f: 32, source: 'photo', confidence: 0.8),
        MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), name: 'Fries', grams: 150, kcal: 470, c: 60, f: 22, source: 'photo', confidence: 0.6),
      ], batch: batch);
      await m.log(MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), name: 'Water', kcal: 0));
      expect(l.every((e) => e.batch == batch), isTrue);
      final gone = await m.deleteBatch(batch);
      expect(gone, hasLength(2));
      expect([for (final e in await m.day('2026-12-01')) e.name], ['Water']);
      await m.restoreMeals(gone);
      expect([for (final e in await m.day('2026-12-01')) e.name], ['Steak', 'Fries', 'Water']);
      expect((await m.dayTotals('2026-12-01')).kcal, 970);
      expect((await m.day('2026-12-01')).first.confidence, 0.8);
      await r.close();
    });

    test('copy yesterday\'s breakfast: new ids, source copy, one batch, order kept, appended; Undo removes only that batch', () async {
      final r = await fresh('mc');
      final m = r.meals;
      final y = await m.logAll([
        MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), name: 'Oats', grams: 80, kcal: 300),
        MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), name: 'Milk', grams: 250, kcal: 160),
        MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'Soup', kcal: 90),
      ]);
      await m.log(MealEntry(day: '2026-12-02', slot: 'breakfast', at: DateTime(2026, 12, 2, 8), name: 'Coffee', kcal: 5));
      final c = await m.copy('2026-12-01', '2026-12-02', slot: 'breakfast', at: DateTime(2026, 12, 2, 8, 30));
      expect([for (final e in c) e.name], ['Oats', 'Milk']);
      expect(c.every((e) => e.source == 'copy' && e.day == '2026-12-02' && e.batch == c.first.batch), isTrue);
      expect({for (final e in c) e.id}.intersection({for (final e in y) e.id}), isEmpty);
      expect([for (final e in await m.day('2026-12-02')) '${e.name}#${e.ord}'], ['Coffee#0', 'Oats#1', 'Milk#2']);
      // a whole day into another slot
      final all = await m.copy('2026-12-01', '2026-12-03', toSlot: 'dinner');
      expect([for (final e in all) e.slot], ['dinner', 'dinner', 'dinner']);
      // Undo of the first copy
      await m.deleteBatch(c.first.batch!);
      expect([for (final e in await m.day('2026-12-02')) e.name], ['Coffee']);
      expect(await m.day('2026-12-01'), hasLength(3), reason: 'the source day is untouched');
      expect(await m.copy('2026-11-01', '2026-12-02'), isEmpty);
      await r.close();
    });
  });

  group('targets over time', () {
    test('a change on day D: days before keep the old target, D and after the new; one-day exceptions; the newer of two on one day', () async {
      final r = await fresh('mtg');
      final m = r.meals;
      expect(await m.targetOn('2026-12-01'), isNull, reason: 'no target: totals without bars');
      await m.setTarget(MealTarget(fromDay: '2026-11-01', kcal: 2500, protein: 160, goal: 'keep', setAt: DateTime(2026, 11, 1)));
      await m.setTarget(MealTarget(fromDay: '2026-12-01', kcal: 2200, protein: 170, carbs: 220, fat: 70, goal: 'lose', setAt: DateTime(2026, 12, 1, 9)));
      await m.setTarget(MealTarget(fromDay: '2026-12-01', kcal: 2100, protein: 170, goal: 'lose', setAt: DateTime(2026, 12, 1, 18)));
      final refeed = await m.setTarget(MealTarget(fromDay: '2026-12-06', onlyDay: true, kcal: 2800, setAt: DateTime(2026, 12, 2)));
      expect((await m.targetOn('2026-10-31')), isNull);
      expect((await m.targetOn('2026-11-30'))!.kcal, 2500);
      expect((await m.targetOn('2026-12-01'))!.kcal, 2100, reason: 'the newer set_at wins');
      expect((await m.targetOn('2026-12-05'))!.kcal, 2100);
      expect((await m.targetOn('2026-12-06'))!.kcal, 2800, reason: 'the one-day exception');
      expect((await m.targetOn('2026-12-07'))!.kcal, 2100, reason: 'only that day');
      expect((await m.targetOn('2026-11-15'))!.carbs, isNull);
      await m.undoTarget(refeed.id!);
      expect((await m.targetOn('2026-12-06'))!.kcal, 2100);
      expect(() => m.setTarget(MealTarget(fromDay: '2026-12-08', kcal: 100)), throwsArgumentError);
      expect(() => m.setTarget(MealTarget(fromDay: '2026-12-32', kcal: 2000)), throwsArgumentError);
      expect(() => m.setTarget(MealTarget(fromDay: dayKey(DateTime.now().add(const Duration(days: 400))), kcal: 2000)), throwsArgumentError);
      // a meal planned for next week and a target from next month are taken (and back up, see meal_backup_test)
      final next = dayKey(DateTime.now().add(const Duration(days: 30)));
      expect((await m.setTarget(MealTarget(fromDay: next, kcal: 2000))).fromDay, next);
      await m.log(MealEntry(day: dayKey(DateTime.now().add(const Duration(days: 7))), slot: 'lunch', at: DateTime.now(), name: 'Planned', kcal: 500));
      await r.close();
    });

    test('averages over logged days only, each day against its own target; none logged says so', () async {
      final r = await fresh('mav');
      final m = r.meals;
      await m.setTarget(MealTarget(fromDay: '2026-11-01', kcal: 2000, protein: 150, setAt: DateTime(2026, 11, 1)));
      await m.setTarget(MealTarget(fromDay: '2026-11-04', kcal: 2600, setAt: DateTime(2026, 11, 4)));
      for (final (d, k, p) in [('2026-11-02', 1800.0, 140.0), ('2026-11-03', 2200.0, 160.0), ('2026-11-05', 2500.0, 100.0)]) {
        await m.log(MealEntry(day: d, slot: 'lunch', at: parseDay(d)!, name: 'x', kcal: k, p: p));
      }
      final a = await m.average('2026-11-01', '2026-11-07');
      expect(a.days, 3);
      expect(a.kcal, closeTo(2166.67, 0.01));
      expect(a.p, closeTo(133.33, 0.01));
      expect(a.targetDays, 3);
      expect(a.targetKcal, closeTo((2000 + 2000 + 2600) / 3, 1e-9));
      expect(a.targetP, 150, reason: 'over the two days that had a protein target');
      final none = await m.average('2026-10-01', '2026-10-07');
      expect(none.days, 0);
      expect(none.kcal, 0);
      expect(none.targetKcal, isNull);
    });
  });

  group('history queries', () {
    test('totals for a range match a Dart fold; logged days; span; chart series', () async {
      final r = await fresh('mh');
      final m = r.meals;
      final all = <MealEntry>[];
      for (var i = 0; i < 40; i++) {
        if (i % 7 == 3) continue; // unlogged days
        final d = addDays('2026-10-01', i);
        for (var k = 0; k < 3; k++) {
          all.add(MealEntry(day: d, slot: mealSlots[k], at: parseDay(d)!.add(Duration(hours: 8 + 4 * k)), name: 'f$k', grams: 100.0 + k, kcal: 300.0 + i + k, p: 20.0 + k, c: 30, f: 10));
        }
      }
      await m.logAll(all);
      final t = await m.totals('2026-10-05', '2026-10-31');
      final want = <String, double>{};
      for (final e in all.where((e) => e.day.compareTo('2026-10-05') >= 0 && e.day.compareTo('2026-10-31') <= 0)) {
        want[e.day] = (want[e.day] ?? 0) + e.kcal;
      }
      expect(t.keys.toList(), want.keys.toList());
      for (final d in want.keys) {
        expect(t[d]!.kcal, closeTo(want[d]!, 1e-9), reason: d);
        expect(t[d]!.entries, 3);
      }
      expect(await m.days('2026-10-01', '2026-10-07'), ['2026-10-01', '2026-10-02', '2026-10-03', '2026-10-05', '2026-10-06', '2026-10-07']);
      expect(await m.span(), ('2026-10-01', '2026-11-09'));
      final s = await m.series('2026-10-01', '2026-10-02', what: 'protein');
      expect(s, [('2026-10-01', 63.0), ('2026-10-02', 63.0)]);
      expect((await m.range('2026-10-01', '2026-10-01')).map((e) => e.name), ['f0', 'f1', 'f2']);
      await r.close();
    });

    test('recent foods: the last 90 days, newest first, one row per food, with its last amount; limit', () async {
      final r = await fresh('mr');
      final m = r.meals;
      final now = DateTime(2026, 12, 5, 12);
      Future<void> eat(String name, String? id, DateTime at, double g) =>
          m.log(MealEntry(day: dayKey(at), slot: 'lunch', at: at, foodId: id, name: name, grams: g, kcal: g * 2));
      await eat('Old', 'b:old', now.subtract(const Duration(days: 120)), 100);
      await eat('Oats', 'b:oats', now.subtract(const Duration(days: 10)), 60);
      await eat('Oats', 'b:oats', now.subtract(const Duration(days: 2)), 80);
      await eat('Typed soup', null, now.subtract(const Duration(days: 5)), 300);
      await eat('Banana', 'b:banana', now.subtract(const Duration(days: 1)), 120);
      final l = await m.recentFoods(now: now);
      expect([for (final x in l) x.name], ['Banana', 'Oats', 'Typed soup']);
      expect(l[1].grams, 80, reason: 'the newest amount');
      expect(l[1].times, 2);
      expect((await m.recentFoods(now: now, limit: 2)).length, 2);
      final again = l.first.entry('2026-12-05', 'snack');
      expect(again.source, 'recent');
      expect(again.kcal, 240);
      expect((await m.lastOf('b:oats'))!.grams, 80);
      expect(await m.lastOf('b:none'), isNull);
      await r.close();
    });

    test('saved meals and food choices', () async {
      final r = await fresh('ms');
      final m = r.meals;
      await m.logAll([
        MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), foodId: 'b:oats', name: 'Oats', grams: 80, portion: '1 cup', qty: 1, kcal: 300, p: 10),
        MealEntry(day: '2026-12-01', slot: 'breakfast', at: DateTime(2026, 12, 1, 8), name: 'Milk', grams: 250, kcal: 160, p: 8),
      ]);
      final saved = await m.saveMealFrom('My usual breakfast', '2026-12-01', slot: 'breakfast');
      expect(saved.items, hasLength(2));
      expect((await m.savedMeals()).single.kcal, 460);
      final l = await m.logSaved(saved, '2026-12-03', 'breakfast');
      expect(l.every((e) => e.source == 'saved' && e.batch == l.first.batch), isTrue);
      expect((await m.dayTotals('2026-12-03')).kcal, 460);
      final gone = await m.deleteSavedMeal(saved.id);
      expect(await m.savedMeals(), isEmpty);
      await m.restoreSavedMeal(gone!);
      expect((await m.savedMeals()).single.items.first.portion, '1 cup');

      await m.rememberPortion('b:oats', '1 cup', 80);
      await m.setFav('b:oats', true);
      final p = await m.pref('b:oats');
      expect(p!.fav, isTrue);
      expect(p.portion, '1 cup');
      expect(p.grams, 80);
      expect((await m.favs()).single.foodId, 'b:oats');
      await r.close();
    });
  });

  test('a food write bumps foodVersion, never historyVersion', () async {
    final dir = Directory.systemTemp.createTempSync('mv');
    final r = await Repo.open('${dir.path}/v.db', factory: databaseFactoryFfi);
    final s = await AppState.forTest(r, PackStore(dir.path), lib);
    final h = s.historyVersion, f = s.foodVersion;
    await r.meals.log(MealEntry(day: '2026-12-01', slot: 'lunch', at: DateTime(2026, 12, 1, 12), name: 'Banana', kcal: 105));
    s.foodChanged();
    expect(s.foodVersion, f + 1);
    expect(s.historyVersion, h);
    await r.close();
  });
}
