import 'package:flutter/material.dart';

import '../domain/units.dart';
import 'theme.dart';
import 'widgets.dart';

/// Wave 3 C (UX 6): "change this set" sheets let you type the number instead of 20 taps on ±.

/// Asks for a weight in [u], starting at [kg] (stored kg). Returns the weight in kg, or null when
/// cancelled or not a number. "7,5" reads as 7.5.
Future<double?> typeWeight(BuildContext context, double kg, Unit u, {String title = 'Weight'}) async {
  final c = TextEditingController(text: fmtWeight(kg, u));
  final v = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      backgroundColor: C.card,
      title: Text(title),
      content: TextField(
        key: const Key('typeWeightField'),
        enableIMEPersonalizedLearning: !keyboardHidden,
        controller: c,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        autofocus: true,
        decoration: InputDecoration(suffixText: unitLabel(u)),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(key: const Key('typeOk'), onPressed: () => Navigator.pop(d, c.text), child: const Text('OK'))],
    ),
  );
  final n = readWeight(v);
  return n == null ? null : fromUnit(n, u);
}

/// "80", "7,5" or " 102.5 " as a number in the unit shown; null when it does not read, is below 0
/// or above 2000.
double? readWeight(String? text) {
  final n = double.tryParse((text ?? '').trim().replaceAll(',', '.'));
  return n == null || n < 0 || n > 2000 || n.isNaN ? null : n;
}

/// Asks for reps (or seconds) starting at [reps]. Returns 0-999, or null.
Future<int?> typeReps(BuildContext context, int reps, {String title = 'Reps'}) async {
  final c = TextEditingController(text: '$reps');
  final v = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      backgroundColor: C.card,
      title: Text(title),
      content: TextField(key: const Key('typeRepsField'), enableIMEPersonalizedLearning: !keyboardHidden, controller: c, keyboardType: TextInputType.number, autofocus: true),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(key: const Key('typeOk'), onPressed: () => Navigator.pop(d, c.text), child: const Text('OK'))],
    ),
  );
  final n = int.tryParse((v ?? '').trim());
  return n != null && n >= 0 && n <= 999 ? n : null;
}
