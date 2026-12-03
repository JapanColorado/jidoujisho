import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:yuuna/mokuro.dart';

/// Where a downloaded volume came from.
enum MokuroVolumeOrigin {
  /// A mokuro-bunko catalog such as catalog.mokuro.moe.
  catalog,

  /// The user's Google Drive `mokuro-reader/` folder.
  drive,

  /// A file picked from device storage.
  file,
}

/// A volume stored on the device, ready to read offline.
class LocalMokuroVolume {
  /// Initialise this object.
  LocalMokuroVolume({
    required this.volumeUuid,
    required this.seriesUuid,
    required this.seriesTitle,
    required this.volumeTitle,
    required this.pageFiles,
    required this.pageCharCounts,
    required this.origin,
    required this.addedOn,
    required this.hasOcr,
    this.sourceRef,
  });

  /// Restore from [toJson].
  factory LocalMokuroVolume.fromJson(Map<String, dynamic> json) {
    return LocalMokuroVolume(
      volumeUuid: json['volumeUuid'] as String,
      seriesUuid: (json['seriesUuid'] ?? '') as String,
      seriesTitle: (json['seriesTitle'] ?? '') as String,
      volumeTitle: (json['volumeTitle'] ?? '') as String,
      pageFiles: ((json['pageFiles'] as List?) ?? []).cast<String>(),
      pageCharCounts: ((json['pageCharCounts'] as List?) ?? []).cast<int>(),
      origin: MokuroVolumeOrigin.values.firstWhere(
        (e) => e.name == json['origin'],
        orElse: () => MokuroVolumeOrigin.file,
      ),
      addedOn: DateTime.tryParse((json['addedOn'] ?? '') as String) ??
          DateTime.now(),
      hasOcr: (json['hasOcr'] ?? true) as bool,
      sourceRef: json['sourceRef'] as String?,
    );
  }

  /// reader.mokuro.app's `volume_uuid`.
  final String volumeUuid;

  /// reader.mokuro.app's `series_uuid` (`title_uuid` in the .mokuro file).
  final String seriesUuid;

  /// Series title.
  final String seriesTitle;

  /// Volume title.
  final String volumeTitle;

  /// Page image file names inside the volume's `pages/` directory, in order.
  final List<String> pageFiles;

  /// Character count per page, for reader.mokuro.app's `chars` figures.
  final List<int> pageCharCounts;

  /// Where this volume came from.
  final MokuroVolumeOrigin origin;

  /// Origin-specific reference: `<series>/<volume>` for a catalog download,
  /// the Drive file id of the archive for a Drive download.
  final String? sourceRef;

  /// When the volume was added to the device.
  final DateTime addedOn;

  /// Whether a .mokuro file came with the volume. Image-only volumes are
  /// readable but have nothing to look up.
  final bool hasOcr;

  /// Number of pages.
  int get pageCount => pageFiles.length;

  /// Total characters.
  int get charCount => pageCharCounts.sum;

  /// Characters on pages up to and including [pageIndex].
  int charsUpToPage(int pageIndex) {
    int sum = 0;
    for (int i = 0; i <= pageIndex && i < pageCharCounts.length; i++) {
      sum += pageCharCounts[i];
    }
    return sum;
  }

  /// Serialise for the library index.
  Map<String, dynamic> toJson() => {
        'volumeUuid': volumeUuid,
        'seriesUuid': seriesUuid,
        'seriesTitle': seriesTitle,
        'volumeTitle': volumeTitle,
        'pageFiles': pageFiles,
        'pageCharCounts': pageCharCounts,
        'origin': origin.name,
        'sourceRef': sourceRef,
        'addedOn': addedOn.toIso8601String(),
        'hasOcr': hasOcr,
      };
}

/// The on-device library of downloaded and imported Mokuro volumes.
///
/// Layout under the app support directory:
/// ```
/// mokuro/
///   library.json                 index: List<LocalMokuroVolume>
///   volumes/<volume_uuid>/
///     volume.mokuro              OCR (absent for image-only volumes)
///     pages/0000.jpg ...         page images in reading order
/// ```
class MokuroLibrary extends ChangeNotifier {
  MokuroLibrary._();

  /// The singleton instance.
  static final MokuroLibrary instance = MokuroLibrary._();

  late Directory _root;
  final Map<String, LocalMokuroVolume> _volumes = {};
  final Map<String, MokuroVolumeData> _dataCache = {};
  bool _initialised = false;

  /// Root directory of the library.
  Directory get root => _root;

  /// Load the library index. Safe to call more than once.
  Future<void> initialise() async {
    if (_initialised) {
      return;
    }
    final support = await getApplicationSupportDirectory();
    _root = Directory(p.join(support.path, 'mokuro'));
    _root.createSync(recursive: true);
    Directory(p.join(_root.path, 'volumes')).createSync(recursive: true);

    final index = File(p.join(_root.path, 'library.json'));
    if (index.existsSync()) {
      try {
        final list = jsonDecode(index.readAsStringSync()) as List;
        for (final e in list) {
          final volume =
              LocalMokuroVolume.fromJson((e as Map).cast<String, dynamic>());
          if (volumeDirectory(volume.volumeUuid).existsSync()) {
            _volumes[volume.volumeUuid] = volume;
          }
        }
      } catch (e) {
        debugPrint('Mokuro library index unreadable: $e');
      }
    }
    _initialised = true;
  }

