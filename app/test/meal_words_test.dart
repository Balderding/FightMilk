// "What did I eat?": the meal in the person's own words goes to their AI as text only (no
// photo), in the same JSON shape as a meal photo, with the same reply checks.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart' hide Fake;
import 'package:workout/ai/ai.dart';
import 'package:workout/ai/meal_photo.dart';

import 'meal_photo_test.dart' show Fake, claude, claudeText, goodMeal, local, openAiText;

void main() {
  setUp(forgetServerVision);

  group('the text sent', () {
    test('words, slot and answers; quotes and spaces cleaned; cut to the limit', () {
      expect(mealWordsText('two  eggs\nand "toast"', slot: 'breakfast', note: 'Butter? Yes'),
          'Meal described in words. Meal: breakfast. What the person ate: "two eggs and \'toast\'". More from the person: "Butter? Yes". Units: metric.');
      final long = mealWordsText('a' * (mealWordsMax + 50));
      expect(long, contains('a' * mealWordsMax));
      expect(long, isNot(contains('a' * (mealWordsMax + 1))));
    });

    test('the words prompt: no picture, honest doubt, at most 3 questions; own servers get the shape', () {
      expect(mealWordsSystemPrompt, contains('There is no picture'));
      expect(mealWordsSystemPrompt, contains('per 100 g'));
      expect(mealWordsSystemPrompt, contains('at most 3 questions'));
      expect(mealWordsSystemFor(local), contains('JSON only'));
      expect(mealWordsSystemFor(claude), isNot(contains('JSON only')));
    });

    test('M4: the words prompt takes stated amounts at full size, names brands, and own servers see fiber_g', () {
      expect(mealWordsSystemPrompt, contains('Large servings are often underestimated'));
      expect(mealWordsSystemPrompt, contains('If a brand or restaurant chain is named'));
      expect(mealWordsSystemFor(local), contains('"fiber_g":0'));
    });

    test('cost words per meal', () {
      expect(mealWordsCostText(AiKind.local, 'x'), contains('free'));
      expect(mealWordsCostText(AiKind.claude, 'claude-opus-5-5'), contains('per meal'));
      expect(mealWordsCostText(AiKind.claude, 'unknown-model'), 'cost depends on the model');
    });
  });

  group('requests', () {
    test('Claude: text only, no image, the meal schema at low effort', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      final r = await analyseMealWords(claude, 'rice and grilled chicken', slot: 'lunch', key: 'k', client: f.client('api.anthropic.com'));
      expect(r.status, MealPhotoStatus.ok);
      expect(r.items.length, 2);
      expect(f.posts, 1);
      final b = f.body();
      expect(jsonEncode(b), isNot(contains('"image"')));
      expect(jsonEncode(b), contains('rice and grilled chicken'));
      expect(jsonEncode(b['system']), contains('There is no picture'));
      expect(b['output_config'], {
        'effort': 'low',
        'format': {'type': 'json_schema', 'schema': jsonDecode(jsonEncode(mealSchema))}
      });
    });

    test('own server without vision: words still work (no vision check, no probe)', () async {
      final f = Fake([(_) => openAiText(jsonEncode(goodMeal()))]);
      final r = await analyseMealWords(local, 'a bowl of porridge', key: '', client: f.client('192.168.1.20'));
      expect(r.ok, isTrue);
      expect(f.seen.length, 1); // straight to the chat call
      expect(f.seen.single.url.path, endsWith('/chat/completions'));
    });

    test('on-phone model and the chat app: said plainly, nothing sent', () async {
      final f = Fake([(_) => claudeText('x')]);
      for (final c in const [AiConfig(kind: AiKind.onDevice, model: 'lfm2.5-1.2b-instruct'), AiConfig(kind: AiKind.chatApp, model: 'com.anthropic.claude')]) {
        final r = await analyseMealWords(c, 'eggs', key: '', client: f.client('api.anthropic.com'));
        expect(r.ok, isFalse);
        expect(r.message, cantReadWordsText);
      }
      expect(f.seen, isEmpty);
    });

    test('empty words: nothing sent', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      final r = await analyseMealWords(claude, '   ', key: 'k', client: f.client('api.anthropic.com'));
      expect(r.ok, isFalse);
      expect(f.seen, isEmpty);
    });

    test('bad JSON: a plain error, sent once only', () async {
      final f = Fake([(_) => claudeText('not json {')]);
      final r = await analyseMealWords(claude, 'eggs', key: 'k', client: f.client('api.anthropic.com'));
      expect(r.status, MealPhotoStatus.failed);
      expect(f.posts, 1);
    });

    test('cut off at max_tokens: once more with double the room', () async {
      final f = Fake([(_) => claudeText('{"is_fo', stop: 'max_tokens'), (_) => claudeText(jsonEncode(goodMeal()))]);
      final r = await analyseMealWords(claude, 'eggs', key: 'k', client: f.client('api.anthropic.com'));
      expect(r.ok, isTrue);
      expect(f.posts, 2);
      expect(f.body(1)['max_tokens'], 16000);
    });
  });

  group('M5 check', () {
    test('a described beer: alcohol_g counts at 7 kcal/g, its basis and notes come back', () async {
      final reply = {
        ...goodMeal(),
        'items': [
          {
            'name': 'lager',
            'portion_g': 568,
            'household_measure': '1 pint',
            'per_100g': {'kcal': 43, 'protein_g': 0.5, 'carbs_g': 3.6, 'fat_g': 0},
            'kcal': 244,
            'protein_g': 2.8,
            'carbs_g': 20.4,
            'fat_g': 0,
            'fiber_g': 0,
            'alcohol_g': 22.2,
            'confidence': 0.8,
            'basis': 'Brand X lager, 4 % (published values)',
            'notes': 'Pint as said',
          }
        ],
      };
      final f = Fake([(_) => claudeText(jsonEncode(reply))]);
      final r = await analyseMealWords(claude, 'a pint of Brand X lager', key: 'k', client: f.client('api.anthropic.com'));
      final beer = r.items.single;
      expect(beer.kcal, closeTo(244.24, 0.01));
      expect(beer.flags, isEmpty);
      expect(beer.basis, 'Brand X lager, 4 % (published values)');
      expect(beer.notes, 'Pint as said');
      // the schema sent asks for alcohol_g
      expect(jsonEncode(f.body()['output_config']), contains('alcohol_g'));
      expect(mealWordsSystemFor(local), contains('"alcohol_g":0'));
    });
  });
}
