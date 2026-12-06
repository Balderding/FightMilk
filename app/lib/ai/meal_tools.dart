import 'package:uuid/uuid.dart';

import '../meals/entry.dart';
import '../meals/food.dart';
import '../meals/nutrition.dart';
import '../meals/ui/meal_gauge.dart' show TargetHidden, effectiveBook, effectiveTarget, goalChange, inputsNow, targetHiddenWhy;
import '../ui/app_state.dart';
import 'log_query.dart' show LogAnswer, LogPeriod, logDay, periodById;

/// The Meal Plan for the AI (0.14.0, M2-ai). Read-only look-ups answered on the phone from the
/// food diary (the answer is shown, never sent back), and write tools that go through the usual
/// Ask me first / Auto and the AI changes Undo, like every other AI change:
///
///   ASK: food_day [today|yesterday|YYYY-MM-DD]
///   ASK: food_average <period>
///   ASK: food_target [today|YYYY-MM-DD]
///   DO: food log [day] <slot> <grams>g|<n>x <food name>
///   DO: food quick [day] <slot> <kcal> [p=<g>] [c=<g>] [f=<g>] [<name>]
///   DO: food copy <from day> <to day> [<slot>]
///   DO: food goal lose|keep|gain [<rate>%]
///
/// None of it is offered while the Meal Plan is off; "hide numbers" keeps kcal and macro numbers
/// out of every answer and every change line. Nothing is sent anywhere.

/// Thrown for a food tool line the app refuses (tools.dart turns it into its own error).
class MealToolError implements Exception {
  final String why;
  MealToolError(this.why);
  @override
  String toString() => why;
}

const _uuid = Uuid();
const mealOffWords = 'the Meal Plan is off. Turn it on in Settings → Meal Plan first.';
const _hiddenWords = 'Numbers are hidden (Settings → Meal Plan → Hide numbers).';

/// The tools as the AI reads them (only in the tool list while the Meal Plan is on).
String mealToolHelp({bool hide = false}) => '''
Meal Plan (the person's food diary). Look-ups, one line each, answered on the phone (you do not see the answer):
ASK: food_day [today|yesterday|YYYY-MM-DD]       what was eaten that day, totals against that day's target
ASK: food_average this_week|last_week|this_month|last_month|last_30_days|last_90_days   average per logged day
ASK: food_target [today|YYYY-MM-DD]              the calorie and macro targets on that day, and the goal
DO: food log [yesterday|YYYY-MM-DD] breakfast|lunch|dinner|snack <grams>g <food name>   a food from the app's food list (or the person's own foods)
DO: food log [day] <slot> <n>x <food name>       n of the food's usual portion (2x egg = two eggs)
DO: food quick [day] <slot> <kcal> [p=<g>] [c=<g>] [f=<g>] [<name>]   calories only, when the food is not in the list
DO: food copy <from day> <to day> [<slot>]       copy a meal or a whole day (days: today, yesterday or YYYY-MM-DD)
DO: food goal lose|keep|gain [<rate>%]           the weight goal; the targets follow (lose 0.25-1 % a week, gain 0.1-0.5 %)
${hide ? 'The person hides food numbers: never write calories or grams of protein, carbs or fat in SAY.\n' : ''}About food: no shaming, no medical advice, nothing for insulin or medicine dosing, no weight predictions.
''';

// ---------------------------------------------------------------- what is read before checking

class _Seen {
  final FoodList? foods;
  final NutritionInputs inputs;
  final MealTarget? current; // today's target as stored (careful answers ride along)
  const _Seen(this.foods, this.inputs, this.current);
}

final _seen = Expando<_Seen>();

/// Reads the food list, the person's own foods, the targets and the body numbers once, before an
/// AI reply or a quick command is checked (checking is not async). [foods] for tests.
Future<void> warmMealTools(AppState s, {FoodList? foods}) async {
  if (!s.settings.mealsOn) return;
  FoodList? list;
  try {
    final base = foods ?? await FoodList.load();
    final mine = await s.repo.meals.myFoods();
    list = base.withCustom([for (final m in mine) foodOfMine(m)]);
  } catch (_) {
    list = foods;
  }
  // the same inputs as Settings and the Meal Plan screen: careful answers from today's target,
  // the estimate learnt from the logs
  final (inputs, cur) = await inputsNow(s);
  _seen[s] = _Seen(list, inputs, cur);
}

