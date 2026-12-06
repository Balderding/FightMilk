import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ai/ai.dart';
import '../ai/meal_photo.dart' show mealModelChoices;
import '../meals/ui/meal_gauge.dart' show GoalChange, inputsNow, mealTooYoung, pickedGoal, ratePctOf, saveMealGoal;
import '../meals/ui/meal_setup_screen.dart' show MealSetupScreen;
import '../meals/nutrition.dart' show LifeActivity, MealGoal, NutritionTargets, TargetStatus, clampRate, fmtKcal, lifeActivityHelp, lifeActivityLabel, lifeActivityNote, lifeActivityOf, mealDisclaimer, mealGoalLabel, rateRange, rateWords, targetsFor, trainingAgeOf;
import '../ai/prompt.dart';
import '../data/backup.dart';
import '../services/crash_log.dart';
import 'recovery_screen.dart' show showDetails;
import '../domain/calendar_ics.dart';
import '../domain/exercise.dart';
import '../domain/methods.dart';
import '../domain/plan.dart';
import '../domain/units.dart';
import '../net/guarded_client.dart';
import '../services/sounds.dart';
import '../llm/model_store.dart';
import '../llm/native.dart';
import '../version.dart';
import 'app_state.dart';
import 'body_screen.dart' show WeighInReminderTile;
import 'coaching_screen.dart';
import 'coach_screen.dart';
import 'gyms_screen.dart';
import '../services/handoff.dart';
import 'setup_screen.dart';
import 'theme.dart';
import 'widgets.dart';
import 'export_screen.dart';
import 'import_screen.dart';
import '../data/webdav.dart';

const privacyText = 'No accounts. No tracking. No ads. Nothing about you is collected or sold.\n\n'
    'Your workouts are stored only on this phone (Android cloud backup is switched off for this app).\n\n'
    'The app goes online only when you tap something that needs it, or when you start it with an update or icon-pack check switched on:\n'
    '1. When you ask the AI something: the text shown to you before sending goes to the AI service you picked, with your own key. A meal photo goes there only when you tap Analyze, with no location or camera details.\n'
    '2. When you check for new icons or a new app version: the app asks GitHub. Like visiting any web page, GitHub sees your phone\'s internet address.\n'
    '3. When you download the on-phone AI model: the app fetches it from Hugging Face, once.\n'
    '4. When you send a backup to your own server: only to the address you typed, over https.\n\n'
    'Nothing else, ever. The code is open for anyone to check.';

/// Where the privacy promise is written down (F397), shown as text.
const privacyUrl = 'https://github.com/Balderding/FightMilk/blob/main/PRIVACY.md';

/// The release key's certificate fingerprint (F414): the same as tools/release_cert.sha256.
const signingFingerprint = 'f4f3906d08e2413d1c0175011d4ee29e7ebabce019df8a429eaa5f8e51c28989';

/// One section of Settings: a short list on the main page, its own page when tapped.
class _Section {
  final IconData icon;
  final String title, sub;
  final List<String> finds; // what the search box matches
  final List<Widget> Function(BuildContext) body;
  const _Section(this.icon, this.title, this.sub, this.finds, this.body);
}

class SettingsScreen extends StatefulWidget {
  final AppState s;
  const SettingsScreen({super.key, required this.s});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _q = TextEditingController();
  AppState get s => widget.s;

  List<_Section> get _sections {
    final st = s.settings;
    return [
      _Section(Icons.fitness_center, 'Workout', 'Units, screen, warm-ups, rest, sounds, weight steps',
          ['weights in', 'units', 'kg', 'lb', 'pounds', 'kilos', 'keep the screen on', 'warm-up help', 'rest between sets', 'smart rest', 'rest off', 'reward sounds', 'smallest weight steps', 'weight step', 'plates', 'step from plates', 'gym plates', 'how was that set', 'effort chips', 'buzz', 'vibrate', 'strong buzz', 'loud gym', 'spoken cues', 'voice', 'speak', 'talk', "today's weight", 'weight card', 'what weight', 'left-handed', 'left hand', 'dark screen', 'dim', 'pocket', 'rest timer', 'timer', 'awake', 'screen on', 'open a running workout', 'resume', 'app starts', 'thumb reach', 'weight card at the bottom', 'done button', 'set and target', 'rest over', 'swap', 'skip', 'skip an exercise', 'note', 'workout buttons', 'body weight in', 'stone', 'body sizes', 'inches', 'cm', 'height in', 'measurements', 'workout notification', 'notification', 'lock screen', 'current set', 'fewest plate changes', 'plate changes', 'plate loading', 'load the bar', 'plates only added', 'reps left', 'reps left row', 'rir', 'rpe', 'how many reps left'], _workout),
      _Section(Icons.notifications_none, 'Reminders', st.remindDays.isEmpty ? 'Off' : 'On ${st.remindDays.length} days', ['remind me to train', 'reminder time', 'notifications', 'training days', 'weigh-in reminder', 'weigh in', 'morning', 'been a while', 'not trained', 'come back', 'nudge'], _reminders),
      // #12: "Progression" (the Progress tab is another place); tips, charts and badges have their own section
      _Section(Icons.trending_up, 'Progression', 'How weights go up, deloads, check-in', ['progression speed', 'how the weight goes up', 'russian', '80%', 'percent of max', 'waves', 'pyramid', 'top set', 'back-off', 'linear', 'double progression', 'by feel', 'total reps', 'drop the weight after', 'missed sessions', 'effort taps change the jump', 'deload week', 'how i feel', 'check-in', 'one-rep max formula', 'epley', 'brzycki', 'climb', 'volume climbs', 'method', 'progress', 'keep my weights', 'manual', 'never change my weights', 'catch up', 'first workouts', 'how did it feel', 'easy good hard', 'muscle feedback', 'pump', 'soreness', 'sore', 'joints', 'feedback after a workout', 'block review', 'end of block', 'rotate exercises', 'rpe', 'rir', 'reps left in the tank', 'effort target', 'harder each week', 'next set', 'next set heavier', 'adjust the next set', 'estimated max falls', 'deload one lift', 'top set at rpe 8', 'honest', 'honesty check', 'rir check', 'calibrate', 'calibration', 'to failure', 'how many reps left'], _progression),
      _Section(Icons.palette_outlined, 'Display', 'Theme, tablets, tip of the day, charts, badges', ['tablet', 'two panes', 'wide screen', 'foldable', 'side by side', 'theme', 'light theme', 'dark theme', 'high contrast', 'contrast', 'colours', 'colors', 'sunlight', 'low vision', 'tip of the day', 'tips', 'chart', 'smooth lines', 'dots', 'badges', 'levels', 'display'], _display),
      _Section(Icons.store_mall_directory_outlined, 'Gyms & equipment', s.activeGym == null ? 'Set up your gym' : 'At ${s.activeGym!.name}', ['your gyms', 'machines', 'bar and plates', 'planet fitness', 'your setup', 'goal', 'days', 'units', 'kg', 'lb', 'sore joints', 'split'], _gyms),
      // Meal Plan (0.14.0): off by default; the section is always there so it can be found
      _Section(Icons.restaurant_outlined, 'Meal Plan', st.mealsOn ? (st.mealHide ? 'On, numbers hidden' : 'On') : 'Off: food diary, calories, macros',
          ['meal plan', 'meals', 'food', 'food diary', 'diary', 'calories', 'kcal', 'protein', 'carbs', 'fat', 'macros', 'diet', 'nutrition', 'eat', 'lose weight', 'gain weight', 'keep my weight', 'cut', 'bulk', 'hide numbers', 'meal photo', 'photo', 'model for photos', 'streak', 'activity', 'life outside the gym'],
          (c) => [MealsCard(s: s)]),
      _Section(Icons.auto_awesome, 'Ask AI', st.aiOn ? 'On: ${aiKindLabel[st.ai.kind]}' : 'Off', ['ai', 'api key', 'on-phone model', 'lfm', 'claude', 'openai', 'gemini', 'own server', 'ask me first', 'auto'], (c) => [_AiCard(s: s)]),
      // F340: the status line is the section's subtitle, so it is seen without opening anything
      _Section(Icons.backup_outlined, 'Backup', s.backupStatus.line(DateTime.now(), hasWorkouts: s.finishedOnPlan > 0 || s.historyVersion > 0), ['backup', 'automatic backup', 'folder', 'password', 'restore', 'keep'], _backup),
      _Section(Icons.lock_outline, 'Data & privacy', 'Backup, CSV export, hide in recent apps', ['backup', 'export', 'import', 'csv', 'hide in recent apps', 'screenshots', 'delete all data', 'privacy', 'keyboard', 'gboard', 'voice typing', 'microphone', 'incognito'], _data),
      _Section(Icons.info_outline, 'About & updates', '$appName $appVersion', ['app updates', 'new version', 'exercise icons', 'icon pack', 'about', 'licence'], _about),
    ];
  }

