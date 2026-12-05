import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/repo.dart';
import '../domain/exercise.dart';
import 'app_state.dart';
import 'theme.dart';
import 'widgets.dart';

/// Your own photo of a machine or an exercise (wave 2 C18), kept like the progress photos: a copy
/// in the app's own folder (never the gallery, the AI, a backup file or an export), listed in
/// the kv row 'ex_photos' ({exercise id: photo id}), which a restore leaves alone.
class ExPhotos {
  final Repo repo;
  final String dir;
  final VoidCallback changed;
  ExPhotos(this.repo, this.dir, this.changed);

  /// exercise id -> photo id
  Map<String, String> ids = {};

  Future<void> load() async {
    final v = await repo.kvGet('ex_photos');
    ids = v == null ? {} : (jsonDecode(v) as Map).map((k, x) => MapEntry(k as String, x as String));
  }

  /// The photo file of [exerciseId], or null when there is none (or its file is gone).
  String? pathOf(String exerciseId) {
    final id = ids[exerciseId];
    if (id == null) return null;
    final f = p.join(dir, '$id.img');
    return File(f).existsSync() ? f : null;
  }

  Future<void> _save() => repo.kvSet('ex_photos', jsonEncode(ids));

  /// Keeps a copy of [bytes] as the photo of [exerciseId]; the photo it had before is replaced.
  Future<void> set(String exerciseId, List<int> bytes) async {
    final id = '${DateTime.now().microsecondsSinceEpoch}';
    await Directory(dir).create(recursive: true);
    await File(p.join(dir, '$id.img')).writeAsBytes(bytes, flush: true);
    final old = ids[exerciseId];
    ids = {...ids, exerciseId: id};
    await _save();
    if (old != null) await _drop(old);
    changed();
  }

  /// Takes the photo off [exerciseId] (the person asked, after a yes).
  Future<void> remove(String exerciseId) async {
    final old = ids[exerciseId];
    if (old == null) return;
    ids = {...ids}..remove(exerciseId);
    await _save();
    await _drop(old);
    changed();
  }

  Future<void> _drop(String id) async {
    try {
      await File(p.join(dir, '$id.img')).delete();
    } catch (_) {}
  }
}

/// The photo, square, tap to see it large. Nothing when the exercise has none.
class ExPhotoThumb extends StatelessWidget {
  final AppState s;
  final Exercise e;
  final double size;
  const ExPhotoThumb({super.key, required this.s, required this.e, this.size = 150});

  @override
  Widget build(BuildContext context) {
    final f = s.exPhotos.pathOf(e.id);
    if (f == null) return const SizedBox.shrink();
    return Semantics(
      label: 'Your photo of ${e.name}. Tap to see it large.',
      button: true,
      excludeSemantics: true,
      child: InkWell(
        key: const Key('exPhotoThumb'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => showDialog<void>(
          context: context,
          builder: (d) => Dialog(
            backgroundColor: C.card,
            insetPadding: const EdgeInsets.all(12),
            child: InkWell(onTap: () => Navigator.pop(d), child: InteractiveViewer(child: Image.file(File(f), fit: BoxFit.contain, cacheWidth: (2 * MediaQuery.sizeOf(d).width * MediaQuery.devicePixelRatioOf(d)).round()))),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.file(File(f), width: size, height: size, fit: BoxFit.cover, cacheWidth: (2 * size * MediaQuery.devicePixelRatioOf(context)).round(), errorBuilder: (_, _, _) => SizedBox(width: size, height: size, child: const Icon(Icons.broken_image))),
        ),
      ),
    );
  }
}

/// The picker the photo comes from. Tests swap it out.
Future<List<int>?> Function() pickExPhoto = () async {
  final f = await FilePicker.pickFiles(dialogTitle: 'Pick a photo', type: FileType.image);
  if (f.isEmpty) return null;
  final b = await f.first.readAsBytes();
  try {
    await AppState.clearPicked(); // the picker's own copy goes (review 4, P2-2)
  } catch (_) {}
  return b;
};

/// In the exercise's info: its photo with Add / Change / Remove.
class ExPhotoRow extends StatefulWidget {
  final AppState s;
  final Exercise e;
  const ExPhotoRow({super.key, required this.s, required this.e});
  @override
  State<ExPhotoRow> createState() => _ExPhotoRowState();
}

class _ExPhotoRowState extends State<ExPhotoRow> {
  @override
  Widget build(BuildContext context) {
    final s = widget.s, e = widget.e;
    final has = s.exPhotos.pathOf(e.id) != null;
    return Row(key: const Key('exPhotoRow'), children: [
      if (has) ...[ExPhotoThumb(s: s, e: e, size: 64), const SizedBox(width: 10)],
      Expanded(child: Dim(has ? 'Your photo (on this phone only)' : 'Add your own photo of the machine or the setup: it shows on the workout screen. Kept on this phone only.', size: 12)),
      TextButton.icon(
        key: const Key('exPhotoAdd'),
        onPressed: () async {
          final b = await pickExPhoto();
          if (b == null) return;
          await s.exPhotos.set(e.id, b);
          if (mounted) setState(() {});
        },
        icon: const Icon(Icons.add_a_photo_outlined, size: 18),
        label: Text(has ? 'Change' : 'Add photo'),
      ),
      if (has)
        IconButton(
          key: const Key('exPhotoRemove'),
          tooltip: 'Remove the photo',
          icon: const Icon(Icons.hide_image_outlined, size: 20),
          onPressed: () async {
            if (!await confirm(context, 'Remove this photo?', 'It is taken off ${e.name} and out of the app.', yes: 'Remove')) return;
            await s.exPhotos.remove(e.id);
            if (mounted) setState(() {});
          },
        ),
    ]);
  }
}
