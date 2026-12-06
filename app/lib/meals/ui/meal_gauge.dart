import '../../domain/units.dart';
import '../../ui/app_state.dart';
import '../entry.dart';
import '../nutrition.dart';

/// Everything the gain/lose gauge and the setup screen need, read from the app in one go: the
/// person's body data, life activity, training from the log, the estimate learnt from the logs,
/// the targets that follow and how the last weeks sit against the plan.
class MealPlanState {
  final NutritionInputs inputs;
  final MealGoal goal; // what the person picked (targets.goal may be keep when lose was refused)
  final double? ratePct; // the picked rate, % a week (null = the goal's usual)
  final NutritionTargets targets;
  final OnTrack track;
  final MealTarget? current; // the target in use today (null when today's safety rules hide it)
  final TargetHidden? hidden; // why today's stored target is hidden, if it is
  final BodyUnit bodyUnit;
  const MealPlanState({required this.inputs, required this.goal, required this.ratePct, required this.targets, required this.track, required this.current, required this.bodyUnit, this.hidden});

  /// "Lose weight, about 0.4 kg a week" (no figures with hidden numbers).
  String goalWords({bool hide = false}) {
    final g = targets.ok ? targets.goal : goal;
    final label = mealGoalLabel[g]!;
    // no worked-out targets yet (age or height missing): the rate would read "about 0 lb a week"
    if (g == MealGoal.keep || hide || inputs.kg == null || !targets.ok) return label;
    return '$label, about ${rateWords(targets.ratePct, inputs.kg!, bodyUnit)}';
  }
}

/// The picked rate from Settings (hundredths of a % a week; 0 = the goal's usual).
double? ratePctOf(int stored) => stored <= 0 ? null : stored / 100;

/// The goal picked in Settings.
MealGoal pickedGoal(AppState s) => MealGoal.values.firstWhere((g) => g.name == s.settings.mealGoal, orElse: () => MealGoal.keep);

/// The body data and training as the maths wants them. [trimester] / [breastfeeding] /
/// [monthsSinceBirth] are the careful-mode answers kept with the target (see [carefulOf]).
/// [typed] is the target that holds body data the setup kept while the app had no profile yet
/// (see [typedOf]); a profile, once there, always wins.
Future<NutritionInputs> inputsFor(AppState s, {String? activity, int? trimester, bool breastfeeding = false, int? monthsSinceBirth, DateTime? now, MealTarget? typed}) async {
  final today = now ?? DateTime.now();
  final p = s.profile;
  final ty = typedOf(p == null ? typed : null);
  final kg = s.bodyKgNow ?? ty.kg;
  var training = 0.0;
  if (kg != null) {
    try {
      final times = await s.repo.workoutTimes(since: today.subtract(const Duration(days: 7)));
      training = trainingKcal([for (final (_, a, b) in times) TrainedSession(a, b.difference(a).inSeconds / 60)], kg, today);
    } catch (_) {}
  }
  double? adaptive;
  final pre = NutritionInputs(kg: kg, heightCm: p?.heightCm ?? ty.cm, age: p?.age ?? ty.age, sex: p?.sex ?? ty.sex, activity: lifeActivityOf(activity ?? s.settings.mealActivity), trainingAge: trainingAgeOf(p?.experience), trainingKcalPerDay: training, pregnancy: p?.pregnancy);
  final formula = pre.formulaKcal, resting = pre.restingKcal;
  if (formula != null && resting != null && p?.pregnancy == null) {
    try {
      final (intake, weighs) = await _logs(s, today);
      adaptive = replayMaintenance(intake, weighs, today: today, formulaKcal: formula, restingKcal: resting)?.kcal;
    } catch (_) {}
  }
  return NutritionInputs(
    kg: kg,
    heightCm: pre.heightCm,
    age: pre.age,
    sex: pre.sex,
    activity: pre.activity,
    trainingAge: pre.trainingAge,
    trainingKcalPerDay: training,
    adaptiveKcal: adaptive,
    pregnancy: p?.pregnancy,
    trimester: trimester,
    breastfeeding: breastfeeding,
    monthsSinceBirth: monthsSinceBirth,
  );
}

/// The last 120 days of logged food and weigh-ins.
Future<(List<DayIntake>, List<WeighIn>)> _logs(AppState s, DateTime today) async {
  final to = dayKey(today), from = addDays(to, -120);
  final totals = await s.repo.meals.totals(from, to);
  final intake = [for (final t in totals.values) DayIntake.ymd(t.day, t.kcal)];
  final weighs = [for (final (at, kg) in await s.bodySeries()) WeighIn(at, kg)];
  return (intake, weighs);
}

/// The careful-mode answers kept in the newest target's extra JSON (no Settings field).
({int? trimester, bool breastfeeding, int? months}) carefulOf(MealTarget? t) {
  final x = t?.extra ?? const {};
  return (trimester: (x['trimester'] as num?)?.toInt(), breastfeeding: x['breastfeeding'] == true, months: (x['months'] as num?)?.toInt());
}

