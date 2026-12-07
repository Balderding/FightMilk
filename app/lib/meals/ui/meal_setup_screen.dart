import 'package:flutter/material.dart';

import '../../domain/plan.dart' show weekdayShort;
import '../../domain/units.dart';
import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../nutrition.dart';
import 'meal_gauge.dart';
import 'meal_ui.dart';

/// Goal and targets: life outside the gym, lose / keep / gain and how fast, any missing body
/// data (asked once, saved to the profile), careful mode, and the disclaimer. Saving turns the
/// Meal Plan on and sets the targets from today (older days keep theirs).
///
/// Everyone gets targets; "lose" is refused below BMI 18.5 and in careful mode (pregnancy, after a birth),
/// which also adds the extra the maths gives by trimester or breastfeeding. Training-day / rest-day
/// targets are one switch (off by default, kept with the target).
class MealSetupScreen extends StatefulWidget {
  final AppState? s;
  const MealSetupScreen({super.key, this.s});
  @override
  State<MealSetupScreen> createState() => _MealSetupScreenState();
}

class _MealSetupScreenState extends State<MealSetupScreen> {
  late final AppState s = appFor(widget.s);
  NutritionInputs? base; // from the app: body data, training, the estimate from the logs
  late LifeActivity activity = lifeActivityOf(s.settings.mealActivity);
  late MealGoal goal = MealGoal.values.firstWhere((g) => g.name == s.settings.mealGoal, orElse: () => MealGoal.keep);
  late double? rate = ratePctOf(s.settings.mealRate);
  final weight = TextEditingController(), height = TextEditingController(), age = TextEditingController();
  String? sex; // asked when the profile has none: 'm' | 'f' | '' (rather not say)
  int? trimester;
  bool breastfeeding = false;
  bool split = false; // training-day / rest-day targets (off by default)
  final months = TextEditingController();
  // while the age box has focus a lone first digit ("3" of "34") is not judged yet
  final ageFocus = FocusNode();
  late final List<String> missing; // asked once, from the profile at open
  bool saving = false;

  @override
  void initState() {
    super.initState();
    final p = s.profile;
    missing = [
      if (s.bodyKgNow == null) 'weight',
      if (p?.heightCm == null) 'height',
      if (p?.age == null) 'age',
    ];
    ageFocus.addListener(() {
      if (mounted) setState(() {});
    });
    _load();
  }

  Future<void> _load() async {
    // the same inputs as Settings and the Meal Plan screen (body data typed here before the app
    // had a profile comes back from today's target)
    final (i, cur) = await inputsNow(s);
    final c = carefulOf(cur);
    if (!mounted) return;
    setState(() {
      base = i;
      trimester = c.trimester;
      breastfeeding = c.breastfeeding;
      split = splitOnOf(cur);
      if (c.months != null) months.text = '${c.months}';
    });
  }

  @override
  void dispose() {
    for (final x in [weight, height, age, months]) {
      x.dispose();
    }
    ageFocus.dispose();
    super.dispose();
  }

  double? get _kg => weight.text.trim().isEmpty ? base?.kg : parseBody(weight.text, s.bodyUnit);
  double? get _cm {
    if (height.text.trim().isEmpty) return base?.heightCm;
    final v = readNum(height.text);
    return v == null ? null : fromLen(v, s.lenUnit);
  }

  int? get _age {
    final t = age.text.trim();
    if (t.isEmpty) return base?.age;
    // still typing: one digit is most likely the start of a two-digit age
    if (t.length < 2 && ageFocus.hasFocus) return null;
    return int.tryParse(t);
  }
  String? get _sex => s.profile?.sex ?? (sex == null ? base?.sex : (sex!.isEmpty ? null : sex));

  NutritionInputs? get inputs {
    final b = base;
    if (b == null) return null;
    return NutritionInputs(
      kg: _kg,
      heightCm: _cm,
      age: _age,
      sex: _sex,
      activity: activity,
      trainingAge: b.trainingAge,
      trainingKcalPerDay: b.trainingKcalPerDay,
      adaptiveKcal: b.adaptiveKcal,
      pregnancy: b.pregnancy,
      trimester: trimester,
      breastfeeding: breastfeeding,
      monthsSinceBirth: int.tryParse(months.text.trim()),
      loggedFatPct: b.loggedFatPct,
    );
  }

