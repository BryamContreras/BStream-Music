part of 'music_providers.dart';

final localTrackDownloadHelperProvider = Provider<LocalTrackDownloadHelper>((
  ref,
) {
  return LocalTrackDownloadHelper(ref);
});

typedef ArtworkCacheFileLookup = Future<File?> Function(String source);
typedef LocalTrackThumbnailValidator =
    Future<String?> Function(Uint8List bytes);
typedef LocalTrackLegacyArtworkCleanup =
    Future<bool> Function(String directory);

final artworkCacheFileLookupProvider = Provider<ArtworkCacheFileLookup>((ref) {
  final cache = BStreamArtworkCacheManager();
  return (source) async => (await cache.getFileFromCache(source))?.file;
});

class LocalTrackDownloadResult {
  const LocalTrackDownloadResult({
    required this.track,
    required this.remoteTrack,
    required this.reusedExisting,
    this.downloadResult,
  });

  final LocalTrack track;
  final TrackInfo remoteTrack;
  final bool reusedExisting;
  final DownloadResult? downloadResult;
}

class LocalTrackDownloadHelper {
  LocalTrackDownloadHelper(
    Ref ref, {
    @visibleForTesting LocalTrackThumbnailValidator? thumbnailValidator,
    @visibleForTesting LocalTrackLegacyArtworkCleanup? legacyArtworkCleanup,
  }) : _ref = ref,
       // Keep the test injection named without exposing the stored callback.
       // ignore: prefer_initializing_formals
       _thumbnailValidator = thumbnailValidator,
       // ignore: prefer_initializing_formals
       _legacyArtworkCleanup = legacyArtworkCleanup {
    final maintenance = ref
        .read(libraryOperationCoordinatorProvider)
        .phaseStream
        .listen((phase) {
          if (phase == LibraryMaintenancePhase.committingRestore ||
              phase == LibraryMaintenancePhase.migratingDirectory) {
            _legacyThumbnailCleanupGeneration++;
            _cleanedLegacyThumbnailDirectories.clear();
            _legacyThumbnailCleanups.clear();
            _recentVerifiedArtwork.clear();
            _recentArtworkBytes = 0;
          }
        });
    ref.onDispose(() => unawaited(maintenance.cancel()));
  }

  static const _maxThumbnailBytes = 10 * 1024 * 1024;
  static const _thumbnailIdleTimeout = Duration(seconds: 10);
  static const _thumbnailTotalTimeout = Duration(seconds: 30);
  static const _thumbnailCandidateTimeout = Duration(seconds: 20);
  static const _thumbnailSaveBudget = Duration(seconds: 45);
  static const _maximumParallelDownloads = 3;
  static const _maximumValidatedThumbnailFiles = 4096;
  static const _recentArtworkBudgetBytes = 4 * 1024 * 1024;
  static const _recentArtworkMaximumEntryBytes = 1024 * 1024;
  static const _recentArtworkMaximumEntries = 32;
  static const _recentArtworkTtl = Duration(minutes: 10);

  final Ref _ref;
  final LocalTrackThumbnailValidator? _thumbnailValidator;
  final LocalTrackLegacyArtworkCleanup? _legacyArtworkCleanup;
  final Set<String> _cleanedLegacyThumbnailDirectories = {};
  final Map<String, Future<void>> _legacyThumbnailCleanups = {};
  int _legacyThumbnailCleanupGeneration = 0;
  final Map<String, (int, DateTime, DateTime)> _validatedThumbnailFiles = {};
  // Exact source URLs often repeat for every song from one album. Keep a
  // small warm cache of fully validated *encoded* bytes, not decoded frames.
  // Each library track still gets its own independently owned thumbnail.
  final Map<String, _RecentVerifiedArtwork> _recentVerifiedArtwork = {};
  final Stopwatch _recentArtworkClock = Stopwatch()..start();
  int _recentArtworkBytes = 0;
  final Map<String, Future<LocalTrackDownloadResult>> _inFlight = {};
  final Map<String, Future<LocalTrackDownloadResult>> _resolvedInFlight = {};
  final Map<String, bool Function()> _cancellationProbes = {};
  final Queue<Completer<void>> _downloadPermitWaiters = Queue();
  int _activeDownloads = 0;
  int _thumbnailWriteSequence = 0;
  Future<void> _downloadTail = Future<void>.value();
  Future<int>? _storedArtworkRepair;

  /// Restores missing or unreadable library artwork without touching audio.
  ///
  /// Repairs run sequentially so a large local library cannot create the same
  /// burst of network work as a batch media download. After two consecutive
  /// transfer failures the pass stops early, which keeps offline startup fast.
  Future<int> repairStoredArtwork(Iterable<LocalTrack> tracks) {
    final active = _storedArtworkRepair;
    if (active != null) {
      return active;
    }

    late final Future<int> repair;
    repair = _ref
        .read(libraryOperationCoordinatorProvider)
        .runWithGate(() => _repairStoredArtwork(tracks.toList(growable: false)))
        .whenComplete(() {
          if (identical(_storedArtworkRepair, repair)) {
            _storedArtworkRepair = null;
          }
        });
    _storedArtworkRepair = repair;
    return repair;
  }

  Future<int> _repairStoredArtwork(List<LocalTrack> tracks) async {
    final retainedPaths = <String>{
      for (final track in tracks)
        if (track.thumbnailPath?.trim() case final path? when path.isNotEmpty)
          p.normalize(p.absolute(path)),
    };
    _validatedThumbnailFiles.removeWhere(
      (path, _) => !retainedPaths.contains(path),
    );
    if (tracks.isEmpty) {
      return 0;
    }

    final thumbnailsDirectory = await _thumbnailsDirectory();
    var repaired = 0;
    var consecutiveFailures = 0;
    final repairBudget = Stopwatch()..start();
    for (final localTrack in tracks) {
      if (localTrack.isExternal) {
        continue;
      }

      final track = _trackInfoFromLocalTrack(localTrack);
      final sources = _acceptedThumbnailSources(track);
      final candidates = _thumbnailCandidates(sources).toList(growable: false);
      if (candidates.isEmpty) {
        continue;
      }

      final currentPath = localTrack.thumbnailPath?.trim();
      final hasStoredArtwork =
          currentPath != null &&
          currentPath.isNotEmpty &&
          await _isUsableThumbnailFile(currentPath);
      final storedSource = localTrack.thumbnailUrl?.trim();
      final storedSourceIsCurrent =
          storedSource != null &&
          storedSource.isNotEmpty &&
          sources.contains(storedSource);
      if (hasStoredArtwork && storedSourceIsCurrent) {
        consecutiveFailures = 0;
        continue;
      }

      final identityDigest = sha256
          .convert(utf8.encode(_trackIdentity(track)))
          .toString();
      final savedThumbnail = await _saveThumbnail(
        track,
        thumbnailsDirectory,
        identityDigest,
        artworkCandidates: candidates,
      );
      if (savedThumbnail == null) {
        consecutiveFailures++;
        // Fast permanent failures (for example, an old video's missing SD
        // rendition) must not prevent later cached covers from being fixed.
        // Two slow/offline failures still bound background startup work.
        if (consecutiveFailures >= 2 &&
            repairBudget.elapsed >= const Duration(seconds: 15)) {
          break;
        }
        continue;
      }

      final updated = localTrack.copyWith(
        thumbnailUrl: savedThumbnail.sourceUrl,
        thumbnailPath: savedThumbnail.path,
      );
      try {
        await _ref.read(libraryRepositoryProvider).saveLocalTrack(updated);
        await _commitSavedThumbnail(savedThumbnail);
        repaired++;
        consecutiveFailures = 0;
      } catch (_) {
        await _rollbackSavedThumbnail(savedThumbnail);
        consecutiveFailures++;
        if (consecutiveFailures >= 2) {
          break;
        }
      }
    }

    if (repaired > 0) {
      _ref.invalidate(libraryTracksProvider);
    }
    return repaired;
  }

