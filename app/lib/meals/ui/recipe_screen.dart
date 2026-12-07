import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../food.dart';
import '../meal_repo.dart' show Recipe;
import 'meal_ui.dart';

/// Opens the recipe screen: a new recipe, or [food] (a recipe of the person's own) to change.
/// With [day] / [slot] its "Save and add" logs one portion there (today and by the clock when null).
Future<void> openRecipe(BuildContext context, AppState s, {MyFood? food, String? day, String? slot}) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => RecipeScreen(s: s, food: food, day: day, slot: slot)));

/// Build a dish from its ingredients (searched or typed in), its cooked weight and how many
/// portions it makes. It is saved as one of the person's own foods (src 'recipe'), so search,
/// Recent and My foods find it, by grams or by portion. Works offline.
class RecipeScreen extends StatefulWidget {
  final AppState? s;
  final MyFood? food;
  final String? day, slot;
  const RecipeScreen({super.key, this.s, this.food, this.day, this.slot});
  @override
  State<RecipeScreen> createState() => _RecipeScreenState();
}

class _RecipeScreenState extends State<RecipeScreen> {
  late final AppState s = appFor(widget.s);
  late final Recipe? old = widget.food == null ? null : Recipe.of(widget.food!);
  late final name = TextEditingController(text: widget.food?.name ?? '');
  late final cooked = TextEditingController(text: old == null ? '' : _fmt(old!.cookedGrams));
  late final serves = TextEditingController(text: '${old?.serves ?? 1}');
  late final List<SavedItem> items = [...?old?.items];
  late final Future<FoodList> foods = foodListFor(s);
  final q = TextEditingController();
  Food? picked;
  final pickedGrams = TextEditingController();
  bool typing = false;
  final tName = TextEditingController(), tGrams = TextEditingController(), tKcal = TextEditingController(), tP = TextEditingController(), tC = TextEditingController(), tF = TextEditingController();
  String? problem, itemProblem;
  bool busy = false;

  String get day => widget.day ?? todayKey();
  String get slot => widget.slot ?? slotNow();

  @override
  void dispose() {
    for (final x in [name, cooked, serves, q, pickedGrams, tName, tGrams, tKcal, tP, tC, tF]) {
      x.dispose();
    }
    super.dispose();
  }

  static String _fmt(double v) {
    final r = (v * 10).round() / 10;
    return r == r.roundToDouble() ? r.round().toString() : r.toStringAsFixed(1);
  }

  /// The recipe as typed so far (cooked weight empty = the raw grams), or null with [problem] set.
  Recipe? _recipe() {
    final c = cooked.text.trim().isEmpty ? null : readNum(cooked.text);
    if (cooked.text.trim().isNotEmpty && c == null) {
      problem = 'The cooked weight should be a number of grams.';
      return null;
    }
    final n = readNum(serves.text.trim().isEmpty ? '1' : serves.text);
    if (n == null || n != n.roundToDouble() || n < 1) {
      problem = 'Portions should be a whole number from 1.';
      return null;
    }
    final r = Recipe(items: List.of(items), cookedGrams: c ?? items.fold<double>(0, (a, x) => a + (x.grams ?? 0)), serves: n.toInt());
    if (r.cookedGrams <= 0 && items.isNotEmpty) {
      problem = 'Type the cooked weight: the whole pot once cooked, in grams.';
      return null;
    }
    problem = r.problem;
    return problem == null ? r : null;
  }

  void _addPicked() {
    final f = picked;
    final g = readNum(pickedGrams.text);
    if (f == null) return;
    if (g == null || g <= 0 || g > mealMaxAmount) {
      setState(() => itemProblem = 'The amount should be 1 to 20,000 g.');
      return;
    }
    setState(() {
      items.add(SavedItem(foodId: entryFoodId(f), name: f.name, grams: g, kcal: f.kcalFor(g), p: f.proteinFor(g), c: f.carbsFor(g), f: f.fatFor(g), fiber: f.fiberFor(g)));
      picked = null;
      itemProblem = null;
      q.clear();
      pickedGrams.clear();
    });
  }

