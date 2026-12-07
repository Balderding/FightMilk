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
  late final fib = TextEditingController(text: widget.e.fiber == null ? '' : _n(widget.e.fiber!));
  late final note = TextEditingController(text: widget.e.note);
  // a portion entry ("2 x 1 slice") is changed by its count too, not only by grams
  late final double? _qty0 = widget.e.portion.isEmpty ? null : (widget.e.qty ?? 1);
  late final count = TextEditingController(text: _qty0 == null ? '' : _n(_qty0!));
  late String slot = widget.e.slot;
  late String day = widget.e.day; // a new day moves the entry there on Save
  String? problem;

  static String _n(double v) => v == v.roundToDouble() ? v.round().toString() : v.toStringAsFixed(1);

  @override
  void dispose() {
    for (final x in [name, grams, kcal, p, c, f, fib, note, count]) {
      x.dispose();
    }
    super.dispose();
  }

  /// Every number from the entry as it was, times [k].
  void _scale(double k) {
    final e = widget.e;
    setState(() {
      kcal.text = _n(e.kcal * k);
      p.text = _n(e.p * k);
      c.text = _n(e.c * k);
      f.text = _n(e.f * k);
      if (e.fiber != null) fib.text = _n(e.fiber! * k);
    });
  }

  /// A new amount scales every number from the entry as it was (and the count of a portion).
  void _amount(String v) {
    final g = readNum(v);
    final g0 = widget.e.grams;
    if (g == null || g <= 0 || g0 == null || g0 <= 0) return;
    final q0 = _qty0;
    if (q0 != null) count.text = _n(q0 * g / g0);
    _scale(g / g0);
  }

  /// A new count of portions: the grams and every number follow it.
  void _count(String v) {
    final q = readNum(v);
    final q0 = _qty0;
    if (q == null || q <= 0 || q0 == null || q0 <= 0) return;
    final g0 = widget.e.grams;
    if (g0 != null) grams.text = _n(g0 * q / q0);
    _scale(q / q0);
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
    final q0 = _qty0;
    final q = q0 == null ? null : readNum(count.text);
    if (q0 != null && (q == null || q <= 0 || q > mealMaxQty)) {
      setState(() => problem = 'How many: more than 0, up to $mealMaxQty.');
      return null;
    }
    final k = readNum(kcal.text), pp = readNum(p.text), cc = readNum(c.text), ff = readNum(f.text);
    final fibText = fib.text.trim();
    final fi = fibText.isEmpty ? null : readNum(fibText);
    if (k == null || k > mealMaxKcal || [pp, cc, ff].any((v) => v == null || v > mealMaxGrams) || (fibText.isNotEmpty && (fi == null || fi > mealMaxGrams))) {
      setState(() => problem = 'Check the numbers: calories up to 20,000, each macro (and fibre) up to 2,000 g.');
      return null;
    }
    final scaled = g == null ? e : e.scaledTo(g, newQty: q);
    final out = scaled.copyWith(name: n, day: day, slot: slot, kcal: k, p: pp, c: cc, f: ff, qty: q, note: note.text.trim());
    // copyWith keeps the old fibre for null: an emptied fibre box clears it on purpose
    return fibText.isEmpty ? _noFiber(out) : out.copyWith(fiber: fi);
  }

  /// [e] with no fibre number.
  static MealEntry _noFiber(MealEntry e) => MealEntry(
      id: e.id, day: e.day, slot: e.slot, ord: e.ord, at: e.at, foodId: e.foodId, name: e.name, grams: e.grams, portion: e.portion, qty: e.qty,
      kcal: e.kcal, p: e.p, c: e.c, f: e.f, source: e.source, confidence: e.confidence, batch: e.batch, note: e.note, extra: e.extra);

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
          // a portion entry: how many portions (the grams and numbers follow), then the grams
          if (_qty0 != null)
            TextField(
              key: const Key('entryCount'),
              controller: count,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              enableIMEPersonalizedLearning: kb,
              onChanged: _count,
              decoration: InputDecoration(labelText: 'How many (was ${amountText(e)})', suffixText: 'x ${e.portion}'),
            ),
          if (e.grams != null) field(grams, e.portion.isEmpty ? 'Amount' : 'Amount in grams', onChanged: _amount),
          if (!hide) ...[
            field(kcal, 'Calories', suffix: 'kcal'),
            // grows with the text size; at large text each box takes a row of its own
            Wrap(spacing: 12, children: [
              for (final (x, l) in [(p, 'Protein'), (c, 'Carbs'), (f, 'Fat'), (fib, 'Fibre')]) SizedBox(key: Key('entryBox_$l'), width: macroBoxWidth(context), child: field(x, l)),
            ]),
          ],
          TextField(
            key: const Key('entryNote'),
            controller: note,
            enableIMEPersonalizedLearning: kb,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Note'),
          ),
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

