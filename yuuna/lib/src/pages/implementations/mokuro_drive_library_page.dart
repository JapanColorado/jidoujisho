import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';

/// The volumes backed up to Google Drive from reader.mokuro.app, by series,
/// with what's already on the device, synced progress, and downloads.
class MokuroDrivePage extends ConsumerStatefulWidget {
  /// Create the page.
  const MokuroDrivePage({super.key});

  @override
  ConsumerState<MokuroDrivePage> createState() => _MokuroDrivePageState();
}

class _MokuroDrivePageState extends ConsumerState<MokuroDrivePage> {
  final MokuroSyncService _sync = MokuroSyncService.instance;
  final MokuroDownloadManager _downloads = MokuroDownloadManager.instance;
  final MokuroLibrary _library = MokuroLibrary.instance;
  final MokuroVolumeDataStore _progress = MokuroVolumeDataStore.instance;

  List<DriveMokuroSeries>? _series;
  Object? _error;
  bool _loading = false;
  bool _signingIn = false;
  bool _wasSignedIn = false;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSyncChange);
    _start();
  }

  @override
  void dispose() {
    _sync.removeListener(_onSyncChange);
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _loading = true);
    await _sync.initialise();
    if (!mounted) {
      return;
    }
    _wasSignedIn = _sync.isSignedIn;
    if (_sync.isSignedIn) {
      await _load();
    } else {
      setState(() => _loading = false);
    }
  }

  void _onSyncChange() {
    // Load the library once the user signs in from anywhere.
    if (_sync.isSignedIn && !_wasSignedIn) {
      _wasSignedIn = true;
      _load();
    } else if (!_sync.isSignedIn) {
      _wasSignedIn = false;
    }
  }

  Future<void>? _loadInFlight;

  /// Load the Drive listing. Signing in during start-up reaches this from
  /// both [_start] and [_onSyncChange]; the second caller joins the first
  /// request instead of listing the whole Drive folder again.
  Future<void> _load() {
    return _loadInFlight ??= _loadListing().whenComplete(() {
      _loadInFlight = null;
    });
  }

  Future<void> _loadListing() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final series = await _sync.listDriveLibrary();
      if (mounted) {
        setState(() => _series = series);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e);
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _signIn() async {
    setState(() => _signingIn = true);
    final ok = await _sync.signIn();
    if (!mounted) {
      return;
    }
    setState(() => _signingIn = false);
    if (ok) {
      _wasSignedIn = true;
      await _load();
    }
  }

  MokuroDownloadTask? _task(DriveMokuroVolume volume) =>
      _downloads.taskFor(volume.downloadJobId);

  void _download(DriveMokuroVolume volume) {
    _downloads.enqueue(_sync.driveDownloadJob(volume));
  }

  Future<void> _open(LocalMokuroVolume volume) async {
    await ReaderMokuroSource.instance.openVolume(
      context: context,
      ref: ref,
      volume: volume,
    );
  }

  Future<void> _downloadSeries(DriveMokuroSeries series) async {
    final remaining = series.volumes
        .where((v) => v.localVolume == null && !(_task(v)?.isActive ?? false))
        .toList();
    if (remaining.isEmpty) {
      return;
    }
    final bytes = remaining.fold<int>(0, (sum, v) => sum + (v.size ?? 0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(remaining.length == 1
            ? 'Download 1 volume?'
            : 'Download ${remaining.length} volumes?'),
        content: Text(
            '${series.title}${bytes > 0 ? ', ${_formatSize(bytes)} in total' : ''}. '
            'Downloads continue while you browse, as long as the app stays '
            'open.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (ok == true) {
      remaining.forEach(_download);
    }
  }

  static String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Google Drive'),
        actions: [
          if (_sync.isSignedIn)
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _load,
            ),
        ],
      ),
      body: AnimatedBuilder(
        animation: Listenable.merge([_sync, _downloads, _library, _progress]),
        builder: (context, _) => _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (!_sync.isSignedIn) {
      if (_loading) {
        return const Center(child: CircularProgressIndicator());
      }
      return _buildSignedOut();
    }
    final series = _series;
    if (series == null) {
      if (_error != null) {
        return _buildMessage(
          icon: Icons.cloud_off_outlined,
          text: '$_error',
          action: TextButton(onPressed: _load, child: const Text('Retry')),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    if (series.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            const SizedBox(height: 120),
            _buildMessage(
              icon: Icons.folder_off_outlined,
              text: 'No volumes in the mokuro-reader folder on your Google '
                  'Drive yet. Back up volumes to Google Drive from '
                  'reader.mokuro.app to see them here.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        itemCount: series.length + (_error != null ? 1 : 0),
        itemBuilder: (context, index) {
          if (_error != null) {
            if (index == 0) {
              return ListTile(
                leading: const Icon(Icons.error_outline),
                title: Text('$_error'),
              );
            }
            index--;
          }
          return _buildSeries(series[index]);
        },
      ),
    );
  }

  Widget _buildMessage({
    required IconData icon,
    required String text,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Theme.of(context).unselectedWidgetColor),
            const SizedBox(height: 16),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[
              const SizedBox(height: 8),
              action,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSignedOut() {
    final error = _sync.lastError;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_outlined,
                size: 48, color: Theme.of(context).unselectedWidgetColor),
            const SizedBox(height: 16),
            const Text(
              'Sign in with Google to download the volumes you backed up '
              'from reader.mokuro.app, and to sync your reading progress '
              'with it.',
              textAlign: TextAlign.center,
            ),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _signingIn ? null : _signIn,
              icon: _signingIn
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login),
              label: const Text('Sign in with Google'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSeries(DriveMokuroSeries series) {
    final onDevice = series.volumes.where((v) => v.localVolume != null).length;
    final remaining = series.volumes
        .where((v) => v.localVolume == null && !(_task(v)?.isActive ?? false))
        .length;
    return ExpansionTile(
      key: PageStorageKey<String>('drive-series-${series.title}'),
      title: Text(series.title),
      subtitle: Text(
        '${series.volumes.length} ${series.volumes.length == 1 ? 'volume' : 'volumes'}'
        '${onDevice > 0 ? ' · $onDevice on device' : ''}',
      ),
      trailing: remaining > 0
          ? IconButton(
              tooltip: 'Download all',
              icon: const Icon(Icons.download_for_offline_outlined),
              onPressed: () => _downloadSeries(series),
            )
          : null,
      children: series.volumes.map(_buildVolume).toList(),
    );
  }

  String _progressText(DriveMokuroVolume volume, LocalMokuroVolume? local) {
    final progress = local != null
        ? _progress.progressFor(local.volumeUuid)
        : _progress.progressByTitles(volume.seriesTitle, volume.volumeTitle);
    final parts = <String>[];
    if (volume.size != null) {
      parts.add(_formatSize(volume.size!));
    }
    if (volume.mokuro == null) {
      parts.add('no OCR file');
    }
    if (progress != null && progress.completed) {
      parts.add('read');
    } else if (progress != null && progress.page > 0) {
      parts.add(local != null && local.pageCount > 0
          ? 'page ${progress.page} of ${local.pageCount}'
          : 'page ${progress.page}');
    }
    return parts.join(' · ');
  }

  Widget _buildVolume(DriveMokuroVolume volume) {
    final local = volume.localVolume;
    final task = _task(volume);
    final theme = Theme.of(context);

    Widget trailing;
    VoidCallback? onTap;
    String? status;
    if (local != null && !(task?.isActive ?? false)) {
      trailing = IconButton(
        tooltip: 'Read',
        icon: const Icon(Icons.menu_book_outlined),
        onPressed: () => _open(local),
      );
      onTap = () => _open(local);
    } else if (task != null && task.isActive) {
      final running = task.state == MokuroDownloadState.running;
      trailing = IconButton(
        tooltip: 'Cancel download',
        onPressed: () => _downloads.cancel(task.id),
        icon: SizedBox(
          width: 24,
          height: 24,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                strokeWidth: 2.5,
                value: running && task.progress > 0 ? task.progress : null,
              ),
              const Icon(Icons.close, size: 14),
            ],
          ),
        ),
      );
      status = running
          ? 'Downloading ${(task.progress * 100).round()}%'
          : 'Waiting to download';
    } else if (task != null && task.state == MokuroDownloadState.failed) {
      trailing = IconButton(
        tooltip: 'Retry',
        icon: const Icon(Icons.refresh),
        onPressed: () => _downloads.retry(task.id),
      );
      status = task.error ?? 'Download failed';
      onTap = () => _downloads.retry(task.id);
    } else {
      trailing = IconButton(
        tooltip: 'Download',
        icon: const Icon(Icons.download_outlined),
        onPressed: () => _download(volume),
      );
      onTap = () => _download(volume);
    }

    final details = _progressText(volume, local);
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 24, right: 8),
      leading: SizedBox(
        width: 36,
        height: 52,
        child: _DriveCover(volume: volume, local: local),
      ),
      title: Text(volume.volumeTitle),
      subtitle: Text(
        [
          if (status != null) status,
          if (details.isNotEmpty) details,
        ].join('\n'),
        style: task?.state == MokuroDownloadState.failed
            ? TextStyle(color: theme.colorScheme.error)
            : null,
      ),
      isThreeLine: status != null && details.isNotEmpty,
      trailing: trailing,
      onTap: onTap,
    );
  }
}

