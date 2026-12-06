import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:math' as math;

import '../domain/cues.dart' show restOverCue;
import 'dart:io' show Directory, File;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:path/path.dart' as p;
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../ai/ai.dart';
import '../ai/grammar.dart';
import '../ai/plan_json.dart';
import '../ai/prompt.dart';
import '../ai/tools.dart';
import '../data/recovery.dart';
import '../data/repo.dart';
import '../domain/exercise.dart';
import '../domain/explain.dart';
import '../domain/gym.dart';
import '../domain/plates.dart';
import '../domain/methods.dart';
import '../domain/muscle_review.dart';
import '../domain/progression.dart';
import '../domain/library.dart';
import '../domain/cardio.dart' show cardioItem;
import '../domain/plan.dart';
import '../domain/programs.dart';
import '../domain/program.dart';
import '../domain/training_logic.dart';
import '../domain/plan_maker.dart';
import '../data/export.dart' show ExportKind;
import '../domain/body.dart';
import '../domain/reports.dart';
import '../domain/stats.dart';
import '../domain/units.dart';
import '../domain/volume.dart';
import '../llm/model_store.dart';
import '../llm/native.dart';
import '../net/guarded_client.dart';
import '../packs/pack.dart';
import '../services/notify.dart';
import '../services/secrets.dart';
import '../services/sounds.dart';
import '../services/voice.dart';
import '../update/updater.dart';
import 'theme.dart' show themeNames, useTheme;
import 'widgets.dart' show leftHandedLayout, keyboardHidden;
import 'ex_photos.dart' show ExPhotos;
import '../data/import_store.dart';
import '../data/auto_backup.dart';
import '../data/webdav.dart';
import '../data/backup.dart' show BackupError, exportBackup, lockBackup;
import '../data/past_workouts.dart';

class Settings {
  final bool aiOn;
  final AiConfig ai;
  final bool preview; // show what's sent before every AI request
  final bool autoPacks; // check GitHub for icons when the app starts
  final bool keepAwake; // screen stays on during a workout
  final int? rest; // rest between sets in seconds; null = each exercise's own rest from the plan
  final Map<String, double> steps; // "barbell_lb" -> 2.5 : the user's own smallest weight steps
  final bool chatProject; // the instructions are saved in a Claude Project: hand-offs send only the request
  final bool smartRest; // rest worked out from how hard the set was (default)
  final String sound; // reward sounds: 'cute' (uwu), 'simple', 'off'
  final List<int> remindDays; // weekdays 1-7 (Monday = 1) to get a "time to train" reminder
  final int remindAt; // minutes after midnight
  final bool autoUpdate; // check GitHub for a new app version when the app opens
  final bool restOff; // no rest timer at all
  final bool checkin; // 'How do you feel?' before a workout (off unless turned on)
  final bool effortChips; // 'How was that set?' chips while resting (off unless turned on)
  final bool simple; // Simple mode: the advanced tools are hidden
  final int deloadEvery; // weeks; 0 = only when you ask or the app suggests
  final String formula; // 1RM: 'epley' | 'brzycki'
  final bool effortDrives; // Easy/Hard taps change the next weight
  final int dropPct; // percent
  final int missesToDrop;
  final bool plateSteps; // #14: the barbell step comes from the active gym's own plates (unless set by hand)
  final String progSpeed; // 'slow' | 'steady' | 'fast': saved in step with [method] for older versions; the app reads speedOf(method) (bug 18)
  final bool climb; // F228: fewer extra sets early in a block, one more each week
  final bool tips; // F246: a tip of the day on Today
  final bool chartSmooth; // F267: smooth curves on charts
  final bool chartDots; // F267: a dot on every workout
  final bool badges; // F297/F298: badges and levels in Reports (quiet: no pop-ups)
  final bool dimRest; // F086: dark screen while resting; touches only wake it (pocket lock)
  final bool leftHanded; // F085: steppers and the workout buttons mirrored
  final int weighAt; // F303: morning weigh-in reminder, minutes after midnight; -1 = off
  final bool warmups; // warm-up rows worked out for the first big lift of each muscle
  final bool hideRecents; // blank thumbnail in recent apps, no screenshots
  final bool aiAuto; // Ask AI: true = the AI just makes the changes (undo stays), false = ask first
  final bool buzz; // a short buzz when a set is saved and when a rest ends (its own switch)
  final bool strongBuzz; // the rest end buzzes three long times at full strength (needs buzz); on by default since 12-03
  final String method; // default weight method (methods.dart)
  final int methodPct; // 'Fixed % of my max'
  final bool askWeight; // the weight card before each exercise
  final bool kbHidden; // keep typing hidden from the keyboard (no learning, no voice typing); off by default
  final bool speak; // F370: spoken cues in a workout, with the phone's own offline voice (off unless turned on)
  final bool openWorkout; // #17: a workout left running opens straight away when the app starts (on by default)
  final bool weightLow; // #4: today's weight card sits at the bottom, by the Done button (on by default)
  final bool doneTarget; // #7: the Done button and 'Rest over' show the set and its target (on by default)
  final bool actionRow; // #8: Swap, Skip and Note in a row above the Done button (on by default)
  final bool catchUp; // research 2 #4: Easy / Good / Hard once after a lift's last set in its first 3 workouts (on by default)
  final bool beenAWhile; // research 3 #5: one quiet "been a while" notification 10 days after the last workout (off by default)
  final bool muscleFeedback; // B10: one skippable per-muscle feedback screen after a workout sets next week's sets (off by default)
  final bool blockReview; // B12: a note when a block ends, pointing to Plan → Block review (on by default)
  final String bodyUnit; // A4 (wave 2): body weight in 'kg' | 'lb' | 'st'; '' = the same as the weights
  final String lenUnit; // A4 (wave 2): body sizes and height in 'cm' | 'in'; '' = cm with kg, inches with lb
  final bool effortRamp; // wave 2 B7: reps-left targets that get harder through each block, ~3 down to 0-1 (off by default)
  final bool setNudge; // wave 2 B8: the next set moves a step up after an easy set or one past the range, and down after a too-hard one (off by default)
  final bool maxDeload; // wave 2 B11: a lighter week for one lift when its estimated max falls two workouts in a row (off by default)
  final String theme; // C15: 'dark' (default) | 'light' | 'contrast' (Settings → Display)
  final bool twoPane; // C19: a second page beside the first on wide screens (on by default)
  final bool workoutNotice; // wave 2 C22: a quiet notification with the set and its target while a workout runs and the app is away (on by default)
  final bool fewestPlates; // wave 3 D3: warm-up weights bend a little so plates are only added on the way up (off by default)
  final bool rirCheck; // wave 3 D4: "how honest is your RIR?" check every 4 weeks on a safe machine, cable or dumbbell lift (off by default)
  final bool repsLeftRow; // wave 3 C (UX 2): after a set with a reps-left target, one tap for the reps left in the bottom bar (on by default)
  // Meal Plan (0.14.0). Off by default (nutrition safety); an existing install is offered it once.
  final bool mealsOn; // the Meal Plan section (Food today card, food History, food charts)
  final bool mealsOffered; // the one "New: Meal Plan, turn on?" card was answered (yes or no)
  final bool mealHide; // hide numbers: food is logged, kcal and macro numbers are not shown
  final String mealPhotoModel; // model for meal photos ('' = the feature default, see mealModelChoices)
  final String mealActivity; // LifeActivity name: life outside the gym
  final String mealGoal; // MealGoal name: lose / keep / gain
  final int mealRate; // goal rate in hundredths of a % of body weight a week (50 = 0.5 %); 0 = the default for the goal
  final bool mealStreak; // the quiet streak line (on by default, can be hidden)

  const Settings({
    this.aiOn = false,
    this.ai = const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5'),
    this.preview = true,
    this.autoPacks = false,
    this.keepAwake = true,
    this.rest,
    this.steps = const {},
    this.chatProject = false,
    this.smartRest = true,
    this.sound = 'off', // the user 12-03: sound off by default, the phone vibrates instead (a stored choice stays)
    this.remindDays = const [],
    this.remindAt = 17 * 60 + 30,
    this.autoUpdate = false,
    this.aiAuto = false,
    this.hideRecents = false,
    this.warmups = true,
    this.restOff = false,
    this.checkin = false,
    this.effortChips = false,
    this.simple = false,
    this.deloadEvery = 0,
    this.formula = 'epley',
    this.effortDrives = true,
    this.dropPct = 10,
    this.missesToDrop = 2,
    this.plateSteps = true,
    this.progSpeed = 'steady',
    this.climb = false,
    this.tips = true,
    this.chartSmooth = false,
    this.chartDots = true,
    this.badges = true,
    this.weighAt = -1,
    this.leftHanded = false,
    this.dimRest = true, // 0.9.9 bug 9: the screen stays on by default, so the pocket lock is on too (a stored choice stays)
    this.buzz = true,
    this.strongBuzz = true, // with sound off by default the rest end needs a buzz you notice
    this.speak = false,
    this.kbHidden = false,
    this.method = 'double',
    this.methodPct = 75,
    this.askWeight = true,
    this.openWorkout = true,
    this.weightLow = true,
    this.doneTarget = true,
    this.actionRow = true,
    this.catchUp = true,
    this.beenAWhile = false,
    this.bodyUnit = '',
    this.lenUnit = '',
    this.muscleFeedback = false,
    this.blockReview = true,
    this.effortRamp = false,
    this.setNudge = false,
    this.maxDeload = false,
    this.theme = 'dark',
    this.twoPane = true,
    this.workoutNotice = true,
    this.fewestPlates = false,
    this.rirCheck = false,
    this.repsLeftRow = true,
    this.mealsOn = false,
    this.mealsOffered = false,
    this.mealHide = false,
    this.mealPhotoModel = '',
    this.mealActivity = 'sedentary',
    this.mealGoal = 'keep',
    this.mealRate = 0,
    this.mealStreak = true,
  });

  Settings copyWith({bool? aiOn, AiConfig? ai, bool? preview, bool? autoPacks, bool? keepAwake, int? rest, bool planRest = false, Map<String, double>? steps, bool? chatProject, bool? smartRest, String? sound, List<int>? remindDays, int? remindAt, bool? autoUpdate, bool? aiAuto, bool? hideRecents, bool? warmups, bool? restOff, bool? checkin, bool? effortChips, bool? simple, int? deloadEvery, String? formula, bool? effortDrives, int? dropPct, int? missesToDrop, bool? plateSteps, String? progSpeed, bool? climb, bool? tips, bool? chartSmooth, bool? chartDots, bool? badges, int? weighAt, bool? leftHanded, bool? dimRest, bool? buzz, bool? strongBuzz, bool? speak, bool? kbHidden, String? method, int? methodPct, bool? askWeight, bool? openWorkout, bool? weightLow, bool? doneTarget, bool? actionRow, bool? catchUp, bool? beenAWhile, String? bodyUnit, String? lenUnit, bool? muscleFeedback, bool? blockReview, bool? effortRamp, bool? setNudge, bool? maxDeload, String? theme, bool? twoPane, bool? workoutNotice, bool? fewestPlates, bool? rirCheck, bool? repsLeftRow, bool? mealsOn, bool? mealsOffered, bool? mealHide, String? mealPhotoModel, String? mealActivity, String? mealGoal, int? mealRate, bool? mealStreak}) => Settings(
        aiOn: aiOn ?? this.aiOn,
        ai: ai ?? this.ai,
        preview: preview ?? this.preview,
        autoPacks: autoPacks ?? this.autoPacks,
        keepAwake: keepAwake ?? this.keepAwake,
        rest: planRest ? null : (rest ?? this.rest),
        steps: steps ?? this.steps,
        chatProject: chatProject ?? this.chatProject,
        smartRest: smartRest ?? this.smartRest,
        sound: sound ?? this.sound,
        remindDays: remindDays ?? this.remindDays,
        remindAt: remindAt ?? this.remindAt,
        autoUpdate: autoUpdate ?? this.autoUpdate,
        aiAuto: aiAuto ?? this.aiAuto,
        hideRecents: hideRecents ?? this.hideRecents,
        warmups: warmups ?? this.warmups,
        restOff: restOff ?? this.restOff,
        checkin: checkin ?? this.checkin,
        effortChips: effortChips ?? this.effortChips,
        simple: simple ?? this.simple,
        deloadEvery: deloadEvery ?? this.deloadEvery,
        formula: formula ?? this.formula,
        effortDrives: effortDrives ?? this.effortDrives,
        dropPct: dropPct ?? this.dropPct,
        missesToDrop: missesToDrop ?? this.missesToDrop,
        plateSteps: plateSteps ?? this.plateSteps,
        progSpeed: progSpeed ?? this.progSpeed,
        climb: climb ?? this.climb,
        tips: tips ?? this.tips,
        chartSmooth: chartSmooth ?? this.chartSmooth,
        chartDots: chartDots ?? this.chartDots,
        badges: badges ?? this.badges,
        weighAt: weighAt ?? this.weighAt,
        leftHanded: leftHanded ?? this.leftHanded,
        dimRest: dimRest ?? this.dimRest,
        buzz: buzz ?? this.buzz,
        strongBuzz: strongBuzz ?? this.strongBuzz,
        speak: speak ?? this.speak,
        kbHidden: kbHidden ?? this.kbHidden,
        method: method ?? this.method,
        methodPct: methodPct ?? this.methodPct,
        askWeight: askWeight ?? this.askWeight,
        openWorkout: openWorkout ?? this.openWorkout,
        weightLow: weightLow ?? this.weightLow,
        doneTarget: doneTarget ?? this.doneTarget,
        actionRow: actionRow ?? this.actionRow,
        catchUp: catchUp ?? this.catchUp,
        beenAWhile: beenAWhile ?? this.beenAWhile,
        bodyUnit: bodyUnit ?? this.bodyUnit,
        lenUnit: lenUnit ?? this.lenUnit,
        muscleFeedback: muscleFeedback ?? this.muscleFeedback,
        blockReview: blockReview ?? this.blockReview,
        effortRamp: effortRamp ?? this.effortRamp,
        setNudge: setNudge ?? this.setNudge,
        maxDeload: maxDeload ?? this.maxDeload,
        theme: theme ?? this.theme,
        twoPane: twoPane ?? this.twoPane,
        workoutNotice: workoutNotice ?? this.workoutNotice,
        fewestPlates: fewestPlates ?? this.fewestPlates,
        rirCheck: rirCheck ?? this.rirCheck,
        repsLeftRow: repsLeftRow ?? this.repsLeftRow,
        mealsOn: mealsOn ?? this.mealsOn,
        mealsOffered: mealsOffered ?? this.mealsOffered,
        mealHide: mealHide ?? this.mealHide,
        mealPhotoModel: mealPhotoModel ?? this.mealPhotoModel,
        mealActivity: mealActivity ?? this.mealActivity,
        mealGoal: mealGoal ?? this.mealGoal,
        mealRate: mealRate ?? this.mealRate,
        mealStreak: mealStreak ?? this.mealStreak,
      );

  Map<String, dynamic> toJson() => {'aiOn': aiOn, 'ai': ai.toJson(), 'preview': preview, 'autoPacks': autoPacks, 'keepAwake': keepAwake, 'rest': rest, 'steps': steps, 'chatProject': chatProject, 'smartRest': smartRest, 'sound': sound, 'remindDays': remindDays, 'remindAt': remindAt, 'autoUpdate': autoUpdate, 'aiAuto': aiAuto, 'hideRecents': hideRecents, 'warmups': warmups, 'restOff': restOff, 'checkIn': checkin, 'effortChips': effortChips, 'simple': simple, 'deloadEvery': deloadEvery, 'formula': formula, 'effortDrives': effortDrives, 'dropPct': dropPct, 'missesToDrop': missesToDrop, 'plateSteps': plateSteps, 'progSpeed': progSpeed, 'climb': climb, 'tips': tips, 'chartSmooth': chartSmooth, 'chartDots': chartDots, 'badges': badges, 'weighAt': weighAt, 'leftHanded': leftHanded, 'dimRest': dimRest, 'buzz': buzz, 'strongBuzz': strongBuzz, 'speak': speak, 'kbHidden': kbHidden, 'method': method, 'methodPct': methodPct, 'askWeight': askWeight, 'openWorkout': openWorkout, 'weightLow': weightLow, 'doneTarget': doneTarget, 'actionRow': actionRow, 'catchUp': catchUp, 'beenAWhile': beenAWhile, 'bodyUnit': bodyUnit, 'lenUnit': lenUnit, 'muscleFeedback': muscleFeedback, 'blockReview': blockReview, 'effortRamp': effortRamp, 'setNudge': setNudge, 'maxDeload': maxDeload, 'theme': theme, 'twoPane': twoPane, 'workoutNotice': workoutNotice, 'fewestPlates': fewestPlates, 'rirCheck': rirCheck, 'repsLeftRow': repsLeftRow, 'mealsOn': mealsOn, 'mealsOffered': mealsOffered, 'mealHide': mealHide, 'mealPhotoModel': mealPhotoModel, 'mealActivity': mealActivity, 'mealGoal': mealGoal, 'mealRate': mealRate, 'mealStreak': mealStreak};

  /// Reads saved settings. A field that is missing, of the wrong type or not a known choice takes
  /// its default on its own (the other settings are kept); its name is added to [bad].
  factory Settings.fromJson(Map<String, dynamic> j, {List<String>? bad}) {
    const d = Settings();
    T get<T>(String k, T def) {
      final v = j[k];
      if (v == null) return def;
      if (v is T) return v;
      if (def is int && v is num && v == v.roundToDouble()) return v.toInt() as T; // 1095.0 from an edited file
      bad?.add(k);
      return def;
    }

    String pick(String k, String def, Iterable<String> ok) {
      final v = get<String>(k, def);
      if (ok.contains(v)) return v;
      bad?.add(k);
      return def;
    }

    int range(String k, int def, int lo, int hi) {
      final v = get<int>(k, def);
      if (v >= lo && v <= hi) return v;
      bad?.add(k);
      return def;
    }

    AiConfig ai = d.ai;
    if (j['ai'] != null) {
      try {
        ai = AiConfig.fromJson(j['ai'] as Map<String, dynamic>);
      } catch (_) {
        bad?.add('ai');
      }
    }
    final steps = <String, double>{};
    final sj = j['steps'];
    if (sj is Map) {
      for (final e in sj.entries) {
        if (e.key is String && e.value is num && (e.value as num) > 0) {
          steps[e.key as String] = (e.value as num).toDouble();
        } else {
          bad?.add('steps');
        }
      }
    } else if (sj != null) {
      bad?.add('steps');
    }
    final days = <int>[];
    final dj = j['remindDays'];
    if (dj is List) {
      for (final x in dj) {
        if (x is int && x >= 1 && x <= 7) {
          days.add(x);
        } else {
          bad?.add('remindDays');
        }
      }
    } else if (dj != null) {
      bad?.add('remindDays');
    }
    final speed = pick('progSpeed', d.progSpeed, const ['slow', 'steady', 'fast']);
    // before 0.9.5 the speed was the only choice: slow / steady / fast
    final oldWay = speed == 'slow' || speed == 'fast' ? speed : 'double';
    final rj = j['rest'];
    int? rest; // null (and a bad value): each exercise's own rest from the plan
    if (rj != null) {
      if (rj is num && rj == rj.roundToDouble() && rj >= 0 && rj <= 3600) {
        rest = rj.toInt();
      } else {
        bad?.add('rest');
      }
    }
    return Settings(
      aiOn: get('aiOn', d.aiOn),
      ai: ai,
      preview: get('preview', d.preview),
      autoPacks: get('autoPacks', d.autoPacks),
      keepAwake: get('keepAwake', d.keepAwake),
      rest: rest,
      steps: steps,
      chatProject: get('chatProject', d.chatProject),
      smartRest: get('smartRest', d.smartRest),
      sound: pick('sound', d.sound, const ['cute', 'simple', 'off']),
      remindDays: days,
      remindAt: range('remindAt', d.remindAt, 0, 24 * 60 - 1),
      autoUpdate: get('autoUpdate', d.autoUpdate),
      aiAuto: get('aiAuto', d.aiAuto),
      hideRecents: get('hideRecents', d.hideRecents),
      warmups: get('warmups', d.warmups),
      restOff: get('restOff', d.restOff),
      checkin: get('checkIn', d.checkin),
      effortChips: get('effortChips', d.effortChips),
      simple: get('simple', d.simple),
      deloadEvery: range('deloadEvery', d.deloadEvery, 0, 52),
      formula: pick('formula', d.formula, const ['epley', 'brzycki']),
      effortDrives: get('effortDrives', d.effortDrives),
      dropPct: range('dropPct', d.dropPct, 0, 50),
      missesToDrop: range('missesToDrop', d.missesToDrop, 1, 10),
      plateSteps: get('plateSteps', d.plateSteps),
      progSpeed: speed,
      climb: get('climb', d.climb),
      tips: get('tips', d.tips),
      chartSmooth: get('chartSmooth', d.chartSmooth),
      chartDots: get('chartDots', d.chartDots),
      badges: get('badges', d.badges),
      weighAt: range('weighAt', d.weighAt, -1, 24 * 60 - 1),
      leftHanded: get('leftHanded', d.leftHanded),
      dimRest: get('dimRest', d.dimRest),
      buzz: get('buzz', d.buzz),
      strongBuzz: get('strongBuzz', d.strongBuzz),
      speak: get('speak', d.speak),
      kbHidden: get('kbHidden', d.kbHidden),
      method: pick('method', oldWay, methodById.keys),
      methodPct: range('methodPct', d.methodPct, 50, 95),
      askWeight: get('askWeight', d.askWeight),
      openWorkout: get('openWorkout', d.openWorkout),
      weightLow: get('weightLow', d.weightLow),
      doneTarget: get('doneTarget', d.doneTarget),
      actionRow: get('actionRow', d.actionRow),
      catchUp: get('catchUp', d.catchUp),
      bodyUnit: pick('bodyUnit', d.bodyUnit, const ['', 'kg', 'lb', 'st']),
      lenUnit: pick('lenUnit', d.lenUnit, const ['', 'cm', 'in']),
      beenAWhile: get('beenAWhile', d.beenAWhile),
      muscleFeedback: get('muscleFeedback', d.muscleFeedback),
      blockReview: get('blockReview', d.blockReview),
      effortRamp: get('effortRamp', d.effortRamp),
      setNudge: get('setNudge', d.setNudge),
      maxDeload: get('maxDeload', d.maxDeload),
      theme: pick('theme', d.theme, themeNames.keys),
      twoPane: get('twoPane', d.twoPane),
      workoutNotice: get('workoutNotice', d.workoutNotice),
      fewestPlates: get('fewestPlates', d.fewestPlates),
      rirCheck: get('rirCheck', d.rirCheck),
      repsLeftRow: get('repsLeftRow', d.repsLeftRow),
      mealsOn: get('mealsOn', d.mealsOn),
      mealsOffered: get('mealsOffered', d.mealsOffered),
      mealHide: get('mealHide', d.mealHide),
      mealPhotoModel: get('mealPhotoModel', d.mealPhotoModel),
      mealActivity: pick('mealActivity', d.mealActivity, const ['sedentary', 'light', 'moderate']),
      mealGoal: pick('mealGoal', d.mealGoal, const ['lose', 'keep', 'gain']),
      mealRate: range('mealRate', d.mealRate, 0, 100),
      mealStreak: get('mealStreak', d.mealStreak),
    );
  }
}

/// The same weekdays, in any order.
bool sameDays(List<int> a, List<int> b) => a.toSet().length == b.toSet().length && a.toSet().containsAll(b);

/// What the screens show for one exercise today.
class Target {
  final double? kg; // null = no history yet; the user fills in the first set
  final int reps;
  final bool up; // weight (or reps) went up since last time
  final String? why; // a lighter target and why (deload, rough day, time off)
  final List<double?>? perSet; // programs: the weight of each planned set (null = you pick)
  final double? tm; // programs: the training max the % sets come from
  final String? reason; // F238: why this weight, from the last workout ("+2.5 kg: every set hit 8")
  const Target(this.kg, this.reps, this.up, {this.why, this.perSet, this.tm, this.reason});
}

