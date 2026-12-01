import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:path/path.dart' as p;
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/src/mokuro/mokuro_sync_merge.dart';

/// What [MokuroSyncService] is doing.
enum MokuroSyncState {
  /// Not signed in to Google Drive.
  signedOut,

  /// Signed in, not syncing.
  idle,

  /// A sync is running.
  syncing,

  /// The last sync failed; see [MokuroSyncService.lastError].
  error,
}

/// A volume in the Drive `mokuro-reader/` library: `<Series>/<Volume>.cbz`
/// with its sidecars.
class DriveMokuroVolume {
  /// Initialise this object.
  const DriveMokuroVolume({
    required this.seriesTitle,
    required this.volumeTitle,
    required this.archive,
    this.mokuro,
    this.cover,
  });

  /// Name of the series folder.
  final String seriesTitle;

  /// Name of the archive without `.cbz`.
  final String volumeTitle;

  /// The `.cbz` archive.
  final DriveFile archive;

  /// The `.mokuro` or `.mokuro.gz` OCR file beside it, if any.
  final DriveFile? mokuro;

  /// The `.webp`/`.jpg` thumbnail beside it, if any.
  final DriveFile? cover;

  /// Drive file id of the archive; the volume's
  /// [LocalMokuroVolume.sourceRef] once downloaded.
  String get archiveFileId => archive.id;

  /// Drive file id of the OCR file.
  String? get mokuroFileId => mokuro?.id;

  /// Drive file id of the thumbnail.
  String? get coverFileId => cover?.id;

  /// Whether the OCR file is gzipped.
  bool get mokuroGzipped =>
      mokuro?.name.toLowerCase().endsWith('.mokuro.gz') ?? false;

  /// Size of the archive in bytes, if known.
  int? get size => archive.size;

  /// Id used for this volume's download job.
  String get downloadJobId => 'drive:${archive.id}';

  /// The downloaded copy on this device, if any.
  LocalMokuroVolume? get localVolume => MokuroLibrary.instance
      .volumeBySource(MokuroVolumeOrigin.drive, archive.id);
}

/// A series folder in the Drive library.
class DriveMokuroSeries {
  /// Initialise this object.
  const DriveMokuroSeries({required this.title, required this.volumes});

  /// Folder name.
  final String title;

  /// Volumes in natural name order.
  final List<DriveMokuroVolume> volumes;
}

/// Syncs reading progress (`volume-data.json`) and reader settings
/// (`profiles.json`) with reader.mokuro.app through the user's Google Drive,
/// and lists and downloads the volumes in the Drive library.
///
/// A sync downloads every copy of each file from every `mokuro-reader`
/// folder, merges them with the local copy using the web reader's own rules
/// ([MokuroSyncMerge]), saves the result locally and uploads it if it
/// differs. Existing files are always updated in place, every copy of them,
/// because the web reader (which only sees files it created itself) may be
/// reading any of them; nothing is ever deleted, and a file is created only
/// when no copy exists at all.
class MokuroSyncService extends ChangeNotifier {
  MokuroSyncService._();

  /// The singleton instance.
  static final MokuroSyncService instance = MokuroSyncService._();

  /// How long after a local change an automatic sync starts.
  static const Duration autoSyncDelay = Duration(seconds: 20);

  static const String _volumeDataFile = 'volume-data.json';
  static const String _profilesFile = 'profiles.json';

  final GoogleDriveClient _client = GoogleDriveClient.instance;
  final MokuroVolumeDataStore _store = MokuroVolumeDataStore.instance;
  final MokuroReaderSettings _settings = MokuroReaderSettings.instance;

  Future<void>? _initialising;
  MokuroSyncState _state = MokuroSyncState.signedOut;
  String? _lastError;
  DateTime? _lastSyncedAt;
  Timer? _debounce;
  Future<void>? _running;
  bool _again = false;
  bool _syncEnabledBefore = true;

  /// What the service is doing.
  MokuroSyncState get state => _state;