  void _open(_Section x) => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(x.title)),
            body: SafeArea(child: ListenableBuilder(listenable: s, builder: (c, _) => ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 32), children: x.body(c)))),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final st = s.settings;
    final q = _q.text.trim().toLowerCase();
    final all = _sections;
    final hits = q.isEmpty ? all : [for (final x in all) if (x.title.toLowerCase().contains(q) || x.finds.any((f) => f.contains(q))) x];
    return SafeArea(
      child: ListView(padding: const EdgeInsets.fromLTRB(14, 12, 14, 32), children: [
        const Text('Settings', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        TextField(
          enableIMEPersonalizedLearning: !keyboardHidden,
          controller: _q,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Find a setting (rest, plates, backup…)',
            suffixIcon: q.isEmpty ? null : IconButton(tooltip: 'Clear the search', icon: const Icon(Icons.close), onPressed: () => setState(_q.clear)),
          ),
        ),
        const SizedBox(height: 8),
        if (q.isEmpty || 'simple mode beginner'.contains(q)) // searching "simple" finds it (0.9.9 bug 16)
          Card(
            child: SwitchListTile(
              value: st.simple,
              onChanged: (v) => s.saveSettings(st.copyWith(simple: v)),
              title: const Text('Simple mode (beginner)'),
              subtitle: const Dim(
                  'Hides the advanced tools: kinds of sets, RPE, training maxes, progression tuning, timers, tips (the first two weeks still have theirs), sore-joint and recovery cards, the extra Progress charts, Reports, Goals and badges, body numbers, tape, progress photos and strength scores. Everything still works the same. New to lifting? Try the Machine starter in Plan → Programs.',
                  size: 12),
            ),
          ),
        for (final x in hits)
          Card(
            child: ListTile(
              leading: Icon(x.icon, color: C.teal),
              title: Text(x.title, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Dim(q.isEmpty ? x.sub : x.finds.where((f) => f.contains(q)).take(3).join(' · '), size: 12),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _open(x),
            ),
          ),
        if (hits.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Dim('Nothing matches. Try "rest", "gym", "AI" or "backup".')),
      ]),
    );
  }

  List<Widget> _workout(BuildContext context) {
    final st = s.settings;
    return [
      // improvement #9: kg/lb first, 2 taps instead of 4 (it also stays in Gyms & equipment → Your setup)
      if (s.profile != null) ...[
        const Q('Weights in'),
        Pills(key: const Key('unitPills'), values: Unit.values, label: unitLabel, selected: {s.unit}, onTap: (u) => s.saveProfile(s.profile!.copyWith(unit: u))),
        // A4 (wave 2): body weight and body sizes in their own units (inches with kg, stone)
        const Q('Body weight in'),
        Pills<String>(
          key: const Key('bodyUnitPills'),
          values: const ['', 'kg', 'lb', 'st'],
          label: (v) => v.isEmpty ? 'Same (${unitLabel(s.unit)})' : const {'kg': 'kg', 'lb': 'lb', 'st': 'stone'}[v]!,
          selected: {st.bodyUnit},
          onTap: (v) => s.saveSettings(st.copyWith(bodyUnit: v)),
        ),
        const Q('Body sizes and height in'),
        Pills<String>(
          key: const Key('lenUnitPills'),
          values: const ['', 'cm', 'in'],
          label: (v) => v.isEmpty ? 'Same (${lengthUnit(s.unit)})' : v,
          selected: {st.lenUnit},
          onTap: (v) => s.saveSettings(st.copyWith(lenUnit: v)),
        ),
        // wave 3 C (UX 8/16): this path is there in Simple mode too
        const Dim("One lift in the other unit (a lb machine in a kg gym): tap the lift's name in a workout or on Today, then This lift's setup.", size: 12),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.keepAwake,
        onChanged: (v) => s.saveSettings(st.copyWith(keepAwake: v)),
        title: const Text('Keep the screen on during a workout'),
        subtitle: const Dim('The rest timer buzzes even with the screen off.', size: 12),
      ),
      SwitchListTile(
        key: const Key('openWorkoutSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.openWorkout,
        onChanged: (v) => s.saveSettings(st.copyWith(openWorkout: v)),
        title: const Text('Open a running workout when the app starts'),
        subtitle: const Dim('Straight back to your sets after the phone closed the app. Off: the app starts on Today.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.leftHanded,
        onChanged: (v) => s.saveSettings(st.copyWith(leftHanded: v)),
        title: const Text('Left-handed'),
        subtitle: const Dim('Mirrors the − and + buttons and the Done row in a workout.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.dimRest,
        onChanged: (v) => s.saveSettings(st.copyWith(dimRest: v)),
        title: const Text('Dark screen while resting'),
        subtitle: const Dim('Goes dark 8 seconds into a rest and shows only the timer. A touch wakes it and presses nothing, so a phone in your pocket stays put.', size: 12),
      ),
      SwitchListTile(
        key: const Key('buzzSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.buzz,
        onChanged: (v) => s.saveSettings(st.copyWith(buzz: v)),
        title: const Text('Vibrate'),
        subtitle: const Dim('A short buzz on Done, two pulses 10 seconds before the rest ends, and a longer one when it is over, so you know without looking or sound.', size: 12),
      ),
      SwitchListTile(
        key: const Key('strongBuzzSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.strongBuzz,
        onChanged: st.buzz ? (v) => s.saveSettings(st.copyWith(strongBuzz: v)) : null,
        title: const Text('Strong buzz when the rest is over'),
        subtitle: Dim(st.buzz ? 'Three long buzzes at full strength, for a loud gym.' : 'Needs "Vibrate".', size: 12),
      ),
      SwitchListTile(
        key: const Key('askWeightSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.askWeight,
        onChanged: (v) => s.saveSettings(st.copyWith(askWeight: v)),
        title: const Text("Show today's weight before each exercise"),
        subtitle: const Dim('A card with the weight worked out from your last workout, and why. Use it in one tap, or change it.', size: 12),
      ),
      SwitchListTile(
        key: const Key('weightLowSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.weightLow,
        onChanged: st.askWeight ? (v) => s.saveSettings(st.copyWith(weightLow: v)) : null,
        title: const Text("Today's weight by the Done button"),
        subtitle: Dim(st.askWeight ? 'The card sits at the bottom, in thumb reach; Done set uses its weight. Off: it sits above the weight buttons.' : "Needs \"Show today's weight\".", size: 12),
      ),
      SwitchListTile(
        key: const Key('doneTargetSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.doneTarget,
        onChanged: (v) => s.saveSettings(st.copyWith(doneTarget: v)),
        title: const Text('Set and target on the Done button'),
        subtitle: const Dim('Done set shows "Set 2 of 4 · 80×8", and a rest ends with a big "Rest over: Set 3 · 80×8".', size: 12),
      ),
      // wave 3 C (UX 2)
      SwitchListTile(
        key: const Key('repsLeftRowSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.repsLeftRow,
        onChanged: (v) => s.saveSettings(st.copyWith(repsLeftRow: v)),
        title: const Text('Ask the reps left after a set with a target'),
        subtitle: const Dim('A set that aims for "2 reps left in the tank" (or a top set): one tap on 0 1 2 3 4+ by the rest timer. It is saved with the set and moves the next sets.', size: 12),
      ),
      SwitchListTile(
        key: const Key('workoutNoticeSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.workoutNotice,
        onChanged: (v) => s.saveSettings(st.copyWith(workoutNotice: v)),
        title: const Text('Workout notification'),
        subtitle: const Dim('While a workout runs and you leave the app: a quiet notification with the set you are on, its target and what comes next. No sound or buzz.', size: 12),
      ),
      SwitchListTile(
        key: const Key('actionRowSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.actionRow,
        onChanged: (v) => s.saveSettings(st.copyWith(actionRow: v)),
        title: const Text('Swap, Skip and Note by the Done button'),
        subtitle: const Dim('A row in thumb reach. Skip leaves the exercise out for today in one tap, with Undo. Off: Swap and Note sit at the end of the page.', size: 12),
      ),
      SwitchListTile(
        key: const Key('speakSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.speak,
        onChanged: (v) async {
          await s.saveSettings(st.copyWith(speak: v));
          if (!v) return;
          // find an offline voice now, so a missing one is said here, not at the gym
          s.speaker.reset();
          final ok = await s.speaker.ready();
          if (!context.mounted) return;
          if (ok) {
            s.cue('Set 1 of 3, 80 kilos, 8 reps.');
          } else {
            toast(context, s.speaker.problem ?? 'No offline voice found; the cues stay silent.');
          }
        },
        title: const Text('Spoken cues'),
        subtitle: const Dim('Says the next set ("Set 3 of 4, 80 kilos, 8 reps"), "30 seconds left" and "Rest over" while the workout is on screen. Uses your phone\'s own offline voice: the words go to the phone\'s speech app, nothing leaves the phone.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.warmups,
        onChanged: (v) => s.saveSettings(st.copyWith(warmups: v)),
        title: const Text('Warm-up help'),
        subtitle: const Dim('A 5-minute warm-up before the first lift, warm-up sets worked out for each big lift, stretches at the end.', size: 12),
      ),
      // wave 3 D3: off by default, so the warm-up weights stay as they were until turned on
      SwitchListTile(
        key: const Key('fewestPlatesSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.fewestPlates,
        onChanged: (v) => s.saveSettings(st.copyWith(fewestPlates: v)),
        title: const Text('Fewest plate changes'),
        subtitle: const Dim('Warm-up weights bend a little (up to a tenth of the work weight) so plates only go on the way up, never off. "Plates for each warm-up" in the workout draws them.', size: 12),
      ),
      const Q('Rest between sets'),
      Pills<int>(
        values: const [-1, 0, 60, 90, 120, 180, 240, -9],
        label: (v) => v == -9 ? 'Off' : v == -1 ? 'Smart' : v == 0 ? "Plan's own" : '${v ~/ 60}:${(v % 60).toString().padLeft(2, '0')}',
        selected: {st.restOff ? -9 : (st.rest ?? (st.smartRest ? -1 : 0))},
        onTap: (v) => s.saveSettings(v == -9
            ? st.copyWith(restOff: true)
            : v <= 0
                ? st.copyWith(planRest: true, smartRest: v == -1, restOff: false)
                : st.copyWith(rest: v, restOff: false)),
      ),
      const Dim('Smart: heavy sets and big lifts rest longer, missed reps add time. Each exercise in your plan can also have its own rest (Plan → tap the exercise).', size: 12),
      if (!st.simple)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: st.effortChips,
          onChanged: (v) => s.saveSettings(st.copyWith(effortChips: v)),
          title: const Text('Ask "how was that set?" while I rest'),
          subtitle: const Dim('Easy / Good / Hard / All-out after each set. Changes the rest time and the next jump.', size: 12),
        ),
      const Q('Reward sounds'),
      Row(children: [
        Expanded(
          child: Pills<String>(
            values: const ['cute', 'simple', 'off'],
            label: (v) => switch (v) { 'cute' => 'Cute (uwu)', 'simple' => 'Simple', _ => 'Off' },
            selected: {st.sound},
            onTap: (v) => s.saveSettings(st.copyWith(sound: v)),
          ),
        ),
        IconButton(tooltip: 'Play', icon: Icon(Icons.play_circle_outline, color: C.teal), onPressed: () => s.sounds.play(Reward.exercise)),
      ]),
      Q('Smallest weight steps (${unitLabel(s.unit)})'),
      const Dim('How much the + and − buttons add. "Usual" follows your equipment; one exercise can have its own step in the plan (the same choices).', size: 12),
      const SizedBox(height: 6),
      for (final k in [StepKind.barbell, StepKind.dumbbell, StepKind.machine, StepKind.cable])
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(width: 84, child: Text(switch (k) { StepKind.barbell => 'Barbell', StepKind.dumbbell => 'Dumbbell', StepKind.machine => 'Machine', _ => 'Cable' })),
            Expanded(
              // #14: the same list as the Plan sheet; null = not set by hand (the gym's plates or the default)
              child: Pills<double?>(
                key: Key('steps_${k.name}'),
                values: [null, ...stepChoices(s.unit, extra: k == StepKind.barbell ? s.gymPlateStep : null)],
                label: (v) => v == null ? 'Usual (${fmtNum(_usualStep(k))})' : fmtNum(v),
                selected: {st.steps['${k.name}_${s.unit.name}']},
                onTap: (v) => s.saveSettings(st.copyWith(steps: {
                  for (final e in st.steps.entries) if (e.key != '${k.name}_${s.unit.name}') e.key: e.value,
                  if (v != null) '${k.name}_${s.unit.name}': v,
                })),
              ),
            ),
          ]),
        ),
      SwitchListTile(
        key: const Key('plateSteps'),
        contentPadding: EdgeInsets.zero,
        value: st.plateSteps,
        onChanged: (v) => s.saveSettings(st.copyWith(plateSteps: v)),
        title: const Text('Barbell step from the plates at my gym'),
        subtitle: Dim(
            s.gymPlateStep == null
                ? 'Your gym uses the standard plates, so the usual step stays. Set your plates in Settings → Gyms & equipment.'
                : 'The smallest plates at ${s.activeGym!.name} make ${fmtNum(s.gymPlateStep!)} ${unitLabel(s.unit)} (one on each side), unless you pick a barbell step above.',
            size: 12),
      ),
    ];
  }

  /// The barbell, dumbbell, machine or cable step when none is set by hand (#14).
  double _usualStep(StepKind k) => k == StepKind.barbell && s.settings.plateSteps && s.gymPlateStep != null ? s.gymPlateStep! : defaultStep(k, s.unit);

  List<Widget> _reminders(BuildContext context) {
    final st = s.settings;
    return [
      const Dim('A quiet "time to train" notification on the days you pick. It shows nothing on the lock screen.', size: 13),
      // #13: one switch for the usual case, the training weekdays (they stay in step when those change)
      Builder(builder: (_) {
        final wd = [...?s.profile?.weekdays]..sort();
        return SwitchListTile(
          key: const Key('remindTrainingDays'),
          contentPadding: EdgeInsets.zero,
          value: s.remindOnTrainingDays,
          onChanged: wd.isEmpty ? null : (v) => s.saveSettings(st.copyWith(remindDays: v ? wd : const [])),
          title: const Text('Remind me on my training days'),
          subtitle: Dim(
              wd.isEmpty
                  ? 'Your plan has no set weekdays. Set them in Settings → Gyms & equipment → Your setup, or pick days below.'
                  : wd.map((d) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d - 1]).join(', '),
              size: 12),
        );
      }),
      const Q('Remind me to train on'),
      Pills<int>(
        values: const [1, 2, 3, 4, 5, 6, 7],
        label: (d) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d - 1],
        selected: st.remindDays.toSet(),
        onTap: (d) => s.saveSettings(st.copyWith(remindDays: st.remindDays.contains(d) ? (st.remindDays.toList()..remove(d)) : [...st.remindDays, d])),
      ),
      if (st.remindDays.isNotEmpty)
        TextButton.icon(
          icon: const Icon(Icons.schedule),
          label: Text('at ${TimeOfDay(hour: st.remindAt ~/ 60, minute: st.remindAt % 60).format(context)}'),
          onPressed: () async {
            final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: st.remindAt ~/ 60, minute: st.remindAt % 60));
            if (t != null) await s.saveSettings(s.settings.copyWith(remindAt: t.hour * 60 + t.minute));
          },
        ),
      // research 3 #5: one quiet note after 10 days without a workout, off unless turned on
      SwitchListTile(
        key: const Key('beenAWhileSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.beenAWhile,
        onChanged: (v) => s.saveSettings(st.copyWith(beenAWhile: v)),
        title: const Text('"Been a while" note'),
        subtitle: const Dim('One quiet notification when you have not trained for 10 days, at the reminder time. Made on your phone; nothing is sent anywhere. Not during weeks marked away.', size: 12),
      ),
      // #17: the morning weigh-in reminder, here as well as on Progress → Body
      const Q('Weigh-in'),
      WeighInReminderTile(s: s, padding: EdgeInsets.zero),
      // F357: the training days in the person's own calendar app, as a file they save
      const SizedBox(height: 8),
      OutlinedButton.icon(icon: const Icon(Icons.event_outlined), label: const Text('Put my training days in my calendar…'), onPressed: () => _calendar(context)),
      // F354, F356: links and NFC stickers only open a screen
      const SizedBox(height: 12),
      const Q('Links and NFC stickers'),
      const Dim('fightmilk://start opens today\'s workout, fightmilk://weight?kg=80 opens the weigh-in with 80 filled in, fightmilk://last the last workout. '
          'Write one onto an NFC sticker with any NFC writer app and tap the sticker with your phone. They only open the screen: nothing is saved until you tap Save.', size: 12),
    ];
  }

  Future<void> _calendar(BuildContext context) async {
    final st = s.settings;
    final wd = s.profile?.weekdays ?? const <int>[];
    if (wd.isEmpty && st.remindDays.isEmpty) return toast(context, 'Pick your training days above first.');
    final ics = planIcs(s.plan!, s.lib, weekdays: wd, days: wd.isNotEmpty ? wd : st.remindDays, at: st.remindAt, minutes: s.profile?.minutes ?? 60, now: DateTime.now());
    try {
      final uri = await FilePicker.saveFile(fileName: 'fightmilk-training-days.ics', bytes: Uint8List.fromList(utf8.encode(ics)), mimeType: 'text/calendar', dialogTitle: 'Save the calendar file');
      if (context.mounted) toast(context, uri == null ? 'Not saved.' : 'Saved. Open it in Files to add the days to your calendar.');
    } catch (_) {
      if (context.mounted) toast(context, 'The calendar file could not be saved.');
    }
  }

  List<Widget> _progression(BuildContext context) {
    final st = s.settings;
    return [
      const Dim('How the app moves your weights after each workout. The defaults suit most people.', size: 13),
      const Q('How the weight goes up'),
      Pills<String>(
        key: const Key('methodPills'),
        values: methodChoices(simple: st.simple, current: st.method), // #6: Simple mode shows three
        label: (v) => methodById[v]!.name,
        selected: {st.method},
        onTap: (v) => s.saveSettings(st.copyWith(method: v, progSpeed: speedOf(v))),
      ),
      Dim(methodById[st.method]?.about ?? '', size: 12),
      const Dim('This is the default for every exercise. Any exercise can use its own: Plan → tap the exercise → How the weight goes up. Programs with their own rules keep them.', size: 12),
      if (st.method == 'pct_max' || s.exScheme.containsValue('pct_max')) ...[
        const Q('Fixed % of my max'),
        Pills<int>(values: const [60, 65, 70, 75, 80, 85, 90], label: (v) => '$v%', selected: {st.methodPct}, onTap: (v) => s.saveSettings(st.copyWith(methodPct: v))),
      ],
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => RulesScreen(s: s))), icon: const Icon(Icons.menu_book_outlined, size: 18), label: const Text('How the weights move')),
      ),
      const Q('Deload week'),
      const Dim('A lighter week (fewer sets at about 90%) so you come back fresh. Your progress does not move during it.', size: 12),
      const SizedBox(height: 4),
      Pills<int>(values: const [0, 4, 5, 6], label: (v) => v == 0 ? 'When I ask' : 'Every $v weeks', selected: {st.deloadEvery}, onTap: (v) => s.saveSettings(st.copyWith(deloadEvery: v))),
      Align(
        alignment: Alignment.centerLeft,
        child: s.inDeload
            ? TextButton(onPressed: () => s.setDeload(false), child: const Text('End the deload now'))
            : TextButton(onPressed: () => s.setDeload(true), child: const Text('Start a deload week now')),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.climb,
        onChanged: (v) => s.saveSettings(st.copyWith(climb: v)),
        title: const Text('Climb volume through each block'),
        subtitle: Dim(
            st.deloadEvery > 0 ? 'The extra exercises start a block one set lighter and gain a set each week until the deload (every ${st.deloadEvery} weeks). Main lifts and programs keep their sets.' : 'The extra exercises start a 5-week block one set lighter and gain a set each week, then the block starts again (deloads are off). Main lifts and programs keep their sets.',
            size: 12),
      ),
      // wave 2 B7, B8, B11: each off by default, so plans and weights behave as before until turned on
      SwitchListTile(
        key: const Key('effortRampSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.effortRamp,
        onChanged: (v) => s.saveSettings(st.copyWith(effortRamp: v)),
        title: const Text('Harder through each block'),
        subtitle: Dim(
            'The workout shows how many reps to leave in the tank: about 3 in the first week of a block, down to 0-1 in its last hard week${st.deloadEvery > 0 ? ', then the deload (every ${st.deloadEvery} weeks)' : ' (5-week blocks; deloads are off)'}. A set with its own RPE in the plan keeps it. Programs with their own weeks keep theirs.',
            size: 12),
      ),
      // wave 3 D4: off by default
      SwitchListTile(
        key: const Key('rirCheckSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.rirCheck,
        onChanged: (v) => s.saveSettings(st.copyWith(rirCheck: v)),
        title: const Text('How honest is your "reps left"?'),
        subtitle: const Dim('Every 4 weeks, on the last set of a machine, cable or dumbbell lift (never a barbell): stop where you usually would, guess the reps left, then go on until you cannot do one more with good form. The app keeps the gap and tells you how far to go next time. Not in a deload, with a sore joint, or when pregnant.', size: 12),
      ),
      SwitchListTile(
        key: const Key('setNudgeSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.setNudge,
        onChanged: (v) => s.saveSettings(st.copyWith(setNudge: v)),
        title: const Text('Next set moves up or down'),
        subtitle: const Dim('In a workout: a set past the top of the range, or tapped Easy, makes the next set one step heavier; a set far harder than its target one step lighter. Not for sets the plan or the way sets itself.', size: 12),
      ),
      SwitchListTile(
        key: const Key('maxDeloadSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.maxDeload,
        onChanged: (v) => s.saveSettings(st.copyWith(maxDeload: v)),
        title: const Text('Lighter week when a lift slips'),
        subtitle: const Dim('When a lift’s estimated max falls two workouts in a row, its next workouts this week are 10% lighter, before reps start being missed. Your progress stays.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.checkin,
        onChanged: (v) => s.saveSettings(st.copyWith(checkin: v)),
        title: const Text('Ask how I feel before a workout'),
        subtitle: const Dim('Rough: one set fewer and a bit lighter. Optional every time.', size: 12),
      ),
      // research 2 #4: a first guess that is far too light catches up in a few workouts
      SwitchListTile(
        key: const Key('catchUpSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.catchUp,
        onChanged: (v) => s.saveSettings(st.copyWith(catchUp: v)),
        title: const Text('Catch up in the first workouts'),
        subtitle: const Dim('In a lift’s first 3 workouts, "How did it feel?" once after its last set. Easy: 2-3 steps up next time. Hard: no jump.', size: 12),
      ),
      // B10: off by default; turning it off puts every muscle back on the plan's sets
      SwitchListTile(
        key: const Key('muscleFeedbackSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.muscleFeedback,
        onChanged: (v) => s.saveSettings(st.copyWith(muscleFeedback: v)),
        title: const Text('Muscle feedback after a workout'),
        subtitle: const Dim('One screen you can skip: pump, soreness and joints for each muscle trained. Next week gets one set more or fewer per muscle at most. Not in deload weeks or programs.', size: 12),
      ),
      // B12: the note when a block ends; the review itself is always in Plan
      SwitchListTile(
        key: const Key('blockReviewSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.blockReview,
        onChanged: (v) => s.saveSettings(st.copyWith(blockReview: v)),
        title: const Text('Block review when a block ends'),
        subtitle: const Dim('A note after the last workout of a block: keep or rotate each lift and set the sets for the next block (Plan → Block review).', size: 12),
      ),
      if (!st.simple) ...[
        const Q('Drop the weight after'),
        Pills<int>(values: const [1, 2, 3], label: (v) => '$v missed session${v == 1 ? '' : 's'}', selected: {st.missesToDrop}, onTap: (v) => s.saveSettings(st.copyWith(missesToDrop: v))),
        Pills<int>(values: const [5, 10, 15], label: (v) => 'by $v%', selected: {st.dropPct}, onTap: (v) => s.saveSettings(st.copyWith(dropPct: v))),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: st.effortDrives,
          onChanged: (v) => s.saveSettings(st.copyWith(effortDrives: v)),
          title: const Text('Effort taps change the jump'),
          subtitle: const Dim('All "Easy" at the top of the range: a bigger jump. "All-out": one step only.', size: 12),
        ),
        const Q('One-rep max formula'),
        const Dim('How the best single lift is estimated from a set (for records and charts). Both are close below 10 reps.', size: 12),
        Pills<String>(values: const ['epley', 'brzycki'], label: (v) => v == 'epley' ? 'Epley' : 'Brzycki', selected: {st.formula}, onTap: (v) => s.saveSettings(st.copyWith(formula: v))),
      ],
    ];
  }

  /// Settings → Display (#12): what Today, Progress and Reports show; nothing here moves a weight.
  List<Widget> _display(BuildContext context) {
    final st = s.settings;
    return [
      // C15: the colours of the whole app; dark stays the default
      const Q('Theme'),
      const Dim('Light is easier to read in sunlight; high contrast is white on black with bright colours.', size: 12),
      Pills<String>(key: const Key('themePills'), values: themeNames.keys.toList(), label: (v) => themeNames[v]!, selected: {st.theme}, onTap: (v) => s.saveSettings(st.copyWith(theme: v))),
      const SizedBox(height: 8),
      // C19
      SwitchListTile(
        key: const Key('twoPaneSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.twoPane,
        onChanged: (v) => s.saveSettings(st.copyWith(twoPane: v)),
        title: const Text('Two pages side by side on wide screens'),
        subtitle: const Dim('Tablets and unfolded phones: a second page beside the first. Phones are not changed.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.tips,
        onChanged: (v) => s.saveSettings(st.copyWith(tips: v)),
        title: const Text('Tip of the day on Today'),
        subtitle: const Dim('One short tip about training, rest or food.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.chartSmooth,
        onChanged: (v) => s.saveSettings(st.copyWith(chartSmooth: v)),
        title: const Text('Smooth chart lines'),
        subtitle: const Dim('Curves instead of straight lines between workouts on Progress.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.chartDots,
        onChanged: (v) => s.saveSettings(st.copyWith(chartDots: v)),
        title: const Text('A dot on every workout'),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.badges,
        onChanged: (v) => s.saveSettings(st.copyWith(badges: v)),
        title: const Text('Badges and levels'),
        subtitle: const Dim('Shown quietly in History → Reports; no pop-ups.', size: 12),
      ),
    ];
  }

  List<Widget> _gyms(BuildContext context) {
    final pr = s.profile;
    return [
      Card(
        child: ListTile(
          leading: Icon(Icons.store_mall_directory_outlined, color: C.teal),
          title: const Text('Your gyms'),
          subtitle: Dim(s.activeGym == null ? 'The machines and equipment each gym has, its bar and plates' : 'At ${s.activeGym!.name} · ${s.gyms.length} gym${s.gyms.length == 1 ? '' : 's'} · machines, bar and plates', size: 12),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => GymsScreen(s: s))),
        ),
      ),
      Card(
        child: ListTile(
          leading: Icon(Icons.person_outline, color: C.teal),
          title: const Text('Your setup'),
          subtitle: Dim(pr == null ? '' : '${goalLabel[pr.goal]} · ${pr.days} days · ${pr.minutes} min · ${unitLabel(pr.unit)}', size: 12),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => SetupScreen(s: s))),
        ),
      ),
    ];
  }

  /// Settings → Backup (batch 22, F338-F340).
  List<Widget> _backup(BuildContext context) {
    final a = s.autoBackup, st = s.backupStatus, now = DateTime.now();
    return [
      Text(st.line(now, hasWorkouts: true), key: const Key('backupLine'), style: TextStyle(color: st.needsAttention || st.old(now) ? C.gold : C.text, fontSize: 14)),
      const SizedBox(height: 4),
      const Dim('A backup is one file with your workouts, plans, settings and goals. API keys and progress photos are never in it.', size: 12),
      const Q('Automatic backup'),
      Pills<String>(
        values: const ['off', 'workout', 'day'],
        label: (v) => switch (v) { 'workout' => 'After each workout', 'day' => 'Once a day', _ => 'Off' },
        selected: {a.when},
        onTap: (v) async {
          if (v != 'off' && a.tree == null && !await _pickFolder(context)) return;
          await s.saveAutoBackupChoice(s.autoBackup.copyWith(when: v));
        },
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.folder_outlined),
        title: Text(a.tree == null ? 'No folder picked' : (a.folderName.isEmpty ? 'Your backup folder' : a.folderName)),
        subtitle: const Dim('A folder on this phone, or a cloud app\'s folder you choose. Only FightMilk\'s own backup files there are ever changed.', size: 12),
        trailing: TextButton(onPressed: () => _pickFolder(context), child: Text(a.tree == null ? 'Pick' : 'Change')),
      ),
      const Q('Keep the newest'),
      Pills<int>(values: const [3, 7, 14, 30], label: (v) => '$v', selected: {a.keep}, onTap: (v) => s.saveAutoBackupChoice(a.copyWith(keep: v))),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: a.body,
        onChanged: (v) => s.saveAutoBackupChoice(a.copyWith(body: v)),
        title: const Text('With body data'),
        subtitle: const Dim('Weigh-ins, body fat, tape, height and the body goal. Off: a restore keeps the phone\'s.', size: 12),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: a.locked,
        onChanged: (v) async {
          if (v) {
            final pw = await askLock(context);
            if (pw == null || pw.isEmpty) return;
            await s.secrets.setBackupPassword(pw);
          } else {
            await s.secrets.setBackupPassword(null);
          }
          await s.saveAutoBackupChoice(s.autoBackup.copyWith(locked: v));
        },
        title: const Text('Lock with a password'),
        subtitle: const Dim('The password stays in this phone\'s secure storage. Keep it somewhere safe too: a new phone needs it.', size: 12),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        FilledButton.icon(
          onPressed: a.tree == null
              ? null
              : () async {
                  final ok = await s.backupNow();
                  if (context.mounted) toast(context, ok ? 'Backed up.' : s.backupStatus.line(DateTime.now(), hasWorkouts: true));
                },
          icon: const Icon(Icons.backup_outlined),
          label: const Text('Back up now'),
        ),
        OutlinedButton(onPressed: () => _export(context), child: const Text('Save a backup file…')),
        OutlinedButton(onPressed: () => _import(context), child: const Text('Restore a backup…')),
      ]),
      // F343: the person's own server, only when they tap Send
      const Q('Your own server (WebDAV, Nextcloud)'),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.dns_outlined),
        title: Text(s.server == null ? 'Not set up' : Uri.parse(s.server!.url).host),
        subtitle: const Dim('Only when you tap Send: never by itself. https only. The password stays in this phone\'s secure storage.', size: 12),
        trailing: TextButton(onPressed: () => _serverSetup(context), child: Text(s.server == null ? 'Set up' : 'Change')),
      ),
      if (s.server != null) OutlinedButton.icon(key: const Key('sendServer'), onPressed: () => _sendToServer(context), icon: const Icon(Icons.cloud_upload_outlined), label: const Text('Send a backup to my server…')),
    ];
  }

  Future<void> _serverSetup(BuildContext context) async {
    final url = TextEditingController(text: s.server?.url ?? ''), user = TextEditingController(text: s.server?.user ?? ''), pw = TextEditingController();
    String? err;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Your own server', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const Dim('The folder\'s WebDAV address, for example https://cloud.example.org/remote.php/dav/files/you/Backups', size: 12),
            TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: url, keyboardType: TextInputType.url, autocorrect: false, decoration: const InputDecoration(labelText: 'Folder address (https://...)')),
            TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: user, autocorrect: false, decoration: const InputDecoration(labelText: 'User name')),
            TextField(enableIMEPersonalizedLearning: false, controller: pw, obscureText: true, autocorrect: false, enableSuggestions: false, decoration: const InputDecoration(labelText: 'Password (an app password is best)')),
            if (err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(err!, style: TextStyle(color: C.gold))),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () {
                final bad = checkServerUrl(url.text);
                if (bad != null) return set(() => err = bad);
                if (user.text.trim().isEmpty) return set(() => err = 'Fill in the user name.');
                if (pw.text.isEmpty && s.server == null) return set(() => err = 'Fill in the password.');
                // a password belongs to one server and user: a new address or user needs its own (review 7, P1-3)
                if (pw.text.isEmpty && s.server != null && serverKey(ServerConfig(url.text, user.text)) != serverKey(s.server!)) {
                  return set(() => err = 'The server or user changed: type its password.');
                }
                Navigator.pop(c, true);
              },
              child: const Text('Save'),
            ),
            if (s.server != null) TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Remove this server')),
          ]),
        ),
      ),
    );
    if (ok == null) return;
    if (ok) {
      final c = ServerConfig(url.text.trim(), user.text.trim());
      await saveServer(s.repo, c);
      if (pw.text.isNotEmpty) await s.secrets.setServerPassword(pw.text, forServer: serverKey(c));
    } else {
      await saveServer(s.repo, null);
      await s.secrets.setServerPassword(null);
    }
    await s.reload();
  }

  Future<void> _sendToServer(BuildContext context) async {
    final body = await askBodyData(context, forYou: true);
    if (body == null || !context.mounted) return;
    // locked by default: the file leaves the phone (the person may still choose no password)
    final pw = await askLock(context);
    if (pw == null || !context.mounted) return;
    final c = s.server!;
    // exactly where it goes, before it goes
    final file = serverFileName(DateTime.now(), locked: pw.isNotEmpty); // the real name, shown and used (review 7, P3-6)
    if (!await confirm(context, 'Send this backup?', 'To: ${serverTarget(c, file)}\nAs: ${c.user}\n${pw.isEmpty ? 'Not locked: the server and anyone with access to it can read it.' : 'Locked with your password.'}${body ? '' : '\nWithout body data.'}', yes: 'Send')) return;
    try {
      final to = await busyWhile(context, pw.isEmpty ? 'Sending…' : 'Locking and sending…', () => s.sendBackupToServer(body: body, lockPassword: pw, name: file));
      if (context.mounted) toast(context, 'Sent to ${to.host}.');
    } on BackupError catch (e) {
      if (context.mounted) toast(context, e.message);
    }
  }

  /// Android's own folder picker; true when one was picked.
  Future<bool> _pickFolder(BuildContext context) async {
    try {
      final tree = await AppState.backupFolder.pick();
      if (tree == null) return false;
      final name = Uri.decodeComponent(tree.split('/').last).split(':').last;
      await s.saveAutoBackupChoice(s.autoBackup.copyWith(tree: tree, folderName: name));
      return true;
    } catch (e) {
      if (context.mounted) toast(context, 'The folder could not be used: $e');
      return false;
    }
  }

  List<Widget> _data(BuildContext context) {
    final st = s.settings;
    return [
      const Dim('Stored only on this phone. A backup is one file you keep wherever you like (API keys and progress photos are never in it). '
          'Export makes a file of your sets, body data, plans or records in the format you pick (Strong, Hevy, FitNotes, a spreadsheet, text, Garmin), to save or share.'),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton(onPressed: () => _export(context), child: const Text('Export backup')),
        OutlinedButton(onPressed: () => _import(context), child: const Text('Import backup')),
        FilledButton.tonal(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ExportScreen(s: s))), child: const Text('Export…')),
        FilledButton.tonal(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ImportScreen(s: s))), child: const Text('Import from another app…')),
      ]),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: st.hideRecents,
        onChanged: (v) => s.saveSettings(st.copyWith(hideRecents: v)),
        title: const Text('Hide the app in recent apps'),
        subtitle: const Dim('The app switcher shows a blank card, and screenshots of the app are blocked.', size: 12),
      ),
      SwitchListTile(
        key: const Key('kbHiddenSwitch'),
        contentPadding: EdgeInsets.zero,
        value: st.kbHidden,
        onChanged: (v) => s.saveSettings(st.copyWith(kbHidden: v)),
        title: const Text('Keep my typing hidden from the keyboard'),
        subtitle: const Dim('On: the keyboard does not learn what you type here (Gboard goes incognito), and its voice typing is off. '
            'Off: voice typing works. Voice typing may send your speech to your keyboard\'s company (Google, Samsung); $appName never gets it. Passwords are always hidden.', size: 12),
      ),
      const Q('Privacy, in plain words'),
      const Dim(privacyText),
      const SizedBox(height: 16),
      OutlinedButton(
        onPressed: () async {
          if (await confirm(context, 'Delete everything?', 'All workouts, plans, settings, progress photos, saved API keys, reminders and downloaded AI models are removed from this phone. This cannot be undone. Export a backup first if you want one.\n\nBackups already in your backup folder or on your server are not deleted; remove them there if you want them gone.', yes: 'Delete everything')) {
            await s.wipeEverything();
          }
        },
        child: Text('Delete all data', style: TextStyle(color: C.gold)),
      ),
    ];
  }

  List<Widget> _about(BuildContext context) {
    final st = s.settings;
    return [
      _UpdateCard(s: s),
      // F397, F413, F414: the privacy promise, the licences, and the signing fingerprint, as text
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Privacy and licences', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Dim('The privacy promise in full:', size: 12),
            SelectableText(privacyUrl, style: TextStyle(color: C.teal, fontSize: 12)),
            const SizedBox(height: 8),
            const Dim('Release APKs are signed with one key. Its certificate fingerprint (SHA-256):', size: 12),
            const SelectableText(signingFingerprint, style: TextStyle(fontFamily: 'monospace', fontSize: 12)),
            const SizedBox(height: 4),
            TextButton.icon(
              icon: const Icon(Icons.gavel_outlined, size: 18),
              label: const Text('Licences'),
              onPressed: () => showLicensePage(context: context, applicationName: appName, applicationVersion: appVersion, applicationLegalese: 'Code: GPL-3.0. Icons, texts and sounds: CC BY-SA 4.0. Food data: USDA FoodData Central, FNDDS 2021-2023, public domain. Made by balderding.'),
            ),
          ]),
        ),
      ),
      // F430: the last errors, kept on this phone; shown first, copied only on a tap
      Card(
        child: ListTile(
          leading: Icon(Icons.description_outlined, color: C.teal),
          title: const Text('Debug info'),
          subtitle: const Dim('The last errors, if any: only their kind and where in the app. Nothing is sent.', size: 12),
          onTap: () async {
            final text = await (CrashLog.current?.text(header: '$appName $appVersion\n\n') ?? Future.value('No errors recorded.'));
            if (context.mounted) await showDetails(context, text);
          },
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Exercise icons', style: TextStyle(fontWeight: FontWeight.w600)),
            Dim(s.packs.installedVersion() == 0 ? 'Built-in set · ${s.lib.all.length} exercises' : 'Icon pack v${s.packs.installedVersion()} · ${s.lib.all.length} exercises'),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: st.autoPacks,
              onChanged: (v) => s.saveSettings(st.copyWith(autoPacks: v)),
              title: const Text('Check GitHub for new icons when the app opens'),
            ),
            OutlinedButton(
              onPressed: () async {
                toast(context, 'Checking GitHub…');
                final m = await s.checkPacks();
                if (context.mounted) toast(context, m);
              },
              child: const Text('Check now'),
            ),
          ]),
        ),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('About', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            const Dim('FightMilk is free and open source. Code: GPL-3.0. Exercise icons and sounds: CC BY-SA 4.0. Made by balderding. github.com/Balderding/FightMilk'),
            if (s.loadProblems.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('These saved settings could not be read and were reset: ${s.loadProblems.join(', ')}.', key: const Key('loadProblems'), style: TextStyle(color: C.gold, fontSize: 12)),
              ),
          ]),
        ),
      ),
    ];
  }

  Future<void> _export(BuildContext context) async {
    try {
      final body = await askBodyData(context, forYou: true); // asked once, plain words (batch 20)
      if (body == null) return;
      if (!context.mounted) return;
      final pw = await askLock(context); // F338
      if (pw == null) return;
      final plain = await exportBackup(s.repo, body: body);
      if (!context.mounted) return;
      final text = pw.isEmpty ? plain : await busyWhile(context, 'Locking…', () => lockBackup(plain, pw));
      final d = DateTime.now();
      final name = 'workout-backup-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.json';
      final uri = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode(text)), mimeType: 'application/json', dialogTitle: 'Save backup');
      if (uri != null) await s.noteManualBackup();
      if (context.mounted) toast(context, uri == null ? 'Not saved.' : 'Backup saved.');
    } catch (e) {
      if (context.mounted) toast(context, 'Could not save the backup: $e');
    }
  }

  Future<void> _import(BuildContext context) => restoreBackup(context, s);
}