/// A weak point and the exercise that works it (F209): lift -> point -> exercise ids, best first.
const weakPoints = <String, Map<String, List<String>>>{
  'bench_press': {'Off the chest': ['db_bench_press', 'deficit_push_up', 'cable_fly'], 'Lockout': ['close_grip_bench', 'jm_press', 'dips'], 'Shoulders give out': ['seated_db_press', 'face_pull']},
  'back_squat': {'Out of the hole': ['pause_squat', 'box_squat', 'front_squat'], 'Knees cave in': ['hip_abduction', 'db_split_squat'], 'Leaning forward': ['front_squat', 'good_morning']},
  'deadlift': {'Off the floor': ['deficit_deadlift', 'pendlay_row'], 'Lockout': ['rack_pull', 'hip_thrust'], 'Back rounds': ['romanian_deadlift', 'back_extension']},
  'overhead_press': {'Off the shoulders': ['seated_db_press', 'z_press'], 'Lockout': ['close_grip_bench', 'triceps_pushdown']},
};

/// A rough first weight from body weight (F199): fraction of body weight for someone new.
const _startRatio = {'back_squat': 0.5, 'front_squat': 0.4, 'bench_press': 0.4, 'deadlift': 0.6, 'overhead_press': 0.25, 'barbell_row': 0.35, 'leg_press': 0.9, 'hip_thrust': 0.5, 'romanian_deadlift': 0.4, 'lat_pulldown': 0.4, 'seated_cable_row': 0.4, 'machine_chest_press': 0.35};

/// An AI request ready to send: the exact texts and where they go.
enum AiTask { plan, today, ask, guide, tools }

class AiRequest {
  final String host;
  final String system;
  final String user;
  final AiTask task;
  final Map<String, dynamic>? schema;
  final String? grammar; // on-phone model: the output is locked to this
  const AiRequest(this.host, this.system, this.user, this.task, {this.schema, this.grammar});
  bool get wholePlan => task == AiTask.plan;
}

/// One message for a chat app: the instructions and the request together, plus how to reply.
/// With [project] the instructions already live in a Claude Project, so only the request goes.
String handoffText(AiRequest r, {bool project = false}) {
  final b = StringBuffer();
  if (!project) {
    b
      ..writeln(r.system.trim())
      ..writeln()
      ..writeln('---');
  }
  b.writeln(r.user.trim());
  if (r.task == AiTask.plan || r.task == AiTask.today) {
    b
      ..writeln()
      ..writeln(project
          ? 'Reply in the workout list format from the project instructions (PLAN: / DAY: lines) so I can paste it back into my app.'
          : 'Reply in the workout list format above (PLAN: / DAY: lines) so I can paste it back into my workout app.');
  }
  return b.toString();
}

class AppState extends ChangeNotifier {
  /// Goes up on every change told to the screens: Today's look-ups made in build are made again
  /// only after one (wave 3 B), not on every rebuild.
  int notifyEpoch = 0;

  // (no @override mark: this class has a field named override that hides the annotation)
  // ignore: annotate_overrides
  void notifyListeners() {
    notifyEpoch++;
    super.notifyListeners();
  }

  /// How many times [targetFor] ran (a test checks Today does no work under the workout screen).
  static int targetForCalls = 0;

  final Repo repo;
  final PackStore packs;
  final Library baseLib;
  final Secrets secrets;
  final Notifier notifier;
  final Sounds sounds = Sounds();
  final Speaker speaker = Speaker(); // F370: spoken cues (off unless turned on)
  final ModelStore models;
  double? modelProgress; // 0..1 while a model downloads
  String? modelNote; // last download message
  bool _stopDownload = false;
  Library lib;
  Profile? profile;
  Plan? plan;
  Session? session;
  Settings settings = const Settings();
  int? lastDay;
  PlanDay? override; // today-only swaps made before starting
  int? pickedDay; // "do a different day today"
  Map<String, LiftState> programLifts = {}; // program plans: the state of each lift with a rule
  List<String> programNotes = []; // what the last program workout changed (shown on Today once)
  int finishedOnPlan = 0;

  // ---------- rest timer ----------
  DateTime? restEnd;
  bool _background = false;

  Duration? get restLeft {
    if (restEnd == null) return null;
    final d = restEnd!.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  /// In the app: the screen counts down and beeps. Locked or in the background: a scheduled
  /// notification buzzes instead. Never both.
  /// How long ago the rest ran out (the timer counts up after zero), or null.
  Duration? get restOver {
    if (restEnd == null) return null;
    final d = DateTime.now().difference(restEnd!);
    return d.isNegative ? null : d;
  }

  /// Name of the next exercise, for the rest notice.
  String restNext = '';

  /// How long the running rest was when it started (the "30 seconds left" cue needs it).
  Duration restTotal = Duration.zero;

  /// Workout screens open now: they beep for the rest themselves (0.9.9 bug 2).
  int restScreens = 0;
  bool _restAlerted = false;

  /// Rest ends announced outside the workout screen (tests read it).
  int restAlertsElsewhere = 0;

  /// Called twice a second by the app's home (main.dart): with no workout screen open and the app
  /// in front, the end of a rest buzzes, sounds and speaks here, once. In the background the
  /// scheduled notification does it; on the workout screen its own ticker does.
  void restAlertTick() {
    final left = restLeft;
    if (left == null || left > Duration.zero) return;
    if (restScreens > 0 || _background) {
      _restAlerted = true; // already told there (or by the notification)
    } else if (!_restAlerted) {
      _restAlerted = true;
      restAlertsElsewhere++;
      restOverBuzz();
      sounds.play(Reward.restOver).ignore();
      cue(restOverCue(restNext));
      notifyListeners();
    }
    if ((restOver?.inMinutes ?? 0) >= 3 && restScreens == 0) stopRest(); // as the workout screen does
  }

  void startRest(Duration d) {
    if (settings.restOff) return;
    restEnd = DateTime.now().add(d);
    restTotal = d;
    _restAlerted = false;
    _saveRest();
    if (_background) {
      notifier.restDone(d, restAlert, _restPayload);
      notifier.restOngoing(restEnd!, restNext, _restPayload);
    }
    notifyListeners();
  }

  /// #5: what the rest notification's buttons need to change the rest without the app.
  Map<String, dynamic> get _restPayload => Notifier.restPayload(end: restEnd!, next: restNext, dir: packs.dir, session: session?.id, alert: restAlert);

  /// In the background (the rest notification buzzes then, not the workout screen).
  bool get inBackground => _background;

  /// #5: a +30 s or Skip rest pressed on the notification while the app was away: the change it
  /// left in [restCommandFile] is taken over (once; the file is then emptied, not deleted).
  Future<void> takeRestCommand() async {
    final f = File(p.join(packs.dir, restCommandFile));
    try {
      if (!f.existsSync()) return;
      final txt = await f.readAsString();
      if (txt.trim().isEmpty || txt.trim() == '{}') return;
      await f.writeAsString('{}');
      final c = jsonDecode(txt) as Map<String, dynamic>;
      if (session == null || c['session'] != session!.id) return;
      if (c['skip'] == true) {
        stopRest();
        return;
      }
      final end = (c['end'] as num?)?.toInt();
      if (end == null) return;
      final t = DateTime.fromMillisecondsSinceEpoch(end);
      if (DateTime.now().difference(t) >= const Duration(minutes: 3)) return; // long over: as a normal rest
      restEnd = t;
      restTotal += const Duration(seconds: 30); // the "30 seconds left" cue counts from it
      _restAlerted = !t.isAfter(DateTime.now());
      _saveRest();
      notifyListeners();
    } catch (_) {} // an unreadable note changes nothing
  }

  /// A short buzz (a set saved: 40 ms; a rest over: longer), only with its switch on. The phone's own
  /// vibrator, so it works even with Android's touch vibration turned off.
  final List<int> buzzLog = []; // tests: the buzzes asked for, by length

  void buzz([int ms = 40]) {
    if (!settings.buzz) return;
    if (buzzLog.length < 200) buzzLog.add(ms);
    _sys.invokeMethod('buzz', {'ms': ms}).catchError((_) => null);
  }

  /// The rest is over: a longer buzz, or with "Strong buzz" three long ones at full strength
  /// (improvement #1, for a loud gym). buzzLog gets 250, or 1500 for the strong one.
  static const strongPattern = [0, 500, 250, 500, 250, 500]; // off, on, off, on, ... in ms

  /// How the scheduled rest-end notification alerts: it follows the app's sound and vibrate
  /// switches (it used to play the system sound even with the app's sound off).
  RestAlert get restAlert => RestAlert(sound: settings.sound != 'off', vibrate: settings.buzz, strong: settings.strongBuzz);

  /// The 10-seconds-left warning: two short pulses (one 25 ms tap was hardly felt). buzzLog gets 120.
  static const tenPattern = [0, 60, 100, 60];

  void tenLeftBuzz() {
    if (!settings.buzz) return;
    if (buzzLog.length < 200) buzzLog.add(120);
    _sys.invokeMethod('buzzPattern', {'ms': tenPattern}).catchError((_) => null);
  }

  void restOverBuzz() {
    if (!settings.buzz) return;
    if (!settings.strongBuzz) return buzz(250);
    if (buzzLog.length < 200) buzzLog.add(1500);
    _sys.invokeMethod('buzzPattern', {'ms': strongPattern}).catchError((_) => null);
  }

  /// Says a cue when spoken cues are on and the app is on screen (F370).
  void cue(String text) {
    if (!settings.speak || _background) return;
    speaker.say(text).ignore();
  }

  // "Same as last time" (one tap fills every set of an exercise from last time): today's workout
  // only, kept here so it survives leaving the workout screen. Key: the plan slot, value: set -> numbers.
  String? _fillSession;
  final Map<String, Map<int, (double, int)>> _fills = {};

  Map<int, (double, int)> fillsFor(String slot) => session != null && _fillSession == session!.id ? (_fills[slot] ?? const {}) : const {};

  void setFills(String slot, Map<int, (double, int)> m) {
    if (session == null) return;
    if (_fillSession != session!.id) {
      _fills.clear();
      _fillSession = session!.id;
    }
    _fills[slot] = m;
    repo.kvSet('fills', jsonEncode({
      'session': session!.id,
      'slots': {for (final e in _fills.entries) e.key: {for (final f in e.value.entries) '${f.key}': [f.value.$1, f.value.$2]}},
    })).ignore();
  }

  // #4: the lifts whose "Today's weight" card was answered in the running workout; kept with the
  // workout, so a killed app does not ask again.
  String? _askedSession;
  final Set<String> _asked = {};

  bool askedWeight(String slot) => session != null && _askedSession == session!.id && _asked.contains(slot);

  void markAsked(String slot) {
    if (session == null) return;
    if (_askedSession != session!.id) {
      _asked.clear();
      _askedSession = session!.id;
    }
    if (!_asked.add(slot)) return;
    askedSaving = repo.kvSet('asked', jsonEncode({'session': session!.id, 'slots': _asked.toList()}));
  }

  Future<void>? askedSaving; // tests wait on it

  // wave 3 C (UX 7): the sets logged in the running workout that Undo can take back, newest last,
  // each with its plan slot. Kept here with the workout (and on disk), so Undo still works after
  // leaving the workout screen or a killed app, and goes back more than one step.
  String? _undoSession;
  final List<(String, String)> _undoSets = [];
  static const undoDepth = 10;

  /// The set Undo takes back now (its id and plan slot), or null.
  (String, String)? get lastUndo => session != null && _undoSession == session!.id && _undoSets.isNotEmpty ? _undoSets.last : null;

  void pushUndo(String setId, String slot) {
    if (session == null) return;
    if (_undoSession != session!.id) {
      _undoSets.clear();
      _undoSession = session!.id;
    }
    _undoSets.add((setId, slot));
    if (_undoSets.length > undoDepth) _undoSets.removeAt(0);
    _saveUndo();
  }

  /// A set deleted (by Undo or another way) is no longer one Undo can take back.
  void dropUndo(String setId) {
    final n = _undoSets.length;
    _undoSets.removeWhere((x) => x.$1 == setId);
    if (_undoSets.length != n) _saveUndo();
  }

  /// Only sets still in the workout ([ids]) stay on the Undo list.
  void keepUndo(Set<String> ids) {
    if (session == null || _undoSession != session!.id) return;
    final n = _undoSets.length;
    _undoSets.removeWhere((x) => !ids.contains(x.$1));
    if (_undoSets.length != n) _saveUndo();
  }

  Future<void>? undoSaving; // tests wait on it
  void _saveUndo() {
    undoSaving = repo.kvSet('undo', jsonEncode({'session': _undoSession, 'sets': [for (final x in _undoSets) [x.$1, x.$2]]}));
  }

  /// The running rest, kept so a workout survives Android closing the app (0.9.9 bug 7).
  Future<void>? restSaving; // tests wait on it
  void _saveRest() {
    final id = session?.id;
    final end = restEnd;
    restSaving = repo.kvSet('rest', id == null || end == null ? '{}' : jsonEncode({'session': id, 'end': end.millisecondsSinceEpoch, 'total': restTotal.inSeconds, 'next': restNext}));
  }

  /// The rest and the "Same as last time" fills of the workout still going, after a restart.
  Future<void> _restoreWorkoutState() async {
    final id = session?.id;
    if (id == null) return;
    try {
      final r = jsonDecode(await repo.kvGet('rest') ?? '{}') as Map<String, dynamic>;
      if (r['session'] == id && r['end'] is int) {
        final end = DateTime.fromMillisecondsSinceEpoch(r['end'] as int);
        if (DateTime.now().difference(end) < const Duration(minutes: 3)) { // "Rest over" lasts 3 min
          restEnd = end;
          restTotal = Duration(seconds: (r['total'] as int?) ?? 0);
          restNext = (r['next'] as String?) ?? '';
          _restAlerted = !end.isAfter(DateTime.now()); // ran out while closed: not announced again
        }
      }
    } catch (_) {} // an unreadable note: no rest, as before
    await takeRestCommand(); // #5: a notification button pressed after Android closed the app
    try {
      final a = jsonDecode(await repo.kvGet('asked') ?? '{}') as Map<String, dynamic>;
      if (a['session'] == id && a['slots'] is List) {
        _asked
          ..clear()
          ..addAll([for (final x in a['slots'] as List) if (x is String) x]);
        _askedSession = id;
      }
    } catch (_) {}
    try {
      final u = jsonDecode(await repo.kvGet('undo') ?? '{}') as Map<String, dynamic>;
      if (u['session'] == id && u['sets'] is List) {
        _undoSets
          ..clear()
          ..addAll([for (final x in u['sets'] as List) if (x is List && x.length == 2 && x[0] is String && x[1] is String) (x[0] as String, x[1] as String)]);
        _undoSession = id;
      }
    } catch (_) {} // an unreadable note: nothing to undo, as before
    try {
      final f = jsonDecode(await repo.kvGet('fills') ?? '{}') as Map<String, dynamic>;
      if (f['session'] == id && f['slots'] is Map) {
        _fills.clear();
        _fillSession = id;
        (f['slots'] as Map).forEach((slot, m) {
          _fills[slot as String] = {
            for (final e in (m as Map).entries) int.parse(e.key as String): (((e.value as List)[0] as num).toDouble(), ((e.value as List)[1] as num).toInt()),
          };
        });
      }
    } catch (_) {}
  }

  void stopRest() {
    final had = restEnd != null;
    restEnd = null;
    if (had) _saveRest();
    notifier.cancel();
    notifier.cancelOngoing();
    notifyListeners();
  }

  /// C22: what the workout screen shows now ("Bench press · Set 2/4 · 80×8") and what comes after
  /// it; the workout notification shows them while the app is away.
  String workoutLine = '', workoutAfter = '';

  /// C22: the workout notification's title and text, or null (no workout running, or turned off).
  (String, String)? get workoutNoticeText {
    final ses = session;
    if (ses == null || !settings.workoutNotice) return null;
    final now = workoutLine.isEmpty ? 'Workout running: tap to go back to your sets' : workoutLine;
    return ('Workout: ${ses.day.name}', workoutAfter.isEmpty ? now : '$now. Then: $workoutAfter');
  }

  /// The workout notice's clock: its base leaves paused time out, and it stands still while the
  /// workout is paused (wave 3 A: it counted paused time and ran on during a pause).
  @visibleForTesting
  (DateTime, bool)? lastWorkoutClock;

  Future<void> _workoutNotice((String, String) wn) async {
    final ses = session;
    if (ses == null) return;
    final p = await repo.pauseOf(ses.id);
    final base = clockBase(ses.started, p, DateTime.now());
    lastWorkoutClock = (base, p.paused);
    await notifier.workoutOngoing(wn.$1, p.paused ? 'Paused. ${wn.$2}' : wn.$2, base, paused: p.paused);
  }

  void appPaused() {
    _background = true;
    updateHomeWidget().ignore(); // the home-screen widget shows what is next when the app is left (F351)
    final wn = workoutNoticeText;
    if (wn != null) _workoutNotice(wn).ignore(); // C22
    final left = restLeft;
    if (left != null && left > Duration.zero) {
      notifier.restDone(left, restAlert, _restPayload);
      notifier.restOngoing(restEnd!, restNext, _restPayload);
    }
  }

  void appResumed() {
    _background = false;
    notifier.cancel();
    notifier.cancelOngoing();
    notifier.cancelWorkout().ignore(); // C22: only while the app is away
    notifyListeners();
    takeRestCommand().ignore(); // #5: a notification button pressed while away
  }

  AppState._(this.repo, this.packs, this.baseLib, this.secrets, this.notifier) : lib = baseLib, models = ModelStore(packs.dir);

  @visibleForTesting
  static Future<AppState> forTest(Repo repo, PackStore packs, Library lib) async {
    final s = AppState._(repo, packs, lib, Secrets(), Notifier());
    s.sounds.muted = true;
    await s.reload();
    return s;
  }

  /// Opens the app's data. A failure becomes a [StartFailure] with the file and a plain reason,
  /// and any half-opened database is closed again, so the recovery screen can copy the files and
  /// "Try again" starts clean (F431). Notifications that fail to start do not stop the app.
  static Future<AppState> load() async {
    final dir = await getApplicationSupportDirectory();
    cleanRecoveryLeftovers(dir); // a recovery copy the app was killed in the middle of
    final path = p.join(await getDatabasesPath(), 'workout.db');
    final Library base;
    try {
      base = await Library.load();
    } catch (e) {
      throw StartFailure(path, e, stage: 'library');
    }
    Repo? repo;
    final AppState s;
    try {
      repo = await Repo.open(path);
      final packs = PackStore(dir.path);
      final notifier = Notifier();
      await notifier.init(); // never throws: without it, reminders and rest alerts are just off
      s = AppState._(repo, packs, base, Secrets(), notifier);
      await s.rebuildLib();
      await s.reload();
    } catch (e) {
      try {
        await repo?.close();
      } catch (_) {}
      throw StartFailure(path, e);
    }
    if (s.settings.autoPacks) {
      s.checkPacks().ignore();
    }
    s.applyPrefs();
    if (s.settings.autoUpdate) {
      s.checkForUpdate().ignore();
    }
    return s;
  }

  // ---------- your exercises ----------
  List<Exercise> customExercises = [];
  Map<String, String> renames = {};
  /// A new user's short "what's here" card on Today (shown once after the first setup).
  bool showTour = false;
  void hideTour() {
    showTour = false;
    notifyListeners();
  }

  Map<String, String> exScheme = {}; // per-exercise progression: 'linear'
  Map<String, double> exStep = {}; // per-exercise weight step (kg)
  Map<String, String> exUnit = {}; // A4: per-exercise weight unit ('kg' / 'lb'); missing = the app's
  Map<String, double> exBar = {}; // A5: per-exercise bar weight (kg); the lift then gets plate maths

  /// 'double' (default) or 'linear' for one exercise.
  Future<void> setScheme(String id, String scheme) async {
    scheme == 'default' ? exScheme.remove(id) : exScheme[id] = scheme;
    await _savePrefs();
    applySteps();
  }

  /// This lift's own weight step (kg); null = the usual for its equipment.
  Future<void> setExStep(String id, double? kg) async {
    kg == null ? exStep.remove(id) : exStep[id] = kg;
    await _savePrefs();
    applySteps();
  }

  /// A4: this lift's own weight unit (null = the app's). Its own step (kept in kg) stays.
  Future<void> setExUnit(String id, Unit? u) async {
    if ((u?.name) == exUnit[id]) return;
    u == null ? exUnit.remove(id) : exUnit[id] = u.name;
    await _savePrefs();
    applySteps();
  }

  /// A5: this lift's own bar weight in kg (null = the gym's bar for it).
  Future<void> setExBar(String id, double? kg) async {
    kg == null || kg < 0 ? exBar.remove(id) : exBar[id] = kg;
    await _savePrefs();
  }

  /// A4: body weight's own unit (kg, lb or stone), from Settings → Workout.
  BodyUnit get bodyUnit => bodyUnitOf(settings.bodyUnit, unit);

  /// A4: the unit for body sizes and height, as the length helpers take it (kg = cm, lb = inches).
  Unit get lenUnit => lenUnitOf(settings.lenUnit, unit);

  /// A4: the unit one exercise is shown, typed and rounded in.
  Unit unitFor(String exerciseId) => switch (exUnit[exerciseId]) { 'kg' => Unit.kg, 'lb' => Unit.lb, _ => unit };

  /// The library: built in + icon packs + your own, with your names, favourites and hidden ones.
  Future<void> rebuildLib() async {
    final c = await repo.kvGet('custom_ex');
    customExercises = [];
    customNeeds.clear();
    if (c != null) {
      for (final j in (jsonDecode(c) as List).cast<Map<String, dynamic>>()) {
        try {
          customExercises.add(Exercise.fromJson(j['ex'] as Map<String, dynamic>));
          final needs = [for (final n in (j['needs'] ?? const []) as List) (n as List).cast<String>().toSet()];
          customNeeds[j['ex']['id'] as String] = needs;
        } catch (_) {}
      }
    }
    final pj = await repo.kvGet('ex_prefs');
    final prefs = pj == null ? const <String, dynamic>{} : jsonDecode(pj) as Map<String, dynamic>;
    renames = {for (final e in ((prefs['names'] ?? const {}) as Map).entries) e.key as String: e.value as String};
    // a way this app does not know (a newer app's backup, an edited file) is dropped: the lift uses the default
    exScheme = {for (final e in ((prefs['scheme'] ?? const {}) as Map).entries) if (e.key is String && methodById.containsKey(e.value)) e.key as String: e.value as String};
    exStep = {for (final e in ((prefs['step'] ?? const {}) as Map).entries) e.key as String: (e.value as num).toDouble()};
    exUnit = {for (final e in ((prefs['unit'] ?? const {}) as Map).entries) if (e.value == 'kg' || e.value == 'lb') e.key as String: e.value as String};
    exBar = {for (final e in ((prefs['bar'] ?? const {}) as Map).entries) if (e.value is num && (e.value as num) >= 0) e.key as String: (e.value as num).toDouble()};
    final base = baseLib.merged([...packs.exercises(), ...customExercises]);
    final l = base.merged([for (final e in renames.entries) if (base.byId(e.key) != null) base.byId(e.key)!.copyWith(name: e.value)]);
    l.hidden.addAll([for (final x in (prefs['hide'] ?? const []) as List) x as String]);
    l.favs.addAll([for (final x in (prefs['fav'] ?? const []) as List) x as String]);
    lib = l;
  }

  Future<void> _savePrefs() async {
    await repo.kvSet('ex_prefs', jsonEncode({'fav': lib.favs.toList(), 'hide': lib.hidden.toList(), 'names': renames, 'scheme': exScheme, 'step': exStep, if (exUnit.isNotEmpty) 'unit': exUnit, if (exBar.isNotEmpty) 'bar': exBar}));
    await rebuildLib();
    notifyListeners();
  }

  Future<void> setFavourite(String id, bool on) async {
    on ? lib.favs.add(id) : lib.favs.remove(id);
    await _savePrefs();
  }

  Future<void> setHidden(String id, bool on) async {
    on ? lib.hidden.add(id) : lib.hidden.remove(id);
    await _savePrefs();
  }

  /// Your own name for an exercise ('' = back to the library name).
  Future<void> renameExercise(String id, String name) async {
    name.trim().isEmpty ? renames.remove(id) : renames[id] = name.trim();
    await _savePrefs();
  }

  /// Save one of your own exercises ([needs]: gym items, any one set of them is enough).
  Future<void> saveCustomExercise(Exercise e, List<Set<String>> needs) async {
    final l = [for (final x in customExercises) if (x.id != e.id) {'ex': x.toJson(), 'needs': [for (final n in customNeeds[x.id] ?? const <Set<String>>[]) n.toList()]}];
    l.add({'ex': e.toJson(), 'needs': [for (final n in needs) n.toList()]});
    await repo.kvSet('custom_ex', jsonEncode(l));
    await rebuildLib();
    notifyListeners();
  }

  Future<void> deleteCustomExercise(String id) async {
    final l = [for (final x in customExercises) if (x.id != id) {'ex': x.toJson(), 'needs': [for (final n in customNeeds[x.id] ?? const <Set<String>>[]) n.toList()]}];
    await repo.kvSet('custom_ex', jsonEncode(l));
    await rebuildLib();
    notifyListeners();
  }

  /// Goes up whenever the history may have changed; cached Progress look-ups reload on it (P2-8).
  int historyVersion = 0;

  /// Goes up whenever the food diary, foods or food targets may have changed (Meal Plan). Kept
  /// apart from [historyVersion], so logging a banana never re-reads years of workouts.
  int foodVersion = 0;

  /// Call after any Meal Plan write: food screens cached on [foodVersion] read again.
  void foodChanged() {
    foodVersion++;
    notifyListeners();
  }

  /// Saved values that could not be read at the last load (each kept its empty default).
  List<String> loadProblems = [];

  void _loadFailed(String what, Object e) {
    loadProblems = [...loadProblems, what];
    debugPrint('FightMilk: could not read the saved $what ($e); using the default');
  }

  Future<void> _safeLoad(String what, Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      _loadFailed(what, e);
    }
  }

