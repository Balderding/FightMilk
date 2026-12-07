import 'dart:convert' show jsonEncode;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../food.dart';
import '../nutrition.dart' show fmtKcal;

// foodOfMine / entryFoodId live with the food list (one helper for the screens and the AI)
export '../food.dart' show entryFoodId, foodOfMine;

/// Shared pieces of the Meal Plan screens: how a screen finds the app, slot names, numbers that
/// respect "hide numbers", the target bars, the food list with the person's own foods, Undo.

// ---------------------------------------------------------------------------------------------
// Finding the app

/// The app the Meal Plan screens use when they are opened without one (Home sets it once the app
/// has loaded). The public screens keep a no-argument constructor (`MealPlanScreen()`,
/// `MealDayScreen(day: ...)`, `MealSetupScreen()`, `FoodTodayCard()`) so other parts of the app
/// open them without passing the app around; tests pass `s:` instead.
AppState? mealApp;

/// Home's way to show its Meals tab: the Food today card and the tablet rail switch to the tab
/// instead of pushing a second Meal Plan page. Null before Home (and in tests): they push a page.
void Function()? showMealsTab;

/// Called by Home once the app is loaded (with [showTab], its Meals tab switch).
void bindMealApp(AppState s, {void Function()? showTab}) {
  mealApp = s;
  showMealsTab = showTab;
}

/// The app for a Meal Plan widget: its own [s], else the bound one.
AppState appFor(AppState? s) {
  final a = s ?? mealApp;
  if (a == null) throw StateError('Meal Plan screen opened before the app was loaded');
  return a;
}

// ---------------------------------------------------------------------------------------------
// Days and slots

String todayKey([DateTime? now]) => dayKey(now ?? DateTime.now());

const slotLabel = {'breakfast': 'Breakfast', 'lunch': 'Lunch', 'dinner': 'Dinner', 'snack': 'Snacks'};

const slotIcon = {'breakfast': Icons.free_breakfast_outlined, 'lunch': Icons.lunch_dining_outlined, 'dinner': Icons.dinner_dining_outlined, 'snack': Icons.cookie_outlined};

/// The slot a new entry goes to by the clock: before 11 breakfast, before 16 lunch, before 21
/// dinner, else a snack.
String slotNow([DateTime? now]) {
  final h = (now ?? DateTime.now()).hour;
  return h < 11 ? 'breakfast' : (h < 16 ? 'lunch' : (h < 21 ? 'dinner' : 'snack'));
}

/// The slot the home's one-tap adds (Again row, Quick add) go to: [slotNow], except a late
/// dinner: from 21:00 to midnight with today's dinner still empty, it is dinner, not a snack.
String homeSlot({required bool dinnerLogged, DateTime? now}) {
  final n = now ?? DateTime.now();
  final s = slotNow(n);
  return s == 'snack' && n.hour >= 21 && !dinnerLogged ? 'dinner' : s;
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Today", "Yesterday", "Tomorrow" or "Tue 3 Dec" (with the year when it is not this year).
String dayWords(String day, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final t = dayKey(n);
  if (day == t) return 'Today';
  if (day == addDays(t, -1)) return 'Yesterday';
  if (day == addDays(t, 1)) return 'Tomorrow';
  final d = parseDay(day);
  if (d == null) return day;
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}${d.year == n.year ? '' : ' ${d.year}'}';
}

// ---------------------------------------------------------------------------------------------
// Numbers

String kcalText(double v) => '${fmtKcal(v.round())} kcal';
String gramsText(double v) => '${v < 10 && v > 0 && v != v.roundToDouble() ? v.toStringAsFixed(1) : v.round()} g';

/// "1 slice" / "2 x 1 slice" / "150 g" / "" for an entry's amount (shown even with hidden numbers).
String amountText(MealEntry e) {
  final q = e.qty;
  if (e.portion.isNotEmpty) {
    if (q == null || (q - 1).abs() < 1e-6) return e.portion;
    return '${_num(q)} x ${e.portion}';
  }
  final g = e.grams;
  return g == null ? '' : gramsText(g);
}

