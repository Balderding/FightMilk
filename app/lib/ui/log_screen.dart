import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../domain/cardio.dart';
import '../domain/coach.dart';
import '../domain/cues.dart';
import '../domain/exercise.dart';
import '../domain/plates.dart';
import '../domain/warmup_text.dart';
import '../domain/plan.dart';
import '../domain/methods.dart' show methodFor;
import '../domain/program.dart';
import '../domain/stats.dart' show workoutRecordLines;
import '../domain/superset.dart';
import '../domain/training_logic.dart';
import '../domain/units.dart';
import '../services/sounds.dart';
import 'anim/exercise_anim.dart';
import 'app_state.dart';
import 'cardio_ui.dart';
import 'ex_photos.dart' show ExPhotoThumb;
import 'coach_screen.dart';
import 'muscle_review_screen.dart';
import 'coaching_screen.dart';
import 'pickers.dart';
import 'plate_picture.dart' show ladderFor, plateLadderSheet;
import 'rir_check_ui.dart' show RirCheckCard;
import 'theme.dart';
import 'timers_screen.dart';
import 'today_edit.dart';
import 'type_number.dart';
import 'widgets.dart';
import '../data/past_workouts.dart';
import 'past_workout_ui.dart' show PausedBanner;

/// The screen that matters most: one tap per set, weight and reps already filled in.
/// F086: how long after the last touch the screen goes dark in a rest (tests shorten it).
Duration restDimAfter = const Duration(seconds: 8);

/// #17: a running workout this new opens by itself when the app starts (Settings → Workout).
const openWorkoutWithin = Duration(hours: 12);

class LogScreen extends StatefulWidget {
  final AppState s;
  const LogScreen({super.key, required this.s});
  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  AppState get s => widget.s;
  int ex = 0;
  List<SetLog> sets = [];
  double kg = 0;
  int reps = 0; // cardio (C17): minutes
  double _cDist = 0, _cLevel = 0; // cardio: distance in the user's unit, level as shown
  bool loaded = false;
  Target? target;
  List<SetLog> last = [];

  Timer? _timer;
  bool _beeped = false;
  DateTime? _setAt; // when the last set was logged (for effort taps)
  int? _lastReps;
  bool _lastWasFinal = false;
  /// Research 2 #4: the lift just finished in one of its first workouts (key, name): "How did it feel?"
  (String, String)? _catchUp;
  Effort? _effort;
  String? _lastSetId; // the set the effort tap belongs to
  /// Wave 3 C (UX 2): the set just logged had a reps-left target (or was a top set): the bottom bar
  /// asks "Reps left: 0 1 2 3 4+" for it while the rest runs (Settings → Workout).
  bool _askLeft = false;
  String? _askLeftKey; // the plan slot of that set
  int? _left; // the reps left tapped for it
  SetType _type = SetType.work; // what the next "Done set" logs
  String _exNote = ''; // pinned note for this exercise (seat height, grip...)
  double _bestE1rm = 0; // records before today, for the live record flash
  double _bestKg = 0;
  Map<int, int> _bestRepsAt = {}; // weight (rounded to 0.1 kg) -> most reps ever
  // the lifts whose 'Today's weight' card was answered: kept by AppState with the workout (#4)
  bool get _askDone => s.askedWeight(liftKey(item));
  Map<int, (int, DateTime?)> _lastAt = {}; // weight (0.1 kg) -> reps and day, the last workout at it

  PlanDay get day => s.session!.day;
  PlanItem get item => day.items[ex];
  Exercise get e => s.lib.byId(item.exerciseId)!;
  /// A4: this exercise's own weight unit (kg plates with lb machines), or the app's.
  Unit get _u => s.unitFor(e.id);
  List<SetLog> get mine => sets.where((x) => x.key == liftKey(item)).toList();

  /// Warm-up rows for this exercise: only the first big lift for its main muscle today, only
  /// before the first working set, and only when there is a weight to warm up to.
  List<(double, int)> get _warmups {
    if (!s.warmupsOn || !e.compound) return const [];
    final w = target?.kg ?? (counted.isEmpty ? null : counted.first.kg);
    if (w == null || w <= 0) return const [];
    final muscle = e.primary.first;
    for (var i = 0; i < ex; i++) {
      final o = s.lib.byId(day.items[i].exerciseId);
      if (o != null && o.compound && o.primary.first == muscle) return const [];
    }
    // wave 3 D3: with "Fewest plate changes" on, the rungs bend so plates only go on
    if (s.settings.fewestPlates && s.barOf(e) != null) return [for (final x in ladderFor(s, e, w)) if (x.warmup) (x.kg, x.reps)];
    return warmupsFor(w, e, _u, barKg: s.barOf(e));
  }

  Future<void> _logWarmup(double wkg, int wreps) async {
    if (_saving) return; // a quick double tap logs one warm-up, not two (0.9.9 bug 6)
    _saving = true;
    try {
      HapticFeedback.selectionClick();
      final l = await s.repo.logSet(s.session!.id, item.exerciseId, wkg, wreps, type: SetType.warmup, slot: liftKey(item));
      _lastSetId = l.id;
      s.pushUndo(l.id, liftKey(item)); // wave 3 C: Undo is kept with the workout
      await _load();
      _beeped = false;
      _setAt = DateTime.now(); // a rest picked now counts from this set
      _lastWasWarmup = true; // no "How was that set?" for a warm-up
      s.startRest(const Duration(seconds: 60));
    } finally {
      _saving = false;
      if (mounted) setState(() {});
    }
  }

  /// #15: what TalkBack says for set row [i] ([m] = the sets done).
  String _setRowSays(int i, List<SetLog> m) {
    final no = 'Set ${i + 1}';
    if (i < m.length) {
      final x = m[i];
      final w = e.bodyweight && x.kg == 0 ? '' : '${fmtWeight(x.kg, _u)} ${unitLabel(_u)}, ';
      return '$no, done, $w${x.reps} ${e.timed ? 'seconds' : 'reps'}${x.type != SetType.work ? ', ${setTypeLabel[x.type]!.toLowerCase()}' : ''}${x.note.isEmpty ? '' : ', note: ${x.note}'}';
    }
    final kgs = _plannedKg(i);
    return '$no, ${i == m.length ? 'up next' : 'planned'}, ${kgs == '–' ? '' : '$kgs, '}${_plannedReps(i)}';
  }

  /// Plates per side for the weight on screen (null = not a plate-loaded lift).
  (List<double>, double)? get _plates => _platesAt(kg);

  /// Plates per side for [w] (null = not a plate-loaded lift); the weight card uses it too (#10).
  (List<double>, double)? _platesAt(double w) {
    return s.platesOn(e, w);
  }

  /// Sets that count toward the plan (not warm-ups or drop sets).
  List<SetLog> get counted => mine.where((x) => x.counts).toList();

  /// Sets done for a plan slot (the same exercise twice in a day counts apart).
  int _countedFor(PlanItem it) => sets.where((x) => x.key == liftKey(it) && x.counts).length;

  /// The type the next set should be: the last planned set takes the item's style.
  SetType _defaultType() {
    final n = counted.length;
    if (item.perSet != null) return n < item.perSet!.length && item.perSet![n].amrap ? SetType.amrap : SetType.work;
    if (n == item.sets - 1) {
      return switch (item.style) { 'amrap' => SetType.amrap, 'failure' => SetType.failure, 'restpause' => SetType.restpause, _ => SetType.work };
    }
    return SetType.work;
  }

  /// F086: the last touch; the screen dims [restDimAfter] after it while a rest runs.
  DateTime _touchAt = DateTime.now();

  /// A touch wakes the dark screen; the tick then compares against the awake screen.
  void _wake() {
    _touchAt = DateTime.now();
    _lastSig = null;
  }

  bool get _dimmed {
    final left = s.restLeft;
    return s.settings.dimRest && left != null && left > Duration.zero && DateTime.now().difference(_touchAt) >= restDimAfter;
  }