  Future<void> reload() async {
    historyVersion++;
    foodVersion++; // a restore or reset may have changed the diary too
    await rebuildLib();
    loadProblems = [];
    final st = await repo.kvGet('settings');
    try {
      final bad = <String>[];
      settings = st == null ? const Settings() : Settings.fromJson(jsonDecode(st) as Map<String, dynamic>, bad: bad);
      // the other settings are kept; the bad ones took their defaults and are named on the problems line
      for (final k in {...bad}) {
        _loadFailed('setting "$k"', 'not a value this app knows: the default is used');
      }
    } catch (e) {
      settings = const Settings();
      _loadFailed('settings', e);
    }
    applySteps();
    profile = await repo.profile();
    // a broken or edited saved value never stops the whole load (review 4, P3-N22)
    await _safeLoad('gyms', _loadGyms);
    await _safeLoad('deload', _loadDeload);
    await _safeLoad('muscle feedback', _loadMuscleAdj);
    await _safeLoad('body notes', _loadBodyNotes);
    await _safeLoad('coaching', _loadCoaching);
    await _safeLoad('dashboard', _loadDash);
    await _safeLoad('goals', _loadAims);
    await _safeLoad('body', _loadBody19);
    await _safeLoad('exercise photos', exPhotos.load); // C18
    await _safeLoad('imports', () async => lastImport = (await importRecords(repo)).lastOrNull);
    await _safeLoad('backup', () async {
      server = await loadServer(repo);
      autoBackup = await loadAutoBackup(repo);
      backupStatus = await loadBackupStatus(repo);
    });
    final bl = await repo.bodyLog();
    latestBodyKg = bl.map((b) => b.$3).whereType<double>().firstOrNull;
    final today0 = DateTime.now();
    weighedToday = bl.any((b) => b.$3 != null && b.$2.year == today0.year && b.$2.month == today0.month && b.$2.day == today0.day);
    profile = _withGym(profile);
    plan = await repo.activePlan();
    await _endBlockSwaps(); // a swap for a block ends on its own plan, by date (P1-3)
    session = await repo.openSession();
    await _restoreWorkoutState();
    if (session != null && session!.day.items.any((it) => lib.byId(it.exerciseId) == null)) {
      await repo.updateSessionDay(session!.id, session!.day.copyWith(items: [for (final it in session!.day.items) if (lib.byId(it.exerciseId) != null) it]));
      session = await repo.session(session!.id);
    }
    lastDay = plan == null ? null : await repo.lastDayIndex(plan!.id);
    finishedOnPlan = plan == null ? 0 : await repo.finishedOn(plan!.id); // of the newest 500, as before
    await _safeLoad('first weeks', _loadFirstWeeks);
    await _safeLoad('catch-up answers', () async {
      final c = session == null ? null : await repo.kvGet('catchup:${session!.id}');
      catchUps = c == null ? {} : (jsonDecode(c) as Map<String, dynamic>).cast<String, String>();
    });
    pickedDay = null;
    final pk = await repo.kvGet('picked');
    if (pk != null && plan != null) {
      try {
        final j = jsonDecode(pk) as Map<String, dynamic>;
        if (j['plan'] == plan!.id && j['last'] == lastDay && j['day'] is int && (j['day'] as int) < plan!.days.length) pickedDay = j['day'] as int;
      } catch (e) {
        _loadFailed('picked day', e);
      }
    }
    moved = {};
    final mv = await repo.kvGet('moved');
    if (mv != null) {
      try {
        moved = {for (final e in (jsonDecode(mv) as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String};
      } catch (e) {
        _loadFailed('moved days', e);
      }
    }
    override = null;
    final o = await repo.kvGet('override');
    if (o != null && plan != null) {
      try {
        final j = jsonDecode(o) as Map<String, dynamic>;
        if (j['plan'] == plan!.id && j['day'] == todayIndex) override = PlanDay.fromJson(j['data'] as Map<String, dynamic>);
      } catch (e) {
        override = null;
        _loadFailed("today's changes", e);
      }
    }
    programLifts = {};
    if (plan?.program != null) {
      for (final k in plan!.program!.rules.keys) {
        final st = await repo.lift(k);
        if (st != null) programLifts[k] = st;
      }
    }
    await _safeLoad('staying with it', _loadStaying);
    await _loadChanges();
    notifyListeners();
  }

  Unit get unit => profile?.unit ?? Unit.lb;

  int get todayIndex {
    if (plan == null || plan!.days.isEmpty) return 0;
    if (pickedDay != null && pickedDay! < plan!.days.length) return pickedDay!;
    // days tied to weekdays (F197): Monday's day on Mondays, even after a missed week
    final wd = profile?.weekdays ?? const [];
    if (wd.isNotEmpty && wd.length == plan!.days.length) {
      // a day moved to today (History → Calendar) is today's day
      final here = movedFrom(DateTime.now());
      if (here != null && wd.contains(here.weekday)) return wd.indexOf(here.weekday);
      final now = DateTime.now().weekday;
      for (var k = 0; k < 7; k++) {
        final i = wd.indexOf((now - 1 + k) % 7 + 1);
        if (i >= 0) return i;
      }
    }
    return nextDayIndex(plan!, lastDay);
  }

  /// Training days are set (F197) and today is not one of them (a day moved here counts, a day
  /// moved away does not).
  bool get restDay {
    final wd = profile?.weekdays ?? const [];
    return wd.isNotEmpty && !plannedOn(DateTime.now()) && pickedDay == null && session == null && override == null;
  }

  /// The next training weekday after today ("Wed"), or null without set days.
  String? get nextTrainingDay {
    final wd = profile?.weekdays ?? const [];
    if (wd.isEmpty) return null;
    final now = DateTime.now();
    for (var k = 1; k <= 14; k++) {
      final d = DateTime(now.year, now.month, now.day + k);
      if (plannedOn(d)) return weekdayShort[d.weekday - 1];
    }
    return null;
  }

  // ---------- moving a planned day (History → Calendar) ----------
  /// Planned days moved to another date: "2026-12-02" -> "2026-12-03". Only with set weekdays.
  Map<String, String> moved = {};

  static String dateKey(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  static DateTime? _fromKey(String k) => DateTime.tryParse(k);

  /// A training day falls on [d]: one of the set weekdays (not moved away), or a day moved there.
  bool plannedOn(DateTime d) {
    final wd = profile?.weekdays ?? const [];
    if (wd.isEmpty) return false;
    final k = dateKey(d);
    if (moved.containsValue(k)) return true;
    return wd.contains(d.weekday) && !moved.containsKey(k);
  }

  /// The plan day done on [d] (weekdays tied to days), or null.
  int? planDayOn(DateTime d) {
    final wd = profile?.weekdays ?? const [];
    if (plan == null || wd.isEmpty || wd.length != plan!.days.length || !plannedOn(d)) return null;
    final k = dateKey(d);
    final from = moved.entries.where((e) => e.value == k).map((e) => _fromKey(e.key)).whereType<DateTime>().firstOrNull;
    final i = wd.indexOf((from ?? d).weekday);
    return i < 0 ? null : i;
  }

  /// The training day on [d] was moved here from this date, or null.
  DateTime? movedFrom(DateTime d) => moved.entries.where((e) => e.value == dateKey(d)).map((e) => _fromKey(e.key)).whereType<DateTime>().firstOrNull;

  /// Moves the training day on [from] to [to] (null: puts it back where it was).
  Future<void> moveDay(DateTime from, DateTime? to) async {
    final today = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
    final k = dateKey(from);
    final m = {...moved};
    // a day that was moved here: moving it again moves the original
    final orig = m.entries.where((e) => e.value == k).map((e) => e.key).firstOrNull;
    if (orig != null) m.remove(orig);
    final src = orig ?? k;
    if (to != null && dateKey(to) != src) m[src] = dateKey(to);
    // old moves (both days past) are dropped
    m.removeWhere((a, b) => (_fromKey(a)?.isBefore(today) ?? true) && (_fromKey(b)?.isBefore(today) ?? true));
    moved = m;
    await repo.kvSet('moved', jsonEncode(m));
    notifyListeners();
  }

  /// A sport or long-run day today or tomorrow (F202): legs get one set fewer.
  bool get sportNear {
    final sd = profile?.sportDays ?? const {};
    if (sd.isEmpty) return false;
    final now = DateTime.now().weekday;
    return sd.contains(now) || sd.contains(now % 7 + 1);
  }

  static const _legs = {'quads', 'hamstrings', 'glutes', 'calves'};

  PlanDay? get today {
    if (session != null) return session!.day;
    if (override != null) return override;
    if (plan == null || plan!.days.isEmpty) return null;
    return _adjusted(plan!.days[todayIndex]);
  }

  /// "Week 3": one pass through a week's days = one week (programs have several weeks per rotation).
  int get week => plan == null || plan!.days.isEmpty ? 1 : finishedOnPlan ~/ plan!.daysPerWeek + 1;

  /// Programs: the week of the cycle the next day is in (1-based) and the cycle number.
  (int, int) get programWeek {
    final p = plan;
    if (p == null || p.weeksPerCycle <= 1) return (1, finishedOnPlan ~/ (p == null || p.days.isEmpty ? 1 : p.days.length) + 1);
    return (todayIndex ~/ p.daysPerWeek + 1, finishedOnPlan ~/ p.days.length + 1);
  }

  String iconFor(Exercise e) => packs.iconPath(e.icon) ?? 'asset:assets/icons/${e.icon}.svg';

  // ---------- setup / plans ----------
  /// Puts the user's own weight steps into effect.
  /// Sound mode and reminders follow the settings.
  void applyPrefs() {
    sounds.mode = settings.sound;
    _sys.invokeMethod('secure', {'on': settings.hideRecents}).catchError((_) => null);
    final d = today;
    notifier.scheduleReminders(settings.remindDays.toSet(), settings.remindAt, d?.name ?? 'your workout').ignore();
    notifier.scheduleWeighIn(settings.weighAt, skipToday: weighedToday).ignore();
    _scheduleBeenAWhile();
  }

  void applySteps() {
    e1rmFormula = settings.formula;
    leftHandedLayout = settings.leftHanded;
    useTheme(settings.theme);
    keyboardHidden = settings.kbHidden;
    progressRules = ProgressRules(
      // bug 18: the speed follows the default way shown on screen; progSpeed is still saved (older backups)
      speed: speedOf(settings.method),
      missesToDrop: settings.missesToDrop,
      dropPct: settings.dropPct / 100,
      effort: settings.effortDrives,
      scheme: exScheme,
      stepKg: exStep,
      method: settings.method,
      pct: settings.methodPct,
    );
    // A4: each lift's own unit and step, for the rounding in the domain code
    exerciseUnits
      ..clear()
      ..addAll({for (final e in exUnit.entries) e.key: e.value == 'kg' ? Unit.kg : Unit.lb});
    exerciseSteps
      ..clear()
      ..addAll({for (final e in exStep.entries) if (e.value > 0) e.key: e.value});
    stepOverrides.clear();
    settings.steps.forEach((k, v) {
      final p = k.split('_');
      if (p.length == 2 && v > 0) {
        stepOverrides[(StepKind.values.byName(p[0]), Unit.values.byName(p[1]))] = v;
      }
    });
    // #14: no barbell step set by hand: the active gym's own plates decide it
    final ps = gymPlateStep;
    if (settings.plateSteps && ps != null) stepOverrides.putIfAbsent((StepKind.barbell, unit), () => ps);
  }

  /// #14: the barbell step the active gym's own plate list makes (2 × the smallest plate), in the
  /// user's unit. Null with no gym, the standard plates, or plates in the other unit.
  double? get gymPlateStep {
    final g = activeGym;
    if (g?.plates == null || g!.plates!.isEmpty || g.platesUnit != unit.name) return null;
    return plateStep(g.plates);
  }

  Future<void> saveSettings(Settings s) async {
    if (s.remindDays.isNotEmpty && settings.remindDays.isEmpty) notifier.askOnce().ignore();
    if (s.weighAt >= 0 && settings.weighAt < 0) notifier.askOnce().ignore(); // the weigh-in reminder needs it too (P3-N23)
    if (s.beenAWhile && !settings.beenAWhile) notifier.askOnce().ignore();
    settings = s;
    applySteps();
    applyPrefs();
    await repo.kvSet('settings', jsonEncode(s.toJson()));
    notifyListeners();
  }

  Future<void> saveProfile(Profile pr) async {
    final followed = remindOnTrainingDays; // reminders on the training days follow them (#13)
    profile = _withGym(pr);
    await repo.saveProfile(pr);
    applySteps(); // #14: the unit picks which plates count
    if (followed && !sameDays(settings.remindDays, pr.weekdays) && pr.weekdays.isNotEmpty) {
      await saveSettings(settings.copyWith(remindDays: [...pr.weekdays]..sort()));
      return;
    }
    notifyListeners();
  }

  /// #13: the reminders are on exactly the set training weekdays (one switch in Settings → Reminders).
  bool get remindOnTrainingDays {
    final wd = profile?.weekdays ?? const <int>[];
    return wd.isNotEmpty && sameDays(settings.remindDays, wd);
  }

  Future<void> usePlan(Plan pl) async {
    await repo.savePlan(pl);
    await repo.kvSet('override', '{}');
    await repo.kvSet('picked', '{}');
    pickedDay = null;
    await reload();
  }

  Future<void> makeBuiltInPlan() => usePlan(makePlan(profile!, lib));

  /// Saves a hand edit. The rotation, a picked day and an open workout keep pointing at the
  /// same days even when days were moved or deleted; today-only swaps are dropped.
  Future<void> savePlanEdits(Plan pl) async {
    final old = plan;
    await repo.savePlan(pl);
    if (old != null && old.id == pl.id) {
      final m = dayMap(old, pl);
      int? follow(int? i) {
        if (i == null || i < 0 || i >= m.length) return null;
        // a deleted day: carry on from the nearest earlier day that is still there
        for (var k = i; k >= 0; k--) {
          if (m[k] != null) return m[k];
        }
        return null;
      }
      if (lastDay != null) await repo.setLastDayIndex(pl.id, follow(lastDay) ?? -1);
      if (pickedDay != null) {
        final np = (pickedDay! < m.length) ? m[pickedDay!] : null;
        final nl = follow(lastDay);
        await repo.kvSet('picked', np == null ? '{}' : jsonEncode({'plan': pl.id, 'last': nl, 'day': np}));
      }
      if (session != null && session!.planId == pl.id) {
        await repo.setSessionDayIndex(session!.id, (session!.dayIndex >= 0 && session!.dayIndex < m.length ? m[session!.dayIndex] : null) ?? -1);
      }
    }
    await repo.kvSet('override', '{}');
    await reload();
  }

  Future<void> restorePlan(String id) async {
    await repo.restorePlan(id);
    pickedDay = null;
    await reload();
  }

  /// Move the rotation on without training (e.g. skip a day).
  Future<void> skipToday() async {
    if (plan == null) return;
    await repo.setLastDayIndex(plan!.id, todayIndex);
    await repo.kvSet('picked', '{}');
    pickedDay = null;
    await repo.kvSet('override', '{}');
    await reload();
  }

  /// "Do a different day today". Kept across restarts until that workout is done.
  Future<void> pickDay(int i) async {
    pickedDay = i;
    override = null;
    notifyListeners();
    await repo.kvSet('override', '{}');
    await repo.kvSet('picked', jsonEncode({'plan': plan?.id, 'last': lastDay, 'day': i}));
  }

  // ---------- deloads and how you feel ----------
  DateTime? deloadUntil; // "Deload this week"
  int? feeling; // today's check-in: 1 rough, 2 ok, 3 great

  /// A lighter week: asked for, or every N weeks of the plan (Settings → Progression).
  bool get inDeload {
    if (session != null) return sessionDeload;
    if (deloadUntil != null && DateTime.now().isBefore(deloadUntil!)) return true;
    final n = settings.deloadEvery;
    // a program with its own weeks (5/3/1, nSuns…) has its own deload week: the every-N one would
    // stack on it or drift against it (0.9.9 bug 17); asking for one still works
    return n > 0 && plan != null && plan!.weeksPerCycle <= 1 && week % n == 0;
  }

  bool sessionDeload = false; // the workout going was started in a deload week

  Future<void> setDeload(bool on) async {
    deloadUntil = on ? DateTime.now().add(const Duration(days: 7)) : DateTime.now().subtract(const Duration(seconds: 1));
    await repo.kvSet('deload_until', '${deloadUntil!.millisecondsSinceEpoch}');
    notifyListeners();
  }

  Future<void> setFeeling(int? f) async {
    feeling = f;
    await repo.kvSet('feeling', f == null ? '{}' : jsonEncode({'date': _day(DateTime.now()), 'f': f}));
    notifyListeners();
  }

  Future<void> _loadDeload() async {
    final d = await repo.kvGet('deload_until');
    deloadUntil = d == null ? null : DateTime.fromMillisecondsSinceEpoch(int.tryParse(d) ?? 0);
    final f = await repo.kvGet('feeling');
    feeling = null;
    if (f != null && f.startsWith('{')) {
      final j = jsonDecode(f) as Map<String, dynamic>;
      if (j['date'] == _day(DateTime.now())) feeling = j['f'] as int?;
    }
    final sd = session == null ? null : await repo.kvGet('flags:${session!.id}');
    sessionDeload = sd != null && (jsonDecode(sd) as Map<String, dynamic>)['deload'] == true;
  }

  /// Lifts that missed reps last time: 3 or more and the app suggests a deload.
  Future<int> stalling() async => (await repo.allLifts()).where((l) => l.misses > 0).length;

  /// Today's sets as they will be done: a program lift's current stage; fewer in a deload week, on
  /// a rough day, or for legs next to a sport day.
  PlanDay? _adjusted(PlanDay? d) {
    if (d == null) return null;
    d = _staged(d);
    d = _careful(d);
    d = _climbed(d);
    d = _fedBack(d);
    if (sportNear) {
      d = d.copyWith(items: [
        for (final it in d.items)
          (_legs.contains(lib.byId(it.exerciseId)?.primary.first) && it.sets > 2 && it.perSet == null) ? it.copyWith(sets: it.sets - 1) : it
      ]);
    }
    final rough = feeling == 1;
    if (!inDeload && !rough) return d;
    return d.copyWith(items: [
      for (var i = 0; i < d.items.length; i++)
        d.items[i].copyWith(sets: inDeload ? (d.items[i].sets * 0.6).ceil().clamp(1, 10) : (i == 0 ? d.items[i].sets : (d.items[i].sets - 1).clamp(1, 10)))
    ]);
  }

  /// Pregnant or after a birth (F237): left-out exercises swapped for a safer one of the same kind
  /// (or dropped), and no all-out last sets or + sets.
  PlanDay _careful(PlanDay d) {
    careSwapped = 0;
    careDropped = 0;
    if (profile?.pregnancy == null) return d;
    final pr = profile!;
    final ids = {for (final it in d.items) it.exerciseId};
    final items = <PlanItem>[];
    for (final it in d.items) {
      var x = it;
      final e = lib.byId(it.exerciseId);
      if (e != null && lib.caution.contains(e.id)) {
        final alt = lib.swapsFor(e, pr.have, pr.avoid, items: pr.items).where((a) => !ids.contains(a.id)).firstOrNull;
        if (alt == null) {
          careDropped++;
          continue;
        }
        careSwapped++;
        ids.add(alt.id);
        x = x.copyWith(exerciseId: alt.id);
      }
      if (x.style.isNotEmpty) x = x.copyWith(style: '');
      if (x.perSet != null && x.perSet!.any((s) => s.amrap)) x = x.copyWith(perSet: [for (final s in x.perSet!) SetSpec(s.reps, hi: s.hi, pct: s.pct)]);
      items.add(x);
    }
    return d.copyWith(items: items); // nothing fits: an empty day, never a left-out exercise (P2-8)
  }

  int careSwapped = 0, careDropped = 0; // what careful mode did to the day shown (P2-8)

  /// "Careful mode: 2 swapped, 1 left out" for Today, or null.
  String? get carefulNote {
    if (profile?.pregnancy == null || session != null || override != null) return null;
    today; // works the counts out for the day shown
    if (careSwapped == 0 && careDropped == 0) return null;
    return 'Careful mode: ${[if (careSwapped > 0) '$careSwapped swapped', if (careDropped > 0) '$careDropped left out'].join(', ')} (Settings → Gyms & equipment → Your setup → More choices)';
  }

  /// Volume climb (F228): the extra exercises start a block one set lighter and gain a set each
  /// week until the deload. Main lifts and programs keep their sets.
  PlanDay _climbed(PlanDay d) {
    final c = climbStep;
    if (c == null || c == 0) return d;
    return d.copyWith(items: [
      for (var i = 0; i < d.items.length; i++)
        i == 0 || d.items[i].perSet != null ? d.items[i] : d.items[i].copyWith(sets: (d.items[i].sets + c).clamp(2, d.items[i].sets + 2))
    ]);
  }

  /// Wave 2 B7: reps left in the tank this week of the block asks for (3 down to 0-1), or null:
  /// the switch is off, a deload week, or a program with its own weeks.
  double? get blockLeft {
    if (!settings.effortRamp || inDeload || plan == null || plan!.weeksPerCycle > 1) return null;
    return blockLeftFor(week, settings.deloadEvery);
  }

  /// Sets added to each extra exercise this week of the block (-1 first week), or null when the
  /// climb is off.
  int? get climbStep {
    if (!settings.climb || inDeload || plan == null || plan!.weeksPerCycle > 1) return null;
    final len = settings.deloadEvery > 0 ? settings.deloadEvery : 5;
    return ((week - 1) % len - 1).clamp(-1, 2);
  }

  /// Stage rule lifts (GZCLP): the sets of the stage the lift is on.
  PlanDay _staged(PlanDay d) {
    final pr = plan?.program;
    if (pr == null) return d;
    var changed = false;
    final items = [
      for (final it in d.items)
        () {
          final r = pr.rules[liftKey(it)];
          if (r == null || r.kind != 'stage') return it;
          final sets = stageSets(r, programLifts[liftKey(it)]?.stage ?? 0);
          if (sets == null) return it;
          changed = true;
          final n = PlanItem.of(it.exerciseId, sets, rest: it.restSec, tier: it.tier, tmOf: it.tmOf, bump: it.bump, group: it.group, note: it.note);
          return n;
        }()
    ];
    return changed ? d.copyWith(items: items) : d;
  }

  /// A rough first weight from body weight, age and sex (F199). Null without a body weight.
  double? startGuess(Exercise e) {
    final r = _startRatio[e.id];
    final bw = profile?.bodyKg ?? latestBodyKg;
    if (r == null || bw == null || bw <= 0) return null;
    // research 2 #2: on an install set up since then, "Rather not say" takes the middle of the
    // two; older installs keep the guess they had (the male one)
    final sex = switch (profile?.sex) { 'f' => 0.7, 'm' => 1.0, _ => startDay != null ? 0.85 : 1.0 };
    var f = r * sex * ((profile?.age ?? 30) >= 50 ? 0.85 : 1.0);
    if (profile?.experience == 'years') f *= 1.6;
    if (profile?.experience == 'some') f *= 1.25;
    return roundEx(bw * f, e, unit);
  }

  /// Research 2 #3: where to start a lift with no guess and no history: the empty bar on a
  /// barbell, near the lightest pin on a pin-loaded machine or cable. Null for anything else, and
  /// on installs set up before it (they keep "Pick weight" for a first-time lift).
  (double, String)? startAnchor(Exercise e) {
    if (startDay == null || e.bodyweight || e.assisted) return null;
    final bar = barOf(e);
    final u = unitFor(e.id);
    if (e.equipment == Equipment.barbell) {
      if (bar == null || bar <= 0) return null;
      return (bar, 'Start with the empty bar (${fmtWeight(bar, u)} ${unitLabel(u)}): add weight if it feels light');
    }
    if ((e.equipment == Equipment.machine || e.equipment == Equipment.cable) && bar == null) {
      final w = roundEx(fromUnit(u == Unit.kg ? 5 : 10, u), e, unit);
      return (w, 'Start near the lightest pin (${fmtWeight(w, u)} ${unitLabel(u)}): go up a pin or two if it feels light');
    }
    return null;
  }

  double? latestBodyKg; // newest weigh-in, for the start guess
  bool weighedToday = false; // today's weigh-in reminder is skipped (P3-N23)

  // ---------- targets ----------
  Future<Target> targetFor(PlanItem it) async {
    targetForCalls++;
    final e = lib.byId(it.exerciseId);
    if (e == null) return Target(null, it.repLow, false);
    // programs: % sets come from the training max, one weight per set
    if (it.perSet != null && it.perSet!.any((x) => x.pct != null)) {
      final tmSt = await repo.lift(tmKey(it));
      var tm = tmSt?.tm;
      final own = await repo.lift(liftKey(it));
      // no max yet: the first set you pick today sets one for the rest of the day (P2-5)
      String? from;
      if (tm == null && session != null) {
        final first = (await repo.setsFor(session!.id)).where((x) => x.key == liftKey(it) && x.counts && x.kg > 0).firstOrNull;
        final p0 = it.perSet!.first.pct;
        if (first != null && p0 != null && p0 > 0) {
          tm = first.kg / p0;
          from = 'Worked out from your first set; the workout sets your training max';
        }
      }
      // the same "lighter today" reasons as any lift (P1-9): every set of the day moves together
      final (f, why) = await _lighter(e, own ?? tmSt);
      final w = [
        for (final x in it.perSet!)
          x.pct != null ? (tm == null ? null : roundEx(tm * x.pct! * f, e, unit)) : (own == null ? null : roundEx(own.workKg * f, e, unit))
      ];
      return Target(w.firstWhere((x) => x != null, orElse: () => null), it.perSet!.first.reps, false,
          perSet: w, tm: tm, why: tm == null ? 'No training max yet: pick the first weight; the rest follow from it' : (from ?? why), reason: tmSt?.why);
    }
    var st = await repo.lift(liftKey(it));
    if (st == null && it.tier.isNotEmpty) {
      // a second slot of a lift (T2) starts at about 65% of the main slot's weight
      final base = await repo.lift(it.exerciseId);
      if (base != null && !e.bodyweight) st = LiftState(exerciseId: liftKey(it), workKg: roundEx(base.workKg * 0.65, e, unit));
    }
    final last = await repo.lastTime(e.id);
    final lastMax = last.isEmpty ? null : last.where((s) => s.counts).fold<double?>(null, (a, s) => a == null || s.kg > a ? s.kg : a);
    if (st == null) {
      if (lastMax == null && !e.bodyweight) {
        final g = startGuess(e);
        if (g != null) return Target(g, it.repLow, false, why: 'A first guess from your body weight: change it if it feels wrong');
        // research 2 #3: no guess, but a safe place to start
        final a = startAnchor(e);
        if (a != null) return Target(a.$1, it.repLow, false, why: a.$2);
      }
      if (lastMax != null && !e.bodyweight && ruleFor(plan?.program, it) == null) {
        final m = methodFor(e.id);
        final mt = methodTarget(m, null, e, it.sets, it.repLow, it.repHigh, methodReadsBest(m) ? await _bestMax(e.id) : 0, 1, unitFor(e.id));
        if (mt?.kg != null) return Target(mt!.kg, mt.reps ?? it.repLow, false, why: mt.line, perSet: mt.perSet, tm: mt.tm);
      }
      return Target(lastMax == null ? null : (e.bodyweight ? lastMax : roundEx(lastMax, e, unit)), it.repLow, false);
    }
    final (f, why) = await _lighter(e, st);
    // back after a break: the weight is a share of the one before the break (not of the lighter
    // one done since), or more when the lift has already climbed past it (return ramp, 12-03)
    final b = _backOf(e, st);
    if (b != null && !e.bodyweight) {
      // progress made since the ramp began counts (as its share); before that the weight is the old one
      final at = back[e.id]?['at'] as int?;
      final since = at != null && st.updated != null && st.updated!.millisecondsSinceEpoch > at;
      st = st.copyWith(workKg: since ? math.max(b.pre, st.workKg / b.f) : b.pre);
    }
    var kg = e.bodyweight ? st.workKg : roundEx(st.workKg * f, e, unit);
    var reps = e.bodyweight ? (st.workReps ?? it.repLow).clamp(it.repLow, it.repHigh) : it.repLow;
    if (b != null && e.bodyweight && b.reps != null) reps = math.max(1, (b.reps! * b.f).round());
    final m = methodFor(e.id);
    // the best max is read only by the max methods: no whole-history read for the others (item #6)
    final mt = ruleFor(plan?.program, it) != null ? null : methodTarget(m, st, e, it.sets, it.repLow, it.repHigh, methodReadsBest(m) ? await _bestMax(e.id) : 0, f, unitFor(e.id));
    if (mt != null) {
      kg = mt.kg ?? kg;
      reps = mt.reps ?? reps;
    }
    final up = lastMax != null && (kg > lastMax + 0.01 || (e.bodyweight && last.isNotEmpty && reps > (last.map((s) => s.reps).reduce((a, b) => a < b ? a : b))));
    // the max methods say their layout ("Russian 80%: 6×3 at 80% of 120 kg"); the others keep the reason from last time
    return Target(kg, reps, up, why: why ?? (mt?.tm != null ? mt?.line : null), reason: st.why, perSet: mt?.perSet, tm: mt?.tm);
  }

  /// The best estimated max of a lift over all its counted sets (0 = none).
  Future<double> _bestMax(String id) async {
    var b = 0.0;
    for (final x in await repo.setsOf(id)) {
      if (x.counts && x.reps > 0 && e1rm(x.kg, x.reps) > b) b = e1rm(x.kg, x.reps);
    }
    return b;
  }

  /// Why today's weight is lighter than the lift's own, as one factor (1 = not lighter) and the
  /// reason: back after a break, a deload week, a rough day, "that hurt", tiredness earlier in
  /// the workout. Programs and plain lifts both use it.
  Future<(double, String?)> _lighter(Exercise e, LiftState? st) async {
    var f = 1.0;
    String? why;
    final b = _backOf(e, st);
    if (b != null) {
      f = b.f;
      why = b.why;
    }
    if (inDeload) {
      f *= 0.9;
      why = 'Deload week: lighter and fewer sets';
    } else if (feeling == 1) {
      f *= 0.95;
      why = 'Rough day: a bit lighter, one set fewer';
    } else if (sportNear && _legs.contains(e.primary.first)) {
      why = 'Sport day near: one leg set fewer';
    }
    final rp = (ramp[e.id]?['n'] as int?) ?? 0;
    if (rp > 0) {
      f *= rp >= 2 ? 0.8 : 0.9;
      why = 'Easing back in after it hurt: ${rp >= 2 ? 20 : 10}% lighter';
    }
    if ((light[e.id] ?? 0) > 0) {
      f *= 0.9;
      why = 'Lighter week for this lift: 10% lighter, and your progress stays where it is';
    }
    if (session != null && !e.bodyweight) {
      final s = session!;
      final planned = plan != null && plan!.id == s.planId && s.dayIndex >= 0 && s.dayIndex < plan!.days.length ? plan!.days[s.dayIndex].items : s.day.items;
      final extra = extraSetsBefore(e, await repo.setsFor(s.id), planned, lib);
      final ff = fatigueFactor(extra);
      if (ff < 1) {
        f *= ff;
        why ??= '${muscleName(muscleOf(e.primary.first))} already did ${extra.round()} more sets than usual before this: ${((1 - ff) * 100).round()}% lighter';
      }
    }
    return (f, why);
  }

  // ---------- today / workout ----------
  Future<void> setToday(PlanDay d) async {
    if (session != null) {
      await repo.updateSessionDay(session!.id, d);
      session = await repo.session(session!.id);
    } else {
      override = d;
      await repo.kvSet('override', jsonEncode({'plan': plan!.id, 'day': todayIndex, 'data': d.toJson()}));
    }
    notifyListeners();
  }

  /// Takes exercise [i] out of today (and out of the plan's day when [forever]). In a workout,
  /// the sets already logged for it are deleted too. Returns what [undoRemoveToday] needs.
  Future<({PlanDay day, List<SetLog> sets, Plan? plan, PlanDay? keep})> removeFromToday(int i, {bool forever = false}) async {
    final d = today!;
    final it = d.items[i];
    final sets = session == null ? <SetLog>[] : [for (final x in await repo.setsFor(session!.id)) if (x.exerciseId == it.exerciseId && (x.slot == null || x.slot == liftKey(it))) x];
    for (final x in sets) {
      await repo.deleteSet(x.id);
    }
    await setToday(d.copyWith(items: [...d.items]..removeAt(i)));
    Plan? before;
    PlanDay? keep;
    if (forever && plan != null) {
      final di = session?.dayIndex ?? todayIndex;
      if (di >= 0 && di < plan!.days.length) {
        final items = plan!.days[di].items;
        var pi = items.indexWhere((x) => x.exerciseId == it.exerciseId);
        if (pi < 0 && items.length == d.items.length) pi = i;
        if (pi >= 0) {
          before = plan;
          keep = session == null ? override : null;
          await savePlanEdits(plan!.removeItem(di, pi));
          if (keep != null) await setToday(keep); // today's other changes stay
        }
      }
    }
    if (sets.isNotEmpty) historyVersion++;
    notifyListeners();
    return (day: d, sets: sets, plan: before, keep: keep);
  }

  /// Undo of [removeFromToday]: the plan, today's list and the deleted sets, as they were.
  Future<void> undoRemoveToday(({PlanDay day, List<SetLog> sets, Plan? plan, PlanDay? keep}) r) async {
    if (r.plan != null) await savePlanEdits(r.plan!);
    await setToday(r.day);
    for (final x in r.sets) {
      await repo.restoreSet(x);
    }
    if (r.sets.isNotEmpty) historyVersion++;
    notifyListeners();
  }

  /// Adds [e] to the end of today (and to the plan's day when [forever]).
  Future<void> addToToday(Exercise e, {bool forever = false}) async {
    final d = today!;
    final it = e.cardio ? cardioItem(e) : PlanItem(exerciseId: e.id, sets: 3, repLow: e.repLow, repHigh: e.repHigh, restSec: e.compound ? 120 : 75);
    final nd = d.copyWith(items: [...d.items, it]);
    await setToday(nd);
    if (forever && plan != null) {
      final di = session?.dayIndex ?? todayIndex;
      if (di >= 0 && di < plan!.days.length) {
        await savePlanEdits(plan!.addItem(di, it));
        if (session == null) await setToday(nd); // keep today's other changes too
      }
    }
  }

  /// Swap exercise [i] of today. [forever] also writes it into the plan.
  /// Returns false when "from now on" could not be written into the plan.
  Future<bool> swap(int i, Exercise to, {required bool forever}) async {
    final d = today!;
    final old = d.items[i];
    final it = old.copyWith(exerciseId: to.id);
    final nd = d.copyWith(items: [...d.items]..[i] = it);
    await setToday(nd);
    if (!forever || plan == null) return true;
    final di = session?.dayIndex ?? todayIndex;
    if (di < 0 || di >= plan!.days.length) return false;
    final items = plan!.days[di].items;
    var pi = items.indexWhere((x) => x.exerciseId == old.exerciseId);
    if (pi < 0 && items.length == d.items.length) pi = i; // same slot
    if (pi < 0) return false;
    final keep = session == null ? override : null;
    await savePlanEdits(plan!.updateItem(di, pi, items[pi].copyWith(exerciseId: to.id)));
    if (keep != null) await setToday(keep); // keep today's other swaps
    return true;
  }

  /// "Always for this exercise" from the running rest timer: today's item [i] and its
  /// plan slot both get [sec] as their own rest, which then wins over Smart rest.
  /// Returns false when the plan slot could not be found (today still changes).
  Future<bool> keepRest(int i, int sec) async {
    final d = today!;
    final old = d.items[i];
    await setToday(d.copyWith(items: [...d.items]..[i] = old.copyWith(restSec: sec, ownRest: true)));
    if (plan == null) return false;
    final di = session?.dayIndex ?? todayIndex;
    if (di < 0 || di >= plan!.days.length) return false;
    final items = plan!.days[di].items;
    final pi = items.indexWhere((x) => x.exerciseId == old.exerciseId);
    if (pi < 0) return false;
    final keep = session == null ? override : null;
    await savePlanEdits(plan!.updateItem(di, pi, items[pi].copyWith(restSec: sec, ownRest: true)));
    if (keep != null) await setToday(keep);
    return true;
  }

  Future<Session> startWorkout() async {
    if (session != null) return session!;
    final d = today!;
    final deload = inDeload;
    final items = <PlanItem>[];
    for (final it in d.items) {
      final e = lib.byId(it.exerciseId);
      if (e == null) continue;
      var x = await _byMethod(it, e);
      // the first workout back after a break: one set fewer (return ramp, 12-03)
      if (x.evenSets && x.sets > 2 && back[e.id] == null && _backOf(e, await repo.lift(liftKey(it))) != null) x = x.withSets(x.sets - 1);
      items.add(x);
    }
    session = await repo.startSession(plan!, todayIndex, d.copyWith(items: items));
    sessionDeload = deload;
    if (deload) await repo.kvSet('flags:${session!.id}', jsonEncode({'deload': true}));
    override = null;
    await repo.kvSet('override', '{}');
    notifyListeners();
    return session!;
  }

  /// Russian 80% and waves set the day's sets and reps themselves (a plain lift, no program rule).
  Future<PlanItem> _byMethod(PlanItem it, Exercise e) async {
    final m = methodFor(e.id);
    if (!methodSetsReps(m) || e.bodyweight || !it.evenSets || ruleFor(plan?.program, it) != null) return it;
    final st = await repo.lift(liftKey(it));
    final mt = methodTarget(m, st, e, it.sets, it.repLow, it.repHigh, await _bestMax(e.id), 1, unitFor(e.id));
    final r = mt?.reps;
    if (mt?.tm == null || r == null) return it; // no max yet: today's sets find it
    return it.withSets(m == 'russian80' ? 6 : it.sets, lo: r, hi: r);
  }

  /// [excuse]: a bad day; misses don't count and weights don't drop. [rating]: 1-5 stars.
  Future<void> finishWorkout({bool excuse = false, int? rating}) async {
    if (session == null) return;
    _blockDone = []; // a block that ended before this workout was already shown (review 4, P3-N11)
    restEnd = null;
    await notifier.cancel();
    await repo.resumeSession(session!.id); // a pause still running ends here (A3)
    await notifier.cancelWorkout(); // C22
    workoutLine = workoutAfter = '';
    final fk = 'flags:${session!.id}';
    final old = await repo.kvGet(fk);
    final flags = {...(old == null ? const <String, dynamic>{} : jsonDecode(old) as Map<String, dynamic>), if (excuse) 'excuse': true, if (rating != null) 'rating': rating};
    if (flags.isNotEmpty) await repo.kvSet(fk, jsonEncode(flags));
    final weekBefore = week;
    final sid = session!.id;
    final did = {for (final x in await repo.setsFor(sid)) if (x.counts) x.exerciseId};
    final keys = {for (final it in session!.day.items) ...{liftKey(it), tmKey(it), it.exerciseId}};
    final before = {for (final k in keys) k: await repo.lift(k)};
    final day0 = session!.day;
    final res = await repo.finishSession(session!.id, lib, unit, excuse: excuse, deload: flags['deload'] == true, program: plan?.id == session!.planId ? plan?.program : null);
    sessionDeload = false;
    pickedDay = null;
    // research 3 #4: a lighter week for a lift keeps its weight and progress where they were
    if (light.keys.any(did.contains)) {
      final l = {...light};
      for (final it in day0.items) {
        if ((l[it.exerciseId] ?? 0) <= 0 || !did.contains(it.exerciseId)) continue;
        for (final k in {liftKey(it), tmKey(it)}) {
          final b = before[k];
          if (b != null) await repo.saveLift(b.copyWith()); // copyWith dates it today
        }
      }
      for (final k in did) {
        final n = l[k];
        if (n == null) continue;
        n <= 1 ? l.remove(k) : l[k] = n - 1;
      }
      light = l;
      await repo.kvSet('light', jsonEncode(light));
    }
    // research 2 #4: Easy / Hard in a lift's first workouts (not on a bad day or in a deload)
    if (!excuse && flags['deload'] != true) res.notes.addAll(await _applyCatchUps(sid, day0));
    // wave 2 B11: a lift whose estimated max fell two workouts in a row gets a lighter week (off by default)
    if (settings.maxDeload && !excuse && flags['deload'] != true) res.notes.addAll(await _maxDeloads(did));
    await reload();
    // ladders: the plan moves on to the harder (or easier) exercise
    if (res.climbs.isNotEmpty && plan?.program != null) {
      var pl = plan!;
      for (final (from, to) in res.climbs) {
        pl = pl.copyWith(days: [
          for (final d in pl.days) d.copyWith(items: [for (final it in d.items) it.exerciseId == from && it.tier.isEmpty ? it.copyWith(exerciseId: to) : it])
        ]);
        final rules = {...pl.program!.rules};
        final r = rules.remove(from);
        if (r != null) rules[to] = r;
        pl = pl.copyWith(program: pl.program!.copyWith(rules: rules));
      }
      await repo.savePlan(pl);
      await reload();
    }
    // new block: accessories change (F205)
    if (plan != null && plan!.rotateWeeks > 0 && week > weekBefore && (week - 1) % plan!.rotateWeeks == 0 && profile != null) {
      await repo.savePlan(rotateAccessories(plan!, profile!, lib));
      await reload();
      res.notes.add('New block: accessory exercises changed (Plan → Variety)');
    }
    await _logAutoChanges(before, sid);
    if (ramp.keys.any(did.contains)) {
      final r = {...ramp};
      for (final k in did) {
        final v = r[k];
        if (v == null || v['from'] == sid) continue;
        final n = (v['n'] as int) - 1;
        n <= 0 ? r.remove(k) : r[k] = {...v, 'n': n};
      }
      ramp = r;
      await repo.kvSet('ramp', jsonEncode(ramp));
    }
    if (back.keys.any(did.contains)) {
      final r = {...back};
      for (final k in did) {
        final v = r[k];
        if (v == null) continue;
        final f = v['off'] == true ? 1.0 : (v['f'] as num).toDouble() + backStep;
        // kept for one workout at 1.0 (the old weight itself), then the lift goes on as usual
        f >= 1.05 ? r.remove(k) : r[k] = {...v, 'f': f};
      }
      back = r;
      await repo.kvSet('back', jsonEncode(back));
    }
    final newBadges = await _newBadges();
    if (newBadges.isNotEmpty && settings.badges && !settings.simple) {
      // one quiet line; more than two at once is a count, not a list (review 3, P2-1)
      res.notes.add(newBadges.length <= 2 ? 'New badge${newBadges.length == 1 ? '' : 's'}: ${newBadges.map((b) => b.name).join(', ')} (History → Reports)' : '${newBadges.length} new badges in History → Reports');
      if (settings.sound != 'off') sounds.play(Reward.exercise);
    }
    await _afterWorkoutReview(sid, weekBefore, excuse: excuse, deload: flags['deload'] == true, notes: res.notes);
    programNotes = [...res.notes, ..._blockDone];
    _blockDone = [];
    applyPrefs(); // reminders now name the next day
    if (autoBackup.when == 'workout') backupNow().ignore(); // after each workout (F339); a problem shows in the status line
    notifyListeners();
  }

  // ---------- per-muscle feedback (B10) and the end-of-block review (B12) ----------
  Map<String, MuscleAdj> muscleAdj = {}; // sets per workout per muscle from feedback
  List<String> feedbackDue = const []; // the muscles to ask about after the workout just finished
  int _feedbackWeek = 1; // the week that workout was in
  bool blockReviewDue = false; // a block ended and its review was not done or put away yet

  Future<void> _loadMuscleAdj() async {
    final j = await repo.kvGet('muscle_adj');
    final m = j == null ? null : jsonDecode(j);
    muscleAdj = {
      if (m is Map)
        for (final e in m.entries)
          if (e.key is String && MuscleAdj.fromJson(e.value) != null) e.key as String: MuscleAdj.fromJson(e.value)!
    };
    blockReviewDue = await repo.kvGet('block_review_due') == '1';
  }

  Future<void> _saveMuscleAdj() => repo.kvSet('muscle_adj', jsonEncode({for (final e in muscleAdj.entries) e.key: e.value.toJson()}));

  /// The day with the feedback changes made (B10). Off, in a deload week (the fixed deload stays
  /// as it is) and for programs (they keep their own sets): the plan's sets.
  PlanDay _fedBack(PlanDay d) {
    final pl = plan;
    if (!settings.muscleFeedback || muscleAdj.isEmpty || inDeload || pl == null || pl.program != null || pl.weeksPerCycle > 1) return d;
    return withMuscleSets(d, {for (final e in muscleAdj.entries) e.key: e.value.at(week)}, lib);
  }

  /// After a workout: which muscles to ask about (B10), and whether a block just ended (B12).
  Future<void> _afterWorkoutReview(String sid, int weekBefore, {required bool excuse, required bool deload, required List<String> notes}) async {
    _feedbackWeek = weekBefore;
    final pl = plan;
    final asks = settings.muscleFeedback && !excuse && !deload && pl != null && pl.program == null && pl.weeksPerCycle <= 1;
    feedbackDue = asks ? trainedMuscles(await repo.setsFor(sid), lib) : const [];
    if (settings.blockReview && pl != null && blockJustEnded(weekBefore, week, blockWeeks(pl, settings.deloadEvery))) {
      blockReviewDue = true;
      await repo.kvSet('block_review_due', '1');
      notes.add('Block done: look back at it in Plan → Block review');
    }
  }

  /// The answers from the feedback screen: next week's sets per muscle, one set at most (B10).
  Future<void> saveMuscleFeedback(Map<String, MuscleAnswer> answers) async {
    muscleAdj = applyFeedback(muscleAdj, answers, _feedbackWeek);
    feedbackDue = const [];
    await _saveMuscleAdj();
    notifyListeners();
  }

  void skipMuscleFeedback() {
    feedbackDue = const [];
    notifyListeners();
  }

  /// The block just done: its length in weeks back from today.
  ({DateTime from, DateTime to}) get blockSpan {
    final now = DateTime.now();
    final len = plan == null ? 5 : blockWeeks(plan!, settings.deloadEvery);
    return (from: now.subtract(Duration(days: 7 * len)), to: now);
  }

  /// Each plain lift of the plan with its progress over the block (B12).
  Future<List<LiftReview>> blockLifts() async {
    final pl = plan;
    if (pl == null) return const [];
    final w = blockSpan;
    return reviewLifts(pl, await repo.setsSince(w.from), lib, w.from, w.to);
  }

  /// The end-of-block review (B12): sets per muscle baked into the plan, lifts in [rotate]
  /// swapped. What feedback learned is now the plan itself, so the changes start again from 0.
  Future<void> applyBlockReview(Map<String, int> sets, Map<String, String> rotate) async {
    final pl = plan;
    if (pl == null) return;
    if (sets.values.any((v) => v != 0) || rotate.isNotEmpty) await savePlanEdits(reviewedPlan(pl, sets, rotate, lib));
    muscleAdj = {};
    await _saveMuscleAdj();
    await dismissBlockReview();
  }

  Future<void> dismissBlockReview() async {
    blockReviewDue = false;
    await repo.kvSet('block_review_due', '0');
    notifyListeners();
  }

  // ---------- programs (F210-F223) ----------
  void clearProgramNotes() {
    programNotes = [];
    notifyListeners();
  }

  /// Starts a program plan. [maxes]: training max per lift key (kg); null = set from the first workout.
  Future<void> startProgram(Plan pl, Map<String, double?> maxes) async {
    for (final e in maxes.entries) {
      if (e.value == null) continue;
      final old = await repo.lift(e.key);
      await repo.saveLift((old ?? LiftState(exerciseId: e.key, workKg: e.value! * 0.8)).copyWith(tm: e.value));
    }
    // stages start at the first one
    for (final e in (pl.program?.rules ?? const <String, LiftRule>{}).entries) {
      if (e.value.kind != 'stage') continue;
      final old = await repo.lift(e.key);
      if (old != null && old.stage != 0) await repo.saveLift(old.copyWith(stage: 0));
    }
    await usePlan(pl);
  }

  /// A best guess at a lift's training max from history: 90% of the best estimated max in 90 days.
  /// A training max guess from the last 90 days, on the program's [basis] (P1-5).
  Future<double?> guessMax(String key, {String basis = 'tm90'}) async {
    final id = key.split('#').first;
    final e = lib.byId(id);
    if (e == null) return null;
    final st = await repo.lift(key);
    if (st?.tm != null) return st!.tm;
    final since = DateTime.now().subtract(const Duration(days: 90));
    var best = 0.0;
    for (final x in await repo.setsOf(id)) {
      if (!x.counts || (x.at != null && x.at!.isBefore(since))) continue;
      final v = e1rm(x.kg, x.reps);
      if (v > best) best = v;
    }
    return best <= 0 ? null : roundToStep(maxOnBasis(best, basis), e.step, unit);
  }

  Future<void> setTm(String key, double? kg) async {
    final old = await repo.lift(key);
    if (kg == null) {
      if (old != null) await repo.saveLift(old.copyWith(clearTm: true));
    } else {
      await repo.saveLift((old ?? LiftState(exerciseId: key, workKg: kg * 0.8)).copyWith(tm: kg));
    }
    await reload();
  }

  Future<void> setStage(String key, int stage) async {
    final old = await repo.lift(key);
    await repo.saveLift((old ?? LiftState(exerciseId: key, workKg: 0)).copyWith(stage: stage));
    await reload();
  }

  /// Changes one lift's rule in the program (F221); null takes the rule away (back to double progression).
  Future<void> setRule(String key, LiftRule? r) async {
    final pl = plan;
    if (pl == null) return;
    final rules = {...pl.program?.rules ?? const <String, LiftRule>{}};
    r == null ? rules.remove(key) : rules[key] = r;
    await savePlanEdits(pl.copyWith(program: ProgramInfo(id: pl.program?.id ?? 'mine', rules: rules), userEdited: true));
  }

  /// "Time to graduate" (F223): a beginner program run for 12+ weeks, or main lifts reset twice.
  Future<String?> graduateHint() async {
    final pl = plan;
    final t = pl?.program == null ? null : templateById(pl!.program!.id);
    if (t == null || t.level != 0 || t.group != 'Beginner') return null;
    if (week >= 13) return 'You have run ${t.name} for ${week - 1} weeks. Time to look at an intermediate program (Plan → Programs).';
    var resets = 0;
    for (final k in pl!.program!.rules.keys) {
      final st = await repo.lift(k);
      if (st != null && st.misses >= 2) resets++;
    }
    return resets >= 2 ? 'Several lifts are stalling. A program with weekly progress may suit you now (Plan → Programs).' : null;
  }

  // ---------- several plans (F206-F208) ----------
  Future<List<Plan>> savedPlans() => repo.oldPlans();

  /// Copies the current plan (or [id]) as a saved plan, not active.
  Future<void> duplicatePlan({String? id, String? name}) async {
    final src = id == null || id == plan?.id ? plan : (await repo.oldPlans()).where((p) => p.id == id).firstOrNull;
    if (src == null) return;
    await repo.savePlan(src.duplicate(name ?? '${src.name} (copy)'), makeActive: false);
    notifyListeners();
  }

  Future<void> setPlanFolder(String id, String folder) async {
    if (plan?.id == id) {
      await repo.savePlan(plan!.copyWith(folder: folder), makeActive: false);
      await reload();
      return;
    }
    final p = (await repo.oldPlans()).where((p) => p.id == id).firstOrNull;
    if (p != null) await repo.savePlan(p.copyWith(folder: folder), makeActive: false);
    notifyListeners();
  }

  Future<void> setRotation(int weeks) async {
    if (plan == null) return;
    await repo.savePlan(plan!.copyWith(rotateWeeks: weeks), makeActive: false);
    await reload();
  }

  /// Adds a weak-point exercise after [lift] on every day that has it (F209). Returns the name, or null.
  Future<String?> addWeakPoint(String lift, String point) async {
    final pl = plan;
    final p = profile;
    if (pl == null || p == null) return null;
    final opts = weakPoints[lift]?[point] ?? const [];
    final id = opts.map((o) => resolveFor(o, p, lib)).whereType<String>().firstOrNull;
    if (id == null) return null;
    final e = lib.byId(id)!;
    var any = false;
    final days = [
      for (final d in pl.days)
        () {
          final at = d.items.indexWhere((it) => it.exerciseId == lift);
          if (at < 0 || d.items.any((it) => it.exerciseId == id)) return d;
          any = true;
          return d.copyWith(items: [...d.items]..insert(at + 1, itemFor(e, p.goal, main: false, experience: p.experience)));
        }()
    ];
    if (!any) return null;
    await savePlanEdits(pl.copyWith(days: days, userEdited: true));
    return e.name;
  }

  /// "Do this workout again" (History): today becomes that workout's exercises and sets, and it
  /// starts. The same plan day is picked when it is a day of this plan, so the rotation follows.
  /// Returns why not, or null when it started.
  Future<String?> repeatSession(Session past) async {
    if (session != null) return 'A workout is going. Finish it first.';
    if (plan == null) return 'Make a plan first (Plan tab).';
    final items = [for (final it in past.day.items) if (lib.byId(it.exerciseId) != null) it];
    if (items.isEmpty) return 'None of those exercises are in the app any more.';
    if (past.planId == plan!.id && past.dayIndex >= 0 && past.dayIndex < plan!.days.length) await pickDay(past.dayIndex);
    await setToday(past.day.copyWith(items: items));
    await startWorkout();
    return null;
  }

  Future<void> throwAwayWorkout() async {
    if (session == null) return;
    restEnd = null;
    await notifier.cancel();
    await notifier.cancelWorkout(); // C22
    workoutLine = workoutAfter = '';
    await repo.discardSession(session!.id);
    await reload();
  }

  // ---------- AI ----------
  GuardedClient get client => GuardedClient(NetGuard(aiHost: settings.aiOn ? settings.ai.host : null));

  Future<bool> aiReady() async {
    if (!settings.aiOn) return false;
    if (settings.ai.isHandoff) return true;
    if (settings.ai.isOnDevice) return models.isReady(phoneModel) && engineAvailable();
    if (settings.ai.host == null || settings.ai.model.trim().isEmpty) return false;
    if (!settings.ai.needsKey) return true;
    return (await secrets.key(settings.ai.kind))?.isNotEmpty == true;
  }

  String get _where => settings.ai.isOnDevice ? 'this phone' : (settings.ai.host ?? 'your chat app');

  ModelInfo get phoneModel => modelById(settings.ai.isOnDevice ? settings.ai.model : modelCatalog.first.id);

  Future<AiRequest> aiPlanRequest(Profile pr) async {
    final recent = await repo.setsSince(DateTime.now().subtract(const Duration(days: 14)));
    if (settings.ai.isOnDevice) {
      // a small model does best improving a sound starting plan inside a strict grammar
      return AiRequest(_where, localSystemPrompt(lib, pr, wholePlan: true),
          buildRequest(pr, makePlan(pr, lib), recent, lib, 'Improve this starting plan for my goal, equipment and session length. Keep the day names.'), AiTask.plan,
          grammar: planGrammar(lib, pr));
    }
    final ask = 'Make me a ${pr.days}-day rotation${pr.split != null ? " using a ${splitLabel[pr.split]} split" : ""} for my goal, equipment and session length.';
    return AiRequest(_where, systemPrompt(lib, pr, wholePlan: true, plainText: settings.ai.isHandoff), buildRequest(pr, plan, recent, lib, ask), AiTask.plan, schema: planSchema(lib, pr));
  }

  /// [note]: how today is going, in the person's words (optional).
  Future<AiRequest> aiTodayRequest({String note = ''}) async {
    final recent = await repo.setsSince(DateTime.now().subtract(const Duration(days: 14)));
    final extra = note.trim().isEmpty ? '' : ' ${note.trim()}';
    if (settings.ai.isOnDevice) {
      return AiRequest(_where, localSystemPrompt(lib, profile!, wholePlan: false),
          buildRequest(profile!, today, recent, lib, "Adjust today's workout (${today!.name}) based on my recent training.$extra"), AiTask.today,
          grammar: dayGrammar(lib, profile!, today!.name));
    }
    return AiRequest(_where, systemPrompt(lib, profile!, wholePlan: false, plainText: settings.ai.isHandoff),
        buildRequest(profile!, today, recent, lib, 'Adjust today\'s workout (${today!.name}) based on my recent training. Keep it the same kind of day.$extra'), AiTask.today,
        schema: daySchema(lib, profile!));
  }

  /// "Today's guide": a short brief for the session ahead (plain text).
  Future<AiRequest> aiGuideRequest() async {
    final recent = await repo.setsSince(DateTime.now().subtract(const Duration(days: 14)));
    return AiRequest(_where, guidePrompt(), buildRequest(profile!, today, recent, lib, guideAsk(today!.name)), AiTask.guide);
  }

  /// A free question for the coach. Earlier questions and answers on screen go along so it can follow up.
  Future<AiRequest> aiAskRequest(String question, List<(String, String)> earlier) async {
    final recent = await repo.setsSince(DateTime.now().subtract(const Duration(days: 14)));
    final b = StringBuffer();
    for (final (q, a) in earlier.reversed.take(4).toList().reversed) {
      b.writeln('Earlier question: $q');
      b.writeln('Your earlier answer: $a\n');
    }
    b.write(question.trim());
    return AiRequest(_where, coachPrompt(), buildRequest(profile!, plan, recent, lib, b.toString()), AiTask.ask);
  }

  /// "Ask AI": a question or a request to change something. The AI may answer with app tools.
  Future<AiRequest> aiToolRequest(String question, List<(String, String)> earlier) async {
    final recent = await repo.setsSince(DateTime.now().subtract(const Duration(days: 14)));
    final b = StringBuffer();
    for (final (q, a) in earlier.reversed.take(4).toList().reversed) {
      b.writeln('Earlier question: $q');
      b.writeln('Your earlier answer: $a');
      b.writeln();
    }
    if (plan != null) {
      b.writeln('Days of the plan: ${[for (var i = 0; i < plan!.days.length; i++) '${i + 1} ${plan!.days[i].name}'].join(', ')}. Today is day ${(session?.dayIndex ?? todayIndex) + 1}${session != null ? ' (workout already started)' : ''}.');
      final pr = plan!.program;
      if (pr != null) {
        // the program's rules and training maxes, so the AI can talk about them and change them with the program tools
        final lines = <String>[];
        for (final e in pr.rules.entries) {
          final ex = lib.byId(e.key.split('#').first);
          final st = await repo.lift(e.key);
          lines.add('${e.key}: ${ex == null ? e.value.kind : e.value.describe(unit, ex.step)}${st?.tm == null ? '' : ', training max ${fmtWeight(st!.tm!, unit)} ${unitLabel(unit)}'}${e.value.kind == 'stage' ? ', stage ${(st?.stage ?? 0) + 1}' : ''}');
        }
        b.writeln('Program: ${templateById(pr.id)?.name ?? 'own rules'}${plan!.weeksPerCycle > 1 ? ', week ${programWeek.$1} of ${plan!.weeksPerCycle}, cycle ${programWeek.$2}' : ''}. Lift rules: ${lines.join('; ')}.');
      }
    }
    b.write(await bodyContext());
    b.write(question.trim());
    final phone = settings.ai.isOnDevice;
    final sys = [
      phone ? 'You are a strength coach inside a workout app. Answer briefly in plain words.' : coachPrompt(),
      phone ? toolHelpShort() : toolHelp(lib, meals: settings.mealsOn, hide: settings.mealHide),
      'Exercise ids you may use, by muscle:',
      compactExerciseList(lib, profile!),
      '',
    ].join('\n');
    return AiRequest(_where, sys, buildRequest(profile!, today, recent, lib, b.toString()), AiTask.tools,
        grammar: phone ? toolGrammar(lib, profile!, plan?.days.length ?? 0, mustAct: looksLikeChange(question), meals: settings.mealsOn) : null);
  }

  // ---------- volume, recovery, pain and sore joints (batch 15) ----------
  Set<Joint> soreToday = {}; // F236: sore today only (cleared tomorrow)
  Map<String, Map<String, dynamic>> ramp = {}; // F235: exercise -> {n: workouts left lighter, from: session id}

  /// Return ramp after a break (the user's pick, 12-03): exercise -> {pre: the weight before the
  /// break, reps: bodyweight reps then, f: today's share of it, away: days away, from: session}
  /// or {off: true} after "Back to normal". Each finished workout with the lift adds [backStep].
  Map<String, Map<String, dynamic>> back = {};
  static const backStep = 0.1;

  /// The first share after [away] days: 2 weeks 90 %, 4 weeks 80 %, 8 weeks 70 % (1 = no break).
  static double backStart(int away) => away >= 56 ? 0.7 : away >= 28 ? 0.8 : away >= 14 ? 0.9 : 1.0;

  /// The lift's return ramp, or null. The first time back (during a workout) it is remembered, so
  /// the next workouts climb from it instead of jumping straight back to full.
  ({double f, double pre, int? reps, String why})? _backOf(Exercise e, LiftState? st) {
    if (e.assisted) return null; // less help is harder: a "lighter" machine would be heavier
    final r = back[e.id];
    if (r != null) {
      if (r['off'] == true) return null;
      final f = (r['f'] as num).toDouble();
      final left = ((1 - f) / backStep).round();
      if (left <= 0) return (f: 1.0, pre: (r['pre'] as num).toDouble(), reps: r['reps'] as int?, why: 'Back after a break: your old weight again');
      return (f: f, pre: (r['pre'] as num).toDouble(), reps: r['reps'] as int?, why: 'Back after a break: ${((1 - f) * 100).round()}% lighter today; your old weight in $left more workout${left == 1 ? '' : 's'}');
    }
    if (st?.updated == null) return null;
    final away = DateTime.now().difference(st!.updated!).inDays;
    final planned = awayBetween(st.updated!, DateTime.now()); // research 3 #3: weeks marked away
    final f = backShare(away, planned: planned);
    if (f >= 1) return null;
    final steps = ((1 - f) / backStep).round();
    if (session != null) {
      back = {...back, e.id: {'pre': st.workKg, if (st.workReps != null) 'reps': st.workReps, 'f': f, 'away': away, 'from': session!.id, 'at': DateTime.now().millisecondsSinceEpoch}};
      repo.kvSet('back', jsonEncode(back)).ignore();
    }
    return (f: f, pre: st.workKg, reps: st.workReps, why: 'Back after $away days${planned ? ' (a planned break)' : ''}: ${((1 - f) * 100).round()}% lighter to start, then up again over $steps workout${steps == 1 ? '' : 's'}');
  }

  /// "Back to normal" on a lift easing back in after a break: full weight from now on.
  Future<void> clearBack(String exId) async {
    back = {...back, exId: {'off': true}};
    await repo.kvSet('back', jsonEncode(back));
    notifyListeners();
  }
  List<Map<String, dynamic>> pains = []; // F235: {ex, joint?, at}
  String? restHintOff; // the day the rest suggestion was put away

  Future<void> _loadBodyNotes() async {
    final today = _day(DateTime.now());
    final so = await repo.kvGet('sore');
    soreToday = {};
    if (so != null && so.startsWith('{')) {
      final j = jsonDecode(so) as Map<String, dynamic>;
      if (j['date'] == today) soreToday = {for (final n in j['joints'] as List) ...Joint.values.where((x) => x.name == n)};
    }
    final r = await repo.kvGet('ramp');
    ramp = r == null ? {} : {for (final e in (jsonDecode(r) as Map<String, dynamic>).entries) e.key: (e.value as Map).cast<String, dynamic>()};
    final bk = await repo.kvGet('back');
    back = bk == null ? {} : {for (final e in (jsonDecode(bk) as Map<String, dynamic>).entries) e.key: (e.value as Map).cast<String, dynamic>()};
    final pa = await repo.kvGet('pain');
    pains = pa == null ? [] : [for (final x in jsonDecode(pa) as List) (x as Map).cast<String, dynamic>()];
    restHintOff = await repo.kvGet('rest_hint_off');
  }

  Future<void> setSore(Set<Joint> j) async {
    soreToday = {...j};
    await repo.kvSet('sore', jsonEncode({'date': _day(DateTime.now()), 'joints': [for (final x in j) x.name]}));
    notifyListeners();
  }

  /// "That hurt" (F235): noted with the joint, the joint counts as sore today, and the next two
  /// workouts of that exercise start 20% and then 10% lighter.
  Future<void> flagPain(String exId, Joint? joint) async {
    pains = [
      ...pains.where((x) => DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(x['at'] as int)).inDays < 180),
      {'ex': exId, if (joint != null) 'joint': joint.name, 'at': DateTime.now().millisecondsSinceEpoch},
    ];
    await repo.kvSet('pain', jsonEncode(pains));
    ramp = {...ramp, exId: {'n': 2, 'from': session?.id ?? ''}};
    await repo.kvSet('ramp', jsonEncode(ramp));
    if (joint != null && !soreToday.contains(joint)) {
      await setSore({...soreToday, joint});
    } else {
      notifyListeners();
    }
  }

  /// Back to the normal weights for an exercise after a pain flag.
  Future<void> clearRamp(String exId) async {
    ramp = {...ramp}..remove(exId);
    await repo.kvSet('ramp', jsonEncode(ramp));
    notifyListeners();
  }

  /// Today's exercises that are hard on a joint that is sore today.
  List<int> get soreItems {
    final d = today;
    if (d == null || soreToday.isEmpty) return const [];
    return [for (var i = 0; i < d.items.length; i++) if (lib.byId(d.items[i].exerciseId)?.joints.intersection(soreToday).isNotEmpty ?? false) i];
  }

  /// Swaps today's exercises that are hard on a sore joint for ones that are not (today only).
  /// Returns how many were swapped; the rest have nothing that fits.
  Future<int> swapSore() async {
    final pr = profile;
    if (pr == null) return 0;
    var n = 0;
    for (final i in soreItems) {
      final d = today!;
      final e = lib.byId(d.items[i].exerciseId)!;
      final ids = {for (final it in d.items) it.exerciseId};
      final alt = lib.swapsFor(e, pr.have, {...pr.avoid, ...soreToday}, items: pr.items).where((a) => !ids.contains(a.id)).firstOrNull;
      if (alt == null) continue;
      await swap(i, alt, forever: false);
      n++;
    }
    return n;
  }

  /// How rested each muscle is now (F232), from the last four days of sets.
  Future<Map<String, MuscleRecovery>> recoveryNow() async {
    final now = DateTime.now();
    return recovery(await repo.setsSince(now.subtract(const Duration(days: 4))), lib, now);
  }

  /// Today's recovery hints (F232, F234): a muscle trained too recently, a more rested day of the
  /// plan to do instead, or a day off.
  Future<RecoveryHint?> recoveryHint() async {
    final d = today, pl = plan;
    if (d == null || pl == null || session != null || restDay) return null;
    final now = DateTime.now();
    final recent = await repo.setsSince(now.subtract(const Duration(days: 10)));
    if (recent.isEmpty) return null;
    // sets done today never warn: you know you just trained (P2-2)
    final r = recovery([for (final x in recent) if (x.at == null || _day(x.at!) != _day(now)) x], lib, now);
    final ready = dayReadiness(d, r, lib);
    final low = leastRested(d, r, lib);
    String? warn;
    // Simple mode skips it (P2-1)
    if (!settings.simple && low != null && low.$2.pct < 60) {
      warn = '${muscleName(low.$1)} ${low.$1.endsWith('s') ? 'are' : 'is'} still recovering (${low.$2.pct}%, trained ${agoText(low.$2.last, now)}).';
    }
    int? better;
    if (!settings.simple && ready < 60 && (profile?.weekdays ?? const []).isEmpty && pl.weeksPerCycle <= 1 && pickedDay == null && override == null) {
      var best = ready;
      for (var j = 0; j < pl.days.length; j++) {
        if (j == todayIndex) continue;
        final x = dayReadiness(pl.days[j], r, lib);
        if (x > best) {
          best = x;
          better = j;
        }
      }
      if (best < ready + 25 || best < 70) better = null;
    }
    String? rest;
    // Simple mode: the day-off card at most once a week (P2-1)
    final seen = await repo.kvGet('rest_hint_seen');
    final weekAgo = seen != null && now.difference(DateTime.fromMillisecondsSinceEpoch(int.tryParse(seen) ?? 0)).inDays < 7 && _day(DateTime.fromMillisecondsSinceEpoch(int.tryParse(seen) ?? 0)) != _day(now);
    if (restHintOff != _day(now) && !(settings.simple && weekAgo)) {
      final streak = trainingStreak(recent.map((x) => x.at).whereType<DateTime>(), now);
      // a plan that trains 5-6 days running is not a reason to nag (P2-2): only past the plan's own days
      final perWeek = (profile?.weekdays ?? const []).isNotEmpty ? profile!.weekdays.length : (pl.weeksPerCycle > 1 ? pl.daysPerWeek : (profile?.days ?? pl.daysPerWeek));
      if (streak >= 4 && (streak > perWeek || streak >= 7)) {
        rest = 'You trained $streak days in a row. A day off now helps you come back stronger.';
      } else if (ready < 35 && better == null && !settings.simple) {
        rest = 'Most of what today trains is still tired ($ready% recovered). A day off or a light day may be better.';
      }
      if (rest != null && (seen == null || _day(DateTime.fromMillisecondsSinceEpoch(int.tryParse(seen) ?? 0)) != _day(now))) {
        await repo.kvSet('rest_hint_seen', '${now.millisecondsSinceEpoch}');
      }
    }
    if (warn == null && better == null && rest == null) return null;
    return RecoveryHint(warn: warn, betterDay: better, ready: ready, rest: rest);
  }

  Future<void> hideRestHint() async {
    restHintOff = _day(DateTime.now());
    await repo.kvSet('rest_hint_off', restHintOff!);
    notifyListeners();
  }

  /// Applies the weekly set targets to the current plan (F227). Returns the plan's sets changed.
  Future<int> fitPlanVolume() async {
    if (plan == null || profile == null) return 0;
    final n = fitVolume(plan!, profile!, lib);
    var changed = 0;
    for (var d = 0; d < n.days.length; d++) {
      for (var i = 0; i < n.days[d].items.length; i++) {
        changed += (n.days[d].items[i].sets - plan!.days[d].items[i].sets).abs();
      }
    }
    if (changed > 0) await savePlanEdits(n.copyWith(userEdited: true));
    return changed;
  }

  /// What the AI should know about volume, recovery and sore spots (plain lines, ends with a blank).
  Future<String> bodyContext() async {
    final b = StringBuffer();
    final now = DateTime.now();
    final week = weeklyMuscles(await repo.setsSince(now.subtract(const Duration(days: 8))), lib, now, 1).sets;
    final had = [for (final m in volumeMuscles) if ((week[m]?.first ?? 0) > 0) '$m ${volumeText(week[m]!.first, muscleTarget(m, profile))}'];
    if (had.isNotEmpty) b.writeln('Sets per muscle in the last 7 days (helpers count half, against the weekly range): ${had.join(', ')}.');
    final r = await recoveryNow();
    final tired = [for (final m in volumeMuscles) if (r[m]!.pct < 70) '$m ${r[m]!.pct}%'];
    if (tired.isNotEmpty) b.writeln('Still recovering: ${tired.join(', ')}.');
    if (soreToday.isNotEmpty) b.writeln('Sore today: ${soreToday.map((j) => jointLabel[j]!.toLowerCase()).join(', ')}.');
    final hurt = [
      for (final x in pains)
        if (now.difference(DateTime.fromMillisecondsSinceEpoch(x['at'] as int)).inDays <= 30)
          '${lib.byId(x['ex'] as String)?.name ?? x['ex']}${x['joint'] == null ? '' : ' (${jointLabel[Joint.values.where((j) => j.name == x['joint']).firstOrNull] ?? x['joint']})'}'
    ];
    if (hurt.isNotEmpty) b.writeln('Marked "that hurt" in the last 30 days: ${hurt.join(', ')}. Go easy there.');
    final rec = await recordsLine();
    if (rec.isNotEmpty) b.writeln(rec);
    b.writeln(await weekLine());
    final st = await strengthLine();
    if (st.isNotEmpty) b.writeln(st);
    final moved = [for (final c in autoChanges.take(6)) if (c['undone'] != true) autoChangeText(c)];
    if (moved.isNotEmpty) b.writeln('Weights the app moved lately: ${moved.join('; ')}.');
    final mine = [for (final x in blockSwaps.values) if (x['plan'] == plan?.id) x];
    if (mine.isNotEmpty) {
      b.writeln('Swapped for a block: ${mine.map((x) {
        final u = DateTime.fromMillisecondsSinceEpoch(x['until'] as int);
        return '${lib.byId(x['orig'] as String)?.name} -> ${lib.byId(x['var'] as String)?.name} until ${u.year}-${u.month}-${u.day}';
      }).join('; ')}.');
    }
    if (lib.caution.isNotEmpty) b.writeln('Some exercises are left out for health reasons: do not add crunches, sit-ups, jumps or Olympic lifts, and no all-out sets.');
    if (b.isNotEmpty) b.writeln();
    return b.toString();
  }

