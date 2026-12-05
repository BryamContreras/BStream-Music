part of 'music_providers.dart';

final downloadControllerProvider =
    NotifierProvider<DownloadController, Map<String, DownloadTaskState>>(
      DownloadController.new,
    );

/// Only the task URL and cancellable state affect playlist menu actions.
/// Percentages change frequently; keep them out of the shared identity set.
final cancellableDownloadVideoIdsProvider = Provider<Set<String>>((ref) {
  final cancellable = ref.watch(
    downloadControllerProvider.select(_cancellableUrlsOf),
  );
  return cancellable.videoIds;
});

final playlistDownloadVideoIdsProvider = Provider.autoDispose
    .family<Set<String>, String>((ref, playlistId) {
      final playlist = ref.watch(
        playlistsControllerProvider.select(
          (playlists) => playlists.value
              ?.where((playlist) => playlist.id == playlistId)
              .firstOrNull,
        ),
      );
      if (playlist == null) return const {};
      final catalog = ref.watch(
        catalogPlaylistProvider(playlistId).select((catalog) => catalog.value),
      );
      final library = ref.watch(
        libraryTracksProvider.select((library) => library.value),
      );
      return Set<String>.unmodifiable(
        playlistDownloadVideoIds(playlist, catalog, library ?? const []),
      );
    });

final playlistHasPendingDownloadsProvider = Provider.autoDispose
    .family<bool, String>((ref, playlistId) {
      final ids = ref.watch(playlistDownloadVideoIdsProvider(playlistId));
      final pending = ref.watch(cancellableDownloadVideoIdsProvider);
      return ids.any(pending.contains);
    });

class _CancellableDownloadUrls {
  _CancellableDownloadUrls(this.urls);

  final Set<String> urls;
  late final Set<String> videoIds = Set<String>.unmodifiable({
    for (final url in urls)
      ?const BStreamTrackLinkCodec()
          .tryFromTrack(TrackInfo(id: '', title: '', artist: '', url: url))
          ?.videoId,
  });

  @override
  bool operator ==(Object other) =>
      other is _CancellableDownloadUrls && setEquals(urls, other.urls);

  @override
  int get hashCode => Object.hashAllUnordered(urls);
}

// A progress percentage does not change which tracks can be cancelled. Keep
// that selection attached to the immutable task snapshot, rather than walking
// and converting every pending URL for every transfer progress notification.
class _DownloadTaskMap extends UnmodifiableMapView<String, DownloadTaskState> {
  _DownloadTaskMap(super.tasks, [_CancellableDownloadUrls? unchangedUrls])
    : cancellableUrls = unchangedUrls ?? _collectCancellableUrls(tasks);

  final _CancellableDownloadUrls cancellableUrls;
}

_CancellableDownloadUrls _collectCancellableUrls(
  Map<String, DownloadTaskState> tasks,
) => _CancellableDownloadUrls({
  for (final task in tasks.values)
    if (task.isCancellable) task.url,
});

_CancellableDownloadUrls _cancellableUrlsOf(
  Map<String, DownloadTaskState> tasks,
) => tasks is _DownloadTaskMap
    ? tasks.cancellableUrls
    : _collectCancellableUrls(tasks);

const _unsetDownloadTaskValue = Object();

final playlistDownloadPreparationsProvider =
    NotifierProvider<_PlaylistDownloadPreparations, Set<String>>(
      _PlaylistDownloadPreparations.new,
    );

class _PlaylistDownloadPreparations extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void start(String id) => state = {...state, id};
  void stop(String id) => state = {...state}..remove(id);
}

class DownloadTaskState {
  const DownloadTaskState({
    required this.url,
    required this.taskId,
    required this.mediaType,
    required this.status,
    this.progress,
    this.result,
    this.localTrack,
    this.errorMessage,
    this.title,
    this.reusedExisting = false,
  });

  final String url;
  final String taskId;
  final DownloadMediaType mediaType;
  final DownloadProgressStatus status;
  final double? progress;
  final DownloadResult? result;
  final LocalTrack? localTrack;
  final String? errorMessage;
  final String? title;
  final bool reusedExisting;

