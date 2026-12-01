import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:yuuna/mokuro.dart';

/// Google Drive sync controls for the Mokuro settings: account, sign in/out,
/// the sync switch, the web reader profile to follow, and "Sync now" with
/// the last sync time or error.
class MokuroSyncPanel extends StatefulWidget {
  /// Create the panel.
  const MokuroSyncPanel({super.key});

  @override
  State<MokuroSyncPanel> createState() => _MokuroSyncPanelState();
}

class _MokuroSyncPanelState extends State<MokuroSyncPanel> {
  final MokuroSyncService _sync = MokuroSyncService.instance;
  final MokuroReaderSettings _settings = MokuroReaderSettings.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _sync.initialise();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  static String _describeTime(DateTime time) {
    final now = DateTime.now();
    final diff = now.difference(time);
    if (diff.inSeconds < 60) {
      return 'just now';
    }
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes} min ago';
    }
    if (now.year == time.year &&
        now.month == time.month &&
        now.day == time.day) {
      return 'at ${DateFormat.Hm().format(time)}';
    }
    return 'on ${DateFormat.yMMMd().add_Hm().format(time)}';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_sync, _settings]),
      builder: (context, _) =>
          _sync.isSignedIn ? _buildSignedIn(context) : _buildSignedOut(context),
    );
  }

  Widget _errorText(BuildContext context, String error) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
          error,
          style: TextStyle(
            color: Theme.of(context).colorScheme.error,
            fontSize: 13,
          ),
        ),
      );

  Widget _buildSignedOut(BuildContext context) {
    final error = _sync.lastError;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.cloud_off_outlined),
          title: const Text('Google Drive sync'),
          subtitle: const Text(
              'Sync reading progress and settings with reader.mokuro.app'),
          trailing: TextButton(
            onPressed: _busy ? null : () => _run(_sync.signIn),
            child: const Text('Sign in'),
          ),
        ),
        if (error != null) _errorText(context, error),
      ],
    );
  }

  Widget _buildSignedIn(BuildContext context) {
    final syncing = _sync.isSyncing;
    final error = _sync.state == MokuroSyncState.error ? _sync.lastError : null;
    final last = _sync.lastSyncedAt;
    final String status;
    if (syncing) {
      status = 'Syncing…';
    } else if (!_settings.syncEnabled) {
      status = 'Sync is off';
    } else if (last != null) {
      status = 'Last synced ${_describeTime(last)}';
    } else {
      status = 'Not synced yet';
    }
    final profiles = _settings.availableProfiles;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.account_circle_outlined),
          title: Text(_sync.email ?? 'Google Drive'),
          subtitle: Text(status),
          trailing: TextButton(
            onPressed: _busy || syncing ? null : () => _run(_sync.signOut),
            child: const Text('Sign out'),
          ),
        ),
        if (error != null) _errorText(context, error),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const Text('Sync progress and settings'),
          value: _settings.syncEnabled,
          onChanged: (value) => _settings.syncEnabled = value,
        ),
        if (profiles.isNotEmpty)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
            title: const Text('Settings profile'),
            subtitle: const Text('Web reader profile to share settings with'),
            trailing: DropdownButton<String>(
              value: profiles.contains(_settings.profileName)
                  ? _settings.profileName
                  : null,
              items: profiles
                  .map((name) =>
                      DropdownMenuItem(value: name, child: Text(name)))
                  .toList(),
              onChanged: (name) {
                if (name != null) {
                  _settings.profileName = name;
                }
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: TextButton.icon(
            onPressed: syncing || _busy ? null : () => _run(_sync.syncNow),
            icon: syncing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
            label: const Text('Sync now'),
          ),
        ),
      ],
    );
  }
}