  // ---------- coaching (batch 16) ----------
  List<Map<String, dynamic>> autoChanges = []; // F242: newest first {at, key, from, to, why, undone?}
  /// F244 swaps for a block (review 2, P1-3): key "<planId>:<variation id>" ->
  /// {plan, orig, var, pos: [[day, item], ...], until: ms}. Ended by date, only on that plan.
  Map<String, Map<String, dynamic>> blockSwaps = {};
  List<String> _blockDone = []; // notes from swaps that ended at the last reload
  String? tipOff; // the day the tip was put away

  Future<void> _loadCoaching() async {
    final a = await repo.kvGet('auto_changes');
    autoChanges = a == null ? [] : [for (final x in jsonDecode(a) as List) (x as Map).cast<String, dynamic>()];
    final b = await repo.kvGet('block_swaps');
    blockSwaps = b == null ? {} : {for (final e in (jsonDecode(b) as Map<String, dynamic>).entries) e.key: (e.value as Map).cast<String, dynamic>()};
    tipOff = await repo.kvGet('tip_off');
  }

  /// Every lift the workout moved, with the reason, for the change log (F242).
  Future<void> _logAutoChanges(Map<String, LiftState?> before, String sessionId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final add = <Map<String, dynamic>>[];
    final done = await repo.setsFor(sessionId);
    for (final e in before.entries) {
      final b = await repo.lift(e.key);
      if (b == null) continue;
      // a lift's first workout: it moved from the weight just lifted
      final mine = [for (final x in done) if (x.key == e.key && x.counts) x.kg];
      final a = e.value ?? (mine.isEmpty ? null : LiftState(exerciseId: e.key, workKg: mine.reduce((x, y) => x > y ? x : y), workReps: b.workReps));
      final moved = a != null && ((a.workKg - b.workKg).abs() > 0.01 || (a.tm ?? 0) != (b.tm ?? 0) || a.stage != b.stage || a.workReps != b.workReps);
      if (!moved) continue;
      add.add({'at': now, 'key': e.key, 'from': a.toJson(), 'to': b.toJson(), if (b.why != null) 'why': b.why});
    }
    if (add.isEmpty) return;
    autoChanges = [...add, ...autoChanges].take(100).toList();
    await repo.kvSet('auto_changes', jsonEncode(autoChanges));
  }

