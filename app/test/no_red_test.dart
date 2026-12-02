import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workout/ui/theme.dart';

/// #9 (MCP 12-02): red never appears (the owner finds red text hard to see). Every colour
/// written in lib/ and in the Android resources is checked by hue, and so is the theme's
/// error colour. The app's colours today: navy/slate greys, gold (#F2C14E, #E0B040 and dark
/// golds), green (#7BD389, #0B7A5A), teal (#2EC4B6, #B9E6E0), light blues and one lilac.

/// Red family: hue under 20° or over 335°, with enough colour and light to read as red.
bool isRed(int argb) {
  final r = ((argb >> 16) & 0xFF) / 255, g = ((argb >> 8) & 0xFF) / 255, b = (argb & 0xFF) / 255;
  final mx = [r, g, b].reduce((a, c) => a > c ? a : c), mn = [r, g, b].reduce((a, c) => a < c ? a : c);
  final d = mx - mn;
  if (mx == 0 || d == 0) return false; // black, white, greys
  final s = d / mx, v = mx;
  double h;
  if (mx == r) {
    h = 60 * (((g - b) / d) % 6);
  } else if (mx == g) {
    h = 60 * ((b - r) / d + 2);
  } else {
    h = 60 * ((r - g) / d + 4);
  }
  if (h < 0) h += 360;
  return (h < 20 || h > 335) && s > 0.35 && v > 0.25;
}

final _redNames = RegExp(r'Colors\.(red|redAccent|pink|pinkAccent|deepOrange|deepOrangeAccent)\b');

/// The colour problems in one file's text: (what, where).
List<String> redIn(String text, String where) {
  final out = <String>[];
  for (final m in RegExp(r'Color\(\s*0x([0-9A-Fa-f]{8})\s*\)').allMatches(text)) {
    if (isRed(int.parse(m[1]!, radix: 16))) out.add('$where: ${m[0]}');
  }
  for (final m in RegExp(r'Color\.fromARGB\(\s*\d+\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*\)').allMatches(text)) {
    if (isRed((int.parse(m[1]!) << 16) | (int.parse(m[2]!) << 8) | int.parse(m[3]!))) out.add('$where: ${m[0]}');
  }
  for (final m in RegExp(r'Color\.fromRGBO\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,').allMatches(text)) {
    if (isRed((int.parse(m[1]!) << 16) | (int.parse(m[2]!) << 8) | int.parse(m[3]!))) out.add('$where: ${m[0]}');
  }
  for (final m in RegExp(r'#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})\b').allMatches(where.endsWith('.xml') ? text : '')) {
    final hex = m[1]!.length == 8 ? m[1]!.substring(2) : m[1]!;
    if (isRed(int.parse(hex, radix: 16))) out.add('$where: ${m[0]}');
  }
  for (final m in _redNames.allMatches(text)) {
    out.add('$where: ${m[0]}');
  }
  return out;
}

void main() {
  test('the checker: reds and pinks are caught, the app\'s own colours are not', () {
    for (final c in [0xFFE53935, 0xFFFF0000, 0xFFD32F2F, 0xFFC62828, 0xFFFF5252, 0xFFE91E63, 0xFFF06292, 0xFFFF5722]) {
      expect(isRed(c), isTrue, reason: c.toRadixString(16));
    }
    for (final c in [0xFFF2C14E, 0xFFE0B040, 0xFF3B2F0B, 0xFF2A1F00, 0xFF7BD389, 0xFF0B7A5A, 0xFF2EC4B6, 0xFF1D3557, 0xFF1F3A5F, 0xFFC3A6FF, 0xFF8ECAE6, 0xFFFFFFFF, 0xFF000000, 0xFF667C8E]) {
      expect(isRed(c), isFalse, reason: c.toRadixString(16));
    }
    // a planted red in source text is found, in every way of writing it
    expect(redIn('const bad = Color(0xFFE53935);', 'x.dart'), hasLength(1));
    expect(redIn('Color.fromARGB(255, 229, 57, 53)', 'x.dart'), hasLength(1));
    expect(redIn('Color.fromRGBO(229, 57, 53, 1)', 'x.dart'), hasLength(1));
    expect(redIn('color: Colors.redAccent', 'x.dart'), hasLength(1));
    expect(redIn('<path android:fillColor="#E53935"/>', 'x.xml'), hasLength(1));
    expect(redIn('color: C.gold', 'x.dart'), isEmpty);
  });

  test('no red in lib/ or the Android resources', () {
    final files = [
      ...Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
      ...Directory('android/app/src/main').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.xml') || f.path.endsWith('.kt')),
    ];
    expect(files.length, greaterThan(20));
    final found = [for (final f in files) ...redIn(f.readAsStringSync(), f.path)];
    expect(found, isEmpty, reason: found.join('\n'));
  });

  test('the theme\'s error colour is not red', () {
    final t = buildTheme();
    expect(isRed(t.colorScheme.error.toARGB32()), isFalse);
    expect(isRed(t.colorScheme.onError.toARGB32()), isFalse);
    expect(t.colorScheme.error, isNot(Colors.red));
  });
}
