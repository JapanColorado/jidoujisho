import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:yuuna/mokuro.dart';

/// An error from talking to a mokuro-bunko server, worded for the user.
class BunkoException implements Exception {
  /// Initialise this object.
  BunkoException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => message;
}

/// A series' titles from the catalog's metadata (any may be missing).
class BunkoTitles {
  /// Initialise this object.
  const BunkoTitles({this.native, this.romaji, this.english});

  /// Parse the `titles` object.
  factory BunkoTitles.fromJson(Object? json) {
    if (json is! Map) {
      return const BunkoTitles();
    }
    return BunkoTitles(
      native: _nonBlank(json['native']),
      romaji: _nonBlank(json['romaji']),
      english: _nonBlank(json['english']),
    );
  }

  /// Title in its original language, usually Japanese.
  final String? native;

  /// Romanised title.
  final String? romaji;

  /// English title.
  final String? english;
}

/// Community data (AniList/MyAnimeList) attached to a series.
class BunkoCommunity {
  /// Initialise this object.
  const BunkoCommunity({
    required this.tags,
    required this.genres,
    this.score,
    this.source,
  });

  /// Parse the `community` object.
  static BunkoCommunity? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    return BunkoCommunity(
      score: _toDouble(json['score']),
      tags: _stringList(json['tags']),
      genres: _stringList(json['genres']),
      source: _nonBlank(json['source']),
    );
  }

  /// Average score out of 100.
  final double? score;

  /// Descriptive tags.
  final List<String> tags;

  /// Genres.
  final List<String> genres;

  /// Where the data came from, such as `anilist`.
  final String? source;
}

/// One series in the catalog's library listing.
class BunkoSeries {
  /// Initialise this object.
  const BunkoSeries({
    required this.name,
    required this.path,
    required this.volumeCount,
    required this.titles,
    this.cover,
    this.latestVolumeModified,
    this.totalPages,
    this.totalChars,
    this.missingPages = 0,
    this.damagedVolumes = 0,
    this.tag,
    this.community,
  });

  /// Parse an entry of `/catalog/api/library`.
  factory BunkoSeries.fromJson(Map<String, dynamic> json) {
    final name = (json['name'] ?? '').toString();
    final modified = _toDouble(json['latest_volume_modified']);
    return BunkoSeries(
      name: name,
      path: _nonBlank(json['path']) ?? name,
      cover: _nonBlank(json['cover']),
      volumeCount: _toInt(json['volume_count']) ?? 0,
      latestVolumeModified: modified == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch((modified * 1000).round()),
      totalPages: _toInt(json['total_pages']),
      totalChars: _toInt(json['total_chars']),
      missingPages: _toInt(json['missing_pages']) ?? 0,
      damagedVolumes: _toInt(json['damaged_volumes']) ?? 0,
      titles: BunkoTitles.fromJson(json['titles']),
      tag: _nonBlank(json['tag']),
      community: BunkoCommunity.fromJson(json['community']),
    );
  }

  /// Folder name on the server; the key for every other API call.
  final String name;

  /// Folder path (the same as [name] on current servers).
  final String path;

  /// Library-relative cover path, for [BunkoClient.coverUrl].
  final String? cover;

  /// Number of volumes.
  final int volumeCount;

  /// When the newest volume's archive last changed.
  final DateTime? latestVolumeModified;

  /// Pages across all volumes.
  final int? totalPages;

  /// OCR characters across all volumes.
  final int? totalChars;

  /// Pages the .mokuro files mention that aren't in the archives.
  final int missingPages;

  /// Volumes with missing pages.
  final int damagedVolumes;

  /// Titles from the catalog's metadata.
  final BunkoTitles titles;

  /// A free-form label such as "HD Scan".
  final String? tag;

  /// Community score, tags and genres.
  final BunkoCommunity? community;

  /// Main title: the native (Japanese) one where known.
  String get displayTitle => titles.native ?? titles.romaji ?? name;

  /// Secondary title shown under [displayTitle], if it says something new.
  String? get subtitle {
    final title = displayTitle;
    for (final candidate in [titles.romaji, titles.english, name]) {
      if (candidate != null && candidate != title) {
        return candidate;
      }
    }
    return null;
  }

  /// Key for sorting by title: the romanised title, so Japanese and English
  /// names sort together.
  String get sortKey => (titles.romaji ?? titles.english ?? name).toLowerCase();

