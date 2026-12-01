import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:yuuna/mokuro.dart';
import 'package:yuuna/pages.dart';

/// How the catalog grid is ordered.
enum MokuroCatalogSort {
  /// By romanised title.
  title,

  /// Newest volume first.
  updated,

  /// Highest community score first.
  score,

  /// Most volumes first.
  volumes,
}

extension on MokuroCatalogSort {
  String get label {
    switch (this) {
      case MokuroCatalogSort.title:
        return 'Title';
      case MokuroCatalogSort.updated:
        return 'Recently updated';
      case MokuroCatalogSort.score:
        return 'Score';
      case MokuroCatalogSort.volumes:
        return 'Most volumes';
    }
  }
}

/// Browse a mokuro-bunko catalog (catalog.mokuro.moe by default) and pick a
/// series to download from.
class MokuroCatalogPage extends StatefulWidget {
  /// Create the page.
  const MokuroCatalogPage({super.key});

  @override
  State<MokuroCatalogPage> createState() => _MokuroCatalogPageState();
}

class _MokuroCatalogPageState extends State<MokuroCatalogPage> {
  // Remembered for the session so coming back keeps the user's choice.
  static MokuroCatalogSort _lastSort = MokuroCatalogSort.title;

  final BunkoClient _client = BunkoClient.instance;
  final TextEditingController _searchController = TextEditingController();
  final GlobalKey<RefreshIndicatorState> _refreshKey = GlobalKey();

  List<BunkoSeries>? _series;
  List<BunkoSeries> _visible = const [];
  Object? _error;
  bool _refreshing = false;
  MokuroCatalogSort _sort = _lastSort;
  Set<String> _downloadedSeries = const {};

  @override
  void initState() {
    super.initState();
    MokuroLibrary.instance.addListener(_onLibraryChanged);
    _onLibraryChanged();
    _load();
  }