  void _addTyped() {
    final n = tName.text.trim();
    final g = tGrams.text.trim().isEmpty ? null : readNum(tGrams.text);
    final pp = readNum(tP.text.isEmpty ? '0' : tP.text), cc = readNum(tC.text.isEmpty ? '0' : tC.text), ff = readNum(tF.text.isEmpty ? '0' : tF.text);
    final k = tKcal.text.trim().isEmpty ? (pp == null || cc == null || ff == null ? null : 4 * pp + 4 * cc + 9 * ff) : readNum(tKcal.text);
    String? bad;
    if (n.isEmpty) bad = 'Type what it was.';
    if (tGrams.text.trim().isNotEmpty && (g == null || g <= 0 || g > mealMaxAmount)) bad ??= 'The amount should be 1 to 20,000 g.';
    if (k == null || k > mealMaxKcal || [pp, cc, ff].any((v) => v == null || v > mealMaxGrams)) bad ??= 'Check the numbers: calories up to 20,000, each macro up to 2,000 g.';
    if (bad == null && k == 0) bad = 'Type its calories (or protein, carbs and fat).';
    if (bad != null) {
      setState(() => itemProblem = bad);
      return;
    }
    setState(() {
      items.add(SavedItem(name: n, grams: g, kcal: k!, p: pp!, c: cc!, f: ff!));
      itemProblem = null;
      for (final x in [tName, tGrams, tKcal, tP, tC, tF]) {
        x.clear();
      }
    });
  }

