import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/src/mokuro/mokuro_sync_merge.dart';

/// Reading progress of one volume, as reader.mokuro.app records it.
class MokuroVolumeProgress {
  /// Initialise this object.
  const MokuroVolumeProgress({
    required this.page,
    required this.chars,
    required this.completed,
    required this.lastProgressUpdate,
  });

  /// The reader's `progress`: the 1-based number of the page shown (the
  /// first page of a spread), 0 if the volume was never opened.
  final int page;

  /// Characters read up to and including [page].
  final int chars;

  /// Whether the volume counts as finished.
  final bool completed;

  /// When the position last moved, on any device.
  final DateTime? lastProgressUpdate;

  /// [page] as a 0-based page index, for resuming.
  int get pageIndex => page > 0 ? page - 1 : 0;
}

/// The phone's copy of reader.mokuro.app's `volume-data.json`, kept at
/// `<library root>/volume-data.json` in exactly the web reader's format so it
/// can be merged with the copy on Google Drive by [MokuroSyncService].
///
/// Records are kept as JSON maps; only the fields the phone owns are
/// touched, and anything else (including fields a newer web reader adds) is
/// written back unchanged.
///
/// Time read is not counted here. The current web reader derives reading
/// time from page views, and converts the `recentPageTurns` an older client
/// leaves in the file (`[time_ms, page, chars]`) into its reading history,
/// using the gap to the next turn as the time spent on a page. So each page
/// turn on the phone is recorded as such a turn, and the retired
/// `timeReadInMinutes` counter is left alone.
class MokuroVolumeDataStore extends ChangeNotifier {
  MokuroVolumeDataStore._();

  /// The singleton instance.
  static final MokuroVolumeDataStore instance = MokuroVolumeDataStore._();

  Map<String, Map<String, dynamic>> _volumes = {};
  Map<String, dynamic> _sections = {};

  /// Page turns known to be on Drive, per volume. A turn that was uploaded
  /// and later disappeared from the cloud copy was taken into the web
  /// reader's history (which strips them from the file); it is then dropped
  /// here too, rather than being uploaded again on every sync.
  Map<String, Set<String>> _sentTurns = {};

  int _revision = 0;
  int _syncedRevision = 0;
  Timer? _saveTimer;
  Future<void>? _saving;
  Future<void>? _initialising;
  bool _initialised = false;

  File get _file =>
      File(p.join(MokuroLibrary.instance.root.path, 'volume-data.json'));

  File get _stateFile =>
      File(p.join(MokuroLibrary.instance.root.path, 'volume-data.state.json'));

  /// Load the local copy. Safe to call more than once.
  Future<void> initialise() => _initialising ??= _load();

  Future<void> _load() async {
    await MokuroLibrary.instance.initialise();
    try {
      if (_file.existsSync()) {
        final split = MokuroSyncMerge.splitVolumeDataFile(
            jsonDecode(await _file.readAsString()));
        _volumes = split.volumes;
        _sections = split.sections;
      }
    } catch (e) {
      debugPrint('Mokuro volume-data.json unreadable: $e');
    }
    try {
      if (_stateFile.existsSync()) {
        final state = jsonDecode(await _stateFile.readAsString()) as Map;
        final sent = (state['sentTurns'] as Map?) ?? {};
        _sentTurns = sent.map((k, v) =>
            MapEntry(k.toString(), (v as List).map((e) => '$e').toSet()));
        if (state['dirty'] == true) {
          _revision = 1;
        }
      }
    } catch (e) {
      debugPrint('Mokuro volume-data state unreadable: $e');
    }
    _initialised = true;
    notifyListeners();
  }

  /// Whether the local copy has changes Drive hasn't seen yet.
  bool get hasLocalChanges => _revision != _syncedRevision;

  /// Bumped on every local change.
  int get revision => _revision;

  /// The raw record of a volume, or null. Includes tombstones.
  Map<String, dynamic>? recordFor(String volumeUuid) => _volumes[volumeUuid];

  /// Every volume uuid with a record, tombstones included.
  Iterable<String> get volumeUuids => _volumes.keys;