  TrackInfo _trackInfoFromLocalTrack(LocalTrack track) {
    final sourceId = track.sourceId?.trim();
    return TrackInfo(
      id: sourceId == null || sourceId.isEmpty ? track.id : sourceId,
      title: track.title,
      artist: track.artist,
      url: track.sourceUrl ?? '',
      thumbnailUrl: track.thumbnailUrl,
      catalogThumbnailUrl: track.catalogThumbnailUrl,
      duration: track.duration,
      album: track.album,
      albumBrowseId: track.albumBrowseId,
      releaseYear: track.releaseYear,
      artists: track.artists,
      artistBrowseIds: track.artistBrowseIds,
      metadataSource: track.metadataSource,
    );
  }

  Future<LocalTrackDownloadResult> resolveForLibrary(
    TrackInfo track, {
    String? taskId,
    void Function(TrackInfo track)? onResolved,
    void Function()? onDownloadStarted,
    bool allowConcurrentDownload = false,
  }) {
    final isCancelled = taskId == null ? null : _cancellationProbes[taskId];
    return _ref
        .read(libraryOperationCoordinatorProvider)
        .runWithGate(
          () => _resolveForLibraryGated(
            track,
            taskId: taskId,
            onResolved: onResolved,
            onDownloadStarted: onDownloadStarted,
            isCancelled: isCancelled,
            allowConcurrentDownload: allowConcurrentDownload,
          ),
        );
  }

  void registerCancellationProbe(String taskId, bool Function() probe) {
    _cancellationProbes[taskId] = probe;
  }

  void unregisterCancellationProbe(String taskId) {
    _cancellationProbes.remove(taskId);
  }