String _num(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(v < 10 ? 2 : 1).replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');

/// The width of one protein / carbs / fat box in a Wrap: 110 at normal text, growing with the
/// text size; from about 140 % text each box takes the full width (its own row), so the label and
/// the number are never cut off.
double macroBoxWidth(BuildContext context) {
  final w = MediaQuery.textScalerOf(context).scale(110);
  return w > 150 ? double.infinity : w;
}

/// Parses what a person typed: "1,5" works as 1.5. Null when it is not a number >= 0.
double? readNum(String s) {
  final v = double.tryParse(s.trim().replaceAll(',', '.'));
  return v == null || !v.isFinite || v < 0 ? null : v;
}

/// The words for where an entry's numbers came from.
String sourceWords(MealEntry e) => switch (e.source) {
      'photo' => e.foodId == null ? 'AI estimate' : 'from food list',
      'search' => 'from food list',
      'saved' => 'saved meal',
      'recent' => 'recent',
      'copy' => 'copied',
      'quick' => 'quick add',
      'ai' => 'added by AI',
      _ => 'typed in',
    };

// ---------------------------------------------------------------------------------------------
// Bars against a target (never red; above target is a calm neutral with plain words)

/// One row: "Protein  95 of 140 g" and a bar. [target] null = no bar, the amount alone.
class TargetBar extends StatelessWidget {
  final String label;
  final double value;
  final double? target;
  final String unit; // 'kcal' or 'g'
  const TargetBar({super.key, required this.label, required this.value, this.target, this.unit = 'g'});

  String get _v => unit == 'kcal' ? fmtKcal(value.round()) : '${value.round()}';
  String get _t => target == null ? '' : (unit == 'kcal' ? fmtKcal(target!.round()) : '${target!.round()}');

  /// The words read out and shown: "95 of 140 g", "above target".
  String get words {
    if (target == null || target! <= 0) return '$_v $unit';
    final over = value > target! * 1.05;
    return '$_v of $_t $unit${over ? ', above target' : ''}';
  }

  @override
  Widget build(BuildContext context) {
    final t = target;
    final part = t == null || t <= 0 ? null : (value / t);
    final over = part != null && part > 1.05;
    return Semantics(
      label: '$label: $words',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, alignment: WrapAlignment.spaceBetween, children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            // the same dim colour above target as below it: plain words, never a highlight
            Text(words, style: TextStyle(color: C.dim)),
          ]),
          if (part != null) ...[
            const SizedBox(height: 3),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: part.clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: C.card2,
                // above target: the theme's neutral (never red, never a warning colour)
                color: over ? C.dim : (part >= .9 ? C.green : C.teal),
              ),
            ),
          ],
        ]),
      ),
    );
  }
}

/// kcal and P/C/F of a day against its target (or the plain amounts with no target). With hidden
/// numbers only the count of entries is shown.
class TotalsBlock extends StatelessWidget {
  final DayTotals totals;
  final MealTarget? target;
  final bool hide;
  final bool macros; // false: kcal only (Simple mode on the Today card)
  const TotalsBlock({super.key, required this.totals, this.target, this.hide = false, this.macros = true});

  @override
  Widget build(BuildContext context) {
    if (hide) {
      final n = totals.entries;
      return Dim(n == 0 ? 'Nothing logged yet.' : '$n ${n == 1 ? 'thing' : 'things'} logged. Numbers are hidden (Settings, Meal Plan).', size: 14);
    }
    final t = target;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TargetBar(label: 'Calories', value: totals.kcal, target: t?.kcal, unit: 'kcal'),
      if (macros) ...[
        TargetBar(label: 'Protein', value: totals.p, target: t?.protein),
        TargetBar(label: 'Carbs', value: totals.c, target: t?.carbs),
        TargetBar(label: 'Fat', value: totals.f, target: t?.fat),
        // fibre: the amount only, no target and no bar
        TargetBar(key: const Key('totalsFibre'), label: 'Fibre', value: totals.fiber),
      ],
    ]);
  }
}

// ---------------------------------------------------------------------------------------------
// The food list with the person's own foods

/// How the bundled list is read (tests swap in a small list).
Future<FoodList> Function() loadFoodList = () => FoodList.load();

/// The bundled list plus the person's own foods (not hidden).
Future<FoodList> foodListFor(AppState s) async {
  final base = await loadFoodList();
  final mine = await s.repo.meals.myFoods();
  return base.withCustom([for (final m in mine) foodOfMine(m)]);
}