/// Restore a backup file (Settings → Backup, and "I have a backup" on the first setup). [askHow]:
/// add to or replace what is on the phone; without it (a new phone) everything is replaced.
Future<bool> restoreBackup(BuildContext context, AppState s, {bool askHow = true}) async {
  final files = await FilePicker.pickFiles(dialogTitle: 'Pick a backup file');
  if (files.isEmpty || !context.mounted) return false;
  // the size first: a file picked by mistake (a video, 500 MB) is never read whole (review 7, P2-4)
  const tooBig = 'That file is too big to be a backup from this app (over 64 MB).';
  if ((files.first.lengthSync() ?? 0) > backupMaxBytes) {
    toast(context, tooBig);
    return false;
  }
  final bytes = await readCapped(files.first.readAsByteStream());
  if (!context.mounted) return false;
  if (bytes == null) {
    toast(context, tooBig);
    return false;
  }
  final text = utf8.decode(bytes, allowMalformed: true);
  final replace = !askHow ? true : await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: C.card,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Import backup', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          if (!backupHasBody(text)) const Padding(padding: EdgeInsets.only(top: 6), child: Dim('This backup has no body data; the weigh-ins, tape and height on this phone are kept.', size: 12)),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(c, false), child: const Text('Add to what is on this phone')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: () => Navigator.pop(c, true), child: const Text('Replace everything on this phone')),
        ]),
      ),
    ),
  );
  if (replace == null) return false;
  String? pw;
  String? problem;
  for (var tries = 0; tries < 5; tries++) {
    final took = Stopwatch()..start();
    try {
      await busyWhile(context, pw == null ? 'Restoring…' : 'Opening the locked backup…', () async {
        await importBackup(s.repo, text, replace: replace, password: pw);
        await s.reload();
      });
      if (context.mounted) toast(context, 'Backup imported.');
      return true;
    } on BackupNeedsPassword {
      // asked below
    } on BackupError catch (e) {
      if (pw == null || !e.message.startsWith('Wrong password')) {
        if (context.mounted) toast(context, e.message);
        return false;
      }
      // a file this slow to open is not offered again and again (review 7, P2-2)
      if (took.elapsed > const Duration(seconds: 15)) {
        if (context.mounted) toast(context, 'Wrong password. This locked backup takes very long to open on this phone, so it was not tried again.');
        return false;
      }
      problem = e.message;
    }
    if (!context.mounted) return false;
    pw = await askUnlock(context, problem: problem);
    if (pw == null) return false;
  }
  return false;
}


