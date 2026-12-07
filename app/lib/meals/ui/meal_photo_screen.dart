import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:http/http.dart' as http;

import '../../ai/ai.dart';
import '../../ai/meal_photo.dart';
import '../../ui/app_state.dart';
import '../../ui/settings_screen.dart' show SettingsScreen;
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../food.dart';
import '../meal_camera.dart';
import 'meal_add_screen.dart' show MealAddScreen;
import 'meal_ui.dart';

/// The photo flow: take or pick -> see exactly what is sent -> Analyze (the only send) -> check
/// every item -> Save. The photo itself is never kept by the app.
/// "What did I eat?" is the same flow without a photo: the person's own words are sent instead.

/// How a photo is made ready to send (tests swap it: the real one runs on a background isolate).
Future<Uint8List> Function(Uint8List) prepareMealPhotoForSend = prepareMealPhotoInBackground;

/// The analysis call (tests swap it). [photos]: 1 to [mealPhotosMax] cleaned photos of one meal,
/// sent together in one request.
Future<MealPhotoResult> Function(AiConfig c, List<Uint8List> photos, {String? note, required String key, required http.Client client, String? slot, String modelChoice}) analyseMealPhoto =
    (c, photos, {note, required key, required client, slot, modelChoice = ''}) =>
        analyseMeal(c, photos.first, more: photos.skip(1).toList(), note: note, key: key, client: client, slot: slot, modelChoice: modelChoice);

/// Opens the Ask AI settings from the "not set up" screen (tests swap it). The screen checks
/// again when the person comes back.
Future<void> Function(BuildContext context, AppState s) openAskAiSettings = (context, s) => Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('Settings')), body: SettingsScreen(s: s))),
    );

/// The analysis call for a meal in words (tests swap it).
Future<MealPhotoResult> Function(AiConfig c, String words, {String? note, required String key, required http.Client client, String? slot, String modelChoice}) analyseMealText =
    (c, words, {note, required key, required client, slot, modelChoice = ''}) => analyseMealWords(c, words, note: note, key: key, client: client, slot: slot, modelChoice: modelChoice);

/// Why a meal in words can't be worked out with the AI set up now, or null when it can be tried.
Future<String?> wordsBlocker(AppState s) async {
  final ai = s.settings.ai;
  if (ai.isOnDevice || ai.isHandoff) return cantReadWordsText;
  if (!s.settings.aiOn) return 'Working out a meal from your words needs Ask AI. Turn it on in Settings, Ask AI (Claude, OpenAI, Gemini or your own server), or type the meal in.';
  if (!await s.aiReady()) return 'Set up Ask AI in Settings first (service, model and key, or your server address), or type the meal in.';
  return null;
}

/// Opens "What did I eat?": the person says the meal in words, sees exactly what is sent, and
/// Analyze sends it to their AI. [said] fills the box (e.g. typed on the Meals tab).
Future<void> openMealWords(BuildContext context, AppState s, {required String day, required String slot, String said = ''}) async {
  final why = await wordsBlocker(s);
  if (!context.mounted) return;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => MealPhotoScreen(s: s, day: day, slot: slot, words: true, said: said, blocked: why)));
}

/// Why a photo can't be analysed with the AI set up now, or null when it can be tried.
Future<String?> photoBlocker(AppState s) async {
  final ai = s.settings.ai;
  if (ai.isOnDevice || ai.isHandoff) {
    return 'Meal photos need an AI that can see pictures. The on-phone model and "Claude app (no key)" can\'t. '
        'Pick Claude, OpenAI, Gemini or your own server in Settings, Ask AI, or type the meal in.';
  }
  if (!s.settings.aiOn) return 'Meal photos need Ask AI. Turn it on in Settings, Ask AI (Claude, OpenAI, Gemini or your own server), or type the meal in.';
  if (!await s.aiReady()) return 'Set up Ask AI in Settings first (service, model and key, or your server address), or type the meal in.';
  return null;
}

/// The privacy line for where the photo goes.
String photoPrivacyLine(AiKind k) => switch (k) {
      AiKind.claude => 'Anthropic API: photos are not used for training and are kept up to 30 days for abuse checks.',
      AiKind.openai => 'OpenAI API: photos are not used for training and are kept up to 30 days for abuse checks.',
      AiKind.gemini => 'Gemini: with a free key, Google may use what you send for training, and people may see it. A paid key is not used for training.',
      AiKind.local => 'Goes only to your own server.',
      _ => '',
    };

/// The privacy line for where a meal in words goes.
String wordsPrivacyLine(AiKind k) => switch (k) {
      AiKind.claude => 'Anthropic API: what you send is not used for training and is kept up to 30 days for abuse checks.',
      AiKind.openai => 'OpenAI API: what you send is not used for training and is kept up to 30 days for abuse checks.',
      AiKind.gemini => 'Gemini: with a free key, Google may use what you send for training, and people may see it. A paid key is not used for training.',
      AiKind.local => 'Goes only to your own server.',
      _ => '',
    };

