import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/ui/app_state.dart';

/// Data & privacy 'Keep my typing hidden from the keyboard': off by default (voice typing works),
/// kept across restarts; password fields always stay hidden.
void main() {
  test('off by default, and saved', () {
    const st = Settings();
    expect(st.kbHidden, isFalse);
    final back = Settings.fromJson(st.copyWith(kbHidden: true).toJson());
    expect(back.kbHidden, isTrue);
    expect(Settings.fromJson(const {}).kbHidden, isFalse);
  });

  test('only password fields ask the keyboard not to learn, whatever the switch says', () {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final line in f.readAsLinesSync()) {
        if (line.contains('enableIMEPersonalizedLearning: false')) {
          expect(line, contains('obscureText: true'), reason: '${f.path}: $line');
        }
      }
    }
  });
}