  /// "Squat 100 → 90 kg: -10%: 2 workouts in a row short of 5 reps".
  String autoChangeText(Map<String, dynamic> c) {
    final a = LiftState.fromJson((c['from'] as Map).cast<String, dynamic>()), b = LiftState.fromJson((c['to'] as Map).cast<String, dynamic>());
    final name = lib.byId((c['key'] as String).split('#').first)?.name ?? c['key'];
    String w(double kg) => '${fmtWeight(kg, unit)} ${unitLabel(unit)}';
    final what = [
      if ((a.workKg - b.workKg).abs() > 0.01) '${w(a.workKg)} → ${w(b.workKg)}',
      if ((a.tm ?? 0) != (b.tm ?? 0)) 'training max ${a.tm == null ? '-' : w(a.tm!)} → ${b.tm == null ? '-' : w(b.tm!)}',
      if (a.stage != b.stage) 'stage ${a.stage + 1} → ${b.stage + 1}',
      if (a.workReps != b.workReps) 'reps ${a.workReps ?? '-'} → ${b.workReps ?? '-'}',
    ].join(', ');
    return '$name: $what${c['why'] == null ? '' : '. ${c['why']}'}';
  }

  /// Puts a lift back to how it was before change [i], if nothing moved it since. False otherwise.
  Future<bool> undoAutoChange(int i) async {
    if (i < 0 || i >= autoChanges.length || autoChanges[i]['undone'] == true) return false;
    final c = autoChanges[i];
    final cur = await repo.lift(c['key'] as String);
    final to = LiftState.fromJson((c['to'] as Map).cast<String, dynamic>());
    if (cur == null || (cur.workKg - to.workKg).abs() > 0.01 || cur.tm != to.tm || cur.stage != to.stage) return false;
    await repo.saveLift(LiftState.fromJson((c['from'] as Map).cast<String, dynamic>()).copyWith(why: 'Put back by hand (Plan → Changes)'));
    autoChanges = [...autoChanges]..[i] = {...c, 'undone': true};
    await repo.kvSet('auto_changes', jsonEncode(autoChanges));
    if (programLifts.containsKey(c['key'])) programLifts[c['key'] as String] = (await repo.lift(c['key'] as String))!;
    notifyListeners();
    return true;
  }

