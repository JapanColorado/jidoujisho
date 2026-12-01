import 'dart:convert';
import 'dart:math' as math;

/// A faithful port of reader.mokuro.app's merge rules for `volume-data.json`
/// and `profiles.json` (github.com/Gnathonic/mokuro-reader:
/// `src/lib/util/sync/unified-sync-service.ts` — `mergeVolumePair`,
/// `mergeVolumeData`, `purgeTombstones`, `mergeProfiles` — and
/// `src/lib/util/sync/volume-record-merge.ts`).
///
/// Pure Dart with no Flutter imports so it can be tested on its own. Records
/// are plain JSON maps. Fields this app doesn't know about are kept as they
/// are, so a newer web reader's data survives a round trip through the phone.
class MokuroSyncMerge {
  MokuroSyncMerge._();

  /// `volume-data.json`'s reserved series-level reading state section.
  static const String seriesSectionKey = 'series';

  /// `volume-data.json`'s reserved tracking (idle cutoff) section.
  static const String trackingSectionKey = 'tracking';

  /// Tombstones (`deletedOn`) older than this are purged on every sync.
  static const int tombstoneMaxAgeMs = 30 * 24 * 60 * 60 * 1000;

  /// Cloud profile stamps further ahead than this are clamped to now.
  static const int futureToleranceMs = 5 * 60 * 1000;

  static const String _epochIso = '1970-01-01T00:00:00.000Z';

  // ---------------------------------------------------------------------------
  // JS-compatible helpers
  // ---------------------------------------------------------------------------

  /// `JSON.stringify` with every object's keys sorted, as the reader's
  /// `stableStringify` does. Used to decide whether a file changed.
  static String stableStringify(Object? value) =>
      jsonEncode(_sortKeysDeep(value));