/// The warmed food list (null until [warmMealTools] ran with the Meal Plan on).
FoodList? warmedFoods(AppState s) => _seen[s]?.foods;

// ---------------------------------------------------------------- words and numbers

String _r(double v) => v.round().toString();
String _kcal(double v) => '${fmtKcal(v.round())} kcal';

/// A day key from a word: today, yesterday, tomorrow or YYYY-MM-DD (a real day the diary takes).
String? dayFromWord(String w, DateTime now) {
  final today = dayKey(now);
  switch (w) {
    case 'today':
      return today;
    case 'yesterday':
      return addDays(today, -1);
    case 'tomorrow':
      return addDays(today, 1);
  }
  final d = parseDay(w);
  if (d == null || dayKey(d) != w || !diaryDay(w, now: now)) return null;
  return w;
}

/// "today", "yesterday", or "Mon 1 Dec".
String dayWords(String day, DateTime now) {
  final t = dayKey(now);
  if (day == t) return 'today';
  if (day == addDays(t, -1)) return 'yesterday';
  if (day == addDays(t, 1)) return 'tomorrow';
  final d = parseDay(day);
  return d == null ? day : logDay(d, now);
}

String _slotOf(String w) {
  final x = w == 'snacks' ? 'snack' : w;
  if (!mealSlots.contains(x)) throw MealToolError('the meal is breakfast, lunch, dinner or snack.');
  return x;
}

/// The meal slot for a time of day (quick commands with no meal named).
String slotAt(DateTime t) => t.hour < 11 ? 'breakfast' : t.hour < 15 ? 'lunch' : t.hour < 21 ? 'dinner' : 'snack';

double? _num(String v) => double.tryParse(v.replaceAll(',', '.'));

// ---------------------------------------------------------------- the write tools

/// One checked food change: its words, what it does, and what Undo takes back.
class MealChange {
  final String says;
  final Future<void> Function(AppState s) run;
  final String? batch; // diary rows written with this batch
  final String? target; // a target row with this id
  const MealChange(this.says, this.run, {this.batch, this.target});
}

/// The checked change for "food ..." ([w] = the words after "food", as typed). [now] for tests.
MealChange mealRecord(List<String> w, AppState s, {DateTime? now}) {
  if (!s.settings.mealsOn) throw MealToolError(mealOffWords);
  final at = now ?? DateTime.now();
  final words = [for (final x in w) if (x.trim().isNotEmpty) x.trim()];
  final low = [for (final x in words) x.toLowerCase()];
  String a(int k) => k < low.length ? low[k] : '';
  switch (a(0)) {
    case 'log' || 'add':
      return _log(words.sublist(1), low.sublist(1), s, at);
    case 'quick':
      return _quick(low.sublist(1), words.sublist(1), s, at);
    case 'copy':
      return _copy(low.sublist(1), s, at);
    case 'goal':
      return _goal(low.sublist(1), s, at);
  }
  throw MealToolError('food tools are log, quick, copy and goal.');
}

/// Takes a day word off the front, if there is one.
(String, int) _dayFirst(List<String> low, DateTime at) {
  if (low.isEmpty) return (dayKey(at), 0);
  final d = dayFromWord(low.first, at);
  if (d != null) return (d, 1);
  if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(low.first)) throw MealToolError('that day is not one the diary takes (from 1990 to a year ahead, as YYYY-MM-DD).');
  return (dayKey(at), 0);
}

