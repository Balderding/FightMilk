import 'package:flutter/material.dart';

import '../domain/cardio.dart';
import '../domain/exercise.dart';
import '../domain/units.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets.dart';

/// The workout screen's fields for a cardio machine (wave 2 C17): minutes, distance and the
/// machine's level (the treadmill: speed). Each value can be typed by tapping it.
class CardioInputs extends StatelessWidget {
  final Exercise e;
  final Unit unit;
  final int minutes;
  final double dist; // in the user's distance unit
  final double level; // as shown (mph on a treadmill for lb users)
  final ValueChanged<int> onMinutes;
  final ValueChanged<double> onDist, onLevel;
  const CardioInputs({super.key, required this.e, required this.unit, required this.minutes, required this.dist, required this.level, required this.onMinutes, required this.onDist, required this.onLevel});

  Future<double?> _type(BuildContext context, String title, String now) async {
    final c = TextEditingController(text: now);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.card,
        title: Text(title),
        content: TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: c, keyboardType: const TextInputType.numberWithOptions(decimal: true), autofocus: true),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK'))],
      ),
    );
    final n = double.tryParse((v ?? '').trim().replaceAll(',', '.'));
    return n == null || n < 0 || n > 999 ? null : n;
  }

  @override
  Widget build(BuildContext context) {
    final ls = levelStep(e);
    final du = distUnit(unit);
    return Column(key: const Key('cardioInputs'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Dim('Cardio: log the time, and the distance and level if the machine shows them (0 = not logged).', size: 12),
      const SizedBox(height: 6),
      BigStepper(
        key: const Key('cardioMinutes'),
        value: '$minutes',
        unit: 'minutes',
        onMinus: () => onMinutes((minutes - 1).clamp(1, 600)),
        onPlus: () => onMinutes((minutes + 1).clamp(1, 600)),
        onTapValue: () async {
          final v = await _type(context, 'Minutes', '$minutes');
          if (v != null && v >= 1) onMinutes(v.round().clamp(1, 600));
        },
      ),
      const SizedBox(height: 6),
      Row(children: [
        Expanded(
          child: BigStepper(
            key: const Key('cardioDist'),
            value: fmtNum(dist),
            unit: du,
            onMinus: () => onDist(((dist - 0.1) * 10).round().clamp(0, 9990) / 10),
            onPlus: () => onDist(((dist + 0.1) * 10).round().clamp(0, 9990) / 10),
            onTapValue: () async {
              final v = await _type(context, 'Distance ($du)', fmtNum(dist));
              if (v != null) onDist(v);
            },
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: BigStepper(
            key: const Key('cardioLevel'),
            value: fmtNum(level),
            unit: levelLabel(e, unit).toLowerCase(),
            onMinus: () => onLevel((level - ls).clamp(0, 999)),
            onPlus: () => onLevel((level + ls).clamp(0, 999)),
            onTapValue: () async {
              final v = await _type(context, levelLabel(e, unit), fmtNum(level));
              if (v != null) onLevel(v);
            },
          ),
        ),
      ]),
      if (minutes > 0 && dist > 0)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Dim('Pace ${_pace(minutes * 60, dist)} per $du · ${fmtNum(dist / (minutes / 60))} $du an hour', size: 12),
        ),
    ]);
  }

  static String _pace(int secs, double dist) => fmtMinSec((secs / dist).round());
}

/// Change a logged cardio set: its minutes, distance and level. 'save' (saved), 'delete' (the
/// caller deletes it, the way it deletes any set) or null (closed).
Future<String?> editCardioSet(BuildContext context, AppState s, SetLog x, Exercise e, {bool canDelete = false}) async {
  final u = s.unit;
  var min = (cardioSecs(x) / 60).round().clamp(1, 600);
  var dist = ((toDist(x.meters ?? 0, u)) * 100).round() / 100;
  var level = levelShown(x.level ?? 0, e, u);
  final res = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.card,
    isScrollControlled: true,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Change this ${e.name.toLowerCase()} set', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            CardioInputs(
              e: e,
              unit: u,
              minutes: min,
              dist: dist,
              level: level,
              onMinutes: (v) => set(() => min = v),
              onDist: (v) => set(() => dist = v),
              onLevel: (v) => set(() => level = v),
            ),
            const SizedBox(height: 12),
            Row(children: [
              if (canDelete) ...[
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(c, 'delete'), child: const Text('Delete set'))),
                const SizedBox(width: 10),
              ],
              Expanded(child: FilledButton(key: const Key('cardioSave'), onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save'))),
            ]),
          ]),
        ),
      ),
    ),
  );
  if (res == 'save') {
    await s.repo.updateCardio(x.id, min * 60, dist > 0 ? fromDist(dist, u) : null, level > 0 ? levelStored(level, e, u) : null);
    await s.historyChanged([x.exerciseId]);
  }
  return res;
}

/// Reports → Week (C17): cardio minutes a week for 8 weeks, with distance, as bars and as one
/// spoken line. Nothing at all when no cardio was logged in those weeks.
class CardioReportCard extends StatelessWidget {
  final AppState s;
  final List<SetLog> sets;
  final DateTime now;
  const CardioReportCard({super.key, required this.s, required this.sets, required this.now});

  @override
  Widget build(BuildContext context) {
    final weeks = cardioWeeks(sets, s.lib, now, 8);
    if (weeks.every((w) => w.isEmpty)) return const SizedBox.shrink();
    final top = weeks.map((w) => w.minutes).reduce((a, b) => a > b ? a : b).clamp(1, 100000);
    final summary = cardioWeeksSummary(weeks, s.unit);
    return Card(
      key: const Key('cardioReport'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Semantics(
          container: true,
          label: 'Cardio. $summary',
          excludeSemantics: true,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Cardio', style: TextStyle(fontWeight: FontWeight.w700)),
            Dim(summary, size: 12),
            const SizedBox(height: 8),
            SizedBox(
              height: 70,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final w in weeks)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                        Text(w.minutes == 0 ? '' : '${w.minutes}', style: TextStyle(fontSize: 12, color: C.dim)),
                        Container(height: 50.0 * w.minutes / top, decoration: BoxDecoration(color: C.sky, borderRadius: BorderRadius.circular(3))),
                      ]),
                    ),
                  ),
              ]),
            ),
            const Dim('Minutes a week, oldest on the left. Cardio does not count in sets, volume or muscle work.', size: 12),
          ]),
        ),
      ),
    );
  }
}
