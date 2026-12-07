import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../meal_repo.dart' show scaleSavedItem;
import 'meal_ui.dart';

/// The saved ("usual") meal sheet: its items with their amounts, a new name, the meal to log it
/// to, ½ / 1x / 1.5x / 2x or each amount on its own, then one Add (with Undo). Opened from the
/// usual meals on Recent & saved and by a long-press on an Again chip on the Meals home.
/// [day] is today when null; [slot] goes by the clock when null.
Future<void> openSavedMealSheet(BuildContext context, AppState s, SavedMeal m, {String? day, String? slot}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SavedMealSheet(s: s, meal: m, day: day ?? todayKey(), slot: slot ?? slotNow(), outer: context),
      ),
    );

/// The scale chips: label, factor, what TalkBack reads.
const savedMealScales = [('½', 0.5, 'half'), ('1x', 1.0, 'as saved'), ('1.5x', 1.5, 'one and a half times'), ('2x', 2.0, 'twice')];

class SavedMealSheet extends StatefulWidget {
  final AppState s;
  final SavedMeal meal;
  final String day, slot;
  final BuildContext outer; // where the Undo bar shows once the sheet is closed
  const SavedMealSheet({super.key, required this.s, required this.meal, required this.day, required this.slot, required this.outer});
  @override
  State<SavedMealSheet> createState() => _SavedMealSheetState();
}

class _SavedMealSheetState extends State<SavedMealSheet> {
  late String name = widget.meal.name;
  late final nameBox = TextEditingController(text: widget.meal.name);
  late String slot = widget.slot;
  double? scale = 1; // null once an amount was typed by hand
  late final List<TextEditingController> amounts = [for (final x in widget.meal.items) TextEditingController(text: _fmt(_base(x)))];
  String? problem;
  bool renamed = false;
  bool busy = false;

  @override
  void dispose() {
    nameBox.dispose();
    for (final a in amounts) {
      a.dispose();
    }
    super.dispose();
  }

  /// What an item's amount box counts: grams, else portions, else "times as saved".
  static double _base(SavedItem x) {
    final g = x.grams;
    if (g != null && g > 0) return g;
    final q = x.qty;
    if (x.portion.isNotEmpty && q != null && q > 0) return q;
    return 1;
  }

  static String _unit(SavedItem x) {
    final g = x.grams;
    if (g != null && g > 0) return 'g';
    if (x.portion.isNotEmpty && x.qty != null && x.qty! > 0) return 'x';
    return 'times';
  }

  static String _fmt(double v) {
    final r = (v * 10).round() / 10;
    return r == r.roundToDouble() ? r.round().toString() : r.toStringAsFixed(1);
  }

  /// "1 cup" / "2 x 1 cup" / "150 g" / "" for an item's amount.
  static String amountOf(SavedItem x) {
    final q = x.qty;
    if (x.portion.isNotEmpty) return q == null || (q - 1).abs() < 1e-6 ? x.portion : '${_fmt(q)} x ${x.portion}';
    final g = x.grams;
    return g == null ? '' : gramsText(g);
  }

  void _setScale(double k) => setState(() {
        scale = k;
        problem = null;
        for (var i = 0; i < amounts.length; i++) {
          amounts[i].text = _fmt(_base(widget.meal.items[i]) * k);
        }
      });

  /// The items as they will be logged (amount 0 leaves an item out), or null when a box is not a
  /// number.
  List<SavedItem>? get _edited {
    final out = <SavedItem>[];
    for (var i = 0; i < amounts.length; i++) {
      final x = widget.meal.items[i];
      final v = readNum(amounts[i].text);
      if (v == null) return null;
      if (v == 0) continue;
      out.add(scaleSavedItem(x, v / _base(x)));
    }
    return out;
  }

  Future<void> _rename() async {
    final n = nameBox.text.trim();
    if (n.isEmpty || n == name) return;
    try {
      await widget.s.repo.meals.renameSavedMeal(widget.meal.id, n);
    } on ArgumentError catch (e) {
      if (mounted) setState(() => problem = 'Name not saved: ${e.message}');
      return;
    }
    widget.s.foodChanged();
    if (mounted) {
      setState(() {
        name = n;
        renamed = true;
      });
    }
  }