MealChange _log(List<String> words0, List<String> low0, AppState s, DateTime at) {
  final (day, i0) = _dayFirst(low0, at);
  // "150 g oatmeal" and "2 x egg" as well as "150g" and "2x"
  final words = [...words0], low = [...low0];
  if (low.length > i0 + 3 && RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(low[i0 + 1]) && (low[i0 + 2] == 'g' || low[i0 + 2] == 'x')) {
    low[i0 + 1] += low.removeAt(i0 + 2);
    words[i0 + 1] += words.removeAt(i0 + 2);
  }
  if (low.length < i0 + 3) throw MealToolError('write it as: food log breakfast 150g oatmeal (or 2x egg).');
  final slot = _slotOf(low[i0]);
  final amt = RegExp(r'^(\d+(?:[.,]\d+)?)\s*(g|x)$').firstMatch(low[i0 + 1]);
  if (amt == null) throw MealToolError('the amount looks like 150g or 2x.');
  final n = _num(amt[1]!)!;
  final name = words.sublist(i0 + 2).join(' ').trim();
  if (name.isEmpty) throw MealToolError('say which food.');
  final foods = warmedFoods(s);
  if (foods == null) throw MealToolError('the food list is not ready yet; try again in a moment.');
  final f = foods.search(name, limit: 1).firstOrNull;
  if (f == null) throw MealToolError('no food called "$name" in the food list. Use food quick with the calories instead.');
  double grams;
  String portion = '';
  double? qty;
  if (amt[2] == 'g') {
    if (n < 1 || n > 5000) throw MealToolError('grams must be 1-5000.');
    grams = n;
  } else {
    if (n <= 0 || n > 20) throw MealToolError('the number of portions must be up to 20.');
    final p = f.defaultPortion;
    grams = p.grams * n;
    portion = p.label;
    qty = n;
  }
  final batch = _uuid.v4();
  final e = MealEntry(
      day: day,
      slot: slot,
      at: at,
      foodId: entryFoodId(f),
      name: f.name,
      grams: grams,
      portion: portion,
      qty: qty,
      kcal: f.kcalFor(grams),
      p: f.proteinFor(grams),
      c: f.carbsFor(grams),
      f: f.fatFor(grams),
      fiber: f.fiberFor(grams),
      source: 'ai');
  final amount = qty == null ? '${_r(grams)} g' : '${_fmtQty(qty)} × $portion';
  final hide = s.settings.mealHide;
  return MealChange('Log ${f.name}, $amount, for $slot ${dayWords(day, at)}${hide ? '' : ', ${_kcal(e.kcal)}'}', (s) async {
    await s.repo.meals.logAll([e], batch: batch);
    s.foodChanged();
  }, batch: batch);
}

String _fmtQty(double q) => q == q.roundToDouble() ? q.round().toString() : q.toString();

MealChange _quick(List<String> low, List<String> words, AppState s, DateTime at) {
  final (day, i0) = _dayFirst(low, at);
  if (low.length < i0 + 2) throw MealToolError('write it as: food quick snack 250 [p=10] [c=30] [f=8] [name].');
  final slot = _slotOf(low[i0]);
  final k = _num(low[i0 + 1].replaceAll(RegExp(r'(kcal|cal)$'), ''));
  if (k == null || k < 1 || k > 5000) throw MealToolError('the calories must be 1-5000.');
  double p = 0, c = 0, f = 0;
  final name = <String>[];
  for (var i = i0 + 2; i < low.length; i++) {
    final m = RegExp(r'^([pcf])=(\d+(?:[.,]\d+)?)g?$').firstMatch(low[i]);
    if (m == null) {
      name.add(words[i]);
      continue;
    }
    final v = _num(m[2]!)!;
    if (v > 500) throw MealToolError('grams of protein, carbs or fat must be up to 500.');
    switch (m[1]) {
      case 'p':
        p = v;
      case 'c':
        c = v;
      default:
        f = v;
    }
  }
  final label = name.join(' ').trim();
  if (label.length > 60) throw MealToolError('keep the name under 60 characters.');
  final batch = _uuid.v4();
  final e = MealEntry(day: day, slot: slot, at: at, name: label.isEmpty ? 'Quick add' : label, kcal: k, p: p, c: c, f: f, source: 'quick');
  final hide = s.settings.mealHide;
  return MealChange('Quick add ${label.isEmpty ? '' : '$label '}for $slot ${dayWords(day, at)}${hide ? '' : ', ${_kcal(k)}'}', (s) async {
    await s.repo.meals.logAll([e], batch: batch);
    s.foodChanged();
  }, batch: batch);
}