  /// Whether every word of [query] appears in one of the titles.
  bool matches(String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+'))
      ..removeWhere((w) => w.isEmpty);
    if (words.isEmpty) {
      return true;
    }
    final haystack = [
      name,
      titles.native,
      titles.romaji,
      titles.english,
    ].whereType<String>().join('\n').toLowerCase();
    return words.every(haystack.contains);
  }
}

/// A series' detail from `/catalog/api/series`.
class BunkoSeriesDetail {
  /// Initialise this object.
  const BunkoSeriesDetail({
    required this.name,
    required this.volumes,
    this.cover,
  });

  /// Parse the response. Volumes come back in natural order.
  factory BunkoSeriesDetail.fromJson(Map<String, dynamic> json) {
    final volumes = ((json['volumes'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => BunkoVolume.fromJson(e.cast<String, dynamic>()))
        .toList()
      ..sort((a, b) => compareNatural(a.name, b.name));
    return BunkoSeriesDetail(
      name: (json['name'] ?? '').toString(),
      cover: _nonBlank(json['cover']),
      volumes: volumes,
    );
  }

  /// Folder name.
  final String name;

  /// Library-relative cover path.
  final String? cover;

  /// The series' volumes.
  final List<BunkoVolume> volumes;
}

/// One volume of a series.
class BunkoVolume {
  /// Initialise this object.
  const BunkoVolume({
    required this.name,
    this.cover,
    this.ocrPending = false,
    this.ocrActive = false,
    this.ocrFailed = false,
    this.ocrFailure,
    this.ocrPercent,
    this.pageCount,
    this.missingPages = 0,
  });

  /// Parse an entry of the series' `volumes`.
  factory BunkoVolume.fromJson(Map<String, dynamic> json) {
    final progress = json['ocr_progress'];
    return BunkoVolume(
      name: (json['name'] ?? '').toString(),
      cover: _nonBlank(json['cover']),
      ocrPending: json['ocr_pending'] == true,
      ocrActive: json['ocr_active'] == true,
      ocrFailed: json['ocr_failed'] == true,
      ocrFailure: _nonBlank(json['ocr_failure']),
      ocrPercent: progress is Map ? _toDouble(progress['percent']) : null,
      pageCount: _toInt(json['page_count']),
      missingPages: _toInt(json['missing_pages']) ?? 0,
    );
  }

  /// Volume name: the archive's file name without `.cbz`.
  final String name;

  /// Library-relative cover path.
  final String? cover;

  /// The server has no OCR for this volume yet and hasn't started on it.
  final bool ocrPending;

  /// The server is running OCR on this volume right now.
  final bool ocrActive;

  /// OCR keeps failing on this volume.
  final bool ocrFailed;

  /// Why OCR failed, in plain words.
  final String? ocrFailure;

  /// OCR progress while [ocrActive].
  final double? ocrPercent;

  /// Pages in the volume.
  final int? pageCount;

  /// Pages the .mokuro file mentions that aren't in the archive.
  final int missingPages;

  /// Whether OCR is available right now.
  bool get hasOcr => !ocrPending && !ocrActive;
}

/// A file listed in a volume manifest.
class BunkoFile {
  /// Initialise this object.
  const BunkoFile({required this.url, this.size, this.modified, this.sha256});

  /// Parse a manifest file entry.
  static BunkoFile? fromJson(Object? json) {
    if (json is! Map || json['url'] is! String) {
      return null;
    }
    return BunkoFile(
      url: json['url'] as String,
      size: _toInt(json['size']),
      modified: DateTime.tryParse((json['modified'] ?? '').toString()),
      sha256: _nonBlank(json['sha256'])?.toLowerCase(),
    );
  }

  /// URL, usually server-relative and already percent-encoded.
  final String url;

  /// Size in bytes.
  final int? size;

  /// Last modified.
  final DateTime? modified;

  /// SHA-256 of the (decompressed) file, when the server has it cached.
  final String? sha256;
}

/// The files that make up a volume, from `/catalog/api/manifest`.
class BunkoManifest {
  /// Initialise this object.
  const BunkoManifest({
    required this.series,
    required this.volume,
    required this.archive,
    required this.layers,
    this.version = 1,
    this.ocr,
    this.cover,
    this.seriesFile,
    this.ocrPending = false,
  });

  /// Parse the manifest.
  factory BunkoManifest.fromJson(Map<String, dynamic> json) {
    final archive = BunkoFile.fromJson(json['archive']);
    if (archive == null) {
      throw BunkoException('The server sent a manifest with no archive.');
    }
    return BunkoManifest(
      version: _toInt(json['version']) ?? 1,
      series: (json['series'] ?? '').toString(),
      volume: (json['volume'] ?? '').toString(),
      archive: archive,
      ocr: BunkoFile.fromJson(json['ocr']),
      layers: ((json['layers'] as List?) ?? [])
          .map(BunkoFile.fromJson)
          .whereType<BunkoFile>()
          .toList(),
      cover: BunkoFile.fromJson(json['cover']),
      seriesFile: BunkoFile.fromJson(json['series_file']),
      ocrPending:
          (json['pending'] is List) && (json['pending'] as List).isNotEmpty,
    );
  }

  /// Manifest format version.
  final int version;

  /// Series folder name.
  final String series;

  /// Volume name.
  final String volume;

  /// The `.cbz` of page images.
  final BunkoFile archive;

  /// The primary `.mokuro` (or `.mokuro.gz`) OCR file, if any.
  final BunkoFile? ocr;

  /// Alternative OCR layers (`<volume>.<id>.mokuro`).
  final List<BunkoFile> layers;

  /// Cover image.
  final BunkoFile? cover;

  /// The series' `series.json`.
  final BunkoFile? seriesFile;

  /// The server has OCR work queued for this volume.
  final bool ocrPending;

  /// The OCR file to download: the primary one, else the first layer.
  BunkoFile? get bestOcr => ocr ?? layers.firstOrNull;
}

/// Client for a mokuro-bunko server's public catalog, such as
/// catalog.mokuro.moe.
class BunkoClient {
  /// Create a client for [baseUrl].
  BunkoClient({String baseUrl = defaultBaseUrl}) : _baseUrl = _trim(baseUrl);

  /// The shared client.
  static final BunkoClient instance = BunkoClient();

  /// The public catalog (catalog.mokuro.moe redirects here).
  static const String defaultBaseUrl = 'https://mokuro.moe';

  static const String _cacheFileName = 'catalog-cache.json';

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 60),
  ));

  String _baseUrl;
  List<BunkoSeries>? _library;
  DateTime? _libraryFetchedAt;

  /// Server address, without a trailing slash.
  String get baseUrl => _baseUrl;

  /// Point the client at another server. Clears the in-memory catalog.
  set baseUrl(String value) {
    final trimmed = _trim(value);
    if (trimmed != _baseUrl) {
      _baseUrl = trimmed;
      _library = null;
      _libraryFetchedAt = null;
    }
  }

  /// The catalog as last fetched this session, if any.
  List<BunkoSeries>? get library => _library;

  /// When the catalog in [library] (or the disk cache) was fetched.
  DateTime? get libraryFetchedAt => _libraryFetchedAt;

  /// Absolute URL for a server path or server-relative URL.
  String resolve(String url) => Uri.parse('$_baseUrl/').resolve(url).toString();

  /// Image URL of a library-relative cover path from the catalog.
  String? coverUrl(String? coverPath) {
    if (coverPath == null || coverPath.isEmpty) {
      return null;
    }
    return '$_baseUrl/catalog/api/cover?path=${Uri.encodeComponent(coverPath)}';
  }

  /// The catalog from memory, or failing that from the disk cache written by
  /// the last successful [fetchLibrary]. Returns null when there's neither.
  Future<List<BunkoSeries>?> cachedLibrary() async {
    if (_library != null) {
      return _library;
    }
    try {
      final file = await _cacheFile();
      if (!file.existsSync()) {
        return null;
      }
      final base = _baseUrl;
      final path = file.path;
      final cached = await _readCacheInIsolate(path, base);
      if (cached == null || _baseUrl != base) {
        return null;
      }
      _library ??= cached.series;
      _libraryFetchedAt ??= cached.fetchedAt;
      return _library;
    } catch (e) {
      debugPrint('Mokuro catalog cache unreadable: $e');
      return null;
    }
  }

  /// Fetch every series in the catalog. Returns the copy already fetched this
  /// session unless [refresh] is set. A successful fetch is saved to disk for
  /// [cachedLibrary].
  Future<List<BunkoSeries>> fetchLibrary({bool refresh = false}) async {
    if (!refresh && _library != null) {
      return _library!;
    }
    final base = _baseUrl;
    final body = await _getText('$base/catalog/api/library');
    String? cachePath;
    try {
      cachePath = (await _cacheFile()).path;
    } catch (e) {
      debugPrint('Mokuro catalog cache unavailable: $e');
    }
    final fetchedAt = DateTime.now();
    final series =
        await _parseLibraryInIsolate(body, cachePath, base, fetchedAt);
    if (_baseUrl == base) {
      _library = series;
      _libraryFetchedAt = fetchedAt;
    }
    return series;
  }

  /// Fetch a series' volumes by folder name.
  Future<BunkoSeriesDetail> fetchSeries(String name) async {
    final json = await _getJson(
        '$_baseUrl/catalog/api/series?name=${Uri.encodeComponent(name)}');
    return BunkoSeriesDetail.fromJson(json);
  }

  /// Fetch the file manifest of one volume.
  Future<BunkoManifest> fetchManifest(String series, String volume) async {
    final json = await _getJson('$_baseUrl/catalog/api/manifest'
        '?series=${Uri.encodeComponent(series)}'
        '&volume=${Uri.encodeComponent(volume)}');
    return BunkoManifest.fromJson(json);
  }

  /// [LocalMokuroVolume.sourceRef] of a catalog volume.
  static String sourceRef(String series, String volume) => '$series/$volume';

  /// [MokuroDownloadJob.id] of a catalog volume.
  static String jobId(String series, String volume) =>
      'catalog:${sourceRef(series, volume)}';

  /// The downloaded copy of a catalog volume, if any.
  static LocalMokuroVolume? localVolume(String series, String volume) =>
      MokuroLibrary.instance.volumeBySource(
          MokuroVolumeOrigin.catalog, sourceRef(series, volume));

  /// A [MokuroDownloadManager] job that runs [downloadVolume].
  MokuroDownloadJob downloadJob(String series, BunkoVolume volume) {
    return MokuroDownloadJob(
      id: jobId(series, volume.name),
      title: volume.name,
      run: (onProgress, cancelToken) => downloadVolume(
        series,
        volume,
        onProgress: onProgress,
        cancelToken: cancelToken,
      ),
    );
  }

  /// Download a volume's archive and OCR and add it to [MokuroLibrary].
  ///
  /// [onProgress] gets 0..1. A volume without OCR on the server (still
  /// pending, or failed) is imported image-only: the result's
  /// [LocalMokuroVolume.hasOcr] is false. Re-downloading a volume replaces the
  /// earlier copy.
  Future<LocalMokuroVolume> downloadVolume(
    String series,
    BunkoVolume volume, {
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    onProgress?.call(0);
    final manifest =
        await _manifestOrFallback(series, volume.name, cancelToken);
    final ocr = manifest.bestOcr;

    final temp = await getTemporaryDirectory();
    final work = Directory(p.join(temp.path, 'mokuro-download',
        '${sha1.convert(utf8.encode(sourceRef(series, volume.name))).toString().substring(0, 12)}-${DateTime.now().microsecondsSinceEpoch}'));
    await work.create(recursive: true);

    try {
      final stem = _safeFileName(volume.name);
      final archiveFile = File(p.join(work.path, '$stem.cbz'));

      // Weight progress by expected sizes; the import takes the last 5%.
      final archiveSize = manifest.archive.size ?? 0;
      final ocrSize = ocr?.size ?? 0;
      final totalSize = archiveSize + ocrSize;
      final archiveShare = totalSize > 0 ? archiveSize / totalSize : 0.95;
      double ocrDone = 0;
      double archiveDone = 0;
      void report() => onProgress?.call(
          0.95 * (archiveShare * archiveDone + (1 - archiveShare) * ocrDone));

      File? mokuroFile;
      if (ocr != null) {
        mokuroFile =
            await _downloadOcr(ocr, work, stem, cancelToken, (fraction) {
          ocrDone = fraction;
          report();
        });
      }

      await _download(
        resolve(manifest.archive.url),
        archiveFile,
        cancelToken: cancelToken,
        onProgress: (fraction) {
          archiveDone = fraction;
          report();
        },
      );
      final expected = manifest.archive.size;
      if (expected != null && expected > 0) {
        final actual = await archiveFile.length();
        if (actual != expected) {
          throw BunkoException(
              'The download was cut short ($actual of $expected bytes).');
        }
      }

      if (cancelToken?.isCancelled ?? false) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: manifest.archive.url),
          reason: cancelToken?.cancelError?.error,
        );
      }

      final previous = localVolume(series, volume.name);
      final imported = await MokuroLibrary.instance.importArchive(
        archive: archiveFile,
        mokuroFile: mokuroFile,
        origin: MokuroVolumeOrigin.catalog,
        sourceRef: sourceRef(series, volume.name),
        seriesTitle: series,
        volumeTitle: volume.name,
      );
      // An image-only copy has a made-up uuid, so a later download with OCR
      // lands beside it rather than replacing it.
      if (previous != null && previous.volumeUuid != imported.volumeUuid) {
        await MokuroLibrary.instance.deleteVolume(previous.volumeUuid);
      }
      onProgress?.call(1);
      return imported;
    } finally {
      try {
        if (work.existsSync()) {
          await work.delete(recursive: true);
        }
      } catch (e) {
        debugPrint('Could not remove $work: $e');
      }
    }
  }

  /// Download and verify the OCR file. Returns null (image-only) when the
  /// server lists one but doesn't have it any more.
  Future<File?> _downloadOcr(
    BunkoFile ocr,
    Directory work,
    String stem,
    CancelToken? cancelToken,
    void Function(double fraction) onProgress,
  ) async {
    final gzipped = Uri.parse(ocr.url).path.toLowerCase().endsWith('.gz');
    final raw =
        File(p.join(work.path, gzipped ? '$stem.mokuro.gz' : '$stem.mokuro'));
    try {
      await _download(resolve(ocr.url), raw,
          cancelToken: cancelToken, onProgress: onProgress);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return null;
      }
      rethrow;
    }

    File mokuro = raw;
    if (gzipped) {
      mokuro = File(p.join(work.path, '$stem.mokuro'));
      await _gunzipInIsolate(raw.path, mokuro.path);
    }

    final expectedHash = ocr.sha256;
    if (expectedHash != null && expectedHash.length == 64) {
      final actual = await _sha256InIsolate(mokuro.path);
      if (actual != expectedHash) {
        throw BunkoException(
            'The OCR file failed its checksum. Try downloading again.');
      }
    }
    return mokuro;
  }

  /// The volume's manifest, or the classic `/mokuro-reader/` paths for a
  /// server too old to have one.
  Future<BunkoManifest> _manifestOrFallback(
      String series, String volume, CancelToken? cancelToken) async {
    try {
      final json = await _getJson(
        '$_baseUrl/catalog/api/manifest'
        '?series=${Uri.encodeComponent(series)}'
        '&volume=${Uri.encodeComponent(volume)}',
        cancelToken: cancelToken,
      );
      return BunkoManifest.fromJson(json);
    } on DioException catch (e) {
      final body = e.response?.data?.toString() ?? '';
      if (e.response?.statusCode != 404 || body.contains('Volume not found')) {
        rethrow;
      }
    }
    final stem =
        '/mokuro-reader/${_encodeSegment(series)}/${_encodeSegment(volume)}';
    return BunkoManifest(
      series: series,
      volume: volume,
      archive: BunkoFile(url: '$stem.cbz'),
      ocr: BunkoFile(url: '$stem.mokuro'),
      layers: const [],
    );
  }

  Future<void> _download(
    String url,
    File target, {
    required void Function(double fraction) onProgress,
    CancelToken? cancelToken,
  }) async {
    await _dio.download(
      url,
      target.path,
      cancelToken: cancelToken,
      onReceiveProgress: (received, total) {
        if (total > 0) {
          onProgress((received / total).clamp(0.0, 1.0));
        }
      },
    );
    onProgress(1);
  }

  Future<String> _getText(String url, {CancelToken? cancelToken}) async {
    final response = await _dio.get<String>(
      url,
      cancelToken: cancelToken,
      options: Options(responseType: ResponseType.plain),
    );
    return response.data ?? '';
  }

  Future<Map<String, dynamic>> _getJson(String url,
      {CancelToken? cancelToken}) async {
    final text = await _getText(url, cancelToken: cancelToken);
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw BunkoException('The server sent an unexpected response.');
    }
    return decoded.cast<String, dynamic>();
  }

  Future<File> _cacheFile() async {
    await MokuroLibrary.instance.initialise();
    return File(p.join(MokuroLibrary.instance.root.path, _cacheFileName));
  }

  /// A short, user-facing description of an error from this client or dio.
  static String describeError(Object error) {
    if (error is BunkoException) {
      return error.message;
    }
    if (error is DioException) {
      switch (error.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
          return 'The server took too long to respond.';
        case DioExceptionType.connectionError:
          return 'Couldn\'t reach the server. Check your connection.';
        case DioExceptionType.badCertificate:
          return 'The server\'s certificate isn\'t trusted.';
        case DioExceptionType.cancel:
          return 'Cancelled.';
        case DioExceptionType.badResponse:
          final code = error.response?.statusCode;
          if (code == 404) {
            return 'Not found on the server (it may have been moved or '
                'removed).';
          }
          if (code == 401 || code == 403) {
            return 'The server refused access (HTTP $code).';
          }
          if (code == 429) {
            return 'The server is busy. Try again in a minute.';
          }
          return 'The server returned an error (HTTP $code).';
        case DioExceptionType.unknown:
          final inner = error.error;
          if (inner is SocketException) {
            return 'Couldn\'t reach the server. Check your connection.';
          }
          if (inner is FileSystemException) {
            return 'Couldn\'t save the file: ${inner.osError?.message ?? inner.message}';
          }
          return inner?.toString() ?? 'Download failed.';
      }
    }
    if (error is FileSystemException) {
      return 'Couldn\'t save the file: ${error.osError?.message ?? error.message}';
    }
    if (error is FormatException) {
      return 'The server sent data that couldn\'t be read.';
    }
    return error.toString().replaceFirst(RegExp(r'^\w*Exception:\s*'), '');
  }

  static String _trim(String url) {
    var out = url.trim();
    while (out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }
}