/// Take ([camera]) or pick a photo and open the send preview. Says why when photos can't work
/// with the AI set up now, and offers to type the meal in.
Future<void> openMealPhoto(BuildContext context, AppState s, {required String day, required String slot, required bool camera}) async {
  final why = await photoBlocker(s);
  if (!context.mounted) return;
  if (why != null) {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => MealPhotoScreen(s: s, day: day, slot: slot, blocked: why)));
    return;
  }
  PickedMealPhoto? got;
  try {
    got = await (camera ? takeMealPhoto() : pickMealPhoto());
  } catch (e) {
    if (context.mounted) toast(context, camera ? 'The camera app could not be opened. Try a photo from the gallery.' : 'The photo could not be opened.');
    return;
  }
  if (got == null || !context.mounted) return;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => MealPhotoScreen(s: s, day: day, slot: slot, original: got!.bytes)));
}

enum _Stage { blocked, preparing, preview, analysing, problem, review }

class MealPhotoScreen extends StatefulWidget {
  final AppState? s;
  final String day, slot;
  final Uint8List? original;
  final String? blocked;
  final bool words; // "What did I eat?": no photo, the person's words are sent
  final String said; // the words to start with
  const MealPhotoScreen({super.key, this.s, required this.day, required this.slot, this.original, this.blocked, this.words = false, this.said = ''});
  @override
  State<MealPhotoScreen> createState() => _MealPhotoScreenState();
}

/// One row of the review: an item from the photo (or added by hand), its amount and whose numbers.
class _Row {
  final MealPhotoItem? ai;
  final TextEditingController name;
  final TextEditingController grams;
  final TextEditingController kcalBox = TextEditingController(); // a row added by hand that is not in the food list
  Food? match; // the food list's food for this name
  bool useList;
  bool on;
  _Row({this.ai, required String name, required double grams, this.match, this.on = true})
      : name = TextEditingController(text: name),
        grams = TextEditingController(text: grams.round().toString()),
        useList = match != null;

  double get g => readNum(grams.text) ?? 0;
  bool get fromList => useList && match != null;
  /// Added by hand and not in the food list: its calories have to be typed (never a silent 0).
  bool get typed => ai == null && !fromList;
  bool get needsKcal => typed && readNum(kcalBox.text) == null;
  // an AI item with no per-100 g values keeps its own numbers (kcalAt), never 0 kcal on the quiet
  double get kcal => fromList ? match!.kcalFor(g) : (ai == null ? (readNum(kcalBox.text) ?? 0) : ai!.kcalAt(g));
  double get p => fromList ? match!.proteinFor(g) : (ai == null ? 0 : ai!.pAt(g));
  double get c => fromList ? match!.carbsFor(g) : (ai == null ? 0 : ai!.cAt(g));
  double get f => fromList ? match!.fatFor(g) : (ai == null ? 0 : ai!.fAt(g));
  double? get fiber => fromList ? match!.fiberFor(g) : ai?.fiberAt(g);

  /// What the AI said its numbers assume, kept with the entry when its numbers are used.
  Map<String, dynamic> get extra {
    if (ai == null || fromList) return const {};
    String cut(String x) => x.length > 200 ? x.substring(0, 200) : x;
    return {if (ai!.basis.isNotEmpty) 'ai_basis': cut(ai!.basis), if (ai!.notes.isNotEmpty) 'ai_notes': cut(ai!.notes)};
  }
  double get spread => ai?.spread ?? 0.3;

  void dispose() {
    name.dispose();
    grams.dispose();
    kcalBox.dispose();
  }
}

/// The food list's food for an AI item: the best search hit whose energy per 100 g is close to
/// the AI's (so "fried rice" is not swapped for plain rice). Null = keep the AI estimate.
Food? matchFood(FoodList list, String name, {double? kcal100}) {
  for (final f in list.search(name, limit: 3)) {
    if (kcal100 == null || (f.kcal100 - kcal100).abs() <= (0.35 * kcal100 > 40 ? 0.35 * kcal100 : 40)) return f;
  }
  return null;
}