MealChange _copy(List<String> low, AppState s, DateTime at) {
  if (low.length < 2) throw MealToolError('write it as: food copy yesterday today [lunch].');
  final from = dayFromWord(low[0], at), to = dayFromWord(low[1], at);
  if (from == null || to == null) throw MealToolError('days are today, yesterday or YYYY-MM-DD.');
  if (from == to) throw MealToolError('copy to another day.');
  final slot = low.length > 2 ? _slotOf(low[2]) : null;
  final batch = _uuid.v4();
  return MealChange('Copy ${slot ?? 'the food'} from ${dayWords(from, at)} to ${dayWords(to, at)}', (s) async {
    final src = [for (final e in await s.repo.meals.day(from)) if (slot == null || e.slot == slot) e];
    if (src.isEmpty) throw StateError('nothing is logged ${slot == null ? '' : 'for $slot '}${dayWords(from, at)}');
    final when = DateTime.now();
    await s.repo.meals.logAll([for (final e in src) e.copyWith(clearId: true, day: to, at: when, source: 'copy')], batch: batch);
    s.foodChanged();
  }, batch: batch);
}

/// The goal word and rate: (goal, rate in hundredths of a % a week, 0 = the usual).
(MealGoal, int) _goalWords(List<String> low) {
  final g = MealGoal.values.where((x) => x.name == (low.isEmpty ? '' : low.first)).firstOrNull ?? (throw MealToolError('the goal is lose, keep or gain.'));
  var rate = 0;
  if (low.length > 1 && g != MealGoal.keep) {
    final r = _num(low[1].replaceAll('%', ''));
    if (r == null || r <= 0 || r > 1) throw MealToolError('the rate is a % of body weight a week: lose 0.25-1, gain 0.1-0.5.');
    rate = (r * 100).round();
  }
  return (g, rate);
}

/// "food goal ...": the same change as Settings → Meal Plan (saveMealGoal in meal_gauge.dart): a
/// refused lose saves keep and says so; no targets worked out = the target in use stays as it is
/// and the words say "target unchanged" (or "no calorie targets").
MealChange _goal(List<String> low, AppState s, DateTime at) {
  final (g, rate) = _goalWords(low);
  final seen = _seen[s];
  final inputs = seen?.inputs ?? const NutritionInputs();
  final cur = seen?.current;
  final ch = goalChange(inputs, g, rate, hadTarget: effectiveTarget(s, cur) != null);
  final t = ch.targets;
  if (t.status == TargetStatus.tooYoung) throw MealToolError(t.notes.join(' '));
  final id = _uuid.v4();
  return MealChange('Meal Plan goal ${ch.words(hide: s.settings.mealHide)}', (s) async {
    await s.saveSettings(s.settings.copyWith(mealGoal: ch.saved.name, mealRate: ch.savedRate));
    if (ch.writesTarget) await s.repo.meals.setTarget(ch.row(dayKey(DateTime.now()), cur, id: id, by: 'ai'));
    s.foodChanged();
  }, target: ch.writesTarget ? id : null);
}

// ---------------------------------------------------------------- the look-ups

enum FoodLook { day, average, target }

/// What a food question asks about: one day, an average over a period, or the target.
class FoodQuery {
  final FoodLook look;
  final String day; // day and target
  final LogPeriod? period; // average
  final String what; // 'all' | 'kcal' | 'protein' | 'carbs' | 'fat'
  const FoodQuery(this.look, this.day, {this.period, this.what = 'all'});

  String get askLine => 'ASK: ${switch (look) { FoodLook.day => 'food_day $day', FoodLook.average => 'food_average ${period!.id}', FoodLook.target => 'food_target $day' }}';
}

const _avgPeriods = ['today', 'yesterday', 'this_week', 'last_week', 'this_month', 'last_month', 'last_30_days', 'last_90_days', 'this_year', 'last_year'];

/// An ASK line for the food diary, or null when it is not one.
FoodQuery? parseFoodAsk(String line, DateTime now) {
  final m = RegExp(r'^\s*ASK:\s*(food_day|food_average|food_target)(?:\s+([a-z0-9_-]+))?\s*$', caseSensitive: false).firstMatch(line);
  if (m == null) return null;
  final arg = (m[2] ?? '').toLowerCase();
  switch (m[1]!.toLowerCase()) {
    case 'food_average':
      final p = periodById(arg.isEmpty ? 'this_week' : arg, now);
      return p == null ? null : FoodQuery(FoodLook.average, dayKey(now), period: p);
    case 'food_target':
      final d = arg.isEmpty ? dayKey(now) : dayFromWord(arg, now);
      return d == null ? null : FoodQuery(FoodLook.target, d);
  }
  final d = arg.isEmpty ? dayKey(now) : dayFromWord(arg, now);
  return d == null ? null : FoodQuery(FoodLook.day, d);
}