  Future<LocalTrackDownloadResult> _resolveForLibraryGated(
    TrackInfo track, {
    required String? taskId,
    required void Function(TrackInfo track)? onResolved,
    required void Function()? onDownloadStarted,
    required bool Function()? isCancelled,
    required bool allowConcurrentDownload,
  }) async {
    _throwIfDownloadCancelled(isCancelled);
    final identity = _trackIdentity(track);
    final active = _inFlight[identity];
    if (active != null) {
      final result = await active;
      _throwIfDownloadCancelled(isCancelled);
      onResolved?.call(result.remoteTrack);
      return _asCoalescedReuse(result);
    }

    late final Future<LocalTrackDownloadResult> operation;
    operation = _resolveAndDownload(
      track,
      taskId: taskId,
      onResolved: onResolved,
      onDownloadStarted: onDownloadStarted,
      isCancelled: isCancelled,
      allowConcurrentDownload: allowConcurrentDownload,
    );
    _inFlight[identity] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_inFlight[identity], operation)) {
        _inFlight.remove(identity);
      }
    }
  }

  Future<LocalTrackDownloadResult> _resolveAndDownload(
    TrackInfo track, {
    required String? taskId,
    required void Function(TrackInfo track)? onResolved,
    required void Function()? onDownloadStarted,
    required bool Function()? isCancelled,
    required bool allowConcurrentDownload,
  }) async {
    _throwIfDownloadCancelled(isCancelled);
    final metadataTrack = await _resolveDownloadTrack(track);
    _throwIfDownloadCancelled(isCancelled);
    onResolved?.call(metadataTrack);

    final resolvedIdentity = _trackIdentity(metadataTrack);
    final active = _resolvedInFlight[resolvedIdentity];
    if (active != null) {
      final result = await active;
      _throwIfDownloadCancelled(isCancelled);
      return _asCoalescedReuse(result);
    }

    late final Future<LocalTrackDownloadResult> operation;
    operation = _reuseOrDownload(
      metadataTrack,
      taskId: taskId,
      onDownloadStarted: onDownloadStarted,
      isCancelled: isCancelled,
      allowConcurrentDownload: allowConcurrentDownload,
    );
    _resolvedInFlight[resolvedIdentity] = operation;
    try {
      return await operation;
    } finally {
      if (identical(_resolvedInFlight[resolvedIdentity], operation)) {
        _resolvedInFlight.remove(resolvedIdentity);
      }
    }
  }

  Future<LocalTrackDownloadResult> _reuseOrDownload(
    TrackInfo metadataTrack, {
    required String? taskId,
    required void Function()? onDownloadStarted,
    required bool Function()? isCancelled,
    required bool allowConcurrentDownload,
  }) async {
    _throwIfDownloadCancelled(isCancelled);
    final existing = await findExistingLocalTrack(metadataTrack);
    _throwIfDownloadCancelled(isCancelled);
    if (existing != null) {
      final enriched = await _enrichExistingTrack(existing, metadataTrack);
      _throwIfDownloadCancelled(isCancelled);
      await _linkCatalogDownload(metadataTrack, enriched);
      _throwIfDownloadCancelled(isCancelled);
      return LocalTrackDownloadResult(
        track: enriched,
        remoteTrack: metadataTrack,
        reusedExisting: true,
      );
    }

    Future<LocalTrackDownloadResult> download() async {
      _throwIfDownloadCancelled(isCancelled);
      // A different source may have completed while this request waited for
      // the downloader. Recheck immediately before starting the transfer.
      final matching = await _findMatchingLocalTrack(metadataTrack);
      _throwIfDownloadCancelled(isCancelled);
      if (matching != null && await _isUsableAudioFile(matching.filePath)) {
        _throwIfDownloadCancelled(isCancelled);
        await _linkCatalogDownload(metadataTrack, matching);
        _throwIfDownloadCancelled(isCancelled);
        return LocalTrackDownloadResult(
          track: matching,
          remoteTrack: metadataTrack,
          reusedExisting: true,
        );
      }

      await _deleteUnusableStaleFile(matching);
      _throwIfDownloadCancelled(isCancelled);
      onDownloadStarted?.call();
      return _downloadAndSave(
        metadataTrack,
        staleMatch: matching,
        taskId: taskId,
        isCancelled: isCancelled,
      );
    }

    Future<LocalTrackDownloadResult> limitedDownload() =>
        _withDownloadPermit(download);
    return allowConcurrentDownload
        ? limitedDownload()
        : _serializeDownload(limitedDownload);
  }

  Future<void> _linkCatalogDownload(
    TrackInfo remoteTrack,
    LocalTrack localTrack,
  ) async {
    final videoId = remoteTrack.id.trim();
    if (videoId.isEmpty) return;
    try {
      final changed = await _ref
          .read(databaseServiceProvider)
          .linkCatalogDownload(videoId: videoId, localTrackId: localTrack.id);
      if (changed > 0) {
        _ref
          ..invalidate(catalogPlaylistsProvider)
          ..invalidate(catalogPlaylistProvider);
        await _ref
            .read(playlistsControllerProvider.notifier)
            .reloadFromRepository();
        _ref
            .read(youtubeMusicPlaylistSyncControllerProvider.notifier)
            .requestAutomaticSync();
      }
    } catch (error, stackTrace) {
      // Downloaded audio remains valid. The catalog can repair this optional
      // link later from the persisted sourceId without redownloading media.
      debugPrint('Catalog download linking failed: $error\n$stackTrace');
    }
  }

  LocalTrackDownloadResult _asCoalescedReuse(LocalTrackDownloadResult result) {
    return LocalTrackDownloadResult(
      track: result.track,
      remoteTrack: result.remoteTrack,
      reusedExisting: true,
    );
  }

  Future<LocalTrackDownloadResult> _downloadAndSave(
    TrackInfo metadataTrack, {
    required LocalTrack? staleMatch,
    required String? taskId,
    required bool Function()? isCancelled,
  }) async {
    _throwIfDownloadCancelled(isCancelled);
    final audioDirectory = await _audioDirectory();
    final thumbnailsDirectory = await _thumbnailsDirectory();
    _throwIfDownloadCancelled(isCancelled);
    await _removeMisplacedThumbnailFiles(audioDirectory);
    _throwIfDownloadCancelled(isCancelled);
    final identityDigest = sha256
        .convert(utf8.encode(_trackIdentity(metadataTrack)))
        .toString();
    final options = DownloadOptions(
      outputDirectory: audioDirectory,
      fileName: _identityFileName(metadataTrack, identityDigest),
      track: metadataTrack,
      taskId: taskId,
    );

    final result = await _ref
        .read(downloadAudioProvider)
        .call(metadataTrack.url, options);
    if (_isDownloadCancelled(isCancelled)) {
      await _deleteFileBestEffort(result.filePath);
      _throwIfDownloadCancelled(isCancelled);
    }
    if (!await _isExpectedDownloadedFile(
      result.filePath,
      audioDirectory: audioDirectory,
      identityDigest: identityDigest,
    )) {
      throw const DownloaderException(
        'La descarga finalizó sin un archivo de audio válido.',
        code: 'invalid_download_file',
      );
    }
    _SavedThumbnail? savedThumbnail;
    LocalTrack? persistedTrack;
    var completedResult = result;
    try {
      savedThumbnail = await _saveThumbnail(
        metadataTrack,
        thumbnailsDirectory,
        identityDigest,
        isCancelled: isCancelled,
      );
      _throwIfDownloadCancelled(isCancelled);

      // Embed only after the artwork has been saved and before publishing the
      // library row. Playback must not open a file while tags are being written.
      try {
        final metadataResult = await _ref
            .read(downloadAudioMetadataServiceProvider)
            .embed(
              filePath: result.filePath,
              title: metadataTrack.title,
              artist: metadataTrack.artist,
              album: metadataTrack.album,
              artworkPath: savedThumbnail?.path ?? staleMatch?.thumbnailPath,
            );
        if (metadataResult == AudioMetadataWriteResult.written) {
          completedResult = DownloadResult(
            id: result.id,
            sourceUrl: result.sourceUrl,
            filePath: result.filePath,
            fileName: result.fileName,
            mediaType: result.mediaType,
            completedAt: result.completedAt,
            bytes: await File(result.filePath).length(),
            audioFormat: result.audioFormat,
          );
        }
      } catch (error, stackTrace) {
        // Tagging is optional. Its service preserves the original audio when
        // unsupported or unsuccessful, so the usable download can still finish.
        debugPrint(
          'Downloaded audio metadata could not be embedded: '
          '$error\n$stackTrace',
        );
      }
      _throwIfDownloadCancelled(isCancelled);

      final localTrack = LocalTrack(
        id: staleMatch?.id ?? 'remote-${identityDigest.substring(0, 24)}',
        title: metadataTrack.title,
        artist: metadataTrack.artist,
        filePath: result.filePath,
        addedAt: staleMatch?.addedAt ?? result.completedAt,
        sourceUrl: metadataTrack.url,
        thumbnailUrl: savedThumbnail?.sourceUrl ?? metadataTrack.thumbnailUrl,
        catalogThumbnailUrl: metadataTrack.catalogThumbnailUrl,
        thumbnailPath: savedThumbnail?.path ?? staleMatch?.thumbnailPath,
        duration: metadataTrack.duration,
        album: metadataTrack.album,
        albumBrowseId: metadataTrack.albumBrowseId ?? staleMatch?.albumBrowseId,
        releaseYear: metadataTrack.releaseYear ?? staleMatch?.releaseYear,
        artists: _artistsForPersistence(metadataTrack),
        artistBrowseIds: metadataTrack.artistBrowseIds,
        metadataSource: metadataTrack.metadataSource,
        sourceId: metadataTrack.id.trim().isEmpty ? null : metadataTrack.id,
        lastPlayedAt: staleMatch?.lastPlayedAt,
        lastPlayedPlaylistId: staleMatch?.lastPlayedPlaylistId,
        audioFormat: result.audioFormat,
      );

      await _ref.read(libraryRepositoryProvider).saveLocalTrack(localTrack);
      persistedTrack = localTrack;
      _throwIfDownloadCancelled(isCancelled);
      await _linkCatalogDownload(metadataTrack, localTrack);
      _throwIfDownloadCancelled(isCancelled);
      await _commitSavedThumbnail(savedThumbnail);
      _ref.invalidate(libraryTracksProvider);

      return LocalTrackDownloadResult(
        track: localTrack,
        remoteTrack: metadataTrack,
        reusedExisting: false,
        downloadResult: completedResult,
      );
    } catch (_) {
      // The media file is not useful unless its library row was persisted.
      // Remove only artifacts produced by this attempt; a stale row's prior
      // thumbnail remains intact when it was overwritten in place.
      await _deleteFileBestEffort(result.filePath);
      await _rollbackSavedThumbnail(savedThumbnail);
      if (persistedTrack != null) {
        await _rollbackCancelledLibraryTrack(
          persistedTrack,
          staleMatch: staleMatch,
        );
      }
      rethrow;
    }
  }

  bool _isDownloadCancelled(bool Function()? isCancelled) {
    if (isCancelled == null) return false;
    try {
      return isCancelled();
    } catch (_) {
      return true;
    }
  }

  void _throwIfDownloadCancelled(bool Function()? isCancelled) {
    if (_isDownloadCancelled(isCancelled)) {
      throw const DownloaderException(
        'Descarga cancelada.',
        code: 'download_cancelled',
      );
    }
  }

  Future<void> _rollbackCancelledLibraryTrack(
    LocalTrack persistedTrack, {
    required LocalTrack? staleMatch,
  }) async {
    try {
      final repository = _ref.read(libraryRepositoryProvider);
      if (staleMatch == null) {
        await repository.deleteLocalTrack(persistedTrack.id);
      } else {
        await repository.saveLocalTrack(staleMatch);
      }
      _ref
        ..invalidate(libraryTracksProvider)
        ..invalidate(catalogPlaylistsProvider)
        ..invalidate(catalogPlaylistProvider);
      await _ref
          .read(playlistsControllerProvider.notifier)
          .reloadFromRepository();
    } catch (error, stackTrace) {
      debugPrint(
        'Cancelled download library rollback failed: $error\n$stackTrace',
      );
    }
  }

  Future<LocalTrack?> findExistingLocalTrack(TrackInfo track) async {
    final tracks = await _downloadCandidates(track);
    for (final localTrack in tracks) {
      if (_matchesTrackIdentity(localTrack, track) &&
          await _isUsableAudioFile(localTrack.filePath)) {
        return localTrack;
      }
    }
    return null;
  }

  Future<LocalTrack?> _findMatchingLocalTrack(TrackInfo track) async {
    final tracks = await _downloadCandidates(track);
    for (final localTrack in tracks) {
      if (_matchesTrackIdentity(localTrack, track)) {
        return localTrack;
      }
    }
    return null;
  }

  Future<List<LocalTrack>> _downloadCandidates(TrackInfo track) {
    final repository = _ref.read(libraryRepositoryProvider);
    final source = _canonicalSource(track.url);
    final match = source == null
        ? null
        : RegExp(r'^youtube:([A-Za-z0-9_-]{11})$').firstMatch(source);
    if (match != null && repository is YouTubeDownloadCandidateLookup) {
      return (repository as YouTubeDownloadCandidateLookup)
          .getYouTubeDownloadCandidates(match.group(1)!);
    }
    return repository.getLocalTracks();
  }

  Future<String> _audioDirectory() async {
    final settings = await _ref.read(settingsControllerProvider.future);
    return p.join(settings.downloadDirectory, 'audio');
  }

  Future<String> _thumbnailsDirectory() async {
    final settings = await _ref.read(settingsControllerProvider.future);
    return p.join(settings.downloadDirectory, 'thumbnails');
  }

  Future<TrackInfo> _resolveDownloadTrack(TrackInfo track) async {
    if (!_needsMetadataFallback(track)) {
      return track;
    }

    try {
      // Metadata enrichment comes from the InnerTube downloader. The audio
      // stream resolver remains reserved for playback transport data.
      final resolved = await _ref.read(getTrackInfoProvider).call(track.url);
      return _mergeTrackInfo(track, resolved);
    } catch (_) {
      // Metadata enrichment is best effort. The downloader still gets a
      // chance to fetch the media when InnerTube supplied a valid identity.
      if (track.url.trim().isNotEmpty &&
          _isMeaningfulTitle(track.title) &&
          _isMeaningfulArtist(track.artist)) {
        return track;
      }
      rethrow;
    }
  }

  bool _needsMetadataFallback(TrackInfo track) {
    return !_isMeaningfulTitle(track.title) ||
        !_isMeaningfulArtist(track.artist) ||
        track.artists.where(_isMeaningfulArtist).isEmpty ||
        track.album?.trim().isEmpty != false ||
        track.duration == null ||
        track.duration! <= Duration.zero ||
        track.thumbnailUrl?.trim().isEmpty != false;
  }

  bool _isMeaningfulTitle(String value) {
    final normalized = value.trim().toLowerCase();
    return normalized.isNotEmpty &&
        !const {'sin titulo', 'sin título', 'untitled'}.contains(normalized);
  }

  bool _isMeaningfulArtist(String value) {
    final normalized = value.trim().toLowerCase();
    return normalized.isNotEmpty &&
        !const {
          'desconocido',
          'unknown',
          'unknown artist',
          'sin artista',
        }.contains(normalized);
  }

  List<String> _artistsForPersistence(TrackInfo track) {
    final artists = track.artists
        .map((artist) => artist.trim())
        .where(_isMeaningfulArtist)
        .toSet()
        .toList(growable: false);
    if (artists.isNotEmpty) {
      return artists;
    }
    return _isMeaningfulArtist(track.artist) ? [track.artist.trim()] : const [];
  }

  Future<LocalTrack> _enrichExistingTrack(
    LocalTrack existing,
    TrackInfo metadata,
  ) async {
    final incomingIsCanonical =
        metadata.metadataSource == TrackMetadataSource.youtubeMusic;
    final existingArtists = existing.artists
        .where(_isMeaningfulArtist)
        .toList(growable: false);
    final incomingArtists = _artistsForPersistence(metadata);
    final nextArtists = incomingIsCanonical && incomingArtists.isNotEmpty
        ? incomingArtists
        : existingArtists.isNotEmpty
        ? existingArtists
        : incomingArtists;
    final nextArtistBrowseIds =
        incomingIsCanonical && metadata.artistBrowseIds.isNotEmpty
        ? metadata.artistBrowseIds
        : existing.artistBrowseIds.isNotEmpty
        ? existing.artistBrowseIds
        : metadata.artistBrowseIds;
    final nextAlbum = incomingIsCanonical
        ? _preferredMetadataText(metadata.album, existing.album)
        : _preferredMetadataText(existing.album, metadata.album);
    final nextCatalogThumbnail = _preferredMetadataText(
      metadata.catalogThumbnailUrl,
      existing.catalogThumbnailUrl,
    );

    final currentThumbnailPath = existing.thumbnailPath?.trim();
    final hasUsableThumbnail =
        currentThumbnailPath != null &&
        currentThumbnailPath.isNotEmpty &&
        await _isUsableThumbnailFile(currentThumbnailPath);
    final incomingThumbnail = metadata.thumbnailUrl?.trim();
    final shouldRefreshThumbnail =
        !hasUsableThumbnail ||
        (incomingIsCanonical &&
            incomingThumbnail != null &&
            incomingThumbnail.isNotEmpty &&
            incomingThumbnail != existing.thumbnailUrl?.trim());
    _SavedThumbnail? savedThumbnail;
    if (shouldRefreshThumbnail) {
      final identityDigest = sha256
          .convert(utf8.encode(_trackIdentity(metadata)))
          .toString();
      savedThumbnail = await _saveThumbnail(
        metadata,
        await _thumbnailsDirectory(),
        identityDigest,
      );
    }

    final canonicalTitle =
        incomingIsCanonical && _isMeaningfulTitle(metadata.title)
        ? metadata.title
        : existing.title;
    final canonicalArtist = incomingIsCanonical && incomingArtists.isNotEmpty
        ? incomingArtists.join(', ')
        : existing.artist;
    final next = LocalTrack(
      id: existing.id,
      title: _isMeaningfulTitle(canonicalTitle)
          ? canonicalTitle
          : metadata.title,
      artist: _isMeaningfulArtist(canonicalArtist)
          ? canonicalArtist
          : metadata.artist,
      filePath: existing.filePath,
      addedAt: existing.addedAt,
      sourceUrl: existing.sourceUrl ?? metadata.url,
      thumbnailUrl:
          savedThumbnail?.sourceUrl ??
          (incomingIsCanonical
              ? _preferredMetadataText(
                  metadata.thumbnailUrl,
                  existing.thumbnailUrl,
                )
              : _preferredMetadataText(
                  existing.thumbnailUrl,
                  metadata.thumbnailUrl,
                )),
      catalogThumbnailUrl: nextCatalogThumbnail,
      thumbnailPath:
          savedThumbnail?.path ??
          (hasUsableThumbnail ? existing.thumbnailPath : null),
      duration: incomingIsCanonical
          ? metadata.duration ?? existing.duration
          : existing.duration ?? metadata.duration,
      album: nextAlbum,
      albumBrowseId: incomingIsCanonical
          ? metadata.albumBrowseId ?? existing.albumBrowseId
          : existing.albumBrowseId ?? metadata.albumBrowseId,
      releaseYear: incomingIsCanonical
          ? metadata.releaseYear ?? existing.releaseYear
          : existing.releaseYear ?? metadata.releaseYear,
      artists: nextArtists,
      artistBrowseIds: nextArtistBrowseIds,
      metadataSource: incomingIsCanonical
          ? TrackMetadataSource.youtubeMusic
          : existing.metadataSource,
      sourceId: incomingIsCanonical
          ? (metadata.id.trim().isEmpty ? existing.sourceId : metadata.id)
          : existing.sourceId ??
                (metadata.id.trim().isEmpty ? null : metadata.id),
      lastPlayedAt: existing.lastPlayedAt,
      lastPlayedPlaylistId: existing.lastPlayedPlaylistId,
      isExternal: existing.isExternal,
      audioFormat: existing.audioFormat,
    );
    if (_hasSameStoredMetadata(existing, next)) {
      await _commitSavedThumbnail(savedThumbnail);
      return existing;
    }
    try {
      await _ref.read(libraryRepositoryProvider).saveLocalTrack(next);
      await _commitSavedThumbnail(savedThumbnail);
      _ref.invalidate(libraryTracksProvider);
      return next;
    } catch (_) {
      await _rollbackSavedThumbnail(savedThumbnail);
      rethrow;
    }
  }

  String? _preferredMetadataText(String? preferred, String? fallback) {
    final normalized = preferred?.trim();
    if (normalized != null && normalized.isNotEmpty) {
      return preferred;
    }
    final fallbackNormalized = fallback?.trim();
    return fallbackNormalized == null || fallbackNormalized.isEmpty
        ? null
        : fallback;
  }

  bool _hasSameStoredMetadata(LocalTrack left, LocalTrack right) {
    return left.title == right.title &&
        left.artist == right.artist &&
        left.filePath == right.filePath &&
        left.sourceUrl == right.sourceUrl &&
        left.thumbnailUrl == right.thumbnailUrl &&
        left.catalogThumbnailUrl == right.catalogThumbnailUrl &&
        left.thumbnailPath == right.thumbnailPath &&
        left.duration == right.duration &&
        left.album == right.album &&
        left.albumBrowseId == right.albumBrowseId &&
        left.releaseYear == right.releaseYear &&
        _sameStrings(left.artists, right.artists) &&
        _sameNullableStrings(left.artistBrowseIds, right.artistBrowseIds) &&
        left.metadataSource == right.metadataSource &&
        left.sourceId == right.sourceId;
  }

  bool _sameStrings(List<String> left, List<String> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) {
        return false;
      }
    }
    return true;
  }

  bool _sameNullableStrings(List<String?> left, List<String?> right) {
    if (left.length != right.length) {
      return false;
    }
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) {
        return false;
      }
    }
    return true;
  }

  bool _matchesTrackIdentity(LocalTrack localTrack, TrackInfo remoteTrack) {
    final localSource = _canonicalSource(localTrack.sourceUrl);
    final remoteSource = _canonicalSource(remoteTrack.url);
    if (localSource != null && remoteSource != null) {
      // A strong but different source wins over coincidental metadata. This
      // keeps live/remix/karaoke versions from being treated as one download.
      return localSource == remoteSource;
    }

    final localTitle = _normalizeMatchText(localTrack.title);
    final remoteTitle = _normalizeMatchText(remoteTrack.title);
    if (localTitle.isEmpty || remoteTitle.isEmpty) {
      return false;
    }

    final localArtist = _normalizeMatchText(localTrack.artist);
    final remoteArtist = _normalizeMatchText(remoteTrack.artist);
    if (localTitle != remoteTitle ||
        localArtist.isEmpty ||
        remoteArtist.isEmpty ||
        localArtist != remoteArtist) {
      return false;
    }

    final localDuration = localTrack.duration;
    final remoteDuration = remoteTrack.duration;
    return localDuration == null ||
        remoteDuration == null ||
        (localDuration - remoteDuration).abs() <= const Duration(seconds: 3);
  }

  Future<bool> _isUsableAudioFile(String path) async {
    return _isUsableFile(path);
  }

  Future<bool> _isUsableFile(String path) async {
    try {
      final file = File(path);
      return await file.exists() && await file.length() > 0;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isUsableThumbnailFile(String path) async {
    final key = p.normalize(p.absolute(path));
    try {
      final file = File(path);
      final before = await file.stat();
      if (before.type != FileSystemEntityType.file ||
          before.size <= 0 ||
          before.size > _maxThumbnailBytes) {
        _validatedThumbnailFiles.remove(key);
        return false;
      }
      final fingerprint = (before.size, before.modified, before.changed);
      if (_validatedThumbnailFiles.remove(key) == fingerprint) {
        _validatedThumbnailFiles[key] = fingerprint;
        return true;
      }
      if (await _thumbnailExtension(await file.readAsBytes()) == null) {
        return false;
      }
      // A file can be replaced during an asynchronous decode. Only remember
      // validation when it still describes the same complete source bytes.
      final after = await file.stat();
      if (after.type != FileSystemEntityType.file ||
          (after.size, after.modified, after.changed) != fingerprint) {
        return false;
      }
      _validatedThumbnailFiles[key] = fingerprint;
      while (_validatedThumbnailFiles.length >
          _maximumValidatedThumbnailFiles) {
        _validatedThumbnailFiles.remove(_validatedThumbnailFiles.keys.first);
      }
      return true;
    } catch (_) {
      _validatedThumbnailFiles.remove(key);
      return false;
    }
  }

  Future<void> _deleteUnusableStaleFile(LocalTrack? track) async {
    if (track == null || await _isUsableAudioFile(track.filePath)) {
      return;
    }
    try {
      final file = File(track.filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Validation after the resumable transfer remains authoritative if a
      // locked stale file cannot be removed before the retry.
    }
  }

  Future<bool> _isExpectedDownloadedFile(
    String path, {
    required String audioDirectory,
    required String identityDigest,
  }) async {
    final file = File(path);
    final expectedDirectory = p.normalize(p.absolute(audioDirectory));
    final actualDirectory = p.normalize(p.absolute(file.parent.path));
    final sameDirectory = AppPlatform.isWindows
        ? expectedDirectory.toLowerCase() == actualDirectory.toLowerCase()
        : expectedDirectory == actualDirectory;
    // A filesystem-safe download name may change the surrounding brackets,
    // but it preserves the hexadecimal digest itself.
    final expectedToken = identityDigest.substring(0, 12);
    final valid =
        sameDirectory &&
        p.basenameWithoutExtension(path).contains(expectedToken) &&
        await _isUsableAudioFile(path);
    if (valid) {
      return true;
    }

    if (sameDirectory &&
        p.basenameWithoutExtension(path).contains(expectedToken)) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // The validation failure is reported below; cleanup is best effort.
      }
    }
    return false;
  }

  Future<T> _serializeDownload<T>(Future<T> Function() operation) async {
    final previous = _downloadTail;
    final gate = Completer<void>();
    _downloadTail = gate.future;
    await previous;
    try {
      return await operation();
    } finally {
      gate.complete();
    }
  }

  Future<T> _withDownloadPermit<T>(Future<T> Function() operation) async {
    if (_activeDownloads >= _maximumParallelDownloads) {
      final waiter = Completer<void>();
      _downloadPermitWaiters.addLast(waiter);
      await waiter.future;
    } else {
      _activeDownloads++;
    }
    try {
      return await operation();
    } finally {
      if (_downloadPermitWaiters.isNotEmpty) {
        _downloadPermitWaiters.removeFirst().complete();
      } else {
        _activeDownloads--;
      }
    }
  }

  String _trackIdentity(TrackInfo track) {
    final source = _canonicalSource(track.url);
    if (source != null) {
      return 'source:$source';
    }
    final extractor = track.extractor?.trim().toLowerCase();
    final id = track.id.trim();
    if (extractor != null && extractor.isNotEmpty && id.isNotEmpty) {
      return 'extractor:$extractor:$id';
    }
    final seconds = track.duration?.inSeconds ?? -1;
    return 'metadata:${_normalizeMatchText(track.artist)}|'
        '${_normalizeMatchText(track.title)}|$seconds';
  }

  String _identityFileName(
    TrackInfo track,
    String identityDigest, {
    int digestLength = 12,
  }) {
    final suffix = ' [${identityDigest.substring(0, digestLength)}]';
    final label = safeFileName('${track.artist} - ${track.title}');
    final maximumLabelLength = 140 - suffix.length;
    final prefix = label.length <= maximumLabelLength
        ? label
        : label.substring(0, maximumLabelLength).trimRight();
    return '$prefix$suffix';
  }

  String? _canonicalSource(String? source) {
    final normalized = source?.trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }

    final uri = Uri.tryParse(normalized);
    if (uri == null) {
      return normalized.toLowerCase();
    }

    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
      return 'youtube:${uri.pathSegments.first}';
    }
    if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
      final videoId = uri.queryParameters['v'];
      if (videoId != null && videoId.isNotEmpty) {
        return 'youtube:$videoId';
      }
      if (uri.pathSegments.length >= 2 &&
          const {
            'shorts',
            'embed',
            'live',
            'v',
          }.contains(uri.pathSegments.first)) {
        return 'youtube:${uri.pathSegments[1]}';
      }
    }

    if (!uri.hasScheme || uri.host.isEmpty) {
      return normalized;
    }

    final normalizedUri = uri.replace(
      scheme: uri.scheme.toLowerCase(),
      host: host,
      fragment: '',
    );
    return normalizedUri.toString();
  }

  String _normalizeMatchText(String value) {
    final folded = value.toLowerCase().split('').map((char) {
      return switch (char) {
        '\u00e1' || '\u00e0' || '\u00e4' || '\u00e2' || '\u00e3' => 'a',
        '\u00e9' || '\u00e8' || '\u00eb' || '\u00ea' => 'e',
        '\u00ed' || '\u00ec' || '\u00ef' || '\u00ee' => 'i',
        '\u00f3' || '\u00f2' || '\u00f6' || '\u00f4' || '\u00f5' => 'o',
        '\u00fa' || '\u00f9' || '\u00fc' || '\u00fb' => 'u',
        '\u00f1' => 'n',
        _ => char,
      };
    }).join();
    return folded
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<void> _removeMisplacedThumbnailFiles(String audioDirectory) {
    final absolutePath = p.normalize(p.absolute(audioDirectory));
    final key = AppPlatform.isWindows
        ? absolutePath.toLowerCase()
        : absolutePath;
    if (_cleanedLegacyThumbnailDirectories.contains(key)) {
      return Future.value();
    }
    final active = _legacyThumbnailCleanups[key];
    if (active != null) return active;

    final generation = _legacyThumbnailCleanupGeneration;
    late final Future<void> cleanup;
    cleanup =
        (_legacyArtworkCleanup ?? _cleanMisplacedThumbnailFiles)(audioDirectory)
            .then((complete) {
              if (complete && generation == _legacyThumbnailCleanupGeneration) {
                _cleanedLegacyThumbnailDirectories.add(key);
              }
            })
            .whenComplete(() {
              if (identical(_legacyThumbnailCleanups[key], cleanup)) {
                _legacyThumbnailCleanups.remove(key);
              }
            });
    _legacyThumbnailCleanups[key] = cleanup;
    return cleanup;
  }

  Future<bool> _cleanMisplacedThumbnailFiles(String audioDirectory) async {
    final directory = Directory(audioDirectory);
    if (!await directory.exists()) {
      // The downloader creates this directory later. Inspect it on the next
      // request instead of remembering a cleanup that never ran.
      return false;
    }

    final files = await directory
        .list()
        .where((entity) => entity is File)
        .cast<File>()
        .toList();
    var complete = true;
    for (final file in files) {
      final extension = p.extension(file.path).toLowerCase();
      if (const {'.jpg', '.jpeg', '.png', '.webp'}.contains(extension)) {
        try {
          await file.delete();
        } catch (_) {
          // Best effort cleanup for files left by older Android commands.
          complete = false;
        }
      }
    }
    return complete;
  }

  Future<_SavedThumbnail?> _saveThumbnail(
    TrackInfo track,
    String directoryPath,
    String identityDigest, {
    bool Function()? isCancelled,
    List<Uri>? artworkCandidates,
  }) async {
    _throwIfDownloadCancelled(isCancelled);
    final candidates =
        artworkCandidates ??
        _thumbnailCandidates(
          _acceptedThumbnailSources(track),
        ).toList(growable: false);
    if (candidates.isEmpty) {
      return null;
    }

    final directory = Directory(directoryPath);
    await directory.create(recursive: true);
    final cached = await _saveCachedThumbnail(
      candidates,
      track,
      directory,
      identityDigest,
      isCancelled: isCancelled,
    );
    if (cached != null) {
      return cached;
    }

    final saveBudget = Stopwatch()..start();
    try {
      for (final uri in candidates) {
        if (saveBudget.elapsed >= _thumbnailSaveBudget) {
          break;
        }
        _throwIfDownloadCancelled(isCancelled);
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 12);
        final cancellationTimer = isCancelled == null
            ? null
            : Timer.periodic(const Duration(milliseconds: 50), (_) {
                if (_isDownloadCancelled(isCancelled)) {
                  client.close(force: true);
                }
              });
        try {
          final saved =
              await _downloadThumbnail(
                client,
                uri,
                track,
                directory,
                identityDigest,
              ).timeout(
                _thumbnailCandidateTimeout,
                onTimeout: () {
                  client.close(force: true);
                  throw TimeoutException(
                    'Artwork candidate exceeded its bounded download time.',
                    _thumbnailCandidateTimeout,
                  );
                },
              );
          _throwIfDownloadCancelled(isCancelled);
          if (saved != null) {
            return _SavedThumbnail(
              path: saved.path,
              sourceUrl: uri.toString(),
              createdNewFile: saved.createdNewFile,
              replacedBytes: saved.replacedBytes,
            );
          }
        } catch (_) {
          _throwIfDownloadCancelled(isCancelled);
          // A timeout or TLS failure for one candidate must not prevent the
          // lower-resolution or catalog artwork fallbacks from being tried.
        } finally {
          cancellationTimer?.cancel();
          client.close(force: true);
        }
      }
      return null;
    } catch (_) {
      _throwIfDownloadCancelled(isCancelled);
      return null;
    }
  }

  Future<({String path, bool createdNewFile, Uint8List? replacedBytes})?>
  _downloadThumbnail(
    HttpClient client,
    Uri uri,
    TrackInfo track,
    Directory directory,
    String identityDigest,
  ) async {
    final request = await client.getUrl(uri).timeout(_thumbnailIdleTimeout);
    request.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
    );
    request.headers.set(
      HttpHeaders.acceptHeader,
      'image/webp,image/png,image/jpeg,*/*;q=0.5',
    );
    final response = await request.close().timeout(_thumbnailIdleTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>().timeout(_thumbnailIdleTimeout);
      return null;
    }

    final bytes = await collectBoundedByteStream(
      response,
      maximumBytes: _maxThumbnailBytes,
      declaredLength: response.contentLength < 0
          ? null
          : response.contentLength,
      idleTimeout: _thumbnailIdleTimeout,
      totalTimeout: _thumbnailTotalTimeout,
    );
    final extension = await _thumbnailExtension(bytes);
    if (bytes.isEmpty || extension == null) {
      return null;
    }

    _rememberRecentArtwork(uri.toString(), bytes, extension);

    return _storeThumbnailBytes(
      bytes,
      extension,
      track,
      directory,
      identityDigest,
    );
  }

  Future<_SavedThumbnail?> _saveCachedThumbnail(
    List<Uri> candidates,
    TrackInfo track,
    Directory directory,
    String identityDigest, {
    required bool Function()? isCancelled,
  }) async {
    final findCachedFile = _ref.read(artworkCacheFileLookupProvider);
    for (final uri in candidates) {
      _throwIfDownloadCancelled(isCancelled);
      if (!isNetworkImageSource(uri.toString())) {
        continue;
      }
      try {
        final source = uri.toString();
        final recent = _recentArtworkFor(source);
        final Uint8List bytes;
        final String extension;
        if (recent != null) {
          bytes = recent.bytes;
          extension = recent.extension;
        } else {
          final cachedFile = await findCachedFile(source);
          if (cachedFile == null) continue;
          final length = await cachedFile.length();
          if (length <= 0 || length > _maxThumbnailBytes) continue;
          bytes = await cachedFile.readAsBytes();
          final validatedExtension = await _thumbnailExtension(bytes);
          if (validatedExtension == null) continue;
          extension = validatedExtension;
          _rememberRecentArtwork(source, bytes, extension);
        }
        _throwIfDownloadCancelled(isCancelled);
        final saved = await _storeThumbnailBytes(
          bytes,
          extension,
          track,
          directory,
          identityDigest,
        );
        return _SavedThumbnail(
          path: saved.path,
          sourceUrl: uri.toString(),
          createdNewFile: saved.createdNewFile,
          replacedBytes: saved.replacedBytes,
        );
      } catch (_) {
        _throwIfDownloadCancelled(isCancelled);
        // Cache access is only an offline optimization. A stale entry or an
        // unavailable cache database must never prevent the normal request.
      }
    }
    return null;
  }

  _RecentVerifiedArtwork? _recentArtworkFor(String source) {
    final entry = _recentVerifiedArtwork.remove(source);
    if (entry == null) return null;
    if (_recentArtworkClock.elapsed - entry.savedAt > _recentArtworkTtl) {
      _recentArtworkBytes -= entry.bytes.length;
      return null;
    }
    _recentVerifiedArtwork[source] = entry;
    return entry;
  }

  void _rememberRecentArtwork(
    String source,
    List<int> bytes,
    String extension,
  ) {
    if (bytes.length > _recentArtworkMaximumEntryBytes || bytes.isEmpty) return;
    final previous = _recentVerifiedArtwork.remove(source);
    if (previous != null) _recentArtworkBytes -= previous.bytes.length;
    while (_recentVerifiedArtwork.isNotEmpty &&
        (_recentVerifiedArtwork.length >= _recentArtworkMaximumEntries ||
            _recentArtworkBytes + bytes.length > _recentArtworkBudgetBytes)) {
      final oldest = _recentVerifiedArtwork.remove(
        _recentVerifiedArtwork.keys.first,
      )!;
      _recentArtworkBytes -= oldest.bytes.length;
    }
    final data = Uint8List.fromList(bytes);
    _recentVerifiedArtwork[source] = _RecentVerifiedArtwork(
      data,
      extension,
      _recentArtworkClock.elapsed,
    );
    _recentArtworkBytes += data.length;
  }

  Future<({String path, bool createdNewFile, Uint8List? replacedBytes})>
  _storeThumbnailBytes(
    List<int> bytes,
    String extension,
    TrackInfo track,
    Directory directory,
    String identityDigest,
  ) async {
    final baseName = _identityFileName(track, identityDigest, digestLength: 16);
    final file = File(p.join(directory.path, '$baseName$extension'));
    _validatedThumbnailFiles.remove(p.normalize(p.absolute(file.path)));
    final createdNewFile = !await file.exists();
    final replacedBytes = createdNewFile ? null : await file.readAsBytes();
    final partial = File(_thumbnailPartialPath(file.path, 'write'));
    await _deleteFileBestEffort(partial.path);
    try {
      await partial.writeAsBytes(bytes, flush: true);
      try {
        // POSIX replaces the destination atomically. Some Windows filesystems
        // reject replacement, in which case the bounded fallback below keeps
        // the non-atomic window as short as possible.
        final saved = await partial.rename(file.path);
        return (
          path: saved.path,
          createdNewFile: createdNewFile,
          replacedBytes: replacedBytes,
        );
      } on FileSystemException {
        if (!await file.exists()) {
          rethrow;
        }
        await file.delete();
      }
      final saved = await partial.rename(file.path);
      return (
        path: saved.path,
        createdNewFile: createdNewFile,
        replacedBytes: replacedBytes,
      );
    } catch (_) {
      if (!createdNewFile && replacedBytes != null && !await file.exists()) {
        try {
          await file.writeAsBytes(replacedBytes, flush: true);
        } catch (_) {
          // Preserve the original storage failure; rollback after a failed
          // replacement is best effort just like the database rollback.
        }
      }
      rethrow;
    } finally {
      await _deleteFileBestEffort(partial.path);
    }
  }

  Future<void> _deleteExistingThumbnailVariants(
    Directory directory,
    String baseName,
    String protectedPath,
  ) async {
    final variants = {
      for (final extension in const ['.jpg', '.jpeg', '.png', '.webp'])
        p.join(directory.path, '$baseName$extension'),
    };
    for (final path in variants) {
      if (p.equals(path, protectedPath)) {
        continue;
      }
      final file = File(path);
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {
          // Best effort cleanup; overwriting the current target still works.
        }
      }
    }
  }

  Future<void> _commitSavedThumbnail(_SavedThumbnail? thumbnail) async {
    if (thumbnail == null) {
      return;
    }
    try {
      final file = File(thumbnail.path);
      await _deleteExistingThumbnailVariants(
        file.parent,
        p.basenameWithoutExtension(file.path),
        file.path,
      );
    } catch (_) {
      // Old thumbnail variants are harmless; the committed library row and
      // its selected artwork must remain authoritative.
    }
  }

  Future<void> _rollbackSavedThumbnail(_SavedThumbnail? thumbnail) async {
    if (thumbnail == null) {
      return;
    }
    if (thumbnail.createdNewFile) {
      await _deleteFileBestEffort(thumbnail.path);
      return;
    }
    final replacedBytes = thumbnail.replacedBytes;
    if (replacedBytes == null) {
      return;
    }
    final file = File(thumbnail.path);
    final partial = File(_thumbnailPartialPath(file.path, 'rollback'));
    await _deleteFileBestEffort(partial.path);
    try {
      await partial.writeAsBytes(replacedBytes, flush: true);
      try {
        await partial.rename(file.path);
      } on FileSystemException {
        if (await file.exists()) {
          await file.delete();
        }
        await partial.rename(file.path);
      }
    } finally {
      await _deleteFileBestEffort(partial.path);
    }
  }

  Future<void> _deleteFileBestEffort(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Cleanup must not replace the persistence or transfer failure.
    }
  }

  String _thumbnailPartialPath(String destination, String operation) {
    final sequence = _thumbnailWriteSequence++;
    return '$destination.$operation-$sequence.part';
  }

  Iterable<Uri> _thumbnailCandidates(Iterable<String> sources) sync* {
    final seen = <String>{};
    for (final source in sources) {
      final uri = Uri.tryParse(source);
      if (uri != null && uri.hasScheme && seen.add(uri.toString())) {
        yield uri;
      }
    }
  }

  Set<String> _acceptedThumbnailSources(TrackInfo track) {
    final direct = track.thumbnailUrl?.trim();
    final catalog = track.catalogThumbnailUrl?.trim();
    final videoArtwork = youtubeThumbnailSourceForVideoId(
      _youtubeVideoId(track),
    );
    // The square catalog cover takes precedence, including on legacy rows
    // created before metadataSource was persisted.
    return <String>{
      ...artworkDownloadSourceCandidates(catalog),
      ...artworkDownloadSourceCandidates(direct),
      ...artworkDownloadSourceCandidates(videoArtwork),
    };
  }

  String? _youtubeVideoId(TrackInfo track) {
    final id = track.id.trim();
    if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
      return id;
    }

    final uri = Uri.tryParse(track.url);
    if (uri == null) {
      return null;
    }
    final host = uri.host.toLowerCase();
    if (host == 'youtu.be' && uri.pathSegments.isNotEmpty) {
      return uri.pathSegments.first;
    }
    if (host != 'youtube.com' && !host.endsWith('.youtube.com')) {
      return null;
    }
    final queryId = uri.queryParameters['v'];
    if (queryId != null && queryId.isNotEmpty) {
      return queryId;
    }
    if (uri.pathSegments.length >= 2 &&
        const {
          'shorts',
          'embed',
          'live',
          'v',
        }.contains(uri.pathSegments.first)) {
      return uri.pathSegments[1];
    }
    return null;
  }

  Future<String?> _thumbnailExtension(List<int> bytes) async {
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    if (_thumbnailMagicExtension(data) == null) {
      return null;
    }
    try {
      // Decode away from the UI/raster threads. Invoking a Flutter GPU codec
      // from post-frame library maintenance can race Android surface startup,
      // while the CPU decoder verifies the complete frame safely.
      return await (_thumbnailValidator?.call(data) ??
          runBackgroundTransform(
            data,
            _validatedThumbnailExtension,
            debugName: 'BStream download cover validation',
          ));
    } catch (_) {
      // A matching filename or magic prefix is insufficient: truncated image
      // data would otherwise become the permanent local-first cover.
      return null;
    }
  }
}