class _AiCard extends StatefulWidget {
  final AppState s;
  const _AiCard({required this.s});
  @override
  State<_AiCard> createState() => _AiCardState();
}

class _AiCardState extends State<_AiCard> {
  final key = TextEditingController();
  final model = TextEditingController();
  final url = TextEditingController();
  bool hasKey = false;
  bool testing = false;

  AppState get s => widget.s;

  @override
  void initState() {
    super.initState();
    _fill();
  }

  Future<void> _fill() async {
    final a = s.settings.ai;
    model.text = a.model;
    url.text = a.baseUrl ?? '';
    hasKey = (await s.secrets.key(a.kind))?.isNotEmpty == true;
    key.clear();
    if (mounted) setState(() {});
  }

  Future<void> _save() async {
    final a = s.settings.ai.copyWith(model: model.text.trim(), baseUrl: url.text.trim());
    await s.saveSettings(s.settings.copyWith(ai: a));
    if (key.text.trim().isNotEmpty) await s.secrets.setKey(a.kind, key.text);
    await _fill();
  }

  Future<void> _test() async {
    await _save();
    setState(() => testing = true);
    String msg;
    if (!await s.aiReady()) {
      msg = 'Fill in ${s.settings.ai.needsKey ? 'the key, ' : 'the server address, '}and the model first.';
    } else {
      try {
        final r = await s.aiSend(AiRequest(s.settings.ai.host!, 'Reply with the single word OK.', 'Connection test.', AiTask.ask));
        msg = 'Connected. The AI said: ${r.trim().split('\n').first}';
      } on AiError catch (e) {
        msg = e.message;
      }
    }
    if (!mounted) return;
    setState(() => testing = false);
    toast(context, msg);
  }