String _norm(String s) => ' ${s.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r"[^a-z0-9' -]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';

/// The same look-ups from everyday words, with no model ("protein yesterday?", "average kcal
/// this week", "what did I eat today", "my calorie target"). Null for anything else, so other
/// questions go on as before.
FoodQuery? parseFoodQuestion(String q, DateTime now) {
  final t = _norm(q);
  // a change for the tools, not a question
  if (RegExp(r'^ (log|add|copy|set|change|record|i ate|i had|ate|had) ').hasMatch(t)) return null;
  if (RegExp(r'\bbody ?fat\b|\bfat loss\b|\bburn(ed|t)?\b').hasMatch(t)) return null;
  final what = RegExp(r'\b(kcal|calories|calorie|cals)\b').hasMatch(t)
      ? 'kcal'
      : RegExp(r'\bprotein\b').hasMatch(t)
          ? 'protein'
          : RegExp(r'\b(carbs|carb|carbohydrates?)\b').hasMatch(t)
              ? 'carbs'
              : RegExp(r'\bfats?\b').hasMatch(t)
                  ? 'fat'
                  : 'all';
  final foodish = what != 'all' || RegExp(r'\b(macros|eat|ate|eaten|food|meals?|breakfast|lunch|dinner|snacks?|diet|nutrition)\b').hasMatch(t);
  if (!foodish) return null;
  final when = RegExp(r'\b(today|yesterday|so far|this week|last week|this month|last month|this year|last year|(last|past) (30|90) days|\d{4}-\d{2}-\d{2})\b').hasMatch(t);
  final target = RegExp(r'\b(target|targets|goal|budget)\b').hasMatch(t);
  // advice is for the AI ("what should I eat before training?", "is rice healthy?")
  if (!target && RegExp(r'\b(should|healthy|good|best|recommend|before|after|why|need)\b').hasMatch(t)) return null;
  // about the person's own diary: "did I", "my", "logged", a day or a period
  if (!target && !when && !RegExp(r'\b(did i|have i|i ate|i had|i ve|ive|my|logged|total|average|avg)\b').hasMatch(t)) return null;
  final question = q.trim().endsWith('?') ||
      (what != 'all' && when) ||
      RegExp(r"^ (what|whats|what's|what s|how|did|show|list|total|average|avg|my|tell me|today's|today s|yesterday's|yesterday s|am i|is my|was|were) ").hasMatch(t);
  if (!question) return null;
  // the period or day named
  String? periodId;
  for (final (re, id) in <(RegExp, String)>[
    (RegExp(r'\bthis week\b'), 'this_week'),
    (RegExp(r'\blast week\b'), 'last_week'),
    (RegExp(r'\bthis month\b'), 'this_month'),
    (RegExp(r'\blast month\b'), 'last_month'),
    (RegExp(r'\b(last|past) 30 days\b'), 'last_30_days'),
    (RegExp(r'\b(last|past) (90 days|3 months|three months)\b'), 'last_90_days'),
    (RegExp(r'\bthis year\b'), 'this_year'),
    (RegExp(r'\blast year\b'), 'last_year'),
  ]) {
    if (re.hasMatch(t)) {
      periodId = id;
      break;
    }
  }
  final avg = RegExp(r'\b(average|avg|on average|per day|a day|daily|mean)\b').hasMatch(t);
  final day = RegExp(r'\byesterday\b').hasMatch(t)
      ? addDays(dayKey(now), -1)
      : (RegExp(r'\b\d{4}-\d{2}-\d{2}\b').firstMatch(t)?.group(0) ?? dayKey(now));
  if (dayFromWord(day, now) == null && day != dayKey(now)) return null;
  if (periodId != null || (avg && !target)) {
    final p = periodById(periodId ?? 'this_week', now);
    if (p == null || !_avgPeriods.contains(p.id)) return null;
    return FoodQuery(FoodLook.average, dayKey(now), period: p, what: what);
  }
  if (target) return FoodQuery(FoodLook.target, day, what: what);
  return FoodQuery(FoodLook.day, day, what: what);
}

