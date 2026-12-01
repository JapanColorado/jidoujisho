import 'package:flutter/material.dart';
import 'package:yuuna/mokuro.dart';

/// Show the Mokuro download queue (catalog and Google Drive) in a bottom
/// sheet.
Future<void> showMokuroDownloadsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      minChildSize: 0.3,
      maxChildSize: 0.9,
      builder: (context, scrollController) =>
          _MokuroDownloadsSheet(scrollController: scrollController),
    ),
  );
}

class _MokuroDownloadsSheet extends StatelessWidget {
  const _MokuroDownloadsSheet({required this.scrollController});

  final ScrollController scrollController;

  @override
  Widget build(BuildContext context) {
    final manager = MokuroDownloadManager.instance;
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: manager,
      builder: (context, _) {
        // Active first (in queue order), then finished, newest first.
        final all = manager.tasks;
        final tasks = [
          ...all.where((t) => t.isActive),
          ...all.where((t) => t.isFinished).toList().reversed,
        ];
        final hasFinished = all.any((t) => t.isFinished);
        final active = manager.activeCount;

        return SafeArea(
          top: false,
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Downloads', style: theme.textTheme.titleLarge),
                          if (active > 0)
                            Text(
                              active == 1
                                  ? '1 in progress'
                                  : '$active in progress',
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: hasFinished ? manager.clearFinished : null,
                      child: const Text('Clear finished'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 16),
              Expanded(
                child: tasks.isEmpty
                    ? ListView(
                        controller: scrollController,
                        children: [
                          const SizedBox(height: 48),
                          Icon(
                            Icons.download_outlined,
                            size: 48,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.4),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'No downloads',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Volumes you download from the catalog or Google '
                            'Drive show up here.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      )
                    : ListView.builder(
                        controller: scrollController,
                        itemCount: tasks.length,
                        itemBuilder: (context, index) =>
                            _TaskRow(task: tasks[index]),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task});

  final MokuroDownloadTask task;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final manager = MokuroDownloadManager.instance;

    String status;
    Color? statusColor;
    Widget trailing;
    switch (task.state) {
      case MokuroDownloadState.queued:
        status = 'Waiting';
        trailing = IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: () => manager.cancel(task.id),
        );
        break;
      case MokuroDownloadState.running:
        status = task.progress >= 0.95
            ? 'Importing…'
            : 'Downloading ${(task.progress * 100).floor()}%';
        trailing = IconButton(
          tooltip: 'Cancel',
          icon: const Icon(Icons.close),
          onPressed: () => manager.cancel(task.id),
        );
        break;
      case MokuroDownloadState.done:
        final result = task.result;
        status = result != null && !result.hasOcr
            ? 'Done, without OCR (no text lookup)'
            : 'Done';
        trailing = Padding(
          padding: const EdgeInsets.all(12),
          child: Icon(Icons.check_circle, color: theme.colorScheme.secondary),
        );
        break;
      case MokuroDownloadState.failed:
        status = task.error ?? 'Failed';
        statusColor = theme.colorScheme.error;
        trailing = IconButton(
          tooltip: 'Retry',
          icon: const Icon(Icons.refresh),
          onPressed: () => manager.retry(task.id),
        );
        break;
      case MokuroDownloadState.cancelled:
        status = 'Cancelled';
        trailing = IconButton(
          tooltip: 'Retry',
          icon: const Icon(Icons.refresh),
          onPressed: () => manager.retry(task.id),
        );
        break;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  task.job.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 4),
                if (task.isActive)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        minHeight: 4,
                        value: task.state == MokuroDownloadState.running &&
                                task.progress > 0
                            ? task.progress
                            : null,
                      ),
                    ),
                  ),
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style:
                      theme.textTheme.bodySmall?.copyWith(color: statusColor),
                ),
              ],
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}