  @override
  void initState() {
    super.initState();
    s.restScreens++; // this screen beeps for the rest itself
    if (s.settings.keepAwake) WakelockPlus.enable().ignore();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _tick());
    final sid = s.session?.id;
    if (sid != null) {
      s.repo.pauseOf(sid).then((p) {
        if (mounted) setState(() => _pause = p);
      });
    }
    _beeped = s.restLeft == Duration.zero;
    _load(first: true);
  }

  void _tick() {
    if (!mounted) return;
    final left = s.restLeft;
    if (left != null && left > Duration.zero) _beeped = false; // a rest still running beeps at its end (also one moved by #5)
    // in the background the notification tells the rest end (and its +30 s button may have moved
    // it, #5): this screen stays quiet and only notes it as told
    if (s.inBackground) {
      if (left == Duration.zero) _beeped = true;
      return;
    }
    // 10 s to go: once per rest (a 500 ms tick could land twice in a fixed window, or miss it; 0.9.9 bug 8)
    if (left != null && left > Duration.zero && left.inMilliseconds <= 10000 && s.restTotal.inSeconds > 10 && _tenFor != s.restEnd) {
      _tenFor = s.restEnd;
      s.tenLeftBuzz();
    }
    if (left != null && sayThirtyNow(left, s.restTotal)) s.cue(thirtyLeftCue);
    if (left != null && left == Duration.zero && !_beeped) {
      _beeped = true;
      s.restOverBuzz();
      s.sounds.play(Reward.restOver);
      s.cue(restOverCue(_nextCue()));
      _announce(restOverCue(_nextCue())); // #15: TalkBack says it too
    }
    // "Rest over" counts up for a while, then goes away by itself (nothing to tap away)
    if (left == Duration.zero && (s.restOver?.inMinutes ?? 0) >= 3) s.stopRest();
    // redraw when something on screen moves on (the clock, the rest, the hold timer, the dimming):
    // once a second, not on every 500 ms tick (wave 3 B)
    final sig = _tickSig();
    if (sig != _lastSig) setState(() => _lastSig = sig);
  }

  String? _lastSig;

  /// What the ticking parts of the screen show now; the screen is redrawn when it changes.
  String _tickSig() {
    final n = DateTime.now(), left = s.restLeft, over = s.restOver;
    return '${s.session == null ? '' : _clock}|${left?.inSeconds}|${left == Duration.zero}|${over?.inSeconds}|$_dimmed|${_holdStart == null ? '' : n.difference(_holdStart!).inSeconds}|${n.day}';
  }

  @override
  void dispose() {
    s.restScreens--;
    _timer?.cancel();
    WakelockPlus.disable().ignore();
    super.dispose();
  }

  String? _histKey;

  /// The records before today from the lift's finished sets: best e1RM, heaviest, most reps and the
  /// last workout at each weight.
  Future<void> _readHistory(String key) async {
    final hist = [for (final x in await s.repo.setsOf(item.exerciseId)) if (x.counts) x];
    _bestE1rm = hist.fold<double>(0, (a, x) => e1rm(x.kg, x.reps) > a ? e1rm(x.kg, x.reps) : a);
    _bestKg = hist.fold<double>(0, (a, x) => x.kg > a ? x.kg : a);
    _bestRepsAt = {};
    _lastAt = {};
    String? lastSes;
    for (final x in hist) {
      final k = (x.kg * 10).round();
      if (x.reps > (_bestRepsAt[k] ?? 0)) _bestRepsAt[k] = x.reps;
      // oldest first: a later workout replaces an earlier one; within one workout the best set
      final prev = _lastAt[k];
      _lastAt[k] = prev != null && lastSes == x.sessionId && prev.$1 >= x.reps ? prev : (x.reps, x.at);
      lastSes = x.sessionId;
    }
    _histKey = key;
  }

  Future<void> _load({bool first = false}) async {
    sets = await s.repo.setsFor(s.session!.id);
    s.keepUndo({for (final x in sets) x.id}); // a set deleted another way is not Undo's any more
    if (first) {
      // resume on the first exercise that isn't finished
      for (var i = 0; i < day.items.length; i++) {
        final n = _countedFor(day.items[i]);
        if (n < day.items[i].sets) {
          ex = i;
          break;
        }
        ex = i;
      }
    }
    target = await s.targetFor(item);
    last = await s.repo.lastTime(item.exerciseId, notSession: s.session!.id);
    _exNote = await s.repo.exNote(item.exerciseId);
    // the lift's finished history: read again only for another lift, a history edit or another
    // max formula, not after every set (wave 3 B; a set of this workout is not in it until Finish)
    final hk = '${item.exerciseId}|${s.historyVersion}|$e1rmFormula';
    if (hk != _histKey) await _readHistory(hk);
    _type = _defaultType();
    final m = counted;
    final ps = item.perSet;
    final fill = s.fillsFor(liftKey(item))[m.length];
    if (fill != null) {
      kg = fill.$1;
      reps = fill.$2;
    } else if (ps != null && m.length < ps.length) {
      // programs: each set has its own target; a set with no weight yet keeps the last one
      kg = target?.perSet?[m.length] ?? (m.isNotEmpty ? m.last.kg : (target?.kg ?? 0));
      reps = ps[m.length].reps;
    } else if (target?.perSet != null && m.length < target!.perSet!.length && target!.perSet![m.length] != null) {
      // the method gives each set its own weight (pyramids, top set + back-offs)
      kg = target!.perSet![m.length]!;
      reps = m.isNotEmpty ? m.last.reps : (target?.reps ?? item.repLow);
    } else if (m.isNotEmpty) {
      kg = m.last.kg;
      reps = m.last.reps;
    } else {
      kg = target?.kg ?? 0;
      reps = target?.reps ?? item.repLow;
    }
    if (e.cardio) {
      // cardio (C17): this workout's last set, else last time's, else the plan's minutes
      final prev = m.isNotEmpty ? m.last : last.lastOrNull;
      kg = 0;
      reps = prev == null ? item.repLow : (cardioSecs(prev) / 60).round().clamp(1, 600);
      _cDist = prev?.meters == null ? 0 : (toDist(prev!.meters!, s.unit) * 100).round() / 100;
      _cLevel = prev?.level == null ? 0 : levelShown(prev!.level!, e, s.unit);
    }
    loaded = true;
    final gnext = item.group == null ? null : roundStart(day.items, ex, {for (final x in day.items) x.exerciseId: _countedFor(x)});
    s.restNext = gnext != null ? (s.lib.byId(day.items[gnext].exerciseId)?.name ?? '') : counted.length < item.sets ? e.name : (ex + 1 < day.items.length ? s.lib.byId(day.items[ex + 1].exerciseId)?.name ?? '' : '');
    if (mounted) setState(() {});
  }

  /// The reps of the set coming up (programs: that set's own).
  int get _setReps {
    final ps = item.perSet;
    return ps != null && counted.length < ps.length ? ps[counted.length].reps : item.repLow;
  }

  /// The 'Today's weight' card: before the first set of a lift that has a weight worked out.
  bool get _askCard => s.settings.askWeight && !_askDone && !e.bodyweight && counted.isEmpty && target?.kg != null && s.fillsFor(liftKey(item)).isEmpty;

  /// #4: the card by the Done button, in thumb reach (Settings → Workout, on by default).
  bool get _weightLow => s.settings.weightLow;

  /// #4: the card's weight for the first set (a method's own first-set weight when it has one).
  double get _cardKg {
    final ps = target!.perSet;
    return ps != null && ps.isNotEmpty && ps.first != null ? ps.first! : target!.kg!;
  }

  /// #4 at the bottom: the weight, the sets and the plates in two short lines, and Change.
  /// Done set right under it uses the weight and logs the set ("Use" is not needed there).
  Widget _weightCardLow() {
    final t = target!;
    final ps = t.perSet;
    final first = _cardKg;
    final w = '${fmtWeight(first, _u)} ${unitLabel(_u)}';
    final sets = ps != null && ps.length > 1 && ps.any((x) => x != t.kg)
        ? 'Sets: ${ps.map((x) => x == null ? '?' : fmtWeight(x, _u)).join(', ')}'
        : '${item.sets} × ${t.reps}${repsSuffix(e)}';
    final pl = _platesAt(first);
    final why = t.why ?? t.reason;
    return Container(
      key: const Key('weightCard'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(color: C.navy, borderRadius: BorderRadius.circular(12)),
      child: Row(textDirection: thumbRow, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text.rich(TextSpan(children: [
              TextSpan(text: "Today's weight  ", style: TextStyle(fontSize: 13, color: C.dim)),
              TextSpan(text: w, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: C.gold)),
              TextSpan(text: '  $sets', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
            ])),
            if (pl != null)
              Padding(
                key: const Key('weightCardPlates'),
                padding: EdgeInsets.zero,
                child: Text(
                  'Per side: ${platesText(pl.$1)}${(pl.$2 - first).abs() > 0.05 ? '  (closest you can load: ${fmtWeight(pl.$2, _u)})' : ''}',
                  style: TextStyle(fontSize: 13, color: C.teal),
                ),
              ),
            if (why != null) Text(why, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: C.dim, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: 6),
        SizedBox(
          height: 48,
          child: OutlinedButton(
            key: const Key('changeWeight'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 12)),
            onPressed: () {
              setState(() => s.markAsked(liftKey(item)));
              _pickWeight();
            },
            child: const Text('Change'),
          ),
        ),
      ]),
    );
  }

  Widget _weightCard() {
    final t = target!;
    final ps = t.perSet;
    final w = '${fmtWeight(t.kg!, _u)} ${unitLabel(_u)}';
    final sets = ps != null && ps.length > 1 && ps.any((x) => x != t.kg)
        ? 'Sets: ${ps.map((x) => x == null ? '?' : fmtWeight(x, _u)).join(', ')} ${unitLabel(_u)}'
        : '${item.sets} × ${t.reps}${repsSuffix(e)}';
    final why = t.why ?? t.reason;
    // #10: the plates for the first set, so one look before lifting is enough
    final first = ps != null && ps.isNotEmpty && ps.first != null ? ps.first! : t.kg!;
    final pl = _platesAt(first);
    return Container(
      key: const Key('weightCard'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: C.navy, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text("Today's weight", style: TextStyle(fontSize: 13, color: C.dim)),
        Text(w, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: C.gold)),
        Text(sets, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        if (pl != null)
          Padding(
            key: const Key('weightCardPlates'),
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              Icon(Icons.album_outlined, size: 18, color: C.teal),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Per side: ${platesText(pl.$1)}${(pl.$2 - first).abs() > 0.05 ? '  (closest you can load: ${fmtWeight(pl.$2, _u)})' : ''}',
                  style: TextStyle(fontSize: 14, color: C.teal),
                ),
              ),
            ]),
          ),
        if (last.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Dim(_lastText(), size: 13)),
        if (why != null) Padding(padding: const EdgeInsets.only(top: 2), child: Dim(why, size: 13)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton(
            key: const Key('useWeight'),
            onPressed: () => setState(() {
              s.markAsked(liftKey(item));
              kg = ps != null && ps.isNotEmpty && ps.first != null ? ps.first! : t.kg!;
            }),
            child: Text('Use $w'),
          ),
          OutlinedButton(
            key: const Key('changeWeight'),
            onPressed: () {
              setState(() => s.markAsked(liftKey(item)));
              _pickWeight();
            },
            child: const Text('Change'),
          ),
        ]),
      ]),
    );
  }

  /// First time doing a lift (no target, no history): the weight is picked on the screen, no pop-up.
  bool get _firstTimeLift => mine.isEmpty && target?.kg == null && last.isEmpty && !e.bodyweight;

  /// Quick jumps for the weight, in the lift's unit; a lift with its own step (a 4.5 kg stack)
  /// jumps by whole steps, so every jump lands on a weight the stack has (wave 3 A).
  List<double> get _jumps {
    final own = exerciseSteps[e.id];
    if (own != null && own > 0) return [for (final n in const [-1, 1, 2, 4]) n * toUnit(own, _u)];
    return _u == Unit.lb ? const [-10, 10, 25, 45] : const [-5, 5, 10, 20];
  }

  void _jump(double d) => setState(() => kg = roundEx((kg + fromUnit(d, _u)).clamp(0, 2000).toDouble(), e, _u));

  void _go(int i) {
    if (i < 0 || i >= day.items.length) return;
    if (i != ex) _dropOffered = false; // an offered drop set belongs to the lift left behind (0.9.9 bug 1)
    ex = i;
    _load().then((_) {
      final left = s.restLeft;
      if (mounted && (left == null || left == Duration.zero)) s.cue(_nextCue());
    });
  }

  double get _step => stepOfEx(e, s.unit);

  /// This lift goes up "By feel": it needs the effort taps, whatever the chips switch says
  /// (without them it quietly ran the Steady way, 0.9.9 bug 13).
  bool get _byFeel => !e.bodyweight && methodFor(e.id) == 'by_feel' && ruleFor(s.plan?.program, item) == null;

  /// Wave 2 B9: right after the top set of a "Top set at RPE 8" lift the effort chips show, so the
  /// back-offs can follow how hard it really was (whatever the chips switch says).
  bool get _topSetFeel => !e.bodyweight && !e.assisted && methodFor(e.id) == 'top_rpe' && ruleFor(s.plan?.program, item) == null && item.evenSets && counted.length == 1;

  /// The weight shown on a set row not done yet (programs: that set's own weight).
  String _plannedKg(int i) {
    final f = s.fillsFor(liftKey(item))[i];
    if (f != null) return e.bodyweight && f.$1 == 0 ? '–' : '${fmtWeight(f.$1, _u)} ${unitLabel(_u)}';
    final ps = target?.perSet;
    if (ps == null || i >= ps.length) return target?.kg == null ? '–' : '${fmtWeight(target!.kg!, _u)} ${unitLabel(_u)}';
    final w = ps[i];
    return w == null ? '–' : '${fmtWeight(w, _u)} ${unitLabel(_u)}';
  }

  String _plannedReps(int i) {
    if (e.cardio) return '$reps min'; // C17
    final f = s.fillsFor(liftKey(item))[i];
    if (f != null) return '${f.$2} ${e.timed ? 's' : 'reps'}';
    final ps = item.perSet;
    if (ps != null && i < ps.length) return '${ps[i].reps}${ps[i].amrap ? '+' : ''} ${e.timed ? 's' : 'reps'}';
    return '$reps ${e.timed ? 's' : 'reps'}';
  }

  bool _saving = false;
  bool _lastWasWarmup = false;
  DateTime? _tenFor; // the rest whose 10-second buzz has gone
  bool _dropOffered = false;

  // ---------- wave 2, group H: effort targets (B7), the next set up or down (B8), back-offs (B9) ----------

  String? _nudgeSet; // the set whose result moved the sets after it
  double _nudgeBase = 0; // B8: the next set's weight before the nudge
  List<int> _nudgeFills = const []; // the set rows it filled (Undo takes them back)

  /// B7: reps left in the tank set [i] of [it] aims for: its own target in the plan, else this
  /// week of the block (Settings → Progression); null = none.
  double? _leftTarget(PlanItem it, int i) {
    final ps = it.perSet;
    return (ps != null && i < ps.length ? ps[i].leftTarget : null) ?? s.blockLeft;
  }

  /// B7: "Aim: stop with 2 reps left in the tank" for the set coming up, or null.
  String? get _aimLine {
    if (e.timed || _type != SetType.work) return null;
    final n = counted.length;
    if (n >= item.sets) return null;
    final t = _leftTarget(item, n);
    return t == null ? null : 'Aim: stop with ${leftWords(t)}';
  }

  /// B9: after the top set of a "Top set at RPE 8" lift, the back-off sets get their weight from
  /// how it went (its reps, and [left] reps left when an effort was tapped). The line for the snack
  /// bar, or null when it does not apply.
  String? _fillBackoffs(SetLog top, PlanItem it, Exercise ex, {double? left}) {
    if (ex.bodyweight || ex.assisted || ex.timed || !it.evenSets || methodFor(ex.id) != 'top_rpe' || ruleFor(s.plan?.program, it) != null) return null;
    final key = liftKey(it);
    final done = sets.where((x) => x.key == key && x.counts).toList();
    if (done.isEmpty || done.first.id != top.id || done.length >= it.sets) return null; // only the first set is the top set
    final u = s.unitFor(ex.id);
    final bk = roundEx(backoffKg(top, it.repLow, left: left), ex, u);
    if (bk <= 0) return null;
    final idx = [for (var i = done.length; i < it.sets; i++) i];
    s.setFills(key, {...s.fillsFor(key), for (final i in idx) i: (bk, it.repLow)});
    _nudgeSet = top.id;
    _nudgeFills = idx;
    if (liftKey(item) == key) {
      kg = bk;
      reps = it.repLow;
    }
    return 'Back-off sets: ${fmtWeight(bk, u)} ${unitLabel(u)}, from how the top set went';
  }

  /// B8 (Settings → Progression, off by default): set [x] (number [i] of [it], from 0) moves the
  /// next set one step up or down; [left]: reps left in the tank when an effort was tapped. A
  /// second call for the same set (an effort tap after the reps) replaces the first. Sets the plan
  /// or the way weighs itself (% of a max, pyramids, back-offs) and sets filled by hand stay.
  String? _nudge(SetLog x, PlanItem it, Exercise ex, int i, {double? left}) {
    if (!s.settings.setNudge || ex.bodyweight || ex.timed || !x.counts) return null;
    final key = liftKey(it);
    if (liftKey(item) != key) return null;
    final n = counted.length;
    if (n >= it.sets || n != i + 1) return null; // only the set right after this one
    if ((it.perSet ?? const <SetSpec>[]).any((p) => p.pct != null) || target?.perSet != null) return null;
    final again = _nudgeSet == x.id && _nudgeFills.length == 1 && _nudgeFills.first == n;
    if (s.fillsFor(key)[n] != null && !again) return null;
    final base = again ? _nudgeBase : kg;
    final sp = it.specs;
    final spec = i < sp.length ? sp[i] : sp.last;
    final top = spec.hi ?? spec.reps;
    final d = nextSetNudge(reps: x.reps, lo: spec.reps, hi: top, left: left, target: _leftTarget(it, i));
    final f = {...s.fillsFor(key)};
    if (d == 0) {
      if (again) {
        f.remove(n);
        s.setFills(key, f);
        kg = base;
        _nudgeFills = const [];
      }
      return null;
    }
    final step = stepOfEx(ex, s.unit) * d * (ex.assisted ? -1 : 1);
    final w = roundEx((base + step).clamp(0, 2000).toDouble(), ex, s.unitFor(ex.id));
    if ((w - base).abs() < 0.01) return null;
    f[n] = (w, reps);
    s.setFills(key, f);
    kg = w;
    _nudgeSet = x.id;
    _nudgeBase = base;
    _nudgeFills = [n];
    final why = d > 0 ? (x.reps > top ? 'that went past $top reps' : 'that felt easier than planned') : 'that was harder than planned';
    if (ex.assisted) return 'Next set: one step ${d > 0 ? 'less' : 'more'} assistance, $why.';
    return 'Next set one step ${d > 0 ? 'heavier' : 'lighter'}: $why.';
  }

  /// A weighted lift with no weight yet (first time, no history): Done asks for one first (P1-8).
  bool get _needsWeight => !e.bodyweight && kg <= 0 && _type != SetType.warmup;

  Future<void> _done() async {
    if (_saving) return; // a quick double tap logs one set, not two
    if (_needsWeight) {
      // "Pick weight" only picks it: the set is logged by the next tap on Done set, after
      // a look at the plates (it used to log the set straight away, bug 4)
      await _pickWeight();
      return;
    }
    _saving = true;
    if (_pause.paused) await _setPaused(false); // A3: a set logged means the workout goes on
    // #4: Done set with the weight card up = that weight is used (it is the one on the stepper)
    if (_askCard) s.markAsked(liftKey(item));
    setState(() {});
    try {
      s.buzz();
      final it = item, ex = e;
      final type = _type;
      final wasDrop = _dropOffered;
      final before = counted.length;
      final prevAt = sets.isEmpty ? null : sets.map((x) => x.at).whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
      final rest = prevAt == null ? null : DateTime.now().difference(prevAt).inSeconds;
      final logged = ex.cardio
          ? await s.repo.logSet(s.session!.id, it.exerciseId, 0, reps, type: type, rest: rest, slot: liftKey(it), secs: reps * 60, meters: _cDist > 0 ? fromDist(_cDist, s.unit) : null, level: _cLevel > 0 ? levelStored(_cLevel, ex, s.unit) : null)
          : await s.repo.logSet(s.session!.id, it.exerciseId, kg, reps, type: type, rest: rest, slot: liftKey(it));
      _lastSetId = logged.id;
      s.pushUndo(logged.id, liftKey(it)); // wave 3 C: Undo is kept with the workout
      final wasBest = _bestE1rm, wasKg = _bestKg;
      await _load();
      // wave 2 B9 / B8: the back-off sets from the top set, or the next set one step up
      final moved = type == SetType.warmup || type == SetType.drop ? null : (_fillBackoffs(logged, it, ex) ?? _nudge(logged, it, ex, before));
      // wave 3 C (UX 2): a set with a reps-left aim, or the top set of a "Top set at RPE 8" lift
      _askLeft = type == SetType.work && !ex.cardio && !ex.timed && (_leftTarget(it, before) != null || (liftKey(item) == liftKey(it) && _topSetFeel));
      _askLeftKey = liftKey(it);
      _left = null;
      _catchUp = null; // the last lift's question goes once the next set is logged
      if (mounted) _afterSet(logged, ex, it, wasBest, wasKg, type, extra: moved);
      // #15: TalkBack hears what was saved ("Set 2 logged: 80 kg, 8 reps")
      final said = ex.bodyweight && logged.kg <= 0 ? '' : '${fmtWeight(logged.kg, s.unitFor(ex.id))} ${unitLabel(s.unitFor(ex.id))}, ';
      final counts = type != SetType.warmup && type != SetType.drop;
      _announce(ex.cardio
          ? '${ex.name} logged: ${cardioSetText(logged, ex, s.unit)}'
          : '${counts ? 'Set ${before + 1}' : setTypeLabel[type]!} logged: $said${logged.reps} ${ex.timed ? 'seconds' : 'reps'}');
      final exerciseDone = type != SetType.warmup && type != SetType.drop && before + 1 == it.sets;
      final allDone = day.items.every((x) => _countedFor(x) >= x.sets);
      if (exerciseDone && !ex.cardio && await s.catchUpDue(it)) _catchUp = (liftKey(it), ex.name);
      // a drop set right after the planned last set: lighter weight, go again with no rest
      if (exerciseDone && it.style == 'drop') {
        _type = SetType.drop;
        kg = roundEx(kg * 0.8, ex, _u);
        _dropOffered = true;
      }
      s.sounds.play(allDone ? Reward.workout : (exerciseDone ? Reward.exercise : Reward.set));
      if (allDone) s.cue(workoutDoneCue);
      _beeped = false;
      _setAt = DateTime.now();
      _lastWasWarmup = type == SetType.warmup;
      _lastReps = reps;
      _lastWasFinal = exerciseDone;
      _effort = null;
      // superset: on to the partner with a short break; the full rest after the round
      final doneMap = {for (final x in day.items) x.exerciseId: _countedFor(x)};
      final cur = day.items.indexWhere((x) => liftKey(x) == liftKey(it));
      final partner = (type == SetType.warmup || cur < 0 || _dropOffered) ? null : nextInRound(day.items, cur, doneMap);
      final again = (partner == null && cur >= 0 && type != SetType.warmup && !_dropOffered) ? roundStart(day.items, cur, doneMap) : null;
      if (partner != null) {
        s.startRest(const Duration(seconds: 15));
        _go(partner);
      } else if (again != null && again != cur) {
        s.startRest(Duration(seconds: _restFor(ex, it, reps, false, null)));
        _go(again);
      } else if (allDone && !_dropOffered) {
        s.stopRest();
      } else if (_dropOffered && type != SetType.drop) {
        s.stopRest(); // drop set: straight on
      } else {
        if (type == SetType.drop) _dropOffered = false;
        s.startRest(Duration(seconds: type == SetType.warmup ? 60 : _restFor(ex, it, reps, exerciseDone, null)));
      }
      // this exercise is finished (its drop set too): on to the next one that isn't, while the rest runs
      final finishedHere = it.group == null && ((exerciseDone && it.style != 'drop') || (type == SetType.drop && wasDrop));
      if (finishedHere && !allDone && cur >= 0) {
        final n = day.items.length;
        for (var k = 1; k < n; k++) {
          final j = (cur + k) % n;
          if (_countedFor(day.items[j]) < day.items[j].sets) {
            _go(j);
            break;
          }
        }
      }
    } finally {
      _saving = false;
      if (mounted) setState(() {});
    }
  }

  /// Undo bar, a gold flash for a new record, and what happens next time after the last set.
  void _afterSet(SetLog x, Exercise exr, PlanItem it, double wasBest, double wasKg, SetType type, {String? extra}) {
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    String? msg;
    final counts = type != SetType.warmup && type != SetType.drop;
    final simple = s.settings.simple;
    if (exr.cardio) {
      // cardio (C17): no weights to talk about, just what was saved
      m.showSnackBar(SnackBar(content: Text('${exr.name}: ${cardioSetText(x, exr, s.unit)}'), duration: const Duration(seconds: 2)));
      return;
    }
    if (counts && !exr.bodyweight && !exr.assisted && wasBest > 0 && e1rm(x.kg, x.reps) > wasBest + 0.05) { // assisted: more help is not a record
      // research 2 #5: Simple mode says it in plain words, not "est. 1RM"
      msg = !simple
          ? '🏆 New record: est. 1RM ${fmtWeight(e1rm(x.kg, x.reps), _u)} ${unitLabel(_u)}'
          : x.kg > wasKg + 0.05
              ? '🏆 Heaviest yet: ${fmtWeight(x.kg, _u)} ${unitLabel(_u)}'
              : '🏆 Best set yet: ${fmtWeight(x.kg, _u)} ${unitLabel(_u)} × ${x.reps}';
      s.sounds.play(Reward.exercise);
    } else if (counts && !exr.bodyweight && !exr.assisted && wasKg > 0 && x.kg > wasKg + 0.05) {
      msg = '🏆 Heaviest yet: ${fmtWeight(x.kg, _u)} ${unitLabel(_u)}';
    }
    final done = counted.length >= it.sets && counts;
    if (msg == null && done && ruleFor(s.plan?.program, it) == null) {
      final c = counted;
      if (methodFor(exr.id) == 'keep') {
        msg = 'Keep my weights is on: the weight stays where you put it.';
      } else if (c.every((y) => y.reps >= it.repHigh)) {
        msg = 'All sets at the top of the range: next time the weight goes up.';
      } else if (c.any((y) => y.reps < it.repLow)) {
        msg = 'Some sets short: same weight next time.';
      } else {
        msg = 'In range: next time aim for one more rep.';
      }
    }
    if (extra != null) msg = msg == null ? extra : '$msg\n$extra'; // wave 2 B8/B9: the next sets moved
    // a plain set shows nothing (Undo sits in the bottom bar); only records and "next time" get a short line
    if (msg == null) return;
    m.showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
  }

  /// Research 2 #4: one Easy / Good / Hard for a lift just finished in its first workouts. Easy
  /// makes a bigger jump next time, Hard no jump; the card can be closed without an answer.
  Widget _catchUpCard() {
    final (key, name) = _catchUp!;
    void answer(String a) {
      s.answerCatchUp(key, a).ignore();
      setState(() => _catchUp = null);
      toast(context, switch (a) { 'easy' => 'Noted: a bigger jump next time.', 'hard' => 'Noted: no jump next time.', _ => 'Noted.' });
    }

    return Container(
      key: const Key('catchUpCard'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(color: C.navy, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text('How did $name feel?', style: const TextStyle(fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Not now', icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => _catchUp = null)),
        ]),
        const Dim('Your first workouts with it: the app is still finding your weight. Easy = a bigger jump next time.', size: 12),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 6, children: [
          for (final (a, l) in const [('easy', 'Easy'), ('good', 'Good'), ('hard', 'Hard')])
            OutlinedButton(key: Key('catchUp-$a'), style: OutlinedButton.styleFrom(minimumSize: const Size(72, 48)), onPressed: () => answer(a), child: Text(l)),
        ]),
      ]),
    );
  }

  /// Undo the last logged set (the button in the bottom bar).
  /// A set deleted some other way is no longer the one Undo takes back (0.9.9 bug 5).
  void _forget(String id) {
    s.dropUndo(id);
    if (_lastSetId == id) _lastSetId = null;
  }

  /// Wave 3 C (UX 7): Undo takes back the newest set logged in this workout, then the one before
  /// (kept by AppState, so it still works after leaving this screen and coming back).
  Future<void> _undo() async {
    final u = s.lastUndo;
    if (u == null) return;
    final (id, key) = u;
    HapticFeedback.selectionClick();
    await s.repo.deleteSet(id);
    s.dropUndo(id);
    if (_nudgeSet == id) {
      // wave 2 B8/B9: the rows this set filled go back to how they were
      s.setFills(key, {for (final en in s.fillsFor(key).entries) if (!_nudgeFills.contains(en.key)) en.key: en.value});
      _nudgeSet = null;
      _nudgeFills = const [];
    }
    if (_lastSetId == id) _lastSetId = null;
    _askLeft = false;
    _dropOffered = false;
    s.stopRest();
    final at = day.items.indexWhere((x) => liftKey(x) == key);
    if (at >= 0) ex = at;
    await _load();
  }

  /// "Same as last time": every set not done yet gets last time's weight and reps, set by set
  /// (a heavy top set and lighter ones after stay that way). Nothing is logged; Done still logs each.
  void _sameAsLast() {
    final lt = [for (final x in last) if (x.counts) x];
    final from = counted.length;
    final to = item.sets < lt.length ? item.sets : lt.length;
    if (from >= to) return;
    s.setFills(liftKey(item), {...s.fillsFor(liftKey(item)), for (var i = from; i < to; i++) i: (lt[i].kg, lt[i].reps)});
    setState(() {
      kg = lt[from].kg;
      reps = lt[from].reps;
    });
    s.buzz(25);
    toast(context, lt.length > item.sets ? 'Filled from last time. Last time had ${lt.length} sets: "Add a set" for more.' : 'Every set filled from last time.');
  }

  /// "Set 3 of 4, 80 kilos, 8 reps" for the set coming up (with the exercise's name when it is a
  /// new one), or "Workout done".
  String _nextCue() {
    if (day.items.every((x) => _countedFor(x) >= x.sets)) return workoutDoneCue;
    final m = counted;
    if (m.length >= item.sets) return '';
    final w = kg > 0 && !e.bodyweight ? spokenWeight(fmtWeight(kg, _u), _u) : null;
    return setCue(name: m.isEmpty ? e.name : null, setNo: m.length + 1, sets: item.sets, weight: w, reps: '$reps', timed: e.timed);
  }

  /// Log the rest of this exercise's planned sets with the numbers on screen.
  Future<void> _fillRest() async {
    final left = item.sets - counted.length;
    if (left <= 0) return;
    if (!await confirm(context, 'Fill $left set${left == 1 ? '' : 's'}?', 'Logs $left × ${fmtWeight(kg, _u)} ${unitLabel(_u)} × $reps for ${e.name}.', yes: 'Fill')) return;
    final key = liftKey(item);
    final ids = <String>[];
    for (var i = 0; i < left; i++) {
      final l = await s.repo.logSet(s.session!.id, item.exerciseId, kg, reps, slot: key);
      ids.add(l.id);
      s.pushUndo(l.id, key); // wave 3 C (UX 21): the bottom Undo takes them back one by one too
    }
    s.stopRest();
    await _load();
    if (!mounted) return;
    // wave 3 C (UX 21): one Undo for all of them
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Logged $left set${left == 1 ? '' : 's'}'),
        action: SnackBarAction(label: 'Undo', onPressed: () async {
          for (final id in ids) {
            await s.repo.deleteSet(id);
            _forget(id);
          }
          if (mounted) await _load();
        }),
      ));
  }

  static const _dragBase = 10000000; // the overview's answer for a drag: -(base + from * 1000 + to)

  /// Every exercise of the workout with its progress; tap one to go there.
  Future<void> _overview() async {
    final i = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Padding(padding: EdgeInsets.all(4), child: Text('This workout', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          if (day.items.length > 1) const Padding(padding: EdgeInsets.fromLTRB(4, 0, 4, 4), child: Dim('Drag a handle to change the order (a machine is busy?).', size: 12)),
          Flexible(
            child: ReorderableListView(
            shrinkWrap: true,
            buildDefaultDragHandles: false,
            // a drag: the sheet closes with the move and opens again in the new order
            onReorderItem: (a, b) => Navigator.pop(c, -(_dragBase + a * 1000 + b)),
            children: [
          for (var k = 0; k < day.items.length; k++)
            ListTile(
              key: ValueKey('ov-${liftKey(day.items[k])}-$k'),
              selected: k == ex,
              leading: Row(mainAxisSize: MainAxisSize.min, children: [
                ReorderableDragStartListener(index: k, child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle, color: C.dim, semanticLabel: 'Drag to move'))),
                Text('${k + 1}', style: const TextStyle(fontWeight: FontWeight.w700)),
              ]),
              title: Text(s.lib.byId(day.items[k].exerciseId)?.name ?? day.items[k].exerciseId),
              subtitle: Dim('${_countedFor(day.items[k])} of ${day.items[k].sets} sets', size: 12),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (_countedFor(day.items[k]) >= day.items[k].sets) Icon(Icons.check, color: C.green),
                IconButton(tooltip: 'Move up', icon: const Icon(Icons.arrow_upward, size: 20), onPressed: k == 0 ? null : () => Navigator.pop(c, -1000 - k)),
                IconButton(tooltip: 'Move down', icon: const Icon(Icons.arrow_downward, size: 20), onPressed: k == day.items.length - 1 ? null : () => Navigator.pop(c, -2000 - k)),
                IconButton(
                  tooltip: 'Take out for today',
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                  onPressed: day.items.length < 2 || _countedFor(day.items[k]) > 0 ? null : () => Navigator.pop(c, -3000 - k),
                ),
              ]),
              onTap: () => Navigator.pop(c, k),
            ),
            ]),
          ),
        ]),
        ),
      ),
    );
    if (i == null) return;
    if (i >= 0) return _go(i);
    final l = [...day.items];
    final cur = day.items[ex].exerciseId;
    if (-i >= _dragBase) {
      final from = (-i - _dragBase) ~/ 1000, to = (-i - _dragBase) % 1000;
      if (from < l.length) { final x = l.removeAt(from); l.insert(to.clamp(0, l.length), x); }
    }
    final k = (-i) % 1000, op = -i >= _dragBase ? 0 : (-i) ~/ 1000;
    if (op == 1 && k > 0) l.insert(k - 1, l.removeAt(k));
    if (op == 2 && k < l.length - 1) l.insert(k + 1, l.removeAt(k));
    if (op == 3) l.removeAt(k);
    await s.setToday(day.copyWith(items: l));
    ex = l.indexWhere((x) => x.exerciseId == cur).clamp(0, l.length - 1);
    await _load();
    if (mounted) _overview();
  }

  /// Every past workout of this lift.
  Future<void> _liftHistory() async {
    final all = await s.repo.setsOf(item.exerciseId);
    if (!mounted) return;
    final by = <String, List<SetLog>>{};
    for (final x in all) {
      (by[x.sessionId] ??= []).add(x);
    }
    final rows = by.values.toList().reversed.toList();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .6,
        maxChildSize: .95,
        builder: (c2, sc) => ListView(controller: sc, padding: const EdgeInsets.all(16), children: [
          Text(e.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          Dim('${rows.length} workouts', size: 12),
          if (all.any((x) => x.type != SetType.work)) const Dim(setTypeKey, size: 12),
          const SizedBox(height: 8),
          if (rows.isEmpty) const Dim('Nothing yet.'),
          for (final l in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l.first.at == null ? '' : '${l.first.at!.year}-${l.first.at!.month.toString().padLeft(2, '0')}-${l.first.at!.day.toString().padLeft(2, '0')}', style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(l.map((x) => '${setTypeLetter[x.type]!.isEmpty ? '' : '${setTypeLetter[x.type]} '}${fmtWeight(x.kg, _u)}×${x.reps}').join(', '), style: TextStyle(color: C.dim)),
              ]),
            ),
        ]),
      ),
    );
  }

  Future<void> _typeReps() async {
    final c = TextEditingController(text: '$reps');
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.card,
        title: Text(e.timed ? 'Seconds' : 'Reps'),
        content: TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: c, keyboardType: TextInputType.number, autofocus: true),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK'))],
      ),
    );
    final n = int.tryParse(v ?? '');
    if (n != null && n >= 0 && n <= 999) setState(() => reps = n);
  }

  /// Swipe a logged set away to delete it (with Undo).
  Widget _swipe(SetLog? x, Widget child) {
    if (x == null) return child;
    return Dismissible(
      key: ValueKey('set-${x.id}'),
      direction: DismissDirection.endToStart,
      background: Container(alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: 16), color: C.card2, child: Icon(Icons.delete_outline, color: C.gold)),
      onDismissed: (_) async {
        await s.repo.deleteSet(x.id);
        _forget(x.id);
        await _load();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: const Text('Set deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () async {
            await s.repo.restoreSet(x);
            await _load();
          }),
        ));
      },
      child: child,
    );
  }

  DateTime? _holdStart;

  /// Timed exercises (planks, hangs, carries): Start, then Stop fills in the seconds.
  void _hold() {
    if (_holdStart == null) {
      HapticFeedback.mediumImpact();
      setState(() => _holdStart = DateTime.now());
    } else {
      final sec = DateTime.now().difference(_holdStart!).inSeconds;
      HapticFeedback.heavyImpact();
      setState(() {
        reps = sec;
        _holdStart = null;
      });
    }
  }

  /// A3: paused time is not workout time; the clock stands still while paused.
  PauseInfo _pause = PauseInfo.none;

  Duration get _elapsed {
    final n = DateTime.now();
    return activeLength(s.session!.started, n, _pause.upTo(n).inMilliseconds);
  }

  Future<void> _setPaused(bool on) async {
    final id = s.session?.id;
    if (id == null) return;
    final p = on ? await s.repo.pauseSession(id) : await s.repo.resumeSession(id);
    if (mounted) setState(() => _pause = p);
  }

  String get _clock {
    final d = _elapsed;
    return d.inHours > 0 ? '${d.inHours}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}' : '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  }

  /// A one-line form cue from the how-to (its last sentence).
  String get _cue {
    final parts = e.about.split(RegExp(r'(?<=[.!])\s+')).where((x) => x.trim().isNotEmpty).toList();
    return parts.length < 2 ? '' : parts.last.trim();
  }

  int _restFor(Exercise ex, PlanItem it, int done, bool last, Effort? ef) {
    if (it.ownRest) return it.restSec; // set on the exercise: it wins (0.9.9 bug 11)
    if (s.settings.rest != null) return s.settings.rest!;
    if (!s.settings.smartRest) return it.restSec;
    return smartRest(ex, it, done, lastSet: last, effort: ef);
  }

  /// "How was that set?" adjusts the rest that is already running. [repsLeft]: the reps-left row's
  /// tap (wave 3 C), saved as the set's RPE too (0 left = 10, 4+ left = 6).
  void _setEffort(Effort ef, {int? repsLeft}) {
    if (_setAt == null || _lastReps == null || _lastWasWarmup) return;
    final total = Duration(seconds: _restFor(e, item, _lastReps!, _lastWasFinal, ef));
    final left = total - DateTime.now().difference(_setAt!);
    setState(() {
      _effort = ef;
      _left = repsLeft;
    });
    if (_lastSetId != null) s.repo.updateSetInfo(_lastSetId!, effort: ef.index + 1, rpe: repsLeft == null ? null : 10.0 - repsLeft).ignore();
    if (ef == Effort.max && _lastReps! < item.repLow && !e.bodyweight && counted.length < item.sets) {
      kg = e.assisted ? kg + _step : (kg - _step).clamp(0, 2000);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.assisted ? 'All-out and short on reps: next set has one step more assistance.' : 'All-out and short on reps: next set is one step lighter.')));
    } else if (_lastSetId != null) {
      // wave 2 B9 / B8: the tap tells how much was left: the back-offs or the next set follow it
      final c = counted;
      final i = c.indexWhere((x) => x.id == _lastSetId);
      if (i >= 0) {
        final left = repsLeft?.toDouble() ?? leftOfEffort(ef.index + 1);
        final msg = _fillBackoffs(c[i], item, e, left: left) ?? _nudge(c[i], item, e, i, left: left);
        if (msg != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 2)));
      }
    }
    if (left.inSeconds <= 0) return _stopRest();
    _beeped = false;
    s.startRest(left);
  }

  /// Wave 3 C (UX 2): one tap for the reps left after a set with a target: 0 1 2 3 4+.
  void _setLeft(int n) => _setEffort(n <= 0 ? Effort.max : (n == 1 ? Effort.hard : (n == 2 ? Effort.good : Effort.easy)), repsLeft: n);

  /// The reps-left row shows: on (Settings → Workout), resting after that set, on its lift.
  bool get _leftRow {
    final l = s.restLeft;
    return s.settings.repsLeftRow && _askLeft && l != null && l > Duration.zero && _setAt != null && !_lastWasWarmup && _askLeftKey == liftKey(item);
  }

  Widget _leftRowBar() => Padding(
        key: const Key('repsLeftRow'),
        padding: const EdgeInsets.only(top: 4, bottom: 2),
        child: Row(textDirection: thumbRow, children: [
          const Padding(padding: EdgeInsets.only(right: 6), child: Text('Reps left', style: TextStyle(fontWeight: FontWeight.w600))),
          for (var n = 0; n <= 4; n++) ...[
            Expanded(
              child: SizedBox(
                height: 48,
                child: _left == n
                    ? FilledButton(key: Key('repsLeft-$n'), style: FilledButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(40, 48)), onPressed: () => _setLeft(n), child: Text(n == 4 ? '4+' : '$n'))
                    : OutlinedButton(key: Key('repsLeft-$n'), style: OutlinedButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(40, 48)), onPressed: () => _setLeft(n), child: Text(n == 4 ? '4+' : '$n')),
              ),
            ),
            if (n < 4) const SizedBox(width: 4),
          ],
        ]),
      );

  String _guide() {
    final m = counted;
    final left = s.restLeft;
    final allDone = day.items.every((x) => _countedFor(x) >= x.sets);
    final exDone = m.length >= item.sets;
    final next = ex + 1 < day.items.length ? s.lib.byId(day.items[ex + 1].exerciseId)?.name : null;
    final ps = item.perSet;
    final reps = ps != null && m.length < ps.length
        ? '${ps[m.length].reps}${ps[m.length].amrap ? '+' : ''}'
        : (item.repLow == item.repHigh ? '${item.repLow}' : '${item.repLow}-${item.repHigh}');
    final w = kg > 0 && !e.bodyweight ? '${fmtWeight(kg, _u)} ${unitLabel(_u)}' : null;
    return guideLine(
      name: e.name,
      setNo: m.length + 1,
      sets: item.sets,
      weight: w,
      reps: e.cardio ? '$reps min' : (e.timed ? '$reps s' : reps),
      resting: left != null && left > Duration.zero,
      restOver: left != null && left == Duration.zero,
      exerciseDone: exDone,
      nextName: next,
      workoutDone: allDone,
      firstOfWorkout: sets.isEmpty,
      warmupShown: sets.isEmpty && s.warmupsOn,
    );
  }

  void _addRest(int sec) {
    final left = s.restLeft;
    if (left == null) return;
    final n = left + Duration(seconds: sec);
    if (n.inSeconds <= 0) return _stopRest();
    _beeped = false;
    s.startRest(n);
  }

  void _stopRest() => s.stopRest();

  Future<void> _editSet(SetLog x) async {
    if (e.cardio) {
      if (await editCardioSet(context, s, x, e) != null) await _load(); // C17: minutes, distance, level (swipe deletes)
      return;
    }
    var k = x.kg, r = x.reps;
    var type = x.type;
    var rpe = x.rpe;
    var side = x.side;
    final note = TextEditingController(text: x.note);
    final res = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true, // scrolls on small phones and above the keyboard
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Expanded(child: Text('Change this set', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
                TextButton.icon(onPressed: () => Navigator.pop(c, 'hurt'), icon: const Icon(Icons.healing, size: 18), label: const Text('That hurt')),
              ]),
              const SizedBox(height: 12),
              // wave 3 C (UX 6): tap a number to type it
              BigStepper(
                  value: fmtWeight(k, _u),
                  unit: unitLabel(_u),
                  onMinus: () => set(() => k = (k - _step).clamp(0, 2000)),
                  onPlus: () => set(() => k += _step),
                  onTapValue: () async {
                    final v = await typeWeight(c, k, _u);
                    if (v != null) set(() => k = v);
                  }),
              const SizedBox(height: 8),
              BigStepper(
                  value: '$r',
                  unit: 'reps',
                  onMinus: () => set(() => r = (r - 1).clamp(0, 500)),
                  onPlus: () => set(() => r++),
                  onTapValue: () async {
                    final v = await typeReps(c, r, title: e.timed ? 'Seconds' : 'Reps');
                    if (v != null) set(() => r = v);
                  }),
              const SizedBox(height: 10),
              if (!s.settings.simple) ...[
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final t in SetType.values)
                  ChoiceChip(label: Text(setTypeLabel[t]!), selected: type == t, showCheckmark: false, onSelected: (_) => set(() => type = t)),
              ]),
              const SizedBox(height: 8),
              // research 2 #11: in plain words; the saved value is still the RPE (10 = none left)
              const Text('Reps left in the tank'),
              const Dim('How many more you could have done. Saved as RPE: 0 left = 10, 1 left = 9, 2 left = 8.', size: 12),
              Wrap(spacing: 4, children: [
                for (final v in const [6.0, 7.0, 8.0, 9.0, 10.0])
                  ChoiceChip(
                      key: ValueKey('rpe-${v.toStringAsFixed(0)}'),
                      label: Text(v == 6 ? '4+' : (10 - v).toStringAsFixed(0)),
                      selected: rpe == v,
                      showCheckmark: false,
                      onSelected: (_) => set(() => rpe = rpe == v ? null : v)),
              ]),
              const SizedBox(height: 6),
              Wrap(spacing: 6, children: [
                for (final (v, l) in const [('', 'Both sides'), ('L', 'Left'), ('R', 'Right')])
                  ChoiceChip(label: Text(l), selected: side == v, showCheckmark: false, onSelected: (_) => set(() => side = v)),
              ]),
              ],
              TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: note, decoration: const InputDecoration(hintText: 'Note for this set (optional)')),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(c, 'delete'), child: const Text('Delete set'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save'))),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (res == 'save') {
      await s.repo.updateSet(x.id, k, r);
      await s.repo.updateSetInfo(x.id, type: type, rpe: rpe, clearRpe: rpe == null, side: side, note: note.text.trim());
    }
    if (res == 'delete') {
      await s.repo.deleteSet(x.id);
      _forget(x.id);
    }
    if (res == 'hurt') return _hurt(x);
    if (res != null) await _load();
    if (res == 'delete' && mounted) {
      // wave 3 C (UX 7): the same Undo as a swipe
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: const Text('Set deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () async {
            await s.repo.restoreSet(x);
            if (mounted) await _load();
          }),
        ));
    }
  }

  /// "That hurt" (F235): where, then swap it, stop it for today or carry on lighter. The next
  /// two workouts of it start lighter too.
  Future<void> _hurt(SetLog x) async {
    Joint? j = e.joints.length == 1 ? e.joints.first : null;
    var always = false;
    final what = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('That hurt: ${e.name}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const Dim('Where? (optional)', size: 12),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final k in [...e.joints, ...Joint.values.where((v) => !e.joints.contains(v))])
                  ChoiceChip(label: Text(jointLabel[k]!), selected: j == k, showCheckmark: false, onSelected: (v) => set(() => j = v ? k : null)),
              ]),
              if (j != null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: always,
                  onChanged: (v) => set(() => always = v ?? false),
                  title: Text('Go easy on my ${jointLabel[j]!.toLowerCase()} from now on'),
                  subtitle: const Dim('New plans and swaps leave out exercises that are hard on it.', size: 12),
                ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Dim('Pain is a sign to stop, not to push through. If it is sharp, swells, or is still there in a few days, get it checked.', size: 12),
              ),
              ListTile(leading: const Icon(Icons.swap_horiz), title: Text('Swap ${e.name} for today'), onTap: () => Navigator.pop(c, 'swap')),
              ListTile(leading: const Icon(Icons.stop_circle_outlined), title: const Text('Stop it for today'), subtitle: const Dim('The sets done so far count.', size: 12), onTap: () => Navigator.pop(c, 'stop')),
              if (!e.bodyweight) ListTile(leading: const Icon(Icons.south), title: Text(e.assisted ? 'Keep going with 20% more assistance' : 'Keep going 20% lighter'), onTap: () => Navigator.pop(c, 'lighter')), // P3-4
              ListTile(leading: const Icon(Icons.edit_note), title: const Text('Just note it'), onTap: () => Navigator.pop(c, 'note')),
              const Dim('Every choice notes it on the set, and the next two times you do it start 20% and then 10% lighter.', size: 12),
            ]),
          ),
        ),
      ),
    );
    if (what == null) return;
    await s.flagPain(e.id, j);
    if (always && j != null && s.profile != null) await s.saveProfile(s.profile!.copyWith(avoid: {...s.profile!.avoid, j!}));
    final tag = 'Hurt${j == null ? '' : ' (${jointLabel[j]!.toLowerCase()})'}';
    await s.repo.updateSetInfo(x.id, note: [if (x.note.isNotEmpty) x.note, tag].join(' · '));
    if (what == 'swap') return _swap();
    if (what == 'stop') {
      final l = [...day.items];
      l[ex] = item.copyWith(sets: _countedFor(item).clamp(1, 99));
      await s.setToday(day.copyWith(items: l));
    }
    await _load();
    if (what == 'lighter' && mounted && !e.bodyweight) setState(() => kg = e.assisted ? roundEx(kg > 0 ? kg * 1.2 : _step, e, _u) : roundEx(kg * 0.8, e, _u));
  }

  /// Tap the weight: a grid of nearby weights to pick with one tap; typing is the fallback.
  Future<void> _pickWeight() async {
    final st = _step;
    // no weight yet: a barbell starts at the empty bar, everything else at one step
    // A5: the lift's own bar (trap bar, EZ bar, your own), else the usual bar for a barbell
    final own = kg <= 0 ? s.barOf(e) : null;
    final bar = kg > 0 ? null : (own != null && own > 0 ? own : (e.equipment == Equipment.barbell ? fromUnit(_u == Unit.lb ? 45 : 20, _u) : null));
    final start = bar ?? ((kg - 12 * st) < st ? st : kg - 12 * st);
    final values = [for (var i = 0; i < 30; i++) roundEx(start + i * st, e, _u)];
    final v = await showModalBottomSheet<double>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(_firstTimeLift ? 'Pick a weight you can do for about ${repsWord(_setReps)}' : 'Weight', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            if (e.equipment == Equipment.dumbbell || e.equipment == Equipment.kettlebell) const Dim('Per dumbbell', size: 12),
            const SizedBox(height: 8),
            GridView.count(
              shrinkWrap: true,
              crossAxisCount: 5,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              childAspectRatio: 1.2, // #10: cells at least 48 dp tall (1.6 made them about 42)
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (final w in values)
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(padding: EdgeInsets.zero, backgroundColor: (w - kg).abs() < 0.01 ? C.teal : C.card2, foregroundColor: (w - kg).abs() < 0.01 ? C.onTeal : C.text),
                    onPressed: () => Navigator.pop(c, w),
                    child: Text(fmtWeight(w, _u), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(onPressed: () => Navigator.pop(c, -1.0), icon: const Icon(Icons.keyboard_outlined), label: const Text('Type a number')),
          ]),
        ),
      ),
    );
    if (v == null || !mounted) return;
    if (v < 0) return _typeWeight();
    setState(() => kg = v);
  }

  Future<void> _typeWeight() async {
    final c = TextEditingController(text: fmtWeight(kg, _u));
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.card,
        title: const Text('Weight'),
        content: TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: c, keyboardType: const TextInputType.numberWithOptions(decimal: true), autofocus: true, decoration: InputDecoration(suffixText: unitLabel(_u))),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('OK'))],
      ),
    );
    final n = double.tryParse((v ?? '').replaceAll(',', '.'));
    if (n != null && n >= 0) setState(() => kg = fromUnit(n, _u));
  }

  Future<void> _note() async {
    final which = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.push_pin_outlined), title: Text('Note for ${e.name}'), subtitle: const Dim('Shown every time you do it: seat height, grip, cues', size: 12), onTap: () => Navigator.pop(c, 'ex')),
          ListTile(leading: const Icon(Icons.notes), title: const Text('Note for this workout'), onTap: () => Navigator.pop(c, 'workout')),
        ]),
      ),
    );
    if (which == null || !mounted) return;
    if (which == 'ex') {
      final c = TextEditingController(text: _exNote);
      final v = await showDialog<String>(
        context: context,
        builder: (d) => AlertDialog(
          backgroundColor: C.card,
          title: Text(e.name),
          content: TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: c, maxLines: 3, autofocus: true, decoration: const InputDecoration(hintText: 'e.g. seat 4, pins at 6, wide grip')),
          actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save'))],
        ),
      );
      if (v != null) {
        await s.repo.setExNote(e.id, v);
        await _load();
      }
      return;
    }
    final c = TextEditingController(text: s.session!.note);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: C.card,
        title: const Text('Workout note'),
        content: TextField(enableIMEPersonalizedLearning: !keyboardHidden, controller: c, maxLines: 4, autofocus: true),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, c.text), child: const Text('Save'))],
      ),
    );
    if (v != null) {
      await s.repo.setSessionNote(s.session!.id, v);
      await s.reload();
    }
  }

  /// Takes planned set [i] (not done yet) out of this exercise, today only. On a program day the
  /// set's own target goes with it.
  Future<void> _removePlanned(int i) async {
    if (i < counted.length || item.sets <= 1) return;
    final before = day;
    final cur = ex;
    final ps = item.perSet;
    final l = [...day.items];
    l[ex] = ps == null || ps.isEmpty || i >= ps.length ? item.copyWith(sets: item.sets - 1) : item.copyWith(sets: item.sets - 1, perSet: [...ps]..removeAt(i));
    await s.setToday(day.copyWith(items: l));
    await _load();
    if (!mounted) return;
    // wave 3 C (UX 7): the × sits by "use 80×8", so a mis-tap gets an Undo
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text('Set removed: ${l[cur].sets} today.'),
        action: SnackBarAction(label: 'Undo', onPressed: () async {
          await s.setToday(before);
          ex = cur.clamp(0, before.items.length - 1);
          await _load();
        }),
      ));
  }

  /// One planned set fewer or more of this exercise, today only. A set already logged is never
  /// taken away here (swipe it away to delete it).
  Future<void> _changeSets(int by) async {
    final n = (item.sets + by).clamp(counted.length < 1 ? 1 : counted.length, 20);
    if (n == item.sets) return;
    final ps = item.perSet;
    final l = [...day.items];
    l[ex] = ps == null || ps.isEmpty ? item.copyWith(sets: n) : item.copyWith(sets: n, perSet: n > ps.length ? [...ps, for (var k = ps.length; k < n; k++) ps.last] : ps.sublist(0, n));
    await s.setToday(day.copyWith(items: l));
    await _load();
    if (mounted) toast(context, by > 0 ? 'One more set: ${l[ex].sets} today.' : 'One set fewer: ${l[ex].sets} today.');
  }

  Future<void> _addExercise() async {
    // today only, or the plan too (one helper with Today)
    if (await addTodayItem(context, s) == null) return;
    await _load();
    _go(day.items.length - 1);
  }

  Future<void> _swap() async {
    final r = await swapSheet(context, s, e, exclude: {for (final it in day.items) it.exerciseId});
    if (r == null) return;
    final ok = await s.swap(ex, r.$1, forever: r.$2);
    if (!ok && mounted) toast(context, 'Changed for today only: that exercise is not in your plan for this day.');
    await _load();
  }

  /// One step: the summary, stars, "bad day" and "keep today's changes" on one sheet.
  Future<void> _finish() async {
    final n = sets.length;
    final summary = n == 0 ? '' : await _summaryText();
    final next = n == 0 ? const <NextLine>[] : await s.previewNext();
    var showNext = false;
    final changed = _changedFromPlan();
    if (!mounted) return;
    var rating = 0;
    var excuse = false;
    var keep = false;
    final res = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Text(n == 0 ? 'Finish workout?' : 'Workout done', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                if (n > 0) Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.fitness_center, color: C.gold, size: 20)),
              ]),
              const SizedBox(height: 6),
              if (n == 0) const Dim('No sets logged, so nothing will be saved and today stays next in line.', size: 14),
              if (n > 0) ...[
                Text(summary),
                if (next.isNotEmpty) () {
                  // "Bad day": weights do not drop, so the lines that would go down stay the same;
                  // folded to one line so Save stays on screen (review 2, P2-5)
                  final l = [for (final x in next) if (!(excuse && x.change < 0)) x];
                  final shown = next.length == 1 ? l : (showNext ? l : const <NextLine>[]);
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Expanded(child: Text(next.length == 1 ? 'Next time' : 'Next time: ${nextSummary([...l, for (final x in next) if (excuse && x.change < 0) NextLine(x.text, 0)])}', style: const TextStyle(fontWeight: FontWeight.w600))),
                        if (next.length > 1) TextButton(onPressed: () => set(() => showNext = !showNext), child: Text(showNext ? 'Hide' : 'Show')),
                      ]),
                      for (final x in shown) Dim('• ${x.text}', size: 13),
                    ]),
                  );
                }(),
                if (s.settings.aiOn)
                  Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: () => Navigator.pop(c, 'finish_ai'), icon: const Icon(Icons.auto_awesome, size: 18), label: const Text('Save, then ask AI for a summary'))),
                const SizedBox(height: 6),
                const Text('How was it?'),
                Row(children: [
                  for (var i = 1; i <= 5; i++)
                    IconButton(tooltip: '$i of 5 stars', onPressed: () => set(() => rating = rating == i ? 0 : i), icon: Icon(i <= rating ? Icons.star : Icons.star_border, color: C.gold, size: 30)),
                ]),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: excuse,
                  onChanged: (v) => set(() => excuse = v ?? false),
                  title: const Text("Bad day: don't count missed reps"),
                  subtitle: const Dim('Weights stay where they were instead of dropping.', size: 12),
                ),
                if (changed)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: keep,
                    onChanged: (v) => set(() => keep = v ?? false),
                    title: const Text("Keep today's changes in my plan"),
                    subtitle: const Dim('Swaps, added or removed exercises become part of this day.', size: 12),
                  ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('Cool-down stretches'),
                  childrenPadding: const EdgeInsets.only(bottom: 8),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Dim('Hold each 20-30 s', size: 12),
                    for (final l in coolDown([for (final id in {for (final x in sets) x.exerciseId}) if (s.lib.byId(id) != null) s.lib.byId(id)!])) Dim('• $l', size: 13),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              SizedBox(height: 52, child: FilledButton(onPressed: () => Navigator.pop(c, 'finish'), child: Text(n == 0 ? 'Finish' : 'Save and finish'))),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: () => Navigator.pop(c), child: const Text('Keep going')),
              const SizedBox(height: 4),
              TextButton(onPressed: () => Navigator.pop(c, 'throw'), child: Text('Throw this workout away', style: TextStyle(color: C.gold))),
            ]),
          ),
        ),
      ),
    );
    if (res == 'throw') {
      if (!mounted) return;
      if (!await confirm(context, 'Throw it away?', 'All sets from this workout are deleted.', yes: 'Throw away')) return;
      await s.throwAwayWorkout();
    } else if (res == 'finish' || res == 'finish_ai') {
      if (n > 0) s.sounds.play(Reward.workout);
      final planDay = s.session!.dayIndex;
      final todayDay = day;
      await s.finishWorkout(excuse: excuse, rating: rating == 0 ? null : rating);
      if (keep && n > 0 && s.plan != null && planDay >= 0 && planDay < s.plan!.days.length) {
        final pl = s.plan!;
        final days = [...pl.days]..[planDay] = todayDay.copyWith(name: pl.days[planDay].name);
        await s.savePlanEdits(pl.copyWith(source: pl.source == 'built-in' ? 'mine' : pl.source, days: days, userEdited: true));
      }
    } else {
      return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.pop();
    if (res == 'finish_ai') nav.push(MaterialPageRoute(builder: (_) => CoachScreen(s: s, ask: 'Sum up the workout I just finished: what went well, and what to do next time.')));
    // B10: the one optional per-muscle feedback screen (Settings → Progression, off by default)
    if (s.feedbackDue.isNotEmpty) nav.push(MaterialPageRoute(builder: (_) => MuscleFeedbackScreen(s: s)));
  }

  bool _changedFromPlan() {
    final pl = s.plan;
    final di = s.session?.dayIndex ?? -1;
    if (pl == null || di < 0 || di >= pl.days.length) return false;
    final a = pl.days[di].items.map((x) => x.toJson().toString()).join('|');
    final b = day.items.map((x) => x.toJson().toString()).join('|');
    return a != b;
  }

  /// Time, sets, volume and records beaten, in plain lines.
  Future<String> _summaryText() async {
    final mins = _elapsed.inMinutes; // without paused time (A3)
    final work = sets.where((x) => x.counts).toList();
    final vol = work.fold<double>(0, (a, x) => a + x.kg * x.reps);
    final records = <String>[];
    for (final id in {for (final x in work) x.exerciseId}) {
      final ex = s.lib.byId(id);
      if (ex == null) continue;
      final before = [for (final x in await s.repo.setsOf(id)) if (x.counts && x.sessionId != s.session!.id) x];
      // research 3 #9: strength, rep and volume records, so a week with no new max still has a win;
      // research 2 #5: Simple mode names the set itself (heaviest yet, best set), not est. 1RM
      records.addAll(workoutRecordLines(ex, before, work.where((x) => x.exerciseId == id).toList(), s.unit, simple: s.settings.simple));
    }
    final short = [for (final it in day.items) if (_countedFor(it) < it.sets) s.lib.byId(it.exerciseId)?.name ?? it.exerciseId];
    final b = StringBuffer()
      ..writeln('$mins min · ${work.length} sets · ${fmtNum(toUnit(vol, s.unit).roundToDouble())} ${unitLabel(s.unit)} lifted')
      ..writeln();
    if (records.isNotEmpty) {
      b.writeln('🏆 New records:');
      for (final r in records) {
        b.writeln('• $r');
      }
      b.writeln();
    }
    if (short.isNotEmpty) b.writeln('Not all sets done: ${short.join(', ')}. Those lifts stay at the same weight.');
    b.write('Next weights are worked out from what you did.');
    return b.toString();
  }

  String _lastText() {
    if (last.isEmpty) return 'First time';
    if (e.cardio) return 'Last time ${last.map((x) => cardioSetText(x, e, s.unit)).join(', ')}'; // C17
    return 'Last time ${last.map((x) => e.bodyweight && x.kg == 0 ? '${x.reps}' : '${fmtWeight(x.kg, _u)}×${x.reps}').join(', ')}';
  }

  /// "today", "yesterday", "5 days ago", "12 Nov".
  static String _ago(DateTime t) {
    final n = DateTime.now();
    final d = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (d <= 0) return 'today';
    if (d == 1) return 'yesterday';
    if (d < 14) return '$d days ago';
    const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${t.day} ${mo[t.month - 1]}${t.year == n.year ? '' : ' ${t.year}'}';
  }

  /// The running rest, to the nearest 15 s (at least 15 s): what "Always … for this exercise" keeps.
  int get _keepSec {
    final t = s.restTotal.inSeconds;
    return t < 15 ? 15 : ((t + 7) ~/ 15) * 15;
  }

  /// Improvement #3: this lift's own rest, today and in the plan; it wins over Smart rest.
  Future<void> _keepRest(int sec) async {
    final name = e.name;
    final inPlan = await s.keepRest(ex, sec);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(inPlan ? 'Rest for $name: always ${_mmss(Duration(seconds: sec))}' : 'Rest for $name: ${_mmss(Duration(seconds: sec))} today (not in the plan)')));
  }

  String _mmss(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  /// #7: the set coming up and its numbers, "Set 2/4 · 80×8" (a drop set or warm-up: just the numbers).
  String get _setLine {
    final n = counted.length;
    if (_type == SetType.drop || _type == SetType.warmup) return _numbers;
    return '${n < item.sets ? 'Set ${n + 1}/${item.sets}' : 'Extra set'} · $_numbers';
  }

  /// "80×8" (bodyweight: "8 reps"; timed: "30 s").
  String get _numbers => e.cardio ? '$reps min' : e.bodyweight && kg <= 0 ? '$reps ${e.timed ? 's' : 'reps'}' : '${fmtWeight(kg, _u)}×$reps${repsSuffix(e)}';

  /// #7: what "Rest over" says comes next ("Rest over: Set 3 · 80×8").
  String get _restOverLine {
    if (day.items.every((x) => _countedFor(x) >= x.sets)) return 'Rest over';
    final n = counted.length;
    return 'Rest over: ${n < item.sets ? 'Set ${n + 1}' : 'Extra set'} · $_numbers';
  }

  /// #8: Skip this exercise for today in one tap, with Undo. Sets already logged stay and count;
  /// with none, it leaves today's list (the only exercise left cannot be skipped: Finish instead).
  Future<void> _skip() async {
    final before = day;
    final cur = ex;
    final name = e.name;
    final done = _countedFor(item);
    final l = [...day.items];
    if (done >= item.sets) return _go(_nextOpen(cur));
    if (done > 0) {
      final ps = item.perSet;
      l[cur] = ps == null || ps.length <= done ? item.copyWith(sets: done) : item.copyWith(sets: done, perSet: ps.sublist(0, done));
    } else if (l.length > 1) {
      l.removeAt(cur);
    } else {
      toast(context, 'A workout needs one exercise. Finish it, or throw it away, instead.');
      return;
    }
    HapticFeedback.selectionClick();
    await s.setToday(day.copyWith(items: l));
    _dropOffered = false;
    ex = done > 0 ? cur : cur.clamp(0, l.length - 1);
    await _load();
    final open = _nextOpen(done > 0 ? cur : cur - 1);
    if (open != ex) _go(open);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(done > 0 ? '$name: the rest of its sets skipped for today.' : '$name skipped for today.'),
        action: SnackBarAction(label: 'Undo', onPressed: () async {
          await s.setToday(before);
          ex = cur.clamp(0, before.items.length - 1);
          await _load();
        }),
      ));
    _announce(done > 0 ? '$name: the rest of its sets skipped' : '$name skipped');
  }

  /// The first exercise after [from] (going round) with sets still to do; else [from] + 1.
  int _nextOpen(int from) {
    final n = day.items.length;
    for (var k = 1; k <= n; k++) {
      final j = (from + k) % n;
      if (j >= 0 && _countedFor(day.items[j]) < day.items[j].sets) return j;
    }
    return (from + 1).clamp(0, n - 1);
  }

  /// C22: what the workout notification says while the app is away: this set and its target,
  /// then the next exercise with sets left. Only text; nothing is shown from here.
  void _noteForNotice() {
    final allDone = day.items.every((x) => _countedFor(x) >= x.sets);
    if (allDone) {
      s.workoutLine = 'All sets done: open the app and tap Finish';
      s.workoutAfter = '';
      return;
    }
    s.workoutLine = '${e.name} · $_setLine';
    final n = _nextOpen(ex);
    s.workoutAfter = n != ex && n < day.items.length && _countedFor(day.items[n]) < day.items[n].sets ? (s.lib.byId(day.items[n].exerciseId)?.name ?? '') : '';
  }

  /// #15: TalkBack reads [msg] out (nothing happens without a screen reader).
  void _announce(String msg) {
    if (!mounted) return;
    SemanticsService.sendAnnouncement(View.of(context), msg, Directionality.of(context)).ignore();
  }

  /// Always at the bottom, in thumb reach: the weight card (#4), Swap/Skip/Note (#8), the rest
  /// timer, Undo, Done set and Finish. Left-handed: every row mirrored (#10).
  Widget _bottomBar() {
    final left = s.restLeft;
    final resting = left != null && left > Duration.zero;
    final over = left != null && left == Duration.zero;
    final allDone = day.items.every((x) => _countedFor(x) >= x.sets);
    final st = s.settings;
    // the rest buttons keep to a share of the row, their text shrinking to fit at large text sizes (#16)
    Widget small(String t, VoidCallback f, double maxW, {Key? key}) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxW < 48 ? 48 : maxW),
          child: SizedBox(
            height: 48,
            child: OutlinedButton(
              key: key,
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), minimumSize: const Size(48, 48)),
              onPressed: f,
              child: FittedBox(fit: BoxFit.scaleDown, child: Text(t, maxLines: 1)),
            ),
          ),
        );
    Widget action(String t, IconData i, VoidCallback f, Key key) => Expanded(
          child: SizedBox(
            height: 48,
            child: OutlinedButton.icon(
              key: key,
              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(48, 48)),
              onPressed: f,
              icon: Icon(i, size: 18),
              label: FittedBox(fit: BoxFit.scaleDown, child: Text(t, maxLines: 1)),
            ),
          ),
        );
    final doneLabel = _needsWeight ? 'Pick weight' : (_type == SetType.work ? 'Done set' : 'Done: ${setTypeLabel[_type]!.toLowerCase()}');
    return Material(
      color: C.card,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (_askCard && _weightLow) RepaintBoundary(child: _weightCardLow()), // its own layer: its golden is just the card
            // wave 3 C (UX 9): asked here, in sight, not under the next lift's page below the fold
            if (_catchUp != null) _catchUpCard(),
            if (st.actionRow && !allDone)
              Padding(
                key: const Key('actionRow'),
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(textDirection: thumbRow, children: [
                  action('Swap', Icons.swap_horiz, _swap, const Key('actSwap')),
                  const SizedBox(width: 6),
                  action('Skip', Icons.skip_next, _skip, const Key('actSkip')),
                  const SizedBox(width: 6),
                  action('Note', Icons.edit_note, _note, const Key('actNote')),
                ]),
              ),
            if (resting)
              LayoutBuilder(builder: (c, box) => Row(textDirection: thumbRow, children: [
                Expanded(child: Align(alignment: leftHandedLayout ? Alignment.centerRight : Alignment.centerLeft, child: FittedBox(fit: BoxFit.scaleDown, child: PopupMenuButton<int>(
                  tooltip: 'Set the rest',
                  onSelected: (sec) {
                    if (sec < 0) {
                      _keepRest(-sec);
                      return;
                    }
                    final since = _setAt == null ? Duration.zero : DateTime.now().difference(_setAt!);
                    final n = Duration(seconds: sec) - since;
                    if (n.inSeconds <= 0) return _stopRest();
                    _beeped = false;
                    s.startRest(n);
                  },
                  itemBuilder: (c) => [
                    for (final sec in const [60, 90, 120, 180]) PopupMenuItem(value: sec, child: Text('Rest ${_mmss(Duration(seconds: sec))}')),
                    const PopupMenuDivider(),
                    // improvement #3: keep this rest for the lift, in 2 taps instead of 4 in the plan
                    PopupMenuItem(value: -_keepSec, child: Text('Always ${_mmss(Duration(seconds: _keepSec))} for ${e.name}')),
                  ],
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.timer_outlined, color: C.gold),
                    const SizedBox(width: 6),
                    Text(_mmss(left), style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: C.gold, fontFeatures: [FontFeature.tabularFigures()])),
                    Icon(Icons.arrow_drop_down, color: C.dim),
                  ]),
                )))),
                const SizedBox(width: 6),
                small('−30s', () => _addRest(-30), box.maxWidth * .2),
                const SizedBox(width: 6),
                small('+30s', () => _addRest(30), box.maxWidth * .2),
                const SizedBox(width: 6),
                small('Skip rest', _stopRest, box.maxWidth * .25, key: const Key('skipRest')),
              ])),
            if (_leftRow) _leftRowBar(),
            if (over)
              Padding(
                key: const Key('restOverLine'),
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(textDirection: thumbRow, children: [
                  Icon(Icons.timer_off_outlined, color: C.gold),
                  const SizedBox(width: 8),
                  // #7: big, with the set that comes next
                  Expanded(
                    child: st.doneTarget
                        ? Text(_restOverLine, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: C.gold, fontSize: 22, fontWeight: FontWeight.w800))
                        : Text('Rest over', style: TextStyle(color: C.gold, fontWeight: FontWeight.w600)),
                  ),
                  if (s.restOver != null) Text(' +${_mmss(s.restOver!)}', style: TextStyle(color: C.gold, fontWeight: FontWeight.w600)),
                ]),
              ),
            const SizedBox(height: 4),
            Row(textDirection: thumbRow, children: [
              if (s.lastUndo != null)
                SizedBox(width: 52, height: 56, child: IconButton(tooltip: 'Undo last set', onPressed: _saving ? null : _undo, icon: const Icon(Icons.undo))),
              Expanded(
                child: SizedBox(
                  height: 56,
                  child: allDone
                      ? FilledButton(onPressed: _finish, child: const Text('Finish workout', style: TextStyle(fontSize: 18)))
                      : FilledButton(
                          key: const Key('doneSet'),
                          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12)),
                          onPressed: _saving ? null : _done,
                          // #7: the set and its target under the label ("Set 2/4 · 80×8")
                          child: st.doneTarget && !_needsWeight
                              ? FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                                    Text(doneLabel, style: const TextStyle(fontSize: 18, height: 1.1)),
                                    Text(_setLine, key: const Key('doneSetLine'), style: const TextStyle(fontSize: 13, height: 1.1, fontWeight: FontWeight.w600)),
                                  ]),
                                )
                              : Text(doneLabel, style: const TextStyle(fontSize: 18)),
                        ),
                ),
              ),
              // all done: "Finish workout" fills the bar, so a tap where "Finish" was still finishes
              // (it used to become "+ Set" there and log a phantom set, 0.9.9 bug 3); "Add a set" adds one
              if (!allDone) ...[
                const SizedBox(width: 8),
                SizedBox(height: 56, child: OutlinedButton(onPressed: _finish, child: const Text('Finish'))),
              ],
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded || s.session == null || day.items.isEmpty) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final all = mine;
    final m = counted;
    final rows = m.length > item.sets ? m.length : item.sets;
    final left = s.restLeft;
    final simple = s.settings.simple;
    final lt = [for (final x in last) if (x.counts) x];
    final warm = all.where((x) => x.type == SetType.warmup).length;
    final reps = item.repLow == item.repHigh ? '${item.repLow}' : '${item.repLow}-${item.repHigh}';
    final dim = _dimmed;
    // #16: the "Set 1" column grows with the text size (up to 112 dp), so it stays one line
    final setCol = MediaQuery.textScalerOf(context).scale(64).clamp(64, 112).toDouble();
    final bigText = setCol > 80; // text at 125 % or more
    _noteForNotice();
    return PopScope(
      // dark in a rest: the first Back only wakes the screen, like a touch (review 5, P3-N39)
      canPop: !dim,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && dim) setState(_wake);
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => dim ? null : _touchAt = DateTime.now(),
        child: Stack(children: [
      Scaffold(
        appBar: AppBar(
          // #16: at large text the bar grows (up to 1.75×) and each line stays one line
          toolbarHeight: MediaQuery.textScalerOf(context).scale(56).clamp(56, 98).toDouble(),
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(day.name, key: const Key('logTitle'), maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('${_pause.paused ? 'Paused ' : ''}$_clock · ${sets.where((x) => x.counts).length} sets · ${fmtNum(toUnit(sets.where((x) => x.counts).fold<double>(0, (a, x) => a + x.kg * x.reps), s.unit).roundToDouble())} ${unitLabel(s.unit)}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: C.dim, fontSize: 12)),
          ]),
          actions: [
            IconButton(tooltip: 'All exercises', icon: const Icon(Icons.list_alt), onPressed: _overview),
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'add') await _addExercise();
                if (v == 'remove') {
                  final cur = ex;
                  if (await removeTodayItem(context, s, cur)) {
                    ex = cur.clamp(0, s.today!.items.length - 1);
                    await _load();
                  }
                }
                if (v == 'fill') _fillRest();
                if (v == 'pause') _setPaused(!_pause.paused).ignore();
                if (v == 'timers') Navigator.push(context, MaterialPageRoute(builder: (_) => TimersScreen(s: s)));
                if (v == 'finish') _finish();
              },
              itemBuilder: (c) => [
                const PopupMenuItem(value: 'add', child: Text('Add an exercise')),
                PopupMenuItem(value: 'remove', child: Text('Remove ${e.name}')),
                if (counted.length < item.sets) const PopupMenuItem(value: 'fill', child: Text('Fill the rest of this exercise')),
                const PopupMenuItem(value: 'timers', child: Text('Timers (stopwatch, EMOM, Tabata)')),
                PopupMenuItem(key: const Key('pauseItem'), value: 'pause', child: Text(_pause.paused ? 'Resume workout' : 'Pause workout')),
                const PopupMenuItem(value: 'finish', child: Text('Finish workout')),
              ],
            ),
          ],
        ),
        // its own layer: the bar repaints alone, and its golden is just the bar (#9)
        bottomNavigationBar: RepaintBoundary(key: const Key('bottomBar'), child: _bottomBar()),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 16), children: [
            if (_pause.paused) PausedBanner(onResume: () => _setPaused(false)),
            // #16: the chip row is as tall as its chips (a fixed 48 dp cut them at large text)
            ConstrainedBox(
              key: const Key('chipRow'),
              constraints: const BoxConstraints(minHeight: 48),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [
                  for (var i = 0; i < day.items.length; i++) ...[
                    () {
                      final it = day.items[i];
                      final done = _countedFor(it) >= it.sets;
                      final gl = groupLabel(day.items, i);
                      return ChoiceChip(
                        label: Text('${gl.isEmpty ? '${i + 1}' : gl}${done ? ' ✓' : ''}', style: TextStyle(color: i == ex ? C.onTeal : (done ? C.green : C.text))),
                        selected: i == ex,
                        showCheckmark: false,
                        onSelected: (_) => _go(i),
                      );
                    }(),
                    const SizedBox(width: 6),
                  ],
                  ActionChip(label: const Text('+ Add'), onPressed: _addExercise),
                ]),
              ),
            ),
            if (sets.isEmpty && s.warmupsOn)
              Card(
                child: ExpansionTile(
                  leading: Icon(Icons.local_fire_department_outlined, color: C.gold),
                  title: const Text('Warm-up first (about 5 min)'),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [for (final l in generalWarmup([for (final it in day.items) if (s.lib.byId(it.exerciseId) != null) s.lib.byId(it.exerciseId)!])) Text('• $l')],
                ),
              ),
            const SizedBox(height: 8),
            GestureDetector(
              onHorizontalDragEnd: (d) {
                final v = d.primaryVelocity ?? 0;
                if (v < -300) _go(ex + 1);
                if (v > 300) _go(ex - 1);
              },
              // C18: your own photo beside the drawing (cardio has no drawing: the photo alone)
              child: Center(
                  child: s.exPhotos.pathOf(e.id) == null
                      ? ExerciseAnim(key: ValueKey(e.id), e: e, size: 150)
                      : Wrap(spacing: 12, alignment: WrapAlignment.center, children: [if (!e.cardio) ExerciseAnim(key: ValueKey(e.id), e: e, size: 150), ExPhotoThumb(s: s, e: e)])),
            ),
            if (day.items.length > 1) const Center(child: Dim('Swipe the picture for the next exercise', size: 12)),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: C.navy, borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(Icons.campaign_outlined, color: C.gold),
                const SizedBox(width: 10),
                Expanded(child: Text(_guide(), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
              ]),
            ),
            const SizedBox(height: 8),
            InkWell(
              // wave 3 C (UX 8): the sheet can change this lift's unit, step and bar: the screen follows
              onTap: () async {
                final id = e.id;
                final was = (s.exUnit[id], s.exStep[id], s.exBar[id]);
                await exerciseInfo(context, s, e);
                if (!mounted) return;
                if (was != (s.exUnit[id], s.exStep[id], s.exBar[id])) {
                  await _load();
                } else {
                  setState(() {});
                }
              },
              child: Row(children: [
              ExIcon(s.iconFor(e), size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(e.name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                  Text(
                      item.perSet != null
                          ? 'Target ${setsPlain(item.perSet!)}'
                          : 'Target ${item.sets} × $reps${repsSuffix(e)}${!e.bodyweight && target?.kg != null ? ' at ${fmtWeight(target!.kg!, _u)} ${unitLabel(_u)}' : ''}${item.style.isEmpty ? '' : ', last set ${lastSetStyles[item.style]!.toLowerCase()}'}',
                      style: TextStyle(color: C.dim, fontSize: 13)),
                  if (_aimLine != null) Text(_aimLine!, key: const Key('effortAim'), style: TextStyle(color: C.gold, fontSize: 13, fontWeight: FontWeight.w600)),
                  // wave 3 D4: the RIR honesty check (off unless turned on) and its hint for the aim
                  if (s.settings.rirCheck)
                    RirCheckCard(
                        key: ValueKey('rir-${liftKey(item)}'),
                        s: s,
                        e: e,
                        lastSet: _type == SetType.work && counted.length == item.sets - 1,
                        aim: counted.length < item.sets ? _leftTarget(item, counted.length) : null),
                  if (target?.tm != null && !s.settings.simple) Dim('Training max ${fmtWeight(target!.tm!, _u)} ${unitLabel(_u)} · % sets come from it', size: 12),
                  if (target?.why != null)
                    Row(children: [
                      Flexible(child: Text(target!.why!, style: TextStyle(color: C.teal, fontSize: 12.5))),
                      // it does not hurt any more: back to the normal weights (P3-3)
                      // ... or after a break: the return ramp (12-03) ends too
                      if (s.ramp.containsKey(item.exerciseId) || (s.back[item.exerciseId] != null && s.back[item.exerciseId]!['off'] != true))
                        TextButton(
                            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                            onPressed: () async {
                              if (s.ramp.containsKey(item.exerciseId)) await s.clearRamp(item.exerciseId);
                              if (s.back.containsKey(item.exerciseId)) await s.clearBack(item.exerciseId);
                              await _load();
                            },
                            child: const Text('Back to normal')),
                    ]),
                  InkWell(
                    onTap: () => whySheet(context, s, e, item, ex, target, setReps: item.perSet != null ? _setReps : null),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48), // 48 dp to tap (F367)
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.help_outline, size: 15, color: C.teal),
                        const SizedBox(width: 4),
                        Flexible(child: Text(target?.reason == null ? 'Why this?' : 'Why? ${target!.reason}', style: TextStyle(color: C.teal, fontSize: 12.5), maxLines: 2, overflow: TextOverflow.ellipsis)), // P3-N6
                      ]),
                    ),
                  ),
                  if (_cue.isNotEmpty) Text(_cue, style: TextStyle(color: C.sky, fontSize: 12.5, fontStyle: FontStyle.italic), maxLines: 2, overflow: TextOverflow.ellipsis),
                  // A6: the plan slot's own note ("pause 2 s")
                  if (item.note.isNotEmpty)
                    Row(key: const Key('slotNoteLine'), children: [Icon(Icons.sticky_note_2_outlined, size: 14, color: C.sky), const SizedBox(width: 4), Expanded(child: Text(item.note, style: TextStyle(color: C.sky, fontSize: 13)))]),
                  if (_exNote.isNotEmpty)
                    Row(children: [Icon(Icons.push_pin, size: 14, color: C.gold), const SizedBox(width: 4), Expanded(child: Text(_exNote, style: TextStyle(color: C.gold, fontSize: 13)))]),
                  if (e.equipment == Equipment.dumbbell || e.equipment == Equipment.kettlebell) const Dim('Weight per dumbbell', size: 12),
                  if (e.equipment == Equipment.band) const Dim('Band: log reps (weight optional) · tap for how-to', size: 12)
                  else if (e.bodyweight && !e.cardio) const Dim('Weight = added weight (0 = bodyweight) · tap for how-to', size: 12)
                  else if (e.assisted) const Dim("Weight = the machine's help: less is progress · tap for how-to", size: 12)
                  else const Dim('Tap for how to do it', size: 12),
                ]),
              ),
              Icon(Icons.info_outline, color: C.dim),
            ]),
            ),
            // last time, as a button: the whole history of this lift
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4), minimumSize: const Size(0, 40)),
                onPressed: _liftHistory,
                icon: const Icon(Icons.history, size: 18),
                label: Text(_lastText(), overflow: TextOverflow.ellipsis),
              ),
            ),
            if (lt.isNotEmpty && m.length < item.sets && m.length < lt.length && !e.cardio)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('sameAsLast'),
                  onPressed: _sameAsLast,
                  icon: const Icon(Icons.replay, size: 18),
                  label: const Text('Same as last time'),
                ),
              ),
            if (e.cardio)
              CardioInputs(
                e: e,
                unit: s.unit,
                minutes: this.reps,
                dist: _cDist,
                level: _cLevel,
                onMinutes: (v) => setState(() => this.reps = v),
                onDist: (v) => setState(() => _cDist = v),
                onLevel: (v) => setState(() => _cLevel = v),
              )
            else ...[
            if (_askCard && !_weightLow) _weightCard(),
            if (_firstTimeLift)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('First time: set a weight you can do for about ${repsWord(_setReps)}. A guess is fine; it adjusts after today. Tap the number for a quick pick.', style: TextStyle(color: C.gold, fontSize: 13)),
              ),
            const SizedBox(height: 4),
            Row(textDirection: thumbRow, children: [
              Expanded(
                flex: 13,
                child: BigStepper(
                  value: fmtWeight(kg, _u),
                  unit: unitLabel(_u),
                  onMinus: () => setState(() => kg = (kg - _step).clamp(0, 2000)),
                  onPlus: () => setState(() => kg = kg + _step),
                  onTapValue: _pickWeight,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 10,
                child: BigStepper(value: '${this.reps}', unit: e.timed ? 'seconds' : 'reps', onMinus: () => setState(() => this.reps = (this.reps - 1).clamp(0, 500)), onPlus: () => setState(() => this.reps++), onTapValue: _typeReps),
              ),
            ]),
            if (!e.bodyweight)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                // #10: on the thumb's side (right, or left when left-handed), each 48 dp tall
                child: Wrap(key: const Key('jumpChips'), alignment: WrapAlignment.end, textDirection: thumbRow, spacing: 6, runSpacing: 4, children: [
                  for (final d in _jumps)
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48, minWidth: 56),
                      child: ActionChip(
                        materialTapTargetSize: MaterialTapTargetSize.padded,
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                        label: Text('${d > 0 ? '+' : '−'}${fmtNum(d.abs())}'),
                        onPressed: () => _jump(d),
                      ),
                    ),
                ]),
              ),
            if (!e.bodyweight && kg > 0 && _lastAt[(kg * 10).round()] != null)
              Padding(
                key: const Key('lastAtWeight'),
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Last time at ${fmtWeight(kg, _u)} ${unitLabel(_u)}: ${repsWord(_lastAt[(kg * 10).round()]!.$1)}${_lastAt[(kg * 10).round()]!.$2 == null ? '' : ' (${_ago(_lastAt[(kg * 10).round()]!.$2!)})'}',
                  style: TextStyle(color: C.sky, fontSize: 13),
                ),
              ),
            if (!simple && !e.bodyweight && kg > 0 && (_bestRepsAt[(kg * 10).round()] ?? 0) > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Dim(
                  this.reps > _bestRepsAt[(kg * 10).round()]!
                      ? '${this.reps} reps here would beat your best at this weight (${_bestRepsAt[(kg * 10).round()]})'
                      : 'Best at this weight: ${_bestRepsAt[(kg * 10).round()]} reps · ${_bestRepsAt[(kg * 10).round()]! + 1} = new record',
                  size: 12,
                ),
              ),
            if (_plates != null)
              InkWell(
                onTap: () => plateSheet(context, s, kg, e),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48), // 48 dp to tap (F367)
                  child: Row(children: [
                    Icon(Icons.album_outlined, size: 18, color: C.teal),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Per side: ${platesText(_plates!.$1)}${!simple && (_plates!.$2 - kg).abs() > 0.05 ? '  (closest you can load: ${fmtWeight(_plates!.$2, _u)})' : ''}',
                        style: TextStyle(color: C.teal),
                      ),
                    ),
                  ]),
                ),
              ),
            const SizedBox(height: 6),
            if (e.timed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: SizedBox(
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: _hold,
                    icon: Icon(_holdStart == null ? Icons.play_arrow : Icons.stop),
                    label: Text(_holdStart == null ? 'Start the hold timer' : 'Stop: ${DateTime.now().difference(_holdStart!).inSeconds} s (target ${item.repLow}-${item.repHigh} s)'),
                  ),
                ),
              ),
            if (!simple)
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                PopupMenuButton<SetType>(
                  tooltip: 'Kind of set',
                  initialValue: _type,
                  onSelected: (t) => setState(() => _type = t),
                  itemBuilder: (c) => [
                    for (final t in SetType.values)
                      PopupMenuItem(
                        value: t,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [Text(setTypeLabel[t]!), Dim(setTypeHelp[t]!, size: 12)]),
                      ),
                  ],
                  child: Chip(
                    avatar: Icon(Icons.tune, size: 16, color: _type == SetType.work ? C.dim : C.gold),
                    label: Text('Kind: ${setTypeLabel[_type]!}', style: TextStyle(color: _type == SetType.work ? C.text : C.gold)),
                  ),
                ),
                if (m.isNotEmpty && _type == SetType.work && !_dropOffered && item.perSet == null) // not on a program's planned sets (P3-7)
                  TextButton.icon(
                    onPressed: () => setState(() {
                      _type = SetType.drop;
                      kg = roundEx(kg * 0.8, e, _u);
                    }),
                    icon: const Icon(Icons.trending_down, size: 18),
                    label: const Text('Drop set (−20%)'),
                  ),
              ]),
            if (_type == SetType.drop && _dropOffered)
              const Padding(padding: EdgeInsets.only(top: 6), child: Dim('Drop set: weight lowered by about 20%. Go again straight away, as many reps as you can.', size: 12)),
            ], // end of the weight and reps fields (not cardio)
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(children: [
                  if (m.isEmpty)
                    for (final (i, (wkg, wreps)) in _warmups.indexed)
                      InkWell(
                        onTap: warm > i ? null : () => _logWarmup(wkg, wreps),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          alignment: Alignment.centerLeft,
                          child: DefaultTextStyle.merge(
                            style: TextStyle(color: warm > i ? C.green : C.sky),
                            child: Row(children: [
                              SizedBox(width: setCol, child: Text('Warm-up ${i + 1}')),
                              Expanded(child: Text('${fmtWeight(wkg, _u)} ${unitLabel(_u)}')),
                              Expanded(child: Text(repsWord(wreps))), // "1 rep" (P3-N10)
                              Text(warm > i ? '✓' : 'tap when done', style: const TextStyle(fontSize: 12)),
                            ]),
                          ),
                        ),
                      ),
                  // D3: the plate loader picture for the warm-ups and the work sets
                  if (m.isEmpty && _warmups.isNotEmpty && s.barOf(e) != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('plateLadder'),
                        onPressed: () => plateLadderSheet(context, s, e, target?.kg ?? counted.first.kg),
                        icon: const Icon(Icons.view_column_outlined, size: 18),
                        label: const Text('Plates for each warm-up'),
                      ),
                    ),
                  for (final x in all.where((x) => !x.counts && !(m.isEmpty && x.type == SetType.warmup && _warmups.isNotEmpty)))
                    InkWell(
                      onTap: () => _editSet(x),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.centerLeft,
                        child: Row(children: [
                          SizedBox(width: setCol, child: Text(setTypeLabel[x.type]!, style: TextStyle(color: C.sky, fontWeight: FontWeight.w700))),
                          Expanded(child: Text('${fmtWeight(x.kg, _u)} ${unitLabel(_u)}', style: TextStyle(color: C.sky))),
                          Expanded(child: Text('${x.reps} ${e.timed ? 's' : 'reps'}', style: TextStyle(color: C.sky))),
                          SizedBox(width: 20, child: Text(x.note.isEmpty ? '' : '✎', style: TextStyle(color: C.sky))),
                        ]),
                      ),
                    ),
                  for (var i = 0; i < rows; i++)
                    _swipe(i < m.length ? m[i] : null, InkWell(
                      onTap: i < m.length ? () => _editSet(m[i]) : null,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.centerLeft,
                        child: DefaultTextStyle.merge(
                          style: TextStyle(
                            color: i < m.length ? C.green : (i == m.length ? C.gold : C.dim),
                            fontWeight: i == m.length ? FontWeight.w700 : FontWeight.normal,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          child: Row(children: [
                            // #15: TalkBack reads the row as one line ("Set 2, up next, 60 kg, 8 reps")
                            Expanded(
                              child: Semantics(
                                key: Key('setRowSem$i'),
                                container: true,
                                label: _setRowSays(i, m),
                                excludeSemantics: true,
                                // #16: "Set 2" stays one line: its column grows with the text, up to
                                // 40 % of the row, and the words shrink to fit after that
                                child: LayoutBuilder(builder: (c, box) {
                                  final w = setCol < box.maxWidth * .4 ? setCol : box.maxWidth * .4;
                                  Widget fit(Widget t) => SizedBox(width: w, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: t));
                                  return Row(children: [
                                    if (i == m.length)
                                      // #17: the set up next has a shape too, not only gold (done rows have their ✓)
                                      fit(Text.rich(
                                        key: const Key('currentSetMark'),
                                        TextSpan(children: [
                                          WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(Icons.play_arrow, size: 16, color: C.gold)),
                                          TextSpan(text: 'Set ${i + 1}'),
                                        ]),
                                      ))
                                    else
                                      fit(Text(i < m.length && m[i].type != SetType.work ? 'Set ${i + 1} ${setTypeLetter[m[i].type]}' : 'Set ${i + 1}')),
                                    if (e.cardio) // C17: one line, "25:00 · 4.2 km · level 8"
                                      Expanded(child: Text(i < m.length ? cardioSetText(m[i], e, s.unit) : _plannedReps(i)))
                                    else ...[
                                      Expanded(child: Text(i < m.length ? '${fmtWeight(m[i].kg, _u)} ${unitLabel(_u)}' : _plannedKg(i))),
                                      Expanded(child: Text(i < m.length ? '${m[i].reps} ${e.timed ? 's' : 'reps'}' : _plannedReps(i))),
                                    ],
                                  ]);
                                }),
                              ),
                            ),
                            if (i >= m.length && i < lt.length && !e.cardio)
                              // last time's numbers for this set: tap to use them (#16: at large text it may shrink)
                              Flexible(
                                fit: FlexFit.loose,
                                flex: bigText ? 1 : 0,
                                child: TextButton(
                                  style: TextButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 8)),
                                  onPressed: () => setState(() {
                                    kg = lt[i].kg;
                                    this.reps = lt[i].reps;
                                  }),
                                  child: FittedBox(fit: BoxFit.scaleDown, child: Text('use ${fmtWeight(lt[i].kg, _u)}×${lt[i].reps}', maxLines: 1, style: TextStyle(fontSize: 12, color: C.sky, fontWeight: FontWeight.normal))),
                                ),
                              ),
                            if (i < m.length && m[i].effort != null)
                              Container(
                                width: 8,
                                height: 8,
                                margin: const EdgeInsets.only(right: 6),
                                decoration: BoxDecoration(shape: BoxShape.circle, color: [C.green, C.teal, C.gold, C.sky][(m[i].effort! - 1).clamp(0, 3)]),
                              ),
                            if (i < m.length)
                              SizedBox(width: 20, child: Text(m[i].note.isEmpty ? '✓' : '✎'))
                            else if (i < item.sets && item.sets > 1)
                              // a set not done yet: one tap takes it out, today only
                              IconButton(tooltip: 'Remove set ${i + 1}', icon: Icon(Icons.close, size: 20, color: C.dim), onPressed: () => _removePlanned(i))
                            else
                              const SizedBox(width: 20),
                          ]),
                        ),
                      ),
                    )),
                  // one more set, right under the last one
                  if (item.sets < 20)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(key: const Key('addSet'), onPressed: () => _changeSets(1), icon: const Icon(Icons.add, size: 20), label: const Text('Add a set')),
                    ),
                  if (m.any((x) => x.type != SetType.work))
                    const Padding(padding: EdgeInsets.fromLTRB(14, 2, 14, 4), child: Align(alignment: Alignment.centerLeft, child: Dim(setTypeKey, size: 12))),
                ]),
              ),
            ),
            if (left != null && left > Duration.zero && _setAt != null && !_lastWasFinal && !_lastWasWarmup && !_leftRow && (_byFeel || _topSetFeel || (!simple && s.settings.effortChips && s.settings.rest == null && s.settings.smartRest)))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  const Dim('How was that set?'),
                  for (final ef in Effort.values)
                    ChoiceChip(
                      label: Text(effortLabel[ef]!, style: TextStyle(color: _effort == ef ? C.onTeal : C.text)),
                      selected: _effort == ef,
                      showCheckmark: false,
                      onSelected: (_) => _setEffort(ef),
                    ),
                ]),
              ),
            const SizedBox(height: 8),
            // #8: Swap and Note sit by the Done button (with Skip) unless that row is off
            // #10: left-handed, Next is on the left (the thumb's side) and Back on the right
            Wrap(alignment: WrapAlignment.spaceBetween, textDirection: thumbRow, spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(onPressed: ex > 0 ? () => _go(ex - 1) : null, icon: const Icon(Icons.chevron_left), label: const Text('Back')),
              if (!s.settings.actionRow) OutlinedButton(onPressed: _note, child: const Text('Note')),
              if (!s.settings.actionRow) OutlinedButton(onPressed: _swap, child: const Text('Swap')),
              OutlinedButton.icon(onPressed: ex < day.items.length - 1 ? () => _go(ex + 1) : null, icon: const Icon(Icons.chevron_right), label: const Text('Next')),
            ]),
          ]),
        ),
      ),
      // F086: dark while resting; every touch on it only wakes the screen (nothing under it is pressed)
      if (dim)
        Positioned.fill(
          // a Material above the text: no yellow "no Material" underline, the app's font (review 5, P2-6)
          child: Material(
            type: MaterialType.transparency,
            // #15: TalkBack says what the dark screen is and what a tap does
            child: Semantics(
            label: 'Resting, ${left!.inMinutes} minutes ${left.inSeconds % 60} seconds left. Tap to wake the screen.',
            button: true,
            child: GestureDetector(
            key: const Key('restDim'),
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(_wake),
            excludeFromSemantics: false,
            child: ExcludeSemantics(child: ColoredBox(
              color: restDimOverlay,
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_mmss(left), style: const TextStyle(fontSize: 56, fontWeight: FontWeight.w300, color: restDimTimeColor, fontFeatures: [FontFeature.tabularFigures()])),
                  const SizedBox(height: 8),
                  const Text('Resting · tap to wake', style: TextStyle(color: restDimNoteColor, fontSize: 14)),
                ]),
              ),
            )),
          )),
        )),
        ]),
      ),
    );
  }
}