/// The goal in words, from a target row or the settings.
String _goalText(String goal) => switch (goal) { 'lose' => 'lose weight', 'gain' => 'gain weight', 'keep' => 'keep your weight', _ => '' };

/// "protein 142 g (target 160 g)".
String _part(String label, double v, double? target, {bool kcal = false}) {
  final val = kcal ? _kcal(v) : '${_r(v)} g';
  if (target == null) return '$label $val'.trim();
  final tv = kcal ? fmtKcal(target.round()) : '${_r(target)} g';
  return '$label $val (target $tv)'.trim();
}

String _parts(String what, double k, double p, double c, double f, {double? tk, double? tp, double? tc, double? tf}) => switch (what) {
      'kcal' => _part('', k, tk, kcal: true),
      'protein' => _part('protein', p, tp),
      'carbs' => _part('carbs', c, tc),
      'fat' => _part('fat', f, tf),
      _ => [_part('', k, tk, kcal: true), _part('protein', p, tp), _part('carbs', c, tc), _part('fat', f, tf)].join(', '),
    };

String _cap(String s) => s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

/// Answers a food look-up from the diary (read only). [now] for tests.
Future<LogAnswer> foodLookUp(AppState s, FoodQuery q, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final st = s.settings;
  if (!st.mealsOn) return LogAnswer('The Meal Plan is off. Turn it on in Settings → Meal Plan to keep a food diary.', '');
  final hide = st.mealHide;
  final repo = s.repo.meals;
  switch (q.look) {
    case FoodLook.day:
      final look = 'I looked for: your food diary, ${dayWords(q.day, at)}.';
      final l = await repo.day(q.day);
      if (l.isEmpty) return LogAnswer('Nothing logged ${dayWords(q.day, at)}.', look);
      final meals = [
        for (final slot in mealSlots)
          if (l.any((e) => e.slot == slot)) '${_cap(slot)}: ${l.where((e) => e.slot == slot).map((e) => e.name).join(', ')}'
      ].join('. ');
      if (hide) return LogAnswer('${_cap(dayWords(q.day, at))}: ${l.length} thing${l.length == 1 ? '' : 's'} logged. $meals. $_hiddenWords', look);
      final d = DayTotals.of(q.day, l);
      final t = effectiveTarget(s, await repo.targetOn(q.day));
      final nums = _parts(q.what, d.kcal, d.p, d.c, d.f, tk: t?.kcal, tp: t?.protein, tc: t?.carbs, tf: t?.fat);
      return LogAnswer('${_cap(dayWords(q.day, at))}: $nums. ${q.what == 'all' ? '$meals.' : ''}'.trim(), look);
    case FoodLook.average:
      final p = q.period!;
      final look = 'I looked for: your food diary, ${p.words}, logged days only.';
      final from = dayKey(p.from), to = addDays(dayKey(p.to), -1);
      final a = await repo.average(from, to, book: effectiveBook(s, await repo.targetBook()));
      if (a.days == 0) return LogAnswer('Nothing logged ${p.words}.', look);
      final days = '${a.days} logged day${a.days == 1 ? '' : 's'}';
      if (hide) return LogAnswer('You logged food on $days ${p.words}. $_hiddenWords', look);
      final nums = _parts(q.what, a.kcal, a.p, a.c, a.f, tk: a.targetKcal, tp: a.targetP, tc: a.targetC, tf: a.targetF);
      return LogAnswer('Average per logged day ${p.words} ($days): $nums.', look);
    case FoodLook.target:
      final look = 'I looked for: your food targets, ${dayWords(q.day, at)}.';
      final t = await repo.targetOn(q.day);
      final why = targetHiddenWhy(s, t);
      if (why == TargetHidden.young) return LogAnswer('No calorie targets: this app does not set them for under-18s. You can still log what you eat.', look);
      if (why == TargetHidden.loseRefused) return LogAnswer('No target shown: losing weight is not offered for you now. Update your goal in Meal Plan, Goal and targets.', look);
      final goal = _goalText(t?.goal.isNotEmpty == true ? t!.goal : st.mealGoal);
      if (t == null) return LogAnswer('No targets set yet${goal.isEmpty ? '' : ' (goal: $goal)'}. Open Meal Plan to finish the setup.', look);
      if (hide) return LogAnswer('Your goal: ${goal.isEmpty ? 'not set' : goal}. $_hiddenWords', look);
      final nums = _parts(q.what, t.kcal, t.protein ?? 0, t.carbs ?? 0, t.fat ?? 0);
      final parts = q.what == 'all'
          ? [_kcal(t.kcal), if (t.protein != null) 'protein ${_r(t.protein!)} g', if (t.carbs != null) 'carbs ${_r(t.carbs!)} g', if (t.fat != null) 'fat ${_r(t.fat!)} g'].join(', ')
          : nums;
      return LogAnswer('Target ${dayWords(q.day, at)}: $parts${goal.isEmpty ? '' : ' (goal: $goal)'}.', look);
  }
}

