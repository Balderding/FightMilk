import 'package:flutter/material.dart';

import '../domain/rir_check.dart';
import 'app_state.dart';
import 'rir_check_ui.dart';
import 'widgets.dart';

/// Progress → Effort (wave 3 F2): what the "how honest is your reps left?" checks showed, one
/// plain line for upper-body and one for lower-body lifts. Shown only once a check is done
/// (kv 'rir_check'); nothing is shown before that, with the check on or off.
class EffortCard extends StatelessWidget {
  final AppState s;
  const EffortCard({super.key, required this.s});

  @override
  Widget build(BuildContext context) => CachedFuture<List<RirCheck>>(
        cacheKey: '${s.historyVersion}|$rirCheckVersion',
        load: () => loadRirChecks(s),
        builder: (c, snap) {
          final l = snap.data ?? const <RirCheck>[];
          final lines = [
            for (final k in const ['upper', 'lower'])
              if (rirEffortLine(l, k) != null) (k, rirEffortLine(l, k)!),
          ];
          if (lines.isEmpty) return const SizedBox.shrink();
          return Card(
            key: const Key('effortCard'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Effort', style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                for (final (k, line) in lines) Text(line, key: Key('effort-$k')),
                const SizedBox(height: 4),
                Dim('From your "how honest is your reps left?" ${l.length == 1 ? 'check' : '${l.length} checks'} (the last 3 of each kind count). Most people stop about 1 rep early.', size: 12),
              ]),
            ),
          );
        },
      );
}
