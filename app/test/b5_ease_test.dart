import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/cues.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/services/voice.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/reports_screen.dart';
import 'package:workout/ui/setup_screen.dart';
import 'package:workout/ui/theme.dart';

/// The eight ease-of-use changes (2026-11-29): same as last time, last time at this weight, drag to
/// reorder, the buzz switch, do a workout again, move a planned day, a shorter first setup, and
/// spoken cues.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  Future<AppState> make(WidgetTester? t, {Profile? p}) async {
    final dir = Directory.systemTemp.createTempSync('b5');
    Future<AppState> go() async {
      final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      if (p != null) {
        await s.saveProfile(p);
        await s.makeBuiltInPlan();
      }
      return s;
    }

    if (t == null) return go();
    late AppState s;
    await t.runAsync(() async => s = await go());
    return s;
  }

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

  Finder downList() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  // ---------- 8: spoken cues ----------
  test('cue texts are short and plain', () {
    expect(setCue(name: 'Bench press', setNo: 3, sets: 4, weight: spokenWeight('80', Unit.kg), reps: '8'), 'Bench press. Set 3 of 4, 80 kilos, 8 reps.');
    expect(setCue(setNo: 1, sets: 3, reps: '1'), 'Set 1 of 3, 1 rep.');
    expect(setCue(setNo: 2, sets: 3, reps: '30', timed: true), 'Set 2 of 3, 30 seconds.');
    expect(spokenWeight('175', Unit.lb), '175 pounds');
    expect(restOverCue(''), 'Rest over.');
    expect(restOverCue('Set 2 of 3, 60 kilos, 10 reps.'), 'Rest over. Set 2 of 3, 60 kilos, 10 reps.');
  });

  test('"30 seconds left" is said once as the timer passes 30 s, and only on a long rest', () {
    const long = Duration(seconds: 120), short = Duration(seconds: 40);
    expect(sayThirtyNow(const Duration(milliseconds: 29800), long), isTrue);
    expect(sayThirtyNow(const Duration(milliseconds: 29400), long), isFalse, reason: 'the next 500 ms tick: not again');
    expect(sayThirtyNow(const Duration(milliseconds: 30200), long), isFalse);
    expect(sayThirtyNow(const Duration(milliseconds: 29800), short), isFalse);
  });

  test('the voice is English, offline and installed; the phone\'s own region first', () {
    const all = [
      VoiceInfo('net-gb', 'en-GB', network: true, quality: 500),
      VoiceInfo('de', 'de-DE', quality: 500),
      VoiceInfo('us-low', 'en-US', quality: 200),
      VoiceInfo('us-high', 'en-US', quality: 400),
      VoiceInfo('gb-missing', 'en-GB', installed: false),
      VoiceInfo('gb', 'en-GB', quality: 300),
    ];
    expect(pickVoice(all, region: 'GB')!.name, 'gb');
    expect(pickVoice(all, region: 'US')!.name, 'us-high');
    expect(pickVoice(all)!.name, 'us-high', reason: 'no region match: the best quality');
    expect(pickVoice(const [VoiceInfo('net', 'en-US', network: true), VoiceInfo('fr', 'fr-FR')]), isNull, reason: 'never a voice that needs the internet');
  });

  test('new switches: buzz on and spoken cues off by default, and they read back', () {
    final old = Settings.fromJson(const {});
    expect(old.buzz, isTrue);
    expect(old.speak, isFalse);
    final j = const Settings().copyWith(buzz: false, speak: true).toJson();
    final back = Settings.fromJson(j);
    expect(back.buzz, isFalse);
    expect(back.speak, isTrue);
  });

  testWidgets('spoken cues: off says nothing; on, the rest over says the next set', (t) async {
    final s = await make(t, p: profile);
    s.cue('hello');
    expect(s.speaker.said, isEmpty);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(speak: true)));
    s.cue('Set 1 of 3.');
    await settle(t, 2);
    expect(s.speaker.said, ['Set 1 of 3.']);
  });

  // ---------- 1 + 2 + 5: same as last time, last time at this weight, do it again ----------
  testWidgets('do it again from History, then "Same as last time" fills every set, and the weight shows last time\'s reps', (t) async {
    phone(t);
    final s = await make(t, p: profile);
    late Session past;
    late PlanItem first;
    await t.runAsync(() async {
      await s.startWorkout();
      first = s.session!.day.items.first;
      final key = liftKey(first);
      // last time: a heavy top set, then lighter
      await s.repo.logSet(s.session!.id, first.exerciseId, 100, 5, slot: key);
      await s.repo.logSet(s.session!.id, first.exerciseId, 90, 7, slot: key);
      await s.repo.logSet(s.session!.id, first.exerciseId, 90, 6, slot: key);
      past = s.session!;
      await s.finishWorkout();
    });
    expect(s.session, isNull);

    final saved = await t.runAsync(() async => await s.repo.session(past.id));
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: saved!)));
    await settle(t);
    expect(find.byKey(const Key('doAgain')), findsOneWidget);
    await t.tap(find.byKey(const Key('doAgain')));
    await settle(t, 14);
    expect(s.session, isNotNull, reason: 'it started straight away');
    expect(s.session!.id, isNot(past.id));
    expect([for (final it in s.session!.day.items) it.exerciseId], [for (final it in past.day.items) it.exerciseId]);
    expect(find.byType(LogScreen), findsOneWidget);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    await t.scrollUntilVisible(find.byKey(const Key('sameAsLast')), 150, scrollable: downList());
    await t.tap(find.byKey(const Key('sameAsLast')));
    await settle(t);
    final fills = s.fillsFor(liftKey(s.session!.day.items.first));
    expect(fills[0], (100.0, 5));
    expect(fills[1], (90.0, 7));
    expect(fills[2], (90.0, 6));
    // the set coming up is last time's first set; the rows show the rest
    expect(find.text('100 kg'), findsWidgets);
    expect(find.text('7 reps'), findsWidgets);
    // last time at this weight
    expect(find.byKey(const Key('lastAtWeight')), findsOneWidget);
    expect(find.textContaining('Last time at 100 kg: 5 reps'), findsOneWidget);
    // after logging set 1, set 2 comes up with last time's 90 × 7
    await t.runAsync(() async {
      final it = s.session!.day.items.first;
      await s.repo.logSet(s.session!.id, it.exerciseId, 100, 5, slot: liftKey(it));
    });
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    await t.scrollUntilVisible(find.byKey(const Key('lastAtWeight')), 150, scrollable: downList());
    expect(find.textContaining('Last time at 90 kg: 7 reps'), findsOneWidget, reason: 'the best set of the last workout at 90');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('do it again: a workout already going is said in words, nothing changes', (t) async {
    final s = await make(t, p: profile);
    late Session past;
    await t.runAsync(() async {
      await s.startWorkout();
      final it = s.session!.day.items.first;
      await s.repo.logSet(s.session!.id, it.exerciseId, 50, 8, slot: liftKey(it));
      past = s.session!;
      await s.finishWorkout();
      await s.startWorkout();
    });
    final going = s.session!.id;
    final why = await t.runAsync(() => s.repeatSession(past));
    expect(why, contains('Finish it first'));
    expect(s.session!.id, going);
  });

  // ---------- 3: drag to reorder ----------
  testWidgets('the workout list: drag an exercise to a new place', (t) async {
    phone(t);
    final s = await make(t, p: profile);
    await t.runAsync(() => s.startWorkout());
    final before = [for (final it in s.session!.day.items) it.exerciseId];
    expect(before.length, greaterThan(2));
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    await t.tap(find.byTooltip('All exercises'));
    await settle(t);
    expect(find.text('Drag a handle to change the order (a machine is busy?).'), findsOneWidget);
    final handle = find.byIcon(Icons.drag_handle).first;
    final g = await t.startGesture(t.getCenter(handle));
    await t.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, 20));
      await t.pump(const Duration(milliseconds: 30));
    }
    await g.up();
    await settle(t, 14);
    final after = [for (final it in s.session!.day.items) it.exerciseId];
    expect(after.first, isNot(before.first), reason: 'the first exercise moved down');
    expect(after.toSet(), before.toSet(), reason: 'nothing lost');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  // ---------- 6: move a planned day ----------
  test('move a planned day: today becomes a training day, the old day a rest day, and it can go back', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // three training weekdays that are not today
    final wd = [for (var k = 1; k <= 3; k++) (today.weekday - 1 + k) % 7 + 1]..sort();
    final s = await make(null, p: profile.copyWith(days: 3, weekdays: wd));
    expect(s.plan!.days.length, 3);
    expect(s.restDay, isTrue);
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    expect(s.plannedOn(tomorrow), isTrue);
    final tomorrowsDay = s.planDayOn(tomorrow)!;
    await s.moveDay(tomorrow, today);
    expect(s.restDay, isFalse);
    expect(s.plannedOn(tomorrow), isFalse);
    expect(s.todayIndex, tomorrowsDay, reason: "tomorrow's day is done today");
    expect(s.movedFrom(today), tomorrow);
    // kept across a restart
    await s.reload();
    expect(s.moved, {AppState.dateKey(tomorrow): AppState.dateKey(today)});
    // moving it again moves the original; putting it back clears it
    await s.moveDay(today, null);
    expect(s.moved, isEmpty);
    expect(s.restDay, isTrue);
  });

  testWidgets('the calendar: tap a ringed day, pick another, it moves', (t) async {
    phone(t);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final wd = [for (var k = 1; k <= 3; k++) (today.weekday - 1 + k) % 7 + 1]..sort();
    final s = await make(t, p: profile.copyWith(days: 3, weekdays: wd));
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    // the calendar shows this month: use a day in it
    if (tomorrow.month != today.month) return;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: CalendarScreen(s: s)));
    await settle(t, 14);
    await t.tap(find.byKey(ValueKey('cal-${AppState.dateKey(tomorrow)}')));
    await settle(t);
    expect(find.textContaining('Move '), findsOneWidget);
    await t.tap(find.byKey(ValueKey('to-${AppState.dateKey(today)}')));
    await settle(t);
    expect(s.moved[AppState.dateKey(tomorrow)], AppState.dateKey(today));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  // ---------- 7: a shorter first setup ----------
  testWidgets('first setup: "Skip: use the defaults" makes a plan with no questions; "I have a backup" is there', (t) async {
    phone(t);
    final s = await make(t);
    expect(s.plan, isNull);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SetupScreen(s: s, firstRun: true)));
    await settle(t);
    expect(find.byKey(const Key('haveBackup')), findsOneWidget);
    // batch D: "New to lifting?" first (Skip waits for it)
    await t.tap(find.text('Up to 2 years'));
    await settle(t);
    await t.tap(find.byKey(const Key('skipSetup')));
    await settle(t, 20);
    expect(s.profile, isNotNull);
    expect(s.plan, isNotNull);
    expect(s.profile!.days, 4);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
