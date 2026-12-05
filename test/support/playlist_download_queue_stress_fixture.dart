import 'dart:async';

import 'package:bstream_music/features/music/domain/entities/catalog_playlist.dart';
import 'package:bstream_music/features/music/domain/entities/catalog_track.dart';
import 'package:bstream_music/features/music/domain/entities/download_result.dart';
import 'package:bstream_music/features/music/domain/entities/local_track.dart';
import 'package:bstream_music/features/music/domain/entities/playlist.dart';
import 'package:bstream_music/features/music/domain/entities/playlist_entry.dart';
import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/services/downloader/downloader_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Real Riverpod controller and playlist preparation run against one blocked
/// synthetic worker. No network connections or media files are involved.
Future<Map<String, Object>> exercisePlaylistDownloadQueueStress() async {
  const trackCount = 512;
  final playlist = Playlist(
    id: 'queue-stress',
    name: 'Queue stress',
    trackIds: const [],
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
  final entries = List.generate(
    trackCount,
    (index) => PlaylistEntry(
      id: 'song-$index',
      playlistId: playlist.id,
      track: CatalogTrack.youtube(
        videoId: 'a${index.toString().padLeft(10, '0')}',
        title: 'song-$index',
        artists: const ['Synthetic artist'],
      ),
      position: index,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    ),
  );
  final downloader = _StressProgressDownloader();
  final helper = _BlockingDownloadHelper();
  final container = ProviderContainer(
    overrides: [
      libraryTracksProvider.overrideWith((ref) async => []),
      catalogPlaylistProvider.overrideWith(
        (ref, _) async => CatalogPlaylist(playlist: playlist, entries: entries),
      ),
      downloaderServiceProvider.overrideWithValue(downloader),
      localTrackDownloadHelperProvider.overrideWithValue(helper),
    ],
  );
  var publications = 0;
  final taskSubscription = container.listen(downloadControllerProvider, (_, _) {
    publications++;
  });
  var identityPublications = 0;
  final identitySubscription = container.listen(
    cancellableDownloadVideoIdsProvider,
    (_, _) {
      identityPublications++;
    },
  );
  final controller = container.read(downloadControllerProvider.notifier);
  try {
    final prepare = Stopwatch()..start();
    expect(await controller.downloadPlaylist(playlist), trackCount);
    prepare.stop();
    await helper.started.future;
    final tasks = container.read(downloadControllerProvider);
    expect(tasks, hasLength(trackCount));
    expect(helper.calls, 1);
    expect(helper.active, 1);
    expect(helper.maxActive, 1);
    expect(
      tasks.values.where(
        (task) => task.status == DownloadProgressStatus.running,
      ),
      hasLength(1),
    );
    expect(publications, lessThanOrEqualTo(12));
    expect(identityPublications, lessThanOrEqualTo(8));
    final preparationTaskPublications = publications;
    final preparationIdentityPublications = identityPublications;

    final running = tasks.values.first;
    final ids = container.read(cancellableDownloadVideoIdsProvider);
    final beforeProgressIdentities = identityPublications;
    downloader.emit(
      DownloadProgress(
        taskId: running.taskId,
        url: 'https://redirected.example/audio.flac',
        status: DownloadProgressStatus.running,
        progress: .5,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(downloadControllerProvider)[running.url]?.progress,
      .5,
    );
    expect(container.read(cancellableDownloadVideoIdsProvider), same(ids));
    expect(identityPublications, beforeProgressIdentities);

    // InnerTube retries can report queued even though the worker is still
    // active. Cancelling the whole playlist must interrupt that worker too.
    for (final status in [
      DownloadProgressStatus.failed,
      DownloadProgressStatus.queued,
    ]) {
      downloader.emit(
        DownloadProgress(
          taskId: running.taskId,
          url: running.url,
          status: status,
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    expect(
      container.read(downloadControllerProvider)[running.url]?.status,
      DownloadProgressStatus.queued,
    );
    final beforeCancel = publications;
    final cancel = Stopwatch()..start();
    expect(await controller.cancelPlaylistDownloads(playlist), trackCount);
    cancel.stop();
    expect(publications - beforeCancel, 1);
    expect(container.read(downloadControllerProvider), isEmpty);
    expect(downloader.cancelledTasks, [running.taskId]);
    helper.release.complete();
    await helper.finished.future;
    await Future<void>.delayed(Duration.zero);
    expect(helper.calls, 1);
    expect(helper.active, 0);
    return {
      'queuedTracks': trackCount,
      'preparationMs': prepare.elapsedMilliseconds,
      'preparationTaskPublications': preparationTaskPublications,
      'preparationIdentityPublications': preparationIdentityPublications,
      'progressIdentityPublications': 0,
      'peakActiveTransfers': helper.maxActive,
      'cancelMs': cancel.elapsedMilliseconds,
      'cancelTaskPublications': publications - beforeCancel,
      'actuallyInterruptedTransfers': downloader.cancelledTasks.length,
      'remainingTasks': container.read(downloadControllerProvider).length,
    };
  } finally {
    taskSubscription.close();
    identitySubscription.close();
    container.dispose();
    if (!helper.release.isCompleted) helper.release.complete();
    await Future<void>.delayed(Duration.zero);
    await downloader.close();
  }
}

class _StressProgressDownloader
    implements DownloaderService, CancellableDownloaderService {
  final cancelledTasks = <String>[];
  final _progress = StreamController<DownloadProgress>.broadcast();

  @override
  Stream<DownloadProgress> get progressStream => _progress.stream;

  void emit(DownloadProgress event) => _progress.add(event);

  Future<void> close() => _progress.close();

  @override
  Future<void> cancelDownload(String taskId) async =>
      cancelledTasks.add(taskId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BlockingDownloadHelper implements LocalTrackDownloadHelper {
  final started = Completer<void>();
  final finished = Completer<void>();
  final release = Completer<void>();
  var calls = 0;
  var active = 0;
  var maxActive = 0;

  @override
  Future<LocalTrackDownloadResult> resolveForLibrary(
    TrackInfo track, {
    String? taskId,
    void Function(TrackInfo track)? onResolved,
    void Function()? onDownloadStarted,
    bool allowConcurrentDownload = false,
  }) async {
    calls++;
    active++;
    if (active > maxActive) maxActive = active;
    if (!started.isCompleted) started.complete();
    onResolved?.call(track);
    try {
      await release.future;
      return LocalTrackDownloadResult(
        track: LocalTrack(
          id: track.id,
          title: track.title,
          artist: track.artist,
          filePath: '/synthetic-queue-placeholder.flac',
          sourceId: track.id,
          addedAt: DateTime.utc(2026),
        ),
        remoteTrack: track,
        reusedExisting: false,
      );
    } finally {
      active--;
      if (!finished.isCompleted) finished.complete();
    }
  }

  @override
  void registerCancellationProbe(String taskId, bool Function() probe) {}

  @override
  void unregisterCancellationProbe(String taskId) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