/// The dark rest screen's colours (improvement #11): still muted, but at least 4.5:1 against the
/// overlay even over a white screen (they were about 3.5:1 and 2.5:1).
const restDimOverlay = Color(0xF2000000);
const restDimTimeColor = Color(0xFF8796A0);
const restDimNoteColor = Color(0xFF7E8C96);

/// The bar drawn with its plates (one side), in plain colours with the number on each plate.
Future<void> plateSheet(BuildContext context, AppState s, double kg, Exercise e) {
  // A4/A5: in the lift's own unit, on its own bar, from the plates you own
  final u = s.unitFor(e.id);
  final ps = s.plateSetupIn(u);
  final bar = s.barOf(e) ?? 0;
  final (plates, made) = platesFor(kg, bar, ps.plates, u, pairs: ps.pairs);
  Color col(double p) {
    final big = ps.plates.isEmpty ? p : ps.plates.reduce((a, b) => a > b ? a : b);
    final f = p / big;
    if (f > 0.9) return C.navy;
    if (f > 0.7) return C.teal;
    if (f > 0.5) return C.gold;
    if (f > 0.2) return C.green;
    if (f > 0.1) return C.sky;
    return C.dim;
  }

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: C.card,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${fmtWeight(made, u)} ${unitLabel(u)}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
          Dim(bar > 0 ? 'Bar ${fmtWeight(bar, u)} ${unitLabel(u)} + on each side:' : 'On each side:'),
          const SizedBox(height: 14),
          SizedBox(
            height: 120,
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Container(width: 40, height: 14, color: C.dim),
              for (final p in plates)
                Container(
                  margin: const EdgeInsets.only(right: 3),
                  width: 26,
                  height: 50 + 70 * (p / (ps.plates.isEmpty ? p : ps.plates.reduce((a, b) => a > b ? a : b))),
                  decoration: BoxDecoration(color: col(p), borderRadius: BorderRadius.circular(4), border: Border.all(color: C.line)),
                  alignment: Alignment.center,
                  child: RotatedBox(quarterTurns: 3, child: Text(fmtNum(p), style: TextStyle(fontWeight: FontWeight.w700, color: onFill(col(p))))),
                ),
              Container(width: 30, height: 10, color: C.dim),
            ]),
          ),
          const SizedBox(height: 8),
          Text(plates.isEmpty ? 'Just the bar.' : 'Per side: ${platesText(plates)}'),
          if ((made - kg).abs() > 0.05) Dim('${fmtWeight(kg, u)} cannot be made with ${ps.pairs == null ? 'these plates' : 'the plates you own'}; this is the closest below.', size: 12),
          const SizedBox(height: 6),
          // wave 3 C (UX 16): the bar can be the lift's own since wave 2 A5
          Dim(
              s.exBar[e.id] != null
                  ? "The bar is this lift's own (tap the lift's name, then This lift's setup). The plates come from your gym (Settings → Gyms & equipment → Your gyms)."
                  : "Bar and plates come from your gym (Settings → Gyms & equipment → Your gyms). A lift can have its own bar: tap its name, then This lift's setup.",
              size: 12),
        ]),
      ),
    ),
  );
}
