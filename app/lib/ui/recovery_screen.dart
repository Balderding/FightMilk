import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../data/backup.dart';
import '../data/recovery.dart';
import '../services/crash_log.dart';
import 'export_screen.dart' show askBodyData, askLock;
import 'theme.dart';
import 'widgets.dart';

/// F431: shown only when the app cannot open or read its data at start. It never resets
/// anything: it can save a copy of the data as a normal backup, try again, or show the details.
class RecoveryScreen extends StatefulWidget {
  final StartFailure failure;
  final VoidCallback onRetry;
  const RecoveryScreen({super.key, required this.failure, required this.onRetry});
  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  String? copyProblem; // even the copy could not be made or opened

  StartFailure get f => widget.failure;

  Future<void> _saveCopy() async {
    final body = await askBodyData(context, forYou: true);
    if (body == null || !mounted) return;
    try {
      final dir = await getApplicationSupportDirectory();
      if (!mounted) return;
      final plain = await busyWhile(context, 'Making a copy of your data…', () => recoveryBackup(f.path, dir, body: body));
      if (!mounted) return;
      final pw = await askLock(context);
      if (pw == null || !mounted) return;
      final text = pw.isEmpty ? plain : await busyWhile(context, 'Locking…', () => lockBackup(plain, pw));
      final d = DateTime.now();
      final name = 'fightmilk-rescue-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}${pw.isEmpty ? '' : '.locked'}.json';
      final uri = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode(text)), mimeType: 'application/json', dialogTitle: 'Save a copy of your data');
      if (mounted) toast(context, uri == null ? 'Not saved.' : 'Saved. It restores like any backup, in Settings → Backup.');
    } on StartFailure catch (e) {
      setState(() => copyProblem = 'Even a copy could not be opened: ${e.reason}');
    } catch (_) {
      setState(() => copyProblem = 'The copy could not be saved.');
    }
  }

  /// The broken file itself, after a plain warning, always locked (raw-file rescue).
  Future<void> _saveRaw() async {
    final go = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Save the raw files?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Text(rawRescueWarning, key: Key('rawWarning')),
            const SizedBox(height: 4),
            const Dim('It is always locked with a password. It cannot be restored in this app as it is; keep it for a later version or a helper.', size: 12),
            const SizedBox(height: 10),
            FilledButton(key: const Key('rawGo'), onPressed: () => Navigator.pop(c, true), child: const Text('Go on')),
            OutlinedButton(key: const Key('rawCancel'), onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          ]),
        ),
      ),
    );
    if (go != true || !mounted) return;
    final pw = await askLock(context, required: true);
    if (pw == null || pw.isEmpty || !mounted) return;
    try {
      final text = await busyWhile(context, 'Locking the raw files…', () => lockedRawRescue(f.path, pw));
      final d = DateTime.now();
      final name = 'fightmilk-raw-rescue-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.locked.json';
      final uri = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode(text)), mimeType: 'application/json', dialogTitle: 'Save the raw files');
      if (mounted) toast(context, uri == null ? 'Not saved.' : 'Saved, locked. Keep the password with it.');
    } on StartFailure catch (e) {
      if (mounted) setState(() => copyProblem = 'The raw files could not be read either: ${e.reason}');
    } catch (_) {
      if (mounted) toast(context, 'The raw files could not be saved.');
    }
  }

  Future<void> _details() async {
    final head = 'FightMilk could not start.\nWhere: ${f.path}\nWhy: ${f.reason}\n\n';
    final text = await (CrashLog.current?.text(header: head) ?? Future.value(head));
    if (!mounted) return;
    await showDetails(context, text);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(20), children: [
            const Text('FightMilk could not open your data', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            const Dim('Nothing was deleted or changed.'),
            const SizedBox(height: 12),
            Problem([f.reason, 'Where: ${f.path}']),
            const SizedBox(height: 16),
            if (copyProblem == null) ...[
              FilledButton.icon(icon: const Icon(Icons.save_alt), label: const Text('Save a copy of my data'), onPressed: _saveCopy),
              const SizedBox(height: 4),
              const Dim('A normal backup file, made from a copy: your progress photos are never in it, and body data only if you say so.', size: 12),
            ] else ...[
              Problem([copyProblem!]),
              const SizedBox(height: 8),
              FilledButton.icon(key: const Key('rawRescue'), icon: const Icon(Icons.lock_outline), label: const Text('Save the raw files (locked)'), onPressed: _saveRaw),
              const SizedBox(height: 4),
              const Dim('The last way to keep your logs: the broken file itself, locked with a password.', size: 12),
            ],
            const SizedBox(height: 10),
            OutlinedButton.icon(icon: const Icon(Icons.refresh), label: const Text('Try again'), onPressed: widget.onRetry),
            const SizedBox(height: 6),
            TextButton.icon(icon: const Icon(Icons.description_outlined), label: const Text('Copy the details'), onPressed: _details),
          ]),
        ),
      );
}

/// The details as text, shown first; copied only on the person's tap (a keyboard may sync the
/// clipboard).
Future<void> showDetails(BuildContext context, String text) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Details', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const Dim('Only the kind of each error and where in the app it happened: no workouts, notes or numbers.', size: 12),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.5),
              child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontFamily: 'monospace', fontSize: 12))),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (c.mounted) Navigator.pop(c);
              },
              child: const Text('Copy'),
            ),
          ]),
        ),
      ),
    );

/// The crash log file in the app's private folder.
Future<File> crashLogFile() async => File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}crash_log.json');

/// The warning before a raw rescue (PLAN-next, F431).
const rawRescueWarning = 'This rescue copy of a broken file may hold your photo list (no pictures) and your weigh-ins.';