  bool get isCancellable =>
      status == DownloadProgressStatus.queued ||
      status == DownloadProgressStatus.running;

  DownloadTaskState copyWith({
    DownloadProgressStatus? status,
    Object? progress = _unsetDownloadTaskValue,
    Object? result = _unsetDownloadTaskValue,
    Object? localTrack = _unsetDownloadTaskValue,
    Object? errorMessage = _unsetDownloadTaskValue,
    Object? title = _unsetDownloadTaskValue,
    bool? reusedExisting,
  }) {
    return DownloadTaskState(
      url: url,
      taskId: taskId,
      mediaType: mediaType,
      status: status ?? this.status,
      progress: identical(progress, _unsetDownloadTaskValue)
          ? this.progress
          : (progress as num?)?.toDouble(),
      result: identical(result, _unsetDownloadTaskValue)
          ? this.result
          : result as DownloadResult?,
      localTrack: identical(localTrack, _unsetDownloadTaskValue)
          ? this.localTrack
          : localTrack as LocalTrack?,
      errorMessage: identical(errorMessage, _unsetDownloadTaskValue)
          ? this.errorMessage
          : errorMessage as String?,
      title: identical(title, _unsetDownloadTaskValue)
          ? this.title
          : title as String?,
      reusedExisting: reusedExisting ?? this.reusedExisting,
    );
  }
}

class DownloadController extends Notifier<Map<String, DownloadTaskState>> {
  static const _queuePublishBatchSize = 64;
  final _queue = Queue<TrackInfo>();
  final _cleanupTimers = <String, Timer>{};
  final _playlistEnqueues = <String, _PlaylistDownloadBatch>{};
  final _cancelGenerations = <String, int>{};
  bool _isProcessing = false;
  String? _activeDownloadUrl;
  String? _activeDownloadTaskId;

  @override
  Map<String, DownloadTaskState> build() {
    final subscription = ref
        .watch(downloaderServiceProvider)
        .progressStream
        .listen((progress) {
          final taskKey = _taskKeyForProgress(progress);
          final existing = taskKey == null ? null : state[taskKey];
          if (existing == null) {
            return;
          }
          final nextStatus = _nextStatusForProgress(existing, progress);
          final restartingAfterFailure =
              existing.status == DownloadProgressStatus.failed &&
              (progress.status == DownloadProgressStatus.queued ||
                  progress.status == DownloadProgressStatus.running);
          final nextProgress = restartingAfterFailure
              ? progress.progress
              : _nextProgress(existing.progress, progress.progress);
          final nextError = progress.status == DownloadProgressStatus.failed
              ? progress.message
              : null;
          if (nextStatus == existing.status &&
              nextProgress == existing.progress &&
              nextError == existing.errorMessage) {
            return;
          }
          _replaceTask(
            taskKey!,
            existing.copyWith(
              status: nextStatus,
              progress: nextProgress,
              errorMessage: nextError,
            ),
          );
        });
    ref.onDispose(subscription.cancel);
    ref.onDispose(() {
      for (final timer in _cleanupTimers.values) {
        timer.cancel();
      }
      _cleanupTimers.clear();
      for (final batch in _playlistEnqueues.values) {
        batch.cancelled = true;
      }
      _queue.clear();
    });
    return _DownloadTaskMap(const {});
  }

  void _publishTasks(
    Map<String, DownloadTaskState> next, {
    bool membershipChanged = true,
  }) {
    state = _DownloadTaskMap(
      next,
      membershipChanged ? null : _cancellableUrlsOf(state),
    );
  }

  void _replaceTask(String url, DownloadTaskState next) {
    _publishTasks({
      ...state,
      url: next,
    }, membershipChanged: state[url]?.isCancellable != next.isCancellable);
  }

  Future<void> downloadAudio(TrackInfo track) async {
    enqueueAudioBatch([track]);
  }

