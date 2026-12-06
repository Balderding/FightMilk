import 'package:flutter/material.dart';

import 'theme.dart';
import 'widgets.dart';

/// The calendar's month: arrows, the month name and the grid of days. Shared by History →
/// Calendar (workouts) and the food calendar, so both look and read the same (one widget, two
/// ways to fill a day).

const monthNames = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// How one day of the grid looks, what TalkBack says and what a tap does.
class CalCell {
  final Color? fill; // the day's circle; null = empty
  final Color? border; // a ring (today, a planned day)
  final double borderWidth;
  final Color? textColor;
  final bool bold;
  final String label; // the whole spoken label
  final VoidCallback? onTap;
  final Key? key;
  const CalCell({this.fill, this.border, this.borderWidth = 1.5, this.textColor, this.bold = false, required this.label, this.onTap, this.key});
}

/// "< December 2026 >": the month before / after.
class MonthHeader extends StatelessWidget {
  final DateTime month;
  final ValueChanged<DateTime> onMonth;
  const MonthHeader({super.key, required this.month, required this.onMonth});

  @override
  Widget build(BuildContext context) => Row(children: [
        IconButton(tooltip: 'Month before', onPressed: () => onMonth(DateTime(month.year, month.month - 1)), icon: const Icon(Icons.chevron_left)),
        Expanded(child: Text('${monthNames[month.month - 1]} ${month.year}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
        IconButton(tooltip: 'Month after', onPressed: () => onMonth(DateTime(month.year, month.month + 1)), icon: const Icon(Icons.chevron_right)),
      ]);
}

/// The days of [month], Monday first, each drawn from [cell].
class MonthGrid extends StatelessWidget {
  final DateTime month;
  final CalCell Function(DateTime day) cell;
  const MonthGrid({super.key, required this.month, required this.cell});

  @override
  Widget build(BuildContext context) {
    final first = DateTime(month.year, month.month);
    final days = DateTime(month.year, month.month + 1, 0).day;
    final lead = first.weekday - 1;
    return GridView.count(
      crossAxisCount: 7,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (final d in const ['M', 'T', 'W', 'T', 'F', 'S', 'S']) Center(child: Dim(d, size: 12)),
        for (var i = 0; i < lead; i++) const SizedBox.shrink(),
        for (var d = 1; d <= days; d++)
          () {
            final c = cell(DateTime(month.year, month.month, d));
            return Semantics(
                label: c.label,
                button: c.onTap != null,
                child: InkWell(
                  key: c.key,
                  onTap: c.onTap,
                  child: Container(
                    margin: const EdgeInsets.all(3),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: c.fill, border: c.border == null ? null : Border.all(color: c.border!, width: c.borderWidth)),
                    // the number shrinks to fit its circle at a large text size, never overflows
                    child: Center(child: ExcludeSemantics(child: FittedBox(fit: BoxFit.scaleDown, child: Text('$d', style: TextStyle(color: c.textColor ?? C.text, fontWeight: c.bold ? FontWeight.w700 : FontWeight.normal))))),
                  ),
                ));
          }(),
      ],
    );
  }
}
