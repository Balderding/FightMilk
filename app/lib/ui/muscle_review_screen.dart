import 'package:flutter/material.dart';

import '../domain/muscle_review.dart';
import '../domain/units.dart';
import '../domain/volume.dart';
import 'app_state.dart';
import 'widgets.dart';

/// B10: one optional screen after a workout. Per muscle trained: pump, soreness going in, joints.
/// The answers set next week's sets (one set at most per muscle a week). Skip leaves all as it is.
class MuscleFeedbackScreen extends StatefulWidget {
  final AppState s;
  const MuscleFeedbackScreen({super.key, required this.s});
  @override
  State<MuscleFeedbackScreen> createState() => _MuscleFeedbackScreenState();
}

class _MuscleFeedbackScreenState extends State<MuscleFeedbackScreen> {
  late final List<String> _muscles = [...widget.s.feedbackDue];
  late final Map<String, MuscleAnswer> _a = {for (final m in _muscles) m: const MuscleAnswer()};

  void _set(String m, {int? pump, int? sore, bool? joints}) {
    final o = _a[m]!;
    setState(() => _a[m] = MuscleAnswer(pump: pump ?? o.pump, sore: sore ?? o.sore, joints: joints ?? o.joints));
  }

  String _effect(MuscleAnswer a) => switch (feedbackDelta(a)) { 1 => 'Next week: one set more', -1 => 'Next week: one set fewer', _ => 'Next week: the same' };

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    return PopScope(
      onPopInvokedWithResult: (did, _) {
        if (did && s.feedbackDue.isNotEmpty) s.skipMuscleFeedback(); // back = skip
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('How did your muscles feel?')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 24), children: [
            const Dim('Optional. Each answer moves next week by one set at most per muscle. Deload weeks stay as they are. Untouched rows change nothing.', size: 12.5),
            for (final m in _muscles)
              Card(
                key: ValueKey('fb_$m'),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(muscleName(m), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const Q('Pump'),
                    Pills<int>(values: const [0, 1, 2], label: (v) => pumpWords[v], selected: {_a[m]!.pump}, onTap: (v) => _set(m, pump: v)),
                    const Q('Sore from last time when you started?'),
                    Pills<int>(values: const [0, 1, 2], label: (v) => soreWords[v], selected: {_a[m]!.sore}, onTap: (v) => _set(m, sore: v)),
                    const Q('Joints'),
                    Pills<bool>(values: const [false, true], label: (v) => v ? 'Achy' : 'Fine', selected: {_a[m]!.joints}, onTap: (v) => _set(m, joints: v)),
                    const SizedBox(height: 6),
                    Dim(_effect(_a[m]!), size: 12),
                  ]),
                ),
              ),
            const SizedBox(height: 8),
            SizedBox(
              height: 52,
              child: FilledButton(
                key: const Key('fbSave'),
                onPressed: () async {
                  final nav = Navigator.of(context);
                  await s.saveMuscleFeedback(_a);
                  nav.pop();
                },
                child: const Text('Save'),
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('fbSkip'),
              onPressed: () {
                s.skipMuscleFeedback();
                Navigator.pop(context);
              },
              child: const Text('Skip'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// B12: the end-of-block review. Per lift: keep it or rotate to a close variation. Per muscle:
/// the sets per workout for the next block, starting from what feedback learned.
class BlockReviewScreen extends StatefulWidget {
  final AppState s;
  const BlockReviewScreen({super.key, required this.s});
  @override
  State<BlockReviewScreen> createState() => _BlockReviewScreenState();
}

class _BlockReviewScreenState extends State<BlockReviewScreen> {
  List<LiftReview>? _lifts;
  final Map<String, String> _rotate = {}; // lift -> its new exercise
  late final Map<String, int> _sets = learnedSets(widget.s.muscleAdj, widget.s.week);

  @override
  void initState() {
    super.initState();
    widget.s.blockLifts().then((l) {
      if (mounted) setState(() => _lifts = l);
    });
  }

  String _gain(LiftReview r) {
    final g = r.gainPct;
    if (g == null) return 'Not enough workouts in this block to tell';
    final u = widget.s.unit;
    return 'Est. max ${fmtNum(toUnit(r.first!, u).roundToDouble())} → ${fmtNum(toUnit(r.last!, u).roundToDouble())} ${unitLabel(u)} (${g >= 0 ? '+' : ''}${g.toStringAsFixed(1)}%)';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final plan = s.plan;
    final lifts = _lifts;
    final week = plan == null ? <String, double>{} : planWeekSets(plan, s.lib, perWeek: s.profile?.days);
    final muscles = [for (final m in volumeMuscles) if ((week[m] ?? 0) > 0 || (_sets[m] ?? 0) != 0) m];
    return Scaffold(
      appBar: AppBar(title: const Text('Block review')),
      body: SafeArea(
        child: plan == null
            ? const Center(child: Dim('No plan yet.'))
            : ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 24), children: [
                Dim('The last ${blockWeeks(plan, s.settings.deloadEvery)} weeks. Keep what is moving, rotate what has stopped, and set the sets for the next block. Nothing changes until you tap Apply.', size: 12.5),
                const Q('Lifts'),
                if (lifts == null)
                  const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()))
                else if (lifts.isEmpty)
                  const Dim('No lifts with their own sets in this plan (programs keep theirs).', size: 12)
                else
                  for (final r in lifts) _liftCard(r),
                const Q('Sets per workout, next block'),
                const Dim('Learned from your feedback after workouts (Settings → Progression). The change goes into the plan itself, and feedback starts again from there.', size: 12),
                for (final m in muscles)
                  Padding(
                    key: ValueKey('bm_$m'),
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${muscleName(m)} · ${volumeText(week[m] ?? 0, muscleTarget(m, s.profile))} a week', style: const TextStyle(fontWeight: FontWeight.w600)),
                      Pills<int>(
                        values: const [-2, -1, 0, 1, 2],
                        label: (v) => v == 0 ? 'Same' : '${v > 0 ? '+' : ''}$v',
                        selected: {_sets[m] ?? 0},
                        onTap: (v) => setState(() => _sets[m] = v),
                      ),
                    ]),
                  ),
                const SizedBox(height: 14),
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    key: const Key('brApply'),
                    onPressed: () async {
                      final nav = Navigator.of(context);
                      await s.applyBlockReview(_sets, _rotate);
                      nav.pop();
                    },
                    child: const Text('Apply'),
                  ),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    await s.dismissBlockReview();
                    nav.pop();
                  },
                  child: const Text('Keep everything as it is'),
                ),
              ]),
      ),
    );
  }

  Widget _liftCard(LiftReview r) {
    final s = widget.s;
    final e = s.lib.byId(r.id);
    final alt = e == null ? null : s.variationFor(e);
    final rotating = _rotate.containsKey(r.id);
    return Card(
      key: ValueKey('br_${r.id}'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(e?.name ?? r.id, style: const TextStyle(fontWeight: FontWeight.w700)),
          Dim(_gain(r), size: 12),
          if (r.gainPct != null && r.stalled) const Dim('It has stopped moving: a close variation may get it going again.', size: 12),
          const SizedBox(height: 4),
          Pills<bool>(
            values: [false, if (alt != null) true],
            label: (v) => v ? 'Rotate to ${alt!.name}' : 'Keep',
            selected: {rotating},
            onTap: (v) {
              if (v && _rotate.containsValue(alt!.id)) return toast(context, '${alt.name} is already picked for another lift.');
              setState(() => v ? _rotate[r.id] = alt!.id : _rotate.remove(r.id));
            },
          ),
        ]),
      ),
    );
  }
}
