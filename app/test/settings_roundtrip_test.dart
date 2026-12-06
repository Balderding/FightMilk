import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/ai/ai.dart';
import 'package:workout/ui/app_state.dart';

/// #8 (MCP 12-02): Settings is written by hand in four places (the fields, copyWith, toJson,
/// fromJson). Forget one and a setting is lost without a word. This test fails if that happens.
/// Added a setting? Put it in copyWith, toJson and fromJson, and give it an odd value below.
void main() {
  // every field away from its default
  const odd = Settings(
    aiOn: true,
    ai: AiConfig(kind: AiKind.local, model: 'my-model', baseUrl: 'http://192.168.1.20:8081'),
    preview: false,
    autoPacks: true,
    keepAwake: false,
    rest: 135,
    steps: {'barbell_kg': 1.25},
    chatProject: true,
    smartRest: false,
    sound: 'simple',
    remindDays: [2, 4, 6],
    remindAt: 7 * 60 + 15,
    autoUpdate: true,
    aiAuto: true,
    hideRecents: true,
    warmups: false,
    restOff: true,
    checkin: true,
    effortChips: true,
    simple: true,
    deloadEvery: 6,
    formula: 'brzycki',
    effortDrives: false,
    dropPct: 15,
    missesToDrop: 3,
    plateSteps: false,
    progSpeed: 'fast',
    climb: true,
    tips: false,
    chartSmooth: true,
    chartDots: false,
    badges: false,
    weighAt: 6 * 60 + 45,
    leftHanded: true,
    dimRest: false,
    buzz: false,
    strongBuzz: false,
    speak: true,
    kbHidden: true,
    method: 'waves',
    methodPct: 82,
    askWeight: false,
    openWorkout: false,
    weightLow: false,
    doneTarget: false,
    actionRow: false,
    catchUp: false,
    beenAWhile: true,
    muscleFeedback: true,
    blockReview: false,
    bodyUnit: 'st',
    lenUnit: 'in',
    effortRamp: true,
    setNudge: true,
    maxDeload: true,
    theme: 'contrast',
    twoPane: false,
    workoutNotice: false,
    fewestPlates: true,
    rirCheck: true,
    repsLeftRow: false,
    mealsOn: true,
    mealsOffered: true,
    mealHide: true,
    mealPhotoModel: 'claude-haiku-5-5',
    mealActivity: 'moderate',
    mealGoal: 'gain',
    mealRate: 25,
    mealStreak: false,
  );

  String enc(Object? v) => jsonEncode(v);

  // the field names, read from the class itself
  List<String> fields() {
    final src = File('lib/ui/app_state.dart').readAsStringSync();
    final start = src.indexOf('class Settings {');
    final end = src.indexOf('const Settings({', start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    return RegExp(r'^\s+final [\w<>?, ]+ (\w+);', multiLine: true).allMatches(src.substring(start, end)).map((m) => m.group(1)!).toList();
  }

  test('every field has a toJson key, and the odd values differ from the defaults in all of them', () {
    final f = fields();
    expect(f.length, greaterThan(30), reason: 'the field reader broke');
    final j = odd.toJson();
    final keys = {for (final k in j.keys) k.toLowerCase(): k};
    for (final name in f) {
      expect(keys.containsKey(name.toLowerCase()), isTrue, reason: 'Settings.$name is not in toJson');
    }
    expect(j.length, f.length, reason: 'toJson has a key that is no field');
    final d = const Settings().toJson();
    for (final k in j.keys) {
      expect(enc(j[k]), isNot(enc(d[k])), reason: '"$k": give it an odd value in this test');
    }
  });

  test('toJson -> fromJson gives every value back, with no problems named', () {
    final bad = <String>[];
    final back = Settings.fromJson(jsonDecode(jsonEncode(odd.toJson())) as Map<String, dynamic>, bad: bad);
    expect(bad, isEmpty);
    final a = odd.toJson(), b = back.toJson();
    expect(b.keys.toSet(), a.keys.toSet());
    for (final k in a.keys) {
      expect(enc(b[k]), enc(a[k]), reason: '"$k" is lost by fromJson');
    }
  });

  test('copyWith carries every field: the defaults changed one by one give the same settings', () {
    final s = const Settings().copyWith(
      aiOn: odd.aiOn, ai: odd.ai, preview: odd.preview, autoPacks: odd.autoPacks, keepAwake: odd.keepAwake, rest: odd.rest, steps: odd.steps,
      chatProject: odd.chatProject, smartRest: odd.smartRest, sound: odd.sound, remindDays: odd.remindDays, remindAt: odd.remindAt, autoUpdate: odd.autoUpdate,
      aiAuto: odd.aiAuto, hideRecents: odd.hideRecents, warmups: odd.warmups, restOff: odd.restOff, checkin: odd.checkin, effortChips: odd.effortChips,
      simple: odd.simple, deloadEvery: odd.deloadEvery, formula: odd.formula, effortDrives: odd.effortDrives, dropPct: odd.dropPct, missesToDrop: odd.missesToDrop,
      plateSteps: odd.plateSteps, progSpeed: odd.progSpeed, climb: odd.climb, tips: odd.tips, chartSmooth: odd.chartSmooth, chartDots: odd.chartDots, badges: odd.badges, weighAt: odd.weighAt,
      leftHanded: odd.leftHanded, dimRest: odd.dimRest, buzz: odd.buzz, strongBuzz: odd.strongBuzz, speak: odd.speak, kbHidden: odd.kbHidden, method: odd.method, methodPct: odd.methodPct,
      askWeight: odd.askWeight, openWorkout: odd.openWorkout, weightLow: odd.weightLow, doneTarget: odd.doneTarget, actionRow: odd.actionRow, catchUp: odd.catchUp, beenAWhile: odd.beenAWhile,
      muscleFeedback: odd.muscleFeedback, blockReview: odd.blockReview,
      bodyUnit: odd.bodyUnit, lenUnit: odd.lenUnit,
      effortRamp: odd.effortRamp, setNudge: odd.setNudge, maxDeload: odd.maxDeload,
      theme: odd.theme, twoPane: odd.twoPane,
      workoutNotice: odd.workoutNotice,
      fewestPlates: odd.fewestPlates, rirCheck: odd.rirCheck,
      repsLeftRow: odd.repsLeftRow,
      mealsOn: odd.mealsOn, mealsOffered: odd.mealsOffered, mealHide: odd.mealHide, mealPhotoModel: odd.mealPhotoModel,
      mealActivity: odd.mealActivity, mealGoal: odd.mealGoal, mealRate: odd.mealRate, mealStreak: odd.mealStreak,
    );
    expect(enc(s.toJson()), enc(odd.toJson()));
  });

  test('copyWith with nothing keeps every field; planRest clears only the rest', () {
    expect(enc(odd.copyWith().toJson()), enc(odd.toJson()));
    final p = odd.copyWith(planRest: true).toJson();
    final o = odd.toJson();
    expect(p['rest'], isNull);
    for (final k in o.keys.where((k) => k != 'rest')) {
      expect(enc(p[k]), enc(o[k]), reason: k);
    }
  });

  test('copyWith changes only the field it is given', () {
    const d = Settings();
    final base = d.toJson();
    final one = <String, Settings>{
      'aiOn': d.copyWith(aiOn: true), 'sound': d.copyWith(sound: 'cute'), 'method': d.copyWith(method: 'pyramid'),
      'methodPct': d.copyWith(methodPct: 90), 'remindDays': d.copyWith(remindDays: [1]), 'steps': d.copyWith(steps: {'x': 2.0}),
      'checkIn': d.copyWith(checkin: true), 'weighAt': d.copyWith(weighAt: 300), 'kbHidden': d.copyWith(kbHidden: true),
    };
    one.forEach((key, s) {
      final j = s.toJson();
      for (final k in j.keys) {
        if (k == key) {
          expect(enc(j[k]), isNot(enc(base[k])), reason: key);
        } else {
          expect(enc(j[k]), enc(base[k]), reason: 'copyWith($key) changed $k');
        }
      }
    });
  });
}
