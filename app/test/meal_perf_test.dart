// Speed with 10 years of food (Meal Plan, research 4 section 3).
//
// Run alone:   flutter test --concurrency=1 --tags perf test/meal_perf_test.dart
// Part of the normal suite like perf_history_test; leave it out with --exclude-tags perf.
@Tags(['perf'])
library;

// ignore_for_file: avoid_print, invalid_use_of_visible_for_testing_member
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// Time budgets in ms on this PC, median of 3 runs, the perf_history_test rule: about 3x the time
/// measured, rounded up, never under 300 ms, so a busy PC does not make the test flaky; they catch
/// a screen that reads "all entries" instead of a range. Measured with 10 years of food (53,762
/// entries) when written (2026-12-05): one day 0, Today card 0, month 0, averages 3, a year 3, all
/// 30, recent foods 1, copy a day 18, log one 8, backup 1304 ms. The read budgets are the design's
/// (research 4 section 3), far above these; the backup's is 3x.
const budgetDayMs = 300; // the food home: one day's entries
const budgetTodayCardMs = 300; // one day's totals
const budgetMonthMs = 300; // a calendar month of totals
const budgetAverageMs = 300; // week and month averages with their targets
const budgetYearMs = 400; // a year of day totals (food history page, 1-year chart)
const budgetAllMs = 700; // every day's totals (the "all" chart)
const budgetRecentMs = 300; // recent foods
const budgetCopyMs = 300; // copy a day
const budgetLogMs = 300; // log one entry
const budgetBackupMs = 4000; // the whole backup with 10 years of food (on a worker isolate)

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);

  Future<int> timed(String what, Future<void> Function() f, {int n = 3}) async {
    final ms = <int>[];
    for (var i = 0; i < n; i++) {
      final sw = Stopwatch()..start();
      await f();
      ms.add(sw.elapsedMilliseconds);
    }
    ms.sort();
    print('$what: ${ms[ms.length ~/ 2]} ms (runs $ms)');
    return ms[ms.length ~/ 2];
  }

  /// 10 years of food ending yesterday: 4 meals, 3-5 items each, about 1 day in 12 not logged,
  /// a target change every ~3 months (and a few one-day exceptions), weekly weigh-ins.
  Future<(Repo, String, String, int)> fill(Directory dir) async {
    final r = await Repo.open('${dir.path}/food.db', factory: databaseFactoryFfi);
    final rnd = Random(7);
    final now = DateTime.now();
    final last = dayKey(DateTime(now.year, now.month, now.day - 1));
    final first = addDays(last, -3650);
    var n = 0;
    await r.db.transaction((t) async {
      var b = t.batch();
      for (var i = 0; i <= 3650; i++) {
        final d = addDays(first, i);
        final day = parseDay(d)!;
        if (rnd.nextInt(12) == 0) continue;
        for (var s = 0; s < 4; s++) {
          final items = 3 + rnd.nextInt(3);
          for (var k = 0; k < items; k++) {
            final g = 50.0 + rnd.nextInt(250);
            final id = 'e${n++}';
            b.insert('meal_entry', {
              'id': id, 'day': d, 'slot': mealSlots[s], 'ord': k, 'at': day.add(Duration(hours: 7 + s * 4, minutes: k)).millisecondsSinceEpoch, //
              'food_id': rnd.nextInt(5) == 0 ? null : 'b:${rnd.nextInt(400)}', 'name': 'Food ${rnd.nextInt(400)}', 'grams': g, 'portion': '', 'qty': null,
              'kcal': g * 1.8, 'protein': g * 0.1, 'carbs': g * 0.2, 'fat': g * 0.06, 'fiber': g * 0.02, 'src': 'search', 'ai_conf': null, 'batch': null, 'note': '', 'json': '{}',
            });
          }
        }
        if (i % 90 == 0) b.insert('meal_target', {'id': 't$i', 'from_day': d, 'only_day': 0, 'kcal': 2000.0 + rnd.nextInt(800), 'protein': 150.0, 'carbs': 250.0, 'fat': 70.0, 'goal': 'keep', 'set_at': day.millisecondsSinceEpoch, 'json': '{}'});
        if (i % 45 == 7) b.insert('meal_target', {'id': 'o$i', 'from_day': d, 'only_day': 1, 'kcal': 3000.0, 'protein': null, 'carbs': null, 'fat': null, 'goal': '', 'set_at': day.millisecondsSinceEpoch, 'json': '{}'});
        if (i % 7 == 0) b.insert('body', {'id': 'b$i', 'at': day.add(const Duration(hours: 7)).millisecondsSinceEpoch, 'kg': 80.0 + rnd.nextDouble() * 4, 'fat': null, 'json': '{}'});
        if (i % 200 == 199) {
          await b.commit(noResult: true);
          b = t.batch();
        }
      }
      await b.commit(noResult: true);
    });
    return (r, first, last, n);
  }

  test('10 years of food: every screen\'s read stays in its budget; the totals use the day index', () async {
    final dir = Directory.systemTemp.createTempSync('mperf');
    final (r, first, last, n) = await fill(dir);
    print('food entries: $n, from $first to $last');
    expect(n, greaterThan(45000));
    final m = r.meals;

    final plan = [for (final x in await r.db.rawQuery('EXPLAIN QUERY PLAN SELECT day, TOTAL(kcal) FROM meal_entry WHERE day BETWEEN ? AND ? GROUP BY day', [first, last])) x['detail'] as String].join(' | ');
    expect(plan, contains('meal_by_day'), reason: plan);

    final monthStart = addDays(last, -30), weekStart = addDays(last, -6), yearStart = addDays(last, -364);
    final day = await timed('food home (one day)', () => m.day(last));
    final card = await timed('Today card (one day totals)', () => m.dayTotals(last));
    final month = await timed('calendar month totals', () => m.totals(monthStart, last));
    final avg = await timed('week + month averages', () async {
      final book = await m.targetBook();
      await m.average(weekStart, last, book: book);
      await m.average(monthStart, last, book: book);
    });
    final year = await timed('a year of day totals', () => m.totals(yearStart, last));
    final all = await timed('all day totals (10 years)', () => m.totals(first, last));
    final recent = await timed('recent foods', () => m.recentFoods());
    final today = dayKey(DateTime.now());
    final from = (await m.days(monthStart, last)).last; // a logged day
    var copies = <MealEntry>[];
    final copy = await timed('copy a day', () async => copies = await m.copy(from, today));
    final log = await timed('log one entry', () => m.log(MealEntry(day: today, slot: 'snack', at: DateTime.now(), name: 'Banana', grams: 120, kcal: 107)));
    expect(copies, isNotEmpty);

    // the numbers agree with a fold over the rows
    final rows = await m.range(yearStart, last);
    final t = await m.totals(yearStart, last);
    expect(t.values.fold<double>(0, (a, d) => a + d.kcal), closeTo(rows.fold<double>(0, (a, e) => a + e.kcal), 1e-3));

    final backup = await timed('backup with 10 years of food', () => exportBackup(r), n: 1);

    expect(day, lessThan(budgetDayMs));
    expect(card, lessThan(budgetTodayCardMs));
    expect(month, lessThan(budgetMonthMs));
    expect(avg, lessThan(budgetAverageMs));
    expect(year, lessThan(budgetYearMs));
    expect(all, lessThan(budgetAllMs));
    expect(recent, lessThan(budgetRecentMs));
    expect(copy, lessThan(budgetCopyMs));
    expect(log, lessThan(budgetLogMs));
    expect(backup, lessThan(budgetBackupMs));
    await r.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('logging food with years of history bumps foodVersion only: History\'s workout caches stay', () async {
    final dir = Directory.systemTemp.createTempSync('mperf2');
    final (r, _, _, _) = await fill(dir);
    final s = await AppState.forTest(r, PackStore(dir.path), lib);
    final h = s.historyVersion, f = s.foodVersion;
    await r.meals.log(MealEntry(day: dayKey(DateTime.now()), slot: 'lunch', at: DateTime.now(), name: 'Rice', grams: 200, kcal: 260));
    s.foodChanged();
    expect(s.historyVersion, h);
    expect(s.foodVersion, f + 1);
    await r.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  }, timeout: const Timeout(Duration(minutes: 5)));
}
