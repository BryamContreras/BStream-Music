part of 'music_providers.dart';

enum _LocalPlaybackAttempt { played, unavailable, cancelled }

class _InterruptedLiveQueuePlayback {
  const _InterruptedLiveQueuePlayback({
    required this.items,
    required this.index,
    required this.position,
  });

  final List<_QueueItem> items;
  final int index;
  final Duration position;
}

class _SuspendedLivePlayback {
  const _SuspendedLivePlayback({
    required this.items,
    required this.index,
    required this.snapshot,
    required this.useNativeLocalQueue,
    required this.activePlaybackIsRemote,
    required this.localSourceId,
    required this.remoteSourceId,
    required this.previousRemoteTrack,
    required this.shuffleEnabled,
    required this.repeatMode,
    required this.playedIndices,
    required this.shufflePlan,
    required this.recommendations,
  });

  final List<_QueueItem> items;
  final int index;
  final PlayerSnapshot snapshot;
  final bool useNativeLocalQueue;
  final bool activePlaybackIsRemote;
  final String? localSourceId;
  final String? remoteSourceId;
  final TrackInfo? previousRemoteTrack;
  final bool shuffleEnabled;
  final PlaybackRepeatMode repeatMode;
  final Set<int> playedIndices;
  final List<int> shufflePlan;
  final RecommendationQueueExtensionSnapshot? recommendations;
}

class PlayerController extends AsyncNotifier<PlayerSnapshot> {
  PlayerController({RemotePrefetchCoordinator? remotePrefetchCoordinator})
    : _remotePrefetch =
          remotePrefetchCoordinator ?? RemotePrefetchCoordinator();

  static const _playlistQueueSourcePrefix = 'playlist:';
  static const downloadedLibraryQueueSourceId = 'library:downloads';
  static const String liveQueueSourceId = 'tiktok-live';
  static const _remoteCacheTrackIdPrefix =
      PlaybackIdentity.remoteCacheTrackIdPrefix;
  static const _remotePrefetchDepth = 3;
  static const _recommendationQueueExtensionThreshold = 3;

  final QueueNavigationState<_QueueItem> _queueNavigation =
      QueueNavigationState<_QueueItem>(lookAheadDepth: _remotePrefetchDepth);

  List<_QueueItem> get _queue => _queueNavigation.items;
  set _queue(List<_QueueItem> value) => _queueNavigation.replaceItems(value);
  int get _queueIndex => _queueNavigation.currentIndex;
  set _queueIndex(int value) => _queueNavigation.currentIndex = value;
  bool get _shuffleEnabled => _queueNavigation.shuffleEnabled;
  set _shuffleEnabled(bool value) => _queueNavigation.shuffleEnabled = value;
  PlaybackRepeatMode get _repeatMode => _queueNavigation.repeatMode;
  set _repeatMode(PlaybackRepeatMode value) =>
      _queueNavigation.repeatMode = value;
  Set<int> get _shufflePlayedIndices => _queueNavigation.playedIndices;
  List<int> get _shufflePlan => _queueNavigation.shufflePlan;
  Object? _completionToken;
  bool get _handlingCompletion => _completionToken != null;
  int? _changingLocalTrackRequestId;
  int? _remoteSelectionPauseRequestId;
  bool _explicitlyStopped = false;
  bool _playWhenReady = false;
  bool _userPaused = false;
  bool _awaitingPlayback = false;
  bool _nativeLoadIntentObserved = false;
  bool _resumeNeedsReload = false;
  Duration? _resumePlaybackPosition;
  ({int requestId, Duration position})? _pendingLiveRestorePosition;
  Timer? _playbackRecoveryTimer;
  bool _useNativeLocalQueue = true;
  bool _activePlaybackIsRemote = false;
  String? _hybridLocalFallbackEntryId;
  String? _pendingHybridLocalFailureEntryId;
  String? _activeLocalQueueSourceId;
  String? _activeRemoteQueueSourceId;
  _SuspendedLivePlayback? _suspendedLivePlayback;
  _InterruptedLiveQueuePlayback? _interruptedLiveQueuePlayback;
  final Set<VoidCallback> _liveQueueCompletionListeners = {};
  Completer<void>? _liveQueueRestoration;

  void addLiveQueueCompletionListener(VoidCallback listener) {
    _liveQueueCompletionListeners.add(listener);
  }

  void removeLiveQueueCompletionListener(VoidCallback listener) {
    _liveQueueCompletionListeners.remove(listener);
  }

  Future<void> waitForLiveQueueRestoration() =>
      _liveQueueRestoration?.future ?? Future<void>.value();

  bool get isLiveQueueActive =>
      _activeLocalQueueSourceId == liveQueueSourceId ||
      _activeRemoteQueueSourceId == liveQueueSourceId;
  int _playRequestId = 0;
  int _seekRequestId = 0;
  final _PlaybackOptionsSyncCoordinator _playbackOptionsSync =
      _PlaybackOptionsSyncCoordinator();
  final _RemoteQueueEntryIdentityCoordinator _remoteQueueEntries =
      _RemoteQueueEntryIdentityCoordinator();
  final RemotePlaybackRetryCoordinator _remoteRetry =
      RemotePlaybackRetryCoordinator();
  int? _liveTerminalAdvanceScheduledRequestId;
  TrackInfo? _previousRemoteTrackForCache;
  PlayerSnapshot? _pendingRemoteSnapshot;
  QualifiedPlaybackHistoryTracker? _playbackHistoryTracker;
  Object? _historyMetadataKey;
  PlaybackHistoryTrack? _historyMetadata;
  LocalDatabaseShutdownRegistration? _playbackHistoryShutdownRegistration;
  bool _recommendationHistorySuspended = false;
  final RemotePrefetchCoordinator _remotePrefetch;
  final Map<String, RemotePlaybackSource> _preparedRemoteAudioSources = {};
  ({Object token, String entryId, int requestId})? _audioQualityUpgradeJob;
  String? _lastAudioQualityUpgradeKey;
  String? _audioQualityNetworkRetrySelection;
  int _audioQualityNetworkRetryCount = 0;

  Ref get _audioSourceRef => ref;

  void _publishAudioSourceSnapshot(PlayerSnapshot snapshot) {
    state = AsyncData(_decorateSnapshot(snapshot));
  }

  Future<void> _crossfadeConfigurationTail = Future<void>.value();
  Future<void> _skipSilenceConfigurationTail = Future<void>.value();
  final _CrossfadePreparationCoordinator _crossfadePreparation =
      _CrossfadePreparationCoordinator();
  Future<void>? _nextNavigationInFlight;
  DateTime? _nextNavigationStartedAt;
  static const _nextNavigationMaxWait = Duration(milliseconds: 900);
  int _queueNavigationGeneration = 0;
  final RecommendationQueueExtensionCoordinator _recommendationExtension =
      RecommendationQueueExtensionCoordinator();
  bool _disposed = false;
  _PlaybackSessionCheckpoint? _sessionCheckpoint;
  PlayerSnapshot? _sessionSnapshot;
  List<_QueueItem>? _sessionQueueIdentity;
  List<PlaybackSessionEntry> _sessionEntries = const [];

  bool get _changingLocalTrack => _changingLocalTrackRequestId != null;

  @override
  Future<PlayerSnapshot> build() async {
    final service = ref.watch(playerServiceProvider);
    final startupRequestId = _playRequestId;
    final sessionStore = ref.read(playbackSessionStoreProvider);
    final checkpoint = _PlaybackSessionCheckpoint(
      store: sessionStore,
      capture: _capturePlaybackSession,
      canPersist: () => !isLiveQueueActive,
      hasQueue: () => _queue.isNotEmpty,
    );
    _sessionCheckpoint = checkpoint;
    listenSelf((previous, next) {
      final snapshot = next.asData?.value;
      if (snapshot == null) return;
      final old = _sessionSnapshot;
      _sessionSnapshot = snapshot;
      if (old?.trackId != snapshot.trackId ||
          old?.queueEntryId != snapshot.queueEntryId ||
          old?.status != snapshot.status ||
          old?.shuffleEnabled != snapshot.shuffleEnabled ||
          old?.repeatMode != snapshot.repeatMode) {
        checkpoint.schedule(immediate: true);
      } else if (old?.position != snapshot.position) {
        checkpoint.schedule();
      }
    });
    ref.onDispose(checkpoint.dispose);
    ref.read(equalizerRuntimeProvider);
    _activePlaybackIsRemote = service.currentSnapshot.isRemote;
    _playWhenReady = service.currentSnapshot.wantsToPlay;
    ref.listen<({bool enabled, Duration duration})?>(
      settingsControllerProvider.select((settings) {
        final value = settings.asData?.value;
        return value == null
            ? null
            : (
                enabled: value.crossfadeEnabled,
                duration: value.crossfadeDuration,
              );
      }),
      (previous, next) {
        if (next != null) {
          _scheduleCrossfadeConfiguration(
            enabled: next.enabled,
            duration: next.duration,
            prepareWhenEnabled:
                next.enabled && (previous == null || !previous.enabled),
          );
        }
      },
      fireImmediately: true,
    );
    ref.listen<bool?>(
      settingsControllerProvider.select(
        (settings) => settings.asData?.value.skipSilenceEnabled,
      ),
      (previous, next) {
        if (next != null && next != previous) {
          _scheduleSkipSilenceConfiguration(next);
        }
      },
      fireImmediately: true,
    );
    final initialSnapshot = _decorateSnapshot(service.currentSnapshot);
    final historySink = ref.read(playbackHistorySinkProvider);
    final historyTracker = QualifiedPlaybackHistoryTracker(
      onWrite: (write) async {
        await historySink.persist(write);
        if (!_disposed &&
            write.isInitialQualification &&
            write.event.source != PlaybackEventSource.external) {
          ref
            ..invalidate(historyProvider)
            ..invalidate(homeRecommendationsProvider);
        }
      },
    );
    final historyShutdownRegistration = ref
        .read(localDatabaseShutdownCoordinatorProvider)
        .register(historyTracker.dispose);
    final previousHistoryTracker = _playbackHistoryTracker;
    final previousHistoryShutdownRegistration =
        _playbackHistoryShutdownRegistration;
    _playbackHistoryTracker = historyTracker;
    _playbackHistoryShutdownRegistration = historyShutdownRegistration;
    if (previousHistoryTracker != null) {
      unawaited(
        previousHistoryShutdownRegistration?.dispose() ??
            previousHistoryTracker.dispose(),
      );
    }
    ref.listen<bool?>(
      settingsControllerProvider.select(
        (settings) => settings.asData?.value.recommendationHistoryEnabled,
      ),
      (previous, next) {
        if (_recommendationHistorySuspended || next != true) {
          unawaited(historyTracker.setEnabled(false));
          return;
        }
        unawaited(() async {
          await historyTracker.setEnabled(true);
          if (_disposed ||
              _recommendationHistorySuspended ||
              !identical(_playbackHistoryTracker, historyTracker)) {
            return;
          }
          final current = state.value ?? service.currentSnapshot;
          _observePlaybackHistory(_decorateSnapshot(current));
        }());
      },
      fireImmediately: true,
    );
    final activeRemoteSource =
        (initialSnapshot.isRemote ||
            initialSnapshot.trackId?.startsWith(_remoteCacheTrackIdPrefix) ==
                true)
        ? initialSnapshot.sourceUrl?.trim()
        : null;
    unawaited(
      ref
          .read(remotePlaybackCacheProvider)
          .prepareSession(
            protectedSourceUrls: [
              if (activeRemoteSource != null && activeRemoteSource.isNotEmpty)
                activeRemoteSource,
            ],
          ),
    );
    final subscription = service.snapshotStream.listen((snapshot) {
      if (_disposed) {
        return;
      }
      if (snapshot.status == PlayerStatus.paused &&
          _remoteSelectionPauseRequestId == _playRequestId) {
        // This acknowledges pausing the outgoing source for a manual skip.
        // It is not a pause of the newly selected song, even when a repeated
        // song or wrapped queue has the same identity as the outgoing source.
        return;
      }
      if (_explicitlyStopped && _queue.isEmpty) return;
      if ((_userPaused && snapshot.status == PlayerStatus.playing) ||
          (_explicitlyStopped &&
              snapshot.status != PlayerStatus.stopped &&
              snapshot.status != PlayerStatus.idle)) {
        return;
      }
      if (_resumeNeedsReload && !_playWhenReady) {
        // The selected song was paused/cancelled before its source activated.
        // Native callbacks can still describe the outgoing source; keep the
        // selected metadata until an explicit resume or a new selection.
        return;
      }
      final internalRemoteTransition =
          _isNativeRemoteQueueSnapshot(snapshot) ||
          _isCrossfadeRemoteQueueSnapshot(snapshot);
      if (!internalRemoteTransition && _isStaleRemoteSnapshot(snapshot)) {
        return;
      }
      final previousRemoteTrack = _playingRemoteTrack;
      final failedCachedRemote =
          snapshot.status == PlayerStatus.failed &&
          previousRemoteTrack != null &&
          _isCachedRemoteSnapshot(snapshot, previousRemoteTrack);
      if (failedCachedRemote &&
          _remoteRetry.invalidatedCacheIdentity ==
              _remoteTrackIdentity(previousRemoteTrack)) {
        // MediaKit may report the same failed open through both its Future
        // and error stream. The Future path is already replacing this cache
        // source with the network stream.
        return;
      }
      // A remote-to-remote handoff can briefly publish the outgoing native
      // item as stopped (or as a local/idle snapshot) before the replacement
      // source is ready.  That snapshot belongs to the previous selection;
      // allowing it through would move `_queueIndex` back and cancel the new
      // resolver, making the Next button appear to do nothing until the old
      // song completes.  Keep the pending selection authoritative until the
      // backend identifies that same queue entry/track.
      final pendingRemote = _pendingRemoteSnapshot;
      final activeRemote = _playingRemoteTrack;
      if (!internalRemoteTransition &&
          pendingRemote != null &&
          !_snapshotMatchesPending(snapshot, pendingRemote) &&
          !(activeRemote != null &&
              _isCachedRemoteSnapshot(snapshot, activeRemote))) {
        return;
      }
      final queueIndexChanged = _syncQueueIndexFromSnapshot(snapshot);
      if (snapshot.isRemote) {
        _activePlaybackIsRemote = true;
        final currentRemote = _playingRemoteTrack;
        if (currentRemote != null &&
            _snapshotBelongsToTrack(snapshot, currentRemote)) {
          _hybridLocalFallbackEntryId = null;
          _pendingHybridLocalFailureEntryId = null;
        }
      } else if (_snapshotMatchesCurrentLocal(snapshot)) {
        // Stopping/configuring the rejected local backend can emit more local
        // snapshots while its catalog stream fallback is already starting.
        // Do not hand ownership back to the stale local representation.
        if (_hybridLocalFallbackEntryId == null) {
          _activePlaybackIsRemote = false;
        }
      }
      if (queueIndexChanged && snapshot.isRemote) {
        _resetQueueNavigation();
        // ExoPlayer did not reload, but every pending resolver/cache operation
        // still belongs to the previous logical track and must become stale.
        _playRequestId++;
        _pendingRemoteSnapshot = null;
        _remoteRetry.resetLoadAndFailureState();
        _previousRemoteTrackForCache = previousRemoteTrack;
      }
      if (_maybeRecoverHybridLocalFailure(snapshot)) {
        return;
      }
      if (_isDuplicateTerminalRemoteFailureSnapshot(snapshot) ||
          _isRemoteFailureRecoveryInFlightSnapshot(snapshot)) {
        return;
      }
      final playbackWasRequested = _playWhenReady;
      _observeNativePlaybackIntent(snapshot);
      var decorated = _decorateSnapshot(snapshot);
      // A failed source can be replaced automatically. Start that recovery
      // before publishing the backend failure so a transient aborted load
      // never flashes as a terminal error while the next source is prepared.
      final recovering = _maybeRecoverRemoteFailure(
        decorated,
        failedCachedRemote: failedCachedRemote,
      );
      if (!recovering) {
        if (snapshot.status == PlayerStatus.failed) {
          _updateTerminalPlaybackIntent();
          decorated = decorated.copyWith(playWhenReady: _playWhenReady);
        }
        _observePlaybackHistory(decorated);
        state = AsyncData(decorated);
        _maybeStartAudioQualityUpgrade(decorated, snapshot);
      } else {
        _observePlaybackHistory(
          decorated.copyWith(status: PlayerStatus.loading),
        );
      }
      if (queueIndexChanged && decorated.isRemote) {
        _remotePrefetch.invalidate();
        unawaited(_warmUpcomingRemoteTracks(_playRequestId));
      } else if (queueIndexChanged) {
        _resetQueueNavigation();
        unawaited(_stageLocalCrossfade());
      }
      if (queueIndexChanged) {
        unawaited(_maybeExtendRecommendationQueue());
      }
      if (!recovering && playbackWasRequested) {
        _maybeHandleCompletion(decorated);
      }
    });
    ref.onDispose(() {
      // Every asynchronous continuation checks this generation before it can
      // publish or persist work. Invalidate it before the provider and player
      // service are torn down so late completions become harmless.
      _disposed = true;
      _playRequestId++;
      _remoteQueueEntries.invalidate();
      _playbackOptionsSync.invalidate();
      _crossfadePreparation.invalidate();
      _recommendationExtension.invalidate();
      _remotePrefetch.dispose();
      _cancelPlaybackRecoveryTimer();
      _liveQueueCompletionListeners.clear();
      _suspendedLivePlayback = null;
      _interruptedLiveQueuePlayback = null;
      final restoration = _liveQueueRestoration;
      _liveQueueRestoration = null;
      if (restoration != null && !restoration.isCompleted) {
        restoration.complete();
      }
      _changingLocalTrackRequestId = null;
      unawaited(historyShutdownRegistration.dispose());
      unawaited(subscription.cancel());
    });
    PlaybackSession? saved;
    try {
      saved = await sessionStore.read();
    } catch (error) {
      debugPrint('Playback session restoration failed: $error');
    }
    var startupSnapshot = _sessionSnapshot ?? initialSnapshot;
    final backendSnapshot = service.currentSnapshot;
    if (!_disposed &&
        startupRequestId == _playRequestId &&
        _queue.isEmpty &&
        !backendSnapshot.wantsToPlay &&
        backendSnapshot.trackId == null &&
        (backendSnapshot.title?.trim().isEmpty ?? true) &&
        startupSnapshot.trackId == null &&
        (startupSnapshot.title?.trim().isEmpty ?? true) &&
        saved != null) {
      startupSnapshot = _restorePlaybackSession(saved, startupSnapshot);
    } else if (backendSnapshot.trackId != null) {
      startupSnapshot = _decorateSnapshot(backendSnapshot);
    }
    if (!_disposed) {
      _sessionSnapshot = startupSnapshot;
      checkpoint.activate();
      if (_queue.isNotEmpty) checkpoint.schedule(immediate: true);
    }
    return startupSnapshot;
  }

