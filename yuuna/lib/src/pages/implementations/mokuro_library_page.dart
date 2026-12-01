import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:yuuna/media.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';

/// The Mokuro tab body: the volumes on this device, grouped by series, with a
/// "continue reading" row on top. Pull down to sync with Google Drive.
class MokuroLibraryPage extends BasePage {
  /// Create an instance of this page.
  const MokuroLibraryPage({super.key});

  @override
  BasePageState<MokuroLibraryPage> createState() => _MokuroLibraryPageState();
}

/// A series as it appears in the library: its volumes in reading order.
class _LibrarySeries {
  _LibrarySeries(this.title, this.volumes);

  final String title;
  final List<LocalMokuroVolume> volumes;
}

List<_LibrarySeries> _groupSeries(List<LocalMokuroVolume> volumes) {
  final groups = groupBy<LocalMokuroVolume, String>(
      volumes,
      (v) => v.seriesUuid.isNotEmpty
          ? v.seriesUuid
          : v.seriesTitle.trim().toLowerCase());
  final series = groups.values.map((list) {
    list.sort((a, b) => compareNatural(a.volumeTitle, b.volumeTitle));
    return _LibrarySeries(list.first.seriesTitle, list);
  }).toList();
  series.sort((a, b) => compareNatural(a.title, b.title));
  return series;
}

/// Fraction of [volume] read, 0..1.
double _readFraction(LocalMokuroVolume volume) {
  final progress =
      MokuroVolumeDataStore.instance.progressFor(volume.volumeUuid);
  if (progress == null || volume.pageCount == 0) {
    return 0;
  }
  if (progress.completed) {
    return 1;
  }
  return (progress.page / volume.pageCount).clamp(0, 1).toDouble();
}

class _MokuroLibraryPageState extends BasePageState<MokuroLibraryPage> {
  final Listenable _listenable = Listenable.merge([
    MokuroLibrary.instance,
    MokuroVolumeDataStore.instance,
    MokuroSyncService.instance,
  ]);

  ReaderMokuroSource get source => ReaderMokuroSource.instance;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _listenable,
      builder: (context, _) {
        final volumes = MokuroLibrary.instance.volumes;
        if (volumes.isEmpty) {
          return _buildEmpty();
        }
        return RefreshIndicator(
          edgeOffset: 48,
          onRefresh: _sync,
          child: _buildLibrary(volumes),
        );
      },
    );
  }

  Future<void> _sync() async {
    final sync = MokuroSyncService.instance;
    if (sync.isSignedIn) {
      await sync.syncNow();
    }
  }

  void _openCatalog() => Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const MokuroCatalogPage()));

  void _openDrive() => Navigator.of(context).push(
      MaterialPageRoute(builder: (context) => const MokuroDrivePage()));

  Widget _buildEmpty() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 72, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_outlined,
                size: 56, color: theme.unselectedWidgetColor),
            const SizedBox(height: 12),
            Text('No manga on this device yet', style: textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Download volumes from the catalog or your Google Drive, or '
              'import .cbz files with their .mokuro OCR.',
              textAlign: TextAlign.center,
              style: textTheme.bodySmall,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _openCatalog,
              icon: const Icon(Icons.travel_explore),
              label: const Text('Browse catalog.mokuro.moe'),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _openDrive,
              icon: const Icon(Icons.add_to_drive),
              label: const Text('Google Drive library'),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => source.importFromDevice(context: context),
              icon: const Icon(Icons.upload_file),
              label: const Text('Import from device'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLibrary(List<LocalMokuroVolume> volumes) {
    final store = MokuroVolumeDataStore.instance;
    final inProgress = volumes.where((v) {
      final p = store.progressFor(v.volumeUuid);
      return p != null && p.page > 0 && !p.completed;
    }).toList()
      ..sort((a, b) {
        final pa = store.progressFor(a.volumeUuid)?.lastProgressUpdate;
        final pb = store.progressFor(b.volumeUuid)?.lastProgressUpdate;
        return (pb ?? DateTime(0)).compareTo(pa ?? DateTime(0));
      });
    final series = _groupSeries(volumes);

    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        const SliverToBoxAdapter(child: SizedBox(height: 56)),
        SliverToBoxAdapter(child: _buildSyncStatus()),
        if (inProgress.isNotEmpty) ...[
          _sectionHeader('Continue reading'),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 210,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                scrollDirection: Axis.horizontal,
                itemCount: inProgress.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, i) => SizedBox(
                  width: 110,
                  child: _VolumeCard(
                    volume: inProgress[i],
                    showSeries: true,
                    onTap: () => source.openVolume(
                        context: context, ref: ref, volume: inProgress[i]),
                  ),
                ),
              ),
            ),
          ),
        ],
        _sectionHeader('Library'),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 140,
              childAspectRatio: 0.52,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, i) => _SeriesCard(
                series: series[i],
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (context) =>
                        _MokuroLibrarySeriesPage(seriesKey: _keyOf(series[i])))),
              ),
              childCount: series.length,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSyncStatus() {
    final sync = MokuroSyncService.instance;
    if (!sync.isSignedIn) {
      return const SizedBox.shrink();
    }
    String text;
    IconData icon;
    if (sync.isSyncing) {
      text = 'Syncing with Google Drive…';
      icon = Icons.sync;
    } else if (sync.lastError != null) {
      text = 'Sync failed: ${sync.lastError}';
      icon = Icons.sync_problem;
    } else if (sync.lastSyncedAt != null) {
      text = 'Synced ${_ago(sync.lastSyncedAt!)}';
      icon = Icons.cloud_done_outlined;
    } else {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Row(
        children: [
          Icon(icon, size: 14, color: theme.hintColor),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(color: theme.hintColor)),
          ),
        ],
      ),
    );
  }

  static String _ago(DateTime time) {
    final d = DateTime.now().difference(time);
    if (d.inMinutes < 1) {
      return 'just now';
    }
    if (d.inHours < 1) {
      return '${d.inMinutes} min ago';
    }
    if (d.inDays < 1) {
      return '${d.inHours} h ago';
    }
    return '${d.inDays} d ago';
  }

  Widget _sectionHeader(String title) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(title, style: textTheme.titleSmall),
        ),
      );
}