String? _validatedThumbnailExtension(Uint8List bytes) {
  final expectedExtension = _thumbnailMagicExtension(bytes);
  if (expectedExtension == null) {
    return null;
  }
  try {
    final decoder = image.findDecoderForData(bytes);
    final decodedExtension = switch (decoder?.format) {
      image.ImageFormat.jpg => '.jpg',
      image.ImageFormat.png => '.png',
      image.ImageFormat.webp => '.webp',
      _ => null,
    };
    if (decodedExtension != expectedExtension || decoder == null) {
      return null;
    }
    final info = decoder.startDecode(bytes);
    if (info == null ||
        info.width <= 0 ||
        info.height <= 0 ||
        info.width > 8192 ||
        info.height > 8192 ||
        info.width * info.height > 24000000) {
      return null;
    }
    return decoder.decodeFrame(0) == null ? null : decodedExtension;
  } catch (_) {
    return null;
  }
}

String? _thumbnailMagicExtension(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return '.jpg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return '.png';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return '.webp';
  }
  return null;
}

class _SavedThumbnail {
  const _SavedThumbnail({
    required this.path,
    required this.sourceUrl,
    required this.createdNewFile,
    required this.replacedBytes,
  });

  final String path;
  final String sourceUrl;
  final bool createdNewFile;
  final Uint8List? replacedBytes;
}

class _RecentVerifiedArtwork {
  const _RecentVerifiedArtwork(this.bytes, this.extension, this.savedAt);

  final Uint8List bytes;
  final String extension;
  final Duration savedAt;
}