/// A volume's thumbnail: the first page if downloaded, else the Drive
/// thumbnail.
class _DriveCover extends StatefulWidget {
  const _DriveCover({required this.volume, required this.local});

  final DriveMokuroVolume volume;
  final LocalMokuroVolume? local;

  @override
  State<_DriveCover> createState() => _DriveCoverState();
}

class _DriveCoverState extends State<_DriveCover> {
  Future<File?>? _cover;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _DriveCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.volume.archiveFileId != widget.volume.archiveFileId ||
        (oldWidget.local == null) != (widget.local == null)) {
      _resolve();
    }
  }

  void _resolve() {
    final local = widget.local;
    if (local != null) {
      _cover = Future.value(MokuroLibrary.instance.coverFile(local));
    } else {
      _cover = MokuroSyncService.instance.driveCoverFile(widget.volume);
    }
  }

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: Theme.of(context).dividerColor,
      child: const Icon(Icons.image_outlined, size: 18),
    );
    return FutureBuilder<File?>(
      future: _cover,
      builder: (context, snapshot) {
        final file = snapshot.data;
        if (file == null) {
          return placeholder;
        }
        return ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: Image.file(
            file,
            fit: BoxFit.cover,
            cacheWidth: 120,
            errorBuilder: (_, __, ___) => placeholder,
          ),
        );
      },
    );
  }
}
