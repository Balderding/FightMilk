// Where a meal photo comes from: the phone's own camera app, or the gallery.
// The camera is opened with Android's ACTION_IMAGE_CAPTURE intent (through image_picker), so
// the camera app takes the picture and FightMilk needs NO camera permission (the merged
// manifest is checked by test/meal_manifest_test.dart). Bytes come back untouched: run them
// through prepareMealPhoto (lib/ai/meal_photo.dart) before anything else sees them.
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

class PickedMealPhoto {
  final Uint8List bytes;

  /// Where the picker left its copy, or null. Both pickers' copies are deleted once the bytes
  /// are read, so this is null for photos from [takeMealPhoto] and [pickMealPhoto].
  final String? path;
  const PickedMealPhoto(this.bytes, this.path);
}

/// Opens the camera app. Null when the person backs out. Tests swap it out.
Future<PickedMealPhoto?> Function() takeMealPhoto = () async {
  // requestFullMetadata: false = the plugin asks for no media-location access; the photo is
  // re-encoded without metadata by prepareMealPhoto anyway
  final x = await ImagePicker().pickImage(source: ImageSource.camera, requestFullMetadata: false);
  if (x == null) return null;
  return readCameraCopy(x.readAsBytes, x.path);
};

/// Reads the camera app's photo, then deletes the file the picker left in the app's own cache
/// (FightMilk's temp copy, not a photo of the person's: the camera intent writes into the app's
/// cache, the gallery keeps nothing). Only for the camera; a gallery photo is never deleted.
Future<PickedMealPhoto> readCameraCopy(Future<Uint8List> Function() read, String path) async {
  try {
    return PickedMealPhoto(await read(), null);
  } finally {
    if (path.isNotEmpty) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
  }
}

/// Picks a photo from the gallery with the same system picker as progress photos.
/// Null when the person backs out. Tests swap it out.
Future<PickedMealPhoto?> Function() pickMealPhoto = () async {
  final f = await FilePicker.pickFiles(dialogTitle: 'Pick a meal photo', type: FileType.image);
  if (f.isEmpty) return null;
  try {
    return PickedMealPhoto(await f.first.readAsBytes(), null);
  } finally {
    // only the picker's own cache copy goes, as for progress photos; the person's photo in the
    // gallery is never touched (no File(...).delete() on a gallery path)
    try {
      await FilePicker.clearTemporaryFiles();
    } catch (_) {}
  }
};
