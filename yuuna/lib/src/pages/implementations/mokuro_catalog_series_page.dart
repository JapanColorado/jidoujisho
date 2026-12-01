import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';

/// One catalog series: its details and volumes, each downloadable.
class MokuroCatalogSeriesPage extends ConsumerStatefulWidget {
  /// Create the page for [series].
  const MokuroCatalogSeriesPage({
    required this.series,
    super.key,
  });

  /// The series, as listed in the catalog.
  final BunkoSeries series;

  @override
  ConsumerState<MokuroCatalogSeriesPage> createState() =>
      _MokuroCatalogSeriesPageState();
}

class _MokuroCatalogSeriesPageState
    extends ConsumerState<MokuroCatalogSeriesPage> {
  final BunkoClient _client = BunkoClient.instance;
  final MokuroDownloadManager _downloads = MokuroDownloadManager.instance;
  final MokuroLibrary _library = MokuroLibrary.instance;

  BunkoSeriesDetail? _detail;
  Object? _error;
  bool _loading = true;

  BunkoSeries get series => widget.series;

  @override
  void initState() {
    super.initState();
    _library.initialise();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final detail = await _client.fetchSeries(series.name);
      if (mounted) {
        setState(() => _detail = detail);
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

  LocalMokuroVolume? _local(BunkoVolume volume) =>
      BunkoClient.localVolume(series.name, volume.name);

  MokuroDownloadTask? _task(BunkoVolume volume) =>
      _downloads.taskFor(BunkoClient.jobId(series.name, volume.name));

  bool _isActive(BunkoVolume volume) => _task(volume)?.isActive ?? false;

  void _download(BunkoVolume volume) {
    _downloads.enqueue(_client.downloadJob(series.name, volume));
  }

  List<BunkoVolume> _remaining() => (_detail?.volumes ?? const [])
      .where((v) => _local(v) == null && !_isActive(v))
      .toList();

  Future<void> _downloadRemaining() async {
    final remaining = _remaining();
    if (remaining.isEmpty) {
      return;
    }
    final withoutOcr = remaining.where((v) => !v.hasOcr).length;
    if (remaining.length > 1 || withoutOcr > 0) {
      var message = 'Downloads continue while you browse, as long as the app '
          'stays open.';
      if (withoutOcr > 0) {
        final have = withoutOcr == 1 ? 'volume has' : 'volumes have';
        message += '\n\n$withoutOcr $have no OCR on the server yet and will '
            'download without text lookup.';
      }
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(remaining.length == 1
              ? 'Download 1 volume?'
              : 'Download ${remaining.length} volumes?'),
          content: Text(message),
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
      if (ok != true) {
        return;
      }
    }
    remaining.forEach(_download);
  }

  Future<void> _open(LocalMokuroVolume volume) async {
    await ReaderMokuroSource.instance.openVolume(
      context: context,
      ref: ref,
      volume: volume,
    );
  }

  Future<void> _confirmDelete(
      BunkoVolume volume, LocalMokuroVolume local) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete download?'),
        content: Text('Remove "${volume.name}" from this device? You can '
            'download it again from the catalog.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _library.deleteVolume(local.volumeUuid);
    }
  }

  Future<void> _showVolumeActions(BunkoVolume volume) async {
    final local = _local(volume);
    final task = _task(volume);
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(volume.name,
                  maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(_statusText(volume, local, task)),
            ),
            const Divider(height: 1),
            if (local != null) ...[
              _sheetItem(context, Icons.menu_book_outlined, 'Open', 'open'),
              _sheetItem(
                  context, Icons.refresh, 'Download again', 'redownload'),
              _sheetItem(context, Icons.delete_outline, 'Delete from device',
                  'delete'),
            ],
            if (local == null && !(task?.isActive ?? false))
              _sheetItem(
                  context, Icons.download_outlined, 'Download', 'download'),
            if (task?.isActive ?? false)
              _sheetItem(context, Icons.close, 'Cancel download', 'cancel'),
          ],
        ),
      ),
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'open':
        if (local != null) {
          await _open(local);
        }
        break;
      case 'redownload':
      case 'download':
        _download(volume);
        break;
      case 'delete':
        if (local != null) {
          await _confirmDelete(volume, local);
        }
        break;
      case 'cancel':
        _downloads.cancel(BunkoClient.jobId(series.name, volume.name));
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AnimatedBuilder(
        animation: Listenable.merge([_downloads, _library]),
        builder: (context, _) => RefreshIndicator(
          onRefresh: _load,
          edgeOffset: kToolbarHeight + MediaQuery.of(context).padding.top,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverAppBar(
                pinned: true,
                title: Text(series.displayTitle,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                actions: const [MokuroDownloadsButton()],
              ),
              SliverToBoxAdapter(child: _buildHeader(context)),
              ..._buildVolumes(context),
              SliverPadding(
                padding: EdgeInsets.only(
                    bottom: 24 + MediaQuery.of(context).padding.bottom),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final theme = Theme.of(context);
    final titles = series.titles;
    final community = series.community;
    final secondary = <String>{
      if (titles.romaji != null) titles.romaji!,
      if (titles.english != null) titles.english!,
      series.name,
    }..remove(series.displayTitle);

    final volumeCount =
        series.volumeCount == 1 ? '1 volume' : '${series.volumeCount} volumes';
    final stats = <String>[
      volumeCount,
      if (series.totalPages != null) '${_thousands(series.totalPages!)} pages',
      if (series.totalChars != null && series.totalChars! > 0)
        '${_thousands(series.totalChars!)} chars',
    ];

    final chips = <String>[
      ...?community?.genres,
      ...?community?.tags.take(8),
    ];

    final volumes = _detail?.volumes;
    final remaining = volumes == null ? 0 : _remaining().length;
    final downloadedCount =
        volumes == null ? 0 : volumes.where((v) => _local(v) != null).length;
    final activeCount = volumes == null ? 0 : volumes.where(_isActive).length;

    String buttonLabel;
    if (volumes == null) {
      buttonLabel = 'Download all';
    } else if (remaining == 0) {
      buttonLabel = activeCount > 0
          ? 'Downloading $activeCount…'
          : 'All volumes downloaded';
    } else if (downloadedCount == 0 && activeCount == 0) {
      buttonLabel = 'Download all ($remaining)';
    } else {
      buttonLabel = 'Download remaining ($remaining)';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 112,
                child: AspectRatio(
                  aspectRatio: 0.7,
                  child: MokuroCoverImage(
                    url: _client.coverUrl(series.cover ?? _detail?.cover),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      series.displayTitle,
                      style: theme.textTheme.titleLarge,
                    ),
                    for (final title in secondary)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(title, style: theme.textTheme.bodySmall),
                      ),
                    const SizedBox(height: 8),
                    Text(stats.join(' · '), style: theme.textTheme.bodySmall),
                    if (community?.score != null || series.tag != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (community?.score != null)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.star,
                                      size: 16,
                                      color: theme.colorScheme.secondary),
                                  const SizedBox(width: 2),
                                  Text(
                                    '${community!.score!.round()}',
                                    style: theme.textTheme.bodyMedium
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  if (community.source != null)
                                    Text(
                                      ' ${_sourceLabel(community.source!)}',
                                      style: theme.textTheme.bodySmall,
                                    ),
                                ],
                              ),
                            if (series.tag != null)
                              Text(series.tag!,
                                  style: theme.textTheme.bodySmall),
                          ],
                        ),
                      ),
                    if (series.damagedVolumes > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '⚠ ${series.missingPages} pages missing across '
                          '${series.damagedVolumes} '
                          '${series.damagedVolumes == 1 ? 'volume' : 'volumes'}',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.error),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (chips.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final chip in chips)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(chip, style: theme.textTheme.bodySmall),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: remaining > 0 ? _downloadRemaining : null,
              icon: Icon(remaining == 0 && volumes != null && activeCount == 0
                  ? Icons.download_done
                  : Icons.download),
              label: Text(buttonLabel),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildVolumes(BuildContext context) {
    final detail = _detail;
    if (detail == null) {
      if (_error != null) {
        return [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                children: [
                  Text('Couldn\'t load the volumes',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(BunkoClient.describeError(_error!),
                      textAlign: TextAlign.center),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Try again'),
                  ),
                ],
              ),
            ),
          ),
        ];
      }
      return [
        if (_loading)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
      ];
    }
    if (detail.volumes.isEmpty) {
      return const [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('This series has no volumes.')),
          ),
        ),
      ];
    }
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text('Volumes', style: Theme.of(context).textTheme.titleSmall),
        ),
      ),
      SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) => _buildVolumeRow(context, detail.volumes[index]),
          childCount: detail.volumes.length,
        ),
      ),
    ];
  }

  Widget _buildVolumeRow(BuildContext context, BunkoVolume volume) {
    final theme = Theme.of(context);
    final local = _local(volume);
    final task = _task(volume);
    final failed = local == null && task?.state == MokuroDownloadState.failed;
    final status = _statusText(volume, local, task);

    return InkWell(
      onTap: () {
        if (local != null) {
          _open(local);
        } else if (!(task?.isActive ?? false)) {
          _download(volume);
        }
      },
      onLongPress: () => _showVolumeActions(volume),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              height: 68,
              child: MokuroCoverImage(
                url: _client.coverUrl(volume.cover),
                borderRadius: 4,
                memCacheWidth: 144,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    volume.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: failed ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _buildVolumeAction(context, volume, local, task),
          ],
        ),
      ),
    );
  }

  Widget _buildVolumeAction(BuildContext context, BunkoVolume volume,
      LocalMokuroVolume? local, MokuroDownloadTask? task) {
    final theme = Theme.of(context);
    final id = BunkoClient.jobId(series.name, volume.name);

    if (task != null && task.isActive) {
      final running = task.state == MokuroDownloadState.running;
      return IconButton(
        tooltip: 'Cancel download',
        onPressed: () => _downloads.cancel(id),
        icon: SizedBox(
          width: 30,
          height: 30,
          child: Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                strokeWidth: 2.5,
                value: running && task.progress > 0 ? task.progress : null,
              ),
              const Icon(Icons.close, size: 16),
            ],
          ),
        ),
      );
    }
    if (local != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: () => _open(local),
            child: const Text('Open'),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: Icon(Icons.more_vert,
                color: theme.iconTheme.color?.withValues(alpha: 0.7)),
            onSelected: (value) {
              if (value == 'delete') {
                _confirmDelete(volume, local);
              } else if (value == 'redownload') {
                _download(volume);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'redownload', child: Text('Download again')),
              PopupMenuItem(value: 'delete', child: Text('Delete from device')),
            ],
          ),
        ],
      );
    }
    if (task?.state == MokuroDownloadState.failed) {
      return IconButton(
        tooltip: 'Retry',
        onPressed: () => _downloads.retry(id),
        icon: Icon(Icons.refresh, color: theme.colorScheme.error),
      );
    }
    return IconButton(
      tooltip: 'Download',
      onPressed: () => _download(volume),
      icon: const Icon(Icons.download_outlined),
    );
  }

  String _statusText(
      BunkoVolume volume, LocalMokuroVolume? local, MokuroDownloadTask? task) {
    final parts = <String>[];
    final pages = volume.pageCount ?? local?.pageCount;
    if (pages != null) {
      parts.add('$pages pages');
    }

    if (task != null && task.isActive) {
      if (task.state == MokuroDownloadState.queued) {
        parts.add('Waiting to download');
      } else if (task.progress >= 0.95) {
        parts.add('Importing…');
      } else {
        parts.add('Downloading ${(task.progress * 100).floor()}%');
      }
      return parts.join(' · ');
    }

    if (local != null) {
      parts.add(local.hasOcr
          ? 'Downloaded'
          : 'Downloaded without OCR (no text lookup)');
      return parts.join(' · ');
    }

    if (task?.state == MokuroDownloadState.failed) {
      parts.add('Failed: ${task!.error ?? 'unknown error'}');
      return parts.join(' · ');
    }

    if (volume.ocrActive) {
      parts.add(volume.ocrPercent != null
          ? 'OCR running on server (${volume.ocrPercent!.round()}%)'
          : 'OCR running on server');
    } else if (volume.ocrFailed) {
      parts.add(volume.ocrFailure != null
          ? 'OCR failed: ${volume.ocrFailure}'
          : 'OCR failed on server');
    } else if (volume.ocrPending) {
      parts.add('OCR pending: images only for now');
    } else {
      parts.add('OCR ready');
    }
    if (volume.missingPages > 0) {
      parts.add('⚠ ${volume.missingPages} missing');
    }
    return parts.join(' · ');
  }
}

/// A bottom-sheet row that closes the sheet with [value].
Widget _sheetItem(
        BuildContext context, IconData icon, String label, String value) =>
    ListTile(
      leading: Icon(icon),
      title: Text(label),
      onTap: () => Navigator.pop(context, value),
    );

String _thousands(int n) {
  final s = n.toString();
  final out = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) {
      out.write(',');
    }
    out.write(s[i]);
  }
  return out.toString();
}

String _sourceLabel(String source) {
  switch (source.toLowerCase()) {
    case 'anilist':
      return 'AniList';
    case 'mal':
    case 'jikan':
    case 'myanimelist':
      return 'MAL';
  }
  return source;
}
