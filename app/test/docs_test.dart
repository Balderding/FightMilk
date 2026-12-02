import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #11 (MCP 12-02): the public README says what the app and the releases really are.
void main() {
  final readme = File('../README.md').readAsStringSync();

  test('every "N exercises" in the README is the bundled count', () {
    final data = jsonDecode(File('assets/exercises.json').readAsStringSync()) as Map;
    final n = (data['exercises'] as List).length;
    final said = RegExp(r'(\d+) exercises').allMatches(readme).map((m) => int.parse(m.group(1)!)).toList();
    expect(said, isNotEmpty);
    for (final s in said) {
      expect(s, n, reason: 'README says $s exercises, the app has $n');
    }
  });

  test('the README does not send people to APKs the releases no longer carry', () {
    expect(readme, isNot(contains('-universal')));
    expect(readme, contains('-arm64'));
  });
}