  /// Lifts in the plan with no new best in 4+ weeks (F243).
  Future<List<(Exercise, Stall)>> stalls() async {
    final now = DateTime.now();
    final out = <(Exercise, Stall)>[];
    final ids = {for (final d in plan?.days ?? const <PlanDay>[]) for (final it in d.items) it.exerciseId};
    for (final id in ids) {
      final e = lib.byId(id);
      if (e == null || e.timed) continue;
      final st = stallOf(await repo.setsOf(id), e.bodyweight, now);
      if (st != null) out.add((e, st));
    }
    return out;
  }

  Future<Stall?> stallFor(Exercise e) async => stallOf(await repo.setsOf(e.id), e.bodyweight, DateTime.now());

  /// Research 3 #10: the sets of the plan's weighted lifts (not bodyweight, assisted or timed), for
  /// the strength and body weight chart.
  Future<Map<String, List<SetLog>>> strengthLiftSets() async {
    final ids = {for (final d in plan?.days ?? const <PlanDay>[]) for (final it in d.items) it.exerciseId};
    return {
      for (final id in ids)
        if (lib.byId(id) case final e? when !e.bodyweight && !e.assisted && !e.timed) id: await repo.setsOf(id),
    };
  }

  /// Research 3 #4: what is behind a stall: falling body weight, or too few weekly sets.
  Future<StallCause> stallCauseFor(Exercise e) async {
    final now = DateTime.now();
    return stallCause(e, body: await bodySeries(), recent: await repo.setsSince(now.subtract(const Duration(days: 28))), lib: lib, profile: profile, now: now);
  }

  /// The closest variation for a stuck lift, ranked (F244/F245).
  Exercise? variationFor(Exercise e) {
    final pr = profile;
    if (pr == null) return null;
    final used = {for (final d in plan?.days ?? const <PlanDay>[]) for (final it in d.items) it.exerciseId};
    final c = rankSwaps(e, lib.swapsFor(e, pr.have, pr.avoid, items: pr.items).where((x) => !used.contains(x.id)), avoid: {...pr.avoid, ...soreToday}, favs: lib.favs);
    return c.isEmpty ? null : c.first.$1;
  }

  /// A stuck lift is swapped for a variation for [weeks] weeks, then comes back (F244).
  /// The places in the current plan a block swap may change: plain items of that lift. A
  /// program's % sets keep their own lift (its training max and rule belong to it).
  List<List<int>> blockSwapPlaces(String id) {
    final pl = plan;
    if (pl == null) return const [];
    return [
      for (var d = 0; d < pl.days.length; d++)
        for (var i = 0; i < pl.days[d].items.length; i++)
          if (pl.days[d].items[i].exerciseId == id && pl.days[d].items[i].tier.isEmpty && !(pl.days[d].items[i].perSet?.any((x) => x.pct != null) ?? false)) [d, i]
    ];
  }

  /// A swap for a block of this lift in the current plan, if any.
  Map<String, dynamic>? blockSwapOf(String origId) => blockSwaps.values.where((x) => x['plan'] == plan?.id && x['orig'] == origId).firstOrNull;

  Future<Exercise?> swapForBlock(String id, {int weeks = 4}) async {
    final e = lib.byId(id), pl = plan;
    if (e == null || pl == null) return null;
    final pos = blockSwapPlaces(id);
    if (pos.isEmpty) return null; // only program % sets: nothing to swap
    final v = variationFor(e);
    if (v == null) return null;
    final days = [for (final d in pl.days) [...d.items]];
    for (final p in pos) {
      days[p[0]][p[1]] = days[p[0]][p[1]].copyWith(exerciseId: v.id);
    }
    await savePlanEdits(pl.copyWith(days: [for (var d = 0; d < pl.days.length; d++) pl.days[d].copyWith(items: days[d])]));
    blockSwaps = {
      ...blockSwaps,
      '${pl.id}:${v.id}': {'plan': pl.id, 'orig': id, 'var': v.id, 'pos': pos, 'until': DateTime.now().add(Duration(days: 7 * weeks)).millisecondsSinceEpoch},
    };
    await repo.kvSet('block_swaps', jsonEncode(blockSwaps));
    notifyListeners();
    return v;
  }

  /// Swaps of the plan in use whose time is up go back, at their own places only. Swaps of other
  /// plans wait until that plan is in use again.
  Future<void> _endBlockSwaps() async {
    final pl0 = plan;
    if (pl0 == null) return;
    // swaps saved before P1-3 had no plan. Never rewrite from them (review 4, P1-2): even one plan
    // with the variation may have it on purpose. The entry is dropped with a plain note.
    if (blockSwaps.values.any((x) => x['plan'] == null)) {
      final plans = [pl0, ...await repo.oldPlans()];
      final kept = <String, Map<String, dynamic>>{};
      for (final e in blockSwaps.entries) {
        if (e.value['plan'] != null) {
          kept[e.key] = e.value;
          continue;
        }
        final v = e.key, orig = e.value['orig'] as String;
        bool has(Plan p, String id) => p.days.any((d) => d.items.any((it) => it.exerciseId == id && it.tier.isEmpty));
        final match = [for (final p in plans) if (has(p, v) && !has(p, orig)) p];
        if (match.length == 1) {
          programNotes = [
            ...programNotes,
            'An earlier 4-week swap (${lib.byId(orig)?.name ?? orig} → ${lib.byId(v)?.name ?? v}) may still be in your plan "${match.single.name}". Change it back there if you want.',
          ];
        } else {
          programNotes = [
            ...programNotes,
            'An earlier 4-week swap (${lib.byId(orig)?.name ?? orig} → ${lib.byId(v)?.name ?? v}) could not be matched to a plan; change it back in Plan if you want.',
          ];
        }
      }
      blockSwaps = kept;
      await repo.kvSet('block_swaps', jsonEncode(blockSwaps));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = [for (final e in blockSwaps.entries) if (e.value['plan'] == pl0.id && now >= (e.value['until'] as int)) e];
    if (due.isEmpty) return;
    final days = [for (final d in pl0.days) [...d.items]];
    for (final e in due) {
      final orig = e.value['orig'] as String, v = e.value['var'] as String;
      for (final p in (e.value['pos'] as List).cast<List>()) {
        final d = p[0] as int, i = p[1] as int;
        if (d < days.length && i < days[d].length && days[d][i].exerciseId == v) days[d][i] = days[d][i].copyWith(exerciseId: orig);
      }
      _blockDone.add('Block done: back to ${lib.byId(orig)?.name ?? orig} after ${lib.byId(v)?.name ?? v}');
    }
    blockSwaps = {...blockSwaps}..removeWhere((k, _) => due.any((d) => d.key == k));
    await repo.kvSet('block_swaps', jsonEncode(blockSwaps));
    plan = pl0.copyWith(days: [for (var d = 0; d < pl0.days.length; d++) pl0.days[d].copyWith(items: days[d])]);
    await repo.savePlan(plan!);
    programNotes = [...programNotes, ..._blockDone];
  }

  /// What the workout going will do to each lift when finished (F247), without saving anything.
  /// Each line says if the lift goes up (1), stays (0) or comes down (-1). In a deload nothing
  /// moves, so it is one line (review 2, P2-5).
  Future<List<NextLine>> previewNext() async {
    final ses = session;
    if (ses == null) return const [];
    if (sessionDeload) return const [NextLine('Deload week: weights stay where they are.', 0)];
    final done = await repo.setsFor(ses.id);
    final out = <NextLine>[];
    for (final it in ses.day.items) {
      final e = lib.byId(it.exerciseId);
      final sets = [for (final x in done) if (x.key == liftKey(it) && x.counts) x];
      if (e == null || sets.isEmpty || ruleFor(plan?.program, it) != null) continue;
      final prev = await repo.lift(liftKey(it)) ?? LiftState(exerciseId: liftKey(it), workKg: sets.map((x) => x.kg).reduce((a, b) => a > b ? a : b), workReps: e.bodyweight ? it.repLow : null);
      final nx = nextLiftBy(prev, e, sets, unitFor(e.id), repLow: it.repLow, repHigh: it.repHigh, histBest: await _bestMax(e.id));
      final ch = nx.workKg > prev.workKg + 0.01 || (nx.workReps ?? 0) > (prev.workReps ?? 0) ? 1 : (nx.workKg < prev.workKg - 0.01 ? -1 : 0);
      if (nx.why != null) out.add(NextLine('${e.name}: ${nx.why}', ch));
    }
    return out;
  }

  /// One change for next week (F248), worked out without the AI: a stuck lift, a muscle far from
  /// its range, or fewer workouts than planned. Null when all is on track.
  /// [shown]: the lift whose Stuck card is on screen (that advice is not said twice, P3-N3).
  Future<String?> weeklySuggestion({String? shown}) async {
    if (plan == null) return null;
    final st = [for (final x in await stalls()) if (x.$1.id != shown) x];
    if (st.isNotEmpty) {
      final (e, s) = st.first;
      return '${e.name} has had no new best in ${s.weeks} weeks. Swap it for a variation for 4 weeks (Progress → ${e.name}).';
    }
    final now = DateTime.now();
    final log = await repo.setsSince(now.subtract(const Duration(days: 8)));
    final days = {for (final x in log) if (x.at != null) DateTime(x.at!.year, x.at!.month, x.at!.day)}.length;
    final want = profile?.weekdays.isNotEmpty ?? false ? profile!.weekdays.length : (profile?.days ?? plan!.daysPerWeek);
    final older = (await repo.setsSince(now.subtract(const Duration(days: 30)))).any((x) => x.at != null && now.difference(x.at!).inDays > 8);
    if (older && days > 0 && days < want - 1) return 'You trained $days of $want days in the last 8 days. A ${days + 1}-day plan may fit your week better (Plan → Make my plan).';
    final w = weeklyMuscles(log, lib, now, 1).sets;
    for (final m in priorityMuscles) {
      final v = w[m]?.first ?? 0;
      final t = muscleTarget(m, profile);
      if (days >= 2 && v + 2 < t.lo) return '${muscleName(m)} got ${fmtSets(v)} sets against a range of ${t.lo}-${t.hi}. Add an exercise or a set or two for it.';
      if (v > t.mrv) return '${muscleName(m)} got ${fmtSets(v)} sets, more than most people recover from (${t.mrv}). Take a few sets off.';
    }
    return null;
  }

  /// Sets that broke a record when they were done (History medals, F269).
  Future<Set<String>> medalsFor(Iterable<String> exerciseIds) async {
    final out = <String>{};
    for (final id in exerciseIds) {
      final e = lib.byId(id);
      if (e != null) out.addAll(medalSets(recordHistory(await repo.setsOf(id), e)));
    }
    return out;
  }

  /// The top records of the most-done lifts, for the AI (one line).
  Future<String> recordsLine() async {
    final parts = <String>[];
    for (final id in (await repo.loggedExercises()).take(6)) {
      final e = lib.byId(id);
      if (e == null) continue;
      final cur = currentRecords(recordHistory(await repo.setsOf(id), e));
      final k = recordKinds(e, const []).first;
      final r = cur[k];
      if (r != null) parts.add('${e.name} ${recordLabel[k]!.toLowerCase()} ${recordText(r, unit, bodyweight: e.bodyweight)} (${r.at.year}-${r.at.month}-${r.at.day})');
    }
    return parts.isEmpty ? '' : 'Records: ${parts.join('; ')}.';
  }

  // ---------- reports, streaks, goals, badges (batch 18) ----------

  /// Workouts a week the plan asks for (the weekly goal ring and the week streak, F292/F293).
  /// Weekdays set, else a program's own days a week, else the setup's days (review 3, P2-8).
  int get perWeekGoal {
    if ((profile?.weekdays ?? const []).isNotEmpty) return profile!.weekdays.length;
    final pl = plan;
    if (pl != null && pl.program != null) return pl.weeksPerCycle > 1 ? pl.daysPerWeek : (templateById(pl.program!.id)?.days ?? pl.daysPerWeek);
    return profile?.days ?? 3;
  }

  /// Every finished workout, oldest first, with its length and planned sets.
  /// Lengths leave out paused time (A3).
  Future<List<Workout>> workouts() async => workoutsOf(await repo.history(limit: 100000), await repo.pausedMsAll());

  /// [workouts] from finished workouts already read (newest first) and their paused time: Reports
  /// reads the history once, not twice (wave 3 B).
  List<Workout> workoutsOf(List<Session> history, Map<String, int> paused) => [
        for (final h in history.reversed)
          Workout(h.id, h.started, activeMinutes(h.started, h.finished, paused[h.id] ?? 0), plannedSets: h.day.items.fold(0, (a, it) => a + it.sets))
      ];

  Future<List<SetLog>> allSets() => repo.setsSince(DateTime(2000));

  /// Every finished workout, oldest first, with its start and length but no planned sets, so the
  /// days' JSON is not read (item #6: years of history on a cheap phone). Enough for the week
  /// strip, streaks, counts and badges, which read only the start; [since] keeps the newer ones.
  Future<List<Workout>> workoutDates({DateTime? since}) async {
    final paused = await repo.pausedMsAll();
    return [for (final (id, st, fin) in await repo.workoutTimes(since: since)) Workout(id, st, activeMinutes(st, fin, paused[id] ?? 0))];
  }

  /// Workouts and counted sets of this week and last week, Monday to today, as [weekReports]
  /// counts them; reads only the weeks it compares (back to 4 weeks ago), not all history. Only
  /// counts: a report's records need every earlier set, so no [Report] leaves here (item #6).
  Future<({int workouts, int sets, int lastWorkouts, int lastSets})> weekCounts(DateTime now) async {
    final from = addDays(weekOf(now), -28);
    final (a, b, _) = weekReports(now, await workoutDates(since: from), await repo.setsOfWorkoutsSince(from), lib);
    return (workouts: a.workouts, sets: a.sets, lastWorkouts: b.workouts, lastSets: b.sets);
  }

  Future<List<(DateTime, double)>> bodySeries() async => [for (final b in await repo.bodyLog()) if (b.$3 != null) (b.$2, b.$3!)];

  // personal goals (F294-F296), kv 'aims'
  List<Aim> aims = [];

  Future<void> _loadAims() async {
    final a = await repo.kvGet('aims');
    aims = a == null ? [] : [for (final x in jsonDecode(a) as List) Aim.fromJson((x as Map).cast<String, dynamic>())];
  }

  Future<void> addAim(String kind, double target, {String exercise = '', DateTime? by}) async {
    final start = (await aimSeries(Aim(id: '', kind: kind, exercise: exercise, target: target, start: 0, created: DateTime.now()))).lastOrNull?.v ?? 0;
    aims = [...aims, Aim(id: '${DateTime.now().microsecondsSinceEpoch}', kind: kind, exercise: exercise, target: target, start: start, created: DateTime.now(), by: by)];
    await repo.kvSet('aims', jsonEncode([for (final a in aims) a.toJson()]));
    notifyListeners();
  }

  /// Removes a goal; returns it and its place, so Undo can put it back (review 3, P3-N14).
  Future<(int, Aim)?> removeAim(String id) async {
    final i = aims.indexWhere((a) => a.id == id);
    if (i < 0) return null;
    final gone = aims[i];
    aims = [for (final a in aims) if (a.id != id) a];
    await repo.kvSet('aims', jsonEncode([for (final a in aims) a.toJson()]));
    notifyListeners();
    return (i, gone);
  }

  /// Undo of [removeAim]: the goal back at its place, as it was (start and dates kept).
  Future<void> restoreAim(int i, Aim a) async {
    aims = [...aims]..insert(i.clamp(0, aims.length), a);
    await repo.kvSet('aims', jsonEncode([for (final x in aims) x.toJson()]));
    notifyListeners();
  }

  /// A goal's value over time: e1RM per workout, body weight, best reps, or this month's volume.
  Future<List<Pt>> aimSeries(Aim a) async {
    switch (a.kind) {
      case 'lift':
        return seriesOf(await repo.setsOf(a.exercise), ChartKind.e1rm);
      case 'reps':
        return seriesOf(await repo.setsOf(a.exercise), ChartKind.e1rm, bodyweight: true);
      case 'body':
        final b = await bodySeries()
          ..sort((x, y) => x.$1.compareTo(y.$1));
        return [for (final x in b) Pt(x.$1, x.$2, '')];
      case 'volume':
        final now = DateTime.now();
        final from = DateTime(now.year, now.month);
        final v = (await repo.setsSince(from)).where((x) => x.counts).fold<double>(0, (s, x) => s + x.kg * x.reps);
        return [Pt(now, v / 1000, '')];
    }
    return const [];
  }

  /// Badges not seen before; marks them seen (F297).
  Future<List<Award>> _newBadges() async {
    final seenRaw = await repo.kvGet('badges_seen');
    final seen = seenRaw == null ? <String>{} : {for (final x in jsonDecode(seenRaw) as List) x as String};
    final ws = await workoutDates();
    final all = seenRaw == null ? badgesEarned(ws, await allSets(), lib, perWeek: perWeekGoal, away: awayWeeks) : await badgesNotSeen(ws, seen);
    // the first look with older history: what was earned before counts as seen, silently
    if (seenRaw == null && ws.length > 1) {
      await repo.kvSet('badges_seen', jsonEncode([for (final b in all) b.id]));
      return const [];
    }
    final fresh = [for (final b in all) if (!seen.contains(b.id)) b];
    if (fresh.isNotEmpty) await repo.kvSet('badges_seen', jsonEncode([...seen, ...fresh.map((b) => b.id)]));
    return fresh;
  }

  /// The badges earned, for finding the ones not [seen] yet, without reading every set (item #6):
  /// the kg lifted and the plate-club weights come from SQL; the record badge, once seen, is
  /// taken as earned (it adds nothing new), else worked out from all sets as before. Not seen
  /// badges come out exactly as [badgesEarned] gives them; seen ones may differ (they are seen).
  @visibleForTesting
  Future<List<Award>> badgesNotSeen(List<Workout> ws, Set<String> seen) async {
    final since = DateTime(2000); // as [allSets]
    var kg = await repo.liftedKgSince(since);
    List<SetLog>? sets;
    // SQLite sums in its own order: near a tonne badge, the same sum as Reports, set by set
    if (tonneBadgeKg.any((t) => (kg - t).abs() < 1)) {
      sets = await allSets();
      kg = sets.where((x) => x.counts).fold<double>(0, (a, x) => a + x.kg * x.reps);
    }
    var record = true;
    if (!seen.contains('pr')) {
      final byEx = <String, List<SetLog>>{};
      for (final x in sets ?? await allSets()) {
        (byEx[x.exerciseId] ??= []).add(x);
      }
      record = anyRecord(byEx, lib);
    }
    return badgesFrom(ws, liftedKg: kg, record: record, tops: await repo.topKgSince(plateLifts, since), perWeek: perWeekGoal, away: awayWeeks);
  }

  /// This week for the AI (one line): workouts, sets and volume against last week.
  Future<String> weekLine() async {
    final w = await weekCounts(DateTime.now());
    return 'This week: ${w.workouts} of $perWeekGoal workouts, ${w.sets} sets (last week ${w.lastWorkouts} workouts, ${w.lastSets} sets); week streak ${weekStreak(await workoutDates(), DateTime.now(), perWeek: perWeekGoal, away: awayWeeks)}.'
        '${aims.isEmpty ? '' : ' Goals: ${(await Future.wait([for (final g in aims) _aimWords(g)])).join('; ')}.'}';
  }

  /// A goal for the AI: what, with its unit, how far along, and by when (review 3, P3-N17).
  Future<String> _aimWords(Aim g) async {
    final st = aimState(g, await aimSeries(g), DateTime.now());
    final what = switch (g.kind) {
      'reps' => '${lib.byId(g.exercise)?.name ?? g.exercise} ${fmtNum(g.target)} reps',
      'volume' => '${fmtNum(g.target)} t lifted a month',
      'body' => 'body weight ${fmtWeight(g.target, unit)} ${unitLabel(unit)}',
      _ => '${lib.byId(g.exercise)?.name ?? g.exercise} ${fmtWeight(g.target, unit)} ${unitLabel(unit)} est. 1-rep max',
    };
    final by = g.by == null ? '' : ', by ${g.by!.year}-${g.by!.month.toString().padLeft(2, '0')}-${g.by!.day.toString().padLeft(2, '0')}';
    return '$what (${st.reached ? 'reached' : '${(st.done * 100).round()}% there'}$by)';
  }

  /// What the Export screen opens on, when the AI picked it (batch 20). Only a choice on screen:
  /// the AI can never save or send a file.
  ExportKind? exportPreset;

  // ---------- body and strength scores (batch 19) ----------
  List<Tape> tape = []; // F301, kv 'tape'
  List<Map<String, dynamic>> photos = []; // F302, kv 'photos': {id, at}; files in the app's own folder

  Future<void> _loadBody19() async {
    final t0 = await repo.kvGet('tape');
    tape = t0 == null ? [] : [for (final x in jsonDecode(t0) as List) Tape.fromJson((x as Map).cast<String, dynamic>())];
    final ph = await repo.kvGet('photos');
    photos = ph == null ? [] : [for (final x in jsonDecode(ph) as List) (x as Map).cast<String, dynamic>()];
    _sweepPhotos();
  }

  /// Photo files no list entry points at are deleted (review 4, P1-1: older restores left them).
  void _sweepPhotos() {
    try {
      final d = Directory(photoDir);
      if (!d.existsSync()) return;
      final listed = {for (final x in photos) '${x['id']}.img'};
      for (final f in d.listSync().whereType<File>()) {
        if (!listed.contains(p.basename(f.path))) f.deleteSync();
      }
    } catch (_) {}
  }

  /// The picker's own copies of picked files (review 4, P2-2). Tests swap it out.
  static Future<void> Function() clearPicked = FilePicker.clearTemporaryFiles;

  Future<void> _clearPicked() async {
    try {
      await clearPicked();
    } catch (_) {}
  }

  Future<void> addTape(String part, double cm, {String side = ''}) async {
    tape = [...tape, Tape(DateTime.now(), part, side, cm)];
    await repo.kvSet('tape', jsonEncode([for (final x in tape) x.toJson()]));
    notifyListeners();
  }

  /// Puts a removed measurement back at its place (Undo, review 4 P2-8).
  Future<void> insertTape(int i, Tape t) async {
    tape = [...tape]..insert(i.clamp(0, tape.length), t);
    await repo.kvSet('tape', jsonEncode([for (final x in tape) x.toJson()]));
    notifyListeners();
  }

  Future<void> removeTape(int i) async {
    tape = [...tape]..removeAt(i);
    await repo.kvSet('tape', jsonEncode([for (final x in tape) x.toJson()]));
    notifyListeners();
  }

  /// Your own photos of machines and exercises (wave 2 C18), kept like the progress photos.
  late final ExPhotos exPhotos = ExPhotos(repo, p.join(packs.dir, 'ex_photos'), notifyListeners);

  /// Progress photos live only in the app's own folder: never the gallery, never the AI (F302).
  String get photoDir => p.join(packs.dir, 'photos');

  String photoPath(Map<String, dynamic> ph) => p.join(photoDir, '${ph['id']}.img');

  Future<void> addPhoto(List<int> bytes, {DateTime? at}) async {
    final id = '${DateTime.now().microsecondsSinceEpoch}';
    await Directory(photoDir).create(recursive: true);
    final f = File(p.join(photoDir, '$id.img'));
    await f.writeAsBytes(bytes, flush: true);
    photos = [...photos, {'id': id, 'at': (at ?? DateTime.now()).millisecondsSinceEpoch}];
    await repo.kvSet('photos', jsonEncode(photos));
    await _clearPicked();
    notifyListeners();
  }

  Future<void> removePhoto(String id) async {
    final ph = photos.where((x) => x['id'] == id).firstOrNull;
    if (ph == null) return;
    try {
      await File(photoPath(ph)).delete();
    } catch (_) {}
    photos = [for (final x in photos) if (x['id'] != id) x];
    await repo.kvSet('photos', jsonEncode(photos));
    await _clearPicked();
    notifyListeners();
  }

  /// The body weight now: the newest weigh-in, else the setup answer.
  double? get bodyKgNow => latestBodyKg ?? profile?.bodyKg;
  bool get female => profile?.sex == 'f';

  /// Best est. 1-rep max per main lift in the last 90 days (current strength, F305-F309).
  Future<Map<String, double>> mainMaxes() async => (await mainLifts()).$1;

  /// The 90-day best est. 1-rep max per main lift, and how many workouts it is from (P2-7).
  Future<(Map<String, double>, Map<String, int>)> mainLifts() async {
    final since = DateTime.now().subtract(const Duration(days: 90));
    final out = <String, double>{};
    final n = <String, int>{};
    for (final id in levelLifts) {
      final s = [for (final x in await repo.setsOf(id)) if (x.at != null && x.at!.isAfter(since)) x];
      final pts = seriesOf(s, ChartKind.e1rm);
      if (pts.isNotEmpty) out[id] = pts.map((x) => x.v).reduce((a, b) => a > b ? a : b);
      n[id] = {for (final x in s) if (x.counts) x.sessionId}.length;
    }
    return (out, n);
  }

  /// "deadlift low next to back squat (ratio 0.85, usual 1.2)" for the AI (P2-7).
  String ratioWords((String, String, double, double) x) =>
      '${(lib.byId(x.$1)?.name ?? x.$1).toLowerCase()} low next to ${(lib.byId(x.$2)?.name ?? x.$2).toLowerCase()} (ratio ${x.$3.toStringAsFixed(2)}, usual ${x.$4.toStringAsFixed(2)})';

  /// One line for the AI: the strength score, levels and a lagging lift.
  Future<String> strengthLine() async {
    final bw = bodyKgNow;
    if (bw == null) return '';
    final (m, nw) = await mainLifts();
    if (m.isEmpty) return '';
    final lv = [
      for (final e in m.entries)
        () {
          final (l, _, _) = strengthLevelOf(e.key, e.value, bw, female: female);
          return '${lib.byId(e.key)?.name} ${l < 0 ? 'below beginner' : levelNames5[l].toLowerCase()}';
        }()
    ];
    final lag = laggingLifts(m, workouts: nw);
    return 'Strength score ${strengthScore(m, bw, female: female)}/100 (${lv.join(', ')})${lag.isEmpty ? '' : '; ${ratioWords(lag.first)}'}.';
  }

  // ---------- Progress dashboard (F264) ----------
  List<String> dash = const ['week_workouts', 'week_volume', 'records_month'];

  Future<void> _loadDash() async {
    final d = await repo.kvGet('dash');
    if (d != null) dash = [for (final x in jsonDecode(d) as List) if (dashTiles.containsKey(x)) x as String];
  }

  Future<void> setDash(List<String> tiles) async {
    dash = [for (final x in tiles) if (dashTiles.containsKey(x)) x];
    await repo.kvSet('dash', jsonEncode(dash));
    notifyListeners();
  }

  Future<void> hideTip() async {
    tipOff = _day(DateTime.now());
    await repo.kvSet('tip_off', tipOff!);
    notifyListeners();
  }

  // ---------- a beginner's first weeks (research 2, batch D) ----------
  /// The day the first setup was finished on this phone. Null on installs set up before batch D:
  /// they keep the app as it was (no day-ordered tips, no first-week cards).
  DateTime? startDay;
  bool missedCard = false; // research 2 #8: a kind word after the first missed planned day (once)
  ({int workouts, int sets})? week1Card; // research 2 #9: "Week 1 done" (once)

  /// Days since [startDay] (0 = the setup day), or null.
  int? get daysSinceStart {
    final d = startDay;
    if (d == null) return null;
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day).difference(d).inDays;
  }