/// The food an entry points at, or null (typed, quick, AI estimate, a food no longer there).
Food? foodOfEntry(FoodList list, String? foodId) {
  if (foodId == null) return null;
  return foodId.startsWith('b:') ? list.byId(foodId.substring(2)) : list.byId(foodId);
}

/// An entry of [grams] of [f].
MealEntry entryOf(Food f, {required String day, required String slot, required double grams, String portion = '', double? qty, String source = 'search', DateTime? at}) => MealEntry(
      day: day,
      slot: slot,
      at: at ?? DateTime.now(),
      foodId: entryFoodId(f),
      name: f.name,
      grams: grams,
      portion: portion,
      qty: qty,
      kcal: f.kcalFor(grams), // the list's kcal already holds any alcohol energy
      p: f.proteinFor(grams),
      c: f.carbsFor(grams),
      f: f.fatFor(grams),
      fiber: f.fiberFor(grams),
      source: source,
    );

/// A portion label without the list's "typical portion" wording.
String portionLabel(Portion p) => p.label == 'typical portion' ? 'usual portion (${p.grams.round()} g)' : '${p.label} (${p.grams.round()} g)';

// ---------------------------------------------------------------------------------------------
// Writes with Undo

/// Shows "<msg>" with an Undo button for a few seconds. The bar is read out by TalkBack as it
/// comes; after Undo, "Undone: <msg>" is read out too (nothing happens without a screen reader).
void undoSnack(BuildContext context, String msg, Future<void> Function() undo) {
  final m = ScaffoldMessenger.of(context);
  final view = View.maybeOf(context);
  final dir = Directionality.maybeOf(context) ?? TextDirection.ltr;
  m.hideCurrentSnackBar();
  m.showSnackBar(SnackBar(
    content: Text(msg), // a SnackBar is a live region: TalkBack reads it as it comes
    duration: const Duration(seconds: 6),
    action: SnackBarAction(
      label: 'Undo',
      onPressed: () async {
        await undo();
        if (view != null) SemanticsService.sendAnnouncement(view, undoneWords(msg), dir).ignore();
      },
    ),
  ));
}

/// What TalkBack says after an Undo.
String undoneWords(String msg) => 'Undone: $msg';

/// Logs [l] (one batch when more than one), tells the app and offers Undo.
Future<List<MealEntry>> logWithUndo(BuildContext context, AppState s, List<MealEntry> l, {String? what}) async {
  if (l.isEmpty) return const [];
  final r = s.repo.meals;
  final saved = l.length == 1 ? [await r.log(l.single)] : await r.logAll(l, batch: r.newBatch());
  s.foodChanged();
  if (context.mounted) {
    undoSnack(context, what ?? (saved.length == 1 ? 'Added ${saved.single.name}' : 'Added ${saved.length} items'), () async {
      if (saved.length > 1 && saved.first.batch != null) {
        await r.deleteBatch(saved.first.batch!);
      } else {
        for (final e in saved) {
          await r.delete(e.id!);
        }
      }
      s.foodChanged();
    });
  }
  return saved;
}

/// The person's own delete of one entry, with Undo.
Future<void> deleteWithUndo(BuildContext context, AppState s, MealEntry e) async {
  final r = s.repo.meals;
  final gone = await r.delete(e.id!);
  s.foodChanged();
  if (context.mounted && gone.isNotEmpty) {
    undoSnack(context, 'Removed ${e.name}', () async {
      await r.restoreMeals(gone);
      s.foodChanged();
    });
  }
}

/// Saves an edited entry, with Undo.
Future<void> updateWithUndo(BuildContext context, AppState s, MealEntry e, {String? what}) async {
  final r = s.repo.meals;
  final before = await r.update(e);
  s.foodChanged();
  if (context.mounted && before != null) {
    undoSnack(context, what ?? (before.day != e.day ? 'Moved ${e.name} to ${_dayLower(e.day)}' : 'Changed ${e.name}'), () async {
      await r.putBack(before);
      s.foodChanged();
    });
  }
}

/// "today" / "yesterday" / "tomorrow" in a sentence, else the day as [dayWords] says it.
String _dayLower(String day) {
  final w = dayWords(day);
  return const {'Today', 'Yesterday', 'Tomorrow'}.contains(w) ? w.toLowerCase() : w;
}