  Future<void> _save(NutritionInputs i, NutritionTargets t) async {
    setState(() => saving = true);
    final p = s.profile;
    if (p != null) {
      final kgTyped = weight.text.trim().isNotEmpty ? _kg : null;
      final cmTyped = height.text.trim().isNotEmpty ? _cm : null;
      final ageTyped = age.text.trim().isNotEmpty ? int.tryParse(age.text.trim()) : null;
      final sexTyped = p.sex == null && sex != null && sex!.isNotEmpty ? sex : null;
      if (kgTyped != null || cmTyped != null || ageTyped != null || sexTyped != null) {
        await s.saveProfile(p.copyWith(bodyKg: kgTyped, heightCm: cmTyped, age: ageTyped, sex: sexTyped));
      }
    }
    // no profile yet (the workout setup not done): the typed body data is kept with the target
    // and read back from there (see typedOf) until a profile exists; no profile is made here
    final typed = p == null ? <String, dynamic>{'kg': i.kg, 'cm': i.heightCm, 'age': i.age, if (i.sex != null) 'sex': i.sex} : const <String, dynamic>{};
    final r = rate;
    // a goal a safety rule changed is saved as the goal in use (as Settings and the AI do)
    final changed = t.ok && t.goal != goal;
    await s.saveSettings(s.settings.copyWith(
      mealsOn: true,
      mealsOffered: true,
      mealActivity: activity.name,
      mealGoal: (t.ok ? t.goal : goal).name,
      mealRate: r == null || changed ? 0 : (r * 100).round().clamp(0, 100),
    ));
    if (t.ok) {
      try {
        await s.repo.meals.setTarget(targetRow(t, todayKey(), trimester: trimester, breastfeeding: breastfeeding, months: int.tryParse(months.text.trim()), more: typed, splitOn: split, splitDays: planWeekdays(s)));
      } on ArgumentError catch (e) {
        if (mounted) toast(context, 'Target not saved: ${e.message}');
      }
    }
    s.foodChanged();
    if (mounted) Navigator.maybePop(context);
  }

  bool _fieldBad(String what, NutritionInputs i) => i.missing.contains(what);