  static Object? _sortKeysDeep(Object? value) {
    if (value is List) {
      return value.map(_sortKeysDeep).toList();
    }
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return {for (final k in keys) k: _sortKeysDeep(value[k])};
    }
    if (value is double && value.isFinite && value == value.truncateToDouble()) {
      // JS prints 12.0 as 12.
      return value.toInt();
    }
    return value;
  }

  /// An ISO timestamp in the format JS `Date.toISOString()` writes.
  static String isoFromMs(int ms) =>
      DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

  /// The current time as [isoFromMs] writes it.
  static String nowIso() => isoFromMs(DateTime.now().millisecondsSinceEpoch);

  /// JS `Date.parse(value)`: epoch ms, or null where JS would give NaN.
  static int? parseDate(Object? value) {
    if (value is! String || value.isEmpty) {
      return null;
    }
    return DateTime.tryParse(value)?.millisecondsSinceEpoch;
  }

  /// JS `new Date(value || 0).getTime()`, with NaN for unparseable values.
  static double dateMs(Object? value) {
    if (value == null || value == false || value == '' || value == 0) {
      return 0;
    }
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return parseDate(value)?.toDouble() ?? double.nan;
    }
    return double.nan;
  }

  /// JS truthiness for a decoded JSON value.
  static bool truthy(Object? value) {
    if (value == null || value == false) {
      return false;
    }
    if (value is num) {
      return value != 0 && !value.isNaN;
    }
    if (value is String) {
      return value.isNotEmpty;
    }
    return true;
  }

  static Object? _firstTruthy(List<Object?> values) {
    for (final v in values) {
      if (truthy(v)) {
        return v;
      }
    }
    return null;
  }

  static String _jsNum(Object? n) {
    if (n is double && n.isFinite && n == n.truncateToDouble()) {
      return n.toInt().toString();
    }
    return '$n';
  }

  /// Deep copy of decoded JSON.
  static Object? deepCopy(Object? value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final e in value.entries) e.key.toString(): deepCopy(e.value),
      };
    }
    if (value is List) {
      return value.map(deepCopy).toList();
    }
    return value;
  }

  /// [value] as a `Map<String, dynamic>`, or null if it isn't a JSON object.
  static Map<String, dynamic>? asMap(Object? value) {
    if (value is Map<String, dynamic>) {
      return value;
    }
    if (value is Map) {
      return value.map((k, v) => MapEntry(k.toString(), v));
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Volume records
  // ---------------------------------------------------------------------------

  static const List<String> _knownRecordKeys = [
    'progress',
    'chars',
    'completed',
    'completedAt',
    'timeReadInMinutes',
    'lastProgressUpdate',
    'settings',
    'recentPageTurns',
    'sessions',
    'archivedReads',
    'legacyStats',
    'series_uuid',
    'series_title',
    'volume_title',
    'addedOn',
    'deletedOn',
    'forgotAt',
  ];

  static bool _isArchivedRead(Object? value) {
    final v = asMap(value);
    if (v == null) {
      return false;
    }
    return v['at'] is num &&
        v['pages'] is num &&
        v['chars'] is num &&
        v['completed'] is bool &&
        (v['completedAt'] == null || v['completedAt'] is String);
  }

  static Map<String, dynamic>? _parseLegacyStats(Object? value) {
    final v = asMap(value);
    if (v == null) {
      return null;
    }
    bool ok(Object? n) => n is num && n.isFinite && n >= 0;
    if (ok(v['time_ms']) && ok(v['chars']) && ok(v['before'])) {
      return {
        'time_ms': v['time_ms'],
        'chars': v['chars'],
        'before': v['before'],
      };
    }
    return null;
  }

  static bool _validIso(Object? value) => parseDate(value) != null;

  /// A record as the reader's `new VolumeData(raw).toJSON()` writes it:
  /// default values dropped, junk timestamps removed. Keys the reader doesn't
  /// model are kept unchanged after the known ones.
  static Map<String, dynamic> normaliseRecord(Object? raw) {
    Object? source = raw;
    if (source is String) {
      try {
        source = jsonDecode(source);
      } catch (_) {
        source = null;
      }
    }
    final data = asMap(source) ?? const <String, dynamic>{};
    final out = <String, dynamic>{};

    final progress = data['progress'];
    if (progress is num && progress > 0) {
      out['progress'] = progress;
    }
    final chars = data['chars'];
    if (chars is num && chars > 0) {
      out['chars'] = chars;
    }
    if (truthy(data['completed'])) {
      out['completed'] = true;
    }
    if (data['completedAt'] is String && _validIso(data['completedAt'])) {
      out['completedAt'] = data['completedAt'];
    }
    final minutes = data['timeReadInMinutes'];
    if (minutes is num && minutes > 0) {
      out['timeReadInMinutes'] = minutes;
    }
    final lastUpdate = data['lastProgressUpdate'];
    if (truthy(lastUpdate) && lastUpdate != _epochIso) {
      out['lastProgressUpdate'] = lastUpdate;
    }

    final settings = asMap(data['settings']);
    if (settings != null) {
      final s = <String, dynamic>{};
      if (settings['rightToLeft'] is bool) {
        s['rightToLeft'] = settings['rightToLeft'];
      }
      if (settings['hasCover'] is bool) {
        s['hasCover'] = settings['hasCover'];
      }
      final layer = settings['ocrLayer'];
      if (layer is String && layer.isNotEmpty) {
        s['ocrLayer'] = layer;
      }
      for (final e in settings.entries) {
        // singlePageView is a device preference the reader ignores per volume.
        if (const ['rightToLeft', 'hasCover', 'ocrLayer', 'singlePageView']
            .contains(e.key)) {
          continue;
        }
        s[e.key] = e.value;
      }
      if (s.isNotEmpty) {
        out['settings'] = s;
      }
    }

    final turns = data['recentPageTurns'];
    if (turns is List && turns.isNotEmpty) {
      out['recentPageTurns'] = turns;
    }
    final sessions = data['sessions'];
    if (sessions is List && sessions.isNotEmpty) {
      out['sessions'] = sessions;
    }
    final reads = data['archivedReads'];
    if (reads is List) {
      final kept = reads.where(_isArchivedRead).toList();
      if (kept.isNotEmpty) {
        out['archivedReads'] = kept;
      }
    }
    final legacy = _parseLegacyStats(data['legacyStats']);
    if (legacy != null) {
      out['legacyStats'] = legacy;
    }
    for (final key in const ['series_uuid', 'series_title', 'volume_title']) {
      if (truthy(data[key])) {
        out[key] = data[key];
      }
    }
    if (truthy(data['addedOn'])) {
      out['addedOn'] = data['addedOn'];
    }
    if (truthy(data['deletedOn'])) {
      out['deletedOn'] = data['deletedOn'];
    }
    if (data['forgotAt'] is String && _validIso(data['forgotAt'])) {
      out['forgotAt'] = data['forgotAt'];
    }

    for (final e in data.entries) {
      if (!_knownRecordKeys.contains(e.key)) {
        out[e.key] = e.value;
      }
    }
    return out;
  }

  /// A page turn's identity across copies: its time and page.
  static String turnKey(List<dynamic> turn) =>
      '${_jsNum(turn.isNotEmpty ? turn[0] : null)}|'
      '${_jsNum(turn.length > 1 ? turn[1] : null)}';

  static List<List<dynamic>> _turnsOf(Object? value) {
    if (value is! List) {
      return const [];
    }
    return value.whereType<List>().map((t) => t.cast<dynamic>()).toList();
  }

  static num _numAt(List<dynamic> turn, int i) {
    final v = turn.length > i ? turn[i] : null;
    return v is num ? v : 0;
  }

  /// Both sides' turns in time order; one turn per (time, page), the one with
  /// a character count kept.
  static List<List<dynamic>> unionTurns(
    List<List<dynamic>> a,
    List<List<dynamic>> b,
  ) {
    final byKey = <String, List<dynamic>>{};
    for (final turn in [...a, ...b]) {
      final key = turnKey(turn);
      final seen = byKey[key];
      // A legacy 2-tuple and its migrated 3-tuple are the same turn.
      if (seen == null || (seen.length < 3 && turn.length >= 3)) {
        byKey[key] = turn;
      }
    }
    final out = byKey.values.toList();
    out.sort((x, y) {
      final dt = _numAt(x, 0) - _numAt(y, 0);
      if (dt != 0) {
        return dt.sign.toInt();
      }
      return (_numAt(x, 1) - _numAt(y, 1)).sign.toInt();
    });
    return out;
  }

  static List<List<dynamic>> _afterHorizon(
    List<List<dynamic>> turns,
    String? horizon,
  ) {
    if (horizon == null) {
      return turns;
    }
    final cutoff = parseDate(horizon)!;
    return turns.where((t) {
      final time = t.isNotEmpty ? t[0] : null;
      return time is num && time > cutoff;
    }).toList();
  }

  /// The same list when nothing is hidden, so callers can tell.
  static List<dynamic>? _readsAfterHorizon(
    List<dynamic>? reads,
    String? horizon,
  ) {
    if (reads == null || horizon == null) {
      return reads;
    }
    final cutoff = parseDate(horizon)!;
    final kept = reads.where((r) {
      final at = asMap(r)?['at'];
      return at is num && at > cutoff;
    }).toList();
    return kept.length == reads.length ? reads : kept;
  }

  static String? _laterStamp(Object? a, Object? b) {
    final valid = [a, b]
        .whereType<String>()
        .where((s) => s.isNotEmpty && parseDate(s) != null)
        .toList();
    if (valid.isEmpty) {
      return null;
    }
    return valid.reduce((x, y) => parseDate(y)! > parseDate(x)! ? y : x);
  }

  static List<dynamic>? _unionArchivedReads(
    List<dynamic>? winner,
    List<dynamic>? loser,
  ) {
    if (loser == null || loser.isEmpty) {
      return null;
    }
    final byAt = <num, dynamic>{};
    for (final read in winner ?? const []) {
      final at = asMap(read)?['at'];
      if (at is num) {
        byAt[at] = read;
      }
    }
    bool added = false;
    for (final read in loser) {
      final at = asMap(read)?['at'];
      if (at is num && !byAt.containsKey(at)) {
        byAt[at] = read;
        added = true;
      }
    }
    if (!added) {
      return null;
    }
    final keys = byAt.keys.toList()..sort();
    return [for (final k in keys) byAt[k]];
  }

  static bool _sameSnapshot(Object? a, Object? b) {
    final x = asMap(a);
    final y = asMap(b);
    if (x == null || y == null) {
      return x == null && y == null;
    }
    return x['before'] == y['before'] &&
        x['time_ms'] == y['time_ms'] &&
        x['chars'] == y['chars'];
  }

  static List<dynamic>? _listOrNull(Object? value) =>
      value is List ? value : null;

  /// Port of `mergeLiveVolumeRecords`: the winner keeps the position; the
  /// loser's page turns and archived passes are merged in.
  static Map<String, dynamic> mergeLiveVolumeRecords(
    Map<String, dynamic> winner,
    Map<String, dynamic> loser,
  ) {
    final horizon = _laterStamp(winner['forgotAt'], loser['forgotAt']);
    final winnerTurns =
        _afterHorizon(_turnsOf(winner['recentPageTurns']), horizon);
    final loserTurns =
        _afterHorizon(_turnsOf(loser['recentPageTurns']), horizon);
    bool keepsSnapshot(Map<String, dynamic> side) =>
        horizon == null || side['forgotAt'] == horizon;
    final legacyStats =
        (keepsSnapshot(winner) ? winner['legacyStats'] : null) ??
            (keepsSnapshot(loser) ? loser['legacyStats'] : null);
    final legacyChanged = !_sameSnapshot(legacyStats, winner['legacyStats']);
    final winnerOwnReads = _listOrNull(winner['archivedReads']);
    final winnerReads = _readsAfterHorizon(winnerOwnReads, horizon);
    final archived = _unionArchivedReads(winnerReads,
            _readsAfterHorizon(_listOrNull(loser['archivedReads']), horizon)) ??
        (!identical(winnerReads, winnerOwnReads) ? winnerReads : null);

    if (horizon == null &&
        winnerTurns.isEmpty &&
        loserTurns.isEmpty &&
        !legacyChanged &&
        archived == null) {
      return winner;
    }

    final record = Map<String, dynamic>.of(winner)
      ..['recentPageTurns'] = unionTurns(winnerTurns, loserTurns);
    if (legacyStats != null) {
      record['legacyStats'] = legacyStats;
    } else {
      record.remove('legacyStats');
    }
    if (horizon != null) {
      record['forgotAt'] = horizon;
    }
    if (archived != null) {
      record['archivedReads'] = archived;
    }

    final winnerKeys = winnerTurns.map(turnKey).toSet();
    final loserKeys = loserTurns.map(turnKey).toSet();
    final diverged = loserTurns.any((t) => !winnerKeys.contains(turnKey(t))) &&
        winnerTurns.any((t) => !loserKeys.contains(turnKey(t)));
    if (diverged) {
      final w = winner['timeReadInMinutes'];
      final l = loser['timeReadInMinutes'];
      record['timeReadInMinutes'] =
          math.max(w is num ? w : 0, l is num ? l : 0);
    }
    return record;
  }

  /// Port of `applyForgetHorizon`: a live record that won over a "forget
  /// stats" tombstone keeps nothing from before it.
  static Map<String, dynamic> applyForgetHorizon(
    Map<String, dynamic> record,
    Object? forgotAt,
  ) {
    final horizon = _laterStamp(record['forgotAt'], forgotAt);
    if (horizon == null) {
      return record;
    }
    final archived =
        _readsAfterHorizon(_listOrNull(record['archivedReads']), horizon);
    final out = Map<String, dynamic>.of(record)
      ..remove('legacyStats')
      ..['forgotAt'] = horizon
      ..['recentPageTurns'] =
          _afterHorizon(_turnsOf(record['recentPageTurns']), horizon);
    if (archived != null) {
      out['archivedReads'] = archived;
    }
    return out;
  }

  /// Port of `mergeVolumePair`: one volume held on both sides; [a] wins a
  /// tie. Both records should already be normalised.
  static Map<String, dynamic> mergeVolumePair(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    final bothLive = !truthy(a['deletedOn']) && !truthy(b['deletedOn']);

    double mostRecent(Map<String, dynamic> vol) {
      final added =
          bothLive && !truthy(vol['forgotAt']) ? 0.0 : dateMs(vol['addedOn']);
      return math.max(
          math.max(dateMs(vol['lastProgressUpdate']), added),
          dateMs(vol['deletedOn']));
    }

    final aMostRecent = mostRecent(a);
    final bMostRecent = mostRecent(b);

    Map<String, dynamic> winner;
    Map<String, dynamic> loser;
    if (bMostRecent > aMostRecent) {
      winner = b;
      loser = a;
    } else if (aMostRecent > bMostRecent) {
      winner = a;
      loser = b;
    } else if (truthy(b['deletedOn']) && !truthy(a['deletedOn'])) {
      winner = a;
      loser = b;
    } else if (truthy(a['deletedOn']) && !truthy(b['deletedOn'])) {
      winner = b;
      loser = a;
    } else if (bothLive) {
      final addedA = dateMs(a['addedOn']);
      final addedB = dateMs(b['addedOn']);
      final bFirst = addedA != addedB
          ? addedB < addedA
          : stableStringify(b).compareTo(stableStringify(a)) < 0;
      winner = bFirst ? b : a;
      loser = bFirst ? a : b;
    } else {
      winner = a;
      loser = b;
    }

    if (truthy(winner['deletedOn'])) {
      return normaliseRecord(winner);
    }

    final live = truthy(loser['deletedOn'])
        ? applyForgetHorizon(winner, loser['deletedOn'])
        : mergeLiveVolumeRecords(winner, loser);

    final merged = Map<String, dynamic>.of(live);
    for (final key in const ['series_uuid', 'series_title', 'volume_title']) {
      final v = _firstTruthy([winner[key], a[key], b[key]]);
      if (v == null) {
        merged.remove(key);
      } else {
        merged[key] = v;
      }
    }
    final completedAt = _validIso(winner['completedAt'])
        ? winner['completedAt']
        : (truthy(winner['completed'])
            ? (_validIso(a['completedAt'])
                ? a['completedAt']
                : (_validIso(b['completedAt']) ? b['completedAt'] : null))
            : null);
    if (completedAt == null) {
      merged.remove('completedAt');
    } else {
      merged['completedAt'] = completedAt;
    }
    return normaliseRecord(merged);
  }

  /// Port of `mergeVolumeData`: every volume on either side; a volume on both
  /// goes through [mergeVolumePair] with [local] winning ties.
  static Map<String, Map<String, dynamic>> mergeVolumeMaps(
    Map<String, Map<String, dynamic>> local,
    Map<String, Map<String, dynamic>> cloud,
  ) {
    final merged = <String, Map<String, dynamic>>{};
    for (final id in {...local.keys, ...cloud.keys}) {
      final l = local[id];
      final c = cloud[id];
      if (l == null) {
        merged[id] = normaliseRecord(c);
      } else if (c == null) {
        merged[id] = l;
      } else {
        merged[id] = mergeVolumePair(l, c);
      }
    }
    return merged;
  }

  /// Port of `purgeTombstones`: drops tombstones 30 days old or older (and
  /// ones whose `deletedOn` doesn't parse, as the reader does).
  static Map<String, Map<String, dynamic>> purgeTombstones(
    Map<String, Map<String, dynamic>> volumes,
    int nowMs,
  ) {
    return Map.fromEntries(volumes.entries.where((e) {
      final deletedOn = e.value['deletedOn'];
      if (!truthy(deletedOn)) {
        return true;
      }
      final age = nowMs - dateMs(deletedOn);
      return age < tombstoneMaxAgeMs;
    }));
  }

  /// Split a decoded `volume-data.json` into normalised volume records and
  /// the raw reserved sections. Entries with an empty key are dropped, like
  /// the reader's `parseVolumesFromJson` does.
  static ({
    Map<String, Map<String, dynamic>> volumes,
    Map<String, dynamic> sections,
  }) splitVolumeDataFile(Object? json) {
    final map = asMap(json) ?? const <String, dynamic>{};
    final volumes = <String, Map<String, dynamic>>{};
    final sections = <String, dynamic>{};
    for (final e in map.entries) {
      if (e.key == seriesSectionKey || e.key == trackingSectionKey) {
        sections[e.key] = e.value;
      } else if (e.key.isNotEmpty) {
        volumes[e.key] = normaliseRecord(e.value);
      }
    }
    return (volumes: volumes, sections: sections);
  }

  /// Port of `composeVolumeDataFile`: the volume map plus each reserved
  /// section that holds anything.
  static Map<String, dynamic> composeVolumeDataFile(
    Map<String, Map<String, dynamic>> volumes,
    Map<String, dynamic> sections,
  ) {
    final file = <String, dynamic>{...volumes};
    for (final key in const [seriesSectionKey, trackingSectionKey]) {
      final section = sections[key];
      if (section is Map && section.isNotEmpty) {
        file[key] = section;
      }
    }
    return file;
  }

  /// Fold several cloud copies of `volume-data.json` into one volume map, as
  /// the reader's `foldVolumeDataCopies` does.
  static Map<String, Map<String, dynamic>> foldVolumeCopies(
    List<Map<String, Map<String, dynamic>>> copies,
  ) {
    final merged = <String, Map<String, dynamic>>{};
    for (final copy in copies) {
      for (final e in copy.entries) {
        final existing = merged[e.key];
        merged[e.key] =
            existing == null ? e.value : mergeVolumePair(existing, e.value);
      }
    }
    return merged;
  }

  // ---------------------------------------------------------------------------
  // Profiles
  // ---------------------------------------------------------------------------

  static String? _normalizeUpdatedAt(Object? value, int nowMs) {
    final parsed = parseDate(value);
    if (parsed == null) {
      return null;
    }
    return isoFromMs(parsed > nowMs + futureToleranceMs ? nowMs : parsed);
  }

  static Map<String, dynamic>? _clampCloudProfile(Object? profile, int nowMs) {
    final p = asMap(profile);
    if (p == null) {
      return null;
    }
    final clamped = Map<String, dynamic>.of(p);
    if (p.containsKey('lastUpdated') && p['lastUpdated'] != null) {
      clamped['lastUpdated'] =
          _normalizeUpdatedAt(p['lastUpdated'], nowMs) ?? p['lastUpdated'];
    }
    if (p.containsKey('deletedOn') && p['deletedOn'] != null) {
      clamped['deletedOn'] =
          _normalizeUpdatedAt(p['deletedOn'], nowMs) ?? p['deletedOn'];
    }
    return clamped;
  }

  static bool _isBogusCloudProfile(Object? profile, int nowMs) {
    final p = asMap(profile);
    if (p == null) {
      return false;
    }
    for (final key in const ['lastUpdated', 'deletedOn']) {
      final raw = p[key];
      if (raw is! String) {
        continue;
      }
      final parsed = parseDate(raw);
      if (parsed != null && parsed > nowMs + futureToleranceMs) {
        return true;
      }
    }
    return false;
  }

  /// Port of `mergeProfiles`: newest `lastUpdated`/`deletedOn` wins per
  /// profile; [local] wins ties; cloud stamps from the future are clamped,
  /// and a cloud profile that needed clamping loses to a local copy.
  static Map<String, dynamic> mergeProfiles(
    Map<String, dynamic> local,
    Map<String, dynamic> cloud,
    int nowMs,
  ) {
    final merged = <String, dynamic>{};
    for (final name in {...local.keys, ...cloud.keys}) {
      final localProfile = asMap(local[name]);
      final rawCloud = cloud[name];
      final cloudProfile = _clampCloudProfile(rawCloud, nowMs);

      if (localProfile == null) {
        if (cloudProfile != null) {
          merged[name] = cloudProfile;
        } else if (rawCloud != null) {
          merged[name] = rawCloud;
        }
      } else if (cloudProfile == null) {
        merged[name] = localProfile;
      } else if (_isBogusCloudProfile(rawCloud, nowMs)) {
        merged[name] = localProfile;
      } else {
        final localMostRecent = math.max(dateMs(localProfile['lastUpdated']),
            dateMs(localProfile['deletedOn']));
        final cloudMostRecent = math.max(dateMs(cloudProfile['lastUpdated']),
            dateMs(cloudProfile['deletedOn']));
        if (cloudMostRecent > localMostRecent) {
          merged[name] = cloudProfile;
        } else if (localMostRecent > cloudMostRecent) {
          merged[name] = localProfile;
        } else if (truthy(cloudProfile['deletedOn']) &&
            !truthy(localProfile['deletedOn'])) {
          merged[name] = localProfile;
        } else if (truthy(localProfile['deletedOn']) &&
            !truthy(cloudProfile['deletedOn'])) {
          merged[name] = cloudProfile;
        } else {
          merged[name] = localProfile;
        }
      }
    }
    return merged;
  }

  /// Port of `purgeProfileTombstones`.
  static Map<String, dynamic> purgeProfileTombstones(
    Map<String, dynamic> profiles,
    int nowMs,
  ) {
    return Map.fromEntries(profiles.entries.where((e) {
      final deletedOn = asMap(e.value)?['deletedOn'];
      if (!truthy(deletedOn)) {
        return true;
      }
      return nowMs - dateMs(deletedOn) < tombstoneMaxAgeMs;
    }));
  }
}
