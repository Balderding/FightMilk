// Meal photos: request shape per service (recorded fake replies, no network), reply repair,
// photo clean-up (no EXIF/XMP/GPS, upright, 1280 px), model choice and cost.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:workout/ai/ai.dart';
import 'package:workout/ai/meal_photo.dart';
import 'package:workout/net/guarded_client.dart';

Map<String, dynamic> goodMeal() => {
      'is_food': true,
      'items': [
        {
          'name': 'white rice, boiled',
          'portion_g': 150,
          'household_measure': '1 cup',
          'per_100g': {'kcal': 130, 'protein_g': 2.7, 'carbs_g': 28.2, 'fat_g': 0.3},
          'kcal': 195,
          'protein_g': 4.05,
          'carbs_g': 42.3,
          'fat_g': 0.45,
          'confidence': 0.7,
          'basis': 'cooked',
          'notes': '',
        },
        {
          'name': 'chicken breast, grilled',
          'portion_g': 120,
          'household_measure': 'palm-sized piece',
          'per_100g': {'kcal': 165, 'protein_g': 31, 'carbs_g': 0, 'fat_g': 3.6},
          'kcal': 198,
          'protein_g': 37.2,
          'carbs_g': 0,
          'fat_g': 4.32,
          'confidence': 0.8,
          'basis': 'skin off',
          'notes': '',
        },
      ],
      'totals': {'kcal': 393, 'protein_g': 41.25, 'carbs_g': 42.3, 'fat_g': 4.77},
      'questions': [
        {
          'text': 'Was it cooked in oil or butter?',
          'options': ['No', 'A little', 'A lot'],
          'item_name': 'chicken breast, grilled',
          'kcal_swing': 120
        }
      ],
      'image_quality': {'usable': true, 'issues': [], 'note': ''},
    };

/// A small JPEG like a phone photo: EXIF with GPS and a turned orientation, an XMP block with
/// a location and a comment. Left half red, right half blue, 40 x 20 before turning.
Uint8List geoJpeg({int w = 40, int h = 20, int orientation = 6}) {
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgb(x, y, x < w ~/ 2 ? 255 : 0, 0, x < w ~/ 2 ? 0 : 255);
    }
  }
  im.exif.imageIfd.orientation = orientation;
  im.exif.imageIfd['Make'] = 'TestPhone GPS';
  im.exif.gpsIfd[0x0001] = img.IfdValueAscii('N');
  im.exif.gpsIfd[0x0002] = img.IfdValueRational(51, 1);
  final j = img.encodeJpg(im, quality: 95);
  final xmp = utf8.encode('http://ns.adobe.com/xap/1.0/\u0000<x:xmpmeta><exif:GPSLatitude>51,30N</exif:GPSLatitude></x:xmpmeta>');
  final com = utf8.encode('taken at home GPS');
  return Uint8List.fromList([
    0xFF, 0xD8, //
    0xFF, 0xE1, (xmp.length + 2) >> 8, (xmp.length + 2) & 0xFF, ...xmp,
    0xFF, 0xFE, (com.length + 2) >> 8, (com.length + 2) & 0xFF, ...com,
    ...j.sublist(2),
  ]);
}

bool hasBytes(List<int> hay, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= hay.length; i++) {
    for (var k = 0; k < needle.length; k++) {
      if (hay[i + k] != needle[k]) continue outer;
    }
    return true;
  }
  return false;
}

/// The JPEG header: everything before the start of scan.
List<int> header(Uint8List b) {
  for (var i = 2; i + 1 < b.length; i++) {
    if (b[i] == 0xFF && b[i + 1] == 0xDA) return b.sublist(0, i);
  }
  return b;
}

final photo = prepareMealPhoto(geoJpeg(w: 64, h: 48, orientation: 1));

/// Fake services. [reply] gives the body for each POST; requests are recorded.
class Fake {
  final List<http.Request> seen = [];
  final List<http.Response Function(http.Request)> replies;
  Fake(this.replies);
  int get posts => seen.where((r) => r.method == 'POST').length;
  http.Client client(String host) => GuardedClient(
      NetGuard(aiHost: host),
      MockClient((r) async {
        seen.add(r);
        final i = seen.length - 1;
        return replies[i < replies.length ? i : replies.length - 1](r);
      }));
  Map<String, dynamic> body([int i = -1]) => jsonDecode(seen[i < 0 ? seen.length + i : i].body) as Map<String, dynamic>;
}

http.Response claudeText(String t, {String stop = 'end_turn'}) => http.Response(
    jsonEncode({
      'stop_reason': stop,
      'content': [
        {'type': 'text', 'text': t}
      ]
    }),
    200);
http.Response openAiText(String t, {String finish = 'stop'}) => http.Response(
    jsonEncode({
      'choices': [
        {
          'finish_reason': finish,
          'message': {'content': t}
        }
      ]
    }),
    200);
http.Response geminiText(String t, {String finish = 'STOP'}) => http.Response(
    jsonEncode({
      'candidates': [
        {
          'finishReason': finish,
          'content': {
            'parts': [
              {'text': t}
            ]
          }
        }
      ]
    }),
    200);

const claude = AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5');
const local = AiConfig(kind: AiKind.local, model: 'qwen-vl', baseUrl: 'http://192.168.1.20:8081');

void walk(Object? o, void Function(Map m) f) {
  if (o is Map) {
    f(o);
    for (final v in o.values) {
      walk(v, f);
    }
  } else if (o is List) {
    for (final v in o) {
      walk(v, f);
    }
  }
}