  Future<void> _add() async {
    final l = _edited;
    if (l == null) {
      setState(() => problem = 'Each amount should be a number (0 leaves that item out).');
      return;
    }
    if (l.isEmpty) {
      setState(() => problem = 'Every amount is 0: nothing to add.');
      return;
    }
    setState(() => busy = true);
    final s = widget.s;
    final r = s.repo.meals;
    List<MealEntry> got;
    try {
      got = await r.logSaved(widget.meal, widget.day, slot, items: l);
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          problem = 'Not added: ${e.message}';
        });
      }
      return;
    }
    s.foodChanged();
    if (mounted) Navigator.pop(context);
    final outer = widget.outer;
    if (outer.mounted && got.isNotEmpty) {
      undoSnack(outer, 'Added $name to ${slotLabel[slot]!.toLowerCase()}', () async {
        await r.deleteBatch(got.first.batch!);
        s.foodChanged();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.meal.items;
    final hide = widget.s.settings.mealHide;
    final edited = _edited;
    final kcal = edited?.fold<double>(0, (a, x) => a + x.kcal), prot = edited?.fold<double>(0, (a, x) => a + x.p);
    final boxW = MediaQuery.textScalerOf(context).scale(92).clamp(92.0, 220.0);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Dim('Usual meal · adds to ${dayWords(widget.day)}', size: 13),
          Row(children: [
            Expanded(
              child: TextField(
                key: const Key('savedName'),
                controller: nameBox,
                enableIMEPersonalizedLearning: !keyboardHidden,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() => renamed = false),
                onSubmitted: (_) => _rename(),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                decoration: const InputDecoration(labelText: 'Name'),
              ),
            ),
            if (nameBox.text.trim().isNotEmpty && nameBox.text.trim() != name)
              IconButton(key: const Key('savedRename'), tooltip: 'Save the new name', icon: Icon(Icons.check, color: C.green), onPressed: _rename),
          ]),
          if (renamed) Semantics(liveRegion: true, child: const Dim('Name saved.', size: 12)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final sl in mealSlots)
              ChoiceChip(
                key: Key('savedSlot_$sl'),
                avatar: Icon(slotIcon[sl], size: 18),
                label: Text(slotLabel[sl]!),
                selected: slot == sl,
                onSelected: (_) => setState(() => slot = sl),
              ),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('How much'),
            for (final (label, k, words) in savedMealScales)
              ChoiceChip(
                key: Key('savedScale_$label'),
                label: Text(label, semanticsLabel: words),
                selected: scale == k,
                onSelected: (_) => _setScale(k),
              ),
          ]),
          const SizedBox(height: 4),
          for (var i = 0; i < items.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(items[i].name),
                    Dim([amountOf(items[i]), if (!hide) kcalText(items[i].kcal)].where((x) => x.isNotEmpty).join(' · '), size: 12),
                  ]),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: boxW,
                  child: Semantics(
                    label: 'Amount of ${items[i].name}',
                    child: TextField(
                      key: Key('savedAmount_$i'),
                      controller: amounts[i],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      enableIMEPersonalizedLearning: !keyboardHidden,
                      onChanged: (_) => setState(() {
                        scale = null;
                        problem = null;
                      }),
                      decoration: InputDecoration(labelText: _unit(items[i]) == 'g' ? 'grams' : 'how many', suffixText: _unit(items[i]) == 'times' ? 'x' : _unit(items[i])),
                    ),
                  ),
                ),
              ]),
            ),
          if (items.isEmpty) const Dim('This saved meal has no items.', size: 13),
          const Dim('0 leaves an item out.', size: 12),
          const SizedBox(height: 6),
          if (!hide && kcal != null && edited!.isNotEmpty)
            Semantics(liveRegion: true, child: Text('Adds ${kcalText(kcal)} · protein ${gramsText(prot!)}')),
          if (problem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([problem!])),
          const SizedBox(height: 10),
          FilledButton(
            key: const Key('savedMealAdd'),
            onPressed: busy || items.isEmpty ? null : _add,
            child: Text('Add to ${slotLabel[slot]!.toLowerCase()}'),
          ),
        ]),
      ),
    );
  }
}