/// Copies [fromDay] (only [slot] when given) to [toDay], with Undo. Returns how many were copied.
Future<int> copyWithUndo(BuildContext context, AppState s, String fromDay, String toDay, {String? slot, String? toSlot}) async {
  final r = s.repo.meals;
  final got = await r.copy(fromDay, toDay, slot: slot, toSlot: toSlot);
  s.foodChanged();
  if (!context.mounted) return got.length;
  if (got.isEmpty) {
    toast(context, 'Nothing to copy there.');
  } else {
    undoSnack(context, 'Copied ${got.length} ${got.length == 1 ? 'item' : 'items'} to ${dayWords(toDay).toLowerCase() == 'today' ? 'today' : dayWords(toDay)}', () async {
      await r.deleteBatch(got.first.batch!);
      s.foodChanged();
    });
  }
  return got.length;
}

/// The day a person picks for a copy: today, yesterday, tomorrow, or any day from the calendar.
Future<String?> pickDay(BuildContext context, {String? exclude, String title = 'Copy to which day?'}) async {
  final t = todayKey();
  final opts = [t, addDays(t, -1), addDays(t, 1)].where((d) => d != exclude).toList();
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.card,
    builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
        Padding(padding: const EdgeInsets.all(4), child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
        for (final d in opts) ListTile(leading: const Icon(Icons.event), title: Text(dayWords(d)), onTap: () => Navigator.pop(c, d)),
        ListTile(
          leading: const Icon(Icons.calendar_month),
          title: const Text('Another day'),
          onTap: () async {
            final now = DateTime.now();
            final picked = await showDatePicker(context: c, firstDate: DateTime(1990), lastDate: DateTime(now.year + 1, now.month, now.day), initialDate: now);
            if (c.mounted) Navigator.pop(c, picked == null ? null : dayKey(picked));
          },
        ),
      ]),
    ),
  );
}

/// The meal a person picks for [what] (a long press on an Again chip): one tap on a meal.
Future<String?> pickSlot(BuildContext context, String what, {String? current}) => showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
          Padding(padding: const EdgeInsets.all(4), child: Text('Add $what to which meal?', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          for (final sl in mealSlots)
            ListTile(
              key: Key('pickSlot_$sl'),
              leading: Icon(slotIcon[sl]),
              title: Text(slotLabel[sl]!),
              selected: sl == current,
              onTap: () => Navigator.pop(c, sl),
            ),
        ]),
      ),
    );

// ---------------------------------------------------------------------------------------------
// "Partly logged" days (left out of the estimate)

/// The mark on a day's entries (the entry's `json` overflow): its value is the day it was set
/// for, so a copy or a move to another day does not carry it there. No schema change; it goes
/// into backups with the entries.
const partlyMark = 'partly';

/// True when [entries] (one day's) are marked "Partly logged".
bool dayPartly(String day, List<MealEntry> entries) => entries.any((e) => e.extra[partlyMark] == day);

/// Marks (or unmarks) every entry of [day] as "Partly logged", in one transaction.
Future<void> setDayPartly(AppState s, String day, bool on) async {
  final entries = await s.repo.meals.day(day);
  await s.repo.db.transaction((t) async {
    for (final e in entries) {
      final x = Map<String, dynamic>.from(e.extra);
      if (on) {
        x[partlyMark] = day;
      } else {
        x.remove(partlyMark);
      }
      await t.update('meal_entry', {'json': x.isEmpty ? '{}' : jsonEncode(x)}, where: 'id = ?', whereArgs: [e.id]);
    }
  });
  s.foodChanged();
}

/// The days from [from] to [to] marked "Partly logged" (the estimate leaves them out:
/// `DayIntake(..., complete: false)`).
Future<Set<String>> partlyDays(AppState s, String from, String to) async {
  // the mark's value is the row's own day: {"partly":"2026-12-07"}
  final rows = await s.repo.db.rawQuery(
      "SELECT DISTINCT day FROM meal_entry WHERE day BETWEEN ? AND ? AND json LIKE '%\"$partlyMark\":\"' || day || '\"%'", [from, to]);
  return {for (final r in rows) r['day'] as String};
}
