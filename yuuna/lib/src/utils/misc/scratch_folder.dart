import 'dart:io';

import 'package:flutter/foundation.dart';

/// A folder for files that are fetched for a card and needed until it is
/// exported.
///
/// Several enhancements emptied their whole folder each time they ran. A
/// file fetched by an earlier run and still attached to the card being
/// written (the first sentence's image when a second one is appended, audio
/// an automatic run was not allowed to replace) was deleted with the rest,
/// and the card was exported without it.
class ScratchFolder {
  ScratchFolder._();

  /// Make sure [directory] exists and remove only what earlier sessions
  /// left in it: entries last modified more than [keep] ago.
  static void prepare(
    Directory directory, {
    Duration keep = const Duration(hours: 24),
  }) {
    try {
      if (!directory.existsSync()) {
        directory.createSync(recursive: true);
        return;
      }

      final DateTime cutoff = DateTime.now().subtract(keep);
      for (final FileSystemEntity entity in directory.listSync()) {
        try {
          if (entity.statSync().modified.isBefore(cutoff)) {
            entity.deleteSync(recursive: true);
          }
        } on FileSystemException catch (error) {
          debugPrint('$error');
        }
      }
    } on FileSystemException catch (error) {
      debugPrint('$error');
    }
  }
}