  /// Adds only missing audio to the existing queue. File checks are local;
  /// resolution, retries, cancellation and catalog linking stay in _download.
  Future<int> downloadPlaylist(Playlist playlist) {
    final existing = _playlistEnqueues[playlist.id];
    if (existing != null && !existing.cancelled) return existing.operation;
    final batch = _PlaylistDownloadBatch();
    _playlistEnqueues[playlist.id] = batch;
    ref.read(playlistDownloadPreparationsProvider.notifier).start(playlist.id);
    batch.operation = _queuePlaylistDownloads(playlist, batch).whenComplete(() {
      if (identical(_playlistEnqueues[playlist.id], batch)) {
        _playlistEnqueues.remove(playlist.id);
        if (ref.mounted) {
          ref
              .read(playlistDownloadPreparationsProvider.notifier)
              .stop(playlist.id);
        }
      }
    });
    return batch.operation;
  }

  Future<int> _queuePlaylistDownloads(
    Playlist playlist,
    _PlaylistDownloadBatch batch,
  ) async {
    final library = await ref.read(libraryTracksProvider.future);
    if (batch.cancelled) return 0;
    final catalog = await ref.read(catalogPlaylistProvider(playlist.id).future);
    if (batch.cancelled) return 0;
    return _queueMissingDownloads(
      playlistDownloadItems(playlist, catalog, library),
      isCancelled: () => batch.cancelled,
    );
  }

  Future<int> downloadTracks(Iterable<TrackInfo> tracks) async {
    final requested = tracks.toList(growable: false);
    const codec = BStreamTrackLinkCodec();
    final generations = _cancellationSnapshot(requested);
    final library = await ref.read(libraryTracksProvider.future);
    final localsByVideoId = <String, LocalTrack>{};
    for (final local in library) {
      final id = codec
          .tryFromTrack(
            TrackInfo(
              id: local.sourceId ?? '',
              title: local.title,
              artist: local.artist,
              url: local.sourceUrl ?? '',
            ),
          )
          ?.videoId;
      if (id != null && id.isNotEmpty) {
        localsByVideoId.putIfAbsent(id, () => local);
      }
    }
    return _queueMissingDownloads([
      for (final track in requested)
        CatalogPlaybackItem(
          entryId: track.id,
          remoteTrack: track,
          localTrack: localsByVideoId[codec.tryFromTrack(track)?.videoId],
        ),
    ], generationsAtRequest: generations);
  }

  Future<int> cancelPlaylistDownloads(Playlist playlist) async {
    _playlistEnqueues.remove(playlist.id)?.cancelled = true;
    ref.read(playlistDownloadPreparationsProvider.notifier).stop(playlist.id);
    final library = await ref.read(libraryTracksProvider.future);
    final catalog = await ref.read(catalogPlaylistProvider(playlist.id).future);
    final ids = playlistDownloadVideoIds(playlist, catalog, library);
    for (final id in ids) {
      _cancelGenerations[id] = (_cancelGenerations[id] ?? 0) + 1;
    }
    final urls = pendingPlaylistDownloadUrls(playlist, catalog, library, state);
    // A transient failed status emitted by the retrying transport is not a
    // finished worker. Include it when the user cancels the whole playlist.
    final activeUrl = _activeDownloadUrl;
    if (activeUrl != null &&
        ids.contains(
          const BStreamTrackLinkCodec()
              .tryFromTrack(
                TrackInfo(id: '', title: '', artist: '', url: activeUrl),
              )
              ?.videoId,
        )) {
      urls.add(activeUrl);
    }
    return _cancelDownloads(urls);
  }