  /// All volumes, newest first.
  List<LocalMokuroVolume> get volumes => _volumes.values.toList()
    ..sort((a, b) => b.addedOn.compareTo(a.addedOn));

  /// Look up a volume by its `volume_uuid`.
  LocalMokuroVolume? volumeByUuid(String uuid) => _volumes[uuid];

  /// Find a volume by origin and [LocalMokuroVolume.sourceRef].
  LocalMokuroVolume? volumeBySource(MokuroVolumeOrigin origin, String ref) =>
      _volumes.values.firstWhereOrNull(
          (v) => v.origin == origin && v.sourceRef == ref);

  /// Directory holding one volume.
  Directory volumeDirectory(String uuid) =>
      Directory(p.join(_root.path, 'volumes', uuid));

  /// Image file of page [index] of [volume].
  File pageFile(LocalMokuroVolume volume, int index) => File(p.join(
      volumeDirectory(volume.volumeUuid).path,
      'pages',
      volume.pageFiles[index]));

  /// Cover image: the first page.
  File? coverFile(LocalMokuroVolume volume) =>
      volume.pageFiles.isEmpty ? null : pageFile(volume, 0);

  /// Load and cache a volume's OCR. Image-only volumes get pages with no
  /// blocks.
  Future<MokuroVolumeData> loadVolumeData(LocalMokuroVolume volume) async {
    final cached = _dataCache[volume.volumeUuid];
    if (cached != null) {
      return cached;
    }
    final file =
        File(p.join(volumeDirectory(volume.volumeUuid).path, 'volume.mokuro'));
    MokuroVolumeData? parsed;
    if (volume.hasOcr && file.existsSync()) {
      final text = await file.readAsString();
      final loaded = await Isolate.run(() => MokuroVolumeData.parse(text));
      // The reader indexes the OCR pages by page file. A .mokuro that does
      // not have exactly one entry per page (an empty `pages` list was kept
      // on import) would throw there on the first page, so read such a
      // volume as image-only instead.
      if (loaded.pages.length == volume.pageFiles.length) {
        parsed = loaded;
      }
    }
    final MokuroVolumeData data = parsed ??
        MokuroVolumeData(
          version: '',
          title: volume.seriesTitle,
          titleUuid: volume.seriesUuid,
          volume: volume.volumeTitle,
          volumeUuid: volume.volumeUuid,
          pages: volume.pageFiles
              .map((f) => MokuroPage(
                  imgWidth: 0, imgHeight: 0, imgPath: f, blocks: const []))
              .toList(),
        );
    _dataCache
      ..clear()
      ..[volume.volumeUuid] = data;
    return data;
  }

  /// Import a volume from a `.cbz`/`.zip` archive of page images.
  ///
  /// The OCR comes from [mokuroFile] if given, otherwise from a `.mokuro`
  /// file inside the archive. Without either the volume is image-only and
  /// gets a uuid derived from the archive's name and size. Titles fall back
  /// to the .mokuro file's, then to [seriesTitle]/[volumeTitle], then to the
  /// archive name. Importing a volume that is already in the library replaces
  /// it.
  Future<LocalMokuroVolume> importArchive({
    required File archive,
    required MokuroVolumeOrigin origin,
    File? mokuroFile,
    String? seriesTitle,
    String? volumeTitle,
    String? sourceRef,
  }) async {
    await initialise();
    final staging = Directory(p.join(_root.path, 'staging',
        DateTime.now().microsecondsSinceEpoch.toString()));
    staging.createSync(recursive: true);

    try {
      final result = await Isolate.run(() => _extractVolume(
            archivePath: archive.path,
            mokuroPath: mokuroFile?.path,
            stagingPath: staging.path,
          ));

      final archiveName = p.basenameWithoutExtension(archive.path);
      final data = result.data;
      String uuid = data?.volumeUuid ?? '';
      if (uuid.isEmpty) {
        final digest = sha1.convert(
            utf8.encode('$archiveName:${archive.lengthSync()}'));
        uuid = 'local-${digest.toString().substring(0, 24)}';
      }

      final volume = LocalMokuroVolume(
        volumeUuid: uuid,
        seriesUuid: data?.titleUuid ?? '',
        seriesTitle: _firstNonEmpty(
            [data?.title, seriesTitle, archiveName]),
        volumeTitle: _firstNonEmpty(
            [data?.volume, volumeTitle, archiveName]),
        pageFiles: result.pageFiles,
        pageCharCounts: result.pageCharCounts,
        origin: origin,
        sourceRef: sourceRef,
        addedOn: DateTime.now(),
        // A .mokuro with no pages still names the volume (uuid and titles
        // for sync) but there is no text in it to look up.
        hasOcr: data != null && data.pages.isNotEmpty,
      );

      final target = volumeDirectory(uuid);
      if (target.existsSync()) {
        target.deleteSync(recursive: true);
      }
      staging.renameSync(target.path);
      _volumes[uuid] = volume;
      _dataCache.remove(uuid);
      _saveIndex();
      notifyListeners();
      return volume;
    } finally {
      if (staging.existsSync()) {
        staging.deleteSync(recursive: true);
      }
    }
  }