  @override
  Widget build(BuildContext context) {
    final st = s.settings;
    final a = st.ai;
    final host = a.host;
    final httpWarn = a.kind == AiKind.local && url.text.startsWith('http://');
    final badLocal = a.kind == AiKind.local && host != null && url.text.startsWith('http://') && !isPrivateHost(host);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Ask AI', style: TextStyle(fontWeight: FontWeight.w600)),
                Dim(st.aiOn ? 'On: ${aiKindLabel[a.kind]}' : 'Off: the built-in plan maker is used'),
              ]),
            ),
            Switch(value: st.aiOn, onChanged: (v) => s.saveSettings(st.copyWith(aiOn: v))),
          ]),
          if (st.aiOn) ...[
            const Q('Use'),
            Pills(
              values: AiKind.values,
              label: (k) => aiKindLabel[k]!,
              selected: {a.kind},
              onTap: (k) async {
                await s.saveSettings(st.copyWith(ai: AiConfig(kind: k, model: defaultModel[k]!, baseUrl: a.baseUrl)));
                await _fill();
              },
            ),
            if (!a.isHandoff) ...[
              const Q('When the AI changes something in the app'),
              Pills<bool>(
                values: const [false, true],
                label: (v) => v ? 'Auto: just do it' : 'Ask me first',
                selected: {st.aiAuto},
                onTap: (v) => s.saveSettings(st.copyWith(aiAuto: v)),
              ),
              Dim(st.aiAuto
                  ? 'Ask AI makes the changes right away and tells you what it did. Every change can be undone (Ask AI → AI changes).'
                  : 'Ask AI shows what it wants to change and waits for you to tap Apply.', size: 12),
            ],
            const SizedBox(height: 10),
            if (a.isOnDevice) ...[
              _PhoneModel(s: s),
            ] else if (a.isHandoff) ...[
              const Dim('No key and no cost here: the request opens in a chat app on this phone, using your own subscription there. For plans, you copy the answer back and the app checks it.', size: 13),
              const Q('Open in'),
              Pills<String>(
                values: chatApps.keys.toList(),
                label: (k) => chatApps[k]!,
                selected: {a.model},
                onTap: (k) => s.saveSettings(st.copyWith(ai: a.copyWith(model: k))),
              ),
              const Q('Save the rules once (recommended)'),
              const Dim('In the Claude app: Projects → New project, name it "Workout app", open its instructions and paste. Then start your chats inside that project. Each hand-off is then short, and Claude keeps the workout list format even after back-and-forth.', size: 12),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await copySensitive(projectInstructions(s.lib, s.profile!));
                  if (context.mounted) toast(context, 'Project instructions copied. Paste them into the project in the Claude app.');
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy Project instructions'),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: st.chatProject,
                onChanged: (v) => s.saveSettings(st.copyWith(chatProject: v)),
                title: const Text("I've set up the project: send only the request"),
                subtitle: const Dim('Copy the instructions again if you change your equipment or sore joints.', size: 12),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CoachScreen(s: s))),
                icon: Icon(Icons.auto_awesome, color: C.gold),
                label: const Text('Ask AI'),
              ),
              const SizedBox(height: 6),
              const Dim('This app sends nothing in this mode.', size: 12),
            ] else ...[
            if (a.kind == AiKind.local) ...[
              TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: url, decoration: const InputDecoration(labelText: 'Server address', hintText: 'http://192.168.1.20:8081'), onChanged: (_) => setState(() {}), onSubmitted: (_) => _save()),
              const SizedBox(height: 4),
              const Dim('Any OpenAI-compatible server: llama-server, Ollama, LM Studio. Plain http works only on your home network.', size: 12),
              if (httpWarn && !badLocal) const Dim('Note: http is not encrypted. Fine at home, not on public Wi-Fi.', size: 12),
              if (badLocal) const Padding(padding: EdgeInsets.only(top: 6), child: Problem(['A server on the internet must use https.'])),
              const SizedBox(height: 8),
            ],
            TextField(enableIMEPersonalizedLearning: !keyboardHidden, 
              controller: key,
              obscureText: true,
              decoration: InputDecoration(labelText: a.kind == AiKind.local ? 'API key (only if your server needs one)' : 'API key', hintText: hasKey ? 'saved ••••••• (type to replace)' : 'paste your key'),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: model, decoration: const InputDecoration(labelText: 'Model'), onSubmitted: (_) => _save()),
            const SizedBox(height: 4),
            Dim(a.kind == AiKind.local ? 'The model name your server uses.' : 'Change it to any model your account has.', size: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: st.preview,
              onChanged: (v) => s.saveSettings(st.copyWith(preview: v)),
              title: const Text("Show me what's sent before every request"),
            ),
            Row(children: [
              Expanded(child: FilledButton.tonal(onPressed: _save, child: const Text('Save'))),
              const SizedBox(width: 8),
              Expanded(child: OutlinedButton(onPressed: testing ? null : _test, child: Text(testing ? 'Testing…' : 'Test connection'))),
            ]),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CoachScreen(s: s))),
              icon: Icon(Icons.auto_awesome, color: C.gold),
              label: const Text('Ask AI'),
            ),
            const SizedBox(height: 6),
            Dim('Requests go only to ${host ?? 'your server'}. Your key stays in this phone\'s secure storage.', size: 12),
            ],
          ],
        ]),
      ),
    );
  }
}


