import 'package:flutter/material.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';

/// Settings of the Mokuro reader and its Google Drive sync. Opened from the
/// Mokuro tab, or from inside the reader with [volume] set, which adds
/// per-volume overrides.
class MokuroSettingsDialogPage extends BasePage {
  /// Create an instance of this page.
  const MokuroSettingsDialogPage({this.volume, super.key});

  /// The volume open in the reader, if any.
  final LocalMokuroVolume? volume;

  @override
  BasePageState createState() => _MokuroSettingsDialogPageState();
}

class _MokuroSettingsDialogPageState
    extends BasePageState<MokuroSettingsDialogPage> {
  MokuroReaderSettings get settings => MokuroReaderSettings.instance;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
      content: SizedBox(
        width: double.maxFinite,
        child: AnimatedBuilder(
          animation: Listenable.merge(
              [settings, MokuroVolumeDataStore.instance]),
          builder: (context, _) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header('Reading'),
                _buildPageMode(),
                if (widget.volume != null) ..._buildVolumeOverrides(),
                SwitchListTile(
                  dense: true,
                  title: const Text('Right to left'),
                  subtitle: Text(widget.volume == null
                      ? 'Default for all volumes'
                      : 'Default for volumes without their own setting'),
                  value: settings.rightToLeft,
                  onChanged: (v) => settings.rightToLeft = v,
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Show first page alone'),
                  subtitle: const Text('Keeps the cover single in spreads'),
                  value: settings.hasCover,
                  onChanged: (v) => settings.hasCover = v,
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Outline text boxes'),
                  value: settings.showTextBoxBorders,
                  onChanged: (v) => settings.showTextBoxBorders = v,
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Highlight looked-up word'),
                  value: settings.highlightOnTap,
                  onChanged: (v) => settings.highlightOnTap = v,
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Volume buttons turn pages'),
                  value: settings.volumeKeysTurnPages,
                  onChanged: (v) => settings.volumeKeysTurnPages = v,
                ),
                SwitchListTile(
                  dense: true,
                  title: const Text('Invert volume buttons'),
                  value: settings.volumeKeysInverted,
                  onChanged: settings.volumeKeysTurnPages
                      ? (v) => settings.volumeKeysInverted = v
                      : null,
                ),
                const Divider(),
                _header('Sync with reader.mokuro.app'),
                const MokuroSyncPanel(),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _header(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: Text(
          text,
          style: textTheme.labelLarge
              ?.copyWith(color: theme.colorScheme.primary),
        ),
      );

  Widget _buildPageMode() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: SegmentedButton<MokuroPageViewMode>(
        segments: const [
          ButtonSegment(
            value: MokuroPageViewMode.auto,
            label: Text('Auto'),
            icon: Icon(Icons.screen_rotation_outlined),
          ),
          ButtonSegment(
            value: MokuroPageViewMode.single,
            label: Text('Single'),
            icon: Icon(Icons.crop_portrait),
          ),
          ButtonSegment(
            value: MokuroPageViewMode.dual,
            label: Text('Dual'),
            icon: Icon(Icons.menu_book_outlined),
          ),
        ],
        selected: {settings.pageViewMode},
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: theme.colorScheme.primary,
          selectedForegroundColor: theme.colorScheme.onPrimary,
        ),
        onSelectionChanged: (v) => settings.pageViewMode = v.first,
      ),
    );
  }

  List<Widget> _buildVolumeOverrides() {
    final uuid = widget.volume!.volumeUuid;
    return [
      SwitchListTile(
        dense: true,
        title: const Text('This volume: right to left'),
        value: settings.rightToLeftFor(uuid),
        onChanged: (v) => settings.setRightToLeftFor(uuid, value: v),
      ),
      SwitchListTile(
        dense: true,
        title: const Text('This volume: first page alone'),
        value: settings.hasCoverFor(uuid),
        onChanged: (v) => settings.setHasCoverFor(uuid, value: v),
      ),
      const Divider(indent: 16, endIndent: 16),
    ];
  }
}