  @override
  void dispose() {
    MokuroLibrary.instance.removeListener(_onLibraryChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onLibraryChanged() {
    final names = <String>{};
    for (final volume in MokuroLibrary.instance.volumes) {
      final ref = volume.sourceRef;
      if (volume.origin == MokuroVolumeOrigin.catalog && ref != null) {
        final slash = ref.lastIndexOf('/');
        if (slash > 0) {
          names.add(ref.substring(0, slash));
        }
      }
    }
    if (mounted) {
      setState(() => _downloadedSeries = names);
    } else {
      _downloadedSeries = names;
    }
  }

  /// Show the saved catalog straight away, then fetch a fresh one.
  Future<void> _load() async {
    final cached = await _client.cachedLibrary();
    if (!mounted) {
      return;
    }
    if (cached != null) {
      setState(() {
        _series = cached;
        _applyFilter();
      });
    }
    await _refresh(quiet: cached != null);
  }

  Future<void> _refresh({bool quiet = false}) async {
    if (_refreshing) {
      return;
    }
    setState(() {
      _refreshing = true;
      if (_series == null) {
        _error = null;
      }
    });
    try {
      final fresh = await _client.fetchLibrary(refresh: true);
      if (!mounted) {
        return;
      }
      setState(() {
        _series = fresh;
        _error = null;
        _applyFilter();
      });
    } catch (e) {
      if (!mounted) {
        return;
      }
      if (_series == null) {
        setState(() => _error = e);
      } else if (!quiet || _series!.isEmpty) {
        _showSnack(
            'Couldn\'t refresh the catalog: ${BunkoClient.describeError(e)}');
      } else {
        _showSnack('Offline: showing the catalog saved on '
            '${_formatDate(_client.libraryFetchedAt)}.');
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _applyFilter() {
    final query = _searchController.text.trim();
    final list = (_series ?? const <BunkoSeries>[])
        .where((s) => s.matches(query))
        .toList();
    switch (_sort) {
      case MokuroCatalogSort.title:
        list.sort((a, b) => a.sortKey.compareTo(b.sortKey));
        break;
      case MokuroCatalogSort.updated:
        list.sort((a, b) {
          final at = a.latestVolumeModified?.millisecondsSinceEpoch ?? 0;
          final bt = b.latestVolumeModified?.millisecondsSinceEpoch ?? 0;
          return bt.compareTo(at);
        });
        break;
      case MokuroCatalogSort.score:
        list.sort((a, b) {
          final as = a.community?.score ?? -1;
          final bs = b.community?.score ?? -1;
          final byScore = bs.compareTo(as);
          return byScore != 0 ? byScore : a.sortKey.compareTo(b.sortKey);
        });
        break;
      case MokuroCatalogSort.volumes:
        list.sort((a, b) {
          final byCount = b.volumeCount.compareTo(a.volumeCount);
          return byCount != 0 ? byCount : a.sortKey.compareTo(b.sortKey);
        });
        break;
    }
    _visible = list;
  }

  void _setSort(MokuroCatalogSort sort) {
    _lastSort = sort;
    setState(() {
      _sort = sort;
      _applyFilter();
    });
  }

  void _openSeries(BunkoSeries series) {
    FocusScope.of(context).unfocus();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => MokuroCatalogSeriesPage(series: series),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Manga catalog'),
        actions: [
          PopupMenuButton<MokuroCatalogSort>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: _setSort,
            itemBuilder: (_) => [
              for (final sort in MokuroCatalogSort.values)
                CheckedPopupMenuItem<MokuroCatalogSort>(
                  value: sort,
                  checked: sort == _sort,
                  child: Text(sort.label),
                ),
            ],
          ),
          const MokuroDownloadsButton(),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: _buildSearchField(context),
          ),
        ),
      ),
      body: Column(
        children: [
          if (_refreshing && _series != null)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildSearchField(BuildContext context) {
    final theme = Theme.of(context);
    final count = _series?.length;
    return TextField(
      controller: _searchController,
      textInputAction: TextInputAction.search,
      onChanged: (_) => setState(_applyFilter),
      style: theme.textTheme.bodyLarge,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: theme.colorScheme.onSurface.withValues(alpha: 0.06),
        hintText: count == null ? 'Search titles' : 'Search $count series',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: _searchController.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear',
                icon: const Icon(Icons.close),
                onPressed: () {
                  _searchController.clear();
                  setState(_applyFilter);
                },
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final series = _series;
    if (series == null) {
      if (_error != null) {
        return _MessageView(
          icon: Icons.cloud_off_outlined,
          title: 'Couldn\'t load the catalog',
          message: BunkoClient.describeError(_error!),
          action: ElevatedButton.icon(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    Widget content;
    if (series.isEmpty) {
      content = const _MessageView(
        icon: Icons.inbox_outlined,
        title: 'The catalog is empty',
        message: 'This server has no series yet.',
        scrollable: true,
      );
    } else if (_visible.isEmpty) {
      content = _MessageView(
        icon: Icons.search_off,
        title: 'No matches',
        message: 'Nothing matches "${_searchController.text.trim()}".',
        scrollable: true,
      );
    } else {
      content = GridView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 150,
          mainAxisSpacing: 14,
          crossAxisSpacing: 12,
          childAspectRatio: 0.48,
        ),
        itemCount: _visible.length,
        itemBuilder: (context, index) {
          final s = _visible[index];
          return _SeriesTile(
            series: s,
            sort: _sort,
            downloaded: _downloadedSeries.contains(s.name),
            onTap: () => _openSeries(s),
          );
        },
      );
    }

    return RefreshIndicator(
      key: _refreshKey,
      onRefresh: _refresh,
      child: content,
    );
  }
}

class _SeriesTile extends StatelessWidget {
  const _SeriesTile({
    required this.series,
    required this.sort,
    required this.downloaded,
    required this.onTap,
  });

  final BunkoSeries series;
  final MokuroCatalogSort sort;
  final bool downloaded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final subtitle = series.subtitle;
    final score = series.community?.score;

    final volumes =
        series.volumeCount == 1 ? '1 vol' : '${series.volumeCount} vols';
    final details = <String>[
      volumes,
      if (score != null) '★ ${score.round()}',
      if (sort == MokuroCatalogSort.updated &&
          series.latestVolumeModified != null)
        _formatDate(series.latestVolumeModified),
    ];

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 0.7,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MokuroCoverImage(
                  url: BunkoClient.instance.coverUrl(series.cover),
                  borderRadius: 8,
                ),
                if (downloaded)
                  const Positioned(
                    top: 6,
                    right: 6,
                    child: _Badge(
                      icon: Icons.download_done,
                      tooltip: 'Has downloaded volumes',
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            series.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600, height: 1.2),
          ),
          if (subtitle != null)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 2),
          Text(
            details.join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.icon, required this.tooltip});

  final IconData icon;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: const BoxDecoration(
          color: Colors.black54,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 16, color: Colors.white),
      ),
    );
  }
}

/// A cover image from the network with a placeholder while it loads and when
/// there isn't one.
class MokuroCoverImage extends StatelessWidget {
  /// Create the image.
  const MokuroCoverImage({
    required this.url,
    super.key,
    this.borderRadius = 6,
    this.memCacheWidth = 300,
  });

  /// Image URL, or null for the placeholder.
  final String? url;

  /// Corner radius.
  final double borderRadius;

  /// Decode width, to keep memory down in long grids.
  final int memCacheWidth;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholder = ColoredBox(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
      child: Center(
        child: Icon(
          Icons.menu_book_outlined,
          color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
        ),
      ),
    );
    final imageUrl = url;
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: imageUrl == null
          ? placeholder
          : CachedNetworkImage(
              imageUrl: imageUrl,
              fit: BoxFit.cover,
              memCacheWidth: memCacheWidth,
              fadeInDuration: const Duration(milliseconds: 150),
              placeholder: (_, __) => placeholder,
              errorWidget: (_, __, ___) => placeholder,
            ),
    );
  }
}

/// App bar action that opens the downloads sheet, with a badge counting
/// active downloads.
class MokuroDownloadsButton extends StatelessWidget {
  /// Create the button.
  const MokuroDownloadsButton({super.key});

