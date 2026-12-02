import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/src/mokuro/mokuro_sync_merge.dart';

/// How many pages the reader shows at once. Same values as the web reader's
/// `singlePageView` setting.
enum MokuroPageViewMode {
  /// Two pages in landscape, one in portrait.
  auto,

  /// Always one page.
  single,

  /// Always a two-page spread.
  dual,
}

/// Settings of the native manga reader.
///
/// Persisted at `<library root>/settings.json`. The fields that exist in
/// reader.mokuro.app's settings profiles are kept in step with one profile
/// of `profiles.json` ([profileName], "Mobile" by default, like the web
/// reader on a phone): `rightToLeft`/`hasCover` are the profile's
/// `volumeDefaults`, [pageViewMode] its `singlePageView`,
/// [showTextBoxBorders] its `textBoxBorders`, [showPageNumber] its
/// `pageNum` and [showCharCount] its `charCount`. The rest is local.
///
/// A copy of `profiles.json` as last synced is kept at
/// `<library root>/profiles.json`; edits are written into it with a fresh
/// `lastUpdated`, and [MokuroSyncService] merges it with Drive's.
class MokuroReaderSettings extends ChangeNotifier {
  MokuroReaderSettings._();

  /// The singleton instance.
  static final MokuroReaderSettings instance = MokuroReaderSettings._();

  /// Profile used when none is chosen, as the web reader picks on phones.
  static const String defaultProfileName = 'Mobile';

  bool _rightToLeft = true;
  MokuroPageViewMode _pageViewMode = MokuroPageViewMode.auto;
  bool _hasCover = true;
  bool _showTextBoxBorders = false;
  bool _showPageNumber = true;
  bool _showCharCount = false;

  bool _volumeKeysTurnPages = true;
  bool _volumeKeysInverted = false;
  bool _highlightOnTap = true;
  bool _syncEnabled = true;

  String _profileName = defaultProfileName;
  int? _syncedEditedAtMs;
  Map<String, dynamic> _profiles = {};
  int _profilesRevision = 0;
  int _profilesSyncedRevision = 0;

  Future<void>? _initialising;
  bool _initialised = false;
  Timer? _saveTimer;
  Future<void>? _saving;

  File get _file =>
      File(p.join(MokuroLibrary.instance.root.path, 'settings.json'));

  File get _profilesFile =>
      File(p.join(MokuroLibrary.instance.root.path, 'profiles.json'));

  /// Load the settings. Safe to call more than once.
  Future<void> initialise() => _initialising ??= _load();

  Future<void> _load() async {
    await MokuroLibrary.instance.initialise();
    try {
      if (_file.existsSync()) {
        final json = MokuroSyncMerge.asMap(
                jsonDecode(await _file.readAsString())) ??
            const <String, dynamic>{};
        bool b(String key, {required bool fallback}) =>
            json[key] is bool ? json[key] as bool : fallback;
        _rightToLeft = b('rightToLeft', fallback: _rightToLeft);
        _pageViewMode = _modeFrom(json['pageViewMode']) ?? _pageViewMode;
        _hasCover = b('hasCover', fallback: _hasCover);
        _showTextBoxBorders = b('showTextBoxBorders', fallback: _showTextBoxBorders);
        _showPageNumber = b('showPageNumber', fallback: _showPageNumber);
        _showCharCount = b('showCharCount', fallback: _showCharCount);
        _volumeKeysTurnPages = b('volumeKeysTurnPages', fallback: _volumeKeysTurnPages);
        _volumeKeysInverted = b('volumeKeysInverted', fallback: _volumeKeysInverted);
        _highlightOnTap = b('highlightOnTap', fallback: _highlightOnTap);
        _syncEnabled = b('syncEnabled', fallback: _syncEnabled);
        if (json['profileName'] is String &&
            (json['profileName'] as String).isNotEmpty) {
          _profileName = json['profileName'] as String;
        }
        if (json['syncedEditedAt'] is int) {
          _syncedEditedAtMs = json['syncedEditedAt'] as int;
        }
        if (json['profilesDirty'] == true) {
          _profilesRevision = 1;
        }
      }
    } catch (e) {
      debugPrint('Mokuro reader settings unreadable: $e');
    }
    try {
      if (_profilesFile.existsSync()) {
        _profiles = MokuroSyncMerge.asMap(
                jsonDecode(await _profilesFile.readAsString())) ??
            {};
      }
    } catch (e) {
      debugPrint('Mokuro profiles.json unreadable: $e');
    }
    _initialised = true;
    notifyListeners();
  }

