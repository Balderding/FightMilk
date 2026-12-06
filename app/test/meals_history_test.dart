import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/export.dart' show ExportKind;
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/ui/history/food_charts.dart';
import 'package:workout/meals/ui/history/food_history.dart';
import 'package:workout/meals/ui/history/food_stats.dart';
import 'package:workout/meals/ui/meal_day_screen.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/a11y.dart' show spokenDate;
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/export_screen.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/month_grid.dart' show MonthGrid;
import 'package:workout/ui/progress_screen.dart';
import 'package:workout/ui/theme.dart';

/// Meal Plan M2-history: History → Food (list, averages, quiet streak, calendar, CSV buttons),
/// the food and body-weight charts on Progress, hide numbers, large text, and that food never
/// reloads the workout History.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 5, repHigh: 5, restSec: 90);
  final prof = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  // ---------- the words and sums (pure) ----------

  group('food_stats', () {
    final t2000 = MealTarget(fromDay: '2026-01-01', kcal: 2000, protein: 150, setAt: DateTime(2026));

    test('a day against its own target: under, near (10 %), above; none without a target', () {
      expect(dayMark(const DayTotals('2026-12-01', kcal: 1500, entries: 3), t2000), DayMark.under);
      expect(dayMark(const DayTotals('2026-12-01', kcal: 2150, entries: 3), t2000), DayMark.near);
      expect(dayMark(const DayTotals('2026-12-01', kcal: 2300, entries: 3), t2000), DayMark.above);
      expect(dayMark(const DayTotals('2026-12-01', kcal: 2300, entries: 3), null), DayMark.none);
      expect(dayMark(const DayTotals('2026-12-01'), t2000), DayMark.none);
    });

    test('the day row says the numbers against the target, "above target" in words; hidden: only the count', () {
      expect(foodDayLine(const DayTotals('2026-12-01', kcal: 2243, p: 158.4, entries: 5), t2000), '2,240 of 2,000 kcal · protein 158 of 150 g · above target');
      expect(foodDayLine(const DayTotals('2026-12-01', kcal: 1800, p: 90, entries: 1), null), '1,800 kcal · protein 90 g');
      final hidden = foodDayLine(const DayTotals('2026-12-01', kcal: 2243, p: 158, entries: 5), t2000, hide: true);
      expect(hidden, '5 items logged');
      expect(hidden, isNot(contains('kcal')));
      expect(foodDaySpoken(const DayTotals('2026-12-01', kcal: 2010, entries: 2), t2000), ', logged, 2,010 of 2,000 calories, near target');
      expect(foodDaySpoken(const DayTotals('2026-12-01', kcal: 2010, entries: 2), t2000, hide: true), ', logged');
      expect(foodDaySpoken(null, t2000), '');
    });

    test('month header: logged days and their average', () {
      final l = [const DayTotals('2026-12-01', kcal: 2000, entries: 2), const DayTotals('2026-12-02', kcal: 2360, entries: 4)];
      expect(foodMonthHeader(2026, 12, l), 'December 2026 · 2 days logged · avg 2,180 kcal');
      expect(foodMonthHeader(2026, 12, l, hide: true), 'December 2026 · 2 days logged');
    });

    test('weeks run Monday to Sunday, months to their last day; days so far', () {
      expect(weekOfDay('2026-12-05'), ('2026-11-30', '2026-12-06')); // a Saturday
      expect(weekOfDay('2026-12-05', back: 1), ('2026-11-23', '2026-11-29'));
      expect(monthOfDay('2026-03-15', back: 1), ('2026-02-01', '2026-02-28'));
      expect(monthOfDay('2026-01-10', back: 1), ('2025-12-01', '2025-12-31'));
      expect(daysSoFar('2026-11-30', '2026-12-06', '2026-12-05'), 6);
      expect(daysSoFar('2026-11-23', '2026-11-29', '2026-12-05'), 7);
      expect(daysSoFar('2026-12-07', '2026-12-13', '2026-12-05'), 0);
    });

    test('averages: over logged days only, each against its own target; none logged says so', () {
      final book = TargetBook([MealTarget(fromDay: '2026-11-01', kcal: 2000, protein: 150, setAt: DateTime(2026)), MealTarget(fromDay: '2026-12-02', kcal: 2400, protein: 160, setAt: DateTime(2026))]);
      final a = MealAverage.of(const [DayTotals('2026-12-01', kcal: 1900, p: 140, entries: 3), DayTotals('2026-12-03', kcal: 2500, p: 150, entries: 3)], book);
      final l = averageLines(a, daysInRange: 7, soFar: false);
      expect(l.first, 'Average 2,200 of 2,200 kcal'); // (2000 + 2400) / 2: each day its own target
      expect(l, contains('Protein 145 of 155 g'));
      expect(l, contains('2 of 7 days logged'));
      expect(averageLines(a, daysInRange: 7, soFar: false, simple: true).any((x) => x.startsWith('Carbs')), isFalse);
      expect(averageLines(a, daysInRange: 7, soFar: false, hide: true), ['2 of 7 days logged']);
      expect(averageLines(const MealAverage(), daysInRange: 3, soFar: true), ['Nothing logged yet in these days.']);
    });

    test('the quiet streak: logged days of the last 7, nothing when none, no pressure words', () {
      expect(streakLine({'2026-12-05', '2026-12-04', '2026-12-01'}, '2026-12-05'), 'Logged 3 of the last 7 days');
      expect(streakLine({for (var i = 0; i < 7; i++) addDays('2026-12-05', -i)}, '2026-12-05'), 'Logged each of the last 7 days');
      expect(streakLine({'2026-11-01'}, '2026-12-05'), isNull);
      final words = [
        streakLine({'2026-12-05'}, '2026-12-05')!,
        foodDayLine(const DayTotals('2026-12-01', kcal: 3000, entries: 2), MealTarget(fromDay: '2026-01-01', kcal: 2000, setAt: DateTime(2026))),
        ...averageLines(const MealAverage(), daysInRange: 7, soFar: false),
      ].join(' ').toLowerCase();
      for (final w in ['missed', 'broke', 'fail', 'bad', 'too much', 'over your', 'warning', 'streak lost']) {
        expect(words, isNot(contains(w)));
      }
    });

    test('chart points: logged days, or one per week as the mean of its logged days; rolling mean', () {
      final days = [const DayTotals('2026-11-30', kcal: 2000, entries: 1), const DayTotals('2026-12-02', kcal: 3000, entries: 1), const DayTotals('2026-12-08', kcal: 1000, p: 50, entries: 1), const DayTotals('2026-12-09')];
      expect(foodPoints(days, 'kcal').map((p) => p.$2), [2000, 3000, 1000]);
      expect(foodPoints(days, 'protein').last.$2, 50);
      final w = foodPoints(days, 'kcal', weekly: true);
      expect(w.map((p) => p.$2), [2500, 1000]);
      expect(w.first.$1, DateTime(2026, 11, 30));
      final r = rollingMean([(DateTime(2026, 12, 1), 10), (DateTime(2026, 12, 3), 20), (DateTime(2026, 12, 9), 30)]);
      expect(r, [10, 15, 25]); // the 9th is 8 days after the 1st: the 1st drops out, the 3rd stays
    });
  });

  // ---------- the screens ----------

  Future<AppState> app(WidgetTester t, {bool meals = true, bool hide = false, bool simple = false}) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('m2h');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [PlanDay(name: 'A', items: const [bench])]));
      await s.saveSettings(s.settings.copyWith(mealsOn: meals, mealHide: hide, simple: simple));
    });
    return s;
  }

  final today = dayKey(DateTime.now());

  /// Food on today, yesterday and 3 days ago (one day above its target), a target from a month ago.
  Future<void> food(WidgetTester t, AppState s) => t.runAsync(() async {
        final now = DateTime.now();
        final m = s.repo.meals;
        await m.setTarget(MealTarget(fromDay: addDays(today, -30), kcal: 2000, protein: 150, carbs: 220, fat: 70, setAt: now.subtract(const Duration(minutes: 5))));
        await m.logAll([
          MealEntry(day: today, slot: 'breakfast', at: now, name: 'Oats', grams: 80, kcal: 300, p: 10, c: 54, f: 6),
          MealEntry(day: today, slot: 'lunch', at: now, name: 'Chicken and rice', grams: 400, kcal: 1700, p: 120, c: 160, f: 50),
          MealEntry(day: addDays(today, -1), slot: 'dinner', at: now, name: 'Pizza', grams: 500, kcal: 2600, p: 100, c: 300, f: 110),
          MealEntry(day: addDays(today, -3), slot: 'snack', at: now, name: 'Apple', grams: 180, kcal: 95, p: 0.5, c: 25, f: 0.3),
        ]);
        s.foodChanged();
      });

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Widget host(AppState s, Widget Function() page, {double scale = 1}) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => MaterialApp(
          theme: buildTheme(),
          builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: w!),
          home: Scaffold(body: page()),
        ),
      );

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  testWidgets('Meal Plan off: History has no Workouts / Food switch and Progress no food charts', (t) async {
    final s = await app(t, meals: false);
    await food(t, s);
    await t.pumpWidget(host(s, () => HistoryScreen(s: s)));
    await settle(t);
    expect(find.byKey(const Key('historyKind')), findsNothing);
    await t.pumpWidget(host(s, () => ProgressScreen(s: s)));
    await settle(t);
    expect(find.byType(FoodChartsCard), findsNothing);
    await done(t);
  });

  testWidgets('History → Food: logged days newest first with month header, averages and the quiet streak; a day opens its page', (t) async {
    final s = await app(t);
    await food(t, s);
    await t.pumpWidget(host(s, () => HistoryScreen(s: s)));
    await settle(t);
    expect(find.byKey(const Key('historyKind')), findsOneWidget);
    expect(find.text('No workouts yet. Finished workouts show up here.'), findsOneWidget, reason: 'Workouts is the side shown first');
    await t.tap(find.text('Food'));
    await settle(t);
    expect(find.byKey(ValueKey('foodDay-$today')), findsOneWidget);
    expect(find.text('Today'), findsWidgets);
    expect(find.text('2,000 of 2,000 kcal · protein 130 of 150 g'), findsOneWidget);
    expect(find.text('2,600 of 2,000 kcal · protein 100 of 150 g · above target'), findsOneWidget);
    expect(find.byKey(const Key('foodAverages')), findsOneWidget);
    expect(find.text('Logged 3 of the last 7 days'), findsOneWidget);
    // newest first
    final y = t.getTopLeft(find.byKey(ValueKey('foodDay-$today'))).dy, y1 = t.getTopLeft(find.byKey(ValueKey('foodDay-${addDays(today, -1)}'))).dy;
    expect(y, lessThan(y1));
    // the streak line can be hidden
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(mealStreak: false)));
    await settle(t);
    expect(find.text('Logged 3 of the last 7 days'), findsNothing);
    await t.tap(find.byKey(ValueKey('foodDay-$today')));
    await settle(t);
    expect(find.byWidgetPredicate((w) => w is MealDayScreen && w.day == today), findsOneWidget);
    await done(t);
  });

  testWidgets('the averages card steps week / month and back; a range with nothing logged says so', (t) async {
    final h = t.ensureSemantics();
    final s = await app(t);
    await food(t, s);
    await t.pumpWidget(host(s, () => FoodHistoryView(s: s)));
    await settle(t);
    expect(find.text('This week'), findsOneWidget);
    await t.tap(find.text('Month'));
    await settle(t, 2);
    expect(find.text('This month'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await t.tap(find.byKey(const Key('avgBack')));
      await settle(t, 1);
    }
    expect(find.text('Nothing logged in these days.'), findsOneWidget);
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    expect(t.takeException(), isNull);
    await done(t);  h.dispose();
  });

  testWidgets('logging food does not reload the workout History', (t) async {
    final s = await app(t);
    await t.pumpWidget(host(s, () => HistoryScreen(s: s)));
    await settle(t);
    final before = historyLoads;
    await food(t, s);
    await settle(t);
    await t.tap(find.text('Food'));
    await settle(t);
    await t.tap(find.text('Workouts'));
    await settle(t);
    await food(t, s);
    await settle(t);
    expect(historyLoads, before, reason: 'food bumps foodVersion only');
    await done(t);
  });

  testWidgets('hide numbers: no kcal or grams anywhere on the food History, calendar and charts', (t) async {
    final h = t.ensureSemantics();
    final s = await app(t, hide: true);
    await food(t, s);
    await t.pumpWidget(host(s, () => FoodHistoryView(s: s)));
    await settle(t);
    expect(find.text('2 items logged'), findsOneWidget);
    bool numbers(Widget w) => w is Text && RegExp(r'kcal|\d g\b|calories', caseSensitive: false).hasMatch(w.data ?? w.textSpan?.toPlainText() ?? '');
    expect(find.byWidgetPredicate(numbers), findsNothing);
    await t.tap(find.byKey(const Key('foodCalendar')));
    await settle(t);
    expect(find.byWidgetPredicate(numbers), findsNothing);
    expect(find.bySemanticsLabel(RegExp('^${spokenDate(DateTime.now())}, logged, today\$')), findsOneWidget);
    await t.pageBack();
    await settle(t);
    await t.pumpWidget(host(s, () => ListView(children: [FoodChartsCard(s: s)])));
    await settle(t);
    expect(find.byKey(const ValueKey('foodChart-kcal')), findsNothing);
    expect(find.byKey(const ValueKey('foodChart-body')), findsOneWidget);
    expect(find.byWidgetPredicate(numbers), findsNothing);
    await done(t);
    h.dispose();
  });

  testWidgets('the food calendar: logged days read their numbers, above target in words, tap opens the day', (t) async {
    final h = t.ensureSemantics();
    final s = await app(t);
    await food(t, s);
    await t.pumpWidget(host(s, () => FoodCalendarScreen(s: s)));
    await settle(t);
    final y = DateTime.now().subtract(const Duration(days: 1));
    expect(find.bySemanticsLabel(RegExp('^${spokenDate(DateTime.now())}, logged, 2,000 of 2,000 calories, near target, today\$')), findsOneWidget);
    if (y.month == DateTime.now().month) {
      expect(find.bySemanticsLabel(RegExp('^${spokenDate(y)}, logged, 2,600 of 2,000 calories, above target\$')), findsOneWidget);
    }
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    await t.tap(find.byKey(ValueKey('foodCal-$today')));
    await settle(t);
    expect(find.byWidgetPredicate((w) => w is MealDayScreen && w.day == today), findsOneWidget);
    await done(t);
    h.dispose();
  });

  testWidgets('the CSV button opens Export on the food kinds', (t) async {
    final s = await app(t);
    await food(t, s);
    await t.pumpWidget(host(s, () => FoodHistoryView(s: s)));
    await settle(t);
    await t.tap(find.byKey(const Key('foodExport')));
    await settle(t);
    await t.tap(find.text('Day totals and targets (CSV)'));
    await settle(t);
    final e = t.widget<ExportScreen>(find.byType(ExportScreen));
    expect(e.kind, ExportKind.foodDaysCsv);
    await done(t);
  });

  testWidgets('Progress shows the food and body-weight charts; Simple mode keeps calories only', (t) async {
    final h = t.ensureSemantics();
    final s = await app(t);
    await food(t, s);
    await t.runAsync(() async {
      await s.repo.logBody(81, at: DateTime.now().subtract(const Duration(days: 6)));
      await s.repo.logBody(80.4, at: DateTime.now().subtract(const Duration(days: 2)));
      await s.repo.logBody(80.2, at: DateTime.now().subtract(const Duration(minutes: 1)));
      await s.historyChanged(const []);
    });
    await t.pumpWidget(host(s, () => ProgressScreen(s: s)));
    await settle(t);
    expect(find.byType(FoodChartsCard), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Calories per logged day chart, kcal: 3 points')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('foodChart-body')));
    await settle(t);
    expect(find.bySemanticsLabel(RegExp(r'^Body weight chart, kg: 3 points')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('foodChart-protein')));
    await settle(t);
    expect(find.bySemanticsLabel(RegExp(r'^Protein per logged day chart, g: 3 points')), findsOneWidget);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    await settle(t);
    expect(find.byKey(const ValueKey('foodChart-protein')), findsNothing);
    expect(find.byKey(const ValueKey('foodChart-kcal')), findsOneWidget);
    expect(t.takeException(), isNull);
    await done(t);
    h.dispose();
  });

  for (final theme in ['dark', 'light', 'contrast']) {
    testWidgets('large text 2.0 ($theme): food History, calendar and charts lay out with no overflow', (t) async {
      useTheme(theme);
      addTearDown(() => useTheme('dark'));
      final s = await app(t);
      await food(t, s);
      await t.pumpWidget(host(s, () => HistoryScreen(s: s), scale: 2));
      await settle(t);
      await t.tap(find.text('Food'));
      await settle(t);
      expect(t.takeException(), isNull);
      await t.pumpWidget(host(s, () => FoodCalendarScreen(s: s), scale: 2));
      await settle(t);
      expect(find.byType(MonthGrid), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(host(s, () => FoodChartsScreen(s: s), scale: 2));
      await settle(t);
      expect(find.byType(FoodChartsCard), findsOneWidget);
      expect(t.takeException(), isNull);
      await done(t);
    });
  }
}
