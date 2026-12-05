import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/meet_day.dart';
import 'package:workout/domain/meet_prep.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/meet_day_screen.dart';
import 'package:workout/ui/meet_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 D1: Meet Day mode (warm-up clock, attempt cards re-picked live, handler view, new maxes).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  group('next attempt rules', () {
    // max 200: plan 180 / 190 / 202.5
    test('after the opener: easy jumps more, good keeps the plan, slow steps small, a miss repeats', () {
      expect(nextAttempt(1, 180, AttemptResult.easy, 190), 192.5);
      expect(nextAttempt(1, 180, AttemptResult.good, 190), 190);
      expect(nextAttempt(1, 180, AttemptResult.grind, 190), 182.5);
      expect(nextAttempt(1, 180, AttemptResult.miss, 190), 180);
    });
    test('after the second', () {
      expect(nextAttempt(2, 190, AttemptResult.easy, 202.5), 202.5);
      expect(nextAttempt(2, 195, AttemptResult.easy, 202.5), 205);
      expect(nextAttempt(2, 190, AttemptResult.good, 202.5), 202.5);
      expect(nextAttempt(2, 190, AttemptResult.grind, 202.5), 192.5);
      expect(nextAttempt(2, 190, AttemptResult.miss, 202.5), 190);
    });
    test('a good lift always goes up at least 2.5 kg, even when the plan was lower', () {
      expect(nextAttempt(1, 190, AttemptResult.good, 185), 192.5);
      expect(nextAttempt(1, 190, AttemptResult.grind, 185), 192.5);
    });
  });

  group('warm-up room clock', () {
    test('the ladder to a 180 opener, rounded to 2.5 kg, last one 7 minutes before', () {
      final w = meetWarmups(180, 20);
      expect([for (final x in w) x.kg], [20, 72.5, 100, 125, 145, 157.5, 167.5]);
      expect([for (final x in w) x.reps], [5, 5, 3, 2, 1, 1, 1]);
      expect([for (final x in w) x.before], [40, 34, 29, 23, 17, 12, 7]);
    });
    test('a light opener drops repeats and nothing reaches the opener', () {
      final w = meetWarmups(40, 20);
      for (var i = 1; i < w.length; i++) {
        expect(w[i].kg, greaterThan(w[i - 1].kg));
      }
      expect(w.every((x) => x.kg < 40 && x.kg >= 20), isTrue);
    });
    test('clock times from the flight start, your place and the shift', () {
      final start = DateTime(2026, 12, 5, 10, 0);
      final op = openerTime(start, 4, shift: 5);
      expect(hhmm(op), '10:08');
      final sch = warmupSchedule(op, meetWarmups(180, 20));
      expect(hhmm(sch.first.at), '09:28');
      expect(hhmm(sch.last.at), '10:01');
      expect(hhmm(attemptTime(op, 2, 12)), '10:20');
      expect(hhmm(attemptTime(op, 3, 12)), '10:32');
      expect(nextFlightStart(600, 12), 600 + 36 + 15);
    });
  });

  group('the day', () {
    test('fresh from the maxes, re-picked live, saved and read back, bests and total', () {
      var d = MeetDay.fresh({'back_squat': 200, 'bench_press': 140, 'deadlift': 240});
      expect(d.attempts.length, 9);
      expect([d.attempt('back_squat', 1)!.kg, d.attempt('back_squat', 2)!.kg, d.attempt('back_squat', 3)!.kg], [180, 190, 202.5]);
      d = d.record('back_squat', 1, AttemptResult.easy);
      expect(d.attempt('back_squat', 2)!.kg, 192.5);
      d = d.record('back_squat', 2, AttemptResult.miss);
      expect(d.attempt('back_squat', 3)!.kg, 192.5, reason: 'a missed second is taken again');
      d = d.record('back_squat', 3, AttemptResult.good);
      expect(d.next!.lift, 'bench_press');
      final back = MeetDay.fromJson(d.toJson())!;
      expect(back.toJson(), d.toJson());
      expect(MeetDay.fromJson({'start': 'x'}), isNull);
      expect(meetBests(d.attempts), {'back_squat': 192.5});
      expect(meetTotal(d.attempts), isNull);
      for (final l in ['bench_press', 'deadlift']) {
        d = d.record(l, 1, AttemptResult.good);
      }
      expect(meetTotal(d.attempts), 192.5 + 125 + 217.5, reason: 'openers 125 and 217.5 from maxes 140 and 240');
      expect(newMaxAfter('back_squat', d.attempts, 200), 200, reason: 'the meet never lowers a max by itself');
      expect(newMaxAfter('back_squat', d.attempts, 180), 192.5);
      expect(newMaxAfter('back_squat', const [], 200), isNull);
    });
  });

  group('screens', () {
    final profile = Profile(goal: Goal.powerlifting, days: 3, minutes: 75, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

    Future<AppState> make(WidgetTester t, String name) async {
      final dir = Directory.systemTemp.createTempSync('w3d1');
      late AppState s;
      await t.runAsync(() async {
        s = await AppState.forTest(await Repo.open('${dir.path}/$name.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        s.sounds.muted = true;
        await s.saveProfile(profile);
        await s.makeBuiltInPlan();
        await s.startProgram(buildProgram(meetTemplate(3), profile, lib), {'back_squat': 200, 'bench_press': 140, 'deadlift': 240});
        await saveMeet(s, DateTime.now());
      });
      return s;
    }

    Future<void> settle(WidgetTester t) async {
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('Today card opens Meet Day in one tap', (t) async {
      final s = await make(t, 'card');
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListView(children: [MeetDayCard(s: s)]))));
      await settle(t);
      expect(find.text('Meet day: open Meet Day mode'), findsOneWidget);
      await t.tap(find.byKey(const Key('meetDayCard')));
      await settle(t);
      expect(find.text('Meet day'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.repo.close());
    });

    testWidgets('warm-ups with plates, attempts re-picked, handler view, new training maxes', (t) async {
      final s = await make(t, 'day');
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      final clock = DateTime(2026, 12, 5, 9, 0);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: MeetDayScreen(s: s, clock: () => clock)));
      await settle(t);
      expect(find.byKey(const Key('warmups-back_squat')), findsOneWidget);
      expect(find.textContaining('Warm-ups (opener about 10:00)'), findsOneWidget);
      expect(find.textContaining('per side 25'), findsWidgets, reason: 'plates from the gym for every warm-up');
      expect(find.text('09:20'), findsOneWidget, reason: 'the bar 40 minutes before the opener');
      // late by 5: every time moves
      await t.tap(find.byKey(const Key('shift5')));
      await t.pump();
      expect(find.text('Running 5 min late'), findsOneWidget);
      expect(find.text('09:25'), findsOneWidget);
      // the opener goes easy: the second is picked again
      await t.scrollUntilVisible(find.byKey(const Key('res-back_squat-1-easy')), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.byKey(const Key('res-back_squat-1-easy')));
      await settle(t);
      final d = (await t.runAsync(() => loadMeetDay(s)))!;
      expect(d.attempt('back_squat', 2)!.kg, 192.5);
      expect(d.shift, 5);
      await t.scrollUntilVisible(find.byKey(const Key('submitBy')), -200, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('submitBy')), findsOneWidget);
      // handler view: big text of the next attempt
      await t.tap(find.byKey(const Key('handlerView')));
      await settle(t);
      expect(find.descendant(of: find.byKey(const Key('handlerKg')), matching: find.text('192.5 kg')).evaluate().isNotEmpty || find.byKey(const Key('handlerKg')).evaluate().isNotEmpty, isTrue);
      expect((t.widget(find.byKey(const Key('handlerKg'))) as Text).data, '192.5 kg');
      expect(find.text('Squat · 2nd attempt'), findsOneWidget);
      await t.tap(find.byKey(const Key('handler-good')));
      await settle(t);
      expect(find.text('Squat · 3rd attempt'), findsOneWidget);
      await t.pageBack();
      await settle(t);
      // the new max after the meet
      await t.scrollUntilVisible(find.byKey(const Key('useMeetMaxes')), 300, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('Squat 200'), findsOneWidget, reason: 'the best good attempt (192.5) is under the max going in (200)');
      await t.tap(find.byKey(const Key('useMeetMaxes')));
      await settle(t);
      final st = await t.runAsync(() => s.repo.lift('back_squat'));
      expect(st!.tm, 200);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.repo.close());
    });
  });
}