  static MokuroPageViewMode? _modeFrom(Object? value) {
    for (final mode in MokuroPageViewMode.values) {
      if (mode.name == value) {
        return mode;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Synced settings
  // ---------------------------------------------------------------------------

  /// Default reading direction for volumes without their own.
  bool get rightToLeft => _rightToLeft;
  set rightToLeft(bool value) {
    if (value != _rightToLeft) {
      _editSynced(() => _rightToLeft = value);
    }
  }

  /// Single page, two-page spread, or automatic by orientation.
  MokuroPageViewMode get pageViewMode => _pageViewMode;
  set pageViewMode(MokuroPageViewMode value) {
    if (value != _pageViewMode) {
      _editSynced(() => _pageViewMode = value);
    }
  }

  /// Whether the first page is a cover shown on its own in two-page mode,
  /// for volumes without their own setting.
  bool get hasCover => _hasCover;
  set hasCover(bool value) {
    if (value != _hasCover) {
      _editSynced(() => _hasCover = value);
    }
  }

  /// Draw the outline of every OCR text box.
  bool get showTextBoxBorders => _showTextBoxBorders;
  set showTextBoxBorders(bool value) {
    if (value != _showTextBoxBorders) {
      _editSynced(() => _showTextBoxBorders = value);
    }
  }

  /// Show the page number.
  bool get showPageNumber => _showPageNumber;
  set showPageNumber(bool value) {
    if (value != _showPageNumber) {
      _editSynced(() => _showPageNumber = value);
    }
  }

  /// Show the characters read so far.
  bool get showCharCount => _showCharCount;
  set showCharCount(bool value) {
    if (value != _showCharCount) {
      _editSynced(() => _showCharCount = value);
    }
  }

  // ---------------------------------------------------------------------------
  // Local settings
  // ---------------------------------------------------------------------------

  /// Turn pages with the volume keys.
  bool get volumeKeysTurnPages => _volumeKeysTurnPages;
  set volumeKeysTurnPages(bool value) {
    if (value != _volumeKeysTurnPages) {
      _editLocal(() => _volumeKeysTurnPages = value);
    }
  }

  /// Swap which volume key goes forward.
  bool get volumeKeysInverted => _volumeKeysInverted;
  set volumeKeysInverted(bool value) {
    if (value != _volumeKeysInverted) {
      _editLocal(() => _volumeKeysInverted = value);
    }
  }

  /// Highlight the tapped text.
  bool get highlightOnTap => _highlightOnTap;
  set highlightOnTap(bool value) {
    if (value != _highlightOnTap) {
      _editLocal(() => _highlightOnTap = value);
    }
  }

  /// Sync progress and settings with Google Drive while signed in.
  bool get syncEnabled => _syncEnabled;
  set syncEnabled(bool value) {
    if (value != _syncEnabled) {
      _editLocal(() => _syncEnabled = value);
    }
  }

  // ---------------------------------------------------------------------------
  // Per-volume overrides
  // ---------------------------------------------------------------------------

  /// Reading direction of a volume: its own setting from `volume-data.json`
  /// if it has one, else [rightToLeft].
  bool rightToLeftFor(String volumeUuid) {
    final value =
        MokuroVolumeDataStore.instance.volumeSettings(volumeUuid)['rightToLeft'];
    return value is bool ? value : _rightToLeft;
  }

  /// Whether a volume has a cover page: its own setting if it has one, else
  /// [hasCover].
  bool hasCoverFor(String volumeUuid) {
    final value =
        MokuroVolumeDataStore.instance.volumeSettings(volumeUuid)['hasCover'];
    return value is bool ? value : _hasCover;
  }

  /// Give a volume its own reading direction, or follow the default (null).
  /// Synced with the volume's record, as the web reader does.
  void setRightToLeftFor(String volumeUuid, {required bool? value}) {
    MokuroVolumeDataStore.instance
        .setVolumeSetting(volumeUuid, 'rightToLeft', value);
    notifyListeners();
  }

  /// Give a volume its own cover setting, or follow the default (null).
  void setHasCoverFor(String volumeUuid, {required bool? value}) {
    MokuroVolumeDataStore.instance
        .setVolumeSetting(volumeUuid, 'hasCover', value);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Profiles
  // ---------------------------------------------------------------------------

  /// The web reader profile the synced settings follow.
  String get profileName => _profileName;

  /// Follow another profile; its settings are adopted.
  set profileName(String value) {
    if (value == _profileName) {
      return;
    }
    _profileName = value;
    _pullFromProfile();
    _scheduleSave();
    notifyListeners();
  }

  /// Names of the live profiles in the last synced `profiles.json`.
  List<String> get availableProfiles => _profiles.entries
      .where((e) =>
          e.value is Map && !MokuroSyncMerge.truthy((e.value as Map)['deletedOn']))
      .map((e) => e.key)
      .toList()
    ..sort();

  /// Whether profile edits haven't been synced yet.
  bool get hasPendingProfileChanges =>
      _profilesRevision != _profilesSyncedRevision;

  Map<String, dynamic>? _liveProfile(Map<String, dynamic> profiles, String name) {
    final profile = MokuroSyncMerge.asMap(profiles[name]);
    if (profile == null || MokuroSyncMerge.truthy(profile['deletedOn'])) {
      return null;
    }
    return profile;
  }

  /// [profile] with the synced fields set to this device's values.
  Map<String, dynamic> _withLocalValues(
      Map<String, dynamic> profile, String lastUpdated) {
    final out = MokuroSyncMerge.deepCopy(profile)! as Map<String, dynamic>;
    final defaults = MokuroSyncMerge.asMap(out['volumeDefaults']) ?? {};
    out['volumeDefaults'] = {
      ...defaults,
      'rightToLeft': _rightToLeft,
      'hasCover': _hasCover,
    };
    out['singlePageView'] = _pageViewMode.name;
    out['textBoxBorders'] = _showTextBoxBorders;
    out['pageNum'] = _showPageNumber;
    out['charCount'] = _showCharCount;
    out['lastUpdated'] = lastUpdated;
    return out;
  }

  /// Adopt the synced fields from the followed profile, with the web
  /// reader's defaults for missing ones.
  void _pullFromProfile() {
    final profile = _liveProfile(_profiles, _profileName);
    if (profile == null) {
      return;
    }
    final defaults = MokuroSyncMerge.asMap(profile['volumeDefaults']) ?? {};
    bool b(Object? value, {required bool fallback}) =>
        value is bool ? value : fallback;
    _rightToLeft = b(defaults['rightToLeft'], fallback: true);
    _hasCover = b(defaults['hasCover'], fallback: true);
    _pageViewMode = _modeFrom(profile['singlePageView']) ??
        _modeFrom(defaults['singlePageView']) ??
        MokuroPageViewMode.auto;
    _showTextBoxBorders = b(profile['textBoxBorders'], fallback: false);
    _showPageNumber = b(profile['pageNum'], fallback: true);
    _showCharCount = b(profile['charCount'], fallback: false);
  }

  void _editSynced(void Function() change) {
    change();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _syncedEditedAtMs = nowMs;
    final profile = _liveProfile(_profiles, _profileName);
    if (profile != null) {
      _profiles = Map<String, dynamic>.of(_profiles)
        ..[_profileName] =
            _withLocalValues(profile, MokuroSyncMerge.isoFromMs(nowMs));
    }
    _profilesRevision++;
    _scheduleSave();
    notifyListeners();
  }

  void _editLocal(void Function() change) {
    change();
    _scheduleSave();
    notifyListeners();
  }

  /// The local copy of `profiles.json` to merge with the cloud's
  /// ([cloudProfiles], already folded). If the followed profile only exists
  /// in the cloud and this device changed its settings before ever seeing
  /// it, those changes go in as that profile, stamped when they were made,
  /// so the newer side wins.
  Map<String, dynamic> profilesForMerge(Map<String, dynamic> cloudProfiles) {
    final local = MokuroSyncMerge.deepCopy(_profiles)! as Map<String, dynamic>;
    final edited = _syncedEditedAtMs;
    final cloudProfile = _liveProfile(cloudProfiles, _profileName);
    if (edited != null && local[_profileName] == null && cloudProfile != null) {
      local[_profileName] =
          _withLocalValues(cloudProfile, MokuroSyncMerge.isoFromMs(edited));
    }
    return local;
  }

  /// Adopt the merged `profiles.json` (computed from [profilesForMerge] in
  /// the same synchronous step).
  void applyMergedProfiles(Map<String, dynamic> merged) {
    _profiles = merged;
    _profilesSyncedRevision = _profilesRevision;
    if (_liveProfile(_profiles, _profileName) == null) {
      for (final fallback in [defaultProfileName, 'Desktop']) {
        if (_liveProfile(_profiles, fallback) != null) {
          _profileName = fallback;
          break;
        }
      }
    }
    _pullFromProfile();
    _scheduleSave();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Persistence
  // ---------------------------------------------------------------------------

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), saveNow);
  }

  /// Write pending changes to disk now. Saves run one after another, so two
  /// overlapping ones never write the same `.tmp` file at once.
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
      await _writeAtomically(
          _file,
          jsonEncode({
            'rightToLeft': _rightToLeft,
            'pageViewMode': _pageViewMode.name,
            'hasCover': _hasCover,
            'showTextBoxBorders': _showTextBoxBorders,
            'showPageNumber': _showPageNumber,
            'showCharCount': _showCharCount,
            'volumeKeysTurnPages': _volumeKeysTurnPages,
            'volumeKeysInverted': _volumeKeysInverted,
            'highlightOnTap': _highlightOnTap,
            'syncEnabled': _syncEnabled,
            'profileName': _profileName,
            'syncedEditedAt': _syncedEditedAtMs,
            'profilesDirty': hasPendingProfileChanges,
          }));
      await _writeAtomically(_profilesFile, jsonEncode(_profiles));
    } catch (e) {
      debugPrint('Could not save Mokuro reader settings: $e');
    }
  }

  static Future<void> _writeAtomically(File file, String contents) async {
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(file.path);
  }
}
