import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:yuuna/mokuro.dart';

/// Something to download into [MokuroLibrary], from the catalog or Google
/// Drive.
class MokuroDownloadJob {
  /// Initialise this object.
  MokuroDownloadJob({
    required this.id,
    required this.title,
    required this.run,
  });

  /// Stable id, such as `catalog:<series>/<volume>` or `drive:<fileId>`.
  /// Enqueueing a job whose id is already queued or running does nothing.
  final String id;

  /// Shown in the downloads sheet.
  final String title;

  /// Does the download and import. Calls `onProgress` with 0..1 and stops
  /// with a [DioException] of type [DioExceptionType.cancel] when the token
  /// is cancelled.
  final Future<LocalMokuroVolume> Function(
    void Function(double progress) onProgress,
    CancelToken cancelToken,
  ) run;
}

/// Where a [MokuroDownloadTask] is up to.
enum MokuroDownloadState {
  /// Waiting for a free slot.
  queued,

  /// Downloading or importing.
  running,

  /// Finished; [MokuroDownloadTask.result] holds the volume.
  done,

  /// Stopped by an error; [MokuroDownloadTask.error] says what.
  failed,

  /// Cancelled by the user.
  cancelled,
}

/// A job in the [MokuroDownloadManager] queue.
class MokuroDownloadTask {
  /// Initialise this object.
  MokuroDownloadTask(this.job);

  /// The job.
  MokuroDownloadJob job;

  /// Current state.
  MokuroDownloadState state = MokuroDownloadState.queued;

  /// Progress 0..1 while running.
  double progress = 0;

  /// What went wrong, worded for the user, when [state] is failed.
  String? error;

  /// The imported volume, when [state] is done.
  LocalMokuroVolume? result;

  CancelToken _cancelToken = CancelToken();

  /// Shortcut for [MokuroDownloadJob.id].
  String get id => job.id;

  /// Queued or running.
  bool get isActive =>
      state == MokuroDownloadState.queued ||
      state == MokuroDownloadState.running;

  /// Done, failed or cancelled.
  bool get isFinished => !isActive;
}

/// The download queue shared by the catalog and Google Drive. Runs at most
/// [maxConcurrent] jobs at once, in the order they were enqueued.
class MokuroDownloadManager extends ChangeNotifier {
  MokuroDownloadManager._();

  /// The singleton instance.
  static final MokuroDownloadManager instance = MokuroDownloadManager._();

  /// How many jobs run at once.
  static const int maxConcurrent = 2;

  final List<MokuroDownloadTask> _tasks = [];
  DateTime _lastProgressNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Every task, oldest first, including finished ones until
  /// [clearFinished].
  List<MokuroDownloadTask> get tasks => List.unmodifiable(_tasks);

  /// Number of queued or running tasks.
  int get activeCount => _tasks.where((t) => t.isActive).length;

  /// The task with [id], if any.
  MokuroDownloadTask? taskFor(String id) {
    for (final task in _tasks) {
      if (task.id == id) {
        return task;
      }
    }
    return null;
  }

  /// Add [job] to the queue. Does nothing if a job with the same id is
  /// already queued or running; replaces a finished one.
  void enqueue(MokuroDownloadJob job) {
    final existing = taskFor(job.id);
    if (existing != null) {
      if (existing.isActive) {
        return;
      }
      _tasks.remove(existing);
    }
    _tasks.add(MokuroDownloadTask(job));
    notifyListeners();
    _pump();
  }

  /// Cancel a queued or running job.
  void cancel(String id) {
    final task = taskFor(id);
    if (task == null) {
      return;
    }
    switch (task.state) {
      case MokuroDownloadState.queued:
        task.state = MokuroDownloadState.cancelled;
        notifyListeners();
        break;
      case MokuroDownloadState.running:
        // The run's catch block marks it cancelled once it stops.
        task._cancelToken.cancel('Cancelled by the user');
        break;
      case MokuroDownloadState.done:
      case MokuroDownloadState.failed:
      case MokuroDownloadState.cancelled:
        break;
    }
  }

  /// Run a failed or cancelled job again.
  void retry(String id) {
    final task = taskFor(id);
    if (task == null ||
        (task.state != MokuroDownloadState.failed &&
            task.state != MokuroDownloadState.cancelled)) {
      return;
    }
    task
      ..state = MokuroDownloadState.queued
      ..progress = 0
      ..error = null
      ..result = null
      .._cancelToken = CancelToken();
    // Move it to the back of the queue.
    _tasks
      ..remove(task)
      ..add(task);
    notifyListeners();
    _pump();
  }

  /// Remove done, failed and cancelled tasks.
  void clearFinished() {
    final before = _tasks.length;
    _tasks.removeWhere((t) => t.isFinished);
    if (_tasks.length != before) {
      notifyListeners();
    }
  }

  void _pump() {
    int running =
        _tasks.where((t) => t.state == MokuroDownloadState.running).length;
    for (final task in List.of(_tasks)) {
      if (running >= maxConcurrent) {
        break;
      }
      if (task.state == MokuroDownloadState.queued) {
        running++;
        _start(task);
      }
    }
  }

  Future<void> _start(MokuroDownloadTask task) async {
    task
      ..state = MokuroDownloadState.running
      ..progress = 0;
    notifyListeners();
    final token = task._cancelToken;

    try {
      final volume = await task.job.run((progress) {
        if (task._cancelToken != token ||
            task.state != MokuroDownloadState.running) {
          return;
        }
        task.progress = progress.clamp(0.0, 1.0);
        _notifyProgress();
      }, token);
      task
        ..state = MokuroDownloadState.done
        ..progress = 1
        ..result = volume;
    } catch (e, stack) {
      if (token.isCancelled ||
          (e is DioException && e.type == DioExceptionType.cancel)) {
        task.state = MokuroDownloadState.cancelled;
      } else {
        debugPrint('Mokuro download "${task.job.title}" failed: $e\n$stack');
        task
          ..state = MokuroDownloadState.failed
          ..error = BunkoClient.describeError(e);
      }
    }
    notifyListeners();
    _pump();
  }

  /// Progress ticks arrive many times a second; repaint at most ~8 times.
  void _notifyProgress() {
    final now = DateTime.now();
    if (now.difference(_lastProgressNotify) >=
        const Duration(milliseconds: 120)) {
      _lastProgressNotify = now;
      notifyListeners();
    }
  }
}