  /// Remove a volume and its files.
  Future<void> deleteVolume(String uuid) async {
    final dir = volumeDirectory(uuid);
    if (dir.existsSync()) {
      await dir.delete(recursive: true);
    }
    _volumes.remove(uuid);
    _dataCache.remove(uuid);
    _saveIndex();
    notifyListeners();
  }

  void _saveIndex() {
    final index = File(p.join(_root.path, 'library.json'));
    final tmp = File('${index.path}.tmp');
    tmp.writeAsStringSync(
        jsonEncode(_volumes.values.map((v) => v.toJson()).toList()));
    tmp.renameSync(index.path);
  }

  static String _firstNonEmpty(List<String?> values) =>
      values.firstWhere((v) => v != null && v.trim().isNotEmpty,
          orElse: () => '') ??
      '';
}

class _ExtractResult {
  _ExtractResult(this.data, this.pageFiles, this.pageCharCounts);
  final MokuroVolumeData? data;
  final List<String> pageFiles;
  final List<int> pageCharCounts;
}

const _imageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
};

String _normalise(String path) =>
    p.posix.withoutExtension(path.replaceAll('\\', '/')).toLowerCase();

/// Runs in an isolate: unpack page images into `<staging>/pages/` in reading
/// order and copy the .mokuro file to `<staging>/volume.mokuro`.
_ExtractResult _extractVolume({
  required String archivePath,
  required String? mokuroPath,
  required String stagingPath,
}) {
  final input = InputFileStream(archivePath);
  try {
    final archive = ZipDecoder().decodeBuffer(input);
    final images = archive.files
        .where((f) =>
            f.isFile &&
            !p.posix.basename(f.name).startsWith('.') &&
            !f.name.contains('__MACOSX') &&
            _imageExtensions.contains(p.extension(f.name).toLowerCase()))
        .toList()
      ..sort((a, b) => compareNatural(a.name, b.name));

    String? mokuroText;
    if (mokuroPath != null) {
      mokuroText = File(mokuroPath).readAsStringSync();
    } else {
      final inner = archive.files.firstWhereOrNull(
          (f) => f.isFile && f.name.toLowerCase().endsWith('.mokuro'));
      if (inner != null) {
        mokuroText = utf8.decode(inner.content as List<int>);
      }
    }

    MokuroVolumeData? data;
    if (mokuroText != null) {
      data = MokuroVolumeData.parse(mokuroText);
      File(p.join(stagingPath, 'volume.mokuro')).writeAsStringSync(mokuroText);
    }

    // Order pages by the .mokuro file when there is one, matching each page's
    // img_path against archive entries by full path, then by path suffix,
    // then by base name.
    List<ArchiveFile> ordered = images;
    List<int> charCounts = List.filled(images.length, 0);
    if (data != null && data.pages.isNotEmpty) {
      final byFull = {for (final f in images) _normalise(f.name): f};
      final byBase = <String, ArchiveFile>{};
      for (final f in images) {
        byBase.putIfAbsent(_normalise(p.posix.basename(f.name)), () => f);
      }
      final matched = <ArchiveFile>[];
      final counts = <int>[];
      for (final page in data.pages) {
        final key = _normalise(page.imgPath);
        ArchiveFile? f = byFull[key] ??
            images.firstWhereOrNull((i) => _normalise(i.name).endsWith('/$key')) ??
            byBase[_normalise(p.posix.basename(page.imgPath))];
        if (f != null) {
          matched.add(f);
          counts.add(page.charCount);
        }
      }
      if (matched.length == data.pages.length) {
        ordered = matched;
        charCounts = counts;
      } else {
        // Fall back to name order if the .mokuro doesn't line up with the
        // archive; keep the OCR only when page counts agree.
        if (images.length == data.pages.length) {
          charCounts = data.pages.map((e) => e.charCount).toList();
        } else {
          data = null;
          File(p.join(stagingPath, 'volume.mokuro')).deleteSync();
        }
      }
    }

    final pagesDir = Directory(p.join(stagingPath, 'pages'))..createSync();
    final names = <String>[];
    for (int i = 0; i < ordered.length; i++) {
      final f = ordered[i];
      final name =
          '${i.toString().padLeft(4, '0')}${p.extension(f.name).toLowerCase()}';
      final out = OutputFileStream(p.join(pagesDir.path, name));
      f.writeContent(out);
      out.closeSync();
      names.add(name);
    }

    return _ExtractResult(data, names, charCounts);
  } finally {
    input.closeSync();
  }
}
