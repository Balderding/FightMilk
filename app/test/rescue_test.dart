import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/recovery.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/ui/recovery_screen.dart';
import 'package:workout/ui/theme.dart';

/// Raw-file rescue (the owner's yes, MCP for the user 12-02): when even a copy of the data will
/// not open, the broken file itself can be saved, after a warning, and only locked.
void main() {
  sqfliteFfiInit();

  /// A broken data file with -wal and -journal beside it.
  String broken() {
    final dir = Directory.systemTemp.createTempSync('rawres');
    final path = '${dir.path}${Platform.pathSeparator}workout.db';
    File(path).writeAsBytesSync([for (var i = 0; i < 5000; i++) (i * 7) % 256]);
    File('$path-wal').writeAsBytesSync(utf8.encode('newest rows'));
    File('$path-journal').writeAsBytesSync([0, 1, 2, 255]);
    return path;
  }

  test('the raw files come back byte for byte; the original is not changed; no folder names', () async {
    final path = broken();
    final before = {for (final e in ['', '-wal', '-journal']) e: File('$path$e').readAsBytesSync()};
    final text = await rawRescue(path);
    expect(text, startsWith('{"fightmilk_raw_rescue":1'));
    expect(text, isNot(contains(File(path).parent.path)), reason: 'no folder in the file');
    final files = rawRescueFiles(text);
    expect(files.keys.toSet(), {'workout.db', 'workout.db-wal', 'workout.db-journal'});
    expect(files['workout.db'], before['']);
    expect(files['workout.db-wal'], before['-wal']);
    expect(files['workout.db-journal'], before['-journal']);
    for (final e in before.keys) {
      expect(File('$path$e').readAsBytesSync(), before[e], reason: 'original$e unchanged');
    }
  });

  test('it is always locked: no short or empty password, and the password opens it', () async {
    final path = broken();
    await expectLater(() => lockedRawRescue(path, ''), throwsArgumentError);
    await expectLater(() => lockedRawRescue(path, 'short'), throwsArgumentError);
    await expectLater(() => lockedRawRescue(path, '          '), throwsArgumentError);
    final locked = await lockedRawRescue(path, 'a long password');
    expect(isLockedBackup(locked), isTrue);
    expect(locked, isNot(contains('fightmilk_raw_rescue')));
    final open = await unlockBackup(locked, 'a long password');
    expect(rawRescueFiles(open)['workout.db-wal'], utf8.encode('newest rows'));
  });

  test('nothing to read: a plain StartFailure', () async {
    final dir = Directory.systemTemp.createTempSync('rawnone');
    await expectLater(() => rawRescue('${dir.path}/workout.db'), throwsA(isA<StartFailure>()));
  });

  test('the restore says plainly that a raw rescue is not a backup, and changes nothing', () async {
    final path = broken();
    final dir = Directory.systemTemp.createTempSync('rawrestore');
    final r = await Repo.open('${dir.path}/t.db', factory: databaseFactoryFfi);
    final locked = await lockedRawRescue(path, 'a long password');
    await expectLater(() => importBackup(r, locked, replace: true, password: 'a long password'),
        throwsA(isA<BackupError>().having((e) => '$e', 'text', contains('rescue copy of a broken data file'))));
    await r.close();
  });

  testWidgets('only after a copy failed: the raw button, the warning first, and no way past the password', (t) async {
    final path = broken();
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: RecoveryScreen(failure: StartFailure(path, Exception('file is not a database')), onRetry: () {})));
    await t.pump();
    expect(find.byKey(const Key('rawRescue')), findsNothing, reason: 'not before a copy was tried');

    // the normal copy fails (here: no app folder in tests, on a phone: the copy will not open)
    await t.tap(find.text('Save a copy of my data'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('bodyNo')));
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pumpAndSettle();
    expect(find.text('Save a copy of my data'), findsNothing, reason: 'no save button when the copy cannot open');
    expect(find.byKey(const Key('rawRescue')), findsOneWidget);

    // the warning comes first; Cancel does nothing
    await t.tap(find.byKey(const Key('rawRescue')));
    await t.pumpAndSettle();
    expect(find.text(rawRescueWarning), findsOneWidget);
    expect(rawRescueWarning, contains('photo list (no pictures)'));
    expect(rawRescueWarning, contains('weigh-ins'));
    await t.tap(find.byKey(const Key('rawCancel')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pw1')), findsNothing);

    // Go on: the password sheet has no "No password"
    await t.tap(find.byKey(const Key('rawRescue')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('rawGo')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pw1')), findsOneWidget);
    expect(find.text('No password'), findsNothing);
    expect(find.text('Lock it with a password'), findsOneWidget);
    await t.tap(find.byKey(const Key('lockNo'))); // Cancel
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pw1')), findsNothing);
    expect(find.byKey(const Key('rawRescue')), findsOneWidget, reason: 'nothing saved, nothing changed');
  });
}