  /// Research 2 #7: the first 14 days' tips come in order from the setup day; null after that
  /// (or on an older install), and the tip of the day takes over.
  String? get firstTip {
    final d = daysSinceStart;
    return d == null || d < 0 || d >= firstTips.length ? null : firstTips[d];
  }

  /// Notes the setup day once (the first setup of a new install).
  Future<void> markStart() async {
    if (await repo.kvGet('start_day') != null) return;
    final n = DateTime.now();
    startDay = DateTime(n.year, n.month, n.day);
    await repo.kvSet('start_day', dateKey(startDay!));
  }

  /// A planned day was missed and nothing has been done since: with set weekdays, one of them
  /// after the setup day with no workout on it or later; without, a gap longer than the plan's
  /// rhythm (3 a week: more than 4 days). [workouts]: the start times, oldest first.
  static bool missedPlannedDay({required DateTime start, required DateTime today, required List<DateTime> workouts, required List<int> weekdays, required int perWeek}) {
    DateTime dayOf(DateTime t) => DateTime(t.year, t.month, t.day);
    final last = workouts.isEmpty ? null : dayOf(workouts.last);
    if (last != null && !last.isBefore(today)) return false; // trained today
    if (weekdays.isNotEmpty) {
      for (var d = dayOf(start).add(const Duration(days: 1)); d.isBefore(today); d = d.add(const Duration(days: 1))) {
        if (!weekdays.contains(d.weekday)) continue;
        if (last == null || last.isBefore(d)) return true;
      }
      return false;
    }
    final gap = (7 / perWeek.clamp(1, 7)).ceil() + 1;
    return today.difference(last ?? dayOf(start)).inDays > gap;
  }

  Future<void> _loadFirstWeeks() async {
    final sd = await repo.kvGet('start_day');
    startDay = sd == null ? null : DateTime.tryParse(sd);
    missedCard = false;
    week1Card = null;
    final d = daysSinceStart;
    if (startDay == null || d == null || d > 28 || plan == null) return; // the first weeks only
    final seen = jsonDecode(await repo.kvGet('first_weeks') ?? '{}') as Map<String, dynamic>;
    final times = await repo.workoutTimes(since: startDay);
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    if (seen['missed'] != true) {
      missedCard = missedPlannedDay(start: startDay!, today: today, workouts: [for (final t in times) t.$2], weekdays: profile?.weekdays ?? const [], perWeek: plan!.daysPerWeek);
    }
    final weekEnd = startDay!.add(const Duration(days: 7));
    final first = [for (final t in times) if (t.$2.isBefore(weekEnd)) t.$1];
    if (seen['week1'] != true && d <= 21 && first.isNotEmpty && (!today.isBefore(weekEnd) || first.length >= plan!.daysPerWeek)) {
      var sets = 0;
      for (final id in first) {
        sets += (await repo.setsFor(id)).where((x) => x.counts).length;
      }
      week1Card = (workouts: first.length, sets: sets);
    }
  }

  /// Puts a first-weeks card away for good ('missed' or 'week1').
  Future<void> hideFirstWeeksCard(String which) async {
    final seen = jsonDecode(await repo.kvGet('first_weeks') ?? '{}') as Map<String, dynamic>;
    await repo.kvSet('first_weeks', jsonEncode({...seen, which: true}));
    if (which == 'missed') missedCard = false;
    if (which == 'week1') week1Card = null;
    notifyListeners();
  }

  // ---------- staying with it (research 3 #2-#10, batch E) ----------

  /// Weeks marked away (holiday, ill) by their Mondays (kv 'away_weeks', dates): they neither
  /// break nor count towards the week streak, and a break over them is a planned one (#3).
  Set<DateTime> awayWeeks = {};

  /// A lighter week for one lift (#4, from the Stuck card): exercise -> its workouts left at 90 %
  /// (kv 'light'). Its weight and progress stay where they were through them.
  Map<String, int> light = {};

  /// The "Welcome back" card (#2): days since the last workout, the cut today's lifts start with
  /// (0 = none), whether the break was marked away, and up to 3 old weights (name, kg).
  ({int days, int pct, bool planned, List<(String, double)> old, String lastId})? welcomeBack;

  /// A closed month or year to look back on (#7), until it is opened or put away.
  ({String key, String title, DateTime from, DateTime to, int workouts})? recapCard;

  /// The last finished workout's start (the "been a while" notification, #5).
  DateTime? lastWorkoutAt;

  static const welcomeBackDays = 10;
  static const beenAWhileDays = 10;
  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  /// The one message card Today shows at a time, by priority: welcome back, a missed day (batch
  /// D), week 1 done (batch D), a closed month or year. Null: none.
  String? get messageCard => welcomeBack != null
      ? 'back'
      : missedCard
          ? 'missed'
          : week1Card != null
              ? 'week1'
              : recapCard != null
                  ? 'recap'
                  : null;

  /// The share of the old weight to start at after [away] days (see [backStart]); a planned
  /// break (weeks marked away) is cut one step less (#3).
  static double backShare(int away, {bool planned = false}) {
    final f = backStart(away);
    return planned && f < 1 ? ((f / backStep).round() + 1) * backStep : f;
  }

  /// A week marked away lies (partly) between [from] and [to].
  bool awayBetween(DateTime from, DateTime to) => awayWeeks.any((w) => w.isBefore(to) && addDays(w, 7).isAfter(from));

  /// Marks the week of [day] away (or not) (#3).
  Future<void> setAway(DateTime day, bool on) async {
    final w = weekOf(day);
    awayWeeks = on ? {...awayWeeks, w} : {for (final x in awayWeeks) if (x != w) x};
    await repo.kvSet('away_weeks', jsonEncode([for (final x in awayWeeks.toList()..sort()) dateKey(x)]));
    await _loadStaying();
    notifyListeners();
  }

  Future<void> _loadStaying() async {
    final aw = await repo.kvGet('away_weeks');
    awayWeeks = aw == null ? {} : {for (final x in jsonDecode(aw) as List) if (x is String && DateTime.tryParse(x) != null) weekOf(DateTime.parse(x))};
    final li = await repo.kvGet('light');
    light = li == null ? {} : {for (final e in (jsonDecode(li) as Map<String, dynamic>).entries) if (e.value is int) e.key: e.value as int};
    welcomeBack = null;
    recapCard = null;
    final last = (await repo.history(limit: 1)).firstOrNull;
    lastWorkoutAt = last?.started;
    final now = DateTime.now();
    if (last != null && session == null && plan != null) {
      final days = dayOf(now).difference(dayOf(last.started)).inDays;
      if (days >= welcomeBackDays && await repo.kvGet('welcome_seen') != last.id) welcomeBack = await _welcomeBack(days, last);
    }
    recapCard = await recapDue(now);
    _scheduleBeenAWhile();
  }

  Future<({int days, int pct, bool planned, List<(String, double)> old, String lastId})> _welcomeBack(int days, Session last) async {
    final now = DateTime.now();
    var pct = 0;
    final old = <(String, double)>[];
    for (final it in today?.items ?? const <PlanItem>[]) {
      final e = lib.byId(it.exerciseId);
      if (e == null || e.assisted || e.timed) continue;
      final r = back[e.id];
      if (r?['off'] == true) continue;
      final st = await repo.lift(liftKey(it));
      if (st?.updated == null) continue;
      final f = r != null ? (r['f'] as num).toDouble() : backShare(now.difference(st!.updated!).inDays, planned: awayBetween(st.updated!, now));
      if (f < 1) pct = math.max(pct, ((1 - f) * 100).round());
      final kg = r != null ? (r['pre'] as num).toDouble() : st!.workKg;
      if (!e.bodyweight && kg > 0 && old.length < 3) old.add((e.name, kg));
    }
    return (days: days, pct: pct, planned: awayBetween(last.started, now), old: old, lastId: last.id);
  }

  /// In the first 10 days of a month: last month (in January: last year), once it had 3 or more
  /// workouts and its recap was not opened or put away yet.
  @visibleForTesting
  Future<({String key, String title, DateTime from, DateTime to, int workouts})?> recapDue(DateTime now) async {
    if (now.day > 10) return null;
    final year = now.month == 1;
    final from = year ? DateTime(now.year - 1) : DateTime(now.year, now.month - 1);
    final to = year ? DateTime(now.year) : DateTime(now.year, now.month);
    final key = year ? '${from.year}' : '${from.year}-${from.month.toString().padLeft(2, '0')}';
    if (await repo.kvGet('recap_seen') == key) return null;
    final n = (await repo.workoutTimes(since: from)).where((t) => t.$2.isBefore(to)).length;
    if (n < 3) return null;
    return (key: key, title: year ? '${from.year}' : '${_months[from.month - 1]} ${from.year}', from: from, to: to, workouts: n);
  }

  /// The recap card opened or put away: not shown again for that month or year.
  Future<void> hideRecapCard() async {
    final r = recapCard;
    if (r != null) await repo.kvSet('recap_seen', r.key);
    recapCard = null;
    notifyListeners();
  }

  /// The welcome back card put away (until the next long break).
  Future<void> hideWelcomeBack() async {
    final w = welcomeBack;
    if (w != null) await repo.kvSet('welcome_seen', w.lastId);
    welcomeBack = null;
    notifyListeners();
  }

  /// "Not lighter" on the welcome back card: every lift of the plan starts at its old weight
  /// ([clearBack] for all of them) and the card goes.
  Future<void> notLighter() async {
    final ids = {
      for (final d in plan?.days ?? const <PlanDay>[]) for (final it in d.items) it.exerciseId,
      for (final it in today?.items ?? const <PlanItem>[]) it.exerciseId,
    };
    back = {...back, for (final id in ids) id: {'off': true}};
    await repo.kvSet('back', jsonEncode(back));
    await hideWelcomeBack();
  }

  /// Wave 2 B11 (Settings → Progression, off by default): each lift just done whose estimated max
  /// fell two workouts in a row (3% or more) gets the Stuck card's lighter week, before reps start
  /// being missed. Deload workouts and bad days are left out of the count; bodyweight, assisted
  /// and timed lifts, Keep my weights, and lifts already easing back are never changed. The notes
  /// for the finish screen.
  Future<List<String>> _maxDeloads(Set<String> did) async {
    final out = <String>[];
    for (final id in did) {
      final e = lib.byId(id);
      if (e == null || e.bodyweight || e.assisted || e.timed || (light[id] ?? 0) > 0 || methodFor(id) == 'keep') continue;
      if (back[id] != null || ((ramp[id]?['n'] as int?) ?? 0) > 0) continue;
      final sets = await repo.setsOf(id);
      final order = <String>[];
      for (final x in sets) {
        if (!order.contains(x.sessionId)) order.add(x.sessionId);
      }
      final keep = <String>{};
      for (final sid in order.reversed) {
        if (keep.length >= 3) break;
        final fl = await repo.kvGet('flags:$sid');
        final f = fl == null ? const <String, dynamic>{} : jsonDecode(fl) as Map<String, dynamic>;
        if (f['deload'] == true || f['excuse'] == true) continue;
        keep.add(sid);
      }
      if (!maxFalling(sessionBests([for (final x in sets) if (keep.contains(x.sessionId)) x]))) continue;
      await lighterWeek(id);
      out.add('${e.name}: estimated max fell two workouts in a row, so its next workouts this week are 10% lighter (progress stays)');
    }
    return out;
  }

  /// One tap on the Stuck card (#4): this lift's next workouts this week at 90 %, progress kept.
  Future<void> lighterWeek(String exId) async {
    final n = (plan?.days.where((d) => d.items.any((it) => it.exerciseId == exId)).length ?? 1).clamp(1, 3);
    light = {...light, exId: n};
    await repo.kvSet('light', jsonEncode(light));
    notifyListeners();
  }

  Future<void> clearLight(String exId) async {
    light = {for (final e in light.entries) if (e.key != exId) e.key: e.value};
    await repo.kvSet('light', jsonEncode(light));
    notifyListeners();
  }

  /// When the "been a while" notification (#5) is due: [beenAWhileDays] days after [last] at
  /// [minutes] past midnight; a day in a week marked away moves to the Monday after. Null when
  /// there is no workout yet or the time has passed (the app is open: no need).
  static DateTime? beenAWhileAt(DateTime? last, int minutes, Set<DateTime> away, DateTime now) {
    if (last == null) return null;
    var at = DateTime(last.year, last.month, last.day + beenAWhileDays, minutes ~/ 60, minutes % 60);
    for (var i = 0; i < 104 && away.contains(weekOf(at)); i++) {
      final m = addDays(weekOf(at), 7);
      at = DateTime(m.year, m.month, m.day, minutes ~/ 60, minutes % 60);
    }
    return at.isAfter(now) ? at : null;
  }

  /// Sent from the phone only (no server); off by default, Settings → Reminders.
  void _scheduleBeenAWhile() {
    final at = settings.beenAWhile ? beenAWhileAt(lastWorkoutAt, settings.remindAt, awayWeeks, DateTime.now()) : null;
    notifier.scheduleBeenAWhile(at).ignore();
  }

  /// Research 2 #4: this workout's Easy / Good / Hard answers, lift key -> 'easy' | 'good' | 'hard'
  /// (kept as `catchup:<session id>`, so a killed app keeps them).
  Map<String, String> catchUps = {};

  /// A lift that the catch-up may move: a plain weighted lift on a plain way (not Keep my weights or
  /// a max-based way), no program rule, not easing back after a break or after "That hurt".
  bool _catchUpFits(Exercise e, PlanItem it) =>
      !e.bodyweight &&
      !e.assisted &&
      !e.timed &&
      it.perSet == null &&
      ruleFor(plan?.program, it) == null &&
      !const {'keep', 'russian80', 'pct_max', 'waves', 'top_rpe'}.contains(methodFor(e.id)) &&
      back[e.id] == null &&
      ((ramp[e.id]?['n'] as int?) ?? 0) == 0;

  /// Ask "How did it feel?" after [it]'s last set: the switch is on, the lift fits, it is not
  /// answered yet, and it is one of the lift's first [catchUpWorkouts] workouts.
  Future<bool> catchUpDue(PlanItem it) async {
    if (!settings.catchUp || session == null || sessionDeload || inDeload || catchUps.containsKey(liftKey(it))) return false;
    final e = lib.byId(it.exerciseId);
    if (e == null || !_catchUpFits(e, it)) return false;
    final before = {for (final x in await repo.setsOf(e.id)) if (x.counts && x.sessionId != session!.id) x.sessionId};
    return before.length < catchUpWorkouts;
  }

  Future<void> answerCatchUp(String key, String answer) async {
    if (session == null) return;
    catchUps = {...catchUps, key: answer};
    await repo.kvSet('catchup:${session!.id}', jsonEncode(catchUps));
    notifyListeners();
  }

  /// At the finish: the answered lifts' next weights (see [catchUpNext]); returns the lines for
  /// "After your last workout".
  Future<List<String>> _applyCatchUps(String sid, PlanDay day) async {
    final raw = await repo.kvGet('catchup:$sid');
    if (raw == null) return const [];
    final a = (jsonDecode(raw) as Map<String, dynamic>).cast<String, String>();
    final sets = await repo.setsFor(sid);
    final notes = <String>[];
    for (final it in day.items) {
      final key = liftKey(it);
      final ans = a[key];
      final e = lib.byId(it.exerciseId);
      if (ans == null || ans == 'good' || e == null || !_catchUpFits(e, it)) continue;
      final mine = [for (final x in sets) if (x.key == key && x.counts) x];
      final st = await repo.lift(key);
      if (mine.isEmpty || st == null) continue;
      final nx = catchUpNext(st, e, mine, ans, unitFor(e.id), repLow: it.repLow, repHigh: it.repHigh);
      if (nx == null) continue;
      await repo.saveLift(nx);
      notes.add('${e.name}: ${nx.why}');
    }
    return notes;
  }