  /// Reading progress of a volume, or null if it has none (or its stats were
  /// forgotten on another device).
  MokuroVolumeProgress? progressFor(String volumeUuid) =>
      _progressOf(_volumes[volumeUuid]);

  /// Progress of the record whose `series_title` and `volume_title` match,
  /// for volumes known only by name (such as Drive volumes not yet
  /// downloaded). Best effort: titles aren't unique.
  MokuroVolumeProgress? progressByTitles(
      String seriesTitle, String volumeTitle) {
    for (final record in _volumes.values) {
      if (record['series_title'] == seriesTitle &&
          record['volume_title'] == volumeTitle &&
          !MokuroSyncMerge.truthy(record['deletedOn'])) {
        return _progressOf(record);
      }
    }
    return null;
  }

  MokuroVolumeProgress? _progressOf(Map<String, dynamic>? record) {
    if (record == null || MokuroSyncMerge.truthy(record['deletedOn'])) {
      return null;
    }
    final progress = record['progress'];
    final chars = record['chars'];
    final stamp = MokuroSyncMerge.parseDate(record['lastProgressUpdate']);
    return MokuroVolumeProgress(
      page: progress is num ? progress.toInt() : 0,
      chars: chars is num ? chars.toInt() : 0,
      completed: record['completed'] == true,
      lastProgressUpdate: stamp == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(stamp, isUtc: true).toLocal(),
    );
  }

  /// Per-volume reader settings (`rightToLeft`, `hasCover`, ...) from the
  /// volume's record. Empty when the volume follows the profile defaults.
  Map<String, dynamic> volumeSettings(String volumeUuid) =>
      MokuroSyncMerge.asMap(_volumes[volumeUuid]?['settings']) ?? const {};

  /// Set or clear (null) a per-volume setting such as `rightToLeft` or
  /// `hasCover`. Like the web reader's `updateVolumeSetting`, this does not
  /// move `lastProgressUpdate`: the setting rides along with the record.
  void setVolumeSetting(String volumeUuid, String key, Object? value) {
    final current = _liveRecord(volumeUuid);
    final settings =
        Map<String, dynamic>.of(MokuroSyncMerge.asMap(current['settings']) ?? {});
    if (value == null) {
      settings.remove(key);
    } else {
      settings[key] = value;
    }
    current['settings'] = settings;
    _put(volumeUuid, current);
  }

  /// A mutable copy of the volume's record; a fresh one if it has none or
  /// its stats were forgotten, as the reader's `initializeVolume` makes.
  Map<String, dynamic> _liveRecord(String volumeUuid) {
    final previous = _volumes[volumeUuid];
    if (previous == null || MokuroSyncMerge.truthy(previous['deletedOn'])) {
      return {
        'addedOn': MokuroSyncMerge.nowIso(),
        // Replacing a "forget stats" tombstone: remember when, so a stale
        // copy elsewhere can't merge the forgotten reading back in.
        if (previous != null)
          'forgotAt': previous['deletedOn'] ?? previous['forgotAt'],
      };
    }
    return Map<String, dynamic>.of(previous);
  }

  void _fillMetadata(Map<String, dynamic> record, LocalMokuroVolume volume) {
    if (!MokuroSyncMerge.truthy(record['series_uuid']) &&
        volume.seriesUuid.isNotEmpty) {
      record['series_uuid'] = volume.seriesUuid;
    }
    if (!MokuroSyncMerge.truthy(record['series_title']) &&
        volume.seriesTitle.isNotEmpty) {
      record['series_title'] = volume.seriesTitle;
    }
    if (!MokuroSyncMerge.truthy(record['volume_title']) &&
        volume.volumeTitle.isNotEmpty) {
      record['volume_title'] = volume.volumeTitle;
    }
  }