// Isolate entry points are top-level so their closures capture nothing but
// their arguments (an instance method's closure could drag in the Dio client,
// which can't cross isolates).

Future<_CachedLibrary?> _readCacheInIsolate(String path, String baseUrl) =>
    Isolate.run(() => _readCache(path, baseUrl));

Future<List<BunkoSeries>> _parseLibraryInIsolate(
        String body, String? cachePath, String baseUrl, DateTime fetchedAt) =>
    Isolate.run(() => _parseLibrary(body, cachePath, baseUrl, fetchedAt));

Future<void> _gunzipInIsolate(String inPath, String outPath) =>
    Isolate.run(() => File(outPath)
        .writeAsBytesSync(gzip.decode(File(inPath).readAsBytesSync())));

Future<String> _sha256InIsolate(String path) =>
    Isolate.run(() => sha256.convert(File(path).readAsBytesSync()).toString());

class _CachedLibrary {
  _CachedLibrary(this.series, this.fetchedAt);
  final List<BunkoSeries> series;
  final DateTime? fetchedAt;
}

/// Runs in an isolate: parse the library body and save it to the cache.
List<BunkoSeries> _parseLibrary(
    String body, String? cachePath, String baseUrl, DateTime fetchedAt) {
  final decoded = jsonDecode(body);
  if (decoded is! Map || decoded['series'] is! List) {
    throw BunkoException('The server sent an unexpected catalog.');
  }
  final series = _seriesFromList(decoded['series'] as List);
  if (cachePath != null) {
    try {
      final tmp = File('$cachePath.tmp');
      tmp.writeAsStringSync(jsonEncode({
        'baseUrl': baseUrl,
        'fetchedAt': fetchedAt.toIso8601String(),
        'library': decoded,
      }));
      tmp.renameSync(cachePath);
    } catch (_) {
      // A cache that can't be written just means a slower start next time.
    }
  }
  return series;
}