  Future<void> _save({required bool add}) async {
    final n = name.text.trim();
    if (n.isEmpty) {
      setState(() => problem = 'Give the recipe a name.');
      return;
    }
    final r = _recipe();
    if (r == null) {
      setState(() {});
      return;
    }
    setState(() => busy = true);
    final repo = s.repo.meals;
    MyFood saved;
    try {
      saved = await repo.saveRecipe(n, r, id: widget.food?.id, created: widget.food?.created);
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          problem = 'Not saved: ${e.message}';
        });
      }
      return;
    }
    s.foodChanged();
    if (!mounted) return;
    if (add) {
      final p = saved.portions.first;
      try {
        await logWithUndo(context, s, [saved.entry(day, slot, p.grams, portion: p.name, qty: 1, source: 'search')], what: 'Saved $n and added ${p.name} to ${slotLabel[slot]!.toLowerCase()}');
      } on ArgumentError catch (e) {
        if (mounted) toast(context, 'Saved $n. Not added: ${e.message}');
      }
    } else {
      toast(context, 'Saved $n. Search and My foods find it.');
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final hide = s.settings.mealHide;
    final kb = !keyboardHidden;
    Widget numField(TextEditingController x, String label, {String suffix = 'g', Key? key, ValueChanged<String>? changed}) => TextField(
          key: key,
          controller: x,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          enableIMEPersonalizedLearning: kb,
          onChanged: changed,
          decoration: InputDecoration(labelText: label, suffixText: suffix),
        );
    // the summary as typed (no problem shown until Save)
    final was = problem;
    final r = _recipe();
    problem = was;
    final raw = items.fold<double>(0, (a, x) => a + (x.grams ?? 0));
    return Scaffold(
      appBar: AppBar(title: Text(widget.food == null ? 'New recipe' : 'Change recipe')),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          TextField(key: const Key('recipeName'), controller: name, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'Name of the dish', hintText: 'e.g. Chilli, big pot')),
          const SizedBox(height: 14),
          Text('Ingredients', style: TextStyle(fontWeight: FontWeight.w700, color: C.dim)),
          if (items.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Dim('Add what went into the pot: search below, or type one in.', size: 13)),
          for (var i = 0; i < items.length; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(items[i].name),
              subtitle: Dim([if (items[i].grams != null) gramsText(items[i].grams!), if (!hide) kcalText(items[i].kcal)].join(' · '), size: 13),
              trailing: IconButton(
                tooltip: 'Take ${items[i].name} out',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () => setState(() => items.removeAt(i)),
              ),
            ),
          const SizedBox(height: 6),
          TextField(
            key: const Key('recipeSearch'),
            controller: q,
            enableIMEPersonalizedLearning: kb,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() => picked = null),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              labelText: 'Add an ingredient',
              hintText: 'Search foods: "minced beef", "rice"',
              suffixIcon: q.text.isEmpty ? null : IconButton(tooltip: 'Clear', icon: const Icon(Icons.clear), onPressed: () => setState(q.clear)),
            ),
          ),
          if (picked != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(child: numField(pickedGrams, 'Grams of ${picked!.name}', key: const Key('recipePickedGrams'), changed: (_) => setState(() {}))),
                const SizedBox(width: 8),
                FilledButton(key: const Key('recipeAddPicked'), onPressed: _addPicked, child: const Text('Add')),
              ]),
            )
          else if (q.text.trim().isNotEmpty)
            FutureBuilder<FoodList>(
              future: foods,
              builder: (c, snap) {
                if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'the food list');
                final list = snap.data;
                if (list == null) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()));
                final hits = [for (final f in list.search(q.text, limit: 12)) if (f.id != widget.food?.id) f].take(8).toList();
                if (hits.isEmpty) return const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Dim('Nothing found. Try fewer words, or type it in.', size: 13));
                return Column(children: [
                  for (final f in hits)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(f.name),
                      subtitle: hide ? null : Dim('${kcalText(f.kcal100)} per 100 g', size: 13),
                      onTap: () => setState(() {
                        picked = f;
                        pickedGrams.text = _fmt(f.defaultPortion.grams);
                      }),
                    ),
                ]);
              },
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('recipeTypeOne'),
              icon: Icon(typing ? Icons.expand_less : Icons.edit_outlined),
              label: const Text('Type one in'),
              onPressed: () => setState(() => typing = !typing),
            ),
          ),
          if (typing) ...[
            TextField(key: const Key('recipeTypedName'), controller: tName, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'What was it?', hintText: 'e.g. olive oil')),
            numField(tGrams, 'Amount (optional)', key: const Key('recipeTypedGrams')),
            numField(tKcal, 'Calories', suffix: 'kcal', key: const Key('recipeTypedKcal')),
            Wrap(spacing: 12, children: [
              for (final (x, l, k) in [(tP, 'Protein', 'recipeTypedP'), (tC, 'Carbs', 'recipeTypedC'), (tF, 'Fat', 'recipeTypedF')]) SizedBox(width: macroBoxWidth(context), child: numField(x, l, key: Key(k))),
            ]),
            const Dim('Leave calories empty to work them out from protein, carbs and fat.', size: 12),
            Align(alignment: Alignment.centerLeft, child: FilledButton.tonal(key: const Key('recipeAddTyped'), onPressed: _addTyped, child: const Text('Add it'))),
          ],
          if (itemProblem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([itemProblem!])),
          const SizedBox(height: 14),
          numField(cooked, 'Cooked weight of the whole dish (optional)', key: const Key('recipeCooked'), changed: (_) => setState(() {})),
          Dim(raw > 0 ? 'Weigh the pot once cooked, less the pot. Empty: the ${gramsText(raw)} that went in.' : 'Weigh the pot once cooked, less the pot.', size: 12),
          numField(serves, 'Portions it makes', suffix: '', key: const Key('recipeServes'), changed: (_) => setState(() {})),
          const SizedBox(height: 10),
          if (r != null)
            Semantics(
              liveRegion: true,
              child: Text(hide
                  ? '${r.serves == 1 ? 'The whole dish' : '1 portion'}: ${gramsText(r.portionGrams)}'
                  : '${r.serves == 1 ? 'The whole dish' : '1 portion'}: ${gramsText(r.portionGrams)} · ${kcalText(r.kcal / r.serves)} · protein ${gramsText(r.p / r.serves)}'),
            ),
          if (problem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([problem!])),
          const SizedBox(height: 12),
          FilledButton(key: const Key('recipeSaveAdd'), onPressed: busy ? null : () => _save(add: true), child: Text('Save and add ${(r?.serves ?? 1) == 1 ? 'it' : '1 portion'} to ${slotLabel[slot]!.toLowerCase()}')),
          const SizedBox(height: 6),
          OutlinedButton(key: const Key('recipeSave'), onPressed: busy ? null : () => _save(add: false), child: const Text('Save only')),
          const SizedBox(height: 6),
          const Dim('Changing a recipe later leaves the days already logged as they were.', size: 12),
        ]),
      ),
    );
  }
}
