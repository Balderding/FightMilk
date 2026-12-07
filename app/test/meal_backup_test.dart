import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/export.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/meal_export.dart';
import 'package:workout/meals/meal_repo.dart';

/// Meal Plan backups (schema 5) and exports (research 4, 1.5-1.6 and tests 5-11).
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const keyOf = {'food': 'id', 'food_pref': 'food_id', 'saved_meal': 'id', 'meal_entry': 'id', 'meal_target': 'id'};

  Future<Repo> fresh(String tag) async => Repo.open('${Directory.systemTemp.createTempSync(tag).path}/r.db', factory: databaseFactoryFfi);

  /// A phone with a food diary of every kind of row.
  Future<Repo> diary(String tag) async {
    final r = await fresh(tag);
    final m = r.meals;
    final bread = await m.saveFood(MyFood(id: m.newFoodId(), name: 'My bread', brand: 'Home', kcal100: 250, p100: 9, c100: 48, f100: 3, fiber100: 4, portions: const [FoodPortion('1 slice', 40)]));
    await m.saveFood(MyFood(id: m.newFoodId(), src: 'ai', name: 'Curry (photo)', kcal100: 140, p100: 8, c100: 12, f100: 7, hidden: true));
    await m.log(bread.entry('2026-11-30', 'breakfast', 80, portion: '1 slice', qty: 2, at: DateTime(2026, 11, 30, 8)));
    await m.log(MealEntry(day: '2026-11-30', slot: 'snack', at: DateTime(2026, 11, 30, 16), name: 'Cake', kcal: 400, source: 'quick', note: 'birthday'));
    await m.logAll([
      MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), name: 'Steak', grams: 200, kcal: 500, p: 50, f: 32, source: 'photo', confidence: 0.8),
      MealEntry(day: '2026-12-01', slot: 'dinner', at: DateTime(2026, 12, 1, 19), foodId: 'b:fries', name: '=Fries', grams: 150, kcal: 470, c: 60, f: 22, source: 'photo', confidence: 0.55),
    ], batch: m.newBatch());
    await m.saveMeal('Usual breakfast', const [SavedItem(foodId: 'b:oats', name: 'Oats', grams: 80, portion: '1 cup', qty: 1, kcal: 300, p: 10, c: 54, f: 6), SavedItem(name: 'Milk', kcal: 160)]);
    await m.setTarget(MealTarget(fromDay: '2026-11-01', kcal: 2300, protein: 160, carbs: 250, fat: 70, goal: 'keep', setAt: DateTime(2026, 11, 1, 9)));
    await m.setTarget(MealTarget(fromDay: '2026-12-01', onlyDay: true, kcal: 2800, setAt: DateTime(2026, 11, 30, 9)));
    await m.setPref(const FoodPref('b:oats', fav: true, portion: '1 cup', grams: 80));
    await r.logBody(81.5, at: DateTime(2026, 12, 1, 7));
    // planned ahead: a meal next week and a target from next month
    await m.log(MealEntry(day: dayKey(DateTime.now().add(const Duration(days: 7))), slot: 'lunch', at: DateTime.now(), name: 'Planned', kcal: 500));
    await m.setTarget(MealTarget(fromDay: dayKey(DateTime.now().add(const Duration(days: 30))), kcal: 2400));
    return r;
  }

  Future<Map<String, List<Map<String, Object?>>>> mealRows(Repo r) async => {for (final t in MealRepo.tables) t: await r.db.query(t, orderBy: keyOf[t])};

  group('backup schema 5', () {
    test('Replace and Merge give the same meal rows (NULL food id, quick add, AI confidence, portions, only-day targets)', () async {
      final a = await diary('bk1');
      final want = await mealRows(a);
      expect(want['meal_entry'], hasLength(5));
      final text = await exportBackup(a);
      final j = jsonDecode(text) as Map<String, dynamic>;
      expect(j['schema'], 5);
      for (final replace in [true, false]) {
        final b = await fresh('bk1$replace');
        await importBackup(b, text, replace: replace);
        expect(await mealRows(b), want, reason: replace ? 'Replace' : 'Merge');
        await b.close();
      }
      await a.close();
    });

    test('a file from a newer FightMilk (schema 6) is refused with the words 0.13.0 uses for schema 5', () async {
      final a = await diary('bk2');
      final j = jsonDecode(await exportBackup(a)) as Map<String, dynamic>;
      j['schema'] = backupSchema + 1;
      j.remove('sha256');
      j['format'] = 1;
      final b = await fresh('bk2b');
      await expectLater(importBackup(b, jsonEncode(j), replace: true), throwsA(isA<BackupError>().having((e) => e.message, 'message', contains('newer FightMilk'))));
      await a.close();
      await b.close();
    });

    test('damaged meal rows are refused and nothing changes', () async {
      final a = await diary('bk3');
      final good = jsonDecode(await exportBackup(a)) as Map<String, dynamic>;
      final b = await diary('bk3b');
      final before = await mealRows(b);
      final cases = <String, void Function(Map<String, dynamic>)>{
        'bad day key': (j) => (j['meal_entry'] as List).first['day'] = '2026-13-40',
        'a day far ahead': (j) => (j['meal_entry'] as List).first['day'] = '2030-01-01',
        'kcal -1': (j) => (j['meal_entry'] as List).first['kcal'] = -1,
        'kcal 99999': (j) => (j['meal_entry'] as List).first['kcal'] = 99999,
        'fat 150 per 100 g': (j) => (j['food'] as List).first['fat'] = 150,
        'unknown field': (j) => (j['meal_entry'] as List).first['photo'] = '/data/x.jpg',
        'portions not JSON': (j) => (j['food'] as List).first['portions'] = '[{"n":',
        'saved items damaged': (j) => (j['saved_meal'] as List).first['items'] = '[{"name": 5}]',
        'unknown slot': (j) => (j['meal_entry'] as List).first['slot'] = 'brunch',
        'target 100 kcal': (j) => (j['meal_target'] as List).first['kcal'] = 100,
        'target bad day': (j) => (j['meal_target'] as List).first['from_day'] = '1-1-2026',
        'two entries one id': (j) => (j['meal_entry'] as List)[1]['id'] = (j['meal_entry'] as List)[0]['id'],
        'food_pref without id': (j) => (j['food_pref'] as List).first.remove('food_id'),
        'ai_conf 2': (j) => (j['meal_entry'] as List).first['ai_conf'] = 2,
      };
      for (final c in cases.entries) {
        final j = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
        c.value(j);
        j.remove('sha256');
        j['format'] = 1;
        for (final replace in [true, false]) {
          await expectLater(importBackup(b, jsonEncode(j), replace: replace), throwsA(isA<BackupError>()), reason: c.key);
        }
      }
      expect(await mealRows(b), before);
      // an unknown source is allowed (a newer minor value) and reads as 'manual'
      final j = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
      (j['meal_entry'] as List).first['src'] = 'barcode';
      j.remove('sha256');
      j['format'] = 1;
      final c = await fresh('bk3c');
      await importBackup(c, jsonEncode(j), replace: true);
      expect((await c.meals.entry((j['meal_entry'] as List).first['id'] as String))!.source, 'manual');
      await a.close();
      await b.close();
      await c.close();
    });

    test('without body data: the file has empty meal tables, and a Replace keeps the phone\'s diary', () async {
      final a = await diary('bk4');
      final text = await exportBackup(a, body: false);
      final j = jsonDecode(text) as Map<String, dynamic>;
      expect(j['hasBody'], false);
      for (final t in MealRepo.tables) {
        expect(j[t], isEmpty, reason: t);
      }
      expect(text, isNot(contains('Steak')));
      final b = await diary('bk4b');
      final mine = await mealRows(b);
      await importBackup(b, text, replace: true);
      expect(await mealRows(b), mine);
      await a.close();
      await b.close();
    });

    test('Replace from a 0.13.0 backup (schema 4, no meal tables) keeps the phone\'s food diary', () async {
      final text = File('test/fixtures/v0130_backup.json').readAsStringSync();
      final j = jsonDecode(text) as Map<String, dynamic>;
      expect(j['schema'], 4);
      for (final t in MealRepo.tables) {
        expect(j.containsKey(t), isFalse, reason: t);
      }
      final b = await diary('bk8');
      final mine = await mealRows(b);
      expect(mine['meal_entry'], isNotEmpty);
      await importBackup(b, text, replace: true);
      expect(await mealRows(b), mine);
      expect(await b.db.query('session'), hasLength((j['session'] as List).length), reason: 'the rest is replaced');
      await b.close();
    });

    test('Replace from a schema-5 file with empty meal tables (and body data) still empties the diary', () async {
      final a = await fresh('bk9');
      final text = await exportBackup(a);
      final j = jsonDecode(text) as Map<String, dynamic>;
      expect(j['schema'], 5);
      expect(j.containsKey('hasBody'), isFalse);
      for (final t in MealRepo.tables) {
        expect(j[t], isEmpty, reason: t);
      }
      final b = await diary('bk9b');
      await importBackup(b, text, replace: true);
      for (final e in (await mealRows(b)).entries) {
        expect(e.value, isEmpty, reason: e.key);
      }
      await a.close();
      await b.close();
    });

    test('a merge of the same diary from another phone (other ids) brings no entry in twice; a target on the same day keeps the phone\'s', () async {
      final a = await diary('bk5');
      final j = jsonDecode(await exportBackup(a)) as Map<String, dynamic>;
      // the other phone: the same entries under new ids, one minute later; one new entry; its own target for 2026-11-01
      var n = 0;
      for (final e in (j['meal_entry'] as List).cast<Map<String, dynamic>>()) {
        e['id'] = 'other-${n++}';
        e['at'] = (e['at'] as int) + 60000;
      }
      (j['meal_entry'] as List).add({...(j['meal_entry'] as List).first as Map<String, dynamic>, 'id': 'other-new', 'day': '2026-12-02', 'name': 'Apple', 'kcal': 80});
      for (final t in (j['meal_target'] as List).cast<Map<String, dynamic>>()) {
        t['id'] = 'other-t-${t['from_day']}';
        t['kcal'] = 1900;
      }
      (j['meal_target'] as List).add({...(j['meal_target'] as List).first as Map<String, dynamic>, 'id': 'other-t-new', 'from_day': '2026-12-03', 'kcal': 2000});
      j.remove('sha256');
      j['format'] = 1;
      await importBackup(a, jsonEncode(j), replace: false);
      expect(await a.db.query('meal_entry'), hasLength(6), reason: '5 of the phone + the new one');
      expect((await a.meals.day('2026-12-02')).single.name, 'Apple');
      expect((await a.meals.targetOn('2026-11-15'))!.kcal, 2300, reason: 'the phone\'s target wins');
      expect((await a.meals.targetOn('2026-12-01'))!.kcal, 2800);
      expect((await a.meals.targetOn('2026-12-03'))!.kcal, 2000, reason: 'a new change comes in');
      await a.close();
    });

    test('a large food diary goes into the backup and restores (isolate path)', () async {
      final r = await fresh('bk6');
      final l = [
        for (var i = 0; i < backupIsolateRows + 500; i++)
          MealEntry(day: addDays('2020-01-01', i ~/ 5), slot: mealSlots[i % 4], at: parseDay(addDays('2020-01-01', i ~/ 5))!.add(Duration(hours: 7 + i % 5)), name: 'f$i', grams: 100, kcal: 200, p: 10),
      ];
      await r.meals.logAll(l);
      final text = await exportBackup(r);
      final b = await fresh('bk6b');
      await importBackup(b, text, replace: true);
      expect((await b.db.rawQuery('SELECT COUNT(*) c FROM meal_entry')).first['c'], l.length);
      await r.close();
      await b.close();
    });

    test('M5 recipes: a recipe (src recipe, its ingredients in json) round-trips; a damaged recipe part is refused; plain foods with any json map still restore', () async {
      final a = await diary('bk8');
      final rec = Recipe(items: const [SavedItem(foodId: 'b:beef', name: 'Minced beef', grams: 500, kcal: 1250, p: 100, f: 90), SavedItem(name: 'Olive oil', kcal: 120, f: 14)], cookedGrams: 900, serves: 4);
      final saved = await a.meals.saveRecipe('Chilli', rec);
      // a plain food with something of its own in json (an older or newer app's) is not a recipe
      await a.meals.saveFood(MyFood(id: a.meals.newFoodId(), name: 'Granola', kcal100: 450, p100: 10, c100: 60, f100: 18, extra: const {'note': 'x', 'items': 5}));
      final want = await mealRows(a);
      final text = await exportBackup(a);
      for (final replace in [true, false]) {
        final b = await fresh('bk8$replace');
        await importBackup(b, text, replace: replace);
        expect(await mealRows(b), want, reason: replace ? 'Replace' : 'Merge');
        final back = Recipe.of((await b.meals.myFood(saved.id))!)!;
        expect(back.items.map((x) => x.name), ['Minced beef', 'Olive oil']);
        expect(back.cookedGrams, 900);
        expect(back.serves, 4);
        await b.close();
      }
      final good = jsonDecode(text) as Map<String, dynamic>;
      final c = await fresh('bk8c');
      for (final bad in ['{"items": 5, "cooked_g": 900, "serves": 4}', '{"items": [], "cooked_g": 0}', '{"items": [{"name": 3}], "cooked_g": 900}', '{"items": [], "cooked_g": 900, "serves": 2.5}', '{}']) {
        final j = jsonDecode(jsonEncode(good)) as Map<String, dynamic>;
        (j['food'] as List).firstWhere((x) => x['src'] == 'recipe')['json'] = bad;
        j.remove('sha256');
        j['format'] = 1;
        await expectLater(importBackup(c, jsonEncode(j), replace: true), throwsA(isA<BackupError>()), reason: bad);
      }
      expect(await c.meals.myFoods(hidden: true), isEmpty, reason: 'nothing changed');
      await a.close();
      await c.close();
    });

    test('meal photo links never leave the phone and survive a Replace', () async {
      final a = await diary('bk7');
      await a.kvSet('meal_photos', jsonEncode({'x': '/data/user/0/app/meal_photos/x.jpg'}));
      final text = await exportBackup(a);
      expect(text, isNot(contains('meal_photos')));
      await importBackup(a, text, replace: true);
      expect(await a.kvGet('meal_photos'), isNotNull);
      for (final k in ExportKind.values) {
        final f = await buildExport(k, a, lib, const ExportOptions(unit: Unit.kg, body: true), factory: databaseFactoryFfi);
        final parts = f.name.endsWith('.zip') || f.name.endsWith('.xlsx') ? [for (final m in ZipDecoder().decodeBytes(f.bytes).files) if (m.isFile) Uint8List.fromList(m.content as List<int>)] : [f.bytes];
        for (final p in parts) {
          expect(latin1.decode(p).contains('meal_photos'), isFalse, reason: '$k');
        }
      }
      await a.close();
    });
  });

  group('food exports', () {
    String text(ExportFile f) => utf8.decode(f.bytes);

    test('every entry (CSV): columns, the formula guard, the date range', () async {
      final r = await diary('ex1');
      final all = text(await buildExport(ExportKind.foodCsv, r, lib, const ExportOptions(unit: Unit.kg, body: true)));
      final lines = all.trim().split('\r\n');
      expect(lines.first, foodCsvHeader.map((h) => '"$h"').join(','));
      expect(lines, hasLength(6));
      expect(all, contains('"2026-11-30","08:00","breakfast","My bread","2","1 slice","80","200","7.2","38.4","2.4","3.2","search","",""'));
      expect(all, contains('"2026-11-30","16:00","snack","Cake","","","","400","0","0","0","","quick","","birthday"'));
      expect(all, contains('"\'=Fries"'), reason: 'a name a spreadsheet would run is guarded');
      expect(all, contains('"0.55"'));
      final dec = text(await buildExport(ExportKind.foodCsv, r, lib, ExportOptions(unit: Unit.kg, body: true, from: DateTime(2026, 12, 1), to: DateTime(2026, 12, 2))));
      expect(dec.trim().split('\r\n'), hasLength(3));
      expect(dec, isNot(contains('Cake')));
      await r.close();
    });

    test('day totals and targets (CSV): that day\'s target, the body weight in the unit asked', () async {
      final r = await diary('ex2');
      final all = text(await buildExport(ExportKind.foodDaysCsv, r, lib, ExportOptions(unit: Unit.lb, body: true, from: DateTime(2026, 11, 1), to: DateTime(2026, 12, 1))));
      final lines = all.trim().split('\r\n');
      expect(lines.first, contains('"Body weight (lb)"'));
      expect(lines, hasLength(3));
      expect(lines[1], '"2026-11-30","600","7.2","38.4","2.4","3.2","2300","160","250","70","2",""');
      expect(lines[2], '"2026-12-01","970","50","60","54","0","2800","","","","2","179.68"');
      await r.close();
    });

    test('the food diary CSV is the file asked for: no body-data question, never headers only', () async {
      final r = await diary('ex4');
      expect(bodyKinds, isNot(contains(ExportKind.foodCsv)));
      expect(datedKinds, contains(ExportKind.foodCsv));
      final f = text(await buildExport(ExportKind.foodCsv, r, lib, const ExportOptions(unit: Unit.kg)));
      expect(f.trim().split('\r\n'), hasLength(6));
      expect(f, contains('"Cake"'));
      expect(f, isNot(contains('81.5')), reason: 'no body weight in the entry file');
      await r.close();
    });

    test('food day totals: the body-data answer only decides the body-weight column', () async {
      final r = await diary('ex5');
      expect(bodyKinds, contains(ExportKind.foodDaysCsv));
      expect(datedKinds, contains(ExportKind.foodDaysCsv));
      final range = (from: DateTime(2026, 11, 1), to: DateTime(2026, 12, 1));
      final no = text(await buildExport(ExportKind.foodDaysCsv, r, lib, ExportOptions(unit: Unit.kg, from: range.from, to: range.to))).trim().split('\r\n');
      expect(no, hasLength(3), reason: 'the food rows are there without the yes');
      expect(no[2], '"2026-12-01","970","50","60","54","0","2800","","","","2",""');
      final yes = text(await buildExport(ExportKind.foodDaysCsv, r, lib, ExportOptions(unit: Unit.kg, body: true, from: range.from, to: range.to))).trim().split('\r\n');
      expect(yes[2], '"2026-12-01","970","50","60","54","0","2800","","","","2","81.5"');
      await r.close();
    });

    test('without body consent: no food sheets, not in the zip, no meal tables in the SQLite copy', () async {
      final r = await diary('ex3');
      final x = await buildExport(ExportKind.xlsx, r, lib, const ExportOptions(unit: Unit.kg));
      final xs = [for (final m in ZipDecoder().decodeBytes(x.bytes).files) if (m.isFile) utf8.decode(m.content as List<int>, allowMalformed: true)].join();
      expect(xs, isNot(contains('Steak')));
      final xYes = await buildExport(ExportKind.xlsx, r, lib, const ExportOptions(unit: Unit.kg, body: true));
      expect([for (final m in ZipDecoder().decodeBytes(xYes.bytes).files) if (m.isFile) utf8.decode(m.content as List<int>, allowMalformed: true)].join(), contains('Steak'));
      final z = await buildExport(ExportKind.all, r, lib, const ExportOptions(unit: Unit.kg));
      expect([for (final m in ZipDecoder().decodeBytes(z.bytes).files) m.name].where((n) => n.contains('food')), isEmpty);
      final zYes = await buildExport(ExportKind.all, r, lib, const ExportOptions(unit: Unit.kg, body: true));
      expect([for (final m in ZipDecoder().decodeBytes(zYes.bytes).files) m.name].where((n) => n.contains('food')), hasLength(2));
      for (final body in [false, true]) {
        final f = await buildExport(ExportKind.sqlite, r, lib, ExportOptions(unit: Unit.kg, body: body), factory: databaseFactoryFfi);
        final dir = Directory.systemTemp.createTempSync('exsq');
        File('${dir.path}/c.sqlite').writeAsBytesSync(f.bytes);
        final db = await databaseFactoryFfi.openDatabase('${dir.path}/c.sqlite');
        for (final t in MealRepo.tables) {
          final n = (await db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'] as int;
          if (body) {
            expect(n, (await r.db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'], reason: 'sqlite with body: $t');
          } else {
            expect(n, 0, reason: 'sqlite without body: $t');
          }
        }
        await db.close();
      }
      await r.close();
    });

    test('the format notes name the food files', () {
      expect(formatNotes, contains('Food days'));
      expect(formatNotes, contains('Meal photos are never'));
    });
  });
}
