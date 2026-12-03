import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/explain.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/services/notify.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/pickers.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// 0.10.0 improvements from work/EASE-OF-USE-2026-12-02.md (user: "Continue", 12-03).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  /// A one-day plan of [items], one finished workout (every set at 50 kg × 8) so weights are filled,
  /// then today's workout started. The weight card is off: Done set logs straight away.
  Future<AppState> make(WidgetTester t, List<PlanItem> items) async {
    final dir = Directory.systemTemp.createTempSync('improve010');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.saveSettings(s.settings.copyWith(askWeight: false));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
      await s.startWorkout();
      for (final it in s.session!.day.items) {
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(s.session!.id, it.exerciseId, 50, 8, slot: liftKey(it));
        }
      }
      await s.finishWorkout();
      await s.startWorkout();
    });
    return s;
  }

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(WidgetTester t, AppState s) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
  }

  Future<void> close(WidgetTester t, AppState s) async {
    s.stopRest();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Future<void> tapText(WidgetTester t, String text) async {
    final f = find.text(text);
    if (f.evaluate().isEmpty) {
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(f, 150, scrollable: down);
    }
    // to the middle of the screen, clear of the bottom bar (a button in the bar stays where it is)
    await t.runAsync(() => Scrollable.ensureVisible(t.element(f.first), alignment: 0.5));
    await settle(t, 3);
    await t.tap(f.first);
    await settle(t);
  }

  testWidgets('#3: "Always m:ss for <lift>" on the running timer keeps that rest today and in the plan', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await open(t, s);
    await tapText(t, 'Done set');
    expect(s.restLeft, isNotNull);
    await t.tap(find.byTooltip('Set the rest'));
    await settle(t);
    final always = find.textContaining('Always ');
    expect(always, findsOneWidget);
    final label = (always.evaluate().single.widget as Text).data!;
    expect(label, endsWith('for ${lib.byId('bench_press')!.name}'));
    await t.tap(always);
    await settle(t);
    final sec = s.session!.day.items[0].restSec;
    expect(sec % 15, 0);
    expect(s.session!.day.items[0].ownRest, isTrue);
    expect(s.plan!.days[0].items[0].ownRest, isTrue);
    expect(s.plan!.days[0].items[0].restSec, sec);
    // the next set rests exactly that long, Smart rest or not
    s.stopRest();
    await tapText(t, 'Done set');
    expect(s.restTotal.inSeconds, sec);
    await close(t, s);
  });

  testWidgets('#9: kg/lb sits at the top of Settings → Workout and switches the unit', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
    await settle(t);
    await t.enterText(find.byType(TextField).first, 'lb');
    await settle(t, 3);
    expect(find.text('Workout'), findsOneWidget, reason: 'searching "lb" finds Workout');
    await t.enterText(find.byType(TextField).first, '');
    await settle(t, 3);
    await t.tap(find.text('Workout'));
    await settle(t);
    expect(find.byKey(const Key('unitPills')), findsOneWidget);
    expect(s.unit, Unit.kg);
    await t.tap(find.descendant(of: find.byKey(const Key('unitPills')), matching: find.text('lb')));
    await settle(t);
    expect(s.unit, Unit.lb);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('#11: the time and note on the dark rest screen read at 4.5:1 or more, even over a white screen', () {
    double lum(Color c) {
      double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
      return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
    }

    final under = Color.alphaBlend(restDimOverlay, const Color(0xFFFFFFFF)); // worst case behind it
    for (final fg in [restDimTimeColor, restDimNoteColor]) {
      final a = lum(fg), b = lum(under);
      final ratio = (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
      expect(ratio, greaterThanOrEqualTo(4.5), reason: '$fg on $under is ${ratio.toStringAsFixed(2)}:1');
    }
  });

  testWidgets('#1 + 12-03: the strong rest-end buzz is on by default, has its own switch and needs Vibrate', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    expect(s.settings.strongBuzz, isTrue);
    Future<int?> restEnds() async {
      s.buzzLog.clear();
      s.startRest(const Duration(seconds: 30));
      s.restEnd = DateTime.now().subtract(const Duration(seconds: 1));
      s.restAlertTick();
      s.stopRest();
      return s.buzzLog.isEmpty ? null : s.buzzLog.last;
    }

    expect(await restEnds(), 1500, reason: 'default: three long buzzes');
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(strongBuzz: false)));
    expect(await restEnds(), 250, reason: 'strong off: one longer buzz, as before');
    expect(Settings.fromJson(s.settings.toJson()).strongBuzz, isFalse, reason: 'the switch is saved');
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(buzz: false)));
    expect(await restEnds(), isNull, reason: 'Vibrate off: no buzz at all');
  });

  test('12-03: sound is off by default; a sound already chosen stays', () {
    expect(const Settings().sound, 'off');
    expect(Settings.fromJson({...const Settings().toJson(), 'sound': 'cute'}).sound, 'cute');
    expect(Settings.fromJson({...const Settings().toJson(), 'sound': 'simple'}).sound, 'simple');
  });

  test('12-03: the locked-phone rest notification follows the sound and Vibrate switches', () {
    const def = RestAlert(sound: false, vibrate: true, strong: true); // the new defaults
    final a = (def.details.android)!;
    expect(a.playSound, isFalse, reason: 'sound off in the app: no system sound either');
    expect(a.enableVibration, isTrue);
    expect(a.vibrationPattern!.toList(), [0, 500, 250, 500, 250, 500]);
    expect(def.channel, isNot('rest_timer'), reason: 'a new channel: the old one has the sound fixed in');
    final loud = const RestAlert(sound: true, vibrate: false, strong: true).details.android!;
    expect(loud.playSound, isTrue);
    expect(loud.enableVibration, isFalse);
    // every mix has its own channel (Android fixes a channel's sound and buzz once made)
    final ids = {for (final so in [true, false]) for (final v in [true, false]) for (final st in [true, false]) RestAlert(sound: so, vibrate: v, strong: st).channel};
    expect(ids.length, 6, reason: 'strong does not matter with Vibrate off: 2 × (strong, plain, still)');
    expect(const RestAlert(sound: false, vibrate: false, strong: false).channelName, 'Rest over (silent)');
  });

  test('#17: the volume-climb text promises a deload only when deloads are on', () {
    String climb(int every) => rulesText(const ProgressRules(), deloadEvery: every, climb: true, u: Unit.kg).firstWhere((r) => r.$1 == 'Volume climb').$2;
    expect(climb(5), contains('until the deload'));
    expect(climb(0), isNot(contains('deload.')));
    expect(climb(0), contains('deloads are off'));
  });

  group('return ramp after a break (picked by the user, 12-03)', () {
    /// A fresh plan of [it] alone, the lift last done [days] ago at [kg] (× [reps] for bodyweight).
    Future<AppState> away(WidgetTester t, PlanItem it, int days, double kg, {int? reps}) async {
      final s = await make(t, [it]);
      await t.runAsync(() async {
        await s.throwAwayWorkout();
        await s.repo.saveLift(LiftState(exerciseId: it.exerciseId, workKg: kg, workReps: reps, updated: DateTime.now().subtract(Duration(days: days))));
      });
      return s;
    }

    /// One workout: every set at the target, at the top of the range. Returns (kg, reps, sets, why).
    Future<(double?, int, int, String?)> workout(WidgetTester t, AppState s) async {
      late (double?, int, int, String?) r;
      await t.runAsync(() async {
        final ses = await s.startWorkout();
        final it = s.session!.day.items[0];
        final tg = await s.targetFor(it);
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(ses.id, it.exerciseId, tg.kg ?? 0, s.lib.byId(it.exerciseId)!.bodyweight ? tg.reps : it.repHigh, slot: liftKey(it));
        }
        await s.finishWorkout();
        r = (tg.kg, tg.reps, it.sets, tg.why);
      });
      return r;
    }

    testWidgets('a month away: 80 %, one set fewer, then 90 % and 100 % of the old weight, then as usual', (t) async {
      final s = await away(t, PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90), 30, 100);
      final w1 = await workout(t, s);
      expect(w1.$1, closeTo(80, 1.3));
      expect(w1.$3, 2, reason: 'one set fewer the first time back');
      expect(w1.$4, contains('Back after 30 days'));
      final w2 = await workout(t, s);
      expect(w2.$1, closeTo(90, 1.3), reason: 'a share of the weight before the break, not 80 + one step');
      expect(w2.$3, 3);
      final w3 = await workout(t, s);
      expect(w3.$1, closeTo(100, 0.1));
      expect(w3.$4, contains('old weight again'));
      expect(s.back.containsKey('bench_press'), isFalse, reason: 'the ramp is over');
      final w4 = await workout(t, s);
      expect(w4.$1!, greaterThan(100), reason: 'normal progress after the ramp');
    });

    testWidgets('two months away starts at 70 %; "Back to normal" ends the ramp', (t) async {
      final s = await away(t, PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90), 70, 100);
      await t.runAsync(() => s.startWorkout());
      final tg = await t.runAsync(() => s.targetFor(s.session!.day.items[0]));
      expect(tg!.kg, closeTo(70, 1.3));
      await t.runAsync(() => s.clearBack('bench_press'));
      final again = await t.runAsync(() => s.targetFor(s.session!.day.items[0]));
      expect(again!.kg, closeTo(100, 0.1));
    });

    testWidgets('a bodyweight lift starts with fewer reps; an assisted machine is not made "lighter"', (t) async {
      final s = await away(t, PlanItem(exerciseId: 'pull_up', sets: 3, repLow: 5, repHigh: 12, restSec: 90), 70, 0, reps: 10);
      final w1 = await workout(t, s);
      expect(w1.$2, 7, reason: '70 % of 10 reps');
      final a = await away(t, PlanItem(exerciseId: 'assisted_pull_up', sets: 3, repLow: 8, repHigh: 10, restSec: 90), 70, 30);
      final w = await workout(t, a);
      expect(w.$1, closeTo(30, 0.1), reason: 'less help would be harder, not easier');
    });
  });
}
