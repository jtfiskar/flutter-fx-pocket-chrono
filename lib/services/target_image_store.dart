import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../models/group_analysis.dart';

/// Where a target photo comes from.
enum TargetImageSource { gallery, camera }

/// Lets the user choose a photo; returns its path, or null if cancelled.
/// Injectable so tests can fake it.
typedef PickTargetImage = Future<String?> Function(TargetImageSource source);

/// The real picker. Capped at 3000 px on the long side: plenty to mark a
/// .177 hole when zoomed, and a phone's 12-50 MP original is not kept.
Future<String?> pickTargetImage(TargetImageSource source) async {
  final file = await ImagePicker().pickImage(
    source: source == TargetImageSource.camera
        ? ImageSource.camera
        : ImageSource.gallery,
    maxWidth: 3000,
    maxHeight: 3000,
    imageQuality: 92,
  );
  return file?.path;
}

/// A photo copied into the store.
class StoredTargetImage {
  /// Relative to the store root; what the session JSON records.
  final String relativePath;

  /// Size as decoded (orientation applied), pixels.
  final int width;
  final int height;

  const StoredTargetImage(this.relativePath, this.width, this.height);
}

/// Target photos, one file per session analysis, kept in
/// `<app documents>/target_images/`. Sessions reference them by a path
/// relative to the documents directory, which survives an iOS container
/// move, unlike an absolute path.
class TargetImageStore {
  TargetImageStore({
    Future<Directory> Function()? root,
    Future<List<Directory>> Function()? tempDirs,
  })  : _root = root ?? getApplicationDocumentsDirectory,
        _tempDirs = tempDirs ?? _defaultTempDirs;

  static final TargetImageStore instance = TargetImageStore();

  /// Subfolder of the root that holds every stored image.
  static const String folder = GroupAnalysis.imageFolder;

  final Future<Directory> Function() _root;
  final Future<List<Directory>> Function() _tempDirs;

  /// Where image_picker leaves its output: the app cache on Android
  /// (`getTemporaryDirectory`), `NSTemporaryDirectory` on iOS
  /// (`Directory.systemTemp`).
  static Future<List<Directory>> _defaultTempDirs() async =>
      [await getTemporaryDirectory(), Directory.systemTemp];

  /// Copy the picked file at [sourcePath] into the store for [sessionId]
  /// and read its pixel size. Throws if the file is not a decodable
  /// image; nothing is left in the store in that case.
  Future<StoredTargetImage> import(String sourcePath, String sessionId) async {
    final bytes = await File(sourcePath).readAsBytes();
    final (w, h) = await decodeSize(bytes);
    final dir = Directory('${(await _root()).path}/$folder');
    await dir.create(recursive: true);
    final safeId = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final name =
        '${safeId}_${DateTime.now().microsecondsSinceEpoch}${_extension(sourcePath)}';
    await File('${dir.path}/$name').writeAsBytes(bytes, flush: true);
    return StoredTargetImage('$folder/$name', w, h);
  }

  /// Size of an encoded image as the app will display it. Uses the same
  /// decoder as [Image], so any EXIF orientation is applied the same way
  /// and stored points line up with what was on screen.
  static Future<(int, int)> decodeSize(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      final size = (frame.image.width, frame.image.height);
      frame.image.dispose();
      return size;
    } finally {
      codec.dispose();
    }
  }

  /// The stored file. Throws [ArgumentError] for a path outside [folder]:
  /// stored JSON never gets to name another file.
  Future<File> file(String relativePath) async {
    if (!isStorePath(relativePath)) {
      throw ArgumentError.value(
          relativePath, 'relativePath', 'not a store path');
    }
    return File('${(await _root()).path}/$relativePath');
  }

  /// What to draw the stored image with. Throws like [file].
  Future<ImageProvider> image(String relativePath) async =>
      FileImage(await file(relativePath));

  /// Best-effort removal of the picker's own copy once it has been
  /// imported. Only a file inside a temporary directory is deleted: on
  /// desktop platforms image_picker hands back the user's original file,
  /// which must stay. Never throws.
  Future<void> discardPickerOutput(String path) async {
    try {
      final f = File(path).absolute;
      if (f.path.split(RegExp(r'[/\\]')).contains('..')) return;
      for (final dir in await _tempDirs()) {
        final root = dir.absolute.path;
        final prefix = root.endsWith('/') ? root : '$root/';
        if (f.path.startsWith(prefix)) {
          if (await f.exists()) await f.delete();
          return;
        }
      }
    } catch (e) {
      debugPrint('Could not discard picker output $path: $e');
    }
  }

  /// Delete one stored image. Does nothing for null, for a path outside
  /// [folder] (the JSON is never trusted to name other files), or if the
  /// file is already gone.
  Future<void> delete(String? relativePath) async {
    if (relativePath == null || !isStorePath(relativePath)) return;
    try {
      final f = await file(relativePath);
      if (await f.exists()) await f.delete();
    } catch (e) {
      debugPrint('Could not delete target image $relativePath: $e');
    }
  }

  /// True for `target_images/<name>` with no further path components.
  static bool isStorePath(String relativePath) =>
      GroupAnalysis.isStoredImagePath(relativePath);

  static String _extension(String path) {
    final name = path.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return '.jpg';
    final ext = name.substring(dot).toLowerCase();
    return RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext) ? ext : '.jpg';
  }
}
