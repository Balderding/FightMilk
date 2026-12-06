import 'package:flutter/material.dart';

import '../domain/exercise.dart';
import '../domain/rir_check.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets.dart';

/// "How honest is your RIR?" in the workout (wave 3 D4, Settings → Progression, off by default).
/// On the last set of a safe lift, when a check is due: a card that walks through it. With a
/// reps-left target: a line on how far to go, from the checks so far. Kept in kv 'rir_check'.

Future<List<RirCheck>> loadRirChecks(AppState s) async {
  try {
    return decodeRirChecks(await s.repo.kvGet('rir_check'));
  } catch (_) {
    return [];
  }
}

/// Goes up with every saved check, so Progress → Effort reads them again (wave 3 F2).
int rirCheckVersion = 0;

Future<void> addRirCheck(AppState s, RirCheck c) async {
  final l = await loadRirChecks(s);
  await s.repo.kvSet('rir_check', encodeRirChecks([...l, c]));
  rirCheckVersion++;
}

/// May a check run on [e] today? Safe lift, no deload, no sore joint it uses, not pregnant or
/// just after a birth (no all-out sets then).
bool rirCheckAllowed(AppState s, Exercise e) =>
    s.settings.rirCheck && rirCheckSafe(e) && !s.inDeload && s.soreToday.intersection(e.joints).isEmpty && s.profile?.pregnancy == null;

class RirCheckCard extends StatefulWidget {
  final AppState s;
  final Exercise e;
  final bool lastSet; // the set coming up is the last planned work set
  final double? aim; // reps left the set aims for, if any
  const RirCheckCard({super.key, required this.s, required this.e, required this.lastSet, this.aim});
  @override
  State<RirCheckCard> createState() => _RirCheckCardState();
}

class _RirCheckCardState extends State<RirCheckCard> {
  static final _checks = Expando<List<RirCheck>>(); // read once per app state; updated on save
  bool _loading = false;
  String? _done;

  List<RirCheck>? get _cache => _checks[widget.s];
  set _cache(List<RirCheck>? l) => _checks[widget.s] = l;

  void _load() {
    if (_loading) return;
    _loading = true;
    loadRirChecks(widget.s).then((l) {
      _cache = l;
      if (mounted) setState(() {});
    });
  }

  Future<void> _run() async {
    final r = await showModalBottomSheet<(int, int)>(context: context, isScrollControlled: true, backgroundColor: C.card, builder: (c) => const _CheckSheet());
    if (r == null || !mounted) return;
    final c = RirCheck(DateTime.now(), widget.e.id, rirKind(widget.e), r.$1, r.$2);
    await addRirCheck(widget.s, c);
    _cache = [...?_cache, c];
    if (mounted) setState(() => _done = rirResultText(r.$1, r.$2));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s, e = widget.e;
    if (!s.settings.rirCheck) return const SizedBox.shrink();
    final l = _cache;
    if (l == null) {
      _load();
      return const SizedBox.shrink();
    }
    if (_done != null) return Padding(padding: const EdgeInsets.only(top: 4), child: Text(_done!, key: const Key('rirCheckResult'), style: TextStyle(color: C.green, fontSize: 13)));
    if (widget.lastSet && rirCheckAllowed(s, e) && rirCheckDue(l, DateTime.now())) {
      return Card(
        key: const Key('rirCheckCard'),
        margin: const EdgeInsets.only(top: 6),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('How honest is your "reps left"?', style: TextStyle(fontWeight: FontWeight.w700, color: C.gold)),
            const Dim('A check every 4 weeks, on this safe lift: do the last set and stop where you usually would. Guess the reps left, then keep going until you cannot do one more with good form. Stop at once if your form breaks down.', size: 12),
            Align(alignment: Alignment.centerLeft, child: TextButton(key: const Key('rirCheckStart'), onPressed: _run, child: const Text('Do the check'))),
          ]),
        ),
      );
    }
    final hint = rirAimHint(rirBias(l, rirKind(e)), widget.aim);
    if (hint == null || widget.aim == null) return const SizedBox.shrink();
    return Text(hint, key: const Key('rirAimHint'), style: TextStyle(color: C.dim, fontSize: 12));
  }
}

/// Two questions: the guess (asked first), then the reps done after it.
class _CheckSheet extends StatefulWidget {
  const _CheckSheet();
  @override
  State<_CheckSheet> createState() => _CheckSheetState();
}

class _CheckSheetState extends State<_CheckSheet> {
  int? _guess;
  int _extra = 0;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('1. You stopped where you usually would. How many reps were left?', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i <= 6; i++)
                ChoiceChip(key: Key('rirGuess$i'), label: Text(i == 6 ? '6+' : '$i'), selected: _guess == i, onSelected: (_) => setState(() => _guess = i)),
            ]),
            if (_guess != null) ...[
              const SizedBox(height: 14),
              const Text('2. Now keep going until you cannot do one more with good form. How many more did you do?', style: TextStyle(fontWeight: FontWeight.w600)),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                IconButton(key: const Key('rirExtraMinus'), tooltip: 'One fewer', onPressed: _extra > 0 ? () => setState(() => _extra--) : null, icon: const Icon(Icons.remove)),
                Text('$_extra', key: const Key('rirExtra'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
                IconButton(key: const Key('rirExtraPlus'), tooltip: 'One more', onPressed: _extra < 30 ? () => setState(() => _extra++) : null, icon: const Icon(Icons.add)),
              ]),
              const Dim('Log the set as usual too, with all the reps you did.', size: 12),
              const SizedBox(height: 8),
              FilledButton(key: const Key('rirCheckSave'), onPressed: () => Navigator.pop(context, (_guess!, _extra)), child: const Text('Save the check')),
            ],
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Not now')),
          ]),
        ),
      );
}
