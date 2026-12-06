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
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/lift_chart.dart';
import 'package:workout/ui/pickers.dart';
import 'package:workout/ui/progress_screen.dart';
import 'package:workout/ui/reports_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 E (research 4-quality items 14 and 15): chip rows follow large text, the workout's
/// own kv rows go with it, Progress reads the lift list once per history change, and the lift
/// chart shows an edit made elsewhere.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  /// One finished workout with two lifts logged.
  Future<AppState> app(WidgetTester tester) async {
    final dir = Directory.systemTemp.createTempSync('w3e');
    late AppState s;
    await tester.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/a.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(profile);
      await s.makeBuiltInPlan();
      await s.startWorkout();
      final items = s.session!.day.items;
      await s.repo.logSet(s.session!.id, items[0].exerciseId, 60, 8, slot: liftKey(items[0]));
      await s.repo.logSet(s.session!.id, items[1].exerciseId, 40, 8, slot: liftKey(items[1]));
      await s.finishWorkout();
    });
    return s;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
  }

  Widget host(AppState s, Widget Function() child, {double scale = 1}) => MaterialApp(
        theme: buildTheme(),
        home: Builder(
            builder: (c) => MediaQuery(
                data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
                child: Scaffold(body: ListenableBuilder(listenable: s, builder: (_, _) => child())))),
      );

  /// The lift chart's share button sits below the At a glance tiles and at the end of the chart's
  /// sideways chip row: scroll down to the chart, then along the row.
  Future<Finder> toShare(WidgetTester tester) async {
    final share = find.byTooltip('Share as a picture');
    await tester.scrollUntilVisible(find.byType(LiftChart), 300, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
    await settle(tester);
    await tester.scrollUntilVisible(share, 200, scrollable: find.descendant(of: find.byType(LiftChart), matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right)).first);
    await settle(tester);
    return share;
  }

  /// Every chip label on screen is shown whole: not cut short and inside its chip.
  void chipsWhole(WidgetTester tester, String where) {
    final chips = find.byWidgetPredicate((w) => w is ChoiceChip || w is FilterChip);
    expect(chips, findsWidgets, reason: where);
    var n = 0;
    for (final chip in chips.evaluate()) {
      final chipBox = chip.renderObject! as RenderBox;
      if (!chipBox.hasSize) continue;
      final chipRect = chipBox.localToGlobal(Offset.zero) & chipBox.size;
      for (final t in find.descendant(of: find.byWidget(chip.widget), matching: find.byType(RichText)).evaluate()) {
        final p = t.renderObject! as RenderParagraph;
        final need = p.getMaxIntrinsicHeight(p.size.width);
        expect(p.size.height, greaterThanOrEqualTo(need - 0.5), reason: '$where: a label is cut short (${p.text.toPlainText()})');
        final r = p.localToGlobal(Offset.zero) & p.size;
        expect(r.top >= chipRect.top - 0.5 && r.bottom <= chipRect.bottom + 0.5, isTrue, reason: '$where: a label sticks out of its chip (${p.text.toPlainText()})');
        n++;
      }
    }
    expect(n, greaterThan(0), reason: where);
  }

  group('item 14: chip rows at 200 % text', () {
    testWidgets('Progress: the lift chips and the lift chart chips are whole', (tester) async {
      phone(tester);
      final s = await app(tester);
      await tester.pumpWidget(host(s, () => ProgressScreen(s: s), scale: 2));
      await settle(tester);
      expect(tester.takeException(), isNull);
      chipsWhole(tester, 'Progress');
      // the chart's share button keeps a full 48 dp tap area (below the At a glance tiles: scroll to it)
      final share = await toShare(tester);
      expect(tester.takeException(), isNull);
      chipsWhole(tester, 'Progress lift chart');
      expect(share, findsOneWidget);
      expect(tester.getSize(share).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(share).width, greaterThanOrEqualTo(48));
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets('Progress at normal text: the share button is 48 dp and the lift row keeps 44', (tester) async {
      phone(tester);
      final s = await app(tester);
      await tester.pumpWidget(host(s, () => ProgressScreen(s: s)));
      await settle(tester);
      final share = await toShare(tester);
      expect(tester.getSize(share).height, greaterThanOrEqualTo(48));
      final ids = (await tester.runAsync(s.repo.loggedExercises))!;
      final liftChip = find.widgetWithText(ChoiceChip, lib.byId(ids.first)!.name).first;
      await tester.scrollUntilVisible(find.byKey(const ValueKey('liftChips')), -300, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      await settle(tester);
      expect(tester.getSize(liftChip).height, 44);
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets('Reports: the month chips are whole', (tester) async {
      phone(tester);
      final s = await app(tester);
      await tester.pumpWidget(host(s, () => ReportsScreen(s: s), scale: 2));
      await settle(tester);
      await tester.tap(find.widgetWithText(Tab, 'Month'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.byType(ChoiceChip), findsWidgets);
      chipsWhole(tester, 'Reports month');
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets('Exercise picker: the muscle and equipment filters are whole', (tester) async {
      phone(tester);
      final s = await app(tester);
      await tester.pumpWidget(host(s, () => ExercisePicker(s: s), scale: 2));
      await settle(tester);
      expect(tester.takeException(), isNull);
      chipsWhole(tester, 'picker');
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });
  });

  group('item 15', () {
    testWidgets('throwing a workout away or deleting one removes its flags, pause and catch-up rows, no one else\'s', (tester) async {
      final s = await app(tester);
      await tester.runAsync(() async {
        final keep = (await s.repo.db.query('session')).first['id'] as String;
        await s.repo.kvSet('other:row', '{}');
        for (final p in ['flags:', 'pause:', 'catchup:']) {
          await s.repo.kvSet('$p$keep', '{}');
        }
        // throw away a running workout
        await s.startWorkout();
        final a = s.session!.id;
        for (final p in ['flags:', 'pause:', 'catchup:']) {
          await s.repo.kvSet('$p$a', '{}');
        }
        await s.throwAwayWorkout();
        for (final p in ['flags:', 'pause:', 'catchup:']) {
          expect(await s.repo.kvGet('$p$a'), isNull, reason: '$p of the thrown-away workout');
          expect(await s.repo.kvGet('$p$keep'), '{}', reason: '$p of the other workout stays');
        }
        // delete a finished one (History's Delete)
        await s.repo.deleteSession(keep);
        for (final p in ['flags:', 'pause:', 'catchup:']) {
          expect(await s.repo.kvGet('$p$keep'), isNull, reason: '$p of the deleted workout');
        }
        expect(await s.repo.kvGet('other:row'), '{}', reason: 'other kv rows stay');
      });
    });

    testWidgets('one best-max: the best estimated max of the counted sets', (tester) async {
      final s = await app(tester);
      await tester.runAsync(() async {
        for (final id in await s.repo.loggedExercises()) {
          final kg = (await s.repo.setsOf(id)).single.kg;
          await s.repo.logSet((await s.repo.db.query('session')).first['id'] as String, id, kg - 10, 3); // lighter: not the best
          expect(await s.repo.bestMax(id), closeTo(e1rm(kg, 8), 1e-9));
        }
        expect(await s.repo.bestMax('no_such_lift'), 0);
      });
    });

    testWidgets('Progress reads the lift list once per history change, not on every chip tap', (tester) async {
      phone(tester);
      final s = await app(tester);
      await tester.pumpWidget(host(s, () => ProgressScreen(s: s)));
      await settle(tester);
      final ids = (await tester.runAsync(s.repo.loggedExercises))!;
      expect(ids.length, 2);
      final second = lib.byId(ids.last)!.name;
      final before = Repo.loggedExercisesCalls;
      await tester.tap(find.widgetWithText(ChoiceChip, second).first);
      await settle(tester);
      expect(Repo.loggedExercisesCalls, before, reason: 'a chip tap does not read the list again');
      await tester.runAsync(() => s.historyChanged(const []));
      await settle(tester);
      expect(Repo.loggedExercisesCalls, greaterThan(before), reason: 'a history change does');
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets('the lift chart shows a workout added after it was opened', (tester) async {
      phone(tester);
      final s = await app(tester);
      final e = lib.byId((await tester.runAsync(s.repo.loggedExercises))!.first)!;
      await tester.pumpWidget(host(s, () => SingleChildScrollView(child: LiftChart(key: const ValueKey('c'), s: s, e: e))));
      await settle(tester);
      expect(find.textContaining('Tap a point for that workout'), findsNothing, reason: 'one workout, one point');
      await tester.runAsync(() async {
        final ses = await s.repo.startSession(s.plan!, 0, s.plan!.days.first);
        await s.repo.logSet(ses.id, e.id, 65, 8);
        await s.repo.db.update('session', {'finished': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [ses.id]);
        await s.historyChanged([e.id]);
      });
      await settle(tester);
      expect(find.textContaining('Tap a point for that workout'), findsOneWidget, reason: 'the chart loaded the second workout');
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });
  });
}
