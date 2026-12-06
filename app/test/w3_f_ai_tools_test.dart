import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/grammar.dart';
import 'package:workout/ai/log_ask.dart';
import 'package:workout/ai/meet_tools.dart';
import 'package:workout/ai/tools.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/meet_day.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/rir_check.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/effort_card.dart';
import 'package:workout/ui/rir_check_ui.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 F: AI tools for the two new settings, Meet Day tools for the AI, Progress → Effort.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.powerlifting, days: 3, minutes: 75, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('w3f'));

  Future<AppState> app() async {
    final r = await Repo.open('${dir.path}/t.db', factory: databaseFactoryFfi);
    final s = await AppState.forTest(r, PackStore(dir.path), lib);
    await s.saveProfile(profile);
    await s.makeBuiltInPlan();
    return s;
  }

  /// A small GBNF check: every line is "name ::= ...", brackets balance, and every rule a line
  /// uses is defined.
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
      // take out quoted strings (with escapes), character classes and repeat counts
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

  group('settings tools (F1)', () {
    test('fewest_plates and rir_check: on, off, undo; the AI setup stays out of reach', () async {
      final s = await app();
      expect(s.settings.fewestPlates, isFalse);
      expect(s.settings.rirCheck, isFalse);
      final r = parseToolReply('SAY: Done.\nDO: setting fewest_plates on\nDO: setting rir_check on', s);
      expect(r.errors, isEmpty);
      expect(r.actions.map((a) => a.says), ['Fewest plate changes in warm-ups: on', '"How honest is your reps left?" check: on']);
      await s.runActions('plates and rir', r.actions);
      expect(s.settings.fewestPlates, isTrue);
      expect(s.settings.rirCheck, isTrue);
      await s.undoChange(0);
      expect(s.settings.fewestPlates, isFalse);
      expect(s.settings.rirCheck, isFalse);
      expect(parseToolReply('DO: setting rir_check maybe', s).errors.single, contains('say on or off'));
      expect(parseToolReply('DO: setting api_key abc', s).errors.single, contains('cannot change its own setup'));
      await s.repo.close();
    });

    test('the on-phone grammar still parses, has the new words, and every helped tool is in it', () async {
      final s = await app();
      final g = toolGrammar(s.lib, s.profile!, s.plan!.days.length);
      grammarParses(g);
      grammarParses(toolGrammar(s.lib, s.profile!, s.plan!.days.length, mustAct: true));
      expect(g, contains('"fewest_plates " onoff'));
      expect(g, contains('"rir_check " onoff'));
      expect(g, contains('"weight_card " onoff'), reason: 'the old settings are still there');
      expect(g, contains('| goal | meet) "'));
      expect(g, contains('meet ::= "meet record "'));
      final help = toolHelp(s.lib);
      expect(help, contains('DO: setting fewest_plates on|off'));
      expect(help, contains('DO: setting rir_check on|off'));
      expect(help, contains('ASK: meet_next'));
      final verbs = {for (final m in RegExp(r'^DO: ([a-z_]+)', multiLine: true).allMatches(help)) m[1]!};
      for (final v in verbs.difference({'plan'})) {
        expect(g.contains('"$v'), isTrue, reason: 'the on-phone model cannot call "$v"');
      }
      final settingWords = {for (final m in RegExp(r'^DO: setting ([a-z_]+)', multiLine: true).allMatches(help)) m[1]!};
      expect(settingWords, containsAll(['fewest_plates', 'rir_check']));
      await s.repo.close();
    });
  });

  group('Meet Day tools (F3)', () {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    Future<void> setMeet(AppState s, DateTime date, {MeetDay? d}) async {
      await s.repo.kvSet('meet', jsonEncode({'date': date.millisecondsSinceEpoch}));
      if (d != null) await s.repo.kvSet('meet_day', jsonEncode(d.toJson()));
    }

    Future<MeetDay> saved(AppState s) async => MeetDay.fromJson(jsonDecode((await s.repo.kvGet('meet_day'))!))!;
    final fresh = MeetDay.fresh({'back_squat': 200, 'bench_press': 140, 'deadlift': 240});

    test('running only with a saved day and the meet today (or a day either side)', () {
      expect(meetDayRunning(null, today, now), isFalse);
      expect(meetDayRunning(fresh, null, now), isTrue);
      expect(meetDayRunning(fresh, today.add(const Duration(days: 1)), now), isTrue);
      expect(meetDayRunning(fresh, today.add(const Duration(days: 3)), now), isFalse);
      expect(meetDayRunning(fresh, today.subtract(const Duration(days: 30)), now), isFalse, reason: 'an old meet');
      expect(meetDayRunning(MeetDay.fresh(const {}), null, now), isFalse, reason: 'no attempts');
    });

    test('record: refused when not running; then recorded with Ask first / Auto rules and Undo', () async {
      final s = await app();
      await warmMeetTools(s);
      final no = parseToolReply('DO: meet record squat 1 good', s);
      expect(no.actions, isEmpty);
      expect(no.errors.single, contains('Meet Day mode is not running'));

      await setMeet(s, today, d: fresh);
      await warmMeetTools(s);
      expect(parseToolReply('DO: meet record squat 2 good', s).errors.single, contains('record the Squat opener first'));
      expect(parseToolReply('DO: meet record curl 1 good', s).errors.single, contains('squat, bench or deadlift'));
      expect(parseToolReply('DO: meet record squat 4 good', s).errors.single, contains('1, 2 or 3'));
      expect(parseToolReply('DO: meet record squat 1 meh', s).errors.single, contains('easy, good, slow or miss'));

      await warmMeetTools(s);
      // two attempts in one reply: both kept and done in order (easy opener: a bigger 2nd)
      final r = parseToolReply('SAY: Nice.\nDO: meet record squat 1 easy\nDO: meet record squat 2 good', s);
      expect(r.errors, isEmpty);
      expect(r.actions.every((a) => a.meet), isTrue);
      expect(r.actions.first.says, 'Meet Day Squat opener (180 kg): Good, easy; 2nd attempt now 192.5 kg');
      expect(r.actions.last.says, startsWith('Meet Day Squat 2nd attempt (192.5 kg): Good'));
      await s.runActions('squat went well', r.actions);
      var d = await saved(s);
      expect(d.attempt('back_squat', 1)!.result, AttemptResult.easy);
      expect(d.attempt('back_squat', 2)!.result, AttemptResult.good);
      expect(d.attempt('back_squat', 2)!.kg, 192.5);

      // a later AI change that does not touch the meet: its Undo leaves the meet alone,
      // even attempts recorded by hand since
      await s.runActions('rest', parseToolReply('DO: setting rest 150', s).actions);
      await s.repo.kvSet('meet_day', jsonEncode(d.record('back_squat', 3, AttemptResult.good).toJson()));
      await s.undoChange(0);
      expect(s.settings.rest, isNot(150));
      expect((await saved(s)).attempt('back_squat', 3)!.result, AttemptResult.good, reason: 'kept: not part of that change');

      // Undo of the meet change puts the day back to before it (nothing deleted)
      await s.undoChange(1);
      d = await saved(s);
      expect(d.attempt('back_squat', 1)!.result, isNull);
      expect(d.attempt('back_squat', 2)!.kg, 190);
      await s.repo.close();
    });

    test('record when the day changed since: the change reads the day again and says no', () async {
      final s = await app();
      await setMeet(s, today, d: fresh);
      await warmMeetTools(s);
      final r = parseToolReply('DO: meet record bench 1 good', s);
      expect(r.errors, isEmpty);
      await s.repo.kvSet('meet_day', jsonEncode(fresh.record('bench_press', 1, AttemptResult.miss).toJson())); // done by hand meanwhile
      await expectLater(s.runActions('bench', r.actions), throwsA(isA<StateError>()));
      expect((await saved(s)).attempt('bench_press', 1)!.result, AttemptResult.miss, reason: 'the hand result stays');
      await s.repo.close();
    });

    test('look-ups: ASK lines and everyday words, read only', () async {
      final s = await app();
      await setMeet(s, today, d: fresh);
      final before = await s.repo.kvGet('meet_day');
      final at = DateTime(today.year, today.month, today.day, 8);
      final (rest, looks) = await runAskLines(s, 'SAY: Here.\nASK: meet_next\nASK: meet_warmups bench\nASK: meet_day', now: at);
      expect(rest.trim(), 'SAY: Here.');
      expect(looks.length, 3);
      expect(looks.every((l) => l.meet), isTrue);
      expect(looks[0].text, startsWith('Next: Squat opener, 180 kg'));
      expect(looks[0].text, contains('at about 10:00'));
      expect(looks[1].text, startsWith('Bench warm-ups to the opener (125 kg at about'));
      expect(looks[1].text, contains('20 kg × 5'));
      expect(looks[2].text, contains('Flights: Squat 10:00'));
      expect(await s.repo.kvGet('meet_day'), before, reason: 'look-ups change nothing');

      expect(parseMeetQuestion('What is my next attempt?')!.$1, MeetLook.next);
      expect(parseMeetQuestion('warm-up times for bench at the meet'), (MeetLook.warmups, 'bench_press'));
      expect(parseMeetQuestion('Open meet day'), (MeetLook.day, null));
      expect(parseMeetQuestion('my squat opener was easy, record it'), isNull, reason: 'a change, for the AI');
      expect(parseMeetQuestion('When did I last squat 140?'), isNull);
      expect(parseMeetQuestion('how do I warm up for squats?'), isNull, reason: 'not about a meet');
      final a = await answerLogQuestion(s, 'what is my next attempt', now: at);
      expect(a!.text, startsWith('Next: Squat opener'));
      expect(a.meet, isTrue);
      await s.repo.close();
    });
  });

  group('Progress → Effort (F2)', () {
    test('plain lines per upper and lower body', () {
      final l = [
        RirCheck(DateTime(2026, 6, 1), 'db_curl', 'upper', 1, 4),
        RirCheck(DateTime(2026, 7, 1), 'db_curl', 'upper', 2, 5),
        RirCheck(DateTime(2026, 7, 2), 'leg_extension', 'lower', 2, 3),
      ];
      expect(rirEffortLine(l, 'upper'), 'You stop about 3 reps early on upper-body lifts.');
      expect(rirEffortLine(l, 'lower'), 'Your "reps left" is about right on lower-body lifts (within a rep).');
      expect(rirEffortLine([RirCheck(DateTime(2026, 7, 2), 'leg_extension', 'lower', 4, 1)], 'lower'), 'You have about 3 fewer reps left than you think on lower-body lifts.');
      expect(rirEffortLine(l.where((x) => x.kind == 'lower').toList(), 'upper'), isNull, reason: 'no upper check: no upper line');
    });

    testWidgets('the card shows only after a check', (t) async {
      final dir = Directory.systemTemp.createTempSync('w3f2');
      late AppState s;
      await t.runAsync(() async {
        s = await AppState.forTest(await Repo.open('${dir.path}/r.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        await s.saveProfile(profile);
      });
      Future<void> show() async {
        await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListView(children: [EffortCard(key: UniqueKey(), s: s)]))));
        for (var i = 0; i < 5; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump();
        }
      }

      await show();
      expect(find.byKey(const Key('effortCard')), findsNothing);
      await t.runAsync(() => addRirCheck(s, RirCheck(DateTime.now(), 'db_curl', 'upper', 1, 4)));
      await show();
      expect(find.byKey(const Key('effortCard')), findsOneWidget);
      expect(find.text('You stop about 3 reps early on upper-body lifts.'), findsOneWidget);
      expect(find.byKey(const Key('effort-lower')), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.repo.close());
    });
  });
}