  /// Record that the reader now shows page [pageIndex] (0-based; the first
  /// page of a spread in dual-page mode) of [volume].
  ///
  /// Mirrors the web reader's `recordPagedPageView` + `updateProgress`:
  /// `progress` is the 1-based page number, `chars` the characters on every
  /// page up to and including it, and the volume is complete on its last
  /// page or the one before. Re-reporting the position the record already
  /// holds changes nothing, so opening a volume doesn't make this device's
  /// position the newest. Each real move appends `[time_ms, page, chars]` to
  /// `recentPageTurns` and stamps `lastProgressUpdate`.
  Future<void> recordPage({
    required LocalMokuroVolume volume,
    required int pageIndex,
  }) async {
    await initialise();
    final pageCount = volume.pageCount;
    if (pageCount <= 0) {
      return;
    }
    final page = pageIndex.clamp(0, pageCount - 1) + 1;
    final chars = volume.charsUpToPage(page - 1);
    final completed = page == pageCount || page == pageCount - 1;
    final uuid = volume.volumeUuid;

    final existing = _volumes[uuid];
    final live = existing != null && !MokuroSyncMerge.truthy(existing['deletedOn']);
    if (live) {
      final current = existing['progress'];
      final currentPage = current is num ? current.toInt() : 0;
      if (currentPage == page &&
          (existing['completed'] == true) == completed) {
        return;
      }
    }

    final record = _liveRecord(uuid);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final nowIso = MokuroSyncMerge.isoFromMs(nowMs);
    final wasCompleted = record['completed'] == true;
    final previousCompletedAt = record['completedAt'];

    if (completed) {
      final becameCompleted = !wasCompleted;
      if (becameCompleted &&
          _startedFreshPassSince(record, previousCompletedAt, page)) {
        record['completedAt'] = nowIso;
      } else {
        record['completedAt'] = previousCompletedAt ?? nowIso;
      }
    }
    // `completed: false` never clears completedAt, as in the web reader.

    final turns = record['recentPageTurns'] is List
        ? List<dynamic>.of(record['recentPageTurns'] as List)
        : <dynamic>[];
    turns.add([nowMs, page, chars]);

    record
      ..['progress'] = page
      ..['chars'] = chars
      ..['completed'] = completed
      ..['recentPageTurns'] = turns
      ..['lastProgressUpdate'] = nowIso;
    _fillMetadata(record, volume);
    _put(uuid, record);
  }

  /// The web reader's `startedFreshPassSince`: a completion gets a new date
  /// only if the reader went back to the first half of the volume since the
  /// last one.
  bool _startedFreshPassSince(
    Map<String, dynamic> record,
    Object? sinceIso,
    int completingPage,
  ) {
    final since = MokuroSyncMerge.parseDate(sinceIso);
    if (since == null) {
      return true;
    }
    final turns = record['recentPageTurns'];
    if (turns is! List) {
      return false;
    }
    return turns.whereType<List>().any((t) {
      if (t.length < 2 || t[0] is! num || t[1] is! num) {
        return false;
      }
      return (t[0] as num) > since && (t[1] as num) * 2 <= completingPage;
    });
  }

  /// Note that [volume] is now on this device, as the web reader's
  /// `initializeVolume` does on import: creates a record stamped `addedOn` if
  /// there is none (or only a tombstone), and fills in missing series/volume
  /// titles. Existing progress is untouched.
  Future<void> markVolumeAdded(LocalMokuroVolume volume) async {
    await initialise();
    final existing = _volumes[volume.volumeUuid];
    final record = _liveRecord(volume.volumeUuid);
    _fillMetadata(record, volume);
    if (existing != null &&
        MokuroSyncMerge.stableStringify(existing) ==
            MokuroSyncMerge.stableStringify(record)) {
      return;
    }
    _put(volume.volumeUuid, record);
  }

