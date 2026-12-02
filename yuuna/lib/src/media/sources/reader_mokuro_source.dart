import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluttertoast/fluttertoast.dart';
import 'package:intl/intl.dart';
import 'package:material_floating_search_bar/material_floating_search_bar.dart';
import 'package:network_to_file_image/network_to_file_image.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:subtitle/subtitle.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/models.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';
import 'package:yuuna/utils.dart';

/// A media source for manga processed by mokuro: browse and download volumes
/// from a mokuro-bunko catalog (catalog.mokuro.moe) or the user's Google
/// Drive, read them natively with tap-to-look-up on the OCR text, and sync
/// reading progress with reader.mokuro.app.
class ReaderMokuroSource extends ReaderMediaSource {
  /// Define this media source.
  ReaderMokuroSource._privateConstructor()
      : super(
          uniqueKey: 'reader_mokuro',
          sourceName: 'Mokuro',
          description: 'Read manga from catalog.mokuro.moe or Google Drive '
              'with tap-to-look-up text, synced with reader.mokuro.app.',
          icon: Icons.dashboard_outlined,
          implementsSearch: false,
          implementsHistory: true,
          overridesAutoImage: true,
        );

  /// Get the singleton instance of this media type.
  static ReaderMokuroSource get instance => _instance;

  static final ReaderMokuroSource _instance =
      ReaderMokuroSource._privateConstructor();

  /// Prefix of the [MediaItem.mediaIdentifier] of a library volume.
  static const String identifierPrefix = 'mokuro://';

  @override
  double get aspectRatio => 257 / 364;

  @override
  Future<void> prepareResources() async {
    await MokuroLibrary.instance.initialise();
    await MokuroVolumeDataStore.instance.initialise();
    await MokuroReaderSettings.instance.initialise();
    // Restores the Google session and syncs in the background; never block
    // app start-up on the network.
    MokuroSyncService.instance.initialise();
  }

  /// The library volume a history item refers to, if it is still on the
  /// device.
  LocalMokuroVolume? volumeForItem(MediaItem? item) {
    if (item == null || !item.mediaIdentifier.startsWith(identifierPrefix)) {
      return null;
    }
    return MokuroLibrary.instance.volumeByUuid(
        item.mediaIdentifier.substring(identifierPrefix.length));
  }

  /// Build the history item for a library volume.
  MediaItem mediaItemForVolume(LocalMokuroVolume volume) {
    final progress =
        MokuroVolumeDataStore.instance.progressFor(volume.volumeUuid);
    final cover = MokuroLibrary.instance.coverFile(volume);
    return MediaItem(
      mediaIdentifier: '$identifierPrefix${volume.volumeUuid}',
      title: volume.volumeTitle,
      author: volume.seriesTitle,
      imageUrl: cover?.uri.toString(),
      position: progress?.page ?? 0,
      duration: volume.pageCount,
      mediaTypeIdentifier: mediaType.uniqueKey,
      mediaSourceIdentifier: uniqueKey,
      canDelete: true,
      canEdit: false,
    );
  }

  /// Open a downloaded volume in the reader.
  Future<void> openVolume({
    required BuildContext context,
    required WidgetRef ref,
    required LocalMokuroVolume volume,
  }) async {
    final appModel = ref.read(appProvider);
    await appModel.openMedia(
      ref: ref,
      mediaSource: this,
      item: mediaItemForVolume(volume),
    );
  }