/// On-phone model: pick, download (resumable, fingerprint-checked), test, delete.
class _PhoneModel extends StatelessWidget {
  final AppState s;
  const _PhoneModel({required this.s});

  @override
  Widget build(BuildContext context) {
    final a = s.settings.ai;
    final m = s.phoneModel;
    final ready = s.models.isReady(m);
    final have = s.models.have(m);
    final p = s.modelProgress;
    final engine = engineAvailable();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Dim('The AI runs inside the app, on this phone: free, offline once downloaded, and nothing ever leaves the phone. Plans are locked to your split and your gym\'s exercises.', size: 13),
      if (!engine) const Padding(padding: EdgeInsets.only(top: 8), child: Problem(['This phone\'s processor is not supported by the on-phone engine in this build.'])),
      const Q('Model'),
      Pills<String>(
        values: [for (final x in modelCatalog) x.id],
        label: (id) => modelById(id).label,
        selected: {a.model},
        onTap: (id) => s.saveSettings(s.settings.copyWith(ai: a.copyWith(model: id))),
      ),
      Padding(padding: const EdgeInsets.only(top: 4), child: Dim(m.importOnly ? m.note : '${m.size} download. ${m.note}', size: 12)),
      const SizedBox(height: 10),
      if (p != null) ...[
        LinearProgressIndicator(value: p, color: C.teal, backgroundColor: C.card2),
        const SizedBox(height: 4),
        Dim('Downloading ${(p * 100).toStringAsFixed(0)}% of ${m.size}. Keep the app open.', size: 12),
        const SizedBox(height: 6),
        OutlinedButton(onPressed: s.stopModelDownload, child: const Text('Pause')),
      ] else if (ready) ...[
        Row(children: [
          Icon(Icons.check_circle_outline, color: C.green),
          const SizedBox(width: 8),
          Expanded(child: Text('Ready on this phone', style: TextStyle(color: C.green, fontWeight: FontWeight.w600))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CoachScreen(s: s))),
              icon: Icon(Icons.auto_awesome, color: C.gold),
              label: const Text('Ask AI'),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: () async {
              if (await confirm(context, 'Delete the model?', m.importOnly ? 'Frees ${sizeText(s.models.sizeOf(m))}. You can import it again any time.' : 'Frees ${m.size}. You can download it again any time.', yes: 'Delete')) s.deleteModel();
            },
            child: const Text('Delete'),
          ),
        ]),
      ] else if (m.importOnly) ...[
        FilledButton.icon(
          onPressed: engine && !s.modelImporting ? s.importModel : null,
          icon: s.modelImporting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.file_open_outlined),
          label: Text(s.modelImporting ? 'Copying… keep the app open' : 'Import model file (.gguf)'),
        ),
        const SizedBox(height: 4),
        const Dim('First save the file on this phone (for example in Google Drive: ⋮ → Download, it lands in Downloads), then pick it here. The app keeps its own copy; nothing is sent anywhere.', size: 12),
      ] else ...[
        FilledButton.icon(
          onPressed: engine ? s.downloadModel : null,
          icon: const Icon(Icons.download),
          label: Text(have > 0 ? 'Continue download (${(have * 100 / m.bytes).toStringAsFixed(0)}%)' : 'Download model (${m.size})'),
        ),
        const SizedBox(height: 4),
        const Dim('Comes from Hugging Face, the only time the app contacts it. Use Wi-Fi.', size: 12),
      ],
      if (s.modelNote != null) Padding(padding: const EdgeInsets.only(top: 6), child: Dim(s.modelNote!, size: 12)),
    ]);
  }
}