String _keyOf(_LibrarySeries s) => s.volumes.first.seriesUuid.isNotEmpty
    ? s.volumes.first.seriesUuid
    : s.title.trim().toLowerCase();

/// A local cover image, decoded small.
class _LocalCover extends StatelessWidget {
  const _LocalCover({required this.volume});

  final LocalMokuroVolume volume;

  @override
  Widget build(BuildContext context) {
    final File? file = MokuroLibrary.instance.coverFile(volume);
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: file == null
            ? const Center(child: Icon(Icons.image_not_supported_outlined))
            : Image.file(
                file,
                fit: BoxFit.cover,
                // Wraparound covers put the front on the right.
                alignment: Alignment.centerRight,
                cacheWidth: 300,
                errorBuilder: (_, __, ___) =>
                    const Center(child: Icon(Icons.broken_image_outlined)),
              ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  const _ProgressBar({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    if (fraction <= 0) {
      return const SizedBox(height: 3);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: fraction,
        minHeight: 3,
        backgroundColor: Colors.black26,
      ),
    );
  }
}

class _VolumeCard extends StatelessWidget {
  const _VolumeCard({
    required this.volume,
    required this.onTap,
    this.onLongPress,
    this.showSeries = false,
  });

  final LocalMokuroVolume volume;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool showSeries;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final progress =
        MokuroVolumeDataStore.instance.progressFor(volume.volumeUuid);
    final fraction = _readFraction(volume);
    final status = progress?.completed == true
        ? 'Finished'
        : (progress != null && progress.page > 0
            ? 'p. ${progress.page} / ${volume.pageCount}'
            : '${volume.pageCount} pages');
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _LocalCover(volume: volume),
                if (progress?.completed == true)
                  const Positioned(
                    right: 4,
                    top: 4,
                    child: CircleAvatar(
                      radius: 10,
                      child: Icon(Icons.check, size: 14),
                    ),
                  ),
                if (!volume.hasOcr)
                  const Positioned(
                    left: 4,
                    top: 4,
                    child: Tooltip(
                      message: 'No OCR text',
                      child: Icon(Icons.text_fields_outlined,
                          size: 16, color: Colors.white70),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          _ProgressBar(fraction: fraction),
          const SizedBox(height: 4),
          Text(
            showSeries ? volume.seriesTitle : volume.volumeTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
          ),
          Text(
            showSeries ? volume.volumeTitle : status,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).hintColor, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _SeriesCard extends StatelessWidget {
  const _SeriesCard({required this.series, required this.onTap});

  final _LibrarySeries series;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final finished =
        series.volumes.where((v) => _readFraction(v) >= 1).length;
    final total = series.volumes.length;
    final fraction =
        series.volumes.map(_readFraction).sum / series.volumes.length;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _LocalCover(volume: series.volumes.first)),
          const SizedBox(height: 4),
          _ProgressBar(fraction: fraction),
          const SizedBox(height: 4),
          Text(
            series.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
          ),
          Text(
            total == 1 ? '1 volume' : '$finished / $total read',
            style: textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).hintColor, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

/// The downloaded volumes of one series.
class _MokuroLibrarySeriesPage extends BasePage {
  const _MokuroLibrarySeriesPage({required this.seriesKey});

  final String seriesKey;

  @override
  BasePageState<_MokuroLibrarySeriesPage> createState() =>
      _MokuroLibrarySeriesPageState();
}

class _MokuroLibrarySeriesPageState
    extends BasePageState<_MokuroLibrarySeriesPage> {
  final Listenable _listenable = Listenable.merge([
    MokuroLibrary.instance,
    MokuroVolumeDataStore.instance,
  ]);

  Future<void> _confirmDelete(LocalMokuroVolume volume) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove from device?'),
        content: Text(
            '${volume.volumeTitle} will be deleted from this phone. Reading '
            'progress is kept and you can download it again.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await MokuroLibrary.instance.deleteVolume(volume.volumeUuid);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _listenable,
      builder: (context, _) {
        final series = _groupSeries(MokuroLibrary.instance.volumes)
            .firstWhereOrNull((s) => _keyOf(s) == widget.seriesKey);
        if (series == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              Navigator.of(context).maybePop();
            }
          });
          return const Scaffold();
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(series.title),
            actions: const [MokuroDownloadsButton()],
          ),
          body: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 140,
              childAspectRatio: 0.52,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
            itemCount: series.volumes.length,
            itemBuilder: (context, i) {
              final volume = series.volumes[i];
              return _VolumeCard(
                volume: volume,
                onTap: () => ReaderMokuroSource.instance
                    .openVolume(context: context, ref: ref, volume: volume),
                onLongPress: () => _confirmDelete(volume),
              );
            },
          ),
        );
      },
    );
  }
}
