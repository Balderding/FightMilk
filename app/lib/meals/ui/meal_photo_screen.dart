import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../ai/ai.dart';
import '../../ai/meal_photo.dart';
import '../../ui/app_state.dart';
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

/// The analysis call (tests swap it).
Future<MealPhotoResult> Function(AiConfig c, Uint8List jpeg, {String? note, required String key, required http.Client client, String? slot, String modelChoice}) analyseMealPhoto =
    (c, jpeg, {note, required key, required client, slot, modelChoice = ''}) => analyseMeal(c, jpeg, note: note, key: key, client: client, slot: slot, modelChoice: modelChoice);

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
  Food? match; // the food list's food for this name
  bool useList;
  bool on;
  _Row({this.ai, required String name, required double grams, this.match, this.on = true})
      : name = TextEditingController(text: name),
        grams = TextEditingController(text: grams.round().toString()),
        useList = match != null;

  double get g => readNum(grams.text) ?? 0;
  bool get fromList => useList && match != null;
  double get kcal => fromList ? match!.kcalFor(g) : (ai == null ? 0 : ai!.kcal100 * g / 100);
  double get p => fromList ? match!.proteinFor(g) : (ai == null ? 0 : ai!.p100 * g / 100);
  double get c => fromList ? match!.carbsFor(g) : (ai == null ? 0 : ai!.c100 * g / 100);
  double get f => fromList ? match!.fatFor(g) : (ai == null ? 0 : ai!.f100 * g / 100);
  double get spread => ai?.spread ?? 0.3;

  void dispose() {
    name.dispose();
    grams.dispose();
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
  Uint8List? jpeg;
  late final said = TextEditingController(text: widget.said);
  String problem = '';
  final note = TextEditingController();
  bool showSystem = false;
  MealPhotoResult? result;
  final rows = <_Row>[];
  final gone = <_Row>[]; // removed rows: their fields are let go with the screen
  final answers = <int, String>{}; // question index -> answer
  FoodList? foods;

  @override
  void initState() {
    super.initState();
    if (widget.original != null) _prepare();
  }

  @override
  void dispose() {
    note.dispose();
    said.dispose();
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
        jpeg = b;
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
  }

  /// The only send: from the Analyze tap on the preview. Anything that goes wrong (also a
  /// non-AI error such as a bad server address) ends on the problem stage, never an endless spinner.
  Future<void> _analyse() async {
    if (stage == _Stage.analysing) return;
    if (widget.words ? said.text.trim().isEmpty : jpeg == null) return;
    setState(() => stage = _Stage.analysing);
    try {
      final ai = s.settings.ai;
      final key = await s.secrets.key(ai.kind) ?? '';
      if (!mounted) return;
      final noteSent = _noteSent.isEmpty ? null : _noteSent;
      final r = widget.words
          ? await analyseMealText(ai, said.text, note: noteSent, key: key, client: s.client, slot: widget.slot, modelChoice: s.settings.mealPhotoModel)
          : await analyseMealPhoto(ai, jpeg!, note: noteSent, key: key, client: s.client, slot: widget.slot, modelChoice: s.settings.mealPhotoModel);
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
            for (final it in r.items) _Row(ai: it, name: it.name, grams: it.grams, match: list == null ? null : matchFood(list, it.name, kcal100: it.kcal100), on: !it.lowConfidence),
          ]);
        stage = _Stage.review;
      });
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
    setState(() => saving = true);
    final now = DateTime.now();
    final n = _noteSent;
    final l = [
      for (final r in on)
        MealEntry(
          day: widget.day,
          slot: widget.slot,
          at: now,
          foodId: r.fromList ? entryFoodId(r.match!) : null,
          name: r.name.text.trim(),
          grams: r.g,
          kcal: r.kcal,
          p: r.p,
          c: r.c,
          f: r.f,
          source: widget.words ? 'ai' : 'photo',
          confidence: r.ai?.confidence.clamp(0.0, 1.0).toDouble(),
          note: n.length > 500 ? n.substring(0, 500) : n,
        ),
    ];
    try {
      await logWithUndo(context, s, l, what: 'Added ${l.length} ${l.length == 1 ? 'item' : 'items'} from ${widget.words ? 'what you ate' : 'the photo'}');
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
        body: SafeArea(child: _body()),
      );

  Widget _typeInstead() => OutlinedButton.icon(
        key: const Key('photoTypeInstead'),
        icon: const Icon(Icons.edit_note),
        label: const Text('Type it in instead'),
        onPressed: () => Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => MealAddScreen(s: s, day: widget.day, slot: widget.slot, tab: 3))),
      );

  Widget _body() {
    switch (stage) {
      case _Stage.blocked:
        return ListView(padding: const EdgeInsets.all(16), children: [Problem([widget.blocked!]), const SizedBox(height: 16), _typeInstead()]);
      case _Stage.preparing:
        return const Center(child: Column(mainAxisSize: MainAxisSize.min, children: [CircularProgressIndicator(), SizedBox(height: 12), Dim('Making the photo smaller and taking out its location and camera data…')]));
      case _Stage.analysing:
        return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [const CircularProgressIndicator(), const SizedBox(height: 12), Dim('Asking ${s.settings.ai.host ?? 'your AI'}…')]));
      case _Stage.problem:
        return ListView(padding: const EdgeInsets.all(16), children: [
          Problem([problem]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 8, children: [
            if (jpeg != null || widget.words) FilledButton(key: const Key('photoTryAgain'), onPressed: () => setState(() => stage = _Stage.preview), child: const Text('Try again')),
            _typeInstead(),
          ]),
        ]);
      case _Stage.preview:
        return _preview();
      case _Stage.review:
        return _review();
    }
  }

  Widget _preview() {
    if (widget.words) return _wordsPreview();
    final ai = s.settings.ai;
    final cfg = mealPhotoConfig(ai, s.settings.mealPhotoModel);
    final size = jpegSize(jpeg!);
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('This is exactly what will be sent', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      Dim('To: ${cfg.host ?? 'your AI'} · ${cfg.model} · ${mealPhotoCostText(cfg.kind, cfg.model)}', size: 13),
      const SizedBox(height: 8),
      ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Semantics(
          label: 'The meal photo as it will be sent',
          image: true,
          child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 320), child: Image.memory(jpeg!, fit: BoxFit.contain, gaplessPlayback: true)),
        ),
      ),
      const SizedBox(height: 6),
      Dim('${size == null ? 'The photo' : 'The photo, ${size.$1} x ${size.$2} px'}: no location, no camera data, no name, no phone ID. FightMilk does not keep it.', size: 13),
      const SizedBox(height: 8),
      TextField(
        key: const Key('photoNote'),
        controller: note,
        enableIMEPersonalizedLearning: !keyboardHidden,
        maxLength: 200,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: 'Anything the photo can\'t show (optional)', hintText: 'e.g. fried in butter, a large bowl'),
      ),
      Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: C.card2, borderRadius: BorderRadius.circular(8)),
        child: Text(mealUserText(note: _noteSent.isEmpty ? null : _noteSent, slot: widget.slot), style: const TextStyle(fontFamily: 'monospace')),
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
      const SizedBox(height: 14),
      Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.end, children: [
        if (result != null && rows.isNotEmpty)
          OutlinedButton(key: const Key('photoBackToItems'), onPressed: () => setState(() => stage = _Stage.review), child: const Text('Back to the items'))
        else
          OutlinedButton(onPressed: () => Navigator.maybePop(context), child: const Text('Cancel')),
        FilledButton.icon(key: const Key('photoAnalyze'), icon: const Icon(Icons.auto_awesome), label: const Text('Analyze'), onPressed: _analyse),
      ]),
    ]);
  }

  /// "What did I eat?": the box for the meal in words, then exactly what is sent. Nothing goes
  /// out before the Analyze tap.
  Widget _wordsPreview() {
    final cfg = mealPhotoConfig(s.settings.ai, s.settings.mealPhotoModel);
    final ready = said.text.trim().isNotEmpty;
    return ListView(padding: const EdgeInsets.all(16), children: [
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
        child: Text(ready ? mealWordsText(said.text, note: _noteSent.isEmpty ? null : _noteSent, slot: widget.slot) : 'Nothing yet: say what you ate above.',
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
      const SizedBox(height: 14),
      Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.end, children: [
        if (result != null && rows.isNotEmpty)
          OutlinedButton(key: const Key('photoBackToItems'), onPressed: () => setState(() => stage = _Stage.review), child: const Text('Back to the items'))
        else
          OutlinedButton(onPressed: () => Navigator.maybePop(context), child: const Text('Cancel')),
        FilledButton.icon(key: const Key('photoAnalyze'), icon: const Icon(Icons.auto_awesome), label: const Text('Analyze'), onPressed: ready ? _analyse : null),
      ]),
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
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!hide) Text('About $range', key: const Key('photoRange'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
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
            label: Text(widget.words ? 'Ask again with my answers (sends your words once more)' : 'Ask again with my answers (sends the photo once more)'),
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
      FilledButton(key: const Key('photoSave'), onPressed: saving ? null : _save, child: Text('Save to ${slotLabel[widget.slot]!.toLowerCase()}')),
    ]);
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
              ]),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Tag(tag, ai: !x.fromList),
              if (!hide) Text('${kcalText(x.kcal)} · P ${gramsText(x.p)} · C ${gramsText(x.c)} · F ${gramsText(x.f)}', style: TextStyle(color: C.dim)),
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
                onPressed: () => setState(() => gone.add(rows.removeAt(i))),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