/// App updates from the project's GitHub releases.
class _UpdateCard extends StatelessWidget {
  final AppState s;
  const _UpdateCard({required this.s});

  @override
  Widget build(BuildContext context) {
    final st = s.settings;
    final u = s.update;
    final p = s.updateProgress;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('App updates', style: TextStyle(fontWeight: FontWeight.w600)),
          Dim('$appName $appVersion · from github.com/$appRepo', size: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: st.autoUpdate,
            onChanged: (v) => s.saveSettings(st.copyWith(autoUpdate: v)),
            title: const Text('Check for a new version when the app opens'),
          ),
          if (p != null) ...[
            LinearProgressIndicator(value: p, color: C.teal, backgroundColor: C.card2),
            const SizedBox(height: 4),
            Dim('Downloading ${(p * 100).toStringAsFixed(0)}%…', size: 12),
          ] else if (u != null) ...[
            FilledButton.icon(onPressed: s.installUpdate, icon: const Icon(Icons.system_update), label: Text('Install version ${u.version}')),
            if (u.notes.trim().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Dim(u.notes.trim(), size: 12)),
          ] else
            OutlinedButton(onPressed: s.checkForUpdate, child: const Text('Check for updates')),
          if (s.updateNote != null) Padding(padding: const EdgeInsets.only(top: 6), child: Dim(s.updateNote!, size: 12)),
          const SizedBox(height: 4),
          const Dim('Updates are checked against their published fingerprint, and Android only installs them if they are signed by the same key as this app. Your workouts stay.', size: 12),
        ]),
      ),
    );
  }
}

/// Why the Meal Plan switch is off for the under-13s.
const mealTooYoungWords = 'The meal part of this app is for ages 13 and up.';

