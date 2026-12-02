import 'package:flutter/material.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';

/// Google Drive sync controls for the ッツ reader settings: the Google
/// account (shared with the Mokuro sync) and the switch that hands the
/// bundled ttsu that account for its own sync with reader.ttsu.app.
class TtuSyncPanel extends StatefulWidget {
  /// Create the panel.
  const TtuSyncPanel({super.key});

  @override
  State<TtuSyncPanel> createState() => _TtuSyncPanelState();
}

class _TtuSyncPanelState extends State<TtuSyncPanel> {
  final MokuroSyncService _account = MokuroSyncService.instance;
  ReaderTtuSource get _source => ReaderTtuSource.instance;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _account.initialise();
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _account,
      builder: (context, _) {
        final signedIn = _account.isSignedIn;
        final error = signedIn ? null : _account.lastError;
        final enabled = _source.driveSyncEnabled;
        final textTheme = Theme.of(context).textTheme;

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(signedIn
                  ? Icons.account_circle_outlined
                  : Icons.cloud_off_outlined),
              title: Text(signedIn
                  ? (_account.email ?? 'Google Drive')
                  : 'Google Drive sync'),
              subtitle: Text(signedIn
                  ? 'Also used by the Mokuro sync'
                  : 'Sync books, progress and statistics with '
                      'reader.ttsu.app'),
              trailing: TextButton(
                onPressed: _busy
                    ? null
                    : () => _run(
                          signedIn
                              ? _account.signOut
                              : () async {
                                  await _account.signIn();
                                },
                        ),
                child: Text(signedIn ? 'Sign out' : 'Sign in'),
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  error,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 13,
                  ),
                ),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Sync with reader.ttsu.app'),
              value: enabled,
              onChanged: signedIn || enabled
                  ? (value) async {
                      await _source.setDriveSyncEnabled(value: value);
                      if (mounted) {
                        setState(() {});
                      }
                    }
                  : null,
            ),
            if (enabled)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Progress, statistics and audiobook data sync each time '
                  'you open and read a book. To download books from Drive '
                  'or upload books from this phone, open the book manager '
                  '(the library button) and switch its source to GDrive. '
                  'Books uploaded from this phone only appear on '
                  'reader.ttsu.app once that site has uploaded the same '
                  'book itself: Google limits it to files it created.',
                  style: textTheme.bodySmall,
                ),
              ),
          ],
        );
      },
    );
  }
}