  PlaybackSession? _capturePlaybackSession() {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) return null;
    if (!identical(_sessionQueueIdentity, _queue)) {
      _sessionQueueIdentity = _queue;
      _sessionEntries = List<PlaybackSessionEntry>.unmodifiable(
        _queue.map(
          (item) => PlaybackSessionEntry(
            local: item.local,
            remote: item.remote,
            logicalEntryId: item.logicalEntryId,
          ),
        ),
      );
    }
    final item = _queue[_queueIndex];
    final snapshot = _sessionSnapshot;
    final matchesSelection =
        snapshot != null &&
        ((snapshot.trackId != null &&
                (snapshot.trackId == item.id ||
                    snapshot.trackId == item.local?.id ||
                    snapshot.trackId == item.remote?.id)) ||
            (item.remote != null && snapshot.sourceUrl == item.remote!.url));
    final session = PlaybackSession(
      entries: _sessionEntries,
      currentIndex: _queueIndex,
      position: matchesSelection
          ? _resumePlaybackPosition ?? snapshot.position
          : Duration.zero,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
      playedIndices: _shufflePlayedIndices.toList(growable: false),
      shufflePlan: _shufflePlan,
      localSourceId: _activeLocalQueueSourceId,
      remoteSourceId: _activeRemoteQueueSourceId,
      activePlaybackIsRemote: _activePlaybackIsRemote,
      useNativeLocalQueue: _useNativeLocalQueue,
    );
    _sessionEntries = session.entries;
    return session;
  }

  PlayerSnapshot _restorePlaybackSession(
    PlaybackSession saved,
    PlayerSnapshot initial,
  ) {
    _remoteQueueEntries.beginGeneration();
    _queue = saved.entries
        .map((entry) {
          final local = entry.local;
          final remote = entry.remote;
          var item = local != null && remote != null
              ? _QueueItem.hybrid(
                  local: local,
                  remote: remote,
                  logicalEntryId: entry.logicalEntryId,
                )
              : local != null
              ? _QueueItem.local(local, logicalEntryId: entry.logicalEntryId)
              : _QueueItem.remote(
                  remote!,
                  logicalEntryId: entry.logicalEntryId,
                );
          if (remote != null) {
            item = item.withRemoteQueueEntryId(
              _remoteQueueEntries.newRemoteItem(remote).remoteQueueEntryId!,
            );
          }
          return item;
        })
        .toList(growable: false);
    _queueIndex = saved.currentIndex;
    _shuffleEnabled = saved.shuffleEnabled;
    _repeatMode = saved.repeatMode;
    _queueNavigation.restoreShuffleState(
      playedIndices: saved.playedIndices,
      plan: saved.shufflePlan,
    );
    _activeLocalQueueSourceId = saved.localSourceId;
    _activeRemoteQueueSourceId = saved.remoteSourceId;
    _activePlaybackIsRemote = saved.activePlaybackIsRemote;
    _useNativeLocalQueue =
        saved.useNativeLocalQueue &&
        _queue.every((entry) => entry.local != null && entry.remote == null);
    _resumeNeedsReload = true;
    _userPaused = true;
    _explicitlyStopped = false;
    _releasePlaybackIntent();
    final item = _queue[_queueIndex];
    final local = item.local;
    final remote = item.remote;
    _activePlaybackIsRemote =
        local == null || (saved.activePlaybackIsRemote && remote != null);
    final duration = _activePlaybackIsRemote
        ? remote?.duration ?? local?.duration
        : local?.duration ?? remote?.duration;
    final position = duration != null && saved.position >= duration
        ? Duration.zero
        : saved.position;
    _resumePlaybackPosition = position;
    _publishPlaybackQueue();
    return PlayerSnapshot(
      status: PlayerStatus.paused,
      playWhenReady: false,
      trackId: _activePlaybackIsRemote
          ? (remote!.id.isEmpty ? remote.url : remote.id)
          : local!.id,
      queueEntryId: _activePlaybackIsRemote ? _currentRemoteQueueEntryId : null,
      title: local?.title ?? remote!.title,
      artist: local?.artist ?? remote!.artist,
      album: local?.album ?? remote?.album,
      sourceUrl: _activePlaybackIsRemote
          ? remote!.url
          : local!.sourceUrl ?? local.filePath,
      thumbnailUrl:
          local?.thumbnailPath ?? local?.thumbnailUrl ?? remote?.thumbnailUrl,
      duration: duration,
      position: position,
      volume: initial.volume,
      isRemote: _activePlaybackIsRemote,
      isExternal: local?.isExternal ?? false,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
    );
  }

  /// Drains the latest checkpoint for lifecycle and deterministic shutdowns.
  Future<void> flushPlaybackSession() =>
      _sessionCheckpoint?.flush() ?? Future<void>.value();

  void _prepareQueueSourceTransition(String? sourceId) {
    final wasLive = isLiveQueueActive;
    final restoring = _liveQueueRestoration != null;
    if (sourceId != liveQueueSourceId && wasLive && !restoring) {
      final saved = _captureQueuePlayback();
      _interruptedLiveQueuePlayback = saved == null
          ? null
          : _InterruptedLiveQueuePlayback(
              items: saved.items,
              index: saved.index,
              position: saved.snapshot.position,
            );
    }
    _resumePlaybackPosition = null;
    _pendingLiveRestorePosition = null;
    final restoration = _liveQueueRestoration;
    if (restoration != null) {
      // An explicit selection must not wait behind an obsolete slow resolver.
      _liveQueueRestoration = null;
      if (!restoration.isCompleted) restoration.complete();
    }
    if (sourceId != liveQueueSourceId) {
      // Choosing a different queue explicitly supersedes the automatic return.
      final previousNormal = _suspendedLivePlayback;
      if (wasLive && previousNormal != null) {
        _shuffleEnabled = previousNormal.shuffleEnabled;
        _repeatMode = previousNormal.repeatMode;
      }
      _suspendedLivePlayback = null;
      return;
    }
    // An explicit LIVE selection wins over a saved cursor. Automatic re-entry
    // takes its own copy before starting this transition.
    _interruptedLiveQueuePlayback = null;
    if (!isLiveQueueActive) {
      _suspendedLivePlayback = _captureQueuePlayback(
        recommendations: _recommendationExtension.suspend(),
      );
    }
    // Requests are FIFO and finite even if the interrupted radio was shuffled
    // or repeating. Those preferences belong to the saved normal queue.
    _shuffleEnabled = false;
    _repeatMode = PlaybackRepeatMode.off;
  }

  _SuspendedLivePlayback? _captureQueuePlayback({
    RecommendationQueueExtensionSnapshot? recommendations,
  }) {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) return null;
    var snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    final native = ref.read(playerServiceProvider).currentSnapshot;
    final remote = _playingRemoteTrack;
    final nativeMatches = remote != null
        ? _snapshotBelongsToTrack(native, remote) ||
              _isCachedRemoteSnapshot(native, remote)
        : _snapshotMatchesCurrentLocal(native);
    if (nativeMatches) snapshot = snapshot.copyWith(position: native.position);
    final pending = _pendingLiveRestorePosition;
    if (pending?.requestId == _playRequestId) {
      snapshot = snapshot.copyWith(position: pending!.position);
    } else if (_resumeNeedsReload && _resumePlaybackPosition != null) {
      snapshot = snapshot.copyWith(position: _resumePlaybackPosition);
    }
    return _SuspendedLivePlayback(
      items: List<_QueueItem>.unmodifiable(_queue),
      index: _queueIndex,
      snapshot: snapshot,
      useNativeLocalQueue: _useNativeLocalQueue,
      activePlaybackIsRemote: _activePlaybackIsRemote,
      localSourceId: _activeLocalQueueSourceId,
      remoteSourceId: _activeRemoteQueueSourceId,
      previousRemoteTrack: _previousRemoteTrackForCache,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
      playedIndices: _shufflePlayedIndices,
      shufflePlan: _shufflePlan,
      recommendations: recommendations,
    );
  }

  /// Re-enters LIVE after a request is appended, retaining the interrupted
  /// request and its position. Explicit row selections use playRemote instead.
  Future<void> resumeRemoteLiveQueue(List<TrackInfo> tracks) async {
    if (tracks.isEmpty) return;
    final target = _liveQueueResumeTarget(
      tracks.map(_QueueItem.remote).toList(growable: false),
    );
    final operation = _startRemoteQueue(
      tracks[target.index],
      queue: tracks,
      initialQueueIndex: target.index,
      queueSourceId: liveQueueSourceId,
    );
    await _restoreLivePosition(operation, target.position);
  }

  Future<void> resumeLocalLiveQueue(List<LocalTrack> tracks) async {
    if (tracks.isEmpty) return;
    final target = _liveQueueResumeTarget(
      tracks.map(_QueueItem.local).toList(growable: false),
    );
    final operation = _startLocalQueue(
      tracks[target.index],
      queue: tracks,
      initialQueueIndex: target.index,
      useNativeQueue: false,
      queueSourceId: liveQueueSourceId,
    );
    await _restoreLivePosition(operation, target.position);
  }

  /// Retires a revoked request even while the normal queue is active. A later
  /// request for the same video is a fresh occurrence, with no old seek offset.
  void removeInterruptedLiveQueueItemAt(int index) {
    final saved = _interruptedLiveQueuePlayback;
    if (saved == null || index < 0 || index >= saved.items.length) return;
    final items = List<_QueueItem>.of(saved.items)..removeAt(index);
    _interruptedLiveQueuePlayback = _InterruptedLiveQueuePlayback(
      items: List<_QueueItem>.unmodifiable(items),
      index: index < saved.index ? saved.index - 1 : saved.index,
      position: index == saved.index ? Duration.zero : saved.position,
    );
  }

  ({int index, Duration position}) _liveQueueResumeTarget(
    List<_QueueItem> items,
  ) {
    final saved = _interruptedLiveQueuePlayback;
    if (saved == null) return (index: 0, position: Duration.zero);
    // Preserve the occurrence too: several viewers may request the same song.
    int matchingOccurrence(int oldIndex) {
      final item = saved.items[oldIndex];
      final ordinal = saved.items
          .take(oldIndex + 1)
          .where((entry) => _sameQueueRepresentation(entry, item))
          .length;
      var seen = 0;
      for (var i = 0; i < items.length; i++) {
        if (_sameQueueRepresentation(items[i], item) && ++seen == ordinal) {
          return i;
        }
      }
      return -1;
    }

    for (var i = saved.index; i < saved.items.length; i++) {
      final index = matchingOccurrence(i);
      if (index >= 0) {
        return (
          index: index,
          position: i == saved.index ? saved.position : Duration.zero,
        );
      }
    }
    // A removed final request yields to a new request appended in its place.
    return (
      index: math.min(saved.index, items.length - 1),
      position: Duration.zero,
    );
  }

  Future<void> _restoreLivePosition(
    Future<void> operation,
    Duration position,
  ) async {
    final requestId = _playRequestId;
    _pendingLiveRestorePosition = (requestId: requestId, position: position);
    try {
      await operation;
      if (!_disposed &&
          _isCurrentPlayRequest(requestId) &&
          isLiveQueueActive &&
          !_userPaused &&
          state.value?.status != PlayerStatus.failed &&
          position > Duration.zero) {
        await seek(position);
      }
    } finally {
      if (_pendingLiveRestorePosition?.requestId == requestId) {
        _pendingLiveRestorePosition = null;
      }
    }
  }

  Future<void> _finishLiveQueue() {
    final active = _liveQueueRestoration;
    if (active != null) return active.future;
    if (!isLiveQueueActive || _disposed) return Future<void>.value();
    final completion = Completer<void>();
    _liveQueueRestoration = completion;
    final suspended = _suspendedLivePlayback;
    _suspendedLivePlayback = null;
    _interruptedLiveQueuePlayback = null;
    final requestId = _playRequestId;
    final navigationGeneration = _queueNavigationGeneration;
    // Cleanup is synchronous. New requests may resolve while restoration is
    // loading, but TikTok waits for this barrier before publishing a new batch.
    for (final listener in _liveQueueCompletionListeners.toList()) {
      try {
        listener();
      } catch (error) {
        debugPrint(
          '[PlayerController] LIVE completion listener failed: $error',
        );
      }
    }
    unawaited(() async {
      try {
        if (_disposed ||
            !isLiveQueueActive ||
            requestId != _playRequestId ||
            navigationGeneration != _queueNavigationGeneration) {
          return;
        }
        await _restorePlaybackAfterLive(suspended);
      } catch (error, stackTrace) {
        if (!_disposed) {
          ref
              .read(playerActionFailureProvider.notifier)
              .report(
                PlayerActionFailure(
                  action: 'restore_live_queue',
                  error: error,
                  stackTrace: stackTrace,
                ),
              );
        }
        debugPrint('[PlayerController] restoring normal queue failed: $error');
      } finally {
        if (identical(_liveQueueRestoration, completion)) {
          _liveQueueRestoration = null;
        }
        if (!completion.isCompleted) completion.complete();
      }
    }());
    return completion.future;
  }

  Future<void> _restorePlaybackAfterLive(_SuspendedLivePlayback? saved) async {
    _resetQueueNavigation();
    _playRequestId++;
    _pendingRemoteSnapshot = null;
    _changingLocalTrackRequestId = null;
    _remoteRetry.resetLoadAndFailureState();
    _remotePrefetch.invalidate();
    _invalidateCrossfadePreparations();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    _remoteQueueEntries.beginGeneration();
    if (saved == null) {
      _queue = const [];
      _queueIndex = -1;
      _activeLocalQueueSourceId = null;
      _activeRemoteQueueSourceId = null;
      _clearRecommendationQueueExtension();
      _publishPlaybackQueue();
      await stop();
      if (!_disposed && _explicitlyStopped && _queue.isEmpty) {
        state = AsyncData(
          PlayerSnapshot(
            status: PlayerStatus.idle,
            playWhenReady: false,
            volume: ref.read(playerServiceProvider).currentSnapshot.volume,
          ),
        );
      }
      return;
    }

    _queue = saved.items;
    _queueIndex = saved.index;
    _useNativeLocalQueue = saved.useNativeLocalQueue;
    _activePlaybackIsRemote = saved.activePlaybackIsRemote;
    _activeLocalQueueSourceId = saved.localSourceId;
    _activeRemoteQueueSourceId = saved.remoteSourceId;
    _previousRemoteTrackForCache = saved.previousRemoteTrack;
    _shuffleEnabled = saved.shuffleEnabled;
    _repeatMode = saved.repeatMode;
    _queueNavigation.restoreShuffleState(
      playedIndices: saved.playedIndices,
      plan: saved.shufflePlan,
    );
    _recommendationExtension.restore(saved.recommendations);
    _publishPlaybackQueue();

    final operation = _playQueueItem(
      _queue[_queueIndex],
      automaticTransition: true,
    );
    final restoreRequestId = _playRequestId;
    _pendingLiveRestorePosition = (
      requestId: restoreRequestId,
      position: saved.snapshot.position,
    );
    try {
      await operation;
      if (_disposed ||
          !_isCurrentPlayRequest(restoreRequestId) ||
          _queueIndex != saved.index ||
          _queueIndex < 0 ||
          state.value?.status == PlayerStatus.failed) {
        return;
      }
      if (saved.snapshot.position > Duration.zero) {
        await seek(saved.snapshot.position);
      }
      if (!_disposed && _isCurrentPlayRequest(restoreRequestId)) {
        unawaited(_maybeExtendRecommendationQueue());
      }
    } finally {
      if (_pendingLiveRestorePosition?.requestId == restoreRequestId) {
        _pendingLiveRestorePosition = null;
      }
    }
  }

  void _preserveLiveResumePosition() {
    final pending = _pendingLiveRestorePosition;
    if (pending?.requestId == _playRequestId) {
      _resumePlaybackPosition = pending!.position;
      _pendingLiveRestorePosition = null;
    }
  }

  bool get _hasLivePlaybackContinuation =>
      isLiveQueueActive &&
      (_queueIndex + 1 < _queue.length || _suspendedLivePlayback != null);

  void _updateTerminalPlaybackIntent() {
    if (!_userPaused && !_explicitlyStopped && _hasLivePlaybackContinuation) {
      _playWhenReady = true;
      _awaitingPlayback = true;
      _watchPlaybackRecovery();
    } else {
      _releasePlaybackIntent();
    }
  }

  void _requestPlayback() {
    _cancelPlaybackRecoveryTimer();
    _userPaused = false;
    _resumeNeedsReload = false;
    _resumePlaybackPosition = null;
    _playWhenReady = true;
    _awaitingPlayback = true;
    _nativeLoadIntentObserved = false;
    _watchPlaybackRecovery();
  }

  void _cancelPlaybackRecoveryTimer() {
    _playbackRecoveryTimer?.cancel();
    _playbackRecoveryTimer = null;
  }

  void _releasePlaybackIntent() {
    _playWhenReady = false;
    _awaitingPlayback = false;
    _cancelPlaybackRecoveryTimer();
  }

  void _watchPlaybackRecovery() {
    if (_disposed || !_playWhenReady || _playbackRecoveryTimer != null) {
      return;
    }
    final timeout = ref.read(playbackRecoveryTimeoutProvider);
    if (timeout == null) return;
    _playbackRecoveryTimer = Timer(
      timeout,
      () => unawaited(_expirePlaybackRecovery()),
    );
  }

  Future<void> _expirePlaybackRecovery() async {
    _playbackRecoveryTimer = null;
    if (_disposed || !_playWhenReady) return;
    final current = state.value;
    if (current == null) return;
    // Retire all pending continuations before stopping the native source. A
    // late resolver must not revive audio or reacquire a wake lock afterwards.
    _resetQueueNavigation();
    final requestId = ++_playRequestId;
    _explicitlyStopped = true;
    _resumeNeedsReload = true;
    _resumePlaybackPosition = current.position;
    _pendingRemoteSnapshot = null;
    _changingLocalTrackRequestId = null;
    _remoteRetry.resetLoadAndFailureState();
    _remotePrefetch.invalidate();
    _releasePlaybackIntent();
    final failed = current.copyWith(
      status: PlayerStatus.failed,
      playWhenReady: false,
      errorMessage:
          'No se pudo recuperar la reproducción. Toca reproducir para reintentar.',
    );
    state = AsyncData(failed);
    debugPrint('[PlaybackContinuity] bounded recovery expired ($requestId)');
    try {
      await ref.read(playerServiceProvider).stop();
    } catch (error) {
      debugPrint(
        '[PlaybackContinuity] stopping expired recovery failed: $error',
      );
    }
    if (!_disposed && _isCurrentPlayRequest(requestId) && _explicitlyStopped) {
      state = AsyncData(failed);
    }
  }

  bool get _canContinueAfterCompletion {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) return false;
    if (isLiveQueueActive) {
      return _queueIndex + 1 < _queue.length || _suspendedLivePlayback != null;
    }
    return _repeatMode != PlaybackRepeatMode.off ||
        (_shuffleEnabled
            ? _shufflePlan.isNotEmpty ||
                  _shufflePlayedIndices.length < _queue.length
            : _queueIndex + 1 < _queue.length) ||
        _recommendationExtension.sourceId != null;
  }

  void _observeNativePlaybackIntent(PlayerSnapshot snapshot) {
    if (_userPaused || _explicitlyStopped) return;
    if (snapshot.status == PlayerStatus.playing) {
      if (snapshot.playWhenReady == false) {
        _releasePlaybackIntent();
        return;
      }
      _playWhenReady = true;
      _awaitingPlayback = false;
      _cancelPlaybackRecoveryTimer();
    } else if (snapshot.status == PlayerStatus.loading) {
      _nativeLoadIntentObserved |= snapshot.playWhenReady == true;
      if (_playWhenReady) {
        _awaitingPlayback = true;
        _watchPlaybackRecovery();
      }
    } else if (snapshot.status == PlayerStatus.paused) {
      if (snapshot.playWhenReady == true) {
        // Native ready-before-play is not a pause, even if a playing sample
        // for this source was delivered first. Honour the explicit intent.
        _nativeLoadIntentObserved = true;
        if (_playWhenReady) {
          _awaitingPlayback = true;
          _watchPlaybackRecovery();
        }
        return;
      }
      // Initial native ready/paused events during source replacement are not
      // user pauses. An explicit native intent change after loading starts is
      // an interruption; cancel controller recovery as well as native autoplay.
      final nativePause =
          _nativeLoadIntentObserved &&
          snapshot.playWhenReady == false &&
          ref.read(playerServiceProvider).currentSnapshot.playWhenReady ==
              false;
      if (!_awaitingPlayback || nativePause) {
        if (_awaitingPlayback) _cancelPendingPlaybackForPause();
        _resetQueueNavigation();
        _remotePrefetch.invalidate();
        _releasePlaybackIntent();
      }
    } else if (snapshot.status == PlayerStatus.completed) {
      if (_playWhenReady && _canContinueAfterCompletion) {
        _awaitingPlayback = true;
        _watchPlaybackRecovery();
      } else {
        _releasePlaybackIntent();
      }
    }
  }

  void _cancelPendingPlaybackForPause() {
    _resumePlaybackPosition =
        _pendingRemoteSnapshot?.position ??
        _resumePlaybackPosition ??
        state.value?.position;
    _preserveLiveResumePosition();
    _resetQueueNavigation();
    _playRequestId++;
    _changingLocalTrackRequestId = null;
    _pendingRemoteSnapshot = null;
    _remoteRetry.resetLoadAndFailureState();
    _remotePrefetch.invalidate();
    _resumeNeedsReload = true;
  }

  bool _snapshotMatchesCurrentLocal(PlayerSnapshot snapshot) {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) return false;
    final local = _queue[_queueIndex].local;
    if (local == null) return false;
    return snapshot.trackId == local.id || snapshot.sourceUrl == local.filePath;
  }

  bool _maybeRecoverHybridLocalFailure(PlayerSnapshot snapshot) {
    if (!_playWhenReady ||
        _userPaused ||
        _explicitlyStopped ||
        snapshot.status != PlayerStatus.failed ||
        snapshot.isRemote ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }
    final item = _queue[_queueIndex];
    if (item.local == null ||
        item.remote == null ||
        !_snapshotMatchesCurrentLocal(snapshot)) {
      return false;
    }
    final entryId = _hybridEntryId(item);
    if (_hybridLocalFallbackEntryId == entryId) {
      // Native option synchronization and stop() can repeat the same failed
      // snapshot. One logical occurrence owns at most one local→stream handoff.
      return true;
    }
    if (_activePlaybackIsRemote) {
      return false;
    }
    // A failed snapshot can arrive before playLocal's Future completes. That
    // Future owns the synchronous fallback. Remember the signal so a backend
    // that resolves its Future normally cannot make us lose the only failure.
    if (_changingLocalTrack) {
      _pendingHybridLocalFailureEntryId = entryId;
      return true;
    }
    _hybridLocalFallbackEntryId = entryId;
    _activePlaybackIsRemote = true;
    unawaited(_playRemoteTrack(item.remote!));
    return true;
  }

  String _hybridEntryId(_QueueItem item) {
    return item.logicalEntryId ??
        item.remoteQueueEntryId ??
        'local:${item.local!.id}';
  }

  bool _startPendingHybridLocalFallback(int requestId) {
    if (!_isCurrentPlayRequest(requestId) ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }
    final item = _queue[_queueIndex];
    if (item.local == null || item.remote == null) {
      return false;
    }
    final entryId = _hybridEntryId(item);
    if (_pendingHybridLocalFailureEntryId != entryId) {
      return false;
    }
    _pendingHybridLocalFailureEntryId = null;
    _hybridLocalFallbackEntryId = entryId;
    _activePlaybackIsRemote = true;
    unawaited(_playRemoteTrack(item.remote!));
    return true;
  }

  void _scheduleCrossfadeConfiguration({
    required bool enabled,
    required Duration duration,
    required bool prepareWhenEnabled,
  }) {
    final previous = _crossfadeConfigurationTail;
    _crossfadeConfigurationTail = () async {
      await previous;
      if (_disposed) {
        return;
      }
      final service = ref.read(playerServiceProvider);
      if (service is! CrossfadeCapablePlayer) {
        return;
      }
      final crossfadeService = service as CrossfadeCapablePlayer;
      await crossfadeService.configureCrossfade(
        enabled: enabled,
        duration: duration,
      );
      if (_disposed) {
        return;
      }
      if (!enabled) {
        await _scheduleCrossfadePreparation(null);
        return;
      }
      if (!prepareWhenEnabled) {
        return;
      }
      if (_playingRemoteTrack != null) {
        // Enabling in the middle of a track must not be defeated by a cache
        // signature produced while crossfade was disabled.
        _remotePrefetch.invalidate();
        // Preparation can involve network/cache I/O. Do not keep it in the
        // configuration lane or a quick off toggle would wait behind a slow
        // standby load before it can cancel that load.
        unawaited(_warmUpcomingRemoteTracks(_playRequestId));
      } else {
        unawaited(_stageLocalCrossfade());
      }
    }();
    _crossfadeConfigurationTail = _crossfadeConfigurationTail.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Crossfade configuration failed: $error\n$stackTrace');
      },
    );
  }

  void _scheduleSkipSilenceConfiguration(bool enabled) {
    final previous = _skipSilenceConfigurationTail;
    _skipSilenceConfigurationTail = () async {
      await previous;
      if (_disposed) {
        return;
      }
      final service = ref.read(playerServiceProvider);
      if (service is! SkipSilenceCapablePlayer) {
        return;
      }
      final skipSilenceService = service as SkipSilenceCapablePlayer;
      // A temporarily unreadable iOS asset must not discard the preference.
      // Capable engines retain the target and apply it on a supported route.
      await skipSilenceService.configureSkipSilence(enabled: enabled);
    }();
    _skipSilenceConfigurationTail = _skipSilenceConfigurationTail.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Skip silence configuration failed: $error\n$stackTrace');
      },
    );
  }

  Future<void> playRemote(
    TrackInfo track, {
    List<TrackInfo>? queue,
    String? queueSourceId,
  }) {
    _playbackHistoryTracker?.skipActive();
    return _startRemoteQueue(track, queue: queue, queueSourceId: queueSourceId);
  }

  Future<void> _startRemoteQueue(
    TrackInfo track, {
    List<TrackInfo>? queue,
    String? queueSourceId,
    int? initialQueueIndex,
  }) async {
    _prepareQueueSourceTransition(queueSourceId);
    _resetQueueNavigation();
    _clearRecommendationQueueExtension();
    final previousRemoteTrack = _playingRemoteTrack;
    _remotePrefetch.invalidate();
    _remoteQueueEntries.beginGeneration();
    _useNativeLocalQueue = true;
    _activeLocalQueueSourceId = null;
    _activeRemoteQueueSourceId = queueSourceId;
    _previousRemoteTrackForCache = previousRemoteTrack;
    final normalizedQueue = queue == null || queue.isEmpty
        ? <TrackInfo>[track]
        : List<TrackInfo>.of(queue);
    _queueIndex = normalizedQueue.indexWhere(
      (item) =>
          item.url == track.url || (track.id.isNotEmpty && item.id == track.id),
    );
    if (initialQueueIndex != null &&
        initialQueueIndex >= 0 &&
        initialQueueIndex < normalizedQueue.length &&
        _sameLogicalRemoteTrack(normalizedQueue[initialQueueIndex], track)) {
      _queueIndex = initialQueueIndex;
    }
    if (_queueIndex < 0) {
      normalizedQueue.insert(0, track);
      _queueIndex = 0;
    }
    _queue = List<_QueueItem>.unmodifiable(
      normalizedQueue.map(_remoteQueueEntries.newRemoteItem),
    );
    _resetShuffleHistory();
    _publishPlaybackQueue();

    await _playRemoteTrack(track);
  }

  /// Starts a recommendation shelf without splitting downloaded and remote
  /// entries into separate one-item queues.
  Future<void> playRecommendation(
    RecommendationPlaybackItem selected, {
    required List<RecommendationPlaybackItem> queue,
    String? queueSourceId,
    RecommendationQueueExtender? queueExtender,
  }) async {
    _playbackHistoryTracker?.skipActive();
    _prepareQueueSourceTransition(queueSourceId);
    _resetQueueNavigation();
    _clearRecommendationQueueExtension();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    final previousRemoteTrack = _playingRemoteTrack;
    _remotePrefetch.invalidate();
    _remoteQueueEntries.beginGeneration();
    _useNativeLocalQueue = false;
    _activeLocalQueueSourceId = queueSourceId;
    _activeRemoteQueueSourceId = queueSourceId;
    _previousRemoteTrackForCache = previousRemoteTrack;

    final normalizedQueue = queue.isEmpty
        ? <RecommendationPlaybackItem>[selected]
        : List<RecommendationPlaybackItem>.of(queue);
    _queueIndex = normalizedQueue.indexWhere(
      (item) => _sameRecommendationPlaybackItem(item, selected),
    );
    if (_queueIndex < 0) {
      normalizedQueue.insert(0, selected);
      _queueIndex = 0;
    }
    _queue = List<_QueueItem>.unmodifiable(
      normalizedQueue.map(_newRecommendationQueueItem),
    );
    _resetShuffleHistory();
    _publishPlaybackQueue();
    if (queueExtender != null &&
        queueSourceId != null &&
        queueSourceId.trim().isNotEmpty) {
      _recommendationExtension.configure(
        sourceId: queueSourceId,
        extender: queueExtender,
      );
    }
    await _playQueueItem(_queue[_queueIndex]);
    unawaited(_maybeExtendRecommendationQueue());
  }

  /// Starts a catalog-backed playlist without requiring every entry to have a
  /// downloaded file.
  ///
  /// Items carrying both representations are local-first. If the file was
  /// removed or cannot be opened, the same logical entry is streamed instead.
  Future<void> playCatalogPlaylist(
    CatalogPlaybackItem selected, {
    required List<CatalogPlaybackItem> queue,
    required String playlistId,
  }) async {
    _playbackHistoryTracker?.skipActive();
    _prepareQueueSourceTransition(playlistQueueSourceId(playlistId));
    _resetQueueNavigation();
    _clearRecommendationQueueExtension();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    final previousRemoteTrack = _playingRemoteTrack;
    _remotePrefetch.invalidate();
    _remoteQueueEntries.beginGeneration();
    _useNativeLocalQueue = false;
    final sourceId = playlistQueueSourceId(playlistId);
    _activeLocalQueueSourceId = sourceId;
    _activeRemoteQueueSourceId = sourceId;
    _previousRemoteTrackForCache = previousRemoteTrack;

    final normalizedQueue = queue.isEmpty
        ? <CatalogPlaybackItem>[selected]
        : List<CatalogPlaybackItem>.of(queue);
    _queueIndex = normalizedQueue.indexWhere(
      (item) => item.entryId == selected.entryId,
    );
    if (_queueIndex < 0) {
      normalizedQueue.insert(0, selected);
      _queueIndex = 0;
    }
    _queue = List<_QueueItem>.unmodifiable(
      normalizedQueue.map(_newCatalogQueueItem),
    );
    _resetShuffleHistory();
    _publishPlaybackQueue();
    await _playQueueItem(_queue[_queueIndex]);
  }

  /// Reconciles an active catalog playlist after a local edit or a remote
  /// synchronization pass without reopening the item that is already playing.
  Future<bool> syncCatalogPlaylistSource(
    String sourceId,
    List<CatalogPlaybackItem> items,
  ) async {
    final synchronized = await _syncLogicalQueueSource(
      sourceId,
      items.map(_catalogQueueItem).toList(growable: false),
    );
    if (!synchronized) {
      return false;
    }

    final service = ref.read(playerServiceProvider);
    if (_useNativeLocalQueue && service.supportsLocalQueueReplacement) {
      final localQueue = _queue
          .map((item) => item.local)
          .whereType<LocalTrack>()
          .toList(growable: false);
      if (localQueue.length == _queue.length) {
        await service.replaceLocalQueue(localQueue, _queueIndex);
      }
    }
    return true;
  }

  _QueueItem _newCatalogQueueItem(CatalogPlaybackItem item) {
    final queueItem = _catalogQueueItem(item);
    final remote = queueItem.remote;
    if (remote == null) {
      return queueItem;
    }
    final assigned = _remoteQueueEntries.newRemoteItem(remote);
    return queueItem.withRemoteQueueEntryId(assigned.remoteQueueEntryId!);
  }

  static _QueueItem _catalogQueueItem(CatalogPlaybackItem item) {
    final local = item.localTrack;
    final remote = item.remoteTrack;
    if (local != null && remote != null) {
      return _QueueItem.hybrid(
        local: local,
        remote: remote,
        logicalEntryId: item.entryId,
      );
    }
    if (remote != null) {
      return _QueueItem.remote(remote, logicalEntryId: item.entryId);
    }
    return _QueueItem.local(local!, logicalEntryId: item.entryId);
  }

  void _clearRecommendationQueueExtension() {
    _recommendationExtension.clear();
  }

  Future<bool> _maybeExtendRecommendationQueue({bool atQueueEnd = false}) {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) {
      return Future<bool>.value(false);
    }
    final sourceId = _recommendationExtension.sourceId;
    final remaining = _shuffleEnabled
        ? _queue.length - _shufflePlayedIndices.length
        : _queue.length - _queueIndex - 1;
    return _recommendationExtension.maybeExtend(
      sourceIsActive:
          sourceId != null &&
          (_activeLocalQueueSourceId == sourceId ||
              _activeRemoteQueueSourceId == sourceId),
      atQueueEnd: atQueueEnd,
      remaining: remaining,
      threshold: _recommendationQueueExtensionThreshold,
      currentLength: () => _queue.length,
      isDisposed: () => _disposed,
      synchronize: syncRecommendationQueueSource,
      onError: (error) {
        // Related radio is optional. Preserve the visible, playable shelf.
        debugPrint('Recommendation queue extension failed: $error');
      },
    );
  }

  /// Appends asynchronously resolved radio entries while the selected
  /// recommendation keeps playing. Returns false when the user has moved to
  /// another queue in the meantime.
  Future<bool> syncRecommendationQueueSource(
    String sourceId,
    List<RecommendationPlaybackItem> items,
  ) {
    return _syncLogicalQueueSource(
      sourceId,
      items.map(_recommendationQueueItem).toList(growable: false),
    );
  }

  Future<bool> _syncLogicalQueueSource(
    String sourceId,
    List<_QueueItem> candidates,
  ) async {
    if ((_activeLocalQueueSourceId != sourceId &&
            _activeRemoteQueueSourceId != sourceId) ||
        candidates.isEmpty ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }

    final current = _queue[_queueIndex];
    final previouslyPlayed = [
      for (final index in _shufflePlayedIndices)
        if (index >= 0 && index < _queue.length) _queue[index],
    ];
    final previousPlan = [
      for (final index in _shufflePlan)
        if (index >= 0 && index < _queue.length) _queue[index],
    ];
    final nextQueue = _remoteQueueEntries
        .reconcile(candidates, previousQueue: _queue)
        .toList();
    var nextIndex = nextQueue.indexWhere(
      (candidate) => _sameQueueItem(candidate, current),
    );
    if (nextIndex < 0 && _logicalEntryId(current) == null) {
      final occurrence = _queue
          .take(_queueIndex + 1)
          .where((item) => _sameQueueRepresentation(item, current))
          .length;
      var candidateOccurrence = 0;
      for (var index = 0; index < nextQueue.length; index++) {
        if (!_sameQueueRepresentation(nextQueue[index], current)) {
          continue;
        }
        candidateOccurrence++;
        if (candidateOccurrence == occurrence) {
          nextIndex = index;
          break;
        }
      }
    }
    if (nextIndex < 0) {
      return false;
    }
    final currentRemote = current.remote;
    if (currentRemote != null && nextQueue[nextIndex].remote != null) {
      nextQueue[nextIndex] = nextQueue[nextIndex]
          .withRemoteQueueEntryId(
            current.remoteQueueEntryId ?? _remoteQueueEntryId(_queueIndex),
          )
          .withRemoteTrack(currentRemote);
    }

    _queue = List<_QueueItem>.unmodifiable(nextQueue);
    _queueIndex = nextIndex;
    _activeLocalQueueSourceId = sourceId;
    _activeRemoteQueueSourceId = sourceId;
    if (_shuffleEnabled) {
      final restoredPlayed = <int>{};
      for (final played in previouslyPlayed) {
        final index = nextQueue.indexWhere(
          (candidate) => _sameQueueItem(candidate, played),
        );
        if (index >= 0) {
          restoredPlayed.add(index);
        }
      }
      final restoredPlan = <int>[];
      for (final planned in previousPlan) {
        final index = nextQueue.indexWhere(
          (candidate) => _sameQueueItem(candidate, planned),
        );
        if (index >= 0 &&
            index != _queueIndex &&
            !restoredPlayed.contains(index) &&
            !restoredPlan.contains(index)) {
          restoredPlan.add(index);
        }
      }
      _queueNavigation.restoreShuffleState(
        playedIndices: restoredPlayed,
        plan: restoredPlan,
      );
      _markCurrentQueueIndexPlayed();
      _ensureShufflePlan();
    } else {
      _resetShuffleHistory();
    }
    _publishPlaybackQueue();
    if (_queue[_queueIndex].remote != null) {
      _remotePrefetch.invalidate();
      unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    } else {
      unawaited(_stageLocalCrossfade());
    }
    return true;
  }

  static _QueueItem _recommendationQueueItem(RecommendationPlaybackItem item) {
    final local = item.localTrack;
    return local == null
        ? _QueueItem.remote(item.track, logicalEntryId: item.logicalEntryId)
        : _QueueItem.hybrid(
            local: local,
            remote: item.track,
            logicalEntryId: item.logicalEntryId,
          );
  }

  _QueueItem _newRecommendationQueueItem(RecommendationPlaybackItem item) {
    final queueItem = _recommendationQueueItem(item);
    final remote = queueItem.remote;
    if (remote == null) {
      return queueItem;
    }
    final assigned = _remoteQueueEntries.newRemoteItem(remote);
    return queueItem.withRemoteQueueEntryId(assigned.remoteQueueEntryId!);
  }

  bool _sameRecommendationPlaybackItem(
    RecommendationPlaybackItem left,
    RecommendationPlaybackItem right,
  ) {
    final leftLocal = left.localTrack;
    final rightLocal = right.localTrack;
    final leftEntryId = left.logicalEntryId?.trim();
    final rightEntryId = right.logicalEntryId?.trim();
    if (leftEntryId != null || rightEntryId != null) {
      return leftEntryId != null && leftEntryId == rightEntryId;
    }
    if (leftLocal != null || rightLocal != null) {
      return leftLocal?.id == rightLocal?.id &&
          leftLocal != null &&
          rightLocal != null;
    }
    return _sameLogicalRemoteTrack(left.track, right.track);
  }

  String? _logicalEntryId(_QueueItem item) {
    final value = item.logicalEntryId?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  bool _sameQueueRepresentation(_QueueItem left, _QueueItem right) {
    final leftLocal = left.local;
    final rightLocal = right.local;
    if (leftLocal != null &&
        rightLocal != null &&
        leftLocal.id == rightLocal.id) {
      return true;
    }
    final leftRemote = left.remote;
    final rightRemote = right.remote;
    return leftRemote != null &&
        rightRemote != null &&
        _sameLogicalRemoteTrack(leftRemote, rightRemote);
  }

  bool _sameQueueItem(_QueueItem left, _QueueItem right) {
    final leftEntryId = _logicalEntryId(left);
    final rightEntryId = _logicalEntryId(right);
    if (leftEntryId != null || rightEntryId != null) {
      return leftEntryId != null && leftEntryId == rightEntryId;
    }
    return _sameQueueRepresentation(left, right);
  }

  Future<void> _playRemoteTrack(
    TrackInfo track, {
    bool automaticTransition = false,
    Duration initialPosition = Duration.zero,
  }) async {
    if (AudioStreamSource.isOptionalName(track.streamSource)) {
      track = track.withoutAudioTransport();
      _replaceCurrentRemoteTrack(track);
    }
    final wasRemotePlayback = _activePlaybackIsRemote;
    _activePlaybackIsRemote = true;
    _explicitlyStopped = false;
    _remotePrefetch.invalidate();
    _invalidateCrossfadePreparations();
    final requestId = ++_playRequestId;
    _requestPlayback();
    _changingLocalTrackRequestId = null;
    _remoteRetry.resetForSelection();
    _liveTerminalAdvanceScheduledRequestId = null;
    ref
        .read(remotePlaybackCacheProvider)
        .protectPlaybackWindow(_remoteCacheWindow());
    final pendingSnapshot = _remoteLoadingSnapshot(
      track,
    ).copyWith(position: initialPosition);
    _publishRemoteLoadingSnapshot(pendingSnapshot);

    try {
      final service = ref.read(playerServiceProvider);
      final previousSnapshot = service.currentSnapshot;
      final replacingRemoteSource =
          wasRemotePlayback ||
          previousSnapshot.isRemote ||
          previousSnapshot.trackId?.startsWith(_remoteCacheTrackIdPrefix) ==
              true;
      if (!automaticTransition && replacingRemoteSource) {
        // The selected URL may take seconds to resolve. Silence the skipped
        // source now, including one that is already playing, rather than
        // letting it sound behind the next song's loading screen.
        _remoteSelectionPauseRequestId = requestId;
        try {
          await service.pause();
        } finally {
          if (_remoteSelectionPauseRequestId == requestId) {
            _remoteSelectionPauseRequestId = null;
          }
        }
        if (!_isCurrentPlayRequest(requestId)) return;
      }
      await _syncNativePlaybackOptions();
      if (!_isCurrentPlayRequest(requestId)) {
        return;
      }
      // Remote-to-remote transitions must not move audio_service through idle.
      // On Android that can stop the foreground service before Dart loads the
      // replacement source while the app is in the background.
      if (!automaticTransition && !replacingRemoteSource) {
        await service.stop();
        if (!_isCurrentPlayRequest(requestId)) {
          return;
        }
      }
      if (await _tryPlayLibraryDownload(
        track,
        requestId,
        pendingSnapshot,
        initialPosition: initialPosition,
      )) {
        return;
      }
      if (!_isCurrentPlayRequest(requestId)) return;
      final NativeRemoteQueuePlayer? nativeRemoteService =
          service is NativeRemoteQueuePlayer
          ? service as NativeRemoteQueuePlayer
          : null;
      var cachedSourceFailed = false;
      bool invalidateCachedSource(TrackInfo failedTrack) {
        cachedSourceFailed = true;
        _remoteRetry.markInvalidatedCache(_remoteTrackIdentity(failedTrack));
        unawaited(ref.read(remotePlaybackCacheProvider).evict(failedTrack));
        return _remoteRetry.recoveryQueueEntryId ==
            pendingSnapshot.queueEntryId;
      }

      if (nativeRemoteService != null) {
        final cachedSource = await _cachedRemotePlaybackSource(track);
        if (!_isCurrentPlayRequest(requestId)) {
          return;
        }
        if (cachedSource != null) {
          final loadAttemptId = _beginRemoteLoadAttempt();
          try {
            await nativeRemoteService.playRemoteSource(
              cachedSource,
              initialPosition: initialPosition,
            );
            if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
                !_isCurrentRemoteSelection(
                  track,
                  requestId,
                  pendingSnapshot.queueEntryId,
                )) {
              return;
            }
            final loaded = service.currentSnapshot;
            if (!_cachedPlaybackActivated(
              loaded,
              cachedSource.track,
              cachedSource.queueEntryId,
            )) {
              throw const PlayerException(
                'La fuente almacenada no reemplazó la canción activa.',
                code: 'cached_source_not_active',
              );
            }
            _clearPendingRemoteSnapshot(requestId);
            _rememberPreparedAudioSource(cachedSource);
            unawaited(_warmUpcomingRemoteTracks(requestId));
            return;
          } catch (_) {
            if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
                !_isCurrentRemoteSelection(
                  track,
                  requestId,
                  pendingSnapshot.queueEntryId,
                )) {
              return;
            }
            if (invalidateCachedSource(track)) {
              return;
            }
          } finally {
            _finishRemoteLoadAttempt(loadAttemptId);
          }
        }
      }
      final cachedTrack = cachedSourceFailed
          ? null
          : await _cachedRemoteTrack(track);
      if (!_isCurrentPlayRequest(requestId)) {
        return;
      }
      if (cachedTrack != null) {
        final loadAttemptId = _beginRemoteLoadAttempt();
        try {
          final service = ref.read(playerServiceProvider);
          if (service is AudioSourceUpgradePlayer) {
            await service.playRemote(
              track.copyWith(
                streamUrl: File(cachedTrack.filePath).uri.toString(),
                streamExtension: p
                    .extension(cachedTrack.filePath)
                    .replaceFirst('.', ''),
              ),
              initialPosition: initialPosition,
            );
          } else {
            await service.playLocal(
              cachedTrack,
              initialPosition: initialPosition,
            );
          }
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                track,
                requestId,
                pendingSnapshot.queueEntryId,
              )) {
            return;
          }
          // A cancelled/replaced just_audio mutation can complete normally
          // without changing its snapshot. Do not clear the pending remote
          // item in that case or the old song remains on screen until it ends.
          final loaded = service.currentSnapshot;
          if (!_cachedPlaybackActivated(loaded, track)) {
            throw const PlayerException(
              'La fuente almacenada no reemplazó la canción activa.',
              code: 'cached_source_not_active',
            );
          }
          _clearPendingRemoteSnapshot(requestId);
          _rememberPreparedAudioSource(
            RemotePlaybackSource(
              track: track,
              uri: File(cachedTrack.filePath).uri,
              queueEntryId:
                  pendingSnapshot.queueEntryId ??
                  _remoteQueueEntryId(_queueIndex),
            ),
          );
          unawaited(_warmUpcomingRemoteTracks(requestId));
          return;
        } catch (_) {
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                track,
                requestId,
                pendingSnapshot.queueEntryId,
              )) {
            return;
          }
          if (invalidateCachedSource(track)) {
            return;
          }
        } finally {
          _finishRemoteLoadAttempt(loadAttemptId);
        }
      }

      var playableTrack = await _resolveRemoteTrack(
        track,
        shouldContinue: () => _isCurrentRemoteSelection(
          track,
          requestId,
          pendingSnapshot.queueEntryId,
        ),
        onResolverFailure: (source, error) {
          _showRemoteFallbackNotice(
            source,
            error,
            track,
            requestId,
            pendingSnapshot.queueEntryId,
          );
        },
      );
      if (!_isCurrentPlayRequest(requestId)) {
        return;
      }
      final currentMetadata = _currentRemoteTrack;
      if (currentMetadata != null) {
        playableTrack = _preserveCatalogMetadata(
          currentMetadata,
          playableTrack,
        );
      }
      _replaceCurrentRemoteTrack(playableTrack);

      if (nativeRemoteService != null) {
        final cachedSource = cachedSourceFailed
            ? null
            : await _cachedRemotePlaybackSource(playableTrack);
        if (!_isCurrentPlayRequest(requestId)) {
          return;
        }
        if (cachedSource != null) {
          final loadAttemptId = _beginRemoteLoadAttempt();
          try {
            await nativeRemoteService.playRemoteSource(
              cachedSource,
              initialPosition: initialPosition,
            );
            if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
                !_isCurrentRemoteSelection(
                  playableTrack,
                  requestId,
                  pendingSnapshot.queueEntryId,
                )) {
              return;
            }
            final loaded = service.currentSnapshot;
            if (!_cachedPlaybackActivated(
              loaded,
              cachedSource.track,
              cachedSource.queueEntryId,
            )) {
              throw const PlayerException(
                'La fuente almacenada no reemplazó la canción activa.',
                code: 'cached_source_not_active',
              );
            }
            _clearPendingRemoteSnapshot(requestId);
            unawaited(_warmUpcomingRemoteTracks(requestId));
            return;
          } catch (_) {
            if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
                !_isCurrentRemoteSelection(
                  playableTrack,
                  requestId,
                  pendingSnapshot.queueEntryId,
                )) {
              return;
            }
            if (invalidateCachedSource(playableTrack)) {
              return;
            }
          } finally {
            _finishRemoteLoadAttempt(loadAttemptId);
          }
        }
        final loadAttemptId = _beginRemoteLoadAttempt();
        try {
          await nativeRemoteService.playRemoteSource(
            _networkRemotePlaybackSource(playableTrack),
            initialPosition: initialPosition,
          );
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              )) {
            return;
          }
          _clearPendingRemoteSnapshot(requestId);
          unawaited(_warmUpcomingRemoteTracks(requestId));
          return;
        } catch (error) {
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              ) ||
              _isRemoteRecoveryInFlight(
                requestId,
                pendingSnapshot.queueEntryId,
              ) ||
              _isRemoteRetryInFlight(
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              ) ||
              _resolvedRemoteSourceWasReplaced(playableTrack)) {
            // The backend can report the same rejected primary source through
            // its snapshot stream and through this Future. The stream recovery
            // may already have finished by the time the original Future
            // completes, so keep the fallback result instead of replacing it
            // with this stale primary error.
            return;
          }
          debugPrint(
            '[PlayerController] nativeRemoteService.playRemoteSource failed '
            '(hasStreamUrl=${playableTrack.streamUrl != null && playableTrack.streamUrl!.isNotEmpty}): '
            '${readableAudioStreamError(error)}',
          );
          if (_isPrimaryInnerTubeStream(playableTrack) &&
              _shouldRecoverRemoteError(playableTrack, error)) {
            if (_isPrimaryInnerTubeStream(playableTrack)) {
              _showRemoteFallbackNotice(
                _streamSourceFor(playableTrack),
                error,
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              );
            }
            _markRemoteRecoveryInFlight(
              requestId,
              pendingSnapshot.queueEntryId,
            );
            try {
              await _refreshAndReplayRemote(
                playableTrack,
                requestId,
                resumePosition: initialPosition,
                expectedQueueEntryId: pendingSnapshot.queueEntryId,
                mode: AudioResolutionMode.fallbackOnly,
              );
            } finally {
              _clearRemoteRecoveryInFlight(
                requestId,
                pendingSnapshot.queueEntryId,
              );
            }
            return;
          }
          rethrow;
        } finally {
          _finishRemoteLoadAttempt(loadAttemptId);
        }
      }

      final cachedPlayableTrack = cachedSourceFailed
          ? null
          : await _cachedRemoteTrack(playableTrack);
      if (!_isCurrentPlayRequest(requestId)) {
        return;
      }
      if (cachedPlayableTrack != null) {
        final loadAttemptId = _beginRemoteLoadAttempt();
        try {
          final service = ref.read(playerServiceProvider);
          if (service is AudioSourceUpgradePlayer) {
            await service.playRemote(
              playableTrack.copyWith(
                streamUrl: File(cachedPlayableTrack.filePath).uri.toString(),
                streamExtension: p
                    .extension(cachedPlayableTrack.filePath)
                    .replaceFirst('.', ''),
              ),
              initialPosition: initialPosition,
            );
          } else {
            await service.playLocal(
              cachedPlayableTrack,
              initialPosition: initialPosition,
            );
          }
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              )) {
            return;
          }
          final loaded = service.currentSnapshot;
          if (!_cachedPlaybackActivated(loaded, playableTrack)) {
            throw const PlayerException(
              'La fuente almacenada no reemplazó la canción activa.',
              code: 'cached_source_not_active',
            );
          }
          _clearPendingRemoteSnapshot(requestId);
          unawaited(_warmUpcomingRemoteTracks(requestId));
          return;
        } catch (_) {
          if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
              !_isCurrentRemoteSelection(
                playableTrack,
                requestId,
                pendingSnapshot.queueEntryId,
              )) {
            return;
          }
          if (invalidateCachedSource(playableTrack)) {
            return;
          }
        } finally {
          _finishRemoteLoadAttempt(loadAttemptId);
        }
      }

      final loadAttemptId = _beginRemoteLoadAttempt();
      try {
        final service = ref.read(playerServiceProvider);
        await service.playRemote(
          playableTrack,
          initialPosition: initialPosition,
        );
        if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
            !_isCurrentRemoteSelection(
              playableTrack,
              requestId,
              pendingSnapshot.queueEntryId,
            )) {
          return;
        }
        _clearPendingRemoteSnapshot(requestId);
        unawaited(_warmUpcomingRemoteTracks(requestId));
      } catch (error) {
        if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
            !_isCurrentRemoteSelection(
              playableTrack,
              requestId,
              pendingSnapshot.queueEntryId,
            ) ||
            _isRemoteRecoveryInFlight(
              requestId,
              pendingSnapshot.queueEntryId,
            ) ||
            _isRemoteRetryInFlight(
              playableTrack,
              requestId,
              pendingSnapshot.queueEntryId,
            ) ||
            _resolvedRemoteSourceWasReplaced(playableTrack)) {
          // See the native branch above: this can be a late duplicate of the
          // primary failure that already triggered and completed recovery.
          return;
        }
        debugPrint(
          '[PlayerController] playerService.playRemote failed '
          '(hasStreamUrl=${playableTrack.streamUrl != null && playableTrack.streamUrl!.isNotEmpty}): '
          '${readableAudioStreamError(error)}',
        );
        if (_isPrimaryInnerTubeStream(playableTrack) &&
            _shouldRecoverRemoteError(playableTrack, error)) {
          if (_isPrimaryInnerTubeStream(playableTrack)) {
            _showRemoteFallbackNotice(
              _streamSourceFor(playableTrack),
              error,
              playableTrack,
              requestId,
              pendingSnapshot.queueEntryId,
            );
          }
          _markRemoteRecoveryInFlight(requestId, pendingSnapshot.queueEntryId);
          try {
            await _refreshAndReplayRemote(
              playableTrack,
              requestId,
              resumePosition: initialPosition,
              expectedQueueEntryId: pendingSnapshot.queueEntryId,
              mode: AudioResolutionMode.fallbackOnly,
            );
          } finally {
            _clearRemoteRecoveryInFlight(
              requestId,
              pendingSnapshot.queueEntryId,
            );
          }
          return;
        }
        rethrow;
      } finally {
        _finishRemoteLoadAttempt(loadAttemptId);
      }
    } catch (error, stackTrace) {
      await _retryOrPublishTerminalRemoteFailure(
        track,
        requestId,
        resumePosition: initialPosition,
        expectedQueueEntryId: pendingSnapshot.queueEntryId,
        initialError: error,
        initialStackTrace: stackTrace,
      );
    }
  }

  PlayerSnapshot _remoteLoadingSnapshot(
    TrackInfo track, {
    Duration position = Duration.zero,
  }) {
    final current = _currentRemoteTrack;
    final presentationTrack = current == null
        ? track
        : _preserveCatalogMetadata(current, track);
    return PlayerSnapshot(
      status: PlayerStatus.loading,
      playWhenReady: _playWhenReady,
      title: presentationTrack.title,
      artist: presentationTrack.artist,
      album: presentationTrack.album,
      trackId: presentationTrack.id.isEmpty
          ? presentationTrack.url
          : presentationTrack.id,
      queueEntryId: _currentRemoteQueueEntryId,
      sourceUrl: presentationTrack.url,
      thumbnailUrl: _stableRemoteThumbnail(presentationTrack),
      position: position,
      duration: presentationTrack.duration,
      volume:
          state.value?.volume ??
          ref.read(playerServiceProvider).currentSnapshot.volume,
      isRemote: true,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
    );
  }

  void _publishRemoteLoadingSnapshot(PlayerSnapshot pending) {
    _pendingRemoteSnapshot = pending;
    _observePlaybackHistory(pending);
    state = AsyncData(pending);
  }

  void _showRemoteFallbackNotice(
    AudioStreamSource source,
    Object error,
    TrackInfo track,
    int requestId,
    String? expectedQueueEntryId,
  ) {
    if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }
    final provider = switch (source) {
      AudioStreamSource.innerTube => 'InnerTube principal',
      AudioStreamSource.innerTubeFallback => 'InnerTube alternativo',
      AudioStreamSource.jioSaavn => 'JioSaavn',
      AudioStreamSource.audioExtension => 'Audio extension',
    };
    final detail = readableAudioStreamError(error);
    debugPrint(
      '[PlayerController] $provider failed at resolution stage '
      '(hasStreamUrl=${track.streamUrl != null && track.streamUrl!.isNotEmpty}): '
      '$detail',
    );
    final message = detail.isEmpty
        ? '$provider falló. Probando otro cliente InnerTube...'
        : '$provider falló: $detail. Probando otro cliente InnerTube...';
    _remoteRetry.setNotice(requestId, message);
    // This is a recovery step, not a failure of the selected song. Keep the
    // technical cause in diagnostics and show the normal loading state.
    final position =
        _pendingRemoteSnapshot?.position ??
        (state.value != null && _snapshotBelongsToTrack(state.value!, track)
            ? state.value!.position
            : Duration.zero);
    _publishRemoteLoadingSnapshot(
      _remoteLoadingSnapshot(track, position: position),
    );
  }

  String? _fallbackNoticeFor(int requestId) {
    return _remoteRetry.noticeFor(requestId);
  }

  void _clearRemoteFallbackNotice([int? requestId]) {
    _remoteRetry.clearNotice(requestId);
  }

  bool _isCurrentPlayRequest(int requestId) => requestId == _playRequestId;

  bool _isRemoteRecoveryInFlight(int requestId, String? queueEntryId) {
    return _remoteRetry.isRecoveryInFlight(requestId, queueEntryId);
  }

  void _markRemoteRecoveryInFlight(int requestId, String? queueEntryId) {
    _remoteRetry.markRecoveryInFlight(requestId, queueEntryId);
  }

  void _clearRemoteRecoveryInFlight(int requestId, String? queueEntryId) {
    _remoteRetry.clearRecoveryInFlight(requestId, queueEntryId);
  }

  String _remoteRetryKey(TrackInfo track, int requestId, String? queueEntryId) {
    return _remoteRetry.retryKey(
      _remoteTrackIdentity(track),
      requestId,
      queueEntryId,
    );
  }

  bool _isRemoteRetryInFlight(
    TrackInfo track,
    int requestId,
    String? queueEntryId,
  ) {
    return _remoteRetry.isRetryInFlight(
      _remoteRetryKey(track, requestId, queueEntryId),
    );
  }

  bool _isDuplicateTerminalRemoteFailureSnapshot(PlayerSnapshot snapshot) {
    if (snapshot.status != PlayerStatus.failed ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }
    final track = _queue[_queueIndex].remote;
    if (track == null || !_snapshotBelongsToTrack(snapshot, track)) {
      return false;
    }
    final queueEntryId = snapshot.queueEntryId ?? _currentRemoteQueueEntryId;
    return _remoteRetry.isTerminalFailure(
      _remoteRetryKey(track, _playRequestId, queueEntryId),
    );
  }

  bool _isRemoteFailureRecoveryInFlightSnapshot(PlayerSnapshot snapshot) {
    if (snapshot.status != PlayerStatus.failed ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }
    final track = _queue[_queueIndex].remote;
    if (track == null || !_snapshotBelongsToTrack(snapshot, track)) {
      return false;
    }
    final queueEntryId = snapshot.queueEntryId ?? _currentRemoteQueueEntryId;
    return _isRemoteRecoveryInFlight(_playRequestId, queueEntryId) ||
        _isRemoteRetryInFlight(track, _playRequestId, queueEntryId);
  }

  void _markRemoteTerminalFailure(
    TrackInfo track,
    int requestId,
    String? queueEntryId,
  ) {
    _remoteRetry.markTerminalFailure(
      _remoteRetryKey(track, requestId, queueEntryId),
    );
  }

  bool _resolvedRemoteSourceWasReplaced(TrackInfo attemptedTrack) {
    return PlaybackIdentity.resolvedSourceWasReplaced(
      _playingRemoteTrack,
      attemptedTrack,
    );
  }

  int _beginRemoteLoadAttempt() {
    return _remoteRetry.beginLoadAttempt();
  }

  void _finishRemoteLoadAttempt(int attemptId) {
    _remoteRetry.finishLoadAttempt(attemptId);
  }

  void _markActiveRemoteLoadFailureHandled() {
    _remoteRetry.markActiveLoadFailureHandled();
  }

  bool _wasRemoteLoadFailureHandled(int attemptId) {
    return _remoteRetry.wasLoadFailureHandled(attemptId);
  }

  void _clearPendingRemoteSnapshot(int requestId) {
    if (_isCurrentPlayRequest(requestId)) {
      _pendingRemoteSnapshot = null;
      _remoteRetry.clearTerminalFailure();
      final hadFallbackNotice = _remoteRetry.noticeBelongsTo(requestId);
      _clearRemoteFallbackNotice(requestId);
      if (hadFallbackNotice) {
        // A successful fallback load is enough to retire the primary error.
        // Some backends report a ready/stopped snapshot until the user presses
        // Play, so waiting specifically for playing/paused would leave the
        // primary-client warning stuck on screen even though an alternate
        // InnerTube client already prepared a usable source.
        final serviceSnapshot = ref
            .read(playerServiceProvider)
            .currentSnapshot
            .copyWith(errorMessage: null);
        state = AsyncData(_decorateSnapshot(serviceSnapshot));
      }
    }
  }

  bool _maybeRecoverRemoteFailure(
    PlayerSnapshot snapshot, {
    bool failedCachedRemote = false,
  }) {
    if (_explicitlyStopped ||
        _userPaused ||
        !_playWhenReady ||
        _changingLocalTrack ||
        snapshot.status != PlayerStatus.failed ||
        snapshot.trackId == null ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return false;
    }

    final track = _queue[_queueIndex].remote;
    if (track == null || !_snapshotBelongsToTrack(snapshot, track)) {
      return false;
    }
    final requestId = _playRequestId;
    final expectedQueueEntryId =
        snapshot.queueEntryId ?? _currentRemoteQueueEntryId;
    if (_remoteRetry.isTerminalFailure(
      _remoteRetryKey(track, requestId, expectedQueueEntryId),
    )) {
      return true;
    }
    if (_isRemoteRecoveryInFlight(requestId, expectedQueueEntryId) ||
        _isRemoteRetryInFlight(track, requestId, expectedQueueEntryId)) {
      // The Future that started this backend load already owns the recovery.
      // Do not mark its active load as handled by the snapshot or its real
      // exception would be swallowed when it completes.
      return true;
    }

    final rejectedPrimary =
        !failedCachedRemote && _isPrimaryInnerTubeStream(track);
    final fallbackOnly = !failedCachedRemote && rejectedPrimary;
    if (!failedCachedRemote &&
        !rejectedPrimary &&
        !_shouldRefreshRemoteFailure(snapshot)) {
      _markActiveRemoteLoadFailureHandled();
      if (!_isRemoteCancellationMessage(snapshot.errorMessage)) {
        _markRemoteTerminalFailure(track, requestId, expectedQueueEntryId);
        _scheduleLiveAdvanceAfterTerminalRemoteFailure(
          track,
          requestId,
          expectedQueueEntryId,
        );
      }
      return false;
    }

    // From this point the snapshot path owns recovery. Keep that fact attached
    // to the backend load attempt until its Future settles, even if the shared
    // retry operation finishes first.
    _markActiveRemoteLoadFailureHandled();

    if (rejectedPrimary) {
      _showRemoteFallbackNotice(
        _streamSourceFor(track),
        snapshot.errorMessage ?? 'Error de reproducción.',
        track,
        requestId,
        expectedQueueEntryId,
      );
    }
    if (failedCachedRemote) {
      _remoteRetry.markInvalidatedCache(_remoteTrackIdentity(track));
      unawaited(ref.read(remotePlaybackCacheProvider).evict(track));
    }
    if (!failedCachedRemote && !rejectedPrimary) {
      unawaited(
        _retryOrPublishTerminalRemoteFailure(
          track,
          requestId,
          resumePosition: snapshot.position,
          expectedQueueEntryId: expectedQueueEntryId,
          initialError: PlayerException(
            snapshot.errorMessage ?? 'Remote playback failed.',
            code: 'transient_remote_playback',
          ),
          initialStackTrace: StackTrace.current,
        ),
      );
    } else {
      _markRemoteRecoveryInFlight(requestId, expectedQueueEntryId);
      unawaited(
        _recoverRemoteFailure(
          track,
          requestId,
          resumePosition: snapshot.position,
          expectedQueueEntryId: expectedQueueEntryId,
          mode: fallbackOnly
              ? AudioResolutionMode.fallbackOnly
              : AudioResolutionMode.primaryThenFallback,
        ),
      );
    }
    return true;
  }

  bool _snapshotBelongsToTrack(PlayerSnapshot snapshot, TrackInfo track) {
    return PlaybackIdentity.snapshotBelongsToTrack(snapshot, track);
  }

  bool _cachedPlaybackActivated(
    PlayerSnapshot snapshot,
    TrackInfo track, [
    String? expectedQueueEntryId,
  ]) {
    final hasIdentity =
        snapshot.trackId?.trim().isNotEmpty == true ||
        snapshot.sourceUrl?.trim().isNotEmpty == true ||
        snapshot.queueEntryId?.trim().isNotEmpty == true;
    if (!hasIdentity) {
      return true;
    }
    if (!_snapshotBelongsToTrack(snapshot, track)) {
      return false;
    }
    final actualQueueEntryId = snapshot.queueEntryId?.trim();
    return expectedQueueEntryId == null ||
        actualQueueEntryId == null ||
        actualQueueEntryId.isEmpty ||
        actualQueueEntryId == expectedQueueEntryId;
  }

  bool _shouldRefreshRemoteFailure(PlayerSnapshot snapshot) {
    return _shouldRefreshRemoteErrorMessage(snapshot.errorMessage);
  }

  bool _shouldRefreshRemoteError(Object error) {
    return RemotePlaybackFailureClassifier.shouldRefresh(error);
  }

  bool _isRemoteCancellationError(Object error) {
    return RemotePlaybackFailureClassifier.isCancellation(error);
  }

  bool _isRemoteCancellationMessage(String? rawMessage) {
    return RemotePlaybackFailureClassifier.isCancellationMessage(rawMessage);
  }

  bool _shouldRecoverRemoteError(TrackInfo track, Object error) {
    return RemotePlaybackFailureClassifier.shouldRecover(track, error);
  }

  bool _isPrimaryInnerTubeStream(TrackInfo track) {
    return RemotePlaybackFailureClassifier.isPrimaryInnerTubeStream(track);
  }

  AudioStreamSource _streamSourceFor(TrackInfo track) {
    return AudioStreamSource.values.firstWhere(
      (source) => source.name == track.streamSource,
      orElse: () => AudioStreamSource.innerTube,
    );
  }

  bool _isFallbackInnerTubeStream(TrackInfo track) {
    return RemotePlaybackFailureClassifier.isFallbackInnerTubeStream(track);
  }

  bool _shouldRefreshRemoteErrorMessage(String? rawMessage) {
    return RemotePlaybackFailureClassifier.shouldRefreshMessage(rawMessage);
  }

  bool _isNativeRemoteQueueSnapshot(PlayerSnapshot snapshot) {
    if (!snapshot.isRemote ||
        ref.read(playerServiceProvider) is! NativeRemoteQueuePlayer) {
      return false;
    }
    final queueEntryId = snapshot.queueEntryId;
    if (queueEntryId == null || queueEntryId.isEmpty) {
      return false;
    }
    final pending = _pendingRemoteSnapshot;
    if (pending != null && pending.queueEntryId != queueEntryId) {
      final current = _playingRemoteTrack;
      final recoveryInFlight = _isRemoteRecoveryInFlight(
        _playRequestId,
        pending.queueEntryId,
      );
      final retryInFlight =
          current != null &&
          _isRemoteRetryInFlight(current, _playRequestId, pending.queueEntryId);
      if (!recoveryInFlight && !retryInFlight) {
        return false;
      }
    }
    if (_isCurrentRemoteQueueEntry(queueEntryId)) return true;
    for (var index = 0; index < _queue.length; index++) {
      if (_queue[index].remote != null &&
          _remoteQueueEntryId(index) == queueEntryId) {
        return true;
      }
    }
    return false;
  }

  bool _isCrossfadeRemoteQueueSnapshot(PlayerSnapshot snapshot) {
    final service = ref.read(playerServiceProvider);
    if (!snapshot.isRemote ||
        snapshot.status != PlayerStatus.playing ||
        service is! CrossfadeCapablePlayer) {
      return false;
    }
    final queueEntryId = snapshot.queueEntryId;
    if (queueEntryId == null || queueEntryId.isEmpty) {
      return false;
    }
    final pending = _pendingRemoteSnapshot;
    if (pending != null && pending.queueEntryId != queueEntryId) {
      final current = _playingRemoteTrack;
      final recoveryInFlight = _isRemoteRecoveryInFlight(
        _playRequestId,
        pending.queueEntryId,
      );
      final retryInFlight =
          current != null &&
          _isRemoteRetryInFlight(current, _playRequestId, pending.queueEntryId);
      if (!recoveryInFlight && !retryInFlight) {
        return false;
      }
    }
    if (_isCurrentRemoteQueueEntry(queueEntryId)) return true;
    for (var index = 0; index < _queue.length; index++) {
      if (_queue[index].remote != null &&
          _remoteQueueEntryId(index) == queueEntryId) {
        return true;
      }
    }
    return false;
  }

  bool _isStaleRemoteSnapshot(PlayerSnapshot snapshot) {
    final current = _playingRemoteTrack;
    if (current == null) {
      return false;
    }
    if (_isCachedRemoteSnapshot(snapshot, current)) {
      return false;
    }
    final expectedTrackId = current.id.isEmpty ? current.url : current.id;
    final snapshotTrackId = snapshot.trackId?.trim();
    if (snapshotTrackId != null &&
        snapshotTrackId.isNotEmpty &&
        snapshotTrackId == expectedTrackId) {
      return false;
    }
    final sourceUrl = snapshot.sourceUrl?.trim();
    if (sourceUrl != null && sourceUrl.isNotEmpty) {
      return snapshot.isRemote && sourceUrl != current.url;
    }
    return snapshotTrackId != null &&
        snapshotTrackId.isNotEmpty &&
        snapshotTrackId != expectedTrackId;
  }

  Future<void> _recoverRemoteFailure(
    TrackInfo track,
    int requestId, {
    required Duration resumePosition,
    required String? expectedQueueEntryId,
    AudioResolutionMode mode = AudioResolutionMode.primaryThenFallback,
  }) async {
    if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }
    _awaitingPlayback = true;
    _watchPlaybackRecovery();
    _publishRemoteLoadingSnapshot(
      _remoteLoadingSnapshot(track, position: resumePosition),
    );
    try {
      if (mode == AudioResolutionMode.primaryThenFallback) {
        await _runCompleteRemotePlaybackRetryCycle(
          track,
          requestId,
          resumePosition: resumePosition,
          expectedQueueEntryId: expectedQueueEntryId,
        );
      } else {
        await _refreshAndReplayRemote(
          track,
          requestId,
          resumePosition: resumePosition,
          expectedQueueEntryId: expectedQueueEntryId,
          mode: mode,
        );
      }
    } catch (error, stackTrace) {
      await _retryOrPublishTerminalRemoteFailure(
        track,
        requestId,
        resumePosition: resumePosition,
        expectedQueueEntryId: expectedQueueEntryId,
        initialError: error,
        initialStackTrace: stackTrace,
      );
    } finally {
      _clearRemoteRecoveryInFlight(requestId, expectedQueueEntryId);
    }
  }

  Future<void> _refreshAndReplayRemote(
    TrackInfo track,
    int requestId, {
    Duration resumePosition = Duration.zero,
    required String? expectedQueueEntryId,
    AudioResolutionMode mode = AudioResolutionMode.primaryThenFallback,
    void Function(TrackInfo track)? onResolved,
  }) async {
    if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }
    final refreshed = await _resolveRemoteTrack(
      track,
      forceRefresh: true,
      allowStaleStreamFallback: false,
      mode: mode,
      shouldContinue: () =>
          _isCurrentRemoteSelection(track, requestId, expectedQueueEntryId),
      onResolverFailure: (source, error) {
        _showRemoteFallbackNotice(
          source,
          error,
          track,
          requestId,
          expectedQueueEntryId,
        );
      },
    );
    if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }

    onResolved?.call(refreshed);
    await _replayResolvedRemote(
      refreshed,
      requestId,
      resumePosition: resumePosition,
      expectedQueueEntryId: expectedQueueEntryId,
    );
  }

  Future<void> _replayResolvedRemote(
    TrackInfo refreshed,
    int requestId, {
    required Duration resumePosition,
    required String? expectedQueueEntryId,
  }) async {
    if (!_isCurrentRemoteSelection(
      refreshed,
      requestId,
      expectedQueueEntryId,
    )) {
      return;
    }
    _replaceCurrentRemoteTrack(refreshed);
    _remotePrefetch.invalidate();
    final service = ref.read(playerServiceProvider);
    final duration = refreshed.duration;
    final safeResumePosition = resumePosition <= Duration.zero
        ? Duration.zero
        : duration != null && resumePosition >= duration
        ? Duration(
            microseconds: math.max(
              0,
              duration.inMicroseconds -
                  const Duration(seconds: 1).inMicroseconds,
            ),
          )
        : resumePosition;
    final loadAttemptId = _beginRemoteLoadAttempt();
    try {
      if (service is NativeRemoteQueuePlayer) {
        await (service as NativeRemoteQueuePlayer).playRemoteSource(
          _networkRemotePlaybackSource(refreshed),
          initialPosition: safeResumePosition,
        );
      } else {
        await service.playRemote(
          refreshed,
          initialPosition: safeResumePosition,
        );
      }
      if (_wasRemoteLoadFailureHandled(loadAttemptId) ||
          !_isCurrentRemoteSelection(
            refreshed,
            requestId,
            expectedQueueEntryId,
          )) {
        return;
      }
      final loadedSnapshot = service.currentSnapshot;
      if (loadedSnapshot.status == PlayerStatus.failed &&
          _snapshotBelongsToTrack(loadedSnapshot, refreshed)) {
        throw PlayerException(
          loadedSnapshot.errorMessage ?? 'Remote playback failed.',
          code: 'transient_remote_playback',
        );
      }
    } catch (_) {
      if (_wasRemoteLoadFailureHandled(loadAttemptId)) {
        return;
      }
      rethrow;
    } finally {
      _finishRemoteLoadAttempt(loadAttemptId);
    }
    if (!_isCurrentRemoteSelection(
      refreshed,
      requestId,
      expectedQueueEntryId,
    )) {
      return;
    }
    unawaited(_warmUpcomingRemoteTracks(requestId));
    _clearPendingRemoteSnapshot(requestId);
  }

  Future<void> _retryOrPublishTerminalRemoteFailure(
    TrackInfo track,
    int requestId, {
    Duration resumePosition = Duration.zero,
    required String? expectedQueueEntryId,
    required Object initialError,
    required StackTrace initialStackTrace,
  }) {
    final key = _remoteRetryKey(track, requestId, expectedQueueEntryId);
    final streamUri = Uri.tryParse(track.streamUrl ?? '');
    final canReconnectExternalStream =
        (track.streamSource == AudioStreamSource.audioExtension.name ||
            track.streamSource == AudioStreamSource.jioSaavn.name) &&
        (streamUri?.scheme == 'http' || streamUri?.scheme == 'https');
    var reconnectAttempted = false;
    return _remoteRetry.run(
      key: key,
      retryBackoffs: canReconnectExternalStream
          ? const [
              Duration(seconds: 2),
              Duration(seconds: 5),
              Duration(seconds: 10),
            ]
          : null,
      initialError: initialError,
      initialStackTrace: initialStackTrace,
      isCurrent: () =>
          _isCurrentRemoteSelection(track, requestId, expectedQueueEntryId),
      isCancellation: _isRemoteCancellationError,
      shouldRetry: _shouldRefreshRemoteError,
      delay: ref.read(remotePlaybackRetryDelayProvider),
      onAttempt: (attempt, total) => _showRemoteRetryNotice(
        track,
        requestId,
        expectedQueueEntryId,
        attempt,
        total,
        resumePosition,
      ),
      runCycle: () async {
        if (canReconnectExternalStream && !reconnectAttempted) {
          reconnectAttempted = true;
          try {
            // First resume the verified source at its last playback position.
            // A transient CDN disconnection should not discard lossless audio.
            if (await _canReconnectExternalAudio(track) &&
                _isCurrentRemoteSelection(
                  track,
                  requestId,
                  expectedQueueEntryId,
                )) {
              await _replayResolvedRemote(
                track,
                requestId,
                resumePosition: resumePosition,
                expectedQueueEntryId: expectedQueueEntryId,
              );
              return;
            }
          } catch (error) {
            if (_isRemoteCancellationError(error) ||
                !_isCurrentRemoteSelection(
                  track,
                  requestId,
                  expectedQueueEntryId,
                )) {
              rethrow;
            }
            debugPrint(
              '[PlayerController] External stream reconnect failed: ${error.runtimeType}',
            );
          }
          try {
            if (await _refreshAndReplayExternalStream(
              track,
              requestId,
              resumePosition: resumePosition,
              expectedQueueEntryId: expectedQueueEntryId,
            )) {
              return;
            }
          } catch (error) {
            if (_isRemoteCancellationError(error) ||
                !_isCurrentRemoteSelection(
                  track,
                  requestId,
                  expectedQueueEntryId,
                )) {
              rethrow;
            }
            debugPrint(
              '[PlayerController] External stream refresh failed: ${error.runtimeType}',
            );
          }
        }
        // A stale or unreachable URL must not prevent playback through the
        // normal catalog resolver and its fallback.
        await _runCompleteRemotePlaybackRetryCycle(
          track,
          requestId,
          resumePosition: resumePosition,
          expectedQueueEntryId: expectedQueueEntryId,
        );
      },
      onCancelled: () =>
          _clearCancelledRemoteRetryNotice(requestId, expectedQueueEntryId),
      onTerminal: (error, stackTrace) {
        if (!_isCurrentRemoteSelection(
          track,
          requestId,
          expectedQueueEntryId,
        )) {
          return;
        }
        _updateTerminalPlaybackIntent();
        _remotePrefetch.invalidate();
        final failedSnapshot = _remoteTerminalSnapshot(
          track,
          expectedQueueEntryId: expectedQueueEntryId,
          error: error,
          resumePosition: resumePosition,
        ).copyWith(playWhenReady: _playWhenReady);
        _resumePlaybackPosition = failedSnapshot.position;
        _clearRemoteFallbackNotice();
        _pendingRemoteSnapshot = null;
        _markRemoteTerminalFailure(track, requestId, expectedQueueEntryId);
        final errorState = AsyncError<PlayerSnapshot>(error, stackTrace);
        // Retain the last snapshot so LIVE can identify and skip the failed
        // logical item while the provider still exposes the terminal error.
        // ignore: invalid_use_of_internal_member
        state = errorState.copyWithPrevious(AsyncData(failedSnapshot));
        _scheduleLiveAdvanceAfterTerminalRemoteFailure(
          track,
          requestId,
          expectedQueueEntryId,
        );
      },
      onStale: () =>
          _clearCancelledRemoteRetryNotice(requestId, expectedQueueEntryId),
    );
  }

  Future<bool> _canReconnectExternalAudio(TrackInfo track) async {
    if (ref.read(playerServiceProvider) is! AudioSourceUpgradePlayer) {
      return true;
    }
    final previousPolicy = ref.read(audioSourcePolicyProvider);
    final monitor = previousPolicy.useSingleProfile
        ? null
        : ref.read(audioNetworkMonitorProvider);
    final network = await monitor?.current() ?? AudioNetworkKind.unknown;
    if (_disposed || _userPaused || _explicitlyStopped || !_playWhenReady) {
      return false;
    }
    final policy = ref.read(audioSourcePolicyProvider);
    return policy.cacheKey == previousPolicy.cacheKey &&
        policy.allowsUpgrade(network) &&
        (track.streamSource == AudioStreamSource.audioExtension.name
            ? policy.canUseExtensions(network)
            : policy.jioSaavnEnabled);
  }

  Future<bool> _refreshAndReplayExternalStream(
    TrackInfo track,
    int requestId, {
    required Duration resumePosition,
    required String? expectedQueueEntryId,
  }) async {
    // Re-resolve once without the optional source cache. Recovery is not an
    // audio quality promotion: the same quality may have a fresh CDN URL.
    if (_disposed) return false;
    final service = ref.read(playerServiceProvider);
    if (service is! AudioSourceUpgradePlayer) return false;
    var active = true;
    bool selected() =>
        active &&
        !_disposed &&
        !_userPaused &&
        !_explicitlyStopped &&
        _playWhenReady &&
        _isCurrentRemoteSelection(track, requestId, expectedQueueEntryId);
    final initialPolicy = ref.read(audioSourcePolicyProvider);
    final monitor = initialPolicy.useSingleProfile
        ? null
        : ref.read(audioNetworkMonitorProvider);
    try {
      final network = await monitor?.current() ?? AudioNetworkKind.unknown;
      if (!selected()) return false;
      final policy = ref.read(audioSourcePolicyProvider);
      if (policy.cacheKey != initialPolicy.cacheKey ||
          !policy.allowsUpgrade(network)) {
        return false;
      }
      bool allowed() =>
          selected() &&
          (monitor?.lastKnownKind ?? AudioNetworkKind.unknown) == network &&
          ref.read(audioSourcePolicyProvider).cacheKey == policy.cacheKey;
      final snapshot = service.currentSnapshot;
      final duration =
          track.duration ??
          (_snapshotBelongsToTrack(snapshot, track) ? snapshot.duration : null);
      if (!allowed() || duration == null || duration <= Duration.zero) {
        return false;
      }
      final recording = track.withoutAudioTransport().copyWith(
        duration: duration,
      );
      final candidate = await ref
          .read(audioSourceRefreshLookupProvider)(
            recording,
            currentBitrate: 0,
            sourcePreference: policy.sourcePreferenceFor(network),
            shouldContinue: allowed,
          )
          .timeout(const Duration(seconds: 45));
      if (!allowed() || candidate == null || !candidate.isUsable) return false;
      final uri = Uri.tryParse(candidate.streamUrl);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        return false;
      }
      if (candidate.source == AudioStreamSource.audioExtension
          ? !policy.canUseExtensions(network) ||
                !candidate.isVerifiedLosslessExtension
          : candidate.source != AudioStreamSource.jioSaavn ||
                !policy.jioSaavnEnabled) {
        return false;
      }
      final refreshed = _mergeTrackInfo(
        recording,
        TrackInfo(
          id: '',
          title: '',
          artist: '',
          url: '',
          duration: duration,
          streamUrl: candidate.streamUrl,
          streamExtension: candidate.streamExtension,
          streamMimeType: candidate.streamMimeType,
          streamSource: candidate.source.name,
          streamFormatId: candidate.formatId,
          streamCodec: candidate.codec,
          streamBitrate: candidate.bitrate,
          streamSampleRate: candidate.sampleRate,
          streamChannels: candidate.channels,
          streamBitDepth: candidate.bitDepth,
          streamClientProfileKey: '',
          httpHeaders: candidate.httpHeaders ?? const {},
        ),
      );
      await _replayResolvedRemote(
        refreshed,
        requestId,
        resumePosition: resumePosition,
        expectedQueueEntryId: expectedQueueEntryId,
      );
      return true;
    } finally {
      // The timeout cannot stop arbitrary Futures, but it invalidates the
      // provider's continuation guard so a late result cannot be applied.
      active = false;
    }
  }

  PlayerSnapshot _remoteTerminalSnapshot(
    TrackInfo attemptedTrack, {
    required String? expectedQueueEntryId,
    required Object error,
    Duration resumePosition = Duration.zero,
  }) {
    final track = _playingRemoteTrack ?? attemptedTrack;
    final serviceSnapshot = ref.read(playerServiceProvider).currentSnapshot;
    final serviceBelongsToTrack =
        _snapshotBelongsToTrack(serviceSnapshot, track) ||
        _isCachedRemoteSnapshot(serviceSnapshot, track);
    final pending = _pendingRemoteSnapshot;
    final position = serviceBelongsToTrack
        ? serviceSnapshot.position
        : pending?.position ?? Duration.zero;
    final duration =
        track.duration ??
        (serviceBelongsToTrack ? serviceSnapshot.duration : pending?.duration);
    final message = readableAudioStreamError(error).trim();
    return PlayerSnapshot(
      status: PlayerStatus.failed,
      playWhenReady: false,
      title: track.title,
      artist: track.artist,
      album: track.album,
      trackId: track.id.isEmpty ? track.url : track.id,
      queueEntryId: expectedQueueEntryId ?? _currentRemoteQueueEntryId,
      sourceUrl: track.url,
      thumbnailUrl: _stableRemoteThumbnail(
        track,
        serviceBelongsToTrack
            ? serviceSnapshot.thumbnailUrl
            : pending?.thumbnailUrl,
      ),
      position: position < resumePosition ? resumePosition : position,
      duration: duration,
      volume: serviceSnapshot.volume,
      errorMessage: message.isEmpty ? error.toString() : message,
      isRemote: true,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
    );
  }

  Future<void> _runCompleteRemotePlaybackRetryCycle(
    TrackInfo track,
    int requestId, {
    required Duration resumePosition,
    required String? expectedQueueEntryId,
  }) async {
    TrackInfo? resolvedTrack;
    try {
      await _refreshAndReplayRemote(
        track,
        requestId,
        resumePosition: resumePosition,
        expectedQueueEntryId: expectedQueueEntryId,
        mode: AudioResolutionMode.primaryThenFallback,
        onResolved: (value) => resolvedTrack = value,
      );
      return;
    } catch (error, stackTrace) {
      if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
        return;
      }
      final rejectedTrack = resolvedTrack;
      if (rejectedTrack == null ||
          !_isPrimaryInnerTubeStream(rejectedTrack) ||
          !_shouldRecoverRemoteError(rejectedTrack, error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }

      _showRemoteFallbackNotice(
        _streamSourceFor(rejectedTrack),
        error,
        track,
        requestId,
        expectedQueueEntryId,
      );
      await _refreshAndReplayRemote(
        rejectedTrack,
        requestId,
        resumePosition: resumePosition,
        expectedQueueEntryId: expectedQueueEntryId,
        mode: AudioResolutionMode.fallbackOnly,
      );
    }
  }

  void _showRemoteRetryNotice(
    TrackInfo track,
    int requestId,
    String? expectedQueueEntryId,
    int attempt,
    int total,
    Duration resumePosition,
  ) {
    if (!_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }
    final message =
        'Conexión inestable. Reintentando $attempt/'
        '$total…';
    _remoteRetry.setNotice(requestId, message);
    _awaitingPlayback = true;
    _watchPlaybackRecovery();
    _publishRemoteLoadingSnapshot(
      _remoteLoadingSnapshot(track, position: resumePosition),
    );
  }

  void _clearCancelledRemoteRetryNotice(
    int requestId,
    String? expectedQueueEntryId,
  ) {
    final pending = _pendingRemoteSnapshot;
    if (pending?.queueEntryId != expectedQueueEntryId ||
        !_isCurrentPlayRequest(requestId)) {
      return;
    }
    _pendingRemoteSnapshot = null;
    _clearRemoteFallbackNotice(requestId);
    if (!_disposed) {
      state = AsyncData(
        _decorateSnapshot(ref.read(playerServiceProvider).currentSnapshot),
      );
    }
  }

  void _scheduleLiveAdvanceAfterTerminalRemoteFailure(
    TrackInfo track,
    int requestId,
    String? expectedQueueEntryId,
  ) {
    if (_activeRemoteQueueSourceId != liveQueueSourceId ||
        _liveTerminalAdvanceScheduledRequestId == requestId ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length ||
        !_isCurrentRemoteSelection(track, requestId, expectedQueueEntryId)) {
      return;
    }
    final failedIndex = _queueIndex;
    final navigationGeneration = _queueNavigationGeneration;
    _liveTerminalAdvanceScheduledRequestId = requestId;

    unawaited(
      Future<void>(() async {
        if (_liveTerminalAdvanceScheduledRequestId != requestId ||
            navigationGeneration != _queueNavigationGeneration ||
            _activeRemoteQueueSourceId != liveQueueSourceId ||
            _queueIndex != failedIndex ||
            !_isCurrentRemoteSelection(
              track,
              requestId,
              expectedQueueEntryId,
            )) {
          return;
        }
        if (failedIndex + 1 >= _queue.length) {
          await _finishLiveQueue();
        } else {
          await playQueueIndex(failedIndex + 1, automatic: true);
        }
      }).catchError((Object error, StackTrace stackTrace) {
        debugPrint(
          '[PlayerController] LIVE queue could not advance after a terminal '
          'remote failure: $error\n$stackTrace',
        );
      }),
    );
  }

  bool _isCurrentRemoteSelection(
    TrackInfo track,
    int requestId,
    String? expectedQueueEntryId,
  ) {
    if (!_isCurrentPlayRequest(requestId) ||
        (expectedQueueEntryId != null &&
            _currentRemoteQueueEntryId != expectedQueueEntryId)) {
      return false;
    }
    final current = _playingRemoteTrack;
    return current != null &&
        _remoteTrackIdentity(current) == _remoteTrackIdentity(track);
  }

  void _replaceCurrentRemoteTrack(TrackInfo track) {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) {
      return;
    }
    final current = _queue[_queueIndex].remote;
    if (current == null || current.url != track.url) {
      return;
    }
    final next = List<_QueueItem>.of(_queue);
    next[_queueIndex] = next[_queueIndex].withRemoteTrack(
      _preserveCatalogMetadata(current, track),
    );
    _queue = List.unmodifiable(next);
    _publishPlaybackQueue();
  }

  TrackInfo _preserveCatalogMetadata(TrackInfo current, TrackInfo replacement) {
    if (!_sameLogicalRemoteTrack(current, replacement)) return replacement;
    replacement = replacement.copyWith(
      albumBrowseId: replacement.albumBrowseId ?? current.albumBrowseId,
      releaseYear: replacement.releaseYear ?? current.releaseYear,
    );
    if (current.metadataSource != TrackMetadataSource.youtubeMusic ||
        replacement.metadataSource == TrackMetadataSource.youtubeMusic) {
      return replacement;
    }
    return replacement.copyWith(
      title: current.title,
      artist: current.artist,
      thumbnailUrl: current.thumbnailUrl,
      catalogThumbnailUrl: current.catalogThumbnailUrl,
      duration: current.duration,
      album: current.album,
      albumBrowseId: current.albumBrowseId ?? replacement.albumBrowseId,
      releaseYear: current.releaseYear ?? replacement.releaseYear,
      viewCount: current.viewCount,
      artists: current.artists,
      artistBrowseIds: current.artistBrowseIds,
      metadataSource: current.metadataSource,
    );
  }

  Future<TrackInfo> _resolveRemoteTrack(
    TrackInfo track, {
    bool forceRefresh = false,
    bool allowStaleStreamFallback = true,
    AudioResolutionMode mode = AudioResolutionMode.primaryThenFallback,
    AudioResolverFailureCallback? onResolverFailure,
    AudioResolverContinuationCallback? shouldContinue,
  }) async {
    if (!forceRefresh &&
        ref.read(playerServiceProvider) is AudioSourceUpgradePlayer) {
      final downloaded = await _usableDownloadedAudioTrack(track);
      if (downloaded != null) return downloaded;
    }
    if (!forceRefresh &&
        !AppPlatform.isMobile &&
        track.streamUrl != null &&
        track.thumbnailUrl != null) {
      return track;
    }

    return ref
        .read(remoteTrackResolverProvider)
        .resolve(
          track,
          forceRefresh: forceRefresh,
          allowStaleStreamFallback: allowStaleStreamFallback,
          mode: mode,
          onResolverFailure: onResolverFailure,
          shouldContinue: shouldContinue,
        );
  }

  Future<RemotePlaybackSource?> _cachedRemotePlaybackSource(
    TrackInfo track, {
    int? queueIndex,
  }) {
    return RemotePlaybackSourceFactory.cachedSource(
      track: track,
      cachedFile: ref.read(remotePlaybackCacheProvider).cachedFile,
      queueEntryId: _remoteQueueEntryId(queueIndex ?? _queueIndex),
      isOnlyLogicalQueueItem: _queue.length == 1,
    );
  }

  RemotePlaybackSource _networkRemotePlaybackSource(
    TrackInfo track, {
    int? queueIndex,
  }) {
    return RemotePlaybackSourceFactory.network(
      track: track,
      queueEntryId: _remoteQueueEntryId(queueIndex ?? _queueIndex),
      isOnlyLogicalQueueItem: _queue.length == 1,
    );
  }

  String _remoteQueueEntryId(int index) {
    return _remoteQueueEntries.entryIdAt(_queue, index);
  }

  String? get _currentRemoteQueueEntryId {
    return _queueIndex < 0 ? null : _remoteQueueEntryId(_queueIndex);
  }

  bool _isCurrentRemoteQueueEntry(String queueEntryId) =>
      _queueIndex >= 0 &&
      _queueIndex < _queue.length &&
      _queue[_queueIndex].remote != null &&
      _remoteQueueEntryId(_queueIndex) == queueEntryId;

  Future<LocalTrack?> _cachedRemoteTrack(TrackInfo track) {
    return RemotePlaybackSourceFactory.cachedLocal(
      track: track,
      cachedFile: ref.read(remotePlaybackCacheProvider).cachedFile,
    );
  }

  Future<void> playLocal(
    LocalTrack track, {
    List<LocalTrack>? queue,
    bool useNativeQueue = true,
    String? queueSourceId,
  }) {
    _playbackHistoryTracker?.skipActive();
    return _startLocalQueue(
      track,
      queue: queue,
      useNativeQueue: useNativeQueue,
      queueSourceId: queueSourceId,
    );
  }

  Future<void> _startLocalQueue(
    LocalTrack track, {
    List<LocalTrack>? queue,
    bool useNativeQueue = true,
    String? queueSourceId,
    int? initialQueueIndex,
  }) async {
    _prepareQueueSourceTransition(queueSourceId);
    _resetQueueNavigation();
    _clearRecommendationQueueExtension();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    _remotePrefetch.invalidate();
    _remoteQueueEntries.beginGeneration();
    _preparedRemoteAudioSources.clear();
    final service = ref.read(playerServiceProvider);
    final isPlaylistQueue = _playlistIdFromQueueSourceId(queueSourceId) != null;
    _useNativeLocalQueue =
        useNativeQueue ||
        (isPlaylistQueue && service.supportsLocalQueueReplacement);
    _activeLocalQueueSourceId = queueSourceId;
    _activeRemoteQueueSourceId = null;
    _previousRemoteTrackForCache = null;
    if (queue != null && queue.isNotEmpty) {
      _queue = List.unmodifiable(queue.map(_downloadQueueItem));
      _queueIndex = _queue.indexWhere((item) => item.local?.id == track.id);
      if (initialQueueIndex != null &&
          initialQueueIndex >= 0 &&
          initialQueueIndex < _queue.length &&
          _queue[initialQueueIndex].local?.id == track.id) {
        _queueIndex = initialQueueIndex;
      }
      if (_queueIndex < 0) {
        _queue = List.unmodifiable([
          _downloadQueueItem(track),
          ...queue.map(_downloadQueueItem),
        ]);
        _queueIndex = 0;
      }
    } else {
      _queue = [_downloadQueueItem(track)];
      _queueIndex = 0;
    }
    if (_queue.any((item) => item.remote != null)) _useNativeLocalQueue = false;
    _resetShuffleHistory();
    _publishPlaybackQueue();

    await _playQueueItem(_queue[_queueIndex]);
    unawaited(
      ref
          .read(remotePlaybackCacheProvider)
          .retainOnlyTracks(const <TrackInfo>[]),
    );
  }

  /// Restores the playlist that was active when [track] was last played.
  ///
  /// History rows created before playlist context was introduced, deleted
  /// playlists and tracks removed from their former playlist keep the legacy
  /// behavior by using [fallbackQueue].
  Future<void> playFromHistory(
    LocalTrack track, {
    List<LocalTrack>? fallbackQueue,
  }) async {
    final playlistId = track.lastPlayedPlaylistId?.trim();
    if (playlistId != null && playlistId.isNotEmpty) {
      try {
        final repository = ref.read(libraryRepositoryProvider);
        final playlistsFuture = repository.getPlaylists();
        final tracksFuture = repository.getLocalTracks();
        final playlists = await playlistsFuture;
        final libraryTracks = await tracksFuture;

        Playlist? sourcePlaylist;
        for (final playlist in playlists) {
          if (playlist.id == playlistId) {
            sourcePlaylist = playlist;
            break;
          }
        }

        if (sourcePlaylist != null) {
          final tracksById = {
            for (final libraryTrack in libraryTracks)
              libraryTrack.id: libraryTrack,
          };
          final playlistQueue = sourcePlaylist.trackIds
              .map((trackId) => tracksById[trackId])
              .whereType<LocalTrack>()
              .toList(growable: false);
          final selectedIndex = playlistQueue.indexWhere(
            (candidate) => candidate.id == track.id,
          );
          if (selectedIndex >= 0) {
            await playLocal(
              playlistQueue[selectedIndex],
              queue: playlistQueue,
              useNativeQueue: false,
              queueSourceId: playlistQueueSourceId(playlistId),
            );
            return;
          }
        }
      } catch (error) {
        // History must remain playable if its optional context cannot be read.
        debugPrint('Recently played playlist restore failed: $error');
      }
    }

    await playLocal(track, queue: fallbackQueue);
  }

  void replaceLocalQueue(List<LocalTrack> tracks, {String? currentTrackId}) {
    _resetQueueNavigation();
    final previousQueue = _queue;
    final activeItem = _queueIndex >= 0 && _queueIndex < _queue.length
        ? _queue[_queueIndex]
        : null;
    if (tracks.isEmpty) {
      _queue = const [];
      _queueIndex = -1;
      _queueNavigation.restoreShuffleState(
        playedIndices: const <int>[],
        plan: const <int>[],
      );
      _useNativeLocalQueue = true;
      _activeLocalQueueSourceId = null;
      _publishPlaybackQueue();
      unawaited(_stageLocalCrossfade());
      return;
    }

    final activeTrackId =
        currentTrackId ??
        activeItem?.local?.id ??
        state.value?.trackId ??
        ref.read(playerServiceProvider).currentSnapshot.trackId;
    final previousByLocalId = <String, Queue<_QueueItem>>{};
    for (final previous in previousQueue) {
      final local = previous.local;
      if (local != null) {
        (previousByLocalId[local.id] ??= Queue<_QueueItem>()).add(previous);
      }
    }
    _queue = List.unmodifiable(
      tracks.map((track) {
        final occurrences = previousByLocalId[track.id];
        final previous = occurrences != null && occurrences.isNotEmpty
            ? occurrences.removeFirst()
            : null;
        if (previous != null && previous.remote != null) {
          // Reordering the downloads must preserve the audible transport
          // (including an upgrade) and its durable occurrence identity.
          return _QueueItem.hybrid(
            local: track,
            remote: previous.remote,
            logicalEntryId: previous.logicalEntryId,
            remoteQueueEntryId: previous.remoteQueueEntryId,
          );
        }
        return _downloadQueueItem(track);
      }),
    );
    final activeIndex = activeTrackId == null
        ? -1
        : _queue.indexWhere((item) => item.local?.id == activeTrackId);
    if (activeIndex >= 0) {
      _queueIndex = activeIndex;
    } else if (_queueIndex < 0 || _queueIndex >= _queue.length) {
      _queueIndex = 0;
    }
    _resetShuffleHistory();
    _publishPlaybackQueue();
    if (_playingRemoteTrack != null) {
      _remotePrefetch.invalidate();
      unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    } else {
      unawaited(_stageLocalCrossfade());
    }
  }

  static String playlistQueueSourceId(String playlistId) {
    return '$_playlistQueueSourcePrefix$playlistId';
  }

  static String? _playlistIdFromQueueSourceId(String? sourceId) {
    if (sourceId == null || !sourceId.startsWith(_playlistQueueSourcePrefix)) {
      return null;
    }
    final playlistId = sourceId.substring(_playlistQueueSourcePrefix.length);
    return playlistId.isEmpty ? null : playlistId;
  }

  bool isLocalQueueSourceActive(String sourceId) {
    return _activeLocalQueueSourceId == sourceId;
  }

  Future<bool> syncLocalQueueSource(
    String sourceId,
    List<LocalTrack> tracks,
  ) async {
    if (_activeLocalQueueSourceId != sourceId) {
      return false;
    }
    final currentLocalId = _queueIndex >= 0 && _queueIndex < _queue.length
        ? _queue[_queueIndex].local?.id
        : null;
    final remote = _playingRemoteTrack;
    final currentUsesFile =
        remote != null &&
        preparedAudioSourceFor(remote.url)?.uri.scheme == 'file';
    replaceLocalQueue(tracks);
    _activeLocalQueueSourceId = sourceId;
    final service = ref.read(playerServiceProvider);
    final currentSnapshot = state.value ?? service.currentSnapshot;
    final currentTrackId =
        currentLocalId ?? currentSnapshot.trackId ?? currentSnapshot.sourceUrl;
    final currentTrackStillPresent =
        currentTrackId != null &&
        tracks.any((track) => track.id == currentTrackId);
    if (_useNativeLocalQueue && service.supportsLocalQueueReplacement) {
      await service.replaceLocalQueue(tracks, _queueIndex);
    } else if (!currentTrackStillPresent &&
        (!currentSnapshot.isRemote || currentUsesFile)) {
      if (tracks.isNotEmpty) {
        final safeIndex = _queueIndex >= 0 && _queueIndex < tracks.length
            ? _queueIndex
            : 0;
        if (currentUsesFile) {
          await _playQueueItem(_queue[safeIndex]);
        } else {
          await service.replaceLocalQueue(tracks, safeIndex);
        }
      } else {
        await service.stop();
      }
    }
    return true;
  }

  /// Extends or reconciles a logical remote queue without reopening the
  /// currently playing source. Stable per-entry ids keep Android's native
  /// current source mapped correctly even if reconciliation inserts or moves
  /// another item before it.
  Future<bool> syncRemoteQueueSource(
    String sourceId,
    List<TrackInfo> tracks,
  ) async {
    if (_activeRemoteQueueSourceId != sourceId) {
      return false;
    }
    if (tracks.isEmpty) {
      await clearQueueSource(sourceId);
      return true;
    }

    final previousQueue = _queue;
    final previousIndex = _queueIndex;
    final previousCurrent = _playingRemoteTrack;
    final nextQueue = _remoteQueueEntries
        .reconcile(
          tracks.map(_QueueItem.remote).toList(growable: false),
          previousQueue: previousQueue,
        )
        .toList();

    var nextIndex = -1;
    if (previousCurrent != null &&
        previousIndex >= 0 &&
        previousIndex < nextQueue.length &&
        _sameLogicalRemoteTrack(
          nextQueue[previousIndex].remote!,
          previousCurrent,
        )) {
      // Prefer the old numeric position. This is important when two LIVE
      // viewers request the same YouTube video and therefore share an id/url.
      nextIndex = previousIndex;
    } else if (previousCurrent != null) {
      nextIndex = nextQueue.indexWhere(
        (item) => _sameLogicalRemoteTrack(item.remote!, previousCurrent),
      );
    }
    if (nextIndex < 0) {
      nextIndex = previousIndex.clamp(0, nextQueue.length - 1).toInt();
    }

    // Resolution replaces the catalog URL of the active item with a signed
    // stream URL. Preserve that richer object while reconciling the remaining
    // catalog queue; otherwise appending a LIVE request would discard the
    // active transport metadata and trigger unnecessary re-resolution.
    if (previousCurrent != null &&
        nextIndex >= 0 &&
        nextIndex < nextQueue.length &&
        _sameLogicalRemoteTrack(
          nextQueue[nextIndex].remote!,
          previousCurrent,
        )) {
      nextQueue[nextIndex] = _QueueItem.remote(
        previousCurrent,
        remoteQueueEntryId: nextQueue[nextIndex].remoteQueueEntryId,
      );
    }

    _queue = List.unmodifiable(nextQueue);
    _queueIndex = nextIndex;
    _activeRemoteQueueSourceId = sourceId;
    _resetShuffleHistory();
    _publishPlaybackQueue();

    final queueChanged =
        previousQueue.length != _queue.length ||
        previousQueue.asMap().entries.any((entry) {
          if (entry.key >= _queue.length) {
            return true;
          }
          final before = entry.value.remote;
          final after = _queue[entry.key].remote;
          return before == null ||
              after == null ||
              !_sameLogicalRemoteTrack(before, after);
        });
    if (queueChanged) {
      _remotePrefetch.invalidate();
      ref
          .read(remotePlaybackCacheProvider)
          .protectPlaybackWindow(_remoteCacheWindow());
      unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    }
    return true;
  }

  /// Clears a queue owned by [sourceId], regardless of whether it contains
  /// downloaded files or remote streams. Playback itself is intentionally
  /// left to the caller so `clearLiveQueue(stopPlayback: false)` keeps its
  /// existing behavior.
  Future<bool> clearQueueSource(String sourceId) async {
    if (sourceId == liveQueueSourceId) {
      _interruptedLiveQueuePlayback = null;
    }
    final localMatches = _activeLocalQueueSourceId == sourceId;
    final remoteMatches = _activeRemoteQueueSourceId == sourceId;
    if (!localMatches && !remoteMatches) {
      return false;
    }
    if (sourceId == liveQueueSourceId) _suspendedLivePlayback = null;

    _resetQueueNavigation();
    if (_recommendationExtension.sourceId == sourceId) {
      _clearRecommendationQueueExtension();
    }

    if (remoteMatches) {
      ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
      _remotePrefetch.invalidate();
    }
    _queue = const [];
    _queueIndex = -1;
    _queueNavigation.restoreShuffleState(
      playedIndices: const <int>[],
      plan: const <int>[],
    );
    _useNativeLocalQueue = true;
    if (localMatches) {
      _activeLocalQueueSourceId = null;
    }
    if (remoteMatches) {
      _activeRemoteQueueSourceId = null;
    }
    _publishPlaybackQueue();

    final service = ref.read(playerServiceProvider);
    if (remoteMatches && service is NativeRemoteQueuePlayer) {
      await (service as NativeRemoteQueuePlayer).updateRemoteQueue(
        const <RemotePlaybackSource>[],
      );
    }
    if (service is CrossfadeCapablePlayer) {
      await _scheduleCrossfadePreparation(null);
    }
    return true;
  }

  Future<void> removeDeletedLocalTracks(Set<String> trackIds) async {
    if (trackIds.isEmpty) {
      return;
    }

    final snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    final activeItem = _queueIndex >= 0 && _queueIndex < _queue.length
        ? _queue[_queueIndex]
        : null;
    final activeLocal = activeItem?.local;
    final currentRemote = _playingRemoteTrack;
    final activeUri = currentRemote == null
        ? null
        : preparedAudioSourceFor(currentRemote.url)?.uri ??
              Uri.tryParse(currentRemote.streamUrl ?? '');
    final removedCurrent =
        (!snapshot.isRemote &&
            snapshot.trackId != null &&
            trackIds.contains(snapshot.trackId)) ||
        (activeLocal != null &&
            trackIds.contains(activeLocal.id) &&
            activeUri?.scheme == 'file');
    final removedQueuedLocal = _queue.any(
      (item) => item.local != null && trackIds.contains(item.local!.id),
    );
    if (!removedCurrent && !removedQueuedLocal) {
      // Deleting a library item must never reconcile the local backend over
      // an unrelated remote queue (where `_localQueue` is intentionally null).
      return;
    }
    final deletedPaths = <String>{
      for (final item in _queue)
        if (item.local != null && trackIds.contains(item.local!.id))
          p.normalize(File(item.local!.filePath).absolute.path),
    };
    _preparedRemoteAudioSources.removeWhere(
      (_, source) =>
          source.uri.scheme == 'file' &&
          deletedPaths.contains(
            p.normalize(File.fromUri(source.uri).absolute.path),
          ),
    );
    _remotePrefetch.invalidate();
    _removeLocalTracksFromQueue(trackIds);
    final localQueue = _localQueue ?? const <LocalTrack>[];
    final service = ref.read(playerServiceProvider);

    if (removedCurrent) {
      await stop();
      if (_useNativeLocalQueue && service.supportsLocalQueueReplacement) {
        // stop() deliberately preserves the controller queue, while the native
        // player may still hold sources for files that are about to be deleted.
        // Reconcile after stopping so playback remains stopped and every stale
        // source is released before the filesystem cleanup begins.
        await service.replaceLocalQueue(localQueue, 0);
      }
      return;
    }

    if (_useNativeLocalQueue && service.supportsLocalQueueReplacement) {
      await service.replaceLocalQueue(localQueue, _queueIndex);
      unawaited(_stageLocalCrossfade());
    } else if (_playingRemoteTrack != null) {
      // A promoted network source can keep playing when its old downloaded
      // payload is removed. Release deleted files in standby/lookahead before
      // filesystem cleanup, then rebuild against the updated library record.
      final requestId = _playRequestId;
      ref.invalidate(libraryTracksProvider);
      await _scheduleCrossfadePreparation(null);
      await _remotePrefetch.waitForServiceMutations();
      if (!_isCurrentPlayRequest(requestId)) return;
      if (service is NativeRemoteQueuePlayer) {
        await (service as NativeRemoteQueuePlayer).updateRemoteQueue(
          const <RemotePlaybackSource>[],
        );
      }
      if (_isCurrentPlayRequest(requestId)) {
        unawaited(_warmUpcomingRemoteTracks(requestId));
      }
    }
  }

  Future<_LocalPlaybackAttempt> _playLocalTrack(
    LocalTrack track, {
    bool publishFailure = true,
    Duration initialPosition = Duration.zero,
  }) async {
    _activePlaybackIsRemote = false;
    final requestId = ++_playRequestId;
    _changingLocalTrackRequestId = requestId;
    _pendingRemoteSnapshot = null;
    _remoteRetry.resetLoadAndFailureState();
    try {
      if (!track.isExternal && await _purgeLocalTrackIfMissing(track)) {
        return _LocalPlaybackAttempt.unavailable;
      }
      if (!_isCurrentPlayRequest(requestId)) {
        return _LocalPlaybackAttempt.cancelled;
      }

      _explicitlyStopped = false;
      _requestPlayback();
      final service = ref.read(playerServiceProvider);
      await _syncNativePlaybackOptions();
      if (!_isCurrentPlayRequest(requestId)) {
        return _LocalPlaybackAttempt.cancelled;
      }
      final localQueue = _localQueue;
      if (_useNativeLocalQueue &&
          localQueue != null &&
          localQueue.isNotEmpty &&
          _queueIndex >= 0) {
        await service.playLocalQueue(
          localQueue,
          _queueIndex,
          initialPosition: initialPosition,
        );
      } else {
        await service.playLocal(track, initialPosition: initialPosition);
      }
      if (!_isCurrentPlayRequest(requestId)) {
        return _LocalPlaybackAttempt.cancelled;
      }
      _changingLocalTrackRequestId = null;
      if (_startPendingHybridLocalFallback(requestId)) {
        return _LocalPlaybackAttempt.played;
      }
      if (_isCurrentPlayRequest(requestId)) {
        unawaited(_stageLocalCrossfade());
      }
      return _LocalPlaybackAttempt.played;
    } catch (error, stackTrace) {
      if (_isCurrentPlayRequest(requestId)) {
        _pendingHybridLocalFailureEntryId = null;
        if (publishFailure) {
          _updateTerminalPlaybackIntent();
          final failed = ref
              .read(playerServiceProvider)
              .currentSnapshot
              .copyWith(
                status: PlayerStatus.failed,
                playWhenReady: _playWhenReady,
                trackId: track.id,
                title: track.title,
                artist: track.artist,
                album: track.album,
                sourceUrl: track.sourceUrl,
                isRemote: false,
                errorMessage: readableAudioStreamError(error),
              );
          _observePlaybackHistory(failed);
          // System media sessions also need the terminal snapshot. A bare
          // AsyncError has no value and would leave their last loading intent
          // active after the source has already failed.
          final errorState = AsyncError<PlayerSnapshot>(error, stackTrace);
          // ignore: invalid_use_of_internal_member
          state = errorState.copyWithPrevious(AsyncData(failed));
        } else {
          debugPrint(
            '[PlayerController] local source failed; using its catalog '
            'fallback: $error',
          );
        }
        return _LocalPlaybackAttempt.unavailable;
      }
      return _LocalPlaybackAttempt.cancelled;
    } finally {
      if (_changingLocalTrackRequestId == requestId) {
        _changingLocalTrackRequestId = null;
      }
    }
  }

  Future<bool> _purgeLocalTrackIfMissing(LocalTrack track) async {
    try {
      final result = await ref
          .read(localLibraryReconcilerProvider)
          .reconcile(tracks: [track]);
      if (!result.changed) {
        return false;
      }

      _removeLocalTracksFromQueue(result.removedTrackIds);
      ref
        ..invalidate(libraryTracksProvider)
        ..invalidate(historyProvider)
        ..invalidate(playlistsControllerProvider);
      return result.removedTrackIds.contains(track.id);
    } catch (error) {
      // A transient filesystem/database error should not block a playable file.
      debugPrint('Local track availability check failed: $error');
      return false;
    }
  }

  void _removeLocalTracksFromQueue(Set<String> trackIds) {
    if (trackIds.isEmpty || _queue.isEmpty) {
      return;
    }

    final activeItem = _queueIndex >= 0 && _queueIndex < _queue.length
        ? _queue[_queueIndex]
        : null;
    final activeId = activeItem?.id;
    final activeEntryId = activeItem?.remoteQueueEntryId;
    final nextQueue = <_QueueItem>[];
    var changed = false;
    for (final item in _queue) {
      final local = item.local;
      if (local == null || !trackIds.contains(local.id)) {
        nextQueue.add(item);
      } else if (item.remote != null) {
        // A synchronized/catalog-backed entry survives removal of its local
        // file. Its next playback transparently falls back to streaming.
        var remote = item.remote!;
        if (Uri.tryParse(remote.streamUrl ?? '')?.scheme == 'file') {
          remote = remote.withoutAudioTransport();
        }
        nextQueue.add(item.withoutLocal().withRemoteTrack(remote));
        changed = true;
      } else {
        changed = true;
      }
    }
    if (!changed) {
      return;
    }

    _resetQueueNavigation();
    _queue = List.unmodifiable(nextQueue);
    _queueIndex = activeId == null
        ? -1
        : _queue.indexWhere(
            (item) => activeEntryId == null
                ? item.id == activeId
                : item.remoteQueueEntryId == activeEntryId,
          );
    if (_queue.isEmpty) {
      _useNativeLocalQueue = true;
      if (_activeLocalQueueSourceId != liveQueueSourceId) {
        _activeLocalQueueSourceId = null;
      }
    }
    _resetShuffleHistory();
    _publishPlaybackQueue();
  }

  Future<void> pause() async {
    final service = ref.read(playerServiceProvider);
    final current = state.value ?? service.currentSnapshot;
    final pendingRemote = _pendingRemoteSnapshot;
    final pendingSourceActivated =
        pendingRemote != null &&
        service.currentSnapshot.status == PlayerStatus.playing &&
        _snapshotMatchesPending(service.currentSnapshot, pendingRemote);
    final pending =
        _awaitingPlayback ||
        (pendingRemote != null && !pendingSourceActivated) ||
        _changingLocalTrack;
    _observePlaybackHistory(current.copyWith(status: PlayerStatus.paused));
    _userPaused = true;
    _releasePlaybackIntent();
    _resetQueueNavigation();
    if (pending) _cancelPendingPlaybackForPause();
    _remotePrefetch.invalidate();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    state = AsyncData(
      current.copyWith(
        status: PlayerStatus.paused,
        playWhenReady: false,
        position: _resumePlaybackPosition ?? current.position,
      ),
    );
    await service.pause();
  }

  Future<void> resume() async {
    final snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    if ((_resumeNeedsReload ||
            snapshot.status == PlayerStatus.failed ||
            snapshot.status == PlayerStatus.stopped ||
            snapshot.status == PlayerStatus.completed ||
            _explicitlyStopped) &&
        _queueIndex >= 0 &&
        _queueIndex < _queue.length) {
      final resumePosition = _resumePlaybackPosition;
      await _playQueueItem(
        _queue[_queueIndex],
        initialPosition: resumePosition ?? Duration.zero,
      );
      return;
    }
    _explicitlyStopped = false;
    _requestPlayback();
    state = AsyncData(snapshot.copyWith(playWhenReady: true));
    await ref.read(playerServiceProvider).resume();
    unawaited(_warmUpcomingRemoteTracks(_playRequestId));
  }

  Future<void> togglePlayPause() async {
    final snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    if (snapshot.wantsToPlay) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> playPrevious() async {
    _resetQueueNavigation();
    if (_queue.isEmpty) {
      return;
    }
    _playbackHistoryTracker?.skipActive();
    final previousRemoteTrack = _playingRemoteTrack;
    _queueIndex = _queueNavigation.previousIndex();
    if (_queue[_queueIndex].remote != null) {
      _previousRemoteTrackForCache = previousRemoteTrack;
    }
    _markCurrentQueueIndexPlayed();
    _publishPlaybackQueue();
    unawaited(_maybeExtendRecommendationQueue());
    await _playQueueItem(_queue[_queueIndex]);
  }

  void _resetQueueNavigation() {
    // Invalidate a Next that may be suspended while related radio is loading.
    // _playRequestId protects player I/O, while this generation also protects
    // the logical index before that obsolete operation starts new I/O.
    _queueNavigationGeneration++;
    _nextNavigationInFlight = null;
    _nextNavigationStartedAt = null;
    _completionToken = null;
    _hybridLocalFallbackEntryId = null;
    _pendingHybridLocalFailureEntryId = null;
  }

  Future<void> playNext({bool automatic = false}) {
    final inFlight = _nextNavigationInFlight;
    if (inFlight != null) {
      final startedAt = _nextNavigationStartedAt;
      if (startedAt == null ||
          DateTime.now().difference(startedAt) < _nextNavigationMaxWait) {
        return inFlight;
      }
      // A stalled resolver must not make the Next button unusable until the
      // current song ends. Invalidate the old transition; its generation and
      // play-request checks will make any late completion harmless.
      _queueNavigationGeneration++;
      _nextNavigationInFlight = null;
      _nextNavigationStartedAt = null;
      _playRequestId++;
      _pendingRemoteSnapshot = null;
      _remoteRetry.resetForSelection();
    }

    final generation = _queueNavigationGeneration;
    final operation = _performPlayNext(
      automatic: automatic,
      navigationGeneration: generation,
    );
    _nextNavigationInFlight = operation;
    _nextNavigationStartedAt = DateTime.now();
    return operation.whenComplete(() {
      if (identical(_nextNavigationInFlight, operation)) {
        _nextNavigationInFlight = null;
        _nextNavigationStartedAt = null;
      }
    });
  }

  Future<void> _performPlayNext({
    required bool automatic,
    required int navigationGeneration,
  }) async {
    if (navigationGeneration != _queueNavigationGeneration) {
      return;
    }
    if (isLiveQueueActive) {
      if (_queue.isEmpty || _queueIndex + 1 >= _queue.length) {
        if (!automatic) _playbackHistoryTracker?.skipActive();
        await _finishLiveQueue();
      } else {
        await playQueueIndex(_queueIndex + 1, automatic: automatic);
      }
      return;
    }
    if (_queue.isEmpty) {
      return;
    }
    if (automatic && _repeatMode == PlaybackRepeatMode.one) {
      await _playQueueItem(_queue[_queueIndex], automaticTransition: true);
      return;
    }

    final waitsForRecommendationGrowth = _shuffleEnabled
        ? () {
            _ensureShufflePlan();
            return _shufflePlan.isEmpty;
          }()
        : _queueIndex >= _queue.length - 1;
    if (waitsForRecommendationGrowth) {
      await _maybeExtendRecommendationQueue(atQueueEnd: true);
      if (navigationGeneration != _queueNavigationGeneration ||
          _queue.isEmpty ||
          _queueIndex < 0 ||
          _queueIndex >= _queue.length) {
        return;
      }
    }

    if (navigationGeneration != _queueNavigationGeneration) {
      return;
    }
    final nextIndex = _nextQueueIndex(automatic: automatic);
    if (nextIndex < 0) {
      if (automatic) {
        _releasePlaybackIntent();
        final current = state.value;
        if (current != null) {
          state = AsyncData(current.copyWith(playWhenReady: false));
        }
      }
      return;
    }

    if (!automatic) _playbackHistoryTracker?.skipActive();
    final previousRemoteTrack = _playingRemoteTrack;
    _queueIndex = nextIndex;
    if (_queue[_queueIndex].remote != null) {
      _previousRemoteTrackForCache = previousRemoteTrack;
    }
    _markCurrentQueueIndexPlayed();
    _publishPlaybackQueue();
    unawaited(_maybeExtendRecommendationQueue());
    await _playQueueItem(_queue[_queueIndex], automaticTransition: automatic);
  }

  Future<void> playQueueIndex(int index, {bool automatic = false}) async {
    _resetQueueNavigation();
    if (index < 0 || index >= _queue.length) {
      return;
    }
    if (index == _queueIndex) {
      if (state.value?.wantsToPlay != true) await resume();
      return;
    }
    if (!automatic) _playbackHistoryTracker?.skipActive();
    final previousRemoteTrack = _playingRemoteTrack;
    _queueIndex = index;
    if (_queue[_queueIndex].remote != null) {
      _previousRemoteTrackForCache = previousRemoteTrack;
    }
    _markCurrentQueueIndexPlayed();
    _publishPlaybackQueue();
    unawaited(_maybeExtendRecommendationQueue());
    await _playQueueItem(_queue[index]);
  }

  /// Reorders only the active playback queue. The library/playlist itself is
  /// left unchanged. On Android, just_audio receives the same order so its
  /// native next-track behavior stays in sync without restarting the current
  /// item.
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    if (oldIndex < 0 ||
        oldIndex >= _queue.length ||
        newIndex < 0 ||
        newIndex >= _queue.length ||
        oldIndex == newIndex ||
        _queue.length < 2) {
      return;
    }
    _resetQueueNavigation();

    _queueNavigation.reorder(oldIndex, newIndex);
    _resetShuffleHistory();
    _publishPlaybackQueue();

    final localQueue = _localQueue;
    final service = ref.read(playerServiceProvider);
    if (_useNativeLocalQueue &&
        localQueue != null &&
        service.supportsLocalQueueReplacement) {
      await service.replaceLocalQueue(localQueue, _queueIndex);
      unawaited(_stageLocalCrossfade());
      return;
    }
    if (_queueIndex >= 0 &&
        _queueIndex < _queue.length &&
        _queue[_queueIndex].remote != null) {
      _remotePrefetch.invalidate();
      unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    } else {
      unawaited(_stageLocalCrossfade());
    }
  }

  Future<void> stop() async {
    _playbackHistoryTracker?.update(track: null, status: PlayerStatus.stopped);
    _releasePlaybackIntent();
    _userPaused = false;
    _resumeNeedsReload = false;
    _resetQueueNavigation();
    ref.read(remotePlaybackCacheProvider).cancelPlaybackWarmups();
    _remotePrefetch.invalidate();
    _invalidateCrossfadePreparations();
    _playRequestId++;
    _changingLocalTrackRequestId = null;
    _pendingRemoteSnapshot = null;
    _remoteRetry.resetLoadAndFailureState();
    _explicitlyStopped = true;
    final current = state.value;
    if (current != null) {
      state = AsyncData(
        current.copyWith(status: PlayerStatus.stopped, playWhenReady: false),
      );
    }
    await ref.read(playerServiceProvider).stop();
    await _scheduleCrossfadePreparation(null);
    await ref
        .read(remotePlaybackCacheProvider)
        .retainOnlyTracks(const <TrackInfo>[]);
  }

  Future<void> seek(Duration position) async {
    if (_resumeNeedsReload && !_playWhenReady) {
      // A paused restored queue has no native source loaded yet. Seeking must
      // update its deferred resume point, not the outgoing LIVE source.
      final current = state.value;
      final duration = current?.duration;
      final upper = duration?.inMicroseconds ?? position.inMicroseconds;
      final clamped = Duration(
        microseconds: position.inMicroseconds.clamp(0, math.max(0, upper)),
      );
      _resumePlaybackPosition = clamped;
      if (current != null) {
        state = AsyncData(current.copyWith(position: clamped));
      }
      return;
    }
    final seekRequestId = ++_seekRequestId;
    final playRequestId = _playRequestId;
    await ref.read(playerServiceProvider).seek(position);
    if (_disposed ||
        seekRequestId != _seekRequestId ||
        playRequestId != _playRequestId) {
      return;
    }
    if (_playingRemoteTrack != null) {
      _remotePrefetch.invalidate();
      unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    } else {
      unawaited(_stageLocalCrossfade());
    }
  }

  Future<void> setVolume(double volume) async {
    await ref.read(playerServiceProvider).setVolume(volume);
  }

  void toggleShuffle() {
    setShuffleEnabled(!_shuffleEnabled);
  }

  void setShuffleEnabled(bool enabled) {
    if (isLiveQueueActive && enabled) return;
    if (_shuffleEnabled == enabled) {
      return;
    }
    _resetQueueNavigation();
    _shuffleEnabled = enabled;
    _resetShuffleHistory();
    _syncPlaybackOptions();
    _remotePrefetch.invalidate();
    unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    unawaited(_stageLocalCrossfade());
  }

  void cycleRepeatMode() {
    setRepeatMode(switch (_repeatMode) {
      PlaybackRepeatMode.off => PlaybackRepeatMode.all,
      PlaybackRepeatMode.all => PlaybackRepeatMode.one,
      PlaybackRepeatMode.one => PlaybackRepeatMode.off,
    });
  }

  Future<bool> toggleCurrentFavorite() async {
    final snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    if (snapshot.isExternal) return false;

    final playlists = ref.read(playlistsControllerProvider.notifier);
    if (_queueIndex >= 0 && _queueIndex < _queue.length) {
      final current = _queue[_queueIndex];
      final local = current.local;
      if (local != null) {
        return playlists.toggleFavorite(local.id);
      }
      final remote = current.remote;
      if (remote != null) return playlists.toggleFavoriteRemote(remote);
    }

    final trackId = snapshot.trackId?.trim();
    if (trackId == null || trackId.isEmpty) return false;
    if (!snapshot.isRemote) return playlists.toggleFavorite(trackId);

    final sourceUrl = snapshot.sourceUrl?.trim();
    if (sourceUrl == null || sourceUrl.isEmpty) return false;
    final remote =
        currentRemoteTrackFor(sourceUrl) ??
        TrackInfo(
          id: trackId,
          title: snapshot.title ?? 'Untitled',
          artist: snapshot.artist ?? 'Unknown',
          url: sourceUrl,
          thumbnailUrl: snapshot.thumbnailUrl,
          duration: snapshot.duration,
          album: snapshot.album,
        );
    return playlists.toggleFavoriteRemote(remote);
  }

  void setRepeatMode(PlaybackRepeatMode mode) {
    if (isLiveQueueActive && mode != PlaybackRepeatMode.off) return;
    if (_repeatMode == mode) {
      return;
    }
    _resetQueueNavigation();
    _repeatMode = mode;
    _syncPlaybackOptions();
    _remotePrefetch.invalidate();
    unawaited(_warmUpcomingRemoteTracks(_playRequestId));
    unawaited(_stageLocalCrossfade());
  }

  Future<void> _playQueueItem(
    _QueueItem item, {
    bool automaticTransition = false,
    Duration initialPosition = Duration.zero,
  }) async {
    final local = item.local;
    if (local != null) {
      final catalog = item.remote ?? _catalogTrackForDownload(local);
      if (catalog != null &&
          !local.isExternal &&
          ref.read(playerServiceProvider) is AudioSourceUpgradePlayer) {
        _useNativeLocalQueue = false;
        final next = List<_QueueItem>.of(_queue);
        next[_queueIndex] = item.withRemoteTrack(catalog);
        _queue = List.unmodifiable(next);
        await _playRemoteTrack(
          catalog,
          automaticTransition: automaticTransition,
          initialPosition: initialPosition,
        );
        return;
      }
      final wasLive = isLiveQueueActive;
      final previousIndex = _queueIndex;
      final operation = _playLocalTrack(
        local,
        publishFailure: item.remote == null,
        initialPosition: initialPosition,
      );
      final requestId = _playRequestId;
      final result = await operation;
      if (result == _LocalPlaybackAttempt.played ||
          result == _LocalPlaybackAttempt.cancelled) {
        return;
      }
      if (wasLive &&
          item.remote == null &&
          !_disposed &&
          !_userPaused &&
          !_explicitlyStopped &&
          _isCurrentPlayRequest(requestId)) {
        if (_queueIndex < 0 && _queue.isNotEmpty) {
          // A missing file was removed; its successor now occupies its old
          // slot. Do not restart the requests that already played before it.
          _queueIndex = previousIndex - 1;
        }
        final navigationGeneration = _queueNavigationGeneration;
        unawaited(
          Future<void>(() async {
            if (!_disposed &&
                isLiveQueueActive &&
                _isCurrentPlayRequest(requestId) &&
                navigationGeneration == _queueNavigationGeneration &&
                !_userPaused &&
                !_explicitlyStopped) {
              await playNext(automatic: true);
            }
          }).catchError((Object error, StackTrace stackTrace) {
            debugPrint(
              '[PlayerController] LIVE local failure could not advance: $error\n$stackTrace',
            );
          }),
        );
      }
    }

    final remote = item.remote;
    if (remote != null) {
      await _playRemoteTrack(
        remote,
        automaticTransition: automaticTransition,
        initialPosition: initialPosition,
      );
    }
  }

  Future<void> _warmUpcomingRemoteTracks(int requestId) async {
    if (_audioQualityUpgradeJob != null &&
        ref.read(audioQualityUpgradeStateProvider).active) {
      return;
    }
    final cache = ref.read(remotePlaybackCacheProvider);
    final service = ref.read(playerServiceProvider);
    final plan = _remotePrefetchPlan();
    if (plan == null) {
      return;
    }
    final retainedEntryIds = <String>{
      plan.currentQueueEntryId,
      for (final entry in plan.upcoming) entry.queueEntryId,
    };
    _preparedRemoteAudioSources.removeWhere(
      (entryId, _) => !retainedEntryIds.contains(entryId),
    );
    await _remotePrefetch.prepare(
      plan: plan,
      cacheEnabled: cache.isEnabled,
      isCurrent: () =>
          _isRemotePrefetchCurrent(requestId, plan.currentQueueEntryId),
      retainOnlyTracks: (tracks) => cache.retainOnlyTracks(tracks),
      cachedFile: (track) async {
        // A permanent library file takes precedence over the temporary cache.
        // Resolve its file transport below so the format travels with it too.
        if (await _libraryDownloadFor(track) != null) return null;
        return cache.cachedFile(track);
      },
      warmResolved: (track) {
        final uri = Uri.tryParse(track.streamUrl ?? '');
        return uri?.scheme == 'file'
            ? Future.value(File.fromUri(uri!))
            : cache.warmResolved(track);
      },
      resolve: (track, shouldContinue) =>
          _resolveRemoteTrack(track, shouldContinue: shouldContinue),
      networkSource: (track, queueIndex) =>
          _networkRemotePlaybackSource(track, queueIndex: queueIndex),
      onSourcePrepared: _rememberPreparedAudioSource,
      service: service,
      prepareCrossfade: service is CrossfadeCapablePlayer
          ? _scheduleCrossfadePreparation
          : null,
    );
  }

  Future<void> _stageLocalCrossfade() async {
    LocalTrack? successor;
    if (_queue.length > 1 &&
        _queueIndex >= 0 &&
        _queueIndex < _queue.length &&
        _queue[_queueIndex].local != null &&
        _repeatMode != PlaybackRepeatMode.one) {
      int nextIndex;
      if (_shuffleEnabled) {
        _ensureShufflePlan();
        nextIndex = _shufflePlan.isEmpty ? -1 : _shufflePlan.first;
      } else if (_queueIndex < _queue.length - 1) {
        nextIndex = _queueIndex + 1;
      } else {
        nextIndex = _repeatMode == PlaybackRepeatMode.all ? 0 : -1;
      }
      if (nextIndex >= 0 && nextIndex < _queue.length) {
        successor = _queue[nextIndex].local;
      }
    }
    await _scheduleCrossfadePreparation(
      successor == null ? null : LocalCrossfadePlaybackSource(successor),
    );
  }

  void _invalidateCrossfadePreparations() {
    _crossfadePreparation.invalidate();
  }

  Future<void> _scheduleCrossfadePreparation(CrossfadePlaybackSource? source) {
    if (source != null && _resumeNeedsReload && !_playWhenReady) {
      // A restored/cancelled selection has no active source yet. Keep its
      // standby unloaded until an explicit Play requests the native queue.
      return Future<void>.value();
    }
    if (source != null &&
        _audioQualityUpgradeJob != null &&
        ref.read(audioQualityUpgradeStateProvider).active) {
      return Future<void>.value();
    }
    return _crossfadePreparation.schedule(
      isDisposed: () => _disposed,
      service: () => ref.read(playerServiceProvider),
      source: source,
      onError: (error, stackTrace) {
        debugPrint('Crossfade preparation failed: $error\n$stackTrace');
      },
    );
  }

  bool _isRemotePrefetchCurrent(int requestId, String currentQueueEntryId) {
    return !_disposed &&
        !_explicitlyStopped &&
        !_userPaused &&
        _playWhenReady &&
        _isCurrentPlayRequest(requestId) &&
        _playingRemoteTrack != null &&
        _currentRemoteQueueEntryId == currentQueueEntryId;
  }

  RemotePrefetchPlan? _remotePrefetchPlan() {
    if (_shuffleEnabled) {
      _ensureShufflePlan();
    }
    return RemotePrefetchPlanner.build(
      queue: _queue.map((item) => item.remote).toList(growable: false),
      currentIndex: _queueIndex,
      queueGeneration: _remoteQueueEntries.generation,
      queueEntryIds: _queue
          .map((item) => item.remoteQueueEntryId)
          .toList(growable: false),
      shuffleEnabled: _shuffleEnabled,
      shufflePlan: _shufflePlan,
      repeatMode: _repeatMode,
      actualPreviousTrack: _previousRemoteTrackForCache,
      depth: _remotePrefetchDepth,
    );
  }

  List<TrackInfo> _remoteCacheWindow() {
    return _remotePrefetchPlan()?.cacheWindow ?? const <TrackInfo>[];
  }

  String _remoteTrackIdentity(TrackInfo track) {
    return PlaybackIdentity.remoteTrack(track);
  }

  bool _sameLogicalRemoteTrack(TrackInfo first, TrackInfo second) {
    return PlaybackIdentity.sameRemoteTrack(first, second);
  }

  List<LocalTrack>? get _localQueue {
    if (_queue.isEmpty || _queue.any((item) => item.local == null)) {
      return null;
    }
    return _queue.map((item) => item.local!).toList(growable: false);
  }

  bool _syncQueueIndexFromSnapshot(PlayerSnapshot snapshot) {
    if (_changingLocalTrack) {
      return false;
    }
    final trackId = snapshot.trackId;
    if (trackId == null || trackId.isEmpty || _queue.isEmpty) {
      return false;
    }

    var index = -1;
    final queueEntryId = snapshot.queueEntryId;
    if (queueEntryId != null && queueEntryId.isNotEmpty) {
      // Only the durable occurrence id can distinguish duplicate songs. A
      // reorder still validates the item now occupying the current index.
      if (_isCurrentRemoteQueueEntry(queueEntryId)) {
        _markCurrentQueueIndexPlayed();
        return false;
      }
      for (var candidate = 0; candidate < _queue.length; candidate++) {
        if (_queue[candidate].remote != null &&
            _remoteQueueEntryId(candidate) == queueEntryId) {
          index = candidate;
          break;
        }
      }
    }
    if (index < 0) {
      bool matches(_QueueItem item) =>
          item.local?.id == trackId ||
          item.remote?.id == trackId ||
          item.remote?.url == trackId ||
          item.id == trackId;
      // Controller-managed players may report only a track identity. Keep an
      // explicitly selected duplicate occurrence until a durable native entry
      // id identifies another one; indexWhere would jump to its first copy.
      if ((queueEntryId == null || queueEntryId.isEmpty) &&
          _queueIndex >= 0 &&
          _queueIndex < _queue.length &&
          matches(_queue[_queueIndex])) {
        _markCurrentQueueIndexPlayed();
        return false;
      }
      index = _queue.indexWhere(matches);
    }
    if (index < 0) {
      return false;
    }
    if (index == _queueIndex) {
      _markCurrentQueueIndexPlayed();
      return false;
    }
    _queueIndex = index;
    _remoteRetry.resetLoadAndFailureState();
    _markCurrentQueueIndexPlayed();
    _publishPlaybackQueue();
    return true;
  }

  void _observePlaybackHistory(PlayerSnapshot snapshot) {
    final tracker = _playbackHistoryTracker;
    if (tracker == null || !tracker.isEnabled) return;
    tracker.update(
      track: _playbackHistoryTrackFor(snapshot),
      status: snapshot.status == PlayerStatus.playing && snapshot.isBuffering
          ? PlayerStatus.loading
          : snapshot.status,
      nativeRepeatCount: snapshot.nativeRepeatCount,
    );
  }

  PlaybackHistoryTrack? _playbackHistoryTrackFor(PlayerSnapshot snapshot) {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) {
      return null;
    }

    final item = _queue[_queueIndex];
    final local = item.local;
    if (snapshot.isExternal && local?.isDeviceLibraryTrack != true) return null;
    final remote = item.remote;
    final matchesLocal =
        local != null &&
        (snapshot.trackId == local.id ||
            (remote != null && _snapshotBelongsToTrack(snapshot, remote)));
    final usesLocal = local != null && (matchesLocal || remote == null);
    final favorite =
        usesLocal &&
        !local.isExternal &&
        ref.read(favoriteTrackIdsProvider).contains(local.id);
    final remoteEntryId = usesLocal ? null : _currentRemoteQueueEntryId;
    // Position, playback status, intent and volume don't affect the catalog
    // metadata. Reuse the canonical artists, video id and history record
    // until the queue item, fallback source information or local favorite
    // state actually changes; keep observing every status for qualification.
    final metadataKey = (
      item: item,
      localSourceId: _activeLocalQueueSourceId,
      request: _playRequestId,
      index: _queueIndex,
      remoteEntryId: remoteEntryId,
      favorite: favorite,
      snapshotTrackId: snapshot.trackId,
      snapshotEntryId: snapshot.queueEntryId,
      sourceUrl: snapshot.sourceUrl,
      title: snapshot.title,
      album: snapshot.album,
      thumbnail: snapshot.thumbnailUrl,
      duration: snapshot.duration,
      isRemote: snapshot.isRemote,
    );
    if (_historyMetadataKey == metadataKey) return _historyMetadata;

    PlaybackHistoryTrack? metadata;
    if (usesLocal) {
      PlaybackEventSource? sourceOverride;
      if (snapshot.isRemote && remote != null) {
        final resolvedTransport = Uri.tryParse(remote.streamUrl ?? '');
        final transport = resolvedTransport?.hasScheme == true
            ? resolvedTransport
            : _preparedRemoteAudioSources[_currentRemoteQueueEntryId]?.uri;
        final usesDownloadedFile =
            transport?.scheme == 'file' &&
            transport == File(local.filePath).absolute.uri;
        sourceOverride = usesDownloadedFile
            ? PlaybackEventSource.downloaded
            : PlaybackEventSource.streaming;
      }
      metadata = PlaybackHistoryTrackFactory.local(
        snapshot:
            matchesLocal && (snapshot.trackId != local.id || snapshot.isRemote)
            ? snapshot.copyWith(trackId: local.id, isRemote: false)
            : snapshot,
        track: local,
        playRequestId: _playRequestId,
        queueIndex: _queueIndex,
        queueSourceId: _activeLocalQueueSourceId,
        playlistId: _playlistIdFromQueueSourceId(_activeLocalQueueSourceId),
        isFavorite: favorite,
        catalog: remote,
        catalogQueueEntryId: remote == null ? null : _currentRemoteQueueEntryId,
        sourceOverride: sourceOverride,
      );
    } else if (remote != null) {
      metadata = PlaybackHistoryTrackFactory.remote(
        snapshot: snapshot,
        track: remote,
        expectedQueueEntryId: remoteEntryId,
      );
    }
    _historyMetadataKey = metadataKey;
    _historyMetadata = metadata;
    return metadata;
  }

  Future<void> flushPlaybackHistory() async {
    await _playbackHistoryTracker?.flush();
  }

  /// Quiesces pending writes before recommendation rows are deleted.
  Future<void> resetRecommendationHistoryTracking() async {
    await _playbackHistoryTracker?.reset();
  }

  /// Prevents playback snapshots from writing into a database while a backup
  /// transaction replaces it. Pending writes are fully drained first.
  Future<void> suspendRecommendationHistoryTracking() async {
    _recommendationHistorySuspended = true;
    await _playbackHistoryTracker?.setEnabled(false);
  }

  Future<void> resumeRecommendationHistoryTracking() async {
    _recommendationHistorySuspended = false;
    if (_disposed) {
      return;
    }
    final enabled =
        ref
            .read(settingsControllerProvider)
            .asData
            ?.value
            .recommendationHistoryEnabled ??
        false;
    final tracker = _playbackHistoryTracker;
    await tracker?.setEnabled(enabled);
    if (enabled &&
        tracker != null &&
        identical(_playbackHistoryTracker, tracker)) {
      final service = ref.read(playerServiceProvider);
      final current = state.value ?? service.currentSnapshot;
      _observePlaybackHistory(_decorateSnapshot(current));
    }
  }

  void _publishPlaybackQueue() {
    ref
        .read(playbackQueueProvider.notifier)
        .replace(
          _queue.map((item) => item.presentation).toList(growable: false),
          _queueIndex,
        );
    _sessionCheckpoint?.schedule(immediate: true);
  }

  int _nextQueueIndex({required bool automatic}) {
    return _queueNavigation.nextIndex(automatic: automatic);
  }

  void _ensureShufflePlan() {
    _queueNavigation.ensureShufflePlan();
  }

  void _resetShuffleHistory() {
    _queueNavigation.resetShuffleHistory();
  }

  void _markCurrentQueueIndexPlayed() {
    _queueNavigation.markCurrentIndexPlayed();
  }

  PlayerSnapshot _decorateSnapshot(PlayerSnapshot snapshot) {
    final remote = _playingRemoteTrack;
    if (remote != null) {
      final cachedRemote = _isCachedRemoteSnapshot(snapshot, remote);
      snapshot = snapshot.copyWith(
        title: remote.title.trim().isEmpty ? snapshot.title : remote.title,
        artist: remote.artist.trim().isEmpty ? snapshot.artist : remote.artist,
        album: remote.album ?? snapshot.album,
        trackId: cachedRemote
            ? (remote.id.isEmpty ? remote.url : remote.id)
            : snapshot.trackId,
        sourceUrl: remote.url,
        queueEntryId:
            snapshot.queueEntryId ??
            (_snapshotBelongsToTrack(snapshot, remote) || cachedRemote
                ? _currentRemoteQueueEntryId
                : null),
        // just_audio publishes the MediaItem artwork again after the source
        // is loaded. Keep the artwork selected by the search result instead
        // of allowing extractor metadata to swap in another crop mid-load.
        thumbnailUrl: _stableRemoteThumbnail(remote, snapshot.thumbnailUrl),
        duration: remote.duration ?? snapshot.duration,
        isRemote: true,
        playWhenReady: _playWhenReady,
        shuffleEnabled: _shuffleEnabled,
        repeatMode: _repeatMode,
      );
    }

    final fallbackNotice = _fallbackNoticeFor(_playRequestId);
    if (fallbackNotice != null && remote != null) {
      if (snapshot.status == PlayerStatus.playing ||
          snapshot.status == PlayerStatus.paused) {
        _clearRemoteFallbackNotice(_playRequestId);
      } else if (snapshot.status == PlayerStatus.failed &&
          _isFallbackInnerTubeStream(remote)) {
        // The definitive fallback failure can now be reported by the retry
        // path; the previous source's recovery notice is no longer relevant.
        _clearRemoteFallbackNotice(_playRequestId);
      }
    }

    final pending = _pendingRemoteSnapshot;
    if (pending != null && !_snapshotMatchesPending(snapshot, pending)) {
      return pending.copyWith(
        playWhenReady: _playWhenReady,
        volume: snapshot.volume,
        // Never borrow artwork from the outgoing snapshot while the new
        // remote item is loading; doing so leaves the player showing the
        // previous cover during a mixed local/stream transition.
        thumbnailUrl: pending.thumbnailUrl ?? snapshot.thumbnailUrl,
        shuffleEnabled: _shuffleEnabled,
        repeatMode: _repeatMode,
      );
    }

    if (snapshot.playWhenReady == _playWhenReady &&
        snapshot.shuffleEnabled == _shuffleEnabled &&
        snapshot.repeatMode == _repeatMode) {
      return snapshot;
    }
    return snapshot.copyWith(
      playWhenReady: _playWhenReady,
      shuffleEnabled: _shuffleEnabled,
      repeatMode: _repeatMode,
    );
  }

  String? _stableRemoteThumbnail(TrackInfo track, [String? fallback]) {
    if (_queueIndex >= 0 && _queueIndex < _queue.length) {
      final saved = _queue[_queueIndex].local?.thumbnailPath?.trim();
      if (saved != null && saved.isNotEmpty) return saved;
    }
    return PlaybackIdentity.stableRemoteThumbnail(track, fallback);
  }

  bool _isCachedRemoteSnapshot(PlayerSnapshot snapshot, TrackInfo remote) {
    return PlaybackIdentity.cachedRemoteSnapshot(snapshot, remote);
  }

  bool _snapshotMatchesPending(
    PlayerSnapshot snapshot,
    PlayerSnapshot pending,
  ) {
    return PlaybackIdentity.snapshotMatchesPending(snapshot, pending);
  }

  TrackInfo? get _currentRemoteTrack {
    if (_queueIndex < 0 || _queueIndex >= _queue.length) {
      return null;
    }
    return _queue[_queueIndex].remote;
  }

  TrackInfo? get _playingRemoteTrack =>
      _activePlaybackIsRemote ? _currentRemoteTrack : null;

  /// Returns the canonical catalog metadata for the currently playing remote
  /// item. Player actions use this instead of rebuilding a lossy TrackInfo
  /// from the compact playback snapshot.
  TrackInfo? currentRemoteTrackFor(String sourceUrl) {
    final current = _playingRemoteTrack;
    return current != null && current.url == sourceUrl ? current : null;
  }

  LocalTrack? currentLocalTrackFor(String? trackId) {
    if (_activePlaybackIsRemote ||
        _queueIndex < 0 ||
        _queueIndex >= _queue.length) {
      return null;
    }
    final current = _queue[_queueIndex].local;
    return current?.id == trackId ? current : null;
  }

  /// The native queue can start a prefetched song without resolving it again.
  /// Keep the format of that prepared source available to the player UI.
  RemotePlaybackSource? preparedAudioSourceFor(String sourceUrl) {
    final entryId = _currentRemoteQueueEntryId;
    if (entryId == null) return null;
    final source = _preparedRemoteAudioSources[entryId];
    return source?.track.url == sourceUrl ? source : null;
  }

  void _rememberPreparedAudioSource(RemotePlaybackSource source) {
    if (_disposed) return;
    _preparedRemoteAudioSources[source.queueEntryId] = source;
  }

  /// Refreshes the metadata of the active remote item without reopening its
  /// audio source or changing the current playback position.
  ///
  /// Shared links can begin playback while a slower catalog lookup is still
  /// resolving. The late result is accepted only if the same logical item is
  /// still active, so a previous link can never overwrite a newer song.
  bool enrichCurrentRemoteTrackMetadata(TrackInfo metadata) {
    final current = _playingRemoteTrack;
    if (current == null || !_sameLogicalRemoteTrack(current, metadata)) {
      return false;
    }

    final enriched = current.copyWith(
      title: metadata.title.trim().isEmpty ? current.title : metadata.title,
      artist: metadata.artist.trim().isEmpty ? current.artist : metadata.artist,
      thumbnailUrl: metadata.thumbnailUrl ?? current.thumbnailUrl,
      catalogThumbnailUrl:
          metadata.catalogThumbnailUrl ?? current.catalogThumbnailUrl,
      duration: metadata.duration ?? current.duration,
      album: metadata.album ?? current.album,
      albumBrowseId: metadata.albumBrowseId ?? current.albumBrowseId,
      releaseYear: metadata.releaseYear ?? current.releaseYear,
      viewCount: metadata.viewCount ?? current.viewCount,
      artists: metadata.artists.isEmpty ? current.artists : metadata.artists,
      artistBrowseIds: metadata.artistBrowseIds.isEmpty
          ? current.artistBrowseIds
          : metadata.artistBrowseIds,
      metadataSource: metadata.metadataSource,
    );
    _replaceCurrentRemoteTrack(enriched);

    final pending = _pendingRemoteSnapshot;
    if (pending != null && pending.queueEntryId == _currentRemoteQueueEntryId) {
      _pendingRemoteSnapshot = pending.copyWith(
        title: enriched.title,
        artist: enriched.artist,
        album: enriched.album,
        thumbnailUrl: _stableRemoteThumbnail(enriched, pending.thumbnailUrl),
        duration: enriched.duration ?? pending.duration,
      );
    }

    if (!_disposed) {
      final snapshot =
          state.value ?? ref.read(playerServiceProvider).currentSnapshot;
      state = AsyncData(_decorateSnapshot(snapshot));
    }
    return true;
  }

  void _syncPlaybackOptions() {
    final snapshot =
        state.value ?? ref.read(playerServiceProvider).currentSnapshot;
    state = AsyncData(_decorateSnapshot(snapshot));
    unawaited(_syncNativePlaybackOptions());
  }

  Future<void> _syncNativePlaybackOptions() {
    final desiredShuffle = _useNativeLocalQueue ? _shuffleEnabled : false;
    final desiredRepeat = _useNativeLocalQueue
        ? _repeatMode
        : PlaybackRepeatMode.off;
    return _playbackOptionsSync.synchronize(
      isDisposed: () => _disposed,
      service: () => ref.read(playerServiceProvider),
      shuffleEnabled: desiredShuffle,
      repeatMode: desiredRepeat,
      onSuccess: () => ref.read(playerActionFailureProvider.notifier).clear(),
      onFailure: (error, stackTrace) {
        debugPrint('Playback option sync failed: $error\n$stackTrace');
        ref
            .read(playerActionFailureProvider.notifier)
            .report(
              PlayerActionFailure(
                action: 'sync_playback_options',
                error: error,
                stackTrace: stackTrace,
              ),
            );
      },
    );
  }

  void _maybeHandleCompletion(PlayerSnapshot snapshot) {
    if (_explicitlyStopped ||
        _userPaused ||
        _changingLocalTrack ||
        (snapshot.status == PlayerStatus.failed && snapshot.isRemote) ||
        (snapshot.status != PlayerStatus.stopped &&
            snapshot.status != PlayerStatus.completed &&
            snapshot.status != PlayerStatus.failed) ||
        snapshot.trackId == null ||
        _queue.isEmpty ||
        _queueIndex < 0 ||
        _handlingCompletion) {
      return;
    }

    final completionNavigationGeneration = _queueNavigationGeneration;
    final completionQueueIndex = _queueIndex;
    final completionTrackId = snapshot.trackId!;
    final completionQueueEntryId = snapshot.queueEntryId?.trim();
    final completionSourceUrl = snapshot.sourceUrl?.trim();
    final completionToken = Object();
    _completionToken = completionToken;
    Future<void>(() async {
      try {
        // A native/crossfade handoff may publish the successor after the
        // outgoing backend has already queued its terminal snapshot. Never let
        // that stale completion advance from the newly selected item or reopen
        // it from position zero.
        if (!_isCurrentTerminalOccurrence(
          navigationGeneration: completionNavigationGeneration,
          queueIndex: completionQueueIndex,
          trackId: completionTrackId,
          queueEntryId: completionQueueEntryId,
          sourceUrl: completionSourceUrl,
        )) {
          return;
        }
        await playNext(automatic: true);
      } finally {
        if (identical(_completionToken, completionToken)) {
          _completionToken = null;
        }
      }
    });
  }

  bool _isCurrentTerminalOccurrence({
    required int navigationGeneration,
    required int queueIndex,
    required String trackId,
    required String? queueEntryId,
    required String? sourceUrl,
  }) {
    if (_disposed ||
        _explicitlyStopped ||
        navigationGeneration != _queueNavigationGeneration ||
        queueIndex != _queueIndex) {
      return false;
    }

    // Compare the same decorated representation that scheduled this task.
    // Cached remote sources intentionally have a private native track id and
    // file URL, while the controller publishes their canonical catalog
    // identity. Reading the raw service snapshot here would incorrectly
    // suppress every legitimate cached-track completion.
    final current = state.value;
    if (current == null ||
        (current.status != PlayerStatus.stopped &&
            current.status != PlayerStatus.completed &&
            current.status != PlayerStatus.failed) ||
        current.trackId != trackId) {
      return false;
    }
    final currentQueueEntryId = current.queueEntryId?.trim();
    if (currentQueueEntryId != queueEntryId) {
      return false;
    }
    return current.sourceUrl?.trim() == sourceUrl;
  }
}