// ---------------------------------------------------------------- quick commands (no AI)

/// Everyday food words the app handles by itself, with the AI off: "ate 150 g oatmeal",
/// "had 2 eggs for breakfast", "log 300 kcal snack", "copy yesterday's lunch to today".
/// Null when it is not one (or the Meal Plan is off, or the food is not in the list).
MealChange? mealQuick(String text, AppState s, {DateTime? now}) {
  if (!s.settings.mealsOn) return null;
  final at = now ?? DateTime.now();
  final t = text.toLowerCase().replaceAll(RegExp(r"[^a-z0-9.,' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  try {
    // "log 300 kcal [for] snack [yesterday]", "300 calories for lunch"
    final qk = RegExp(r"^(?:log |add |ate |had |i ate |i had )?(\d{1,4})\s*(?:kcal|cals?|calories)(?: (?:for|at|as) (?:a |my )?| )?(breakfast|lunch|dinner|snacks?)?(?: (today|yesterday))?$").firstMatch(t);
    if (qk != null) {
      return mealRecord(['quick', if (qk[3] != null) qk[3]!, qk[2] ?? slotAt(at), qk[1]!], s, now: at);
    }
    // "copy yesterday's lunch to today", "copy yesterday to today"
    final cp = RegExp(r"^copy (today|yesterday)(?:'s)?(?: (breakfast|lunch|dinner|snacks?|food|meals))?(?: to| into) (today|tomorrow)$").firstMatch(t);
    if (cp != null) {
      final slot = cp[2] == null || cp[2] == 'food' || cp[2] == 'meals' ? null : cp[2]!;
      return mealRecord(['copy', cp[1]!, cp[3]!, if (slot != null) slot], s, now: at);
    }
    // "ate 150 g oatmeal", "had 2 eggs for breakfast", "i had a banana yesterday"
    final m = RegExp(r"^(log|add|ate|had|i ate|i had|i've had|eaten)\s+(?:(\d+(?:[.,]\d+)?)\s*(g|grams?|x)?\s+|(?:a|an|one)\s+)(?:of\s+)?([a-z][a-z ,']{1,40}?)(?:\s+(?:for|at|with)\s+(?:my\s+)?(breakfast|lunch|dinner|snacks?))?(?:\s+(today|yesterday))?$").firstMatch(t);
    if (m == null) return null;
    final name = m[4]!.trim();
    // "add bench press", "log a squat": an exercise, not a food
    if (m[1] == 'log' || m[1] == 'add') {
      final re = RegExp('\\b${RegExp.escape(name.replaceAll(RegExp(r's\b'), ''))}s?\\b');
      if (s.lib.all.any((e) => re.hasMatch(e.name.toLowerCase()) || re.hasMatch(e.id.replaceAll('_', ' ')))) return null;
    }
    final foods = warmedFoods(s);
    if (foods == null || foods.search(name, limit: 1).isEmpty) return null;
    final amount = m[2] == null ? '1x' : '${m[2]}${(m[3] ?? 'x').startsWith('g') ? 'g' : 'x'}';
    return mealRecord(['log', if (m[6] != null) m[6]!, m[5] ?? slotAt(at), amount, ...name.split(' ')], s, now: at);
  } on MealToolError {
    return null;
  }
}