void main() {
  setUp(forgetServerVision);

  group('schema', () {
    test('strict: every field required, nothing nullable, no ranges, no reasoning field', () {
      var objects = 0;
      walk(mealSchema, (m) {
        for (final k in const ['minimum', 'maximum', 'exclusiveMinimum', 'exclusiveMaximum', 'minLength', 'maxLength', 'minItems', 'maxItems', 'pattern', 'format', 'anyOf', 'oneOf', 'allOf']) {
          expect(m.containsKey(k), isFalse, reason: 'has $k');
        }
        if (m['type'] is List) fail('a union type');
        if (m['type'] == 'object') {
          objects++;
          expect(m['additionalProperties'], false);
          expect((m['required'] as List).toSet(), (m['properties'] as Map).keys.toSet());
        }
        if (m['properties'] is Map) {
          for (final k in (m['properties'] as Map).keys) {
            expect('$k'.toLowerCase().contains('reason'), isFalse);
          }
        }
      });
      expect(objects, 6);
      expect(jsonEncode(mealSchema), jsonEncode(mealSchema)); // one fixed shape (grammar cache)
    });
    test('the prompt asks for honest doubt, per-100 g values and at most 3 questions', () {
      expect(mealSystemPrompt, contains('honest uncertainty'));
      expect(mealSystemPrompt, contains('per 100 g'));
      expect(mealSystemPrompt, contains('at most 3 questions'));
      expect(mealSystemPrompt.toLowerCase(), isNot(contains('step by step')));
      expect(mealUserText(note: 'half "eaten"', slot: 'lunch'), 'Meal photo. Meal: lunch. Note from the person: "half \'eaten\'". Units: metric.');
      expect(mealSystemFor(local), contains('JSON only'));
      expect(mealSystemFor(claude), mealSystemPrompt);
    });
    test('M4: each item asks for fibre (required in the schema, in the shape hint), not the totals', () {
      final item = (((mealSchema['properties'] as Map)['items'] as Map)['items'] as Map);
      expect((item['required'] as List), contains('fiber_g'));
      expect((item['properties'] as Map)['fiber_g'], containsPair('type', 'number'));
      expect(((mealSchema['properties'] as Map)['totals'] as Map)['required'], isNot(contains('fiber_g')));
      expect(mealShapeHint, contains('"fiber_g":0'));
      expect(jsonDecode(mealShapeHint.substring(mealShapeHint.indexOf('{'))), isA<Map>()); // the hint is still valid JSON
    });
    test('M4: big servings and brands: both prompts say so', () {
      for (final p in [mealSystemPrompt, mealWordsSystemPrompt]) {
        expect(p, contains('Large servings are often underestimated'));
        expect(p, contains('use its published values and say so in basis'));
      }
      expect(mealSystemPrompt, contains('how much of the plate the food covers'));
      expect(mealWordsSystemPrompt, contains('take the amounts they state'));
    });
  });

  group('requests per service', () {
    test('Claude: image first, opus-5-5 at low effort, version, fallback beta, schema', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      final r = await analyseMeal(claude, photo, note: 'lunch', key: 'k', client: f.client('api.anthropic.com'));
      expect(r.status, MealPhotoStatus.ok);
      final s = f.seen.single;
      expect(s.url.toString(), 'https://api.anthropic.com/v1/messages');
      expect(s.headers['anthropic-version'], '2026-10-21');
      expect(s.headers['anthropic-beta'], 'server-side-fallback-2026-07-01');
      final b = f.body();
      expect(b['model'], 'claude-opus-5-5');
      expect(b['max_tokens'], 8000);
      expect(b['fallbacks'], 'default');
      expect(b['output_config'], {
        'effort': 'low',
        'format': {'type': 'json_schema', 'schema': jsonDecode(jsonEncode(mealSchema))}
      });
      expect(b.containsKey('thinking'), isFalse);
      final content = ((b['messages'] as List).single as Map)['content'] as List;
      expect(content.first['type'], 'image');
      expect(content.first['source'], {'type': 'base64', 'media_type': 'image/jpeg', 'data': base64Encode(photo)});
      expect(content.last, {'type': 'text', 'text': 'Meal photo. Note from the person: "lunch". Units: metric.'});
    });
    test('Claude Haiku 5.5 gets effort but no server-side fallback; Sonnet keeps it', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      await analyseMeal(claude, photo, key: 'k', client: f.client('api.anthropic.com'), modelChoice: 'claude-haiku-5-5');
      expect(f.body()['model'], 'claude-haiku-5-5');
      expect((f.body()['output_config'] as Map)['effort'], 'low');
      expect(f.body().containsKey('fallbacks'), isFalse);
      expect(f.seen.last.headers.containsKey('anthropic-beta'), isFalse);
      await analyseMeal(claude, photo, key: 'k', client: f.client('api.anthropic.com'), modelChoice: 'claude-sonnet-5-5');
      expect(f.body()['model'], 'claude-sonnet-5-5');
      expect(f.body()['fallbacks'], 'default');
      expect(claudeEffortModels, contains('claude-haiku-5-5'));
      expect(claudeFallbackModels, isNot(contains('claude-haiku-5-5')));
    });
    test('OpenAI: data URL image first, strict schema named meal, low reasoning', () async {
      final f = Fake([(_) => openAiText(jsonEncode(goodMeal()))]);
      final cfg = AiConfig(kind: AiKind.openai, model: defaultModel[AiKind.openai]!);
      final r = await analyseMeal(cfg, photo, key: 'k', client: f.client('api.openai.com'));
      expect(r.ok, isTrue);
      final b = f.body();
      expect(b['model'], 'gpt-5.6-luna');
      final user = (b['messages'] as List)[1] as Map;
      final c = user['content'] as List;
      expect(c.first, {
        'type': 'image_url',
        'image_url': {'url': 'data:image/jpeg;base64,${base64Encode(photo)}', 'detail': 'high'}
      });
      expect(c.last['type'], 'text');
      expect(b['response_format'], {
        'type': 'json_schema',
        'json_schema': {'name': 'meal', 'strict': true, 'schema': jsonDecode(jsonEncode(mealSchema))}
      });
      expect(b['reasoning_effort'], 'low');
    });
    test('OpenAI: an older model gets no reasoning_effort', () async {
      final f = Fake([(_) => openAiText(jsonEncode(goodMeal()))]);
      await analyseMeal(const AiConfig(kind: AiKind.openai, model: 'gpt-4.1'), photo, key: 'k', client: f.client('api.openai.com'));
      expect(f.body().containsKey('reasoning_effort'), isFalse);
    });
    test('Gemini: inline_data first, responseJsonSchema, thinking level on Gemini 3+', () async {
      final f = Fake([(_) => geminiText(jsonEncode(goodMeal()))]);
      final cfg = AiConfig(kind: AiKind.gemini, model: defaultModel[AiKind.gemini]!);
      final r = await analyseMeal(cfg, photo, key: 'k', client: f.client('generativelanguage.googleapis.com'));
      expect(r.ok, isTrue);
      expect(f.seen.single.url.path, '/v1beta/models/gemini-3.5-flash-lite:generateContent');
      final b = f.body();
      final parts = ((b['contents'] as List).single as Map)['parts'] as List;
      expect(parts.first, {
        'inline_data': {'mime_type': 'image/jpeg', 'data': base64Encode(photo)}
      });
      expect(parts.last['text'], startsWith('Meal photo.'));
      final g = b['generationConfig'] as Map;
      expect(g['responseMimeType'], 'application/json');
      expect(g['responseJsonSchema'], jsonDecode(jsonEncode(mealSchema)));
      expect(g['thinkingConfig'], {'thinkingLevel': 'LOW'});
      expect(g['maxOutputTokens'], 8000);
    });
    test('Gemini 2.5 gets no thinking level; text requests now send their schema too', () async {
      final f = Fake([(_) => geminiText('{}')]);
      final p = providerFor(const AiConfig(kind: AiKind.gemini, model: 'gemini-2.5-flash-lite'), 'k', f.client('generativelanguage.googleapis.com'));
      await p.complete('s', 'u', schema: {'type': 'object'}, effort: 'low');
      final g = f.body()['generationConfig'] as Map;
      expect(g['responseJsonSchema'], {'type': 'object'});
      expect(g.containsKey('thinkingConfig'), isFalse);
      await p.complete('s', 'u'); // plain text: no generationConfig at all, as before
      expect(f.body().containsKey('generationConfig'), isFalse);
    });
    test('defaults: the shut-down and deprecated models are replaced', () {
      expect(defaultModel[AiKind.gemini], 'gemini-3.5-flash-lite');
      expect(defaultModel[AiKind.openai], 'gpt-5.6-luna');
      expect(defaultModel[AiKind.claude], 'claude-opus-5-5');
    });
    test('text requests keep their old shape (string content, medium effort, name workout)', () async {
      final f = Fake([(_) => claudeText('hi')]);
      await providerFor(claude, 'k', f.client('api.anthropic.com')).complete('s', 'u');
      expect(((f.body()['messages'] as List).single as Map)['content'], 'u');
      expect((f.body()['output_config'] as Map)['effort'], 'medium');
      final o = Fake([(_) => openAiText('{}')]);
      await providerFor(const AiConfig(kind: AiKind.openai, model: 'gpt-5.6-luna'), 'k', o.client('api.openai.com')).complete('s', 'u', schema: {'type': 'object'});
      expect(((o.body()['response_format'] as Map)['json_schema'] as Map)['name'], 'workout');
      expect(o.body().containsKey('reasoning_effort'), isFalse);
      expect(((o.body()['messages'] as List)[1] as Map)['content'], 'u');
    });
  });

  group('own server', () {
    test('a vision model (llama-server /props) gets the photo; asked only once', () async {
      final f = Fake([
        (r) => r.url.path == '/props' ? http.Response(jsonEncode({'modalities': {'vision': true, 'audio': false}}), 200) : openAiText(jsonEncode(goodMeal())),
      ]);
      final c = f.client('192.168.1.20');
      expect((await analyseMeal(local, photo, key: '', client: c)).ok, isTrue);
      expect((await analyseMeal(local, photo, key: '', client: c)).ok, isTrue);
      expect(f.seen.where((r) => r.url.path == '/props').length, 1);
      final post = f.seen.lastWhere((r) => r.method == 'POST');
      expect(post.url.toString(), 'http://192.168.1.20:8081/v1/chat/completions');
      final b = jsonDecode(post.body) as Map;
      expect(b.containsKey('response_format'), isFalse);
      expect(((b['messages'] as List)[0] as Map)['content'], contains('JSON only'));
      expect((((b['messages'] as List)[1] as Map)['content'] as List).first['type'], 'image_url');
    });
    test('a text-only model: said plainly, nothing sent', () async {
      final f = Fake([(r) => http.Response(jsonEncode({'modalities': {'vision': false}}), 200)]);
      final r = await analyseMeal(local, photo, key: '', client: f.client('192.168.1.20'));
      expect(r.status, MealPhotoStatus.cantSeePhotos);
      expect(r.message, serverCantSeeText);
      expect(f.posts, 0);
    });
    test('/v1/models input_modalities', () async {
      final f = Fake([
        (r) => switch (r.url.path) {
              '/props' => http.Response('not found', 404),
              '/v1/models' => http.Response(
                  jsonEncode({
                    'data': [
                      {
                        'id': 'qwen-vl',
                        'architecture': {
                          'input_modalities': ['text']
                        }
                      },
                      {
                        'id': 'other',
                        'architecture': {
                          'input_modalities': ['text', 'image']
                        }
                      }
                    ]
                  }),
                  200),
              _ => openAiText(jsonEncode(goodMeal())),
            }
      ]);
      expect(await serverSeesImages(local, f.client('192.168.1.20')), isFalse);
    });
    test('unknown server: the red-square probe decides', () async {
      Fake probe(http.Response Function(http.Request) post) => Fake([(r) => r.method == 'GET' ? http.Response('nope', 404) : post(r)]);
      final blue = probe((_) => openAiText('Blue'));
      expect((await analyseMeal(local, photo, key: '', client: blue.client('192.168.1.20'))).status, MealPhotoStatus.cantSeePhotos);
      final probeBody = blue.body(-1);
      expect(((probeBody['messages'] as List)[1] as Map)['content'], isA<List>());
      forgetServerVision();
      final refused = probe((_) => http.Response(jsonEncode({'error': 'image input is not supported'}), 400));
      expect((await analyseMeal(local, photo, key: '', client: refused.client('192.168.1.20'))).status, MealPhotoStatus.cantSeePhotos);
      forgetServerVision();
      var n = 0;
      final red = probe((_) => n++ == 0 ? openAiText('Red.') : openAiText(jsonEncode(goodMeal())));
      expect((await analyseMeal(local, photo, key: '', client: red.client('192.168.1.20'))).ok, isTrue);
    });
    test('on-phone model and the chat app cannot see photos', () async {
      final f = Fake([(_) => claudeText('x')]);
      for (final c in const [AiConfig(kind: AiKind.onDevice, model: 'lfm2.5-1.2b-instruct'), AiConfig(kind: AiKind.chatApp, model: 'com.anthropic.claude')]) {
        final r = await analyseMeal(c, photo, key: '', client: f.client('api.anthropic.com'));
        expect(r.status, MealPhotoStatus.cantSeePhotos);
        expect(r.message, contains('type the meal'));
      }
      expect(f.seen, isEmpty);
      expect(mealModelChoices(const AiConfig(kind: AiKind.onDevice, model: 'x')), isEmpty);
    });
  });

  group('bad replies', () {
    test('bad JSON: a plain error, and the photo is NOT sent a second time on its own', () async {
      final f = Fake([(_) => claudeText('Sorry, here is the meal: rice'), (_) => claudeText(jsonEncode(goodMeal()))]);
      final r1 = await analyseMeal(claude, photo, key: 'k', client: f.client('api.anthropic.com'));
      expect(r1.status, MealPhotoStatus.failed);
      expect(f.posts, 1);
      final g = Fake([(_) => claudeText('not json {')]);
      final r = await analyseMeal(claude, photo, key: 'k', client: g.client('api.anthropic.com'));
      expect(r.status, MealPhotoStatus.failed);
      expect(r.message, contains('could not be read'));
      expect(g.posts, 1);
    });
    test('JSON in a code fence with chatter around it', () {
      final r = MealPhotoResult.parse('Here you go:\n```json\n${jsonEncode(goodMeal())}\n```\nEnjoy!');
      expect(r.ok, isTrue);
      expect(r.items.length, 2);
    });
    test('refusals per service become plain errors', () async {
      final c = Fake([(_) => http.Response(jsonEncode({'stop_reason': 'refusal', 'content': []}), 200)]);
      expect((await analyseMeal(claude, photo, key: 'k', client: c.client('api.anthropic.com'))).message, contains('declined'));
      final o = Fake([
        (_) => http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'stop',
                  'message': {'content': null, 'refusal': "I can't help with that."}
                }
              ]
            }),
            200)
      ]);
      expect((await analyseMeal(const AiConfig(kind: AiKind.openai, model: 'gpt-5.6-luna'), photo, key: 'k', client: o.client('api.openai.com'))).message, contains('declined'));
      final g = Fake([(_) => geminiText('', finish: 'SAFETY')]);
      const gem = AiConfig(kind: AiKind.gemini, model: 'gemini-3.5-flash-lite');
      expect((await analyseMeal(gem, photo, key: 'k', client: g.client('generativelanguage.googleapis.com'))).message, contains('declined'));
      final g2 = Fake([(_) => http.Response(jsonEncode({'promptFeedback': {'blockReason': 'SAFETY'}}), 200)]);
      expect((await analyseMeal(gem, photo, key: 'k', client: g2.client('generativelanguage.googleapis.com'))).status, MealPhotoStatus.failed);
    });
    test('cut off at max_tokens: once more with double the room, then "too long"', () async {
      final f = Fake([(_) => claudeText('{"is_food": tr', stop: 'max_tokens'), (_) => claudeText(jsonEncode(goodMeal()))]);
      expect((await analyseMeal(claude, photo, key: 'k', client: f.client('api.anthropic.com'))).ok, isTrue);
      expect(f.body(0)['max_tokens'], 8000);
      expect(f.body(1)['max_tokens'], 16000);
      final g = Fake([(_) => claudeText('{', stop: 'max_tokens')]);
      final r = await analyseMeal(claude, photo, key: 'k', client: g.client('api.anthropic.com'));
      expect(r.message, contains('too long'));
      final o = Fake([(_) => openAiText('{"is', finish: 'length')]);
      expect((await analyseMeal(const AiConfig(kind: AiKind.openai, model: 'gpt-5.6-luna'), photo, key: 'k', client: o.client('api.openai.com'))).message, contains('too long'));
      final ge = Fake([(_) => geminiText('{"is', finish: 'MAX_TOKENS')]);
      expect((await analyseMeal(const AiConfig(kind: AiKind.gemini, model: 'gemini-3.8-flash'), photo, key: 'k', client: ge.client('generativelanguage.googleapis.com'))).message, contains('too long'));
    });
    test('a wrong key is a plain message, not a crash', () async {
      final f = Fake([(_) => http.Response('{"error":{"message":"invalid x-api-key"}}', 401)]);
      final r = await analyseMeal(claude, photo, key: 'k', client: f.client('api.anthropic.com'));
      expect(r.status, MealPhotoStatus.failed);
      expect(r.message, contains('API key'));
    });
  });

  group('repair and recompute', () {
    test('a good reply: numbers worked out by the app, totals are the sum', () {
      final r = MealPhotoResult.parse(jsonEncode(goodMeal()));
      expect(r.ok, isTrue);
      final rice = r.items.first;
      expect(rice.kcal, closeTo(195, 0.01));
      expect(rice.c, closeTo(42.3, 0.01));
      expect(rice.flags, isEmpty);
      expect(r.kcal, closeTo(393, 0.01));
      expect(r.protein, closeTo(41.25, 0.01));
      expect(r.totalsMismatch, isFalse);
      final (lo, hi) = r.kcalRange;
      expect(lo, lessThan(393));
      expect(hi, greaterThan(393));
      expect(r.questions.single.options, ['No', 'A little', 'A lot']);
      expect(rice.withGrams(300).kcal, closeTo(390, 0.01));
    });
    test('wrong totals and wrong item sums: the app sums itself and marks the item', () {
      final m = goodMeal();
      (m['totals'] as Map)['kcal'] = 9999;
      ((m['items'] as List).first as Map)['kcal'] = 500; // 130 x 150 / 100 = 195
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.items.first.kcal, closeTo(195, 0.01));
      expect(r.items.first.flags, contains(MealFlag.math));
      expect(r.kcal, closeTo(393, 0.01));
      expect(r.modelKcal, 9999);
      expect(r.totalsMismatch, isTrue);
    });
    test('kcal that does not fit 4P + 4C + 9F is set from the macros', () {
      final m = goodMeal();
      final it = (m['items'] as List).first as Map;
      it['per_100g'] = {'kcal': 50, 'protein_g': 20, 'carbs_g': 0, 'fat_g': 10}; // 4*20 + 9*10 = 170
      it['portion_g'] = 100;
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.items.first.kcal100, 170);
      expect(r.items.first.kcal, 170);
      expect(r.items.first.flags, contains(MealFlag.energy));
    });
    test('missing fields: defaults, per-100 g from the item, unnamed items dropped', () {
      final r = MealPhotoResult.parse(jsonEncode({
        'items': [
          {'name': 'banana', 'portion_g': 120, 'kcal': 107, 'protein_g': 1.3, 'carbs_g': 27.6, 'fat_g': 0.4},
          {'portion_g': 50, 'kcal': 100},
          'junk',
          {'name': 'toast'},
        ],
      }));
      expect(r.ok, isTrue);
      expect(r.items.map((x) => x.name), ['banana', 'toast']);
      final b = r.items.first;
      expect(b.kcal100, closeTo(107 / 1.2, 0.01));
      expect(b.kcal, closeTo(107, 0.01));
      expect(b.confidence, 0.3);
      expect(b.checkMe, isTrue);
      expect(b.flags, contains(MealFlag.missing));
      final t = r.items.last;
      expect(t.grams, 0);
      expect(t.flags, containsAll([MealFlag.missing, MealFlag.portion]));
      expect(r.questions, isEmpty);
      expect(r.usable, isTrue);
      expect(r.repairs, containsAll(['missing is_food', 'missing totals', 'item without a name dropped']));
    });
    test('negatives become 0, confidence goes to 0..1, odd portions are marked not changed', () {
      final m = goodMeal();
      final a = (m['items'] as List)[0] as Map;
      final b = (m['items'] as List)[1] as Map;
      a['per_100g'] = {'kcal': 130, 'protein_g': -2.7, 'carbs_g': 28.2, 'fat_g': 0.3};
      a['confidence'] = 85;
      b['confidence'] = -0.2;
      b['portion_g'] = 2500;
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.items[0].p100, 0);
      expect(r.items[0].flags, contains(MealFlag.negative));
      expect(r.items[0].confidence, closeTo(0.85, 1e-9));
      expect(r.items[1].confidence, 0);
      expect(r.items[1].lowConfidence, isTrue);
      expect(r.items[1].grams, 2500);
      expect(r.items[1].flags, contains(MealFlag.portion));
      final neg = MealPhotoResult.parse(jsonEncode({
        'is_food': true,
        'items': [
          {'name': 'x', 'portion_g': -50, 'per_100g': {'kcal': 100, 'protein_g': 5, 'carbs_g': 10, 'fat_g': 4}, 'confidence': 0.5}
        ]
      }));
      expect(neg.items.single.grams, 0);
      expect(neg.items.single.kcal, 0);
      expect(neg.items.single.flags, containsAll([MealFlag.negative, MealFlag.portion]));
    });
    test('impossible per-100 g values are fixed and marked', () {
      final m = goodMeal();
      final a = (m['items'] as List)[0] as Map;
      a['per_100g'] = {'kcal': 1200, 'protein_g': 10, 'carbs_g': 20, 'fat_g': 10}; // 210 from macros
      final b = (m['items'] as List)[1] as Map;
      b['per_100g'] = {'kcal': 600, 'protein_g': 60, 'carbs_g': 60, 'fat_g': 30}; // 150 g in 100 g
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.items[0].kcal100, 210);
      expect(r.items[0].flags, contains(MealFlag.per100));
      final x = r.items[1];
      expect(x.p100 + x.c100 + x.f100, closeTo(100, 1e-9));
      expect(x.kcal100, lessThanOrEqualTo(900));
      expect(x.flags, contains(MealFlag.per100));
    });
    test('M4 fibre: read per item, follows the amount, optional for old replies', () {
      final m = goodMeal();
      ((m['items'] as List)[0] as Map)['fiber_g'] = 0.6; // 150 g rice
      ((m['items'] as List)[1] as Map)['fiber_g'] = -3; // a negative becomes 0
      final r = MealPhotoResult.parse(jsonEncode(m));
      final rice = r.items[0];
      expect(rice.fiber, closeTo(0.6, 1e-9));
      expect(rice.fiber100, closeTo(0.4, 1e-9));
      expect(rice.flags, isEmpty); // fibre is not a required field for the checks
      expect(rice.withGrams(300).fiber, closeTo(1.2, 1e-9));
      expect(r.items[1].fiber, 0);
      expect(r.items[1].flags, contains(MealFlag.negative));
      // an old reply without fibre still parses, with no fibre and no "check me"
      final old = MealPhotoResult.parse(jsonEncode(goodMeal()));
      expect(old.items.first.fiber, isNull);
      expect(old.items.first.fiber100, isNull);
      expect(old.items.first.withGrams(200).fiber, isNull);
      expect(old.items.first.flags, isEmpty);
      // more fibre than the portion weighs is cut to the portion
      final m2 = goodMeal();
      ((m2['items'] as List)[0] as Map)['fiber_g'] = 400;
      expect(MealPhotoResult.parse(jsonEncode(m2)).items.first.fiber, closeTo(150, 1e-9));
    });
    test('questions: at most 3, biggest swing first, one-tap options', () {
      final m = goodMeal();
      m['questions'] = [
        for (final (t, s) in const [('sauce?', 80), ('oil?', 120), ('drink?', 150), ('bread?', 30)])
          {'text': t, 'options': ['Yes', 'No'], 'item_name': '', 'kcal_swing': s},
        {'text': 'ate all?', 'options': [], 'item_name': '', 'kcal_swing': -200},
        {'text': '', 'options': ['a', 'b'], 'item_name': '', 'kcal_swing': 999},
      ];
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.questions.map((q) => q.text), ['ate all?', 'drink?', 'oil?']);
      expect(r.questions.first.options, ['Yes', 'No']);
      expect(r.questions.first.kcalSwing, 200);
    });
    test('no food, or nothing readable: a plain message with the photo problems', () {
      final r = MealPhotoResult.parse(jsonEncode({...goodMeal(), 'is_food': false}));
      expect(r.status, MealPhotoStatus.notFood);
      expect(r.items, isEmpty);
      final r2 = MealPhotoResult.parse(jsonEncode({
        ...goodMeal(),
        'items': [],
        'image_quality': {
          'usable': false,
          'issues': ['BLURRY', 'Too_Dark', 'made_up'],
          'note': 'very dark'
        }
      }));
      expect(r2.status, MealPhotoStatus.notFood);
      expect(r2.imageIssues, ['blurry', 'too_dark']);
      expect(r2.message, contains('blurry, too dark'));
      expect(r2.usable, isFalse);
      expect(MealPhotoResult.parse('[1,2]').status, MealPhotoStatus.failed);
    });
  });

  group('the photo', () {
    test('a geotagged phone photo really has the metadata (the test sample is honest)', () {
      final raw = geoJpeg();
      expect(hasBytes(raw, [0xFF, 0xE1]), isTrue);
      expect(hasBytes(header(raw), ascii.encode('GPS')), isTrue);
      final d = img.decodeJpg(raw)!;
      expect(d.exif.gpsIfd.data, isNotEmpty);
      expect(hasJpegMetadata(raw), isTrue);
    });
    test('cleaned: no APP1 (EXIF/XMP), no GPS, no comment, turned upright', () {
      final out = prepareMealPhoto(geoJpeg());
      expect(hasBytes(out, [0xFF, 0xE1]), isFalse);
      expect(hasBytes(header(out), ascii.encode('GPS')), isFalse);
      expect(hasBytes(header(out), ascii.encode('Exif')), isFalse);
      expect(hasBytes(header(out), ascii.encode('adobe')), isFalse);
      expect(hasBytes(out, [0xFF, 0xFE]), isFalse);
      expect(hasJpegMetadata(out), isFalse);
      final d = img.decodeJpg(out)!;
      expect(d.exif.isEmpty, isTrue);
      // orientation 6 = turn 90 degrees clockwise: 40 x 20 becomes 20 x 40, the red left half on top
      expect((d.width, d.height), (20, 40));
      expect(jpegSize(out), (20, 40));
      final top = d.getPixel(10, 5), bottom = d.getPixel(10, 34);
      expect(top.r, greaterThan(180));
      expect(top.b, lessThan(80));
      expect(bottom.b, greaterThan(180));
      expect(bottom.r, lessThan(80));
    });
    test('1280 px long edge, small photos stay their size, token estimate', () {
      final big = prepareMealPhoto(geoJpeg(w: 1400, h: 1050, orientation: 1));
      expect(jpegSize(big), (1280, 960));
      expect(hasBytes(big, [0xFF, 0xE1]), isFalse);
      expect(claudeImageTokens(1280, 960), 1610); // ceil(1280/28) * ceil(960/28) = 46 * 35
      final tall = prepareMealPhoto(geoJpeg(w: 1050, h: 1400, orientation: 1));
      expect(jpegSize(tall), (960, 1280));
      expect(jpegSize(prepareMealPhoto(geoJpeg(w: 64, h: 48, orientation: 1))), (64, 48));
      expect(claudeImageTokens(5000, 5000), 4784);
    });
    test('a PNG works too; something that is not a picture is a plain error', () {
      final png = img.encodePng(img.Image(width: 30, height: 10));
      expect(jpegSize(prepareMealPhoto(png)), (30, 10));
      expect(() => prepareMealPhoto(Uint8List.fromList(utf8.encode('hello'))), throwsA(isA<MealPhotoError>()));
    });
    test('the send strips again: a raw photo never leaves with its metadata', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      await analyseMeal(claude, geoJpeg(), key: 'k', client: f.client('api.anthropic.com'));
      final content = ((f.body()['messages'] as List).single as Map)['content'] as List;
      final sent = base64Decode(content.first['source']['data'] as String);
      expect(hasBytes(sent, [0xFF, 0xE1]), isFalse);
      expect(hasBytes(header(sent), ascii.encode('GPS')), isFalse);
    });
  });

  group('model choice and cost', () {
    test('Claude: same model (opus, low), Sonnet, Haiku, each with its cost', () {
      final ch = mealModelChoices(claude);
      expect(ch.map((c) => c.id), ['', 'claude-sonnet-5-5', 'claude-haiku-5-5']);
      expect(ch[0].cost, 'about 3.4 US cents per photo');
      expect(ch[1].cost, 'about 1.7 US cents per photo');
      expect(ch[2].cost, 'under 0.1 US cents per photo');
      expect(mealPhotoCostUsd(AiKind.claude, 'claude-haiku-5-5'), closeTo(0.00085, 0.00001));
      expect(mealModelChoices(const AiConfig(kind: AiKind.claude, model: 'claude-sonnet-5-5')).map((c) => c.id), ['', 'claude-haiku-5-5']);
      expect(mealPhotoConfig(claude, '').model, 'claude-opus-5-5');
      expect(mealPhotoConfig(claude, 'claude-haiku-5-5').model, 'claude-haiku-5-5');
      expect(mealPhotoConfig(claude, 'something-else').model, 'claude-opus-5-5');
      expect(mealPhotoEffort, 'low');
    });
    test('other services: their own model; own server is free; unknown models say so', () {
      final o = mealModelChoices(const AiConfig(kind: AiKind.openai, model: 'gpt-5.6-luna'));
      expect(o.single.cost, 'about 0.2 US cents per photo');
      expect(mealPhotoConfig(const AiConfig(kind: AiKind.openai, model: 'gpt-5.6-luna'), 'claude-haiku-5-5').model, 'gpt-5.6-luna');
      expect(mealModelChoices(const AiConfig(kind: AiKind.gemini, model: 'gemini-3.5-flash-lite')).single.cost, 'about 0.4 US cents per photo');
      expect(mealModelChoices(local).single.cost, 'free: your own server');
      expect(mealModelChoices(const AiConfig(kind: AiKind.openai, model: 'my-model')).single.cost, 'cost depends on the model');
    });
  });

  group('M5 check', () {
    Map<String, dynamic> one(Map<String, dynamic> item) => {
          'is_food': true,
          'items': [item],
          'totals': {'kcal': 0, 'protein_g': 0, 'carbs_g': 0, 'fat_g': 0},
          'questions': [],
          'image_quality': {'usable': true, 'issues': [], 'note': ''},
        };
    Map<String, dynamic> drink(String name, {double? alcohol}) => {
          'name': name,
          'portion_g': 500,
          'household_measure': '1 pint',
          'per_100g': {'kcal': 43, 'protein_g': 0.5, 'carbs_g': 3.6, 'fat_g': 0},
          'kcal': 215,
          'protein_g': 2.5,
          'carbs_g': 18,
          'fat_g': 0,
          if (alcohol != null) 'alcohol_g': alcohol,
          'confidence': 0.8,
          'basis': 'standard lager, 4 %',
          'notes': '',
        };

    test('alcohol counts at 7 kcal/g: a 215 kcal beer stays 215 kcal (it became 82)', () {
      final beer = MealPhotoResult.parse(jsonEncode(one(drink('lager beer', alcohol: 19.5)))).items.single;
      expect(beer.kcal, closeTo(215, 0.01));
      expect(beer.flags, isNot(contains(MealFlag.energy)));
      // an older reply with no alcohol_g: a drink with alcohol keeps its kcal too
      final old = MealPhotoResult.parse(jsonEncode(one(drink('pint of lager')))).items.single;
      expect(old.kcal, closeTo(215, 0.01));
      expect(old.flags, isNot(contains(MealFlag.energy)));
      // the same numbers on a drink without alcohol are still checked and fixed
      for (final n in ['sparkling water', 'ginger ale', 'alcohol-free beer']) {
        final x = MealPhotoResult.parse(jsonEncode(one(drink(n)))).items.single;
        expect(x.flags, contains(MealFlag.energy), reason: n);
        expect(x.kcal, closeTo(82, 0.01), reason: n); // 4 x 2.5 + 4 x 18
      }
      // a spirit has no macros at all: its kcal come from the alcohol, unmarked
      final gin = MealPhotoResult.parse(jsonEncode(one({
        'name': 'gin',
        'portion_g': 25,
        'household_measure': '1 shot',
        'per_100g': {'kcal': 263, 'protein_g': 0, 'carbs_g': 0, 'fat_g': 0},
        'kcal': 66,
        'protein_g': 0,
        'carbs_g': 0,
        'fat_g': 0,
        'alcohol_g': 9.4,
        'confidence': 0.8,
        'basis': '',
        'notes': '',
      }))).items.single;
      expect(gin.kcal, closeTo(65.75, 0.01));
      expect(gin.flags, isNot(contains(MealFlag.energy)));
    });

    test('the schema asks every item for alcohol_g; the shape hint and both prompts say so', () {
      final item = (((mealSchema['properties'] as Map)['items'] as Map)['items'] as Map);
      expect(item['required'] as List, contains('alcohol_g'));
      expect((item['properties'] as Map)['alcohol_g'], containsPair('type', 'number'));
      expect(mealShapeHint, contains('"alcohol_g":0'));
      expect(jsonDecode(mealShapeHint.substring(mealShapeHint.indexOf('{'))), isA<Map>());
      expect(mealSystemPrompt, contains('alcohol_g'));
      expect(mealWordsSystemPrompt, contains('alcohol_g'));
    });

    test('kcal with no grams and no per-100 g values: kept for any amount, then the first amount sets per-100 g', () {
      final r = MealPhotoResult.parse(jsonEncode(one({'name': 'cafe muffin', 'kcal': 420, 'protein_g': 6, 'carbs_g': 55, 'fat_g': 20, 'confidence': 0.6})));
      final m = r.items.single;
      expect(m.grams, 0);
      expect(m.portionLess, isTrue);
      expect(m.kcalAt(110), 420);
      expect(m.pAt(110), 6);
      final g = m.withGrams(110);
      expect(g.kcal, closeTo(420, 1e-9));
      expect(g.kcal100, closeTo(420 / 1.1, 1e-9));
      expect(g.portionLess, isFalse);
      expect(g.withGrams(220).kcal, closeTo(840, 1e-9));
      expect(g.flags, isNot(contains(MealFlag.portion)));
      // an ordinary item is not portion-less
      expect(MealPhotoResult.parse(jsonEncode(goodMeal())).items.first.portionLess, isFalse);
    });

    test('confidence 1.2 is "sure" (1.0), not 0.012; 85 is still read as 0.85', () {
      final m = goodMeal();
      ((m['items'] as List)[0] as Map)['confidence'] = 1.2;
      ((m['items'] as List)[1] as Map)['confidence'] = 85;
      final r = MealPhotoResult.parse(jsonEncode(m));
      expect(r.items[0].confidence, 1.0);
      expect(r.items[0].lowConfidence, isFalse);
      expect(r.items[0].flags, contains(MealFlag.confidence));
      expect(r.items[1].confidence, closeTo(0.85, 1e-9));
      final ok = MealPhotoResult.parse(jsonEncode(goodMeal())).items.first;
      expect(ok.confidence, 0.7);
      expect(ok.flags, isEmpty);
    });

    test('up to 3 photos go in ONE request, each stripped, and the text says they are one meal', () async {
      final f = Fake([(_) => claudeText(jsonEncode(goodMeal()))]);
      final r = await analyseMeal(claude, photo, more: [geoJpeg(), photo, photo], key: 'k', client: f.client('api.anthropic.com'));
      expect(r.ok, isTrue);
      expect(f.posts, 1);
      final content = ((f.body()['messages'] as List).single as Map)['content'] as List;
      final images = content.where((x) => (x as Map)['type'] == 'image').toList();
      expect(images, hasLength(3), reason: 'at most mealPhotosMax');
      final second = base64Decode((images[1] as Map)['source']['data'] as String);
      expect(hasBytes(second, [0xFF, 0xE1]), isFalse);
      expect(hasBytes(header(second), ascii.encode('GPS')), isFalse);
      expect((content.last as Map)['text'], startsWith('Meal photos (3): all of one meal'));
      expect(mealUserText(photos: 2), contains('count only what was eaten'));
      expect(mealUserText(), 'Meal photo. Units: metric.');
    });

    test('the cost of the whole send: per photo, and for 2 or 3 photos', () {
      final c1 = mealPhotoCostUsd(AiKind.claude, 'claude-opus-5-5')!;
      final c2 = mealPhotoCostUsd(AiKind.claude, 'claude-opus-5-5', photos: 2)!;
      expect(c2, greaterThan(c1));
      expect(c2, lessThan(2 * c1)); // the prompt goes once
      expect(mealSendCostText(AiKind.claude, 'claude-opus-5-5', 1), 'This send (1 photo): about 3.4 US cents in all');
      expect(mealSendCostText(AiKind.claude, 'claude-opus-5-5', 2), 'This send (2 photos): about 4.4 US cents in all');
      expect(mealSendCostText(AiKind.claude, 'claude-opus-5-5', 3), 'This send (3 photos): about 5.5 US cents in all');
      expect(mealSendCostText(AiKind.claude, 'claude-opus-5-5', 9), mealSendCostText(AiKind.claude, 'claude-opus-5-5', 3));
      expect(mealSendCostText(AiKind.claude, 'claude-haiku-5-5', 1), 'This send (1 photo): under 0.1 US cents in all');
      expect(mealSendCostText(AiKind.local, 'qwen-vl', 2), 'This send (2 photos): free, your own server');
      expect(mealSendCostText(AiKind.openai, 'my-model', 2), 'This send (2 photos): cost depends on the model');
    });
  });
}
