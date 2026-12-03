import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/main.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/widgets.dart';

/// The setup list (the body weight box has its own sideways Scrollable since batch D).
Finder downList() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

void main() {
  sqfliteFfiInit();

  testWidgets('first launch → setup → plan → Today → log a set', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);

    final dir = Directory.systemTemp.createTempSync('wt');
    late AppState s;
    await tester.runAsync(() async {
      final repo = await Repo.open('${dir.path}/w.db', factory: databaseFactoryFfiNoIsolate);
      s = await AppState.forTest(repo, PackStore(dir.path), Library.fromJsonString(File('assets/exercises.json').readAsStringSync()));
    });

    Future<void> settle() async {
      for (var i = 0; i < 24; i++) { // real time for the database; generous so a busy test run does not flake
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.pumpWidget(MaterialApp(theme: buildTheme(), home: Home(s: s)));
    await settle();
    expect(find.text("Let's set you up"), findsOneWidget);

    // research 2 #1 (batch D): "New to lifting?" is answered first; Make my plan waits for it
    await tester.tap(find.text('Up to 2 years'));
    await settle();
    await tester.scrollUntilVisible(find.text('Make my plan'), 300, scrollable: downList());
    await tester.tap(find.text('Make my plan'));
    await settle();
    expect(find.text('Start workout'), findsOneWidget);
    expect(find.text('Upper A'), findsOneWidget); // 4 days by default → upper/lower
    await tester.drag(downList(), const Offset(0, -400)); // the welcome card is longer since batch D
    await settle();
    expect(find.text('Swap'), findsWidgets);

    await tester.tap(find.text('Start workout'));
    await settle();
    // first time with this barbell lift on a new install: the empty bar is filled in (research 2 #3,
    // batch D); no pop-up, and another weight is picked from a grid
    expect(find.textContaining('Start with the empty bar'), findsWidgets);
    expect(find.text('Done set'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining("let's start the workout"), findsOneWidget); // the coach greets
    // the filled-in weight is changed from the weight card's grid (batch D: no "Pick weight" here)
    await tester.tap(find.byKey(const Key('changeWeight')));
    await settle();
    await tester.tap(find.text('135'));
    await settle();
    await tester.dragUntilVisible(find.text('135'), downList(), const Offset(0, -150)); // the stepper, below the exercise's card
    await settle();
    expect(find.text('135'), findsOneWidget);
    await tester.tap(find.text('+10'));
    await settle();
    expect(find.text('145'), findsOneWidget);
    await tester.tap(find.text('−10'));
    await settle();

    await tester.tap(find.text('Done set'));
    await settle();
    await tester.drag(downList(), const Offset(0, 600)); // back to the top, where the coach line is
    await settle();
    // the coach line moves on to resting, and the shared rest timer is running
    expect(find.textContaining('Rest up'), findsOneWidget);
    expect(s.restLeft, isNotNull);
    expect(s.restLeft!.inSeconds, greaterThan(0));
    // smart rest: heavy compound main lift -> long rest
    expect(s.restLeft!.inSeconds, greaterThan(100));
    // no pop-up after a plain set; Undo waits in the bottom bar
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byTooltip('Undo last set'), findsOneWidget);
    await tester.dragUntilVisible(find.text('✓'), downList(), const Offset(0, -200)); // the set rows, further down
    await settle();
    expect(find.text('✓'), findsOneWidget);

    await tester.runAsync(() async {
      final sets = await s.repo.setsFor(s.session!.id);
      expect(sets.length, 1);
    });

    // leave the screen so its timers stop
    await tester.pageBack();
    await settle();
    await tester.pumpWidget(const SizedBox());
    await settle();
    await tester.runAsync(() => s.repo.close());
  });

  testWidgets('setup in three answers: a gym template becomes your first gym', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('wt2');
    late AppState s;
    await tester.runAsync(() async {
      final repo = await Repo.open('${dir.path}/w.db', factory: databaseFactoryFfiNoIsolate);
      s = await AppState.forTest(repo, PackStore(dir.path), Library.fromJsonString(File('assets/exercises.json').readAsStringSync()));
    });
    Future<void> settle() async {
      for (var i = 0; i < 24; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await tester.pumpWidget(MaterialApp(theme: buildTheme(), home: Home(s: s)));
    await settle();
    expect(find.text('Goal'), findsNothing, reason: 'goal, time, joints and split wait under More choices');
    // research 2 #1 (batch D): "New to lifting?" is answered first; Make my plan waits for it
    await tester.tap(find.text('Up to 2 years'));
    await settle();
    await tester.scrollUntilVisible(find.text('Planet Fitness'), 200, scrollable: downList()); // batch D: the first questions sit above it
    await tester.tap(find.text('Planet Fitness'));
    await settle();
    expect(find.text('Your gym has'), findsNothing, reason: 'the template says what the gym has');
    await tester.scrollUntilVisible(find.text('Make my plan'), 300, scrollable: downList());
    await tester.tap(find.text('Make my plan'));
    await settle();
    expect(s.gyms.length, 1);
    expect(s.activeGym!.name, 'Planet Fitness');
    expect(find.text('Start workout'), findsOneWidget);
    expect(find.text("What's here"), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await settle();
    expect(find.text("What's here"), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await settle();
    await tester.runAsync(() => s.repo.close());
  });
}