class _MealPhotoScreenState extends State<MealPhotoScreen> {
  late final AppState s = appFor(widget.s);
  late _Stage stage = widget.blocked != null ? _Stage.blocked : (widget.words ? _Stage.preview : _Stage.preparing);
  late String? blockedWhy = widget.blocked; // null after the person set up Ask AI from here
  final photos = <Uint8List>[]; // cleaned, in the order they are sent (at most mealPhotosMax)
  bool adding = false; // a photo being taken or made ready
  late final said = TextEditingController(text: widget.said);
  String problem = '';
  final note = TextEditingController();
  bool showSystem = false;
  MealPhotoResult? result;
  final rows = <_Row>[];
  final gone = <_Row>[]; // removed rows: their fields are let go with the screen
  final answers = <int, String>{}; // question index -> answer
  FoodList? foods;
  late String slot = widget.slot; // where Save puts it: starts as the screen was opened
  late String day = widget.day;
  bool keepMeal = false; // "Save as a usual meal too"
  final mealName = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.original != null) _prepare();
  }

  @override
  void dispose() {
    note.dispose();
    said.dispose();
    mealName.dispose();
    for (final r in [...rows, ...gone]) {
      r.dispose();
    }
    super.dispose();
  }

  Future<void> _prepare() async {
    try {
      final b = await prepareMealPhotoForSend(widget.original!);
      if (!mounted) return;
      setState(() {
        photos.add(b);
        stage = _Stage.preview;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        problem = e is MealPhotoError ? e.message : 'This photo could not be read. Try another photo.';
        stage = _Stage.problem;
      });
    }
  }

  /// Another photo of the same meal (a label, the leftovers): taken or picked, then cleaned like
  /// the first. Nothing is sent: it only joins the send preview.
  Future<void> _addPhoto(bool camera) async {
    if (adding || photos.length >= mealPhotosMax) return;
    setState(() => adding = true);
    try {
      final got = await (camera ? takeMealPhoto() : pickMealPhoto());
      if (got == null || !mounted) return;
      final b = await prepareMealPhotoForSend(got.bytes);
      if (!mounted) return;
      setState(() {
        if (photos.length < mealPhotosMax) photos.add(b);
        if (stage == _Stage.blocked) stage = _Stage.preview;
      });
      final n = photos.length;
      _announce(n == 1 ? 'Photo ready. Check what will be sent, then tap Analyze.' : 'Photo $n added. $n photos will be sent together.');
    } catch (e) {
      if (mounted) toast(context, e is MealPhotoError ? e.message : (camera ? 'The camera app could not be opened. Try a photo from the gallery.' : 'The photo could not be opened.'));
    } finally {
      if (mounted) setState(() => adding = false);
    }
  }

  /// "Open Ask AI settings" on the not-set-up screen; checks again on the way back.
  Future<void> _openSettings() async {
    await openAskAiSettings(context, s);
    if (!mounted) return;
    final why = widget.words ? await wordsBlocker(s) : await photoBlocker(s);
    if (!mounted) return;
    setState(() {
      blockedWhy = why;
      if (why == null && widget.words) stage = _Stage.preview;
    });
    if (why == null) _announce(widget.words ? 'Ask AI is ready. Say what you ate.' : 'Ask AI is ready. Take or pick the photo.');
  }

  String get _noteSent {
    final n = note.text.trim();
    final a = [for (final e in answers.entries) if (e.key < (result?.questions.length ?? 0)) '${result!.questions[e.key].text} ${e.value}'];
    return [if (n.isNotEmpty) n, ...a].join('. ');
  }

  void _problem(String text) {
    if (!mounted) return;
    setState(() {
      problem = text;
      stage = _Stage.problem;
    });
    _announce(text);
  }

  /// TalkBack reads [msg] out (nothing happens without a screen reader).
  void _announce(String msg) {
    if (!mounted) return;
    SemanticsService.sendAnnouncement(View.of(context), msg, Directionality.of(context)).ignore();
  }

  /// A first name for "Save as a usual meal too": the words said, or the first items' names.
  String _mealNameGuess() {
    final w = widget.words
        ? said.text.replaceAll(RegExp(r'\s+'), ' ').trim()
        : [for (final x in rows.take(3)) x.name.text.trim()].where((n) => n.isNotEmpty).join(', ');
    if (w.isEmpty) return '';
    final n = w[0].toUpperCase() + w.substring(1);
    return n.length > 60 ? n.substring(0, 60).trim() : n;
  }

  /// The only send: from the Analyze tap on the preview. Anything that goes wrong (also a
  /// non-AI error such as a bad server address) ends on the problem stage, never an endless spinner.
  Future<void> _analyse() async {
    if (stage == _Stage.analysing) return;
    if (widget.words ? said.text.trim().isEmpty : photos.isEmpty) return;
    setState(() => stage = _Stage.analysing);
    _announce('Asking ${s.settings.ai.host ?? 'your AI'}…');
    try {
      final ai = s.settings.ai;
      final key = await s.secrets.key(ai.kind) ?? '';
      if (!mounted) return;
      final noteSent = _noteSent.isEmpty ? null : _noteSent;
      final r = widget.words
          ? await analyseMealText(ai, said.text, note: noteSent, key: key, client: s.client, slot: slot, modelChoice: s.settings.mealPhotoModel)
          : await analyseMealPhoto(ai, List.of(photos), note: noteSent, key: key, client: s.client, slot: slot, modelChoice: s.settings.mealPhotoModel);
      if (!mounted) return;
      if (!r.ok || r.items.isEmpty) {
        _problem(r.message.isNotEmpty
            ? r.message
            : (widget.words ? 'No food found in what you wrote. Say it another way or type the meal in.' : 'No food found in this photo. Retake it or type the meal in.'));
        return;
      }
      FoodList? list;
      try {
        list = foods ??= await foodListFor(s);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        result = r;
        gone.addAll(rows);
        rows
          ..clear()
          ..addAll([
            // an item with only whole-portion numbers keeps them (its kcal100 of 0 would match the wrong food)
            for (final it in r.items)
              _Row(ai: it, name: it.name, grams: it.grams, match: list == null || it.portionLess ? null : matchFood(list, it.name, kcal100: it.kcal100), on: !it.lowConfidence),
          ]);
        if (mealName.text.trim().isEmpty) mealName.text = _mealNameGuess();
        stage = _Stage.review;
      });
      final n = rows.length;
      _announce('Found $n ${n == 1 ? 'item' : 'items'}. Check ${n == 1 ? 'it' : 'them'}, then save.');
    } catch (_) {
      _problem('${widget.words ? 'Your meal' : 'The photo'} could not be sent. Check Ask AI in Settings (service, model, key or server address), then try again.');
    }
  }

  bool saving = false;

  Future<void> _save() async {
    if (saving) return; // a double tap logs the meal once
    final on = [for (final r in rows) if (r.on && r.g > 0 && r.name.text.trim().isNotEmpty) r];
    if (on.isEmpty) {
      toast(context, 'Tick at least one item with an amount.');
      return;
    }
    final unknown = on.where((r) => r.needsKcal).toList();
    if (unknown.isNotEmpty) {
      toast(context, '${unknown.first.name.text.trim()} is not in the food list: type its calories, or untick it.');
      return;
    }
    final keepName = mealName.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (keepMeal && keepName.isEmpty) {
      toast(context, 'Give the usual meal a name, or turn "Save as a usual meal too" off.');
      return;
    }
    setState(() => saving = true);
    final now = DateTime.now();
    final n = _noteSent;
    final l = [
      for (final r in on)
        MealEntry(
          day: day,
          slot: slot,
          at: now,
          foodId: r.fromList ? entryFoodId(r.match!) : null,
          name: r.name.text.trim(),
          grams: r.g,
          kcal: r.kcal,
          p: r.p,
          c: r.c,
          f: r.f,
          fiber: r.fiber,
          source: widget.words ? 'ai' : 'photo',
          confidence: r.ai?.confidence.clamp(0.0, 1.0).toDouble(),
          note: n.length > 500 ? n.substring(0, 500) : n,
          extra: r.extra,
        ),
    ];
    final what = 'Added ${l.length} ${l.length == 1 ? 'item' : 'items'} from ${widget.words ? 'what you ate' : 'the photo'}';
    try {
      if (!keepMeal) {
        await logWithUndo(context, s, l, what: what);
      } else {
        // logged and kept as a usual meal: one Undo takes back both
        final repo = s.repo.meals;
        final got = l.length == 1 ? [await repo.log(l.single)] : await repo.logAll(l, batch: repo.newBatch());
        final name = keepName.length > 60 ? keepName.substring(0, 60).trim() : keepName;
        SavedMeal? kept;
        try {
          kept = await repo.saveMeal(name, [for (final e in got) SavedItem.ofEntry(e)]);
        } catch (_) {}
        s.foodChanged();
        if (mounted) {
          final k = kept;
          // one snack says both (a toast before it was wiped by the Undo snack at once)
          undoSnack(context, k == null ? '$what. The usual meal could not be saved: save it later from the day\'s meal menu.' : '$what and saved "$name" as a usual meal', () async {
            if (got.length > 1 && got.first.batch != null) {
              await repo.deleteBatch(got.first.batch!);
            } else {
              for (final e in got) {
                await repo.delete(e.id!);
              }
            }
            if (k != null) await repo.deleteSavedMeal(k.id);
            s.foodChanged();
          });
        }
      }
    } catch (e) {
      if (!mounted) return;
      toast(context, e is ArgumentError ? 'Not saved: ${e.message}' : 'Not saved. Try again.');
      setState(() => saving = false);
      return;
    }
    if (mounted) Navigator.maybePop(context); // saving stays on: the screen is closing
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(stage == _Stage.review ? 'Check the items' : (widget.words ? 'What did I eat?' : 'Meal photo'))),
        // each stage gets its own scroll position: the preview opens at its top, not where the review was
        body: SafeArea(child: KeyedSubtree(key: ValueKey(stage), child: _body())),
      );

  Widget _typeInstead() => OutlinedButton.icon(
        key: const Key('photoTypeInstead'),
        icon: const Icon(Icons.edit_note),
        label: const Text('Type it in instead'),
        // what was said comes along, so nothing is typed twice
        onPressed: () => Navigator.pushReplacement(context,
            MaterialPageRoute(builder: (_) => MealAddScreen(s: s, day: day, slot: slot, tab: 3, typed: widget.words ? said.text.replaceAll(RegExp(r'\s+'), ' ').trim() : ''))),
      );

  Widget _body() {
    switch (stage) {
      case _Stage.blocked:
        final why = blockedWhy;
        if (why == null) {
          // set up from here just now: take or pick the photo without going back first
          return ListView(padding: const EdgeInsets.all(16), children: [
            const Text('Ask AI is ready.', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Wrap(spacing: 10, runSpacing: 8, children: [
              FilledButton.icon(key: const Key('photoTakeNow'), icon: const Icon(Icons.photo_camera_outlined), label: const Text('Take the photo'), onPressed: adding ? null : () => _addPhoto(true)),
              OutlinedButton.icon(key: const Key('photoPickNow'), icon: const Icon(Icons.photo_library_outlined), label: const Text('Pick from the gallery'), onPressed: adding ? null : () => _addPhoto(false)),
            ]),
          ]);
        }
        return ListView(padding: const EdgeInsets.all(16), children: [
          Problem([why]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 8, children: [
            FilledButton.icon(key: const Key('photoOpenAiSettings'), icon: const Icon(Icons.settings_outlined), label: const Text('Open Ask AI settings'), onPressed: _openSettings),
            _typeInstead(),
          ]),
        ]);
      case _Stage.preparing:
        return const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(), SizedBox(height: 12), Dim('Making the photo smaller and taking out its location and camera data…')]));
      case _Stage.analysing:
        return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: 12), Dim('Asking ${s.settings.ai.host ?? 'your AI'}…')]));
      case _Stage.problem:
        return ListView(padding: const EdgeInsets.all(16), children: [
          Problem([problem]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 8, children: [
            if (photos.isNotEmpty || widget.words) FilledButton(key: const Key('photoTryAgain'), onPressed: () => setState(() => stage = _Stage.preview), child: const Text('Try again')),
            _typeInstead(),
          ]),
        ]);
      case _Stage.preview:
        return _preview();
      case _Stage.review:
        return _review();
    }
  }

  /// A stage's list with its main buttons fixed at the bottom: never scrolled away, and a few
  /// TalkBack swipes from anywhere.
  Widget _withBar(List<Widget> children, List<Widget> bar, {EdgeInsets padding = const EdgeInsets.all(16)}) => Column(children: [
        Expanded(child: ListView(padding: padding, children: children)),
        Material(
          key: const Key('photoBar'),
          color: Theme.of(context).colorScheme.surface,
          elevation: 3,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: bar),
          ),
        ),
      ]);

  /// Cancel (or back to the items) and Analyze: the only send.
  Widget _sendButtons({required bool ready}) => Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.end, children: [
        if (result != null && rows.isNotEmpty)
          OutlinedButton(key: const Key('photoBackToItems'), onPressed: () => setState(() => stage = _Stage.review), child: const Text('Back to the items'))
        else
          OutlinedButton(onPressed: () => Navigator.maybePop(context), child: const Text('Cancel')),
        FilledButton.icon(key: const Key('photoAnalyze'), icon: const Icon(Icons.auto_awesome), label: const Text('Analyze'), onPressed: ready ? _analyse : null),
      ]);

  /// One photo as it will be sent, with its size and its own cost; more than one can be taken out.
  Widget _photoTile(int i, String perPhoto) {
    final b = photos[i];
    final size = jpegSize(b);
    final many = photos.length > 1;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Semantics(
            label: many ? 'Meal photo ${i + 1} of ${photos.length} as it will be sent' : 'The meal photo as it will be sent',
            image: true,
            child: ConstrainedBox(constraints: BoxConstraints(maxHeight: many ? 200 : 320), child: Image.memory(b, key: Key('photoShown$i'), fit: BoxFit.contain, gaplessPlayback: true)),
          ),
        ),
        Row(children: [
          Expanded(child: Dim('${many ? 'Photo ${i + 1}' : 'The photo'}${size == null ? '' : ', ${size.$1} x ${size.$2} px'} · $perPhoto', size: 13)),
          if (many)
            IconButton(
              key: Key('photoRemove$i'),
              tooltip: 'Take photo ${i + 1} out of this send',
              icon: const Icon(Icons.close),
              onPressed: () {
                setState(() => photos.removeAt(i));
                _announce('Photo ${i + 1} taken out. ${photos.length} ${photos.length == 1 ? 'photo' : 'photos'} will be sent.');
              },
            ),
        ]),
      ]),
    );
  }

  Widget _preview() {
    if (widget.words) return _wordsPreview();
    final ai = s.settings.ai;
    final cfg = mealPhotoConfig(ai, s.settings.mealPhotoModel);
    final perPhoto = mealPhotoCostText(cfg.kind, cfg.model);
    final n = photos.length;
    return _withBar([
      const Text('This is exactly what will be sent', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      Dim('To: ${cfg.host ?? 'your AI'} · ${cfg.model} · $perPhoto', size: 13),
      const SizedBox(height: 8),
      for (var i = 0; i < n; i++) _photoTile(i, perPhoto),
      Dim('${n == 1 ? 'The photo has' : 'The photos have'} no location, no camera data, no name, no phone ID. FightMilk does not keep ${n == 1 ? 'it' : 'them'}.', size: 13),
      if (n < mealPhotosMax) ...[
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: [
          OutlinedButton.icon(key: const Key('photoAddCamera'), icon: const Icon(Icons.photo_camera_outlined), label: const Text('Add a photo'), onPressed: adding ? null : () => _addPhoto(true)),
          OutlinedButton.icon(key: const Key('photoAddGallery'), icon: const Icon(Icons.photo_library_outlined), label: const Text('Add from gallery'), onPressed: adding ? null : () => _addPhoto(false)),
        ]),
        Dim('Up to $mealPhotosMax photos of one meal go in one send, e.g. the plate and its label, or before and after.', size: 12),
      ],
      const SizedBox(height: 8),
      TextField(
        key: const Key('photoNote'),
        controller: note,
        enableIMEPersonalizedLearning: !keyboardHidden,
        maxLength: 200,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: 'Grams or what\'s in it (optional)', hintText: 'e.g. 200 g rice, fried in butter'),
      ),
      Container(
        key: const Key('photoSent'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(8)),
        child: Text(mealUserText(note: _noteSent.isEmpty ? null : _noteSent, slot: slot, photos: n), style: const TextStyle(fontFamily: 'monospace')),
      ),
      InkWell(
        onTap: () => setState(() => showSystem = !showSystem),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(children: [
            Icon(showSystem ? Icons.expand_less : Icons.expand_more, color: C.dim),
            const SizedBox(width: 6),
            Expanded(child: Dim('Also sent: the app\'s instructions for reading a meal photo. Tap to ${showSystem ? 'hide' : 'show'}.')),
          ]),
        ),
      ),
      if (showSystem)
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(8)),
          child: Text(mealSystemFor(cfg), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ),
      const SizedBox(height: 6),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.privacy_tip_outlined, color: C.dim, size: 18),
        const SizedBox(width: 8),
        Expanded(child: Dim(photoPrivacyLine(cfg.kind), size: 13)),
      ]),
    ], [
      // the cost of the WHOLE send, right above the only button that sends
      Dim(mealSendCostText(cfg.kind, cfg.model, n), key: const Key('photoSendCost'), size: 13),
      const SizedBox(height: 6),
      _sendButtons(ready: n > 0 && !adding),
    ]);
  }

  /// "What did I eat?": the box for the meal in words, then exactly what is sent. Nothing goes
  /// out before the Analyze tap.
  Widget _wordsPreview() {
    final cfg = mealPhotoConfig(s.settings.ai, s.settings.mealPhotoModel);
    final ready = said.text.trim().isNotEmpty;
    return _withBar([
      TextField(
        key: const Key('wordsText'),
        controller: said,
        autofocus: said.text.isEmpty,
        enableIMEPersonalizedLearning: !keyboardHidden,
        minLines: 3,
        maxLines: 8,
        maxLength: mealWordsMax,
        textCapitalization: TextCapitalization.sentences,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: 'What did you eat?',
          hintText: 'e.g. two fried eggs, two slices of toast with butter, a large latte',
          helperText: 'Amounts help: a bowl, 2 slices, 330 ml. The keyboard mic works here too.',
          helperMaxLines: 2,
        ),
      ),
      if (result != null && answers.isNotEmpty) ...[
        const SizedBox(height: 4),
        Dim('Your answers go with it: $_noteSent', size: 13),
      ],
      const SizedBox(height: 12),
      const Text('This is exactly what will be sent', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      Dim('To: ${cfg.host ?? 'your AI'} · ${cfg.model} · ${mealWordsCostText(cfg.kind, cfg.model)}', size: 13),
      const SizedBox(height: 8),
      Container(
        key: const Key('wordsSent'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(8)),
        child: Text(ready ? mealWordsText(said.text, note: _noteSent.isEmpty ? null : _noteSent, slot: slot) : 'Nothing yet: say what you ate above.',
            style: const TextStyle(fontFamily: 'monospace')),
      ),
      InkWell(
        onTap: () => setState(() => showSystem = !showSystem),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(children: [
            Icon(showSystem ? Icons.expand_less : Icons.expand_more, color: C.dim),
            const SizedBox(width: 6),
            Expanded(child: Dim('Also sent: the app\'s instructions for working out a meal. Tap to ${showSystem ? 'hide' : 'show'}.')),
          ]),
        ),
      ),
      if (showSystem)
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(8)),
          child: Text(mealWordsSystemFor(cfg), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ),
      const SizedBox(height: 6),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.privacy_tip_outlined, color: C.dim, size: 18),
        const SizedBox(width: 8),
        Expanded(child: Dim(wordsPrivacyLine(cfg.kind), size: 13)),
      ]),
    ], [
      _sendButtons(ready: ready),
    ]);
  }

  Widget _review() {
    final r = result!;
    final hide = s.settings.mealHide;
    var lo = 0.0, hi = 0.0, kc = 0.0, pr = 0.0, ca = 0.0, fa = 0.0;
    for (final x in rows.where((x) => x.on)) {
      lo += x.kcal * (1 - x.spread);
      hi += x.kcal * (1 + x.spread);
      kc += x.kcal;
      pr += x.p;
      ca += x.c;
      fa += x.f;
    }
    final range = '${kcalText(((lo / 10).floor() * 10).toDouble()).replaceAll(' kcal', '')} to ${kcalText(((hi / 10).ceil() * 10).toDouble())}';
    return _withBar(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!hide) Semantics(liveRegion: true, child: Text('About $range', key: const Key('photoRange'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
            if (!hide) Dim('Protein ${gramsText(pr)} · carbs ${gramsText(ca)} · fat ${gramsText(fa)} (best guess ${kcalText(kc)})', size: 13),
            Dim('${widget.words ? 'Portions from words' : 'Photo portions'} are rough: check the amounts. Low-confidence items start unticked.', size: 13),
            if (!widget.words && (!r.usable || r.imageNote.isNotEmpty)) Padding(padding: const EdgeInsets.only(top: 6), child: Dim(r.imageNote.isNotEmpty ? r.imageNote : 'The photo was hard to read.', size: 13)),
          ]),
        ),
      ),
      for (var i = 0; i < r.questions.length && i < 3; i++) _question(i, r.questions[i]),
      if (answers.isNotEmpty)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('photoAskAgain'),
            icon: const Icon(Icons.refresh),
            label: Text(widget.words ? 'Ask again with my answers (sends your words once more)' : (photos.length > 1 ? 'Ask again with my answers (sends the photos once more)' : 'Ask again with my answers (sends the photo once more)')),
            // back to the send preview: it shows the note with the answers, and Analyze sends
            onPressed: () => setState(() => stage = _Stage.preview),
          ),
        ),
      for (var i = 0; i < rows.length; i++) _item(i, rows[i], hide),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const Key('photoAddItem'),
          icon: const Icon(Icons.add),
          label: const Text('Add an item'),
          onPressed: () => setState(() => rows.add(_Row(name: '', grams: 100))),
        ),
      ),
      const SizedBox(height: 8),
      ..._where(),
      SwitchListTile(
        key: const Key('photoKeepMeal'),
        contentPadding: EdgeInsets.zero,
        value: keepMeal,
        onChanged: (v) => setState(() {
          keepMeal = v;
          if (v && mealName.text.trim().isEmpty) mealName.text = _mealNameGuess();
        }),
        title: const Text('Save as a usual meal too'),
        subtitle: const Dim('Then it is one tap next time, under Recent & saved.', size: 12),
      ),
      if (keepMeal)
        TextField(
          key: const Key('photoMealName'),
          controller: mealName,
          enableIMEPersonalizedLearning: !keyboardHidden,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Name of the usual meal'),
        ),
    ], [
      FilledButton(
        key: const Key('photoSave'),
        onPressed: saving ? null : _save,
        child: Text('Save to ${slotLabel[slot]!.toLowerCase()}${day == todayKey() ? '' : ', ${day == addDays(todayKey(), -1) ? 'yesterday' : dayWords(day)}'}'),
      ),
    ]);
  }

  /// Which meal and which day Save puts it in: starts as the screen was opened.
  List<Widget> _where() {
    final t = todayKey();
    final days = [t, addDays(t, -1), if (widget.day != t && widget.day != addDays(t, -1)) widget.day];
    return [
      const Text('Which meal and day', style: TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final sl in mealSlots)
          ChoiceChip(
            key: Key('photoSlot_$sl'),
            avatar: Icon(slotIcon[sl], size: 18),
            label: Text(slotLabel[sl]!),
            selected: slot == sl,
            onSelected: (_) => setState(() => slot = sl),
          ),
      ]),
      const SizedBox(height: 4),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final d in days)
          ChoiceChip(
            key: Key('photoDay_$d'),
            avatar: const Icon(Icons.event, size: 18),
            label: Text(dayWords(d)),
            selected: day == d,
            onSelected: (_) => setState(() => day = d),
          ),
      ]),
    ];
  }

  /// Takes a row off the list, with Undo (its fields live on until the screen closes).
  void _remove(int i) {
    final x = rows[i];
    final from = result; // a new answer in between replaces the rows: no Undo into it
    setState(() => gone.add(rows.removeAt(i)));
    final n = x.name.text.trim();
    undoSnack(context, 'Removed ${n.isEmpty ? 'the item' : n}', () async {
      if (!mounted || !identical(result, from) || !gone.contains(x) || stage != _Stage.review) return;
      setState(() {
        gone.remove(x);
        rows.insert(math.min(i, rows.length), x);
      });
    });
  }

  Widget _question(int i, MealQuestion q) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(q.text, style: const TextStyle(fontWeight: FontWeight.w600)),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final o in q.options)
              ChoiceChip(
                label: Text(o),
                selected: answers[i] == o,
                onSelected: (v) => setState(() => v ? answers[i] = o : answers.remove(i)),
              ),
          ]),
        ]),
      );

  Widget _item(int i, _Row x, bool hide) {
    // an item typed in here: look it up in the food list by its name
    if (x.ai == null && foods != null) {
      final m = x.name.text.trim().isEmpty ? null : matchFood(foods!, x.name.text);
      x.match = m;
      x.useList = m != null;
    }
    final tag = x.fromList ? 'from food list: ${x.match!.name}' : (x.ai != null ? 'AI estimate' : 'not in the food list');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Checkbox(
              key: Key('photoItemOn$i'),
              value: x.on,
              semanticLabel: 'Keep ${x.name.text}',
              onChanged: (v) => setState(() => x.on = v ?? false),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                TextField(
                  key: Key('photoItemName$i'),
                  controller: x.name,
                  enableIMEPersonalizedLearning: !keyboardHidden,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(labelText: 'Food'),
                ),
                TextField(
                  key: Key('photoItemGrams$i'),
                  controller: x.grams,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  enableIMEPersonalizedLearning: !keyboardHidden,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(labelText: 'Amount', suffixText: 'g', helperText: x.ai?.measure.isNotEmpty == true ? 'The AI saw: ${x.ai!.measure}' : null),
                ),
                // not in the food list: its calories are typed, never counted as 0 on the quiet
                if (x.typed && x.name.text.trim().isNotEmpty)
                  TextField(
                    key: Key('photoItemKcal$i'),
                    controller: x.kcalBox,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    enableIMEPersonalizedLearning: !keyboardHidden,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Calories for this amount',
                      suffixText: 'kcal',
                      helperText: 'Not in the food list: type its calories to save it.',
                      helperMaxLines: 2,
                    ),
                  ),
              ]),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Tag(tag, ai: !x.fromList),
              if (!hide) Text('${kcalText(x.kcal)} · P ${gramsText(x.p)} · C ${gramsText(x.c)} · F ${gramsText(x.f)}', style: TextStyle(color: C.dim)),
              if (x.ai?.portionLess == true && !x.fromList) const Dim('The AI gave numbers for the whole portion: type its grams; the numbers stay as the AI said.', size: 12),
              if (x.ai?.lowConfidence == true) const Dim('The AI is unsure about this one.', size: 12),
              if (x.ai?.checkMe == true) const Dim('Check this one: its numbers needed fixing.', size: 12),
              if (x.ai != null && x.match != null)
                TextButton(
                  onPressed: () => setState(() => x.useList = !x.useList),
                  child: Text(x.useList ? 'Use the AI estimate' : 'Use the food list'),
                ),
              IconButton(
                tooltip: 'Remove ${x.name.text}',
                icon: const Icon(Icons.close),
                onPressed: () => _remove(i),
              ),
            ]),
          ),
          // what the AI's numbers assume (brand values are named here), and its note
          if (x.ai != null && (x.ai!.basis.isNotEmpty || x.ai!.notes.isNotEmpty))
            Padding(
              key: Key('photoItemBasis$i'),
              padding: const EdgeInsets.only(left: 12, top: 2),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (x.ai!.basis.isNotEmpty) Dim('The AI assumed: ${x.ai!.basis}', size: 12),
                if (x.ai!.notes.isNotEmpty) Dim('AI note: ${x.ai!.notes}', size: 12),
              ]),
            ),
        ]),
      ),
    );
  }
}