  Future<int> _queueMissingDownloads(
    List<CatalogPlaybackItem> items, {
    bool Function()? isCancelled,
    Map<String, int>? generationsAtRequest,
  }) async {
    const codec = BStreamTrackLinkCodec();
    final generations =
        generationsAtRequest ??
        _cancellationSnapshot(
          items.map((item) => item.remoteTrack).whereType<TrackInfo>(),
        );
    final seen = <String>{};
    final availability = <String, Future<bool>>{};
    final probe = ref.read(localAudioUsabilityProbeProvider);
    final pending = <(TrackInfo, String)>[];
    var queued = 0;
    var examined = 0;

    bool cancelled() => !ref.mounted || isCancelled?.call() == true;

    void flush() {
      if (pending.isEmpty) return;
      if (cancelled()) {
        pending.clear();
        return;
      }
      // A different playlist may have queued equivalent URL variants while
      // this preparation awaited a local file probe or yielded to the UI.
      // Recheck once per publication, not for every task in the playlist.
      final activeVideoIds = _cancellableUrlsOf(state).videoIds;
      queued += enqueueAudioBatch([
        for (final (track, identity) in pending)
          if ((_cancelGenerations[identity] ?? 0) == generations[identity] &&
              !activeVideoIds.contains(identity))
            track,
      ]);
      pending.clear();
    }

    for (final item in items) {
      if (examined == _queuePublishBatchSize) {
        flush();
        examined = 0;
        // Also yield if every item in the preceding batch was already saved
        // or queued. A large no-op selection should not monopolize the UI.
        await Future<void>.delayed(Duration.zero);
      }
      if (cancelled()) break;
      examined++;
      final remote = item.remoteTrack;
      if (remote == null) continue;
      final identity = codec.tryFromTrack(remote)?.videoId;
      if (identity == null || !seen.add(identity)) continue;
      if ((_cancelGenerations[identity] ?? 0) != generations[identity]) {
        continue;
      }
      if (_cancellableUrlsOf(state).videoIds.contains(identity)) continue;
      final local = item.localTrack;
      if (local != null) {
        // Publish the already-ready items before any potentially slow file
        // check, so cancellation and the active transfer remain responsive.
        flush();
        if (await availability.putIfAbsent(
          local.filePath,
          () => probe(local.filePath),
        )) {
          continue;
        }
      }
      if (cancelled()) break;
      if ((_cancelGenerations[identity] ?? 0) != generations[identity]) {
        continue;
      }
      pending.add((remote, identity));
    }
    flush();
    return queued;
  }

  Map<String, int> _cancellationSnapshot(Iterable<TrackInfo> tracks) {
    const codec = BStreamTrackLinkCodec();
    final generations = <String, int>{};
    for (final track in tracks) {
      final id = codec.tryFromTrack(track)?.videoId;
      if (id != null) generations[id] = _cancelGenerations[id] ?? 0;
    }
    return generations;
  }

  /// Removes a queued task or interrupts only its active transfer.
  Future<bool> cancelDownload(String url) async =>
      await _cancelDownloads({url}) != 0;

  Future<int> _cancelDownloads(Set<String> urls) async {
    final removed = <DownloadTaskState>[
      for (final url in urls)
        if (state[url] case final task?
            when task.isCancellable || task.taskId == _activeDownloadTaskId)
          task,
    ];
    if (removed.isEmpty) return 0;
    final removedUrls = {for (final task in removed) task.url};
    for (final url in removedUrls) {
      _cleanupTimers.remove(url)?.cancel();
    }
    _queue.removeWhere((track) => removedUrls.contains(track.url));
    _publishTasks(
      Map<String, DownloadTaskState>.from(state)
        ..removeWhere((url, _) => removedUrls.contains(url)),
    );

    // A running transfer can temporarily report queued during a retry. Its
    // cancellation must still reach the transport.
    final interrupted = removed
        .where(
          (task) =>
              task.status == DownloadProgressStatus.running ||
              task.taskId == _activeDownloadTaskId,
        )
        .toList(growable: false);
    if (interrupted.isNotEmpty) {
      final downloader = ref.read(downloaderServiceProvider);
      if (downloader is CancellableDownloaderService) {
        for (final task in interrupted) {
          await (downloader as CancellableDownloaderService).cancelDownload(
            task.taskId,
          );
        }
      }
    }
    return removed.length;
  }