/// Quick add on the Meal Plan home: calories (and protein if known) in one small sheet, for the
/// hurry case. Enter on the calories moves to protein; Enter there, or Add, logs it, with Undo.
Future<void> quickAdd(BuildContext context, AppState s, {required String day, required String slot}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: _QuickSheet(s: s, day: day, slot: slot, outer: context),
      ),
    );

class _QuickSheet extends StatefulWidget {
  final AppState s;
  final String day, slot;
  final BuildContext outer; // where the Undo bar shows after the sheet closes
  const _QuickSheet({required this.s, required this.day, required this.slot, required this.outer});
  @override
  State<_QuickSheet> createState() => _QuickSheetState();
}

class _QuickSheetState extends State<_QuickSheet> {
  final kcal = TextEditingController();
  final protein = TextEditingController();
  final proteinFocus = FocusNode();
  late String slot = widget.slot;
  String? problem;
  bool busy = false;

  @override
  void dispose() {
    kcal.dispose();
    protein.dispose();
    proteinFocus.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (busy) return;
    final k = readNum(kcal.text);
    final pt = protein.text.trim();
    final pp = pt.isEmpty ? 0.0 : readNum(pt);
    if (k == null || k <= 0 || k > mealMaxKcal) {
      setState(() => problem = 'Calories: more than 0, up to 20,000.');
      return;
    }
    if (pp == null || pp > mealMaxGrams) {
      setState(() => problem = 'Protein: up to 2,000 g, or leave it empty.');
      return;
    }
    busy = true;
    final e = MealEntry(day: widget.day, slot: slot, at: DateTime.now(), name: 'Quick add', kcal: k, p: pp, source: 'quick');
    Navigator.pop(context);
    try {
      await logWithUndo(widget.outer, widget.s, [e], what: 'Added ${kcalText(k)} to ${slotLabel[slot]!.toLowerCase()}');
    } on ArgumentError catch (err) {
      if (widget.outer.mounted) toast(widget.outer, 'Not added: ${err.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final kb = !keyboardHidden;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Quick add', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const Dim('Just the numbers. Tap it later to give it a name.', size: 13),
          const SizedBox(height: 8),
          TextField(
            key: const Key('quickKcal'),
            controller: kcal,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            enableIMEPersonalizedLearning: kb,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => proteinFocus.requestFocus(),
            decoration: const InputDecoration(labelText: 'Calories', suffixText: 'kcal'),
          ),
          TextField(
            key: const Key('quickProtein'),
            controller: protein,
            focusNode: proteinFocus,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            enableIMEPersonalizedLearning: kb,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(labelText: 'Protein (if you know it)', suffixText: 'g'),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final sl in mealSlots) ChoiceChip(key: Key('quickSlot_$sl'), label: Text(slotLabel[sl]!), selected: slot == sl, onSelected: (_) => setState(() => slot = sl)),
          ]),
          if (problem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([problem!])),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.end, children: [
            OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(key: const Key('quickAddGo'), onPressed: _add, child: const Text('Add')),
          ]),
        ]),
      ),
    );
  }
}