  /// Email of the signed-in account, when known.
  String? get email => _client.email;

  /// Whether Drive is usable.
  bool get isSignedIn => _client.isSignedIn;

  /// Whether a sync is running.
  bool get isSyncing => _running != null;

  /// When the last sync finished successfully.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Why the last sync or sign-in failed, worded for the user.
  String? get lastError => _lastError;

  File get _stateFile =>
      File(p.join(MokuroLibrary.instance.root.path, 'sync-state.json'));

  /// Load local state, restore the Google session without UI and, if sync
  /// is on, sync. Safe to call more than once; every other method calls it.
  Future<void> initialise() => _initialising ??= _initialise();

  Future<void> _initialise() async {
    await MokuroLibrary.instance.initialise();
    await _store.initialise();
    await _settings.initialise();
    try {
      if (_stateFile.existsSync()) {
        final json = jsonDecode(await _stateFile.readAsString()) as Map;
        _lastSyncedAt = DateTime.tryParse('${json['lastSyncedAt'] ?? ''}');
      }
    } catch (e) {
      debugPrint('Mokuro sync state unreadable: $e');
    }
    _syncEnabledBefore = _settings.syncEnabled;
    _store.addListener(_onLocalChange);
    _settings.addListener(_onSettingsChange);
    _client.addListener(_onClientChange);

    try {
      await _client.restoreSession();
    } catch (e) {
      debugPrint('Could not restore the Google session: $e');
    }
    _state = isSignedIn ? MokuroSyncState.idle : MokuroSyncState.signedOut;
    if (!isSignedIn && _client.wasSignedIn) {
      _lastError = 'Google Drive needs you to sign in again.';
    }
    notifyListeners();
    if (isSignedIn && _settings.syncEnabled) {
      unawaited(_startSync());
    }
  }

  void _onClientChange() {
    if (!isSignedIn && _state != MokuroSyncState.signedOut && !isSyncing) {
      _state = MokuroSyncState.signedOut;
    }
    notifyListeners();
  }

  void _onLocalChange() {
    if (_store.hasLocalChanges || _settings.hasPendingProfileChanges) {
      _scheduleAutoSync();
    }
  }

  void _onSettingsChange() {
    final enabled = _settings.syncEnabled;
    if (enabled != _syncEnabledBefore) {
      _syncEnabledBefore = enabled;
      if (enabled) {
        unawaited(_startSync());
      } else {
        _debounce?.cancel();
      }
      notifyListeners();
    }
    _onLocalChange();
  }