  void _put(String uuid, Map<String, dynamic> record) {
    _volumes[uuid] = MokuroSyncMerge.normaliseRecord(record);
    _revision++;
    _scheduleSave();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Sync support, used by MokuroSyncService
  // ---------------------------------------------------------------------------

  /// The whole file as it would be uploaded now.
  Map<String, dynamic> composeFile() =>
      MokuroSyncMerge.composeVolumeDataFile(_volumes, _sections);

  /// Merge the folded cloud volumes into the local copy and adopt the
  /// result, synchronously, so no page turn can slip in between. Returns the
  /// file to upload and the revision it reflects (pass both to [markSynced]
  /// once the upload is done).
  ///
  /// [cloudSections] are the reserved `series`/`tracking` sections of the
  /// cloud copy the web reader keeps; the phone doesn't edit them, so the
  /// cloud's win whenever there is a cloud copy.
  ({Map<String, dynamic> file, int revision}) mergeRemote({
    required Map<String, Map<String, dynamic>> cloudVolumes,
    required Map<String, dynamic>? cloudSections,
    required int nowMs,
  }) {
    final merged = MokuroSyncMerge.purgeTombstones(
        MokuroSyncMerge.mergeVolumeMaps(_volumes, cloudVolumes), nowMs);

    // Drop turns that were uploaded and have since left the cloud copy: the
    // web reader converted them into reading history.
    for (final entry in merged.entries) {
      final sent = _sentTurns[entry.key];
      final turns = entry.value['recentPageTurns'];
      if (sent == null || sent.isEmpty || turns is! List) {
        continue;
      }
      final cloudTurns = cloudVolumes[entry.key]?['recentPageTurns'];
      final cloudKeys = cloudTurns is List
          ? cloudTurns.whereType<List>().map(MokuroSyncMerge.turnKey).toSet()
          : const <String>{};
      final kept = turns.where((t) {
        if (t is! List) {
          return true;
        }
        final key = MokuroSyncMerge.turnKey(t);
        return !(sent.contains(key) && !cloudKeys.contains(key));
      }).toList();
      if (kept.length != turns.length) {
        merged[entry.key] = MokuroSyncMerge.normaliseRecord(
            Map<String, dynamic>.of(entry.value)..['recentPageTurns'] = kept);
      }
    }

    final changed = MokuroSyncMerge.stableStringify(merged) !=
            MokuroSyncMerge.stableStringify(_volumes) ||
        (cloudSections != null &&
            MokuroSyncMerge.stableStringify(cloudSections) !=
                MokuroSyncMerge.stableStringify(_sections));
    _volumes = merged;
    if (cloudSections != null) {
      _sections = Map<String, dynamic>.of(cloudSections);
    }
    if (changed) {
      _scheduleSave();
      notifyListeners();
    }
    return (file: composeFile(), revision: _revision);
  }

  /// Record that [file] (from [mergeRemote]) is what Drive now holds.
  void markSynced(Map<String, dynamic> file, int revision) {
    final sent = <String, Set<String>>{};
    for (final entry in file.entries) {
      if (entry.key == MokuroSyncMerge.seriesSectionKey ||
          entry.key == MokuroSyncMerge.trackingSectionKey) {
        continue;
      }
      final turns = MokuroSyncMerge.asMap(entry.value)?['recentPageTurns'];
      if (turns is List && turns.isNotEmpty) {
        sent[entry.key] =
            turns.whereType<List>().map(MokuroSyncMerge.turnKey).toSet();
      }
    }
    _sentTurns = sent;
    if (_revision == revision) {
      _syncedRevision = revision;
    }
    _scheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 1500), saveNow);
  }

  /// Write pending changes to disk now.
  ///
  /// Saves run one after another. Two overlapping saves (the timer's and one
  /// from a sync or the reader closing) would write the same `.tmp` file at
  /// once, and the first rename could move a half-written file into place.
  Future<void> saveNow() {
    _saveTimer?.cancel();
    _saveTimer = null;
    return _saving =
        (_saving ?? Future<void>.value()).then((_) => _writeFiles());
  }

  Future<void> _writeFiles() async {
    if (!_initialised) {
      return;
    }
    try {
      await _writeAtomically(_file, jsonEncode(composeFile()));
      await _writeAtomically(
          _stateFile,
          jsonEncode({
            'sentTurns':
                _sentTurns.map((k, v) => MapEntry(k, v.toList(growable: false))),
            'dirty': hasLocalChanges,
          }));
    } catch (e) {
      debugPrint('Could not save Mokuro volume data: $e');
    }
  }

  static Future<void> _writeAtomically(File file, String contents) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(file.path);
  }
}