  Future<LocalTrack> downloadAudioForLibrary(
    TrackInfo track, {
    void Function()? onDownloadStarted,
  }) async {
    final result = await ref
        .read(localTrackDownloadHelperProvider)
        .resolveForLibrary(track, onDownloadStarted: onDownloadStarted);
    return result.track;
  }

  /// Adds a bounded publication of work without starting extra download
  /// workers. The existing worker owns resolution, networking and persistence.
  @protected
  int enqueueAudioBatch(Iterable<TrackInfo> tracks) {
    final next = Map<String, DownloadTaskState>.from(state);
    var added = 0;
    for (final track in tracks) {
      final existing = next[track.url];
      if (existing?.isCancellable == true ||
          (existing != null && existing.taskId == _activeDownloadTaskId)) {
        continue;
      }
      _cleanupTimers.remove(track.url)?.cancel();
      next[track.url] = DownloadTaskState(
        url: track.url,
        taskId: const Uuid().v4(),
        mediaType: DownloadMediaType.audio,
        status: DownloadProgressStatus.queued,
        title: track.title,
      );
      _queue.addLast(track);
      added++;
    }
    if (added != 0) {
      _publishTasks(next);
      unawaited(_processQueue());
    }
    return added;
  }

  Future<void> _processQueue() async {
    if (_isProcessing) {
      return;
    }
    _isProcessing = true;

    try {
      while (ref.mounted && _queue.isNotEmpty) {
        final track = _queue.removeFirst();
        if (!state.containsKey(track.url)) {
          continue;
        }
        await _download(track);
      }
    } finally {
      _isProcessing = false;
    }
  }

  Future<void> _download(TrackInfo track) async {
    final queued = state[track.url];
    if (queued == null) {
      return;
    }
    final taskId = queued.taskId;
    _activeDownloadUrl = track.url;
    _activeDownloadTaskId = taskId;
    _replaceTask(
      track.url,
      queued.copyWith(status: DownloadProgressStatus.running),
    );

    LocalTrackDownloadHelper? helper;
    try {
      final activeHelper = ref.read(localTrackDownloadHelperProvider);
      helper = activeHelper;
      activeHelper.registerCancellationProbe(
        taskId,
        () => !ref.mounted || state[track.url]?.taskId != taskId,
      );
      final outcome = await activeHelper.resolveForLibrary(
        track,
        taskId: taskId,
        onResolved: (resolved) {
          if (!ref.mounted) return;
          final active = state[track.url];
          if (active?.taskId != taskId) {
            return;
          }
          if (active!.title != resolved.title) {
            _replaceTask(track.url, active.copyWith(title: resolved.title));
          }
        },
      );
      if (!ref.mounted) return;
      final active = state[track.url];
      if (active?.taskId != taskId) {
        return;
      }
      _replaceTask(
        track.url,
        active!.copyWith(
          status: DownloadProgressStatus.completed,
          progress: 1,
          result: outcome.downloadResult,
          localTrack: outcome.track,
          errorMessage: null,
          reusedExisting: outcome.reusedExisting,
        ),
      );
      _scheduleCleanup(track.url, const Duration(seconds: 3));
    } catch (error, stackTrace) {
      if (!ref.mounted) return;
      final active = state[track.url];
      if (active?.taskId != taskId) {
        return;
      }
      debugPrint('Audio download failed: $error\n$stackTrace');
      final errorMessage =
          error is DownloaderException &&
              error.code == 'flac_download_interrupted'
          ? ref.read(appStringsProvider).flacDownloadInterrupted
          : error.toString();
      _replaceTask(
        track.url,
        active!.copyWith(
          status: DownloadProgressStatus.failed,
          errorMessage: errorMessage,
        ),
      );
      _scheduleCleanup(track.url, const Duration(seconds: 10));
    } finally {
      helper?.unregisterCancellationProbe(taskId);
      _activeDownloadUrl = null;
      _activeDownloadTaskId = null;
    }
  }

