import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import 'meal_ui.dart';

/// Edit one logged entry: name, amount (the numbers follow it), the numbers themselves, the
/// meal it is in; or remove it. Every change has Undo.
Future<void> editEntry(BuildContext context, AppState s, MealEntry e) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: _EntrySheet(s: s, e: e, outer: context),
      ),
    );

class _EntrySheet extends StatefulWidget {
  final AppState s;
  final MealEntry e;
  final BuildContext outer; // where the Undo bar shows after the sheet closes
  const _EntrySheet({required this.s, required this.e, required this.outer});
  @override
  State<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends State<_EntrySheet> {
  late final name = TextEditingController(text: widget.e.name);
  late final grams = TextEditingController(text: widget.e.grams == null ? '' : _n(widget.e.grams!));
  late final kcal = TextEditingController(text: _n(widget.e.kcal));
  late final p = TextEditingController(text: _n(widget.e.p));
  late final c = TextEditingController(text: _n(widget.e.c));
  late final f = TextEditingController(text: _n(widget.e.f));
  late String slot = widget.e.slot;
  late String day = widget.e.day; // a new day moves the entry there on Save
  String? problem;

  static String _n(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  @override
  void dispose() {
    for (final x in [name, grams, kcal, p, c, f]) {
      x.dispose();
    }
    super.dispose();
  }

  /// A new amount scales every number from the entry as it was.
  void _amount(String v) {
    final g = readNum(v);
    if (g == null || g <= 0 || widget.e.grams == null) return;
    final x = widget.e.scaledTo(g);
    setState(() {
      kcal.text = _n(x.kcal);
      p.text = _n(x.p);
      c.text = _n(x.c);
      f.text = _n(x.f);
    });
  }

  MealEntry? _built() {
    final e = widget.e;
    final n = name.text.trim();
    if (n.isEmpty) {
      setState(() => problem = 'Give it a name.');
      return null;
    }
    final g = e.grams == null ? null : readNum(grams.text);
    if (e.grams != null && (g == null || g <= 0 || g > mealMaxAmount)) {
      setState(() => problem = 'The amount should be 1 to ${mealMaxAmount ~/ 1000},000 g.');
      return null;
    }
    final k = readNum(kcal.text), pp = readNum(p.text), cc = readNum(c.text), ff = readNum(f.text);
    if (k == null || k > mealMaxKcal || [pp, cc, ff].any((v) => v == null || v > mealMaxGrams)) {
      setState(() => problem = 'Check the numbers: calories up to 20,000, each macro up to 2,000 g.');
      return null;
    }
    final scaled = g == null ? e : e.scaledTo(g);
    return scaled.copyWith(name: n, day: day, slot: slot, kcal: k, p: pp, c: cc, f: ff);
  }

  /// Any day from the calendar for the move.
  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await showDatePicker(context: context, firstDate: DateTime(1990), lastDate: DateTime(now.year + 1, now.month, now.day), initialDate: parseDay(day) ?? now);
    if (picked != null && mounted) setState(() => day = dayKey(picked));
  }

  /// "Again today": a copy of the entry as it is logged, today in the same meal, with Undo.
  Future<void> _again() async {
    final e = widget.e;
    final x = e.copyWith(clearId: true, clearBatch: true, day: todayKey(), at: DateTime.now(), source: 'copy');
    Navigator.pop(context);
    try {
      await logWithUndo(widget.outer, widget.s, [x], what: 'Added ${e.name} again today');
    } on ArgumentError catch (err) {
      if (widget.outer.mounted) toast(widget.outer, 'Not added: ${err.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final hide = widget.s.settings.mealHide;
    final e = widget.e;
    final kb = !keyboardHidden;
    final t = todayKey();
    // today, yesterday, the entry's own day, and a day picked from the calendar (each once)
    final days = <String>{t, addDays(t, -1), e.day, day}.toList();
    Widget field(TextEditingController x, String label, {String suffix = 'g', ValueChanged<String>? onChanged}) => TextField(
          controller: x,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          enableIMEPersonalizedLearning: kb,
          onChanged: onChanged,
          decoration: InputDecoration(labelText: label, suffixText: suffix),
        );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Change this entry', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          Dim('${dayWords(e.day)} · ${sourceWords(e)}${e.confidence != null ? ' · photo portions are rough' : ''}', size: 13),
          const SizedBox(height: 8),
          TextField(controller: name, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'Name')),
          if (e.grams != null) field(grams, e.portion.isEmpty ? 'Amount' : 'Amount (was ${amountText(e)})', onChanged: _amount),
          if (!hide) ...[
            field(kcal, 'Calories', suffix: 'kcal'),
            // grows with the text size; at large text each box takes a row of its own
            Wrap(spacing: 12, children: [
              for (final (x, l) in [(p, 'Protein'), (c, 'Carbs'), (f, 'Fat')]) SizedBox(width: macroBoxWidth(context), child: field(x, l)),
            ]),
          ],
          const SizedBox(height: 10),
          const Text('Meal', style: TextStyle(fontWeight: FontWeight.w600)),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final sl in mealSlots) ChoiceChip(label: Text(slotLabel[sl]!), selected: slot == sl, onSelected: (_) => setState(() => slot = sl)),
          ]),
          const SizedBox(height: 10),
          const Text('Day', style: TextStyle(fontWeight: FontWeight.w600)),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final d in days)
              ChoiceChip(key: Key('entryDay_$d'), label: Text(dayWords(d)), selected: day == d, onSelected: (_) => setState(() => day = d)),
            ActionChip(key: const Key('entryDayPick'), avatar: const Icon(Icons.calendar_month, size: 18), label: const Text('Another day'), onPressed: _pickDay),
          ]),
          if (problem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([problem!])),
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.end, children: [
            TextButton.icon(
              key: const Key('entryDelete'),
              icon: const Icon(Icons.delete_outline),
              label: const Text('Remove'),
              onPressed: () async {
                Navigator.pop(context);
                await deleteWithUndo(widget.outer, widget.s, e);
              },
            ),
            TextButton.icon(
              key: const Key('entryAgain'),
              icon: const Icon(Icons.replay),
              label: const Text('Again today'),
              onPressed: _again,
            ),
            OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              key: const Key('entrySave'),
              onPressed: () async {
                final x = _built();
                if (x == null) return;
                Navigator.pop(context);
                try {
                  await updateWithUndo(widget.outer, widget.s, x);
                } on ArgumentError catch (err) {
                  if (widget.outer.mounted) toast(widget.outer, 'Not saved: ${err.message}');
                }
              },
              child: const Text('Save'),
            ),
          ]),
        ]),
      ),
    );
  }
}
