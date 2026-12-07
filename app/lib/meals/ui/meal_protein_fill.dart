import 'package:flutter/material.dart';

import '../../ui/theme.dart';

/// Protein per meal (M5): a small neutral fill toward the meal's protein aim
/// ([MealTarget.mealProtein], about 0.4 g/kg). Full is just full: no "too much", no warning
/// colour, nothing past the end. For each meal header on the day screen:
///
///     if (!hide && target?.mealProtein != null) MealProteinFill(protein: protein, goal: target!.mealProtein!)
class MealProteinFill extends StatelessWidget {
  final double protein; // grams in this meal
  final double goal; // grams per meal to aim for
  const MealProteinFill({super.key, required this.protein, required this.goal});

  /// 0-1: how far the meal's protein is toward the aim.
  static double part(double protein, double goal) => goal <= 0 || !goal.isFinite || !protein.isFinite ? 0.0 : (protein / goal).clamp(0.0, 1.0).toDouble();

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Protein ${protein.round()} of about ${goal.round()} grams for this meal',
        child: ExcludeSemantics(
          child: SizedBox(
            width: 48,
            height: 6,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: part(protein, goal), minHeight: 6, backgroundColor: C.card2, color: C.green),
            ),
          ),
        ),
      );
}