  void _scheduleAutoSync() {
    if (!isSignedIn || !_settings.syncEnabled) {
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(autoSyncDelay, () => unawaited(_startSync()));
  }

  /// Sign in with Google and grant Drive access, then sync. Returns whether
  /// it worked; on failure [lastError] says why (nothing if the user backed
  /// out).
  Future<bool> signIn() async {
    await initialise();
    try {
      await _client.signIn();
    } on GoogleSignInException catch (e) {
      if (e.code != GoogleSignInExceptionCode.canceled) {
        _lastError = 'Google sign-in failed: ${e.description ?? e.code.name}';
      }
      notifyListeners();
      return false;
    } catch (e) {
      _lastError = 'Google sign-in failed: $e';
      notifyListeners();
      return false;
    }
    _lastError = null;
    _state = MokuroSyncState.idle;
    notifyListeners();
    if (_settings.syncEnabled) {
      unawaited(_startSync());
    }
    return true;
  }

  /// Sign out of Google and revoke Drive access. Local progress stays.
  Future<void> signOut() async {
    await initialise();
    _debounce?.cancel();
    await _client.signOut();
    _state = MokuroSyncState.signedOut;
    _lastError = null;
    notifyListeners();
  }

  /// Sync now, even if sync is switched off. Completes when done; never
  /// throws (see [lastError]). Joins a sync already running, and runs once
  /// more after it if asked meanwhile.
  Future<void> syncNow() async {
    await initialise();
    if (!isSignedIn) {
      return;
    }
    await _startSync(force: true);
  }

  /// Save local changes and sync them now instead of waiting for the
  /// automatic sync; also pulls changes from other devices if the last sync
  /// is more than a minute old. For when the reader closes and when the app
  /// comes back to the foreground.
  Future<void> flush() async {
    await initialise();
    _debounce?.cancel();
    await Future.wait([_store.saveNow(), _settings.saveNow()]);
    if (!isSignedIn || !_settings.syncEnabled) {
      return;
    }
    final last = _lastSyncedAt;
    final stale =
        last == null || DateTime.now().difference(last).inSeconds > 60;
    if (_store.hasLocalChanges || _settings.hasPendingProfileChanges || stale) {
      await _startSync();
    }
  }

  Future<void> _startSync({bool force = false}) {
    if (!isSignedIn || (!force && !_settings.syncEnabled)) {
      return Future.value();
    }
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    return _running = _loop();
  }

  Future<void> _loop() async {
    try {
      do {
        _again = false;
        await _syncOnce();
      } while (_again && isSignedIn);
    } finally {
      _running = null;
      notifyListeners();
    }
  }

  Future<void> _syncOnce() async {
    _debounce?.cancel();
    _state = MokuroSyncState.syncing;
    notifyListeners();
    try {
      await _syncVolumeData();
      await _syncProfiles();
      await Future.wait([_store.saveNow(), _settings.saveNow()]);
      _lastSyncedAt = DateTime.now();
      _lastError = null;
      _state = MokuroSyncState.idle;
      await _saveState();
    } on GoogleDriveAuthException catch (e) {
      _lastError = e.message;
      _state = isSignedIn ? MokuroSyncState.error : MokuroSyncState.signedOut;
    } catch (e, stack) {
      debugPrint('Mokuro sync failed: $e\n$stack');
      _lastError = e is GoogleDriveException ? e.message : 'Sync failed: $e';
      _state = MokuroSyncState.error;
    }
    notifyListeners();
  }

  Future<void> _saveState() async {
    try {
      await _stateFile.writeAsString(
          jsonEncode({'lastSyncedAt': _lastSyncedAt?.toIso8601String()}));
    } catch (e) {
      debugPrint('Could not save Mokuro sync state: $e');
    }
  }

  Future<void> _syncVolumeData() async {
    final remote = await _client.readRootJson(_volumeDataFile);
    final copies = [
      for (final copy in remote.copies)
        (copy: copy, split: MokuroSyncMerge.splitVolumeDataFile(copy.json)),
    ];
    if (remote.copies.any((c) => c.json is! Map)) {
      throw const GoogleDriveException(
          'volume-data.json on Google Drive is not a JSON object, so it was '
          'not synced.');
    }

    // Merge local with the fold of every cloud copy, synchronously.
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final cloudVolumes = MokuroSyncMerge.foldVolumeCopies(
        copies.map((c) => c.split.volumes).toList());
    final merged = _store.mergeRemote(
      cloudVolumes: cloudVolumes,
      // The newest copy is the one the web reader keeps.
      cloudSections: copies.isEmpty ? null : copies.first.split.sections,
      nowMs: nowMs,
    );
    final next = MokuroSyncMerge.stableStringify(merged.file);

    if (copies.isEmpty) {
      final hasVolumes = merged.file.keys.any((k) =>
          k != MokuroSyncMerge.seriesSectionKey &&
          k != MokuroSyncMerge.trackingSectionKey);
      if (hasVolumes) {
        await _client.createRootJsonFile(_volumeDataFile, merged.file,
            readerFolders: remote.readerFolders);
      }
    } else {
      for (final c in copies) {
        // Compared as the web reader compares: the copy's records parsed,
        // its sections raw.
        final held = MokuroSyncMerge.stableStringify(
            MokuroSyncMerge.composeVolumeDataFile(
                c.split.volumes, c.split.sections));
        if (held != next) {
          await _client.updateJsonFile(c.copy.file.id, merged.file);
        }
      }
    }
    _store.markSynced(merged.file, merged.revision);
  }

  Future<void> _syncProfiles() async {
    final remote = await _client.readRootJson(_profilesFile);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    Map<String, dynamic> cloud = {};
    for (final copy in remote.copies) {
      final json = MokuroSyncMerge.asMap(copy.json);
      if (json == null) {
        throw const GoogleDriveException(
            'profiles.json on Google Drive is not a JSON object, so it was '
            'not synced.');
      }
      cloud = MokuroSyncMerge.mergeProfiles(cloud, json, nowMs);
    }

    final local = _settings.profilesForMerge(cloud);
    final merged = MokuroSyncMerge.purgeProfileTombstones(
        MokuroSyncMerge.mergeProfiles(local, cloud, nowMs), nowMs);
    _settings.applyMergedProfiles(merged);

    // profiles.json is only ever updated, never created: a profile comes
    // from the web reader, which keeps every one complete.
    final next = MokuroSyncMerge.stableStringify(merged);
    for (final copy in remote.copies) {
      if (MokuroSyncMerge.stableStringify(copy.json) != next) {
        await _client.updateJsonFile(copy.file.id, merged);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Drive library
  // ---------------------------------------------------------------------------

  /// The volumes in the Drive `mokuro-reader/` library, by series. Series
  /// folders of the same name in duplicate library folders are combined.
  Future<List<DriveMokuroSeries>> listDriveLibrary() async {
    await initialise();
    if (!isSignedIn) {
      throw const GoogleDriveAuthException('Not signed in to Google Drive.');
    }
    final readers = await _client.readerFolders();
    if (readers.isEmpty) {
      return const [];
    }
    final seriesFolders = await _client.listChildren(
      readers.map((f) => f.id).toList(),
      query: " and mimeType='${GoogleDriveClient.folderMimeType}'",
    );
    if (seriesFolders.isEmpty) {
      return const [];
    }
    final files = await _client.listChildren(
      seriesFolders.map((f) => f.id).toList(),
      query: " and mimeType!='${GoogleDriveClient.folderMimeType}'",
    );
    final byFolder = groupBy<DriveFile, String>(
        files.where((f) => f.parents.isNotEmpty), (f) => f.parents.first);

    final volumesBySeries = <String, List<DriveMokuroVolume>>{};
    for (final folder in seriesFolders) {
      final children = byFolder[folder.id] ?? const <DriveFile>[];
      final byLowerName = <String, DriveFile>{};
      for (final f in children) {
        byLowerName.putIfAbsent(f.name.toLowerCase(), () => f);
      }
      for (final archive in children) {
        final lower = archive.name.toLowerCase();
        if (!lower.endsWith('.cbz')) {
          continue;
        }
        final stem = archive.name.substring(0, archive.name.length - 4);
        final stemLower = stem.toLowerCase();
        DriveFile? find(List<String> extensions) {
          for (final ext in extensions) {
            final f = byLowerName['$stemLower$ext'];
            if (f != null) {
              return f;
            }
          }
          return null;
        }

        volumesBySeries.putIfAbsent(folder.name, () => []).add(
              DriveMokuroVolume(
                seriesTitle: folder.name,
                volumeTitle: stem,
                archive: archive,
                mokuro: find(const ['.mokuro', '.mokuro.gz']),
                cover: find(const ['.webp', '.jpg', '.jpeg']),
              ),
            );
      }
    }

    final series = volumesBySeries.entries
        .map((e) => DriveMokuroSeries(
              title: e.key,
              volumes: e.value
                ..sort((a, b) => compareNatural(a.archive.name, b.archive.name)),
            ))
        .toList()
      ..sort((a, b) => compareNatural(a.title.toLowerCase(), b.title.toLowerCase()));
    return series;
  }

  Directory get _coverCache =>
      Directory(p.join(MokuroLibrary.instance.root.path, 'drive-covers'));

  /// The volume's Drive thumbnail, downloaded once and cached. Null if it
  /// has none or the download failed.
  Future<File?> driveCoverFile(DriveMokuroVolume volume) async {
    final cover = volume.cover;
    if (cover == null) {
      return null;
    }
    await initialise();
    final ext = p.extension(cover.name).toLowerCase();
    final file = File(p.join(_coverCache.path, '${cover.id}$ext'));
    if (file.existsSync()) {
      return file;
    }
    if (!isSignedIn) {
      return null;
    }
    try {
      final tmp = File('${file.path}.part');
      await _client.downloadToFile(cover.id, tmp);
      await tmp.rename(file.path);
      return file;
    } catch (e) {
      debugPrint('Could not download Drive cover ${cover.name}: $e');
      return null;
    }
  }

  /// A job for [MokuroDownloadManager] that downloads [volume]'s archive and
  /// OCR file (gunzipping `.mokuro.gz`) and imports them into
  /// [MokuroLibrary] with origin [MokuroVolumeOrigin.drive] and the archive's
  /// file id as source.
  MokuroDownloadJob driveDownloadJob(DriveMokuroVolume volume) {
    return MokuroDownloadJob(
      id: volume.downloadJobId,
      title: '${volume.seriesTitle} – ${volume.volumeTitle}',
      run: (onProgress, cancelToken) =>
          _download(volume, onProgress, cancelToken),
    );
  }

  Future<LocalMokuroVolume> _download(
    DriveMokuroVolume volume,
    void Function(double progress) onProgress,
    CancelToken cancelToken,
  ) async {
    await initialise();
    if (!isSignedIn) {
      throw const GoogleDriveAuthException(
          'Sign in to Google Drive to download.');
    }
    final staging = Directory(p.join(MokuroLibrary.instance.root.path,
        'drive-staging', '${volume.archive.id}-${DateTime.now().microsecondsSinceEpoch}'));
    staging.createSync(recursive: true);
    try {
      final mokuroSize = volume.mokuro?.size ?? 0;
      final archiveSize = volume.archive.size ?? 0;
      final total = (mokuroSize + archiveSize).toDouble();
      int done = 0;
      void report(int received, int expected) {
        if (total > 0) {
          onProgress(((done + received) / total).clamp(0.0, 0.99));
        } else if (expected > 0) {
          onProgress((received / expected).clamp(0.0, 0.99));
        }
      }

      File? mokuroFile;
      final mokuro = volume.mokuro;
      if (mokuro != null) {
        final raw = File(p.join(staging.path,
            volume.mokuroGzipped ? 'volume.mokuro.gz' : 'volume.mokuro'));
        await _client.downloadToFile(mokuro.id, raw,
            onProgress: report, cancelToken: cancelToken);
        done += mokuroSize;
        if (volume.mokuroGzipped) {
          mokuroFile = File(p.join(staging.path, 'volume.mokuro'));
          await raw.openRead().transform(gzip.decoder).pipe(mokuroFile.openWrite());
        } else {
          mokuroFile = raw;
        }
      }

      final archive = File(p.join(staging.path, '${volume.volumeTitle}.cbz'));
      await _client.downloadToFile(volume.archive.id, archive,
          onProgress: report, cancelToken: cancelToken);
      if (cancelToken.isCancelled) {
        throw DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.cancel,
            error: 'Cancelled');
      }

      final local = await MokuroLibrary.instance.importArchive(
        archive: archive,
        origin: MokuroVolumeOrigin.drive,
        mokuroFile: mokuroFile,
        seriesTitle: volume.seriesTitle,
        volumeTitle: volume.volumeTitle,
        sourceRef: volume.archive.id,
      );
      await _store.markVolumeAdded(local);
      onProgress(1);
      return local;
    } finally {
      if (staging.existsSync()) {
        try {
          staging.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }
}
