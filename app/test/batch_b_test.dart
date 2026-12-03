import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/services/notify.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/widgets.dart';

/// Batch B (2026-12-03, "do them all"): the workout screen flow. Bug 4 (Pick weight logged the
/// set), #4 today's weight by the Done button, #5 rest-notification buttons, #7 set and target on
/// Done, #8 Swap/Skip/Note row, #10 left-handed everywhere + 48 dp, #15 TalkBack, #16 200 % text.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = 'bench_press', row = 'barbell_row';
  const benchItem = PlanItem(exerciseId: bench, sets: 3, repLow: 8, repHigh: 10, restSec: 90);

  // a rest left running must not darken the screen mid-test (the dark screen is on by default)
  setUp(() => restDimAfter = const Duration(hours: 1));
  tearDown(() {
    restDimAfter = const Duration(seconds: 8);
    leftHandedLayout = false;
  });

  /// A plan day of [items]; [past]: one finished workout of bench at 60 kg × 8 first.
  Future<(AppState, Directory)> make(WidgetTester t, {List<PlanItem> items = const [benchItem], bool past = true}) async {
    final dir = Directory.systemTemp.createTempSync('batchb');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
      if (past) {
        await s.startWorkout();
        for (final it in s.session!.day.items) {
          for (var i = 0; i < it.sets; i++) {
            await s.repo.logSet(s.session!.id, it.exerciseId, 60, 8, slot: liftKey(it));
          }
        }
        await s.finishWorkout();
      }
      await s.startWorkout();
    });
    return (s, dir);
  }

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> open(WidgetTester t, AppState s, {double scale = 1}) async {
    t.view.physicalSize = const Size(1080, 2340); // 393 × 851 dp
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Builder(builder: (c) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: LogScreen(s: s))),
    ));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Finder inBar(Finder f) => find.descendant(of: find.byKey(const Key('bottomBar')), matching: f);
  Future<List<SetLog>> logged(WidgetTester t, AppState s) async => (await t.runAsync(() => s.repo.setsFor(s.session!.id)))!;

  testWidgets('bug 4: "Pick weight" on a first-time lift picks the weight and logs nothing; Done set logs it', (t) async {
    final (s, _) = await make(t, past: false);
    await open(t, s);
    expect(find.text('Pick weight'), findsOneWidget);
    await t.tap(find.text('Pick weight'));
    await settle(t);
    await t.tap(find.descendant(of: find.byType(GridView), matching: find.text('20'))); // the empty bar
    await settle(t);
    expect(await logged(t, s), isEmpty, reason: 'picking a weight must not log the set');
    expect(find.text('Done set'), findsOneWidget);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    final l = await logged(t, s);
    expect(l.single.kg, 20);
    await close(t);
  });

  testWidgets('#4: the weight card sits by the Done button; Done set uses it, and a killed app does not ask again', (t) async {
    final (s, dir) = await make(t);
    await open(t, s);
    expect(inBar(find.byKey(const Key('weightCard'))), findsOneWidget, reason: 'in thumb reach, in the bottom bar');
    expect(inBar(find.byKey(const Key('changeWeight'))), findsOneWidget);
    expect(find.byKey(const Key('useWeight')), findsNothing, reason: 'Done set right under it is the "use"');
    expect(inBar(find.textContaining('60 kg')), findsWidgets);
    expect(t.widget<Text>(find.descendant(of: find.byKey(const Key('weightCardPlates')), matching: find.byType(Text))).data, 'Per side: 20', reason: 'the plates line comes along (#10 of 0.9.7)');
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect((await logged(t, s)).single.kg, 60);
    expect(find.byKey(const Key('weightCard')), findsNothing);
    await t.runAsync(() async => s.askedSaving);
    await close(t);

    // a second slot of the same lift? No: the same workout after Android closed the app
    final (s2, _) = await make(t);
    await t.runAsync(() async {
      // the answer is kept with the workout: a new app on the same data does not ask again
      final repo = s.repo;
      final again = await AppState.forTest(repo, PackStore(dir.path), lib);
      final slot = liftKey(again.session!.day.items.first);
      expect(again.askedWeight(slot), isTrue);
      // another workout: asked afresh
      expect(s2.askedWeight(liftKey(s2.session!.day.items.first)), isFalse);
    });
  });

  testWidgets('#4: the card answered with Change survives a restart before any set', (t) async {
    final (s, dir) = await make(t);
    await t.runAsync(() async {
      final slot = liftKey(s.session!.day.items.first);
      s.markAsked(slot);
      await s.askedSaving;
      final again = await AppState.forTest(s.repo, PackStore(dir.path), lib);
      expect(again.askedWeight(slot), isTrue);
      await again.finishWorkout();
      final later = await AppState.forTest(s.repo, PackStore(dir.path), lib);
      expect(later.session, isNull);
    });
  });

  testWidgets('#4 switch off: the card is back above the weight buttons, with Use', (t) async {
    final (s, _) = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(weightLow: false)));
    await open(t, s);
    expect(inBar(find.byKey(const Key('weightCard'))), findsNothing);
    await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
    expect(find.byKey(const Key('useWeight')), findsOneWidget);
    await close(t);
  });

  test('#5: the rest buttons: +30 s moves the end, Skip clears it, the notices carry the buttons', () {
    final now = DateTime(2026, 12, 3, 10);
    final p = {'end': now.add(const Duration(seconds: 40)).millisecondsSinceEpoch};
    expect(restAfterAction(restAdd, p, now), now.add(const Duration(seconds: 70)));
    expect(restAfterAction(restAdd, {'end': now.subtract(const Duration(seconds: 5)).millisecondsSinceEpoch}, now), now.add(const Duration(seconds: 30)), reason: 'over already: 30 s from now');
    expect(restAfterAction(restSkip, p, now), isNull);
    expect(Notifier.restingDetails(now).actions!.map((a) => a.id), [restAdd, restSkip, restOpen]);
    expect(Notifier.restingDetails(now).actions!.map((a) => a.title), ['+30 s', 'Skip rest', 'Open']);
    expect(Notifier.restingDetails(now).actions!.where((a) => a.showsUserInterface).map((a) => a.id), [restOpen], reason: 'only Open opens the app');
    final over = const RestAlert().details.android!.actions!;
    expect(over.map((a) => a.id), [restAdd, restOpen]);
    final pl = Notifier.restPayload(end: now, next: 'Row', dir: 'x', session: 's1', alert: const RestAlert(sound: true, vibrate: true, strong: false));
    expect(jsonDecode(jsonEncode(pl))['alert'], {'sound': true, 'vibrate': true, 'strong': false});
    expect(RestAlert.fromJson((pl['alert'] as Map).cast<String, dynamic>()).channel, const RestAlert(sound: true, strong: false).channel);
    // never a set: the background handler only knows rests (nothing in it opens the data)
    final src = File('lib/services/notify.dart').readAsStringSync();
    expect(src.contains('logSet'), isFalse);
    expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains('ActionBroadcastReceiver'));
  });

  testWidgets('#5: the app takes a +30 s or Skip rest pressed on the notification, once', (t) async {
    final (s, dir) = await make(t);
    await t.runAsync(() async {
      final f = File('${dir.path}/$restCommandFile');
      s.startRest(const Duration(seconds: 20));
      DateTime inMs(Duration d) => DateTime.fromMillisecondsSinceEpoch(DateTime.now().add(d).millisecondsSinceEpoch);
      final end = inMs(const Duration(seconds: 50));
      await f.writeAsString(jsonEncode({'session': s.session!.id, 'end': end.millisecondsSinceEpoch}));
      await s.takeRestCommand();
      expect(s.restEnd, end);
      expect(f.existsSync(), isTrue, reason: 'emptied, never deleted');
      expect(f.readAsStringSync(), '{}');
      await s.takeRestCommand(); // taken once
      expect(s.restEnd, end);
      // another workout's note is ignored
      await f.writeAsString(jsonEncode({'session': 'old', 'skip': true}));
      await s.takeRestCommand();
      expect(s.restEnd, end);
      await f.writeAsString(jsonEncode({'session': s.session!.id, 'skip': true}));
      await s.takeRestCommand();
      expect(s.restEnd, isNull);
      expect((await s.repo.setsFor(s.session!.id)), isEmpty, reason: 'a notification button never logs a set');
      // closed by Android, then started again: the note is taken at start
      s.startRest(const Duration(seconds: 20));
      await s.restSaving;
      final end2 = inMs(const Duration(seconds: 80));
      await f.writeAsString(jsonEncode({'session': s.session!.id, 'end': end2.millisecondsSinceEpoch}));
      final again = await AppState.forTest(s.repo, PackStore(dir.path), lib);
      expect(again.restEnd, end2);
    });
  });

  testWidgets('#7: Done shows the set and target; a rest ends with a big "Rest over: Set 2 · 60×8"', (t) async {
    final (s, _) = await make(t);
    await open(t, s);
    final line = find.byKey(const Key('doneSetLine'));
    expect(t.widget<Text>(line).data, startsWith('Set 1/3 · 60×'));
    expect(find.text('Done set'), findsOneWidget, reason: 'the label itself stays');
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect(t.widget<Text>(line).data, startsWith('Set 2/3 · 60×'));
    s.startRest(const Duration(milliseconds: 300));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await settle(t, 12); // the screen's half-second tick
    final over = find.descendant(of: find.byKey(const Key('restOverLine')), matching: find.textContaining('Rest over: Set 2 · 60×'));
    expect(over, findsOneWidget);
    expect(t.widget<Text>(over).style!.fontSize, greaterThanOrEqualTo(22));
    // its switch
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(doneTarget: false)));
    await settle(t, 12);
    expect(line, findsNothing);
    expect(find.descendant(of: find.byKey(const Key('restOverLine')), matching: find.text('Rest over')), findsOneWidget);
    await close(t);
  });

  testWidgets('#8: Swap, Skip and Note sit above the bottom bar; Skip is one tap with Undo', (t) async {
    final (s, _) = await make(t, items: const [benchItem, PlanItem(exerciseId: row, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await open(t, s);
    for (final k in ['actSwap', 'actSkip', 'actNote']) {
      expect(inBar(find.byKey(Key(k))), findsOneWidget);
      expect(t.getSize(find.byKey(Key(k))).height, greaterThanOrEqualTo(48));
    }
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.text('Next'), 150, scrollable: down);
    expect(find.descendant(of: down, matching: find.text('Swap')), findsNothing, reason: 'no second Swap at the end of the page');
    await t.tap(find.byKey(const Key('actSkip')));
    await settle(t);
    expect(s.session!.day.items.map((x) => x.exerciseId), [row], reason: 'skipped for today, nothing logged for it');
    expect(find.text('Undo'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(s.session!.day.items.map((x) => x.exerciseId), [bench, row]);
    // with a set done, Skip keeps that set and drops the rest of the planned ones
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    final benchAt = s.session!.day.items.indexWhere((x) => x.exerciseId == bench);
    expect(benchAt, 0);
    // the screen stays on bench after one set of three
    await t.tap(find.byKey(const Key('actSkip')));
    await settle(t);
    expect(s.session!.day.items.first.sets, 1);
    expect((await logged(t, s)).length, 1);
    await close(t);
  });

  testWidgets('#8 switch off: Swap and Note back at the end of the page, no Skip', (t) async {
    final (s, _) = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(actionRow: false)));
    await open(t, s);
    expect(find.byKey(const Key('actionRow')), findsNothing);
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.text('Swap'), 150, scrollable: down);
    expect(find.text('Note'), findsOneWidget);
    await close(t);
  });

  testWidgets('#10: jump chips on the thumb side, mirrored rows and 48 dp targets', (t) async {
    for (final lefty in [false, true]) {
      final (s, _) = await make(t, items: const [benchItem, PlanItem(exerciseId: row, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
      await t.runAsync(() async {
        await s.saveSettings(s.settings.copyWith(leftHanded: lefty));
        s.markAsked(liftKey(s.session!.day.items.first)); // the card answered: a shorter bar
      });
      await open(t, s);
      final mid = t.getSize(find.byType(MaterialApp)).width / 2;
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(find.byKey(const Key('jumpChips')), 150, scrollable: down);
      final chips = find.descendant(of: find.byKey(const Key('jumpChips')), matching: find.byType(ActionChip));
      expect(chips, findsNWidgets(4));
      final rects = [for (var i = 0; i < 4; i++) t.getRect(chips.at(i))];
      for (final r in rects) {
        expect(r.height, greaterThanOrEqualTo(48));
      }
      final l = rects.map((r) => r.left).reduce((a, b) => a < b ? a : b), rt = rects.map((r) => r.right).reduce((a, b) => a > b ? a : b);
      expect(lefty ? l < 2 * mid - rt : 2 * mid - rt < l, isTrue, reason: 'chips on the ${lefty ? 'left' : 'right'} (thumb side)');
      // Back and Next: Next on the thumb's side
      await t.scrollUntilVisible(find.text('Next'), 150, scrollable: down);
      final back = t.getCenter(find.text('Back')).dx, next = t.getCenter(find.text('Next')).dx;
      expect(lefty ? next < back : next > back, isTrue);
      // the rest row: Skip rest on the thumb's side
      s.startRest(const Duration(seconds: 90));
      await settle(t, 12);
      final skip = t.getCenter(find.byKey(const Key('skipRest'))).dx;
      expect(lefty ? skip < mid : skip > mid, isTrue);
      s.stopRest();
      await settle(t, 12);
      // the weight grid: cells at least 48 dp tall
      await t.scrollUntilVisible(find.byWidgetPredicate((w) => w is BigStepper && w.unit == 'kg'), -150, scrollable: down);
      await t.tap(find.descendant(of: find.byWidgetPredicate((w) => w is BigStepper && w.unit == 'kg'), matching: find.text('60')));
      await settle(t);
      final cell = find.descendant(of: find.byType(GridView), matching: find.byType(FilledButton)).first;
      expect(t.getSize(cell).height, greaterThanOrEqualTo(48));
      await t.tapAt(const Offset(10, 10)); // close the sheet
      await settle(t);
      await close(t);
    }
  });

  testWidgets('#15: TalkBack hears "Set 1 logged" and "Rest over"; stepper, set rows and dark screen are labelled', (t) async {
    final handle = t.ensureSemantics();
    final (s, _) = await make(t);
    await open(t, s);
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.byWidgetPredicate((w) => w is BigStepper && w.unit == 'kg'), 150, scrollable: down);
    expect(find.bySemanticsLabel('60 kg'), findsOneWidget, reason: 'the weight stepper reads as one value');
    await t.scrollUntilVisible(find.byKey(const Key('currentSetMark')), 150, scrollable: down);
    expect(find.bySemanticsLabel(RegExp(r'^Set 1, up next, 60 kg, \d+ reps$')), findsOneWidget);
    t.takeAnnouncements();
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    final said = t.takeAnnouncements().map((a) => a.message).toList();
    expect(said, contains(matches(RegExp(r'^Set 1 logged: 60 kg, \d+ reps$'))));
    expect(find.bySemanticsLabel(RegExp(r'^Set 1, done, 60 kg')), findsOneWidget);
    s.startRest(const Duration(milliseconds: 300));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await settle(t, 12);
    expect(t.takeAnnouncements().map((a) => a.message), contains(startsWith('Rest over.')));
    // the dark rest screen
    restDimAfter = Duration.zero;
    s.startRest(const Duration(seconds: 90));
    await settle(t, 12);
    expect(find.byKey(const Key('restDim')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Resting, 1 minutes \d+ seconds left\. Tap to wake the screen\.$')), findsOneWidget);
    s.stopRest();
    await close(t);
    handle.dispose();
  });

  testWidgets('#16: at 200 % text the title, the chip row and the set rows fit (card, sets and a rest up)', (t) async {
    final (s, _) = await make(t, items: const [benchItem, PlanItem(exerciseId: row, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await t.runAsync(() async {
      final it = s.session!.day.items.first;
      await s.repo.logSet(s.session!.id, bench, 60, 9, slot: liftKey(it));
    });
    await open(t, s, scale: 2);
    final ex0 = t.takeException();
    if (ex0 is FlutterError) debugPrint(ex0.toStringDeep());
    expect(ex0, isNull);
    s.startRest(const Duration(seconds: 90));
    await settle(t, 12);
    expect(t.takeException(), isNull);
    // the title is one line in a bar that grew with the text
    final title = t.renderObject<RenderParagraph>(find.descendant(of: find.byKey(const Key('logTitle')), matching: find.byType(RichText)));
    expect(title.size.height, lessThan(60), reason: 'one line, not cut in the middle');
    // the chip row is as tall as its chips
    final rowH = t.getSize(find.byKey(const Key('chipRow'))).height;
    final chipH = t.getSize(find.byType(ChoiceChip).first).height;
    expect(rowH, greaterThanOrEqualTo(chipH));
    // set rows: "Set 2" stays on one line
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.byKey(const Key('currentSetMark')), 150, scrollable: down);
    final mark = t.renderObject<RenderParagraph>(find.descendant(of: find.byKey(const Key('currentSetMark')), matching: find.byType(RichText)).first);
    expect(mark.size.height, lessThan(14 * 2 * 1.6), reason: 'one line');
    expect(t.takeException(), isNull);
    s.stopRest();
    await close(t);
  });

  test('the three new switches are found by Settings search', () {
    final src = File('lib/ui/settings_screen.dart').readAsStringSync();
    for (final k in ['weightLowSwitch', 'doneTargetSwitch', 'actionRowSwitch']) {
      expect(src, contains("Key('$k')"));
    }
    for (final w in ['thumb reach', 'done button', 'skip', 'swap', 'note']) {
      expect(src, contains("'$w'"));
    }
    expect(const Settings().weightLow && const Settings().doneTarget && const Settings().actionRow, isTrue, reason: 'on by default');
  });
}