/// Runs in an isolate: read the cache written by [_parseLibrary].
_CachedLibrary? _readCache(String path, String baseUrl) {
  final decoded = jsonDecode(File(path).readAsStringSync());
  if (decoded is! Map || decoded['baseUrl'] != baseUrl) {
    return null;
  }
  final library = decoded['library'];
  if (library is! Map || library['series'] is! List) {
    return null;
  }
  return _CachedLibrary(
    _seriesFromList(library['series'] as List),
    DateTime.tryParse((decoded['fetchedAt'] ?? '').toString()),
  );
}

List<BunkoSeries> _seriesFromList(List list) => list
    .whereType<Map>()
    .map((e) => BunkoSeries.fromJson(e.cast<String, dynamic>()))
    .where((s) => s.name.isNotEmpty)
    .toList();

String? _nonBlank(Object? value) {
  if (value is! String) {
    return null;
  }
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

double? _toDouble(Object? value) => value is num ? value.toDouble() : null;

int? _toInt(Object? value) => value is num ? value.toInt() : null;

List<String> _stringList(Object? value) =>
    value is List ? value.whereType<String>().toList() : const [];

/// Percent-encode a path segment the way the server's manifest does (JS
/// `encodeURIComponent`).
String _encodeSegment(String segment) => Uri.encodeComponent(segment);

String _safeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  return cleaned.isEmpty ? 'volume' : cleaned;
}