/// Body data typed in the setup before the app had a profile, kept in the target's extra JSON.
({double? kg, double? cm, int? age, String? sex}) typedOf(MealTarget? t) {
  final x = t?.extra ?? const <String, dynamic>{};
  final sex = x['sex'];
  return (kg: (x['kg'] as num?)?.toDouble(), cm: (x['cm'] as num?)?.toDouble(), age: (x['age'] as num?)?.toInt(), sex: sex is String && sex.isNotEmpty ? sex : null);
}

/// The answers a new target row carries over from [t]: careful mode and any typed body data.
Map<String, dynamic> carriedOf(MealTarget? t) {
  final x = t?.extra ?? const <String, dynamic>{};
  return {for (final k in const ['trimester', 'breastfeeding', 'months', 'kg', 'cm', 'age', 'sex']) if (x[k] != null) k: x[k]};
}

/// The inputs for today with the careful-mode answers (and typed body data) of today's target,
/// and that target as stored. The ONE way Settings, the AI and the Meal Plan screens read them.
Future<(NutritionInputs, MealTarget?)> inputsNow(AppState s, {String? activity, DateTime? now}) async {
  final today = now ?? DateTime.now();
  final cur = await s.repo.meals.targetOn(dayKey(today));
  final c = carefulOf(cur);
  final i = await inputsFor(s, activity: activity, trimester: c.trimester, breastfeeding: c.breastfeeding, monthsSinceBirth: c.months, now: today, typed: cur);
  return (i, cur);
}

/// The whole state for today, from the saved settings.
Future<MealPlanState> loadPlanState(AppState s, {DateTime? now}) async {
  final today = now ?? DateTime.now();
  final (i, raw) = await inputsNow(s, now: today);
  final cur = effectiveTarget(s, raw);
  final goal = pickedGoal(s);
  final rate = ratePctOf(s.settings.mealRate);
  final t = targetsFor(i, goal, ratePct: rate);
  EnergyWindow? w;
  try {
    final (intake, weighs) = await _logs(s, today);
    w = energyWindow(intake, weighs, today: today);
  } catch (_) {}
  final track = onTrack(targets: t, trainingAge: i.trainingAge, window: w, currentKcal: cur?.kcal.round(), hideNumbers: s.settings.mealHide);
  return MealPlanState(inputs: i, goal: goal, ratePct: rate, targets: t, track: track, current: cur, bodyUnit: s.bodyUnit, hidden: targetHiddenWhy(s, raw));
}

/// The target row for [t] from [day] on, with the careful-mode answers kept. [more] goes into
/// the extra JSON first (e.g. [carriedOf] the old row, or 'by': 'ai'); [id] replaces that row.
MealTarget targetRow(NutritionTargets t, String day, {String? id, int? trimester, bool breastfeeding = false, int? months, Map<String, dynamic> more = const {}}) => MealTarget(
      id: id,
      fromDay: day,
      kcal: t.kcal!.toDouble(),
      protein: t.proteinG?.toDouble(),
      carbs: t.carbsG?.toDouble(),
      fat: t.fatG?.toDouble(),
      goal: t.goal.name,
      extra: {
        ...more,
        if (trimester != null) 'trimester': trimester,
        if (breastfeeding) 'breastfeeding': true,
        if (months != null) 'months': months,
        if (t.adaptive) 'adaptive': true,
      },
    );

// ---------------------------------------------------------------- one goal change

/// A goal change from Settings or the AI, worked out before it is saved (both save the same way).
class GoalChange {
  final MealGoal asked;
  final int rate; // hundredths of a % a week asked for (0 = the goal's usual)
  final NutritionTargets targets;
  final bool hadTarget; // a target was in use today before the change
  const GoalChange(this.asked, this.rate, this.targets, {this.hadTarget = false});

  /// The goal saved: a refused "lose" (BMI under 18.5, careful mode) and a careful-mode "gain"
  /// are saved as keep.
  MealGoal get saved => targets.ok ? targets.goal : asked;

  /// The rate saved (0 when a safety rule changed the goal).
  int get savedRate => targets.ok && targets.goal != asked ? 0 : rate;

  /// A new target row is written only when the targets are worked out; otherwise the target in
  /// use stays as it is (and the words say so).
  bool get writesTarget => targets.ok;

  /// A safety rule changed the goal asked for.
  bool get changed => targets.ok && targets.goal != asked;

  /// Worth a line to the person: a safety rule changed the goal, or no target was worked out.
  bool get tellPerson => changed || !targets.ok;

