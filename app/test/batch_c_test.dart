import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/gym.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/domain/weight_way.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/plan_screen.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/widgets.dart';

/// Batch C of "do them all" (user 2026-12-03, work/BRIEF-ALL-2026-12-03.md): progression
/// settings. #5 one per-lift "How the weight goes up" picker, #6 Simple mode's three ways (with the
/// new "Keep my weights"), #14 weight steps from the gym's plates and one step list, bug 18's
/// leftover (the old speed follows the way shown on screen).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final bench = lib.byId('bench_press')!;
  final pull = lib.byId('pull_up')!;

  tearDown(() {
    progressRules = const ProgressRules();
    stepOverrides.clear();
  });

  List<SetLog> n(int count, double kg, int reps, [String id = 'bench_press']) => [for (var i = 0; i < count; i++) SetLog(exerciseId: id, kg: kg, reps: reps)];

  Future<void> settle(WidgetTester t, [int k = 8]) async {
    for (var i = 0; i < k; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
  }

  Future<AppState> make(WidgetTester t, {Plan? plan, Unit unit = Unit.kg}) async {
    final dir = Directory.systemTemp.createTempSync('batch_c');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: unit));
      await s.usePlan(plan ??
          Plan(name: 'Test', source: 'mine', days: const [
            PlanDay(name: 'A', items: [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
          ]));
    });
    return s;
  }

  Future<void> openSettings(WidgetTester t, AppState s, [String? section]) async {
    phone(t);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
    await settle(t);
    if (section == null) return;
    await t.tap(find.text(section));
    await settle(t);
  }

  Future<void> openDay(WidgetTester t, AppState s) async {
    phone(t);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: DayEditor(s: s, dayIndex: 0)));
    await settle(t);
  }

  /// Opens item [i]'s sheet on the day.
  Future<void> openItem(WidgetTester t, int i) async {
    await t.tap(find.byTooltip('Change sets, reps, rest').at(i));
    await settle(t);
  }

  /// Lists build their rows lazily: scroll (the sheet when one is open, else the page) to [f].
  Future<Finder> reveal(WidgetTester t, Finder f) async {
    if (f.evaluate().isNotEmpty) return f;
    final sheet = find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable));
    final page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    await t.scrollUntilVisible(f, 200, scrollable: sheet.evaluate().isNotEmpty ? sheet.first : page.last);
    return f;
  }

  Future<void> tapInSheet(WidgetTester t, Finder f) async {
    await reveal(t, f);
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await settle(t);
  }

  /// The sheet builds its rows lazily and the lift-kit rows (wave 2) sit above the way: scroll to it first.
  Future<Pills<String>> wayPills(WidgetTester t) async => t.widget<Pills<String>>(await reveal(t, find.byKey(const Key('wayPills'))));

  Future<void> pickWay(WidgetTester t, String label) => tapInSheet(t, find.descendant(of: find.byKey(const Key('wayPills')), matching: find.text(label)));

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  // ---------- bug 18 ----------

  test('bug 18: the old speed follows the way shown on screen; the stored speed is still kept', () async {
    expect(speedOf('slow'), 'slow');
    expect(speedOf('fast'), 'fast');
    for (final m in ['double', 'linear', 'keep', 'waves']) {
      expect(speedOf(m), 'steady', reason: m);
    }
    // a stored speed that disagrees with the way (never shown anywhere) no longer moves weights
    const odd = Settings(method: 'double', progSpeed: 'fast');
    expect(Settings.fromJson(odd.toJson()).progSpeed, 'fast', reason: 'the data is kept');
  });

  testWidgets('bug 18: AppState hands the engine the way\'s speed; Settings writes the speed in step', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(method: 'double', progSpeed: 'fast')));
    expect(progressRules.speed, 'steady', reason: 'Steady is what the screen shows');
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(method: 'slow')));
    expect(progressRules.speed, 'slow');
    await openSettings(t, s, 'Progression');
    await tapInSheet(t, find.descendant(of: find.byKey(const Key('methodPills')), matching: find.text('Fast')));
    expect(s.settings.method, 'fast');
    expect(s.settings.progSpeed, 'fast');
    expect(progressRules.speed, 'fast');
    await close(t);
  });

  // ---------- #6 ----------

  test('#6: Keep my weights never moves the weight: not at the top, not after misses, not for bodyweight', () {
    progressRules = const ProgressRules(method: 'keep');
    final st = LiftState(exerciseId: 'bench_press', workKg: 100, misses: 1);
    final top = nextLiftBy(st, bench, n(3, 100, 12), Unit.kg, repLow: 8, repHigh: 10);
    expect(top.workKg, 100);
    expect(top.why, contains('Keep my weights'));
    final miss = nextLiftBy(top, bench, n(3, 100, 3), Unit.kg, repLow: 8, repHigh: 10);
    final miss2 = nextLiftBy(miss, bench, n(3, 100, 3), Unit.kg, repLow: 8, repHigh: 10);
    expect(miss2.workKg, 100, reason: 'no drop either');
    // a weight changed by hand is the new weight
    expect(nextLiftBy(st, bench, n(3, 105, 8), Unit.kg, repLow: 8, repHigh: 10).workKg, 105);
    final bw = nextLiftBy(LiftState(exerciseId: 'pull_up', workKg: 0, workReps: 8), pull, n(3, 0, 12, 'pull_up'), Unit.kg, repLow: 6, repHigh: 12);
    expect(bw.workReps, 8);
    expect(bw.workKg, 0);
    expect(methodTarget('keep', st, bench, 3, 8, 10, 0, 1, Unit.kg), isNull, reason: 'the plain target: the kept weight');
  });

  test('#6: Simple mode lists Steady, Every workout and Keep my weights, plus a way picked before', () {
    expect(methodChoices(simple: true), ['double', 'linear', 'keep']);
    expect([for (final m in methodChoices(simple: true)) methodById[m]!.name], ['Steady', 'Every workout', 'Keep my weights']);
    expect(methodChoices(simple: true, current: 'waves'), ['double', 'linear', 'keep', 'waves']);
    expect(methodChoices(simple: false).length, methods.length);
    expect(methodById['keep'], isNotNull);
  });

  testWidgets('#6: Settings → Progression in Simple mode shows the three ways', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    await openSettings(t, s, 'Progression');
    expect(t.widget<Pills<String>>(find.byKey(const Key('methodPills'))).values, ['double', 'linear', 'keep']);
    expect(find.text('Keep my weights'), findsOneWidget);
    expect(find.text('Russian 80%'), findsNothing);
    await t.tap(find.text('Keep my weights'));
    await settle(t);
    expect(s.settings.method, 'keep');
    expect(progressRules.method, 'keep');
    // Simple off: every way
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: false)));
    await openSettings(t, s, 'Progression');
    expect(t.widget<Pills<String>>(find.byKey(const Key('methodPills'))).values.length, methods.length);
    await close(t);
  });

  // ---------- #14 ----------

  test('#14: one step list for Settings and the Plan sheet; the plates add their own step', () {
    // wave 2 (A4): machine stacks of 4.5/7 kg (15/20 lb) are in the one list
    expect(stepChoices(Unit.kg), [0.5, 1.0, 1.25, 2.0, 2.5, 4.5, 5.0, 7.0]);
    expect(stepChoices(Unit.lb), [1.25, 2.5, 5.0, 10.0, 15.0, 20.0]);
    expect(stepChoices(Unit.kg, extra: 3.0), [0.5, 1.0, 1.25, 2.0, 2.5, 3.0, 4.5, 5.0, 7.0]);
    expect(stepChoices(Unit.kg, extra: 2.5), stepChoices(Unit.kg), reason: 'no double pill');
    expect(plateStep([20, 10, 5, 0.5]), 1.0);
    expect(plateStep([]), isNull);
    expect(plateStep(null), isNull);
  });

  testWidgets('#14: the active gym\'s plates set the barbell step; by hand wins; the switch turns it off', (t) async {
    final s = await make(t);
    expect(stepIn(StepKind.barbell, Unit.kg), 2.5, reason: 'no gym: the standard step');
    await t.runAsync(() => s.saveGym(const Gym(id: 'g1', name: 'Home', items: {'barbell'}, plates: [20, 10, 5, 0.5], platesUnit: 'kg'), use: true));
    expect(s.gymPlateStep, 1.0);
    expect(stepIn(StepKind.barbell, Unit.kg), 1.0, reason: '0.5 kg plates: 1 kg jumps');
    expect(stepIn(StepKind.dumbbell, Unit.kg), 2.0, reason: 'only the barbell');
    expect(roundToStep(61.2, StepKind.barbell, Unit.kg), 61);
    // the standard plates change nothing
    await t.runAsync(() => s.saveGym(const Gym(id: 'g2', name: 'Std', items: {'barbell'}), use: true));
    expect(s.gymPlateStep, isNull);
    expect(stepIn(StepKind.barbell, Unit.kg), 2.5);
    // plates in the other unit are left alone
    await t.runAsync(() => s.saveGym(const Gym(id: 'g3', name: 'Lb', items: {'barbell'}, plates: [45, 2.5], platesUnit: 'lb'), use: true));
    expect(s.gymPlateStep, isNull);
    await t.runAsync(() => s.useGym('g1'));
    expect(stepIn(StepKind.barbell, Unit.kg), 1.0);
    // a step set by hand wins
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(steps: {'barbell_kg': 5.0})));
    expect(stepIn(StepKind.barbell, Unit.kg), 5.0);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(steps: const {})));
    expect(stepIn(StepKind.barbell, Unit.kg), 1.0);
    // the switch off: the standard step
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(plateSteps: false)));
    expect(stepIn(StepKind.barbell, Unit.kg), 2.5);
    expect(const Settings().plateSteps, isTrue, reason: 'on by default');
    await close(t);
  });

  testWidgets('#14: Settings and the Plan sheet offer the same steps; Usual takes a hand-set step away', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.saveGym(const Gym(id: 'g1', name: 'Home', items: {'barbell'}, plates: [20, 10, 5, 1.5], platesUnit: 'kg'), use: true));
    await openSettings(t, s, 'Workout');
    final row = t.widget<Pills<double?>>(await reveal(t, find.byKey(const Key('steps_barbell'))));
    expect(row.values, [null, ...stepChoices(Unit.kg, extra: 3.0)]);
    expect(row.selected, {null});
    expect(find.text('Usual (3)'), findsOneWidget, reason: '1.5 kg plates: 3 kg');
    expect(await reveal(t, find.byKey(const Key('plateSteps'))), findsOneWidget);
    await tapInSheet(t, find.descendant(of: find.byKey(const Key('steps_barbell')), matching: find.text('2.5')));
    expect(s.settings.steps['barbell_kg'], 2.5);
    expect(stepIn(StepKind.barbell, Unit.kg), 2.5);
    await tapInSheet(t, find.text('Usual (3)'));
    expect(s.settings.steps.containsKey('barbell_kg'), isFalse);
    expect(stepIn(StepKind.barbell, Unit.kg), 3.0);
    // the plan sheet: the same numbers (kg there), after "The usual"; only the Plan sheet adds
    // "Other" (-1, a step typed for this one lift), so Settings has no -1
    await openDay(t, s);
    await openItem(t, 0);
    final stepRow = find.byKey(const Key('exStepPills'));
    await reveal(t, stepRow);
    final plan = t.widget<Pills<double?>>(stepRow);
    expect(plan.values, [null, ...stepChoices(Unit.kg, extra: 3.0), -1]);
    expect(row.values, isNot(contains(-1)));
    await close(t);
  });

  testWidgets('#14: the settings search finds the plate step', (t) async {
    final s = await make(t);
    await openSettings(t, s);
    await t.enterText(find.byType(TextField).first, 'plates');
    await settle(t, 3);
    expect(find.text('Workout'), findsOneWidget);
    await close(t);
  });

  // ---------- #5 ----------

  test('#5: the choice names what is stored; rules win; nothing picked before is hidden', () {
    expect(wayOf(), 'default');
    expect(wayOf(scheme: 'linear'), 'linear');
    expect(wayOf(stored: const LiftRule(kind: 'tm'), scheme: 'linear'), 'rule:tm', reason: 'a program rule beats the way, as in the engine');
    final all = wayChoices(simple: false, current: 'default');
    expect(all.first, 'default');
    expect(all, containsAll([for (final m in methods) m.id]));
    expect(all, containsAll(['rule:double', 'rule:linear', 'rule:tm', 'rule:stage', 'rule:script']));
    expect(all, isNot(contains('rule:ladder')));
    expect(wayChoices(simple: false, current: 'rule:ladder'), contains('rule:ladder'));
    expect(wayChoices(simple: true, current: 'default'), ['default', 'double', 'linear', 'keep']);
    expect(wayChoices(simple: true, current: 'rule:stage'), ['default', 'double', 'linear', 'keep', 'rule:stage']);
    expect(wayChoices(simple: true, current: 'waves'), ['default', 'double', 'linear', 'keep', 'waves']);
    // no two names alike (the old sheet had "Reps first" twice and two "every" names)
    final names = [for (final w in [...all, 'rule:ladder']) wayLabel(w, defaultMethod: 'double')];
    expect(names.toSet().length, names.length, reason: names.join(' | '));
    for (final w in [...all, 'rule:ladder']) {
      expect(wayAbout(w), isNotEmpty, reason: w);
    }
  });

  /// A plan written the old way: per-lift ways in ex_prefs and program rules in the plan, as the
  /// app before batch C saved them (the raw JSON, not through the new code).
  Future<AppState> oldData(WidgetTester t) async {
    final s = await make(t,
        plan: Plan(name: 'Old', source: 'mine', program: const ProgramInfo(id: 'mine', rules: {
          'deadlift': LiftRule(kind: 'stage', stages: ['5x3+', '6x2+', '10x1+'], inc: 2),
          'back_squat': LiftRule(kind: 'linear', inc: 2, misses: 3, reset: 0.85),
        }), days: const [
          PlanDay(name: 'A', items: [
            PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90),
            PlanItem(exerciseId: 'deadlift', sets: 5, repLow: 3, repHigh: 3, restSec: 180),
            PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 5, repHigh: 5, restSec: 180),
            PlanItem(exerciseId: 'barbell_row', sets: 3, repLow: 8, repHigh: 12, restSec: 90),
            PlanItem(exerciseId: 'pull_up', sets: 3, repLow: 6, repHigh: 12, restSec: 90),
          ]),
        ]));
    await t.runAsync(() async {
      await s.repo.kvSet('ex_prefs', jsonEncode({'fav': [], 'hide': [], 'names': {}, 'scheme': {'bench_press': 'waves', 'back_squat': 'by_feel', 'pull_up': 'reps_first'}, 'step': {'barbell_row': 1.0}}));
      await s.reload();
    });
    return s;
  }

  String rulesJson(AppState s) => jsonEncode({for (final e in (s.plan!.program?.rules ?? const <String, LiftRule>{}).entries) e.key: e.value.toJson()});

  testWidgets('#5: a plan saved before shows its stored ways and rules, and Save untouched changes none of them', (t) async {
    final s = await oldData(t);
    final prefs0 = await t.runAsync(() => s.repo.kvGet('ex_prefs'));
    final rules0 = rulesJson(s);
    final m0 = {for (final id in ['bench_press', 'deadlift', 'back_squat', 'barbell_row', 'pull_up']) id: methodFor(id)};
    const expected = ['waves', 'rule:stage', 'rule:linear', 'default', 'reps_first'];
    await openDay(t, s);
    for (var i = 0; i < expected.length; i++) {
      await openItem(t, i);
      expect((await wayPills(t)).selected, {expected[i]}, reason: s.plan!.days[0].items[i].exerciseId);
      expect((await wayPills(t)).values, contains(expected[i]));
      if (expected[i].startsWith('rule:')) expect(await reveal(t, find.byKey(const Key('ruleSettings'))), findsOneWidget);
      await tapInSheet(t, find.text('Save'));
    }
    expect(await t.runAsync(() => s.repo.kvGet('ex_prefs')), prefs0, reason: 'the stored ways, byte for byte');
    expect(rulesJson(s), rules0, reason: 'the stored rules, byte for byte');
    expect({for (final id in m0.keys) id: methodFor(id)}, m0);
    expect(progressRules.stepKg['barbell_row'], 1.0);
    await close(t);
  });

  testWidgets('#5: picking a way, a rule, or back to a way writes the same values the old sheets did', (t) async {
    final s = await oldData(t);
    await openDay(t, s);
    // a plain lift: Keep my weights, then the default again
    await openItem(t, 3);
    await pickWay(t, 'Keep my weights');
    await tapInSheet(t, find.text('Save'));
    expect(s.exScheme['barbell_row'], 'keep');
    expect(methodFor('barbell_row'), 'keep');
    await openItem(t, 3);
    await pickWay(t, 'The default (Steady)');
    await tapInSheet(t, find.text('Save'));
    expect(s.exScheme.containsKey('barbell_row'), isFalse);
    // a lift with a program rule picks a way: the rule goes (as "Usual progression" did), the way is stored
    await openItem(t, 2);
    await pickWay(t, 'Every workout');
    await tapInSheet(t, find.text('Save'));
    expect(s.plan!.program!.rules.containsKey('back_squat'), isFalse);
    expect(s.exScheme['back_squat'], 'linear');
    expect(s.plan!.program!.rules['deadlift']!.stages, ['5x3+', '6x2+', '10x1+'], reason: 'the other rule stays');
    // a plain lift picks a rule with no details to fill: stored at once, with the rule's defaults
    await openItem(t, 0);
    await pickWay(t, 'Every workout, my own steps');
    expect(await reveal(t, find.byKey(const Key('ruleSettings'))), findsOneWidget);
    await tapInSheet(t, find.text('Save'));
    expect(s.plan!.program!.rules['bench_press']!.kind, 'linear');
    expect(s.plan!.program!.rules['bench_press']!.inc, 1);
    expect(s.exScheme['bench_press'], 'waves', reason: 'kept; the rule wins while it is there');
    // a rule that needs details opens the rule sheet; Cancel stores nothing
    await openItem(t, 4);
    await pickWay(t, 'Stages');
    await tapInSheet(t, find.text('Save'));
    expect(find.text('Stages, in order'), findsOneWidget, reason: 'the rule sheet is open');
    await tapInSheet(t, find.text('Cancel'));
    expect(s.plan!.program!.rules.containsKey('pull_up'), isFalse);
    expect(s.exScheme['pull_up'], 'reps_first');
    await close(t);
  });

  testWidgets('#5: Simple mode shows the picker with the three ways; Rule settings opens the stored rule', (t) async {
    final s = await oldData(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    await openDay(t, s);
    await openItem(t, 3);
    expect((await wayPills(t)).values, ['default', 'double', 'linear', 'keep']);
    await close(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: false)));
    await openDay(t, s);
    await openItem(t, 1);
    await tapInSheet(t, find.byKey(const Key('ruleSettings')));
    expect(find.text('Stages, in order'), findsOneWidget);
    expect(find.text('Ladder to a harder exercise'), findsNothing, reason: 'no ladder of its own');
    expect(find.text('Steady, my own steps'), findsOneWidget, reason: 'the rule sheet uses the picker names');
    await tapInSheet(t, find.text('Cancel'));
    expect(s.plan!.program!.rules['deadlift']!.kind, 'stage');
    await close(t);
  });

  testWidgets('#5: the 0.9.4 fixture (a 5/3/1 program) shows its training-max rules and saves untouched', (t) async {
    final dir = Directory.systemTemp.createTempSync('batch_c094');
    final path = '${dir.path}/workout.db';
    File('test/fixtures/v094.db').copySync(path);
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open(path, factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.reload();
    });
    final prefs0 = await t.runAsync(() => s.repo.kvGet('ex_prefs'));
    final rules0 = rulesJson(s);
    final items = s.plan!.days[0].items;
    await openDay(t, s);
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final stored = s.plan!.program?.rules[liftKey(it)];
      await openItem(t, i);
      if (stored == null && ruleFor(s.plan!.program, it) != null) {
        expect(find.byKey(const Key('wayPills')), findsNothing, reason: '% sets: the training max moves it');
        expect(await reveal(t, find.byKey(const Key('ruleSettings'))), findsOneWidget);
      } else {
        expect((await wayPills(t)).selected, {wayOf(stored: stored, scheme: s.exScheme[it.exerciseId])}, reason: it.exerciseId);
      }
      await tapInSheet(t, find.text('Save'));
    }
    expect(await t.runAsync(() => s.repo.kvGet('ex_prefs')), prefs0);
    expect(rulesJson(s), rules0);
    expect(s.exScheme['back_squat'], 'linear', reason: '0.9.4 stored it');
    await close(t);
  });
}