  @override
  Future<void> onSearchBarTap({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const MokuroCatalogPage()),
    );
  }

  @override
  BaseSourcePage buildLaunchPage({MediaItem? item}) {
    return MokuroReaderPage(item: item);
  }

  @override
  BasePage buildHistoryPage({MediaItem? item}) {
    return const MokuroLibraryPage();
  }

  @override
  Future<void> onMediaItemClear(MediaItem item) async {
    final volume = volumeForItem(item);
    if (volume != null) {
      await MokuroLibrary.instance.deleteVolume(volume.volumeUuid);
    }
  }

  @override
  List<Widget> getActions({
    required BuildContext context,
    required WidgetRef ref,
    required AppModel appModel,
  }) {
    final size = Theme.of(context).textTheme.titleLarge?.fontSize;
    return [
      FloatingSearchBarAction(
        child: JidoujishoIconButton(
          size: size,
          tooltip: 'Reader settings',
          icon: Icons.tune,
          onTap: () => showDialog(
            context: context,
            builder: (context) => const MokuroSettingsDialogPage(),
          ),
        ),
      ),
      FloatingSearchBarAction(
        child: JidoujishoIconButton(
          size: size,
          tooltip: 'Google Drive library',
          icon: Icons.add_to_drive,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (context) => const MokuroDrivePage()),
          ),
        ),
      ),
      FloatingSearchBarAction(
        child: JidoujishoIconButton(
          size: size,
          tooltip: 'Browse catalog',
          icon: Icons.travel_explore,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (context) => const MokuroCatalogPage()),
          ),
        ),
      ),
      FloatingSearchBarAction(
        child: JidoujishoIconButton(
          size: size,
          tooltip: 'Import .cbz / .zip',
          icon: Icons.upload_file,
          onTap: () => importFromDevice(context: context),
        ),
      ),
    ];
  }

  /// Import volumes from device storage: pick one or more `.cbz`/`.zip`
  /// archives and, optionally, their `.mokuro` files (matched by name).
  Future<void> importFromDevice({required BuildContext context}) async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.any,
      dialogTitle: 'Pick .cbz/.zip volumes and their .mokuro files',
    );
    if (result == null || result.files.isEmpty) {
      return;
    }

    final archives = <File>[];
    final mokuros = <String, File>{};
    for (final f in result.files) {
      final path = f.path;
      if (path == null) {
        continue;
      }
      final lower = path.toLowerCase();
      if (lower.endsWith('.cbz') || lower.endsWith('.zip')) {
        archives.add(File(path));
      } else if (lower.endsWith('.mokuro')) {
        mokuros[_stem(path)] = File(path);
      }
    }
    if (archives.isEmpty) {
      Fluttertoast.showToast(msg: 'Pick at least one .cbz or .zip volume');
      return;
    }

    // The picker hands over copies in the app's cache directory, not the
    // originals. Once a volume is unpacked into the library its copy (often
    // hundreds of MB) is dead weight, so remove it. A .mokuro file goes once
    // every archive that shares its name has been imported.
    final pendingByStem = <String, int>{};
    for (final archive in archives) {
      pendingByStem.update(_stem(archive.path), (n) => n + 1, ifAbsent: () => 1);
    }

    for (final archive in archives) {
      final stem = _stem(archive.path);
      MokuroDownloadManager.instance.enqueue(
        MokuroDownloadJob(
          id: 'file:${archive.path}',
          title: stem,
          run: (onProgress, cancelToken) async {
            onProgress(0.1);
            final volume = await MokuroLibrary.instance.importArchive(
              archive: archive,
              mokuroFile: mokuros[stem],
              origin: MokuroVolumeOrigin.file,
              sourceRef: archive.path,
            );
            await MokuroVolumeDataStore.instance.markVolumeAdded(volume);
            await _deletePickerCopy(archive);
            final remaining = (pendingByStem[stem] ?? 1) - 1;
            pendingByStem[stem] = remaining;
            final mokuro = mokuros[stem];
            if (remaining <= 0 && mokuro != null) {
              await _deletePickerCopy(mokuro);
            }
            onProgress(1);
            return volume;
          },
        ),
      );
    }
    Fluttertoast.showToast(
        msg: archives.length == 1
            ? 'Importing ${_stem(archives.first.path)}…'
            : 'Importing ${archives.length} volumes…');
  }

  /// Delete [file] if it is one of the copies `file_picker` makes under the
  /// cache directory. Anything else (a real path on storage) is left alone.
  static Future<void> _deletePickerCopy(File file) async {
    try {
      final cache = await getTemporaryDirectory();
      if (p.isWithin(p.join(cache.path, 'file_picker'), file.path) &&
          file.existsSync()) {
        await file.delete();
      }
    } catch (e) {
      debugPrint('Could not remove the picked copy ${file.path}: $e');
    }
  }

  static String _stem(String path) {
    final name = path.split(Platform.pathSeparator).last;
    final dot = name.lastIndexOf('.');
    return dot == -1 ? name : name.substring(0, dot);
  }

  /// Whether the volume buttons turn pages.
  bool get volumePageTurningEnabled =>
      MokuroReaderSettings.instance.volumeKeysTurnPages;

  /// The page image to put on a card is passed as [data]: the absolute path
  /// of the page file on the device.
  @override
  Future<List<NetworkToFileImage>> generateImages({
    required AppModel appModel,
    required MediaItem item,
    List<Subtitle>? subtitles,
    SubtitleOptions? options,
    String? data,
  }) async {
    if (data == null || !File(data).existsSync()) {
      return [];
    }

    Directory appDirDoc = await getApplicationSupportDirectory();
    Directory previewDir = Directory('${appDirDoc.path}/mokuroImagePreview');
    if (previewDir.existsSync()) {
      previewDir.deleteSync(recursive: true);
    }
    String timestamp = DateFormat('yyyyMMddTkkmmss').format(DateTime.now());
    Directory imageDir = Directory('${previewDir.path}/$timestamp')
      ..createSync(recursive: true);

    File file = appModel.getPreviewImageFile(imageDir, 0);
    File(data).copySync(file.path);
    return [NetworkToFileImage(file: file)];
  }
}