  /// "Lose weight (0.5 % a week), 2,100 kcal a day from today"; "Keep my weight, 2,600 kcal a day
  /// from today. This app doesn't set goals in that range. ..."; "Gain weight, target unchanged
  /// until your height is in the Meal Plan setup"; "Gain weight, no calorie targets. ...".
  String words({bool hide = false}) {
    final t = targets;
    final b = StringBuffer(mealGoalLabel[saved]!);
    if (t.ok && t.goal != MealGoal.keep) b.write(' (${t.ratePct.toStringAsFixed(2).replaceAll(RegExp(r'0$'), '')} % a week)');
    switch (t.status) {
      case TargetStatus.ok:
        if (!hide) b.write(', ${fmtKcal(t.kcal!)} kcal a day from today');
      case TargetStatus.needMore:
        final what = '${t.missing.join(' and ')} ${t.missing.length == 1 ? 'is' : 'are'} in the Meal Plan setup';
        b.write(hadTarget ? ', target unchanged until your $what' : ', no target until your $what');
      case TargetStatus.under18:
      case TargetStatus.tooYoung:
        b.write(', no calorie targets');
    }
    // the safety words carry no calorie numbers, so they stay with hidden numbers too
    if ((changed || t.status == TargetStatus.under18 || t.status == TargetStatus.tooYoung) && t.notes.isNotEmpty) b.write('. ${t.notes.first}');
    return b.toString();
  }

  /// The row to save from [day], carrying the careful answers and typed body data of [cur].
  MealTarget row(String day, MealTarget? cur, {String? id, String? by}) => targetRow(targets, day, id: id, more: {...carriedOf(cur), if (by != null) 'by': by});
}

/// The change to [goal] at [rate] (hundredths of a % a week, 0 = usual) for [i].
GoalChange goalChange(NutritionInputs i, MealGoal goal, int rate, {bool hadTarget = false}) =>
    GoalChange(goal, rate, targetsFor(i, goal, ratePct: rate == 0 ? null : rate / 100), hadTarget: hadTarget);

/// Settings → Meal Plan: saves the goal, rate and activity and sets today's target from them
/// (replacing a target Settings set earlier today, so taps do not pile up rows). The same rules
/// as the AI's "food goal": a refused lose saves keep; no targets worked out = no new row.
Future<GoalChange> saveMealGoal(AppState s, {MealGoal? goal, int? rate, String? activity, DateTime? now}) async {
  final st = s.settings;
  final g = goal ?? pickedGoal(s);
  final r = rate ?? (goal != null && goal.name != st.mealGoal ? 0 : st.mealRate);
  final act = activity ?? st.mealActivity;
  final at = now ?? DateTime.now();
  final (i, cur) = await inputsNow(s, activity: act, now: at);
  final ch = goalChange(i, g, r, hadTarget: effectiveTarget(s, cur) != null);
  await s.saveSettings(st.copyWith(mealGoal: ch.saved.name, mealRate: ch.savedRate, mealActivity: act));
  if (ch.writesTarget) {
    final today = dayKey(at);
    final same = cur != null && cur.fromDay == today && !cur.onlyDay && cur.extra['by'] != 'ai';
    await s.repo.meals.setTarget(ch.row(today, cur, id: same ? cur.id : null));
  }
  s.foodChanged();
  return ch;
}

// ---------------------------------------------------------------- stored targets, safely

/// Why a stored target is not shown now.
enum TargetHidden {
  /// The profile now says under 18 (or under 13): no calorie targets at all.
  young,

  /// A 'lose' target that is refused now (careful mode, or BMI under 18.5).
  loseRefused,
}

/// The one-line note for a hidden 'lose' target (Today card, Meal Plan).
const updateGoalWords = 'Losing weight is not offered for you now, so no target is shown. Update your goal in Meal Plan, Goal and targets.';

/// The person is under 13 by the profile: the Meal Plan is not offered.
bool mealTooYoung(AppState s) {
  final a = s.profile?.age;
  return a != null && a > 0 && a < 13;
}

/// Why [t] is not shown with today's profile, or null when it is shown.
TargetHidden? targetHiddenWhy(AppState s, MealTarget? t) {
  if (t == null) return null;
  final p = s.profile;
  final ty = typedOf(p == null ? t : null);
  final age = p?.age ?? ty.age;
  if (age != null && age > 0 && age < 18) return TargetHidden.young;
  if (t.goal == MealGoal.lose.name) {
    if (p?.pregnancy == 'pregnant' || p?.pregnancy == 'postpartum') return TargetHidden.loseRefused;
    final kg = s.bodyKgNow ?? ty.kg, cm = p?.heightCm ?? ty.cm;
    if (kg != null && cm != null && cm > 0 && bmiOf(kg, cm) < loseBmiFloor) return TargetHidden.loseRefused;
  }
  return null;
}

/// A stored target as it may be shown now: null for the under-18s, and null for a 'lose' target
/// that is refused now (the Today card and Meal Plan add [updateGoalWords]). Every screen and
/// answer reads stored targets through this or [effectiveBook].
MealTarget? effectiveTarget(AppState s, MealTarget? t) => targetHiddenWhy(s, t) == null ? t : null;

/// The target book with [effectiveTarget] applied to every day (History, calendar, charts,
/// averages); empty for the under-18s.
TargetBook effectiveBook(AppState s, TargetBook b) {
  final a = s.profile?.age;
  if (a != null && a > 0 && a < 18) return TargetBook(const []);
  return b.showing((t) => effectiveTarget(s, t));
}