/// The privacy lines for meal photos, as Settings says them.
const mealPrivacyText = 'Your food diary stays on this phone (and in your own backups, when you include body data). '
    'A meal photo goes to your AI service only when you tap Analyze: shrunk, turned upright, with no location or camera details. '
    'Anthropic and OpenAI API: not used for training, kept up to 30 days for abuse checks. '
    'Gemini with a free key: may be used for training and seen by people; a paid key is not.';

/// Settings → Meal Plan (0.14.0, M2-ai): the switch, hide numbers, the model for meal photos,
/// life outside the gym, the goal and its rate, the quiet streak, and the privacy notes.
/// Nothing here goes online; a photo is sent only from the photo screen's Analyze button.
class MealsCard extends StatefulWidget {
  final AppState s;
  const MealsCard({super.key, required this.s});
  @override
  State<MealsCard> createState() => _MealsCardState();
}

class _MealsCardState extends State<MealsCard> {
  AppState get s => widget.s;
  Future<NutritionTargets>? _t;
  String _key = '';

  /// The targets for the settings as they are now, worked out exactly as the Meal Plan screen
  /// does (the estimate from the logs, careful answers from today's target); read again when a
  /// setting, the profile, the food diary or the workouts move.
  Future<NutritionTargets> _targets() {
    final st = s.settings;
    final p = s.profile;
    final k = '${st.mealGoal}|${st.mealRate}|${st.mealActivity}|${s.bodyKgNow}|${p?.age}|${p?.heightCm}|${p?.sex}|${p?.pregnancy}|${p?.experience}|${s.foodVersion}|${s.historyVersion}';
    if (_t == null || k != _key) {
      _key = k;
      final g = pickedGoal(s);
      _t = inputsNow(s).then((x) => targetsFor(x.$1, g, ratePct: ratePctOf(st.mealRate)));
    }
    return _t!;
  }

  /// Saves a goal / rate / activity tap; says so when a safety rule changed the goal or the
  /// target stays as it was.
  Future<void> _save(Future<GoalChange> change) async {
    final ch = await change;
    if (mounted && ch.tellPerson) toast(context, ch.words(hide: s.settings.mealHide));
  }

  void _openSetup() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MealSetupScreen(s: s)));

  String _pct(int r) => '${(r / 100).toStringAsFixed(2).replaceAll(RegExp(r'0$'), '')} %';

  @override
  Widget build(BuildContext context) {
    final st = s.settings;
    final goal = MealGoal.values.firstWhere((x) => x.name == st.mealGoal, orElse: () => MealGoal.keep);
    final age = trainingAgeOf(s.profile?.experience);
    final range = rateRange(goal, age);
    final picked = st.mealRate == 0 ? (range.normal * 100).round() : (clampRate(goal, age, st.mealRate / 100) * 100).round();
    // from the allowed range, always with the saved rate among them
    final rates = {for (final r in [range.min, range.normal, if (goal == MealGoal.lose) (range.normal + range.max) / 2, range.max]) (r * 100).round(), picked}.toList()..sort();
    final tooYoung = mealTooYoung(s);
    final kg = s.bodyKgNow;
    final choices = mealModelChoices(st.ai);
    final model = choices.any((c) => c.id == st.mealPhotoModel) ? st.mealPhotoModel : '';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(
        child: SwitchListTile(
          key: const Key('mealsOnSwitch'),
          value: st.mealsOn,
          // under 13 the Meal Plan is not offered (it can still be turned off)
          onChanged: tooYoung && !st.mealsOn
              ? null
              : (v) async {
                  await s.saveSettings(st.copyWith(mealsOn: v, mealsOffered: true));
                  s.foodChanged();
                  if (!v) return;
                  // the first time (no target yet): straight on to the goal and targets, as the
                  // "turn it on?" card does
                  final none = (await s.repo.meals.targetBook()).isEmpty;
                  if (none && mounted) _openSetup();
                },
          title: const Text('Meal Plan'),
          subtitle: Dim(tooYoung && !st.mealsOn ? mealTooYoungWords : 'A food diary with calories and macros, targets for your goal, and photo estimates with your AI. Off: nothing about food is shown.', size: 12),
        ),
      ),
      if (!st.mealsOn) const Padding(padding: EdgeInsets.fromLTRB(4, 8, 4, 0), child: Dim(mealDisclaimer, size: 12)),
      if (st.mealsOn) ...[
        SwitchListTile(
          key: const Key('mealHideSwitch'),
          contentPadding: EdgeInsets.zero,
          value: st.mealHide,
          onChanged: (v) => s.saveSettings(st.copyWith(mealHide: v)),
          title: const Text('Hide numbers'),
          subtitle: const Dim('Log what you eat without seeing calories or macros. Foods and portions still show.', size: 12),
        ),
        ListTile(
          key: const Key('mealSetupRow'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Goal and targets'),
          subtitle: const Dim('Body data, careful mode, your goal and how fast, with the targets that follow.', size: 12),
          trailing: const Icon(Icons.chevron_right),
          onTap: _openSetup,
        ),
        const Q('Life outside the gym'),
        _Choices<LifeActivity>(
          key: const Key('mealActivityPills'),
          values: LifeActivity.values,
          label: (a) => lifeActivityLabel[a]!,
          selected: {lifeActivityOf(st.mealActivity)},
          onTap: (a) => _save(saveMealGoal(s, activity: a.name)),
        ),
        Dim('${lifeActivityHelp[lifeActivityOf(st.mealActivity)] ?? ''} $lifeActivityNote'.trim(), size: 12),
        const Q('Goal'),
        _Choices<MealGoal>(
          key: const Key('mealGoalPills'),
          values: MealGoal.values,
          label: (g) => mealGoalLabel[g]!,
          selected: {goal},
          onTap: (g) => _save(saveMealGoal(s, goal: g)),
        ),
        if (goal != MealGoal.keep) ...[
          const Q('How fast (of your body weight a week)'),
          _Choices<int>(
            key: const Key('mealRatePills'),
            values: rates,
            label: (r) => kg == null || st.mealHide ? _pct(r) : '${_pct(r)} (${rateWords(r / 100, kg, s.bodyUnit)})',
            selected: {picked},
            onTap: (r) => _save(saveMealGoal(s, rate: r)),
          ),
        ],
        FutureBuilder<NutritionTargets>(
          future: _targets(),
          builder: (c, snap) {
            final t = snap.data;
            if (t == null) return const SizedBox.shrink();
            final lines = <String>[
              if (t.ok && !st.mealHide) 'Daily target: ${fmtKcal(t.kcal!)} kcal, protein ${t.proteinG} g, carbs ${t.carbsG} g, fat ${t.fatG} g.',
              if (t.status == TargetStatus.needMore) 'For targets the app needs your ${t.missing.join(', ')}: add ${t.missing.length == 1 ? 'it' : 'them'} in the Meal Plan setup.',
              // hidden numbers: the notes that carry a number stay out too
              for (final n in t.notes) if (!st.mealHide || !RegExp(r'\d').hasMatch(n)) n,
            ];
            if (lines.isEmpty) return const SizedBox.shrink();
            return Padding(padding: const EdgeInsets.only(top: 8), child: Dim(lines.join('\n'), size: 12));
          },
        ),
        const Q('Model for meal photos'),
        if (!st.aiOn) const Dim('Photo estimates need Ask AI switched on (Settings → Ask AI). Search, saved foods and typing work without it.', size: 12),
        if (choices.isEmpty)
          const Dim('Meal photos need an AI that can see pictures: Claude, OpenAI, Gemini or your own server with a vision model. The on-phone model and the Claude app cannot; search or type your food instead.', size: 12)
        else ...[
          _Choices<String>(
            key: const Key('mealModelPills'),
            values: [for (final c in choices) c.id],
            label: (id) => choices.firstWhere((c) => c.id == id).label,
            selected: {model},
            onTap: (id) => s.saveSettings(st.copyWith(mealPhotoModel: id)),
          ),
          Dim('${choices.firstWhere((c) => c.id == model).cost}. Photos are looked at with low effort: enough for food, and cheaper. You pay your AI service with your own key.', size: 12),
        ],
        SwitchListTile(
          key: const Key('mealStreakSwitch'),
          contentPadding: EdgeInsets.zero,
          value: st.mealStreak,
          onChanged: (v) => s.saveSettings(st.copyWith(mealStreak: v)),
          title: const Text('Quiet streak line'),
          subtitle: const Dim('A small line in food History with the days you logged. No reminders, no pressure.', size: 12),
        ),
        const Q('Privacy'),
        const Dim(mealPrivacyText, size: 12),
        const SizedBox(height: 8),
        const Dim(mealDisclaimer, size: 12),
      ],
    ]);
  }
}

/// One pick from a few long choices, as rows that wrap at any text size (chips do not wrap).
class _Choices<T> extends StatelessWidget {
  final List<T> values;
  final String Function(T) label;
  final Set<T> selected;
  final void Function(T) onTap;
  const _Choices({super.key, required this.values, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => Column(children: [
        for (final v in values)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            selected: selected.contains(v),
            leading: Icon(selected.contains(v) ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: selected.contains(v) ? C.teal : C.dim),
            title: Text(label(v)),
            onTap: () => onTap(v),
          ),
      ]);
}
