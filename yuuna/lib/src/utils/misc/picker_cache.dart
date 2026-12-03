import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Housekeeping for the copies `file_picker` makes of every picked file.
///
/// On Android the picker copies each pick to
/// `<cache>/file_picker/<timestamp>/<name>` and never removes it. Its own
/// `clearTemporaryFiles()` only deletes direct children with a plain
/// `File.delete()`, which fails on those non-empty folders, so in practice
/// every dictionary archive, manga volume and audio file ever picked stayed
/// in the cache.
class PickerCache {
  PickerCache._();

  static Future<Directory> _root() async {
    final cache = await getTemporaryDirectory();
    return Directory(p.join(cache.path, 'file_picker'));
  }

  /// Delete [file] if it is one of the picker's copies, and the folder the
  /// picker made for it once that is empty. Anything else (a real path on
  /// storage) is left alone.
  static Future<void> delete(File file) async {
    try {
      final root = await _root();
      if (!p.isWithin(root.path, file.path)) {
        return;
      }
      if (file.existsSync()) {
        await file.delete();
      }
      final parent = file.parent;
      if (p.isWithin(root.path, parent.path) &&
          parent.existsSync() &&
          parent.listSync().isEmpty) {
        await parent.delete();
      }
    } catch (e) {
      debugPrint('Could not remove the picked copy ${file.path}: $e');
    }
  }

  /// Delete every copy the picker has left behind.
  ///
  /// Only safe while nothing picked is still waiting to be read, so this is
  /// for start-up: imports queued in a previous run died with it. Entries
  /// are listed first, so a pick made while this runs is not touched.
  static Future<void> clear() async {
    try {
      final root = await _root();
      if (!root.existsSync()) {
        return;
      }
      final entries = root.listSync(followLinks: false);
      for (final entry in entries) {
        try {
          await entry.delete(recursive: true);
        } catch (e) {
          debugPrint('Could not remove ${entry.path}: $e');
        }
      }
    } catch (e) {
      debugPrint('Could not clear the picker cache: $e');
    }
  }
}