  DownloadProgressStatus _nextStatusForProgress(
    DownloadTaskState existing,
    DownloadProgress progress,
  ) {
    if (progress.status == DownloadProgressStatus.queued &&
        existing.status == DownloadProgressStatus.running) {
      return DownloadProgressStatus.running;
    }

    if (progress.status == DownloadProgressStatus.completed &&
        existing.result == null &&
        existing.localTrack == null) {
      return DownloadProgressStatus.running;
    }

    return progress.status;
  }

  String? _taskKeyForProgress(DownloadProgress progress) {
    final url = _activeDownloadUrl;
    if (url == null || state[url]?.taskId != _activeDownloadTaskId) return null;
    return (progress.taskId.isNotEmpty
            ? progress.taskId == _activeDownloadTaskId
            : progress.url == url)
        ? url
        : null;
  }

  double? _nextProgress(double? current, double? incoming) {
    if (incoming == null || incoming.isNaN || incoming.isInfinite) {
      return current;
    }
    final normalized = incoming.clamp(0.0, 1.0).toDouble();
    if (current == null) {
      return normalized;
    }
    return math.max(current, normalized);
  }

  void _scheduleCleanup(String url, Duration delay) {
    _cleanupTimers.remove(url)?.cancel();
    _cleanupTimers[url] = Timer(delay, () {
      final next = Map<String, DownloadTaskState>.from(state)..remove(url);
      _publishTasks(next, membershipChanged: false);
      _cleanupTimers.remove(url);
    });
  }
}

class _PlaylistDownloadBatch {
  bool cancelled = false;
  late final Future<int> operation;
}

List<CatalogPlaybackItem> playlistDownloadItems(
  Playlist playlist,
  CatalogPlaylist? catalog,
  Iterable<LocalTrack> library,
) {
  if (catalog != null) return catalogPlaylistPlaybackItems(catalog, library);
  final localsById = {for (final track in library) track.id: track};
  return [
    for (final id in playlist.trackIds)
      if (localsById[id] case final local?)
        CatalogPlaybackItem(
          entryId: id,
          localTrack: local,
          remoteTrack:
              local.sourceId?.trim().isNotEmpty == true ||
                  local.sourceUrl?.trim().isNotEmpty == true
              ? TrackInfo(
                  id: local.sourceId?.trim().isNotEmpty == true
                      ? local.sourceId!.trim()
                      : local.id,
                  title: local.title,
                  artist: local.artist,
                  artists: local.artists,
                  artistBrowseIds: local.artistBrowseIds,
                  album: local.album,
                  albumBrowseId: local.albumBrowseId,
                  releaseYear: local.releaseYear,
                  duration: local.duration,
                  thumbnailUrl: local.thumbnailUrl,
                  catalogThumbnailUrl: local.catalogThumbnailUrl,
                  url: local.sourceUrl?.trim().isNotEmpty == true
                      ? local.sourceUrl!.trim()
                      : 'https://www.youtube.com/watch?v=${local.sourceId!.trim()}',
                  metadataSource: local.metadataSource,
                )
              : null,
        ),
  ];
}

Set<String> playlistDownloadVideoIds(
  Playlist playlist,
  CatalogPlaylist? catalog,
  Iterable<LocalTrack> library,
) {
  const codec = BStreamTrackLinkCodec();
  return {
    for (final item in playlistDownloadItems(playlist, catalog, library))
      if (item.remoteTrack case final remote?)
        ?codec.tryFromTrack(remote)?.videoId,
  };
}

Set<String> pendingPlaylistDownloadUrls(
  Playlist playlist,
  CatalogPlaylist? catalog,
  Iterable<LocalTrack> library,
  Map<String, DownloadTaskState> tasks,
) {
  const codec = BStreamTrackLinkCodec();
  final ids = playlistDownloadVideoIds(playlist, catalog, library);
  return {
    for (final task in tasks.values)
      if (task.isCancellable &&
          ids.contains(
            codec
                .tryFromTrack(
                  TrackInfo(id: '', title: '', artist: '', url: task.url),
                )
                ?.videoId,
          ))
        task.url,
  };
}