  @override
  Widget build(BuildContext context) {
    final manager = MokuroDownloadManager.instance;
    return AnimatedBuilder(
      animation: manager,
      builder: (context, _) {
        final active = manager.activeCount;
        final theme = Theme.of(context);
        return IconButton(
          tooltip: 'Downloads',
          onPressed: () => showMokuroDownloadsSheet(context),
          icon: Stack(
            clipBehavior: Clip.none,
            children: [
              Icon(active > 0 ? Icons.downloading : Icons.download_outlined),
              if (active > 0)
                Positioned(
                  right: -6,
                  top: -4,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    constraints: const BoxConstraints(minWidth: 16),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.secondary,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$active',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSecondary,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _MessageView extends StatelessWidget {
  const _MessageView({
    required this.icon,
    required this.title,
    required this.message,
    this.action,
    this.scrollable = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  /// Inside a RefreshIndicator the child must scroll for pull-to-refresh.
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon,
              size: 56,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.4)),
          const SizedBox(height: 16),
          Text(title,
              style: theme.textTheme.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          Text(message,
              style: theme.textTheme.bodyMedium, textAlign: TextAlign.center),
          if (action != null) ...[
            const SizedBox(height: 20),
            action!,
          ],
        ],
      ),
    );
    if (!scrollable) {
      return Center(child: SingleChildScrollView(child: body));
    }
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: body),
        ),
      ),
    );
  }
}

String _formatDate(DateTime? date) {
  if (date == null) {
    return 'an earlier visit';
  }
  final local = date.toLocal();
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  return '${local.year}-$m-$d';
}