  @override
  Widget build(BuildContext context) {
    final i = inputs;
    final hide = s.settings.mealHide;
    final kb = !keyboardHidden;
    return Scaffold(
      appBar: AppBar(title: const Text('Goal and targets')),
      body: SafeArea(
        child: i == null
            ? const Center(child: CircularProgressIndicator())
            : Builder(builder: (context) {
                final t = targetsFor(i, goal, ratePct: rate);
                final bmi = i.bmi;
                final loseBlocked = i.careful || (bmi != null && bmi < loseBmiFloor);
                final range = rateRange(goal, i.trainingAge);
                final r = clampRate(goal, i.trainingAge, rate);
                return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
                  Container(
                    key: const Key('mealDisclaimer'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(12)),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.info_outline, color: C.dim),
                      const SizedBox(width: 10),
                      Expanded(child: Dim(mealDisclaimer, size: 13)),
                    ]),
                  ),
                  ...[
                    if (missing.isNotEmpty || (s.profile?.sex == null)) ...[
                      const Q('About you (asked once, stays on your phone)'),
                      if (missing.contains('weight'))
                        TextField(
                          key: const Key('setupWeight'),
                          controller: weight,
                          enableIMEPersonalizedLearning: kb,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(labelText: 'Body weight', suffixText: bodyLabel(s.bodyUnit), errorText: weight.text.isNotEmpty && _fieldBad('weight', i) ? 'This doesn\'t read as a body weight' : null),
                        ),
                      if (missing.contains('height'))
                        TextField(
                          key: const Key('setupHeight'),
                          controller: height,
                          enableIMEPersonalizedLearning: kb,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(labelText: 'Height', suffixText: lengthUnit(s.lenUnit), errorText: height.text.isNotEmpty && _fieldBad('height', i) ? 'This doesn\'t read as a height' : null),
                        ),
                      if (missing.contains('age'))
                        TextField(
                          key: const Key('setupAge'),
                          controller: age,
                          focusNode: ageFocus,
                          enableIMEPersonalizedLearning: kb,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(labelText: 'Age', suffixText: 'years', errorText: age.text.isNotEmpty && !(age.text.trim().length < 2 && ageFocus.hasFocus) && _fieldBad('age', i) ? 'This doesn\'t read as an age' : null),
                        ),
                      if (s.profile?.sex == null) ...[
                        const SizedBox(height: 8),
                        const Dim('Sex (for the resting estimate; optional)', size: 13),
                        Wrap(spacing: 8, children: [
                          for (final (v, l) in const [('m', 'Male'), ('f', 'Female'), ('', 'Rather not say')]) ChoiceChip(label: Text(l), selected: (sex ?? '') == v && sex != null, onSelected: (_) => setState(() => sex = v)),
                        ]),
                      ],
                    ],
                    if (i.careful) ...[
                      const Q('Careful mode'),
                      Dim(i.pregnancy == 'pregnant' ? 'You are in careful mode for pregnancy: no calorie gap, only what the stage adds.' : 'You are in careful mode after a birth: no calorie gap.', size: 13),
                      if (i.pregnancy == 'pregnant')
                        Wrap(spacing: 8, children: [
                          for (final (v, l) in const [(1, 'Weeks 1-13'), (2, 'Weeks 14-27'), (3, 'Weeks 28+')]) ChoiceChip(label: Text(l), selected: trimester == v, onSelected: (on) => setState(() => trimester = on ? v : null)),
                        ]),
                      if (i.pregnancy == 'postpartum') ...[
                        SwitchListTile(contentPadding: EdgeInsets.zero, value: breastfeeding, onChanged: (v) => setState(() => breastfeeding = v), title: const Text('Breastfeeding')),
                        if (breastfeeding)
                          TextField(
                            controller: months,
                            enableIMEPersonalizedLearning: kb,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(labelText: 'Months since the birth', suffixText: 'months'),
                          ),
                      ],
                    ],
                    const Q('Your day outside the gym'),
                    RadioGroup<LifeActivity>(
                      groupValue: activity,
                      onChanged: (v) => setState(() => activity = v!),
                      child: Column(children: [
                        for (final a in LifeActivity.values)
                          RadioListTile<LifeActivity>(
                            key: Key('activity_${a.name}'),
                            contentPadding: EdgeInsets.zero,
                            value: a,
                            title: Text(lifeActivityLabel[a]!),
                            subtitle: Dim(lifeActivityHelp[a]!, size: 12),
                          ),
                      ]),
                    ),
                    const Dim(lifeActivityNote, size: 12),
                    const Q('Your goal'),
                    Wrap(spacing: 8, runSpacing: 4, children: [
                      for (final g in MealGoal.values)
                        ChoiceChip(
                          key: Key('goal_${g.name}'),
                          label: Text(mealGoalLabel[g]!),
                          selected: goal == g,
                          onSelected: g == MealGoal.lose && loseBlocked
                              ? null
                              : (_) => setState(() {
                                    goal = g;
                                    rate = null;
                                  }),
                        ),
                    ]),
                    if (loseBlocked)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Dim(i.careful ? 'Losing is not offered in careful mode.' : 'Losing is not offered at your weight and height (BMI under 18.5).', size: 12),
                      ),
                    if (goal != MealGoal.keep && t.goal != MealGoal.keep && range.max > range.min) ...[
                      const SizedBox(height: 8),
                      // hidden numbers: no "about 0.4 kg a week", the % only (as Settings' pills)
                      Text(i.kg == null || hide ? 'How fast: ${r.toStringAsFixed(2)} % of your weight a week' : 'How fast: ${rateWords(r, i.kg!, s.bodyUnit)} (${r.toStringAsFixed(2)} % a week)', key: const Key('setupRateWords')),
                      Slider(
                        key: const Key('setupRate'),
                        min: range.min,
                        max: range.max,
                        divisions: ((range.max - range.min) / 0.05).round(),
                        value: r,
                        label: '${r.toStringAsFixed(2)} %',
                        semanticFormatterCallback: (v) => i.kg == null || hide ? '${v.toStringAsFixed(2)} percent a week' : rateWords(v, i.kg!, s.bodyUnit),
                        onChanged: (v) => setState(() => rate = (v * 100).round() / 100),
                      ),
                      Dim(goal == MealGoal.lose ? 'Slower keeps more strength and is easier to keep up.' : 'Slower adds less fat with the muscle.', size: 12),
                    ],
                    const Q('Your targets'),
                    _targets(t, hide),
                    if (t.ok) _split(t, hide),
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const Key('setupSave'),
                      onPressed: saving || t.status == TargetStatus.needMore ? null : () => _save(i, t),
                      child: Text(s.settings.mealsOn ? 'Save' : 'Save and turn on the Meal Plan'),
                    ),
                    if (t.status == TargetStatus.needMore) Padding(padding: const EdgeInsets.only(top: 6), child: Dim('Fill in your ${t.missing.join(', ')} above first.', size: 12)),
                    const SizedBox(height: 8),
                    const Dim(estimateFooter, size: 12),
                  ],
                ]);
              }),
      ),
    );
  }

  /// The training-day / rest-day switch (off by default) and that split's numbers.
  Widget _split(NutritionTargets t, bool hide) {
    final days = planWeekdays(s);
    final sp = split ? daySplitFor(t, days.length) : null;
    final note = !split
        ? null
        : t.careful
            ? 'Careful mode keeps every day the same.'
            : days.isEmpty
                ? 'This uses your plan weekdays. Pick them in your plan setup ("Train on set weekdays?") and the split starts.'
                : days.length == 7
                    ? 'Every day is a plan day, so every day gets the same target.'
                    : sp == null
                        ? 'No room for a split at these targets, so every day gets the same target.'
                        : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 8),
      SwitchListTile(
        key: const Key('setupSplit'),
        contentPadding: EdgeInsets.zero,
        value: split,
        onChanged: (v) => setState(() => split = v),
        title: const Text('More on training days, less on rest days'),
        subtitle: const Dim('Plan days get more calories, all of it carbs; the other days a little less. The week\'s total stays the same.', size: 12),
      ),
      if (sp != null)
        Text(
          hide
              ? 'Training days: ${days.map((d) => weekdayShort[d - 1]).join(', ')}. Numbers are hidden.'
              : 'Training days (${days.map((d) => weekdayShort[d - 1]).join(', ')}): ${fmtKcal(sp.trainKcal)} kcal, carbs ${sp.trainCarbs} g · rest days: ${fmtKcal(sp.restKcal)} kcal, carbs ${sp.restCarbs} g',
          key: const Key('setupSplitNumbers'),
        ),
      if (note != null) Dim(note, size: 12),
    ]);
  }

  Widget _targets(NutritionTargets t, bool hide) {
    switch (t.status) {
      case TargetStatus.needMore:
        return Dim('Targets show here once your ${t.missing.join(', ')} ${t.missing.length == 1 ? 'is' : 'are'} filled in.', size: 14);
      case TargetStatus.ok:
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (hide)
            const Text('Your targets are worked out. Numbers are hidden (Settings, Meal Plan).', key: Key('setupTargets'))
          else
            Text('${fmtKcal(t.kcal!)} kcal a day · protein ${t.proteinG} g · carbs ${t.carbsG} g · fat ${t.fatG} g', key: const Key('setupTargets'), style: const TextStyle(fontWeight: FontWeight.w700)),
          if (!hide) Dim(t.adaptive ? 'Maintenance about ${fmtKcal(t.maintenanceKcal!)} kcal, learnt from your logs.' : 'Maintenance about ${fmtKcal(t.maintenanceKcal!)} kcal (a first estimate; it learns from your logs after a few weeks).', size: 12),
          if (t.adaptive) const Dim(adaptiveHelp, size: 12),
          for (final n in t.notes)
            if (!hide || !RegExp(r'\d').hasMatch(n)) Padding(padding: const EdgeInsets.only(top: 4), child: Dim(n, size: 13)),
        ]);
    }
  }
}
