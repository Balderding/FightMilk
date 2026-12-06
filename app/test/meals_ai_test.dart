import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/grammar.dart';
import 'package:workout/ai/log_ask.dart';
import 'package:workout/ai/meal_tools.dart';
import 'package:workout/ai/quick.dart';
import 'package:workout/ai/tools.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/food.dart';
import 'package:workout/meals/ui/meal_setup_screen.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// Meal Plan M2-ai: the food tools for the AI (Ask first / Auto, Undo), the on-phone grammar,
/// "Ask your log" food answers with the AI off, quick food words, and Settings → Meal Plan.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, sex: 'm', heightCm: 180, bodyKg: 80);
  final foods = FoodList.of([
    Food(id: '100', name: 'Oatmeal, cooked', kcal100: 71, p100: 2.5, c100: 12, f100: 1.5, portions: const [Portion('1 cup', 234)], source: 'fndds', rank: 5),
    Food(id: '200', name: 'Egg, whole, boiled', kcal100: 155, p100: 12.6, c100: 1.1, f100: 10.6, portions: const [Portion('1 large', 50)], source: 'fndds', rank: 5),
    Food(id: '300', name: 'Banana, raw', kcal100: 89, p100: 1.1, c100: 23, f100: 0.3, portions: const [Portion('1 medium', 118)], source: 'fndds', rank: 5),
  ]);
  final now = DateTime.now();
  final today = dayKey(now);
  final yesterday = addDays(today, -1);

  Future<AppState> app({bool meals = true, bool hide = false, Profile? p, DatabaseFactory? factory}) async {
    final dir = Directory.systemTemp.createTempSync('m2ai');
    final s = await AppState.forTest(await Repo.open('${dir.path}/t.db', factory: factory ?? databaseFactoryFfi), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(p ?? profile);
    await s.makeBuiltInPlan();
    await s.saveSettings(s.settings.copyWith(mealsOn: meals, mealHide: hide));
    await warmMealTools(s, foods: foods);
    return s;
  }

  MealEntry hand(String day, String slot, String name, double kcal, {double p = 0}) => MealEntry(day: day, slot: slot, at: now, name: name, kcal: kcal, p: p, source: 'manual');

  /// A small GBNF check (as in w3_f_ai_tools_test): rules, closed strings, balanced brackets,
  /// every rule used is defined.
  void grammarParses(String g) {
    final defined = <String>{};
    final bodies = <String, String>{};
    for (final line in g.split('\n').where((l) => l.trim().isNotEmpty)) {
      final m = RegExp(r'^([a-z][a-z0-9_]*) ::= (.+)$').firstMatch(line);
      expect(m, isNotNull, reason: 'not a rule: $line');
      defined.add(m![1]!);
      bodies[m[1]!] = m[2]!;
    }
    for (final e in bodies.entries) {
      final bare = e.value.replaceAll(RegExp(r'"(?:[^"\\]|\\.)*"'), ' ').replaceAll(RegExp(r'\[(?:[^\]\\]|\\.)*\]'), ' ').replaceAll(RegExp(r'\{\d+(?:,\d*)?\}'), ' ');
      expect(bare.contains('"'), isFalse, reason: 'unclosed string in ${e.key}');
      var depth = 0;
      for (final ch in bare.split('')) {
        if (ch == '(') depth++;
        if (ch == ')') depth--;
        expect(depth >= 0, isTrue, reason: 'unbalanced ) in ${e.key}');
      }
      expect(depth, 0, reason: 'unbalanced ( in ${e.key}');
      for (final id in RegExp(r'[a-z][a-z0-9_]*').allMatches(bare)) {
        expect(defined, contains(id[0]), reason: '${e.key} uses ${id[0]}, which is not defined');
      }
    }
  }

  group('food tools for the AI', () {
    test('Meal Plan off: no food tools, no food exports, and a food line is refused', () async {
      final s = await app(meals: false);
      final help = toolHelp(s.lib);
      expect(help, isNot(contains('food_day')));
      expect(help, isNot(contains('DO: food')));
      expect(help, isNot(contains('foodCsv')));
      final g = toolGrammar(s.lib, s.profile!, s.plan!.days.length);
      expect(g, isNot(contains('food ::=')));
      expect(g, isNot(contains('foodCsv')));
      expect(parseToolReply('DO: food log breakfast 150g oatmeal', s).errors.single, contains('Meal Plan is off'));
      expect(parseToolReply('DO: export foodCsv', s).errors.single, contains('export is one of'));
      expect(quickCommand('ate 150 g oatmeal', s), isNull);
      expect(await answerLogQuestion(s, 'protein yesterday?'), isNull, reason: 'off: not a food answer');
      await s.repo.close();
    });

    test('Meal Plan on: help, grammar and export list the food tools; the grammar parses', () async {
      final s = await app();
      final help = toolHelp(s.lib, meals: true);
      expect(help, contains('ASK: food_day'));
      expect(help, contains('DO: food log'));
      expect(help, contains('foodCsv'));
      expect(help, isNot(contains('hides food numbers')));
      expect(toolHelp(s.lib, meals: true, hide: true), contains('hides food numbers'));
      final g = toolGrammar(s.lib, s.profile!, s.plan!.days.length, meals: true);
      grammarParses(g);
      grammarParses(toolGrammar(s.lib, s.profile!, s.plan!.days.length, mustAct: true, meals: true));
      expect(g, contains('| meet | food) "'));
      expect(g, contains('"foodCsv"'));
      final verbs = {for (final m in RegExp(r'^DO: ([a-z_]+)', multiLine: true).allMatches(help)) m[1]!};
      for (final v in verbs.difference({'plan'})) {
        expect(g.contains('"$v'), isTrue, reason: 'the on-phone model cannot call "$v"');
      }
      final r = parseToolReply('DO: export foodDaysCsv', s);
      expect(r.errors, isEmpty);
      await s.repo.close();
    });

    test('log from the food list, quick add, copy: Ask first gives the words; Undo takes out only the AI rows', () async {
      final s = await app();
      await s.repo.meals.log(hand(yesterday, 'lunch', 'Soup', 300, p: 12));
      final r = parseToolReply('SAY: Done.\nDO: food log breakfast 150g oatmeal\nDO: food log yesterday snack 2x egg\nDO: food quick dinner 650 p=40 c=60 f=20 Pizza night\nDO: food copy yesterday today lunch', s);
      expect(r.errors, isEmpty);
      expect(r.actions.map((a) => a.says), [
        'Log Oatmeal, cooked, 150 g, for breakfast today, 107 kcal',
        'Log Egg, whole, boiled, 2 × 1 large, for snack yesterday, 155 kcal',
        'Quick add Pizza night for dinner today, 650 kcal',
        'Copy lunch from yesterday to today',
      ]);
      expect(r.actions.every((a) => a.mealBatch != null), isTrue);
      final v0 = s.foodVersion;
      await s.runActions('food', r.actions);
      expect(s.foodVersion, greaterThan(v0));
      final t = await s.repo.meals.day(today);
      expect(t.map((e) => e.name), ['Oatmeal, cooked', 'Soup', 'Pizza night']);
      expect(t.first.foodId, 'b:100');
      expect(t.first.source, 'ai');
      expect(t.first.grams, 150);
      expect(t[1].source, 'copy');
      final y = await s.repo.meals.day(yesterday);
      expect(y.map((e) => e.name), ['Soup', 'Egg, whole, boiled']);
      expect(y.last.grams, 100);
      expect(y.last.qty, 2);

      // logged by hand after the AI change: Undo leaves it
      await s.repo.meals.log(hand(today, 'snack', 'Apple', 95));
      await s.undoChange(0);
      expect((await s.repo.meals.day(today)).map((e) => e.name), ['Apple']);
      expect((await s.repo.meals.day(yesterday)).map((e) => e.name), ['Soup']);
      await s.repo.close();
    });

    test('bad lines say why', () async {
      final s = await app();
      String err(String l) => parseToolReply('DO: $l', s).errors.single;
      expect(err('food log brunch 100g oatmeal'), contains('breakfast, lunch, dinner or snack'));
      expect(err('food log breakfast lots oatmeal'), contains('150g or 2x'));
      expect(err('food log breakfast 150g unicorn steak'), contains('Use food quick'));
      expect(err('food log breakfast 9000g oatmeal'), contains('1-5000'));
      expect(err('food quick snack 0'), contains('1-5000'));
      expect(err('food copy today today'), contains('another day'));
      expect(err('food copy someday today'), contains('YYYY-MM-DD'));
      expect(err('food goal shred'), contains('lose, keep or gain'));
      expect(err('food goal lose 3%'), contains('0.25-1'));
      expect(err('food eat'), contains('log, quick, copy and goal'));
      // "150 g" with a space works too
      expect(parseToolReply('DO: food log lunch 150 g banana', s).actions.single.says, startsWith('Log Banana, raw, 150 g, for lunch today'));
      await s.repo.close();
    });

    test('goal: settings and a target from today; refused lose at a low BMI; Undo puts both back', () async {
      final s = await app();
      final r = parseToolReply('DO: food goal lose 0.5%', s);
      expect(r.errors, isEmpty);
      expect(r.actions.single.says, startsWith('Meal Plan goal Lose weight (0.5 % a week), '));
      expect(r.actions.single.says, contains('kcal a day from today'));
      expect(r.actions.single.mealTarget, isNotNull);
      await s.runActions('lose', r.actions);
      expect(s.settings.mealGoal, 'lose');
      expect(s.settings.mealRate, 50);
      final t = await s.repo.meals.targetOn(today);
      expect(t, isNotNull);
      expect(t!.goal, 'lose');
      expect(t.protein, greaterThan(100));
      await s.undoChange(0);
      expect(s.settings.mealGoal, 'keep');
      expect(await s.repo.meals.targetOn(today), isNull);
      await s.repo.close();

      final thin = await app(p: Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 30, sex: 'f', heightCm: 175, bodyKg: 52));
      final no = parseToolReply('DO: food goal lose', thin).actions.single.says;
      expect(no, startsWith('Meal Plan goal Keep my weight'));
      expect(no, contains("doesn't set goals in that range"));
      await thin.repo.close();

      final young = await app(p: Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 16, sex: 'm', heightCm: 175, bodyKg: 70));
      final y = parseToolReply('DO: food goal gain', young).actions.single;
      expect(y.says, contains('no calorie targets'));
      expect(y.mealTarget, isNull);
      await young.repo.close();
    });

    test('hide numbers: change lines carry no calories', () async {
      final s = await app(hide: true);
      final r = parseToolReply('DO: food log breakfast 150g oatmeal\nDO: food quick snack 200\nDO: food goal keep', s);
      expect(r.errors, isEmpty);
      for (final a in r.actions) {
        expect(a.says, isNot(contains('kcal')), reason: a.says);
        expect(a.says, isNot(contains('107')), reason: a.says);
      }
      await s.repo.close();
    });
  });

  group('food look-ups (Ask your log)', () {
    test('everyday words, read with no model', () {
      final q1 = parseFoodQuestion('protein yesterday?', now)!;
      expect((q1.look, q1.day, q1.what), (FoodLook.day, yesterday, 'protein'));
      final q2 = parseFoodQuestion('average kcal this week', now)!;
      expect((q2.look, q2.period!.id, q2.what), (FoodLook.average, 'this_week', 'kcal'));
      expect(parseFoodQuestion('What did I eat today?', now)!.look, FoodLook.day);
      expect(parseFoodQuestion("what's my calorie target", now)!.look, FoodLook.target);
      expect(parseFoodQuestion('calories today', now)!.what, 'kcal');
      expect(parseFoodQuestion('how much protein last month on average', now)!.period!.id, 'last_month');
      expect(parseFoodQuestion('What should I eat before training?', now), isNull, reason: 'advice, for the AI');
      expect(parseFoodQuestion('is rice healthy?', now), isNull);
      expect(parseFoodQuestion('How many sets of chest last week?', now), isNull);
      expect(parseFoodQuestion('When did I last squat 140?', now), isNull);
      expect(parseFoodQuestion('what is my body fat?', now), isNull);
      expect(parseFoodQuestion('ate 2 eggs', now), isNull, reason: 'a change');
      expect(parseFoodAsk('ASK: food_day yesterday', now)!.day, yesterday);
      expect(parseFoodAsk('ASK: food_average last_week', now)!.period!.id, 'last_week');
      expect(parseFoodAsk('ASK: food_target', now)!.look, FoodLook.target);
      expect(parseFoodAsk('ASK: food_day someday', now), isNull);
      expect(parseFoodAsk('ASK: best bench_press weight all', now), isNull);
    });

    test('answers from the diary, each day against its own target; nothing changes', () async {
      final s = await app();
      await s.repo.meals.setTarget(MealTarget(fromDay: addDays(today, -30), kcal: 2400, protein: 160, carbs: 250, fat: 80, goal: 'keep'));
      await s.repo.meals.log(hand(yesterday, 'breakfast', 'Porridge', 400, p: 20));
      await s.repo.meals.log(hand(yesterday, 'dinner', 'Chicken and rice', 1600, p: 110));
      final n0 = (await s.repo.meals.range('1990-01-01', addDays(today, 1))).length;

      final a = (await answerLogQuestion(s, 'protein yesterday?'))!;
      expect(a.text, 'Yesterday: protein 130 g (target 160 g).');
      expect(a.lookedFor, contains('food diary, yesterday'));
      final all = (await answerLogQuestion(s, 'what did I eat yesterday?'))!.text;
      expect(all, startsWith('Yesterday: 2,000 kcal (target 2,400)'));
      expect(all, contains('Breakfast: Porridge. Dinner: Chicken and rice.'));
      expect((await answerLogQuestion(s, 'what did I eat today?'))!.text, 'Nothing logged today.');
      expect((await answerLogQuestion(s, "what's my calorie target"))!.text, startsWith('Target today: 2,400 kcal')); // a calorie question gets calories

      final (rest, looks) = await runAskLines(s, 'SAY: Here.\nASK: food_day yesterday\nASK: food_average last_30_days\nASK: food_target');
      expect(rest.trim(), 'SAY: Here.');
      expect(looks[0].text, startsWith('Yesterday: 2,000 kcal'));
      expect(looks[1].text, startsWith('Average per logged day the last 30 days (1 logged day): 2,000 kcal (target 2,400)'));
      expect(looks[2].text, contains('(goal: keep your weight)'));
      expect((await s.repo.meals.range('1990-01-01', addDays(today, 1))).length, n0, reason: 'look-ups change nothing');
      await s.repo.close();
    });

    test('hide numbers: names and counts, no numbers', () async {
      final s = await app(hide: true);
      await s.repo.meals.setTarget(MealTarget(fromDay: addDays(today, -3), kcal: 2400, protein: 160, goal: 'lose'));
      await s.repo.meals.log(hand(yesterday, 'lunch', 'Soup', 300, p: 12));
      for (final q in ['protein yesterday?', 'average kcal this week', 'my calorie target']) {
        final a = (await answerLogQuestion(s, q))!;
        expect(a.text, isNot(contains('kcal')), reason: q);
        expect(a.text, isNot(contains('300')), reason: q);
        expect(a.text, isNot(contains('2,400')), reason: q);
      }
      expect((await answerLogQuestion(s, 'what did I eat yesterday?'))!.text, contains('Lunch: Soup'));
      await s.repo.close();
    });
  });

  group('quick food words (AI off)', () {
    test('ate, had, kcal, copy; exercises are left alone', () async {
      final s = await app();
      expect(s.settings.aiOn, isFalse);
      final a = quickCommand('ate 150 g oatmeal for breakfast', s)!;
      expect(a.actions.single.says, 'Log Oatmeal, cooked, 150 g, for breakfast today, 107 kcal');
      expect(quickCommand('I had 2 eggs for lunch yesterday', s)!.actions.single.says, 'Log Egg, whole, boiled, 2 × 1 large, for lunch yesterday, 155 kcal');
      expect(quickCommand('had a banana for snack', s)!.actions.single.says, startsWith('Log Banana, raw, 1 × 1 medium, for snack today'));
      expect(quickCommand('log 300 kcal snack', s)!.actions.single.says, 'Quick add for snack today, 300 kcal');
      expect(quickCommand("copy yesterday's lunch to today", s)!.actions.single.says, 'Copy lunch from yesterday to today');
      expect(quickCommand('ate a unicorn steak', s), isNull, reason: 'not in the food list');
      final bench = quickCommand('add bench press', s);
      expect(bench == null || bench.actions.every((x) => x.mealBatch == null), isTrue, reason: 'an exercise, not a food');
      await s.runActions('ate', a.actions);
      expect((await s.repo.meals.day(today)).single.name, 'Oatmeal, cooked');
      await s.undoChange(0);
      expect(await s.repo.meals.day(today), isEmpty);
      await s.repo.close();
    });
  });

  group('Settings → Meal Plan', () {
    Future<void> settle(WidgetTester t, [int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    void phone(WidgetTester t) {
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
    }

    Future<AppState> appT(WidgetTester t, {bool meals = false, bool hide = false}) async {
      late AppState s;
      await t.runAsync(() async => s = await app(meals: meals, hide: hide, factory: databaseFactoryFfiNoIsolate));
      return s;
    }

    Widget host(AppState s, {double scale = 1}) => MaterialApp(
          theme: buildTheme(),
          home: Builder(
              builder: (c) => MediaQuery(
                  data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
                  child: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => ListView(children: [MealsCard(s: s)]))))),
        );

    Future<void> close(WidgetTester t, AppState s) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      await t.runAsync(() => s.repo.close());
    }

    testWidgets('found by the search; the switch turns it on and answers the offer', (t) async {
      phone(t);
      final s = await appT(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
      await settle(t);
      await t.enterText(find.byType(TextField).first, 'calories');
      await settle(t);
      await t.tap(find.text('Meal Plan'));
      await settle(t);
      final sw = find.byKey(const Key('mealsOnSwitch'));
      expect(t.widget<SwitchListTile>(sw).value, isFalse);
      expect(find.byKey(const Key('mealHideSwitch')), findsNothing, reason: 'off: only the switch and the note');
      await t.tap(sw);
      await settle(t);
      expect(s.settings.mealsOn, isTrue);
      expect(s.settings.mealsOffered, isTrue);
      // the first time (no target yet) the goal and targets open, as the offer card does
      expect(find.byType(MealSetupScreen), findsOneWidget);
      await settle(t, 16); // the push animation ends first
      await t.tap(find.byTooltip('Back').last); // the setup's own Back (Settings has one too)
      await settle(t, 16);
      expect(find.byKey(const Key('mealHideSwitch')), findsOneWidget);
      await close(t, s);
    });

    testWidgets('goal and activity set today\'s target; hide numbers hides it; streak switch', (t) async {
      phone(t);
      final s = await appT(t, meals: true);
      await t.pumpWidget(host(s));
      await settle(t);
      expect(find.textContaining('Daily target:'), findsOneWidget);
      await t.tap(find.text('Lose weight'));
      await settle(t);
      expect(s.settings.mealGoal, 'lose');
      expect(find.byKey(const Key('mealRatePills')), findsOneWidget);
      late MealTarget? tg;
      await t.runAsync(() async => tg = await s.repo.meals.targetOn(today));
      expect(tg?.goal, 'lose');
      await t.tap(find.text('On your feet some of the day'));
      await settle(t);
      expect(s.settings.mealActivity, 'light');
      late List<MealTarget> rows;
      await t.runAsync(() async => rows = await s.repo.meals.targets());
      expect(rows.length, 1, reason: 'taps on one day change today\'s row, they do not pile up');

      final hide = find.byKey(const Key('mealHideSwitch'));
      await t.tap(hide);
      await settle(t);
      expect(s.settings.mealHide, isTrue);
      expect(find.textContaining('Daily target:'), findsNothing);
      expect(find.textContaining('kcal'), findsNothing);

      final streak = find.byKey(const Key('mealStreakSwitch'));
      await t.ensureVisible(streak);
      await settle(t);
      await t.tap(streak);
      await settle(t);
      expect(s.settings.mealStreak, isFalse);
      await close(t, s);
    });

    testWidgets('AI off: photos say they need it; large text 2.0 has no overflow', (t) async {
      phone(t);
      final s = await appT(t, meals: true);
      await t.pumpWidget(host(s, scale: 2));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.textContaining('need Ask AI switched on'), findsOneWidget);
      await t.tap(find.text('Gain weight'));
      await settle(t);
      expect(t.takeException(), isNull);
      await close(t, s);
    });
  });
}