  // ---------- gyms ----------
  List<Gym> gyms = [];
  String? gymId;
  Set<String> takenToday = {};

  Gym? get activeGym => gyms.where((g) => g.id == gymId).firstOrNull;

  static String _day(DateTime d) => '${d.year}-${d.month}-${d.day}';

  Future<void> _loadGyms() async {
    final g = await repo.kvGet('gyms');
    gyms = g == null ? [] : [for (final x in jsonDecode(g) as List) Gym.fromJson(x as Map<String, dynamic>)];
    gymId = await repo.kvGet('gym_active');
    if (activeGym == null) gymId = null;
    applySteps(); // #14: the gym's plates can set the barbell step
    final t = await repo.kvGet('taken');
    takenToday = {};
    if (t != null) {
      final j = jsonDecode(t) as Map<String, dynamic>;
      if (j['date'] == _day(DateTime.now())) takenToday = {for (final i in j['items'] as List) i as String};
    }
  }

  /// The setup answers with the active gym's real equipment (minus anything taken today).
  Profile? _withGym(Profile? pr) {
    lib.caution = cautionIds(pr?.pregnancy, lib);
    if (pr == null) return null;
    final g = activeGym;
    if (g == null) return pr.copyWith(clearItems: true);
    final items = g.items.difference(takenToday);
    return pr.copyWith(have: kindsOf(items), items: items);
  }

  Future<void> _saveGyms() async {
    await repo.kvSet('gyms', jsonEncode([for (final g in gyms) g.toJson()]));
    await repo.kvSet('gym_active', gymId ?? '');
    profile = _withGym(profile);
    applySteps(); // #14
    if (profile != null) await repo.saveProfile(profile!);
    notifyListeners();
  }

  /// Adds or updates [g]. The first gym (or [use]) becomes the one you are at.
  Future<void> saveGym(Gym g, {bool use = false}) async {
    final i = gyms.indexWhere((x) => x.id == g.id);
    if (i >= 0) {
      gyms[i] = g;
    } else {
      gyms.add(g);
    }
    if (use || gymId == null) gymId = g.id;
    await _saveGyms();
  }

  /// Switch gyms (null = none: the setup's equipment kinds decide again).
  Future<void> useGym(String? id) async {
    gymId = id;
    await _saveGyms();
  }

  Future<void> deleteGym(String id) async {
    gyms.removeWhere((g) => g.id == id);
    if (gymId == id) gymId = gyms.isEmpty ? null : gyms.first.id;
    await _saveGyms();
  }

  /// Bar, Smith bar and plates for plate maths: the gym's, or the standard set for the unit.
  /// A5: [pairs] = how many of each plate you own per side (null = plenty of each); [u] = the
  /// unit the plates are given in (a lift's own unit, A4), the app's by default.
  ({double bar, double smith, List<double> plates, Map<double, int>? pairs, double? trap, double? ez}) plateSetupIn([Unit? inUnit]) {
    final g = activeGym;
    final u = inUnit ?? unit;
    final std = u == Unit.lb ? defaultPlatesLb : defaultPlatesKg;
    List<double> pl = std;
    Map<double, int>? pairs;
    if (g?.plates != null && g!.plates!.isNotEmpty) {
      final from = g.platesUnit == 'kg' ? Unit.kg : Unit.lb;
      double conv(double x) => from == u ? x : toUnit(fromUnit(x, from), u);
      pl = [for (final x in g.plates!) conv(x)];
      if (g.pairs != null && g.pairs!.isNotEmpty) pairs = {for (final e in g.pairs!.entries) conv(e.key): e.value};
    }
    return (bar: g?.barKg ?? defaultBarKg(u), smith: g?.smithKg ?? 0, plates: pl, pairs: pairs, trap: g?.trapKg, ez: g?.ezKg);
  }

  ({double bar, double smith, List<double> plates, Map<double, int>? pairs, double? trap, double? ez}) get plateSetup => plateSetupIn();

  /// A5: the bar under [e] in kg (null = not plate-loaded): the lift's own bar, or the gym's bar,
  /// trap bar, EZ bar or Smith bar for it.
  double? barOf(Exercise e) => exBar[e.id] ?? gymBarOf(e);

  /// A5: the gym's bar for [e] (its bar, trap bar, EZ bar or Smith bar), leaving out the lift's own.
  double? gymBarOf(Exercise e) {
    final ps = plateSetup;
    return barFor(e, barKg: ps.bar, smithKg: ps.smith, trapKg: ps.trap, ezKg: ps.ez);
  }

  /// A5: plates per side for [kg] on [e] (null = not plate-loaded), in the lift's own unit, from
  /// the plates you own.
  (List<double>, double)? platesOn(Exercise e, double kg) {
    final bar = barOf(e);
    if (bar == null || kg <= 0) return null;
    final u = unitFor(e.id);
    final ps = plateSetupIn(u);
    // the workout screen asks several times a build, twice a second: the same question is
    // answered once (1-bugs 15); the key holds everything the answer depends on
    final k = '$kg|$bar|${u.name}|${ps.plates.join(',')}|${ps.pairs == null ? '' : [for (final e in ps.pairs!.entries) '${e.key}:${e.value}'].join(',')}';
    final hit = _platesMemo[k];
    if (hit != null) return hit;
    if (_platesMemo.length >= 64) _platesMemo.remove(_platesMemo.keys.first);
    final r = platesFor(kg, bar, ps.plates, u, pairs: ps.pairs);
    return _platesMemo[k] = (List<double>.unmodifiable(r.$1), r.$2); // shared, so read-only
  }

  final _platesMemo = <String, (List<double>, double)>{};

  bool get warmupsOn => settings.warmups;

  /// "Taken today": that item is left out until tomorrow.
  Future<void> setTaken(String item, bool taken) async {
    taken ? takenToday.add(item) : takenToday.remove(item);
    await repo.kvSet('taken', jsonEncode({'date': _day(DateTime.now()), 'items': takenToday.toList()}));
    profile = _withGym(profile);
    notifyListeners();
  }

  // ---------- AI changes (undo) ----------
  List<AiChange> aiChanges = [];

  Future<void> _loadChanges() async => aiChanges = decodeChanges(await repo.kvGet('ai_changes'));

  /// Runs checked tool actions. Everything they touch is saved first, so it can be put back.
  Future<List<String>> runActions(String asked, List<AppAction> acts) async {
    if (acts.isEmpty) return const [];
    final before = await snapshot(repo.db, meet: acts.any((a) => a.meet), meal: acts);
    final did = <String>[];
    for (final a in acts) {
      await a.run(this);
      did.add(a.says);
    }
    await _loadChanges();
    aiChanges = [AiChange(DateTime.now(), asked, did, before, partial: acts.any((a) => !a.undoable)), ...aiChanges].take(30).toList();
    await repo.kvSet('ai_changes', encodeChanges(aiChanges));
    notifyListeners();
    return did;
  }

  /// Puts the app back to how it was before change [i] (and so also undoes every later change).
  Future<void> undoChange(int i) async {
    await _loadChanges();
    if (i < 0 || i >= aiChanges.length || aiChanges[i].undone) return;
    await restoreSnapshot(repo.db, aiChanges[i].before);
    await restoreMeetSnap(repo.db, aiChanges, i); // wave 3 F3
    await restoreMealSnap(repo.db, aiChanges, i); // Meal Plan (reload below bumps foodVersion)
    aiChanges = [
      for (var k = 0; k < aiChanges.length; k++)
        k <= i ? AiChange(aiChanges[k].at, aiChanges[k].asked, aiChanges[k].did, aiChanges[k].before, undone: true, partial: aiChanges[k].partial) : aiChanges[k]
    ];
    await repo.kvSet('ai_changes', encodeChanges(aiChanges));
    await reload();
    applyPrefs();
  }

  Future<String> aiSend(AiRequest r, {int seed = 0}) async {
    if (settings.ai.isOnDevice) return _onPhone(r, seed);
    final key = await secrets.key(settings.ai.kind) ?? '';
    final c = client;
    try {
      return await providerFor(settings.ai, key, c).complete(r.system, r.user, schema: r.schema);
    } finally {
      c.close();
    }
  }

  Future<String> _onPhone(AiRequest r, int seed) async {
    final m = phoneModel;
    if (!models.isReady(m)) throw AiError('Download the model first (Settings → Ask AI).');
    final res = await runLocal(
      modelPath: models.pathOf(m),
      system: r.system,
      user: r.user,
      grammar: r.grammar,
      maxTokens: switch (r.task) { AiTask.plan => 900, AiTask.today => 400, AiTask.ask => 800, AiTask.guide => 400, AiTask.tools => 700 },
      temperature: (r.task == AiTask.ask || r.task == AiTask.guide) ? 0.7 : (r.task == AiTask.tools ? 0.5 : 0.4),
      seed: 42 + seed,
    );
    return switch (res.status) {
      0 || 4 => res.text,
      1 => throw AiError('That request is too long for the on-phone model.'),
      9 => throw AiError(res.error.isEmpty ? 'The on-phone model could not start.' : 'The on-phone model could not start: ${res.error}.'),
      _ => throw AiError('The on-phone model stopped with an error (${res.status}). Try again.'),
    };
  }

  /// Sends and checks. Returns null on success, else the reasons in plain words.
  Future<List<String>?> aiApply(AiRequest r) async {
    final String text;
    try {
      text = await aiSend(r);
    } on AiError catch (e) {
      return [e.message];
    } catch (e) {
      return ['Something went wrong talking to the AI: $e'];
    }
    final first = await aiApplyText(r, text);
    if (first == null || !settings.ai.isOnDevice) return first;
    // a small model sometimes repeats an exercise: one more go with a different seed
    try {
      return await aiApplyText(r, await aiSend(r, seed: 1));
    } on AiError catch (e) {
      return [e.message];
    }
  }

  /// Checks an answer (from a service, or pasted back from a chat app) and uses it if it is good.
  /// Returns null on success, else the reasons in plain words; nothing changes then.
  Future<List<String>?> aiApplyText(AiRequest r, String text) async {
    if (r.wholePlan) {
      final res = parsePlan(text, lib, profile: profile);
      if (res.plan == null) return res.errors;
      await usePlan(res.plan!);
    } else {
      final res = parseDay(text, lib, profile: profile);
      if (res.day == null) return res.errors;
      await setToday(res.day!);
    }
    return null;
  }

  // ---------- on-phone model ----------
  Future<void> downloadModel() async {
    if (modelProgress != null) return;
    final m = phoneModel;
    _stopDownload = false;
    modelProgress = models.have(m) / m.bytes;
    modelNote = null;
    notifyListeners();
    final c = GuardedClient(const NetGuard(models: true));
    var last = 0;
    try {
      await models.download(m, c, stop: () => _stopDownload, onProgress: (p) {
        modelProgress = p;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - last > 250) {
          last = now;
          notifyListeners();
        }
      });
      modelNote = 'Ready. ${m.label} is on this phone.';
    } on ModelError catch (e) {
      modelNote = e.message;
    } finally {
      c.close();
      modelProgress = null;
      notifyListeners();
    }
  }

  void stopModelDownload() => _stopDownload = true;

  bool modelImporting = false;

  /// "My own model file": the person picks a .gguf (e.g. from Downloads); it is copied into the app.
  Future<void> importModel() async {
    if (modelImporting || modelProgress != null) return;
    final m = phoneModel;
    modelImporting = true;
    modelNote = null;
    notifyListeners();
    try {
      final n = await _sys.invokeMethod<int>('pickFile', {'dest': '${models.pathOf(m)}.part'}) ?? -1;
      if (n < 0) {
        modelNote = 'No file picked.';
      } else {
        models.finishImport(m);
        modelNote = 'Ready. Your model (${sizeText(n)}) is on this phone. You can delete the copy in Downloads now.';
      }
    } on ModelError catch (e) {
      modelNote = e.message;
    } on PlatformException catch (e) {
      modelNote = 'Could not copy the file: ${e.message ?? e.code}.';
    } finally {
      modelImporting = false;
      notifyListeners();
    }
  }

  void deleteModel() {
    models.delete(phoneModel);
    modelNote = 'Deleted from this phone.';
    notifyListeners();
  }

  // ---------- app updates ----------
  static const _sys = MethodChannel('workout/system');
  Update? update; // a newer version found on GitHub
  String? updateNote;
  double? updateProgress;

  Future<String> _abi() async {
    try {
      return await _sys.invokeMethod<String>('abi') ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> checkForUpdate() async {
    updateNote = 'Checking GitHub…';
    notifyListeners();
    final c = GuardedClient(const NetGuard());
    try {
      update = await checkUpdate(c, await _abi());
      updateNote = update == null ? "You have the newest version." : 'Version ${update!.version} is available.';
    } on UpdateError catch (e) {
      updateNote = e.message;
    } catch (_) {
      updateNote = 'Could not check for updates right now.';
    } finally {
      c.close();
      notifyListeners();
    }
  }

  /// What the installer step said, in plain words: never a silent nothing (0.9.1 lesson).
  static String installNote(String? r) {
    final v = r ?? '';
    if (v == 'need_permission') return 'Allow FightMilk to install updates on the screen that opened, then tap Install again.';
    if (v == 'installed') return 'Updated.';
    if (v == 'cancelled') return 'The update was not installed: the installer was closed. Tap Install to try again; your workouts stay.';
    if (v == 'busy') return 'The installer is already open.';
    if (v == 'not_apk') return 'The downloaded file is not an app file, so it was not installed. Nothing was changed.';
    if (v == 'other_app') return 'The downloaded file is a different app, so it was not installed. Nothing was changed.';
    if (v.startsWith('not_newer:')) {
      final p = v.split(':');
      return 'This update is not newer than the app on your phone (its version code ${p.length > 1 ? p[1] : '?'}, yours ${p.length > 2 ? p[2] : '?'}), so Android would refuse it. Nothing was changed. Please tell the app\'s maker.';
    }
    if (v.startsWith('failed:')) {
      final code = int.tryParse(v.substring(7)) ?? 0;
      final why = switch (code) {
        -25 => 'it is older than the app on your phone',
        -7 => 'it is signed with a different key than the app on your phone (a test build installed earlier?)',
        -4 => 'there is not enough free space on the phone',
        -2 || -3 => 'the file is damaged',
        _ => 'Android said no (code $code)',
      };
      return 'Android did not install the update: $why. Nothing was changed; your workouts stay.';
    }
    return 'The installer is open. Confirm there to update; your workouts stay.';
  }

  /// Downloads the update, checks its fingerprint and opens Android's installer.
  Future<void> installUpdate() async {
    final u = update;
    if (u == null || updateProgress != null) return;
    updateProgress = 0;
    updateNote = null;
    notifyListeners();
    final c = GuardedClient(const NetGuard());
    try {
      final dir = p.join((await getTemporaryDirectory()).path, 'updates');
      final path = await downloadUpdate(u, c, dir, onProgress: (x) {
        updateProgress = x;
        notifyListeners();
      });
      updateNote = 'The installer is open. Confirm there to update; your workouts stay.';
      notifyListeners();
      updateNote = installNote(await _sys.invokeMethod<String>('install', {'path': path}));
    } on UpdateError catch (e) {
      updateNote = e.message;
    } catch (e) {
      updateNote = 'The update could not be opened: $e';
    } finally {
      c.close();
      updateProgress = null;
      notifyListeners();
    }
  }

  // ---------- packs ----------
  Future<String> checkPacks() async {
    final c = client;
    try {
      final msg = await checkForPack(c, packs);
      await rebuildLib();
      notifyListeners();
      return msg;
    } finally {
      c.close();
    }
  }

  // ---------- data ----------
  /// Files made for the share menu live in cache/exports only while it reads them; they go at the
  /// next start and with Delete all data (review 5, P1-2).
  static Future<void> clearShared({Duration? olderThan}) async {
    try {
      final d = Directory(p.join((await getTemporaryDirectory()).path, 'exports'));
      if (!d.existsSync()) return;
      if (olderThan == null) {
        d.deleteSync(recursive: true);
        return;
      }
      // at start: an app that reads a share late (a cloud upload) still finds a fresh file (S7 P3-8)
      final cut = DateTime.now().subtract(olderThan);
      for (final f in d.listSync().whereType<File>()) {
        if (f.lastModifiedSync().isBefore(cut)) f.deleteSync();
      }
    } catch (_) {}
  }

  Future<void> _releaseFolder(String tree) async {
    try {
      await backupFolder.release(tree);
    } catch (_) {}
  }

  Future<void> wipeEverything() async {
    await notifier.cancelAll();
    // the backup folder's access goes back to Android; the files already there stay (review 7, P3-8)
    final tree = autoBackup.tree;
    if (tree != null) await _releaseFolder(tree);
    await repo.wipe();
    models.deleteAll();
    try {
      final u = Directory(p.join((await getTemporaryDirectory()).path, 'updates'));
      if (u.existsSync()) u.deleteSync(recursive: true);
    } catch (_) {}
    await secrets.wipe();
    try {
      final ph = Directory(photoDir); // progress photos (review 4, P1-1)
      if (ph.existsSync()) ph.deleteSync(recursive: true);
    } catch (_) {}
    try {
      final ex = Directory(exPhotos.dir); // your exercise photos go with everything else (C18)
      if (ex.existsSync()) ex.deleteSync(recursive: true);
    } catch (_) {}
    await clearShared(); // the last file sent through the share menu (review 5, P1-2)
    photos = [];
    await _clearPicked();
    packs.remove();
    lib = baseLib;
    pickedDay = null;
    await reload();
  }

  Future<List<LiftState>> lifts() => repo.allLifts();

  /// After a set or workout in history changed: work next time's weights out again.
  /// The newest import, for the AI tool's words (loaded with the rest).
  ImportRecord? lastImport;

  // ---------- backups (batch 22, F339, F340) ----------
  /// Where automatic backups go; tests swap in a fake folder.
  static BackupFolder backupFolder = AndroidBackupFolder();
  AutoBackup autoBackup = const AutoBackup();
  BackupStatus backupStatus = const BackupStatus();
  bool _backingUp = false;

  Future<void> saveAutoBackupChoice(AutoBackup a) async {
    final old = autoBackup.tree;
    if (old != null && old != a.tree) await _releaseFolder(old); // another folder: give the old one back
    autoBackup = a;
    await saveAutoBackup(repo, a);
    notifyListeners();
  }

  /// One automatic backup now (after a workout, once a day, or "Back up now").
  Future<bool> backupNow({DateTime? now}) async {
    if (_backingUp || autoBackup.tree == null) return false;
    _backingUp = true;
    try {
      final ok = await runAutoBackup(repo, backupFolder, autoBackup, password: autoBackup.locked ? await secrets.backupPassword() : null, now: now);
      backupStatus = await loadBackupStatus(repo);
      notifyListeners();
      return ok;
    } finally {
      _backingUp = false;
    }
  }

  /// The home-screen widget's two lines (batch 23, F351): the next workout and this week. No
  /// body numbers, no weights: it sits on the home screen.
  Future<({String next, String week})> widgetLines({DateTime? now}) async {
    final t = now ?? DateTime.now();
    if (plan == null || plan!.days.isEmpty) return (next: 'Open FightMilk to set up your plan.', week: '');
    final ses = session;
    final day = plan!.days[todayIndex.clamp(0, plan!.days.length - 1)];
    final names = [for (final it in day.items.take(3)) lib.byId(it.exerciseId)?.name ?? it.exerciseId].join(', ');
    final next = ses != null ? 'In progress: ${ses.day.name}' : '${restDay ? 'Rest day. Next' : 'Today'}: ${day.name}${names.isEmpty ? '' : ' · $names'}';
    final a = await weekCounts(t);
    final streak = weekStreak(await workoutDates(), t, perWeek: perWeekGoal, away: awayWeeks);
    return (next: next, week: '${a.workouts} of $perWeekGoal this week${streak > 0 ? ' · $streak-week streak' : ''}');
  }

  /// Gives the home-screen widget its lines; nothing happens when none is placed.
  Future<void> updateHomeWidget() async {
    try {
      final l = await widgetLines();
      await _sys.invokeMethod('widget', {'next': l.next, 'week': l.week});
    } catch (_) {
      // no widget support (tests, desktop)
    }
  }

  /// The daily automatic backup, when the last one is a day old (at start and on return).
  Future<void> dailyBackup({DateTime? now}) async {
    if (autoBackup.when != 'day' || autoBackup.tree == null) return;
    final t = now ?? DateTime.now();
    final last = backupStatus.last;
    if (last != null && t.difference(last).inHours < 24) return;
    // after a failed try, wait an hour, not every return to the app (review 7, P1-2)
    final tried = backupStatus.lastTry;
    if (backupStatus.problem != null && tried != null && t.difference(tried).inMinutes.abs() < 60) return;
    await backupNow(now: t);
  }

  /// The person's own server (F343), if set up; the password is in secure storage.
  ServerConfig? server;

  /// Sends a backup to the person's own server, when they tap it (never by itself). Returns where
  /// it went. A plain BackupError on any problem.
  Future<Uri> sendBackupToServer({required bool body, String? lockPassword, http.Client? via, String? name}) async {
    final c = server;
    if (c == null) throw BackupError('No server is set up.');
    final pw = await secrets.serverPassword(serverKey(c)); // only the password typed for this very server (review 7, P1-3)
    if (pw == null) throw BackupError('The server password is missing. Set the server up again.');
    final plain = await exportBackup(repo, body: body);
    final text = lockPassword == null || lockPassword.isEmpty ? plain : await lockBackup(plain, lockPassword);
    final locked = !(lockPassword == null || lockPassword.isEmpty);
    // the name shown in the confirm, when given; it must fit the lock
    final file = name != null && name.endsWith(locked ? '.locked.json' : '.json') && (locked || !name.endsWith('.locked.json')) ? name : serverFileName(DateTime.now(), locked: locked);
    final client = via ?? GuardedClient(NetGuard(backupHost: Uri.parse(c.url.trim()).host));
    try {
      await sendToServer(client, c, pw, file, Uint8List.fromList(utf8.encode(text)));
    } finally {
      if (via == null) client.close();
    }
    await noteBackup(repo, 'your server');
    backupStatus = await loadBackupStatus(repo);
    notifyListeners();
    return serverTarget(c, file);
  }

  /// A backup saved by hand counts too (the status line).
  Future<void> noteManualBackup() async {
    await noteBackup(repo, 'a file you saved');
    backupStatus = await loadBackupStatus(repo);
    notifyListeners();
  }

  /// Takes the newest import out again (batch 21; the AI tool "import undo").
  Future<void> undoLastImport() async {
    final l = await importRecords(repo);
    if (l.isEmpty) return;
    final ex = await undoImport(repo, l.last.id);
    await historyChanged(ex);
    await reload();
  }

  Future<void> historyChanged(Iterable<String> exerciseIds) async {
    historyVersion++;
    await repo.rebuildLifts(exerciseIds, lib, unit);
    notifyListeners();
  }
}

/// Today's recovery hints (F232, F234).
class RecoveryHint {
  final String? warn; // a muscle trained too recently
  final int? betterDay; // a more rested plan day to do instead
  final int ready; // how rested today's muscles are, 0-100
  final String? rest; // a day off may be better
  const RecoveryHint({this.warn, this.betterDay, required this.ready, this.rest});
}

/// Tiles for the top of Progress (F264).
const dashTiles = {
  'week_workouts': 'Workouts this week',
  'week_volume': 'Lifted this week',
  'week_sets': 'Sets this week',
  'streak': 'Week streak (on plan)',
  'records_month': 'Days with a record this month',
  'body': 'Body weight',
  'top_lift': 'Top lift, est. 1-rep max',
};

/// One "Next time" line on the finish sheet: [change] 1 up, 0 the same, -1 down.
class NextLine {
  final String text;
  final int change;
  const NextLine(this.text, this.change);
}

/// "1 lift up, 5 the same" (the folded "Next time" line).
String nextSummary(List<NextLine> l) {
  final up = l.where((x) => x.change > 0).length, down = l.where((x) => x.change < 0).length, same = l.length - up - down;
  return [if (up > 0) '$up up', if (same > 0) '$same the same', if (down > 0) '$down down'].join(', ');
}
