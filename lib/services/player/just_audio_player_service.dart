import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart';
import 'package:just_audio/just_audio.dart';

import '../../core/errors/app_exception.dart' as app_errors;
import '../../core/utils/image_source.dart';
import '../../features/music/domain/entities/local_track.dart';
import '../../features/music/domain/entities/track_info.dart';
import '../audio_sources/audio_source_policy.dart';
import 'crossfade_transition.dart';
import 'notification_artwork_service.dart';
import 'player_equalizer.dart';
import 'player_service.dart';

typedef JustAudioOperationDeadline = Future<void> Function(Duration duration);
typedef JustAudioPlayerFactory = AudioPlayer Function();
typedef JustAudioRemoteDiagnosticProbe =
    Future<String?> Function(TrackInfo track);

enum _SkipSilenceWriteResult { applied, failed, timedOut }

class JustAudioPlayerService
    with WidgetsBindingObserver
    implements
        PlayerService,
        NativeRemoteQueuePlayer,
        CrossfadeCapablePlayer,
        SkipSilenceCapablePlayer,
        EqualizerCapablePlayer,
        AudioSourceUpgradePlayer {
  static const _crossfadeShutdownGrace = Duration(seconds: 2);
  static const _crossfadeRetirementGrace = Duration(milliseconds: 250);
  static const _backgroundPositionSnapshotInterval = Duration(seconds: 1);
  // just_audio reserves this code for an interrupted native load. Android
  // also publishes it on errorStream after updating the playlist index, so it
  // cannot be attributed to the replacement song as a playback failure.
  static const _interruptedLoadErrorCode = 10000000;
  static const _androidAudioLoadConfiguration = AudioLoadConfiguration(
    androidLoadControl: AndroidLoadControl(
      // Keep enough encoded audio ahead for the native PCM detector to scan a
      // long silent section without immediately catching up with a slow CDN.
      // This is independent from InnerTube's 3 MiB URL-validity probe.
      minBufferDuration: Duration(seconds: 6),
      maxBufferDuration: Duration(seconds: 24),
      // Start ordinary playback sooner. The Android load control keeps the
      // five-second causal lookahead only while skip-silence is enabled.
      bufferForPlaybackDuration: Duration(seconds: 2),
      bufferForPlaybackAfterRebufferDuration: Duration(seconds: 3),
      prioritizeTimeOverSizeThresholds: true,
      backBufferDuration: Duration(seconds: 1),
    ),
  );

  JustAudioPlayerService({
    NotificationArtworkService? notificationArtworkService,
    AudioPlayer? audioPlayer,
    AudioPlayer? crossfadeAudioPlayer,
    JustAudioPlayerFactory? crossfadePlayerFactory,
    bool? supportsEqualizer,
    BStreamEqualizer? Function(AudioPlayer player)? bstreamEqualizerForPlayer,
    bool? supportsSkipSilence,
    Duration skipSilenceWriteTimeout = const Duration(seconds: 2),
    Duration operationTimeout = const Duration(seconds: 60),
    JustAudioOperationDeadline? operationDeadline,
    JustAudioRemoteDiagnosticProbe? remoteDiagnosticProbe,
  }) : _notificationArtworkService =
           notificationArtworkService ?? NotificationArtworkService.instance,
       _injectedCrossfadePlayer = crossfadeAudioPlayer,
       // Public hooks intentionally keep their constructor names.
       // ignore: prefer_initializing_formals
       _crossfadePlayerFactory = crossfadePlayerFactory,
       _supportsEqualizer =
           supportsEqualizer ?? (Platform.isAndroid || Platform.isIOS),
       // ignore: prefer_initializing_formals
       _bstreamEqualizerForPlayer = bstreamEqualizerForPlayer,
       _supportsSkipSilence =
           supportsSkipSilence ?? (Platform.isAndroid || Platform.isIOS),
       _skipSilenceWriteTimeout = skipSilenceWriteTimeout,
       _operationTimeout = operationTimeout,
       // Public injection names are intentional; stored hooks stay private.
       // ignore: prefer_initializing_formals
       _remoteDiagnosticProbe = remoteDiagnosticProbe,
       // ignore: prefer_initializing_formals
       _operationDeadline = operationDeadline,
       assert(operationTimeout > Duration.zero),
       assert(skipSilenceWriteTimeout > Duration.zero) {
    _player = audioPlayer ?? _createAudioPlayer();
    if (audioPlayer != null) {
      _registerInjectedEqualizer(audioPlayer);
    }
    // main() starts this before the mobile UI is shown. Keep this best-effort
    // warmup for tests and alternate entry points that construct the service
    // directly; image generation itself is deferred to the system request.
    unawaited(_initializeNotificationArtworkSafely());
    WidgetsBinding.instance.addObserver(this);
    _attachPrimaryPlayer(_player);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android keeps the audio engine running while the display is off. Keep
    // the UI/notification timeline fresh, but avoid waking Riverpod and its
    // listeners for every fine-grained position sample in the background.
    final background =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    final wasBackground = _appInBackground;
    _appInBackground = background;
    if (wasBackground && !background && !_disposed) {
      _emit(_snapshot.copyWith(position: _player.position));
    }
  }

  void _attachPrimaryPlayer(AudioPlayer player) {
    _lastPrimaryPlaying = player.playing;
    // The stock position stream can publish five timeline snapshots per
    // second. These listeners follow the authoritative deck when crossfade
    // promotion swaps its role with the prepared deck.
    _primarySubscriptions.addAll([
      player.positionDiscontinuityStream.listen((change) {
        if (!identical(player, _player) ||
            _sourceLoadPending ||
            _repeatMode == PlaybackRepeatMode.off ||
            change.reason != PositionDiscontinuityReason.autoAdvance ||
            change.event.currentIndex == null ||
            change.event.currentIndex != change.previousEvent.currentIndex ||
            !_primaryStillRepresentsSnapshot) {
          return;
        }
        _nativeRepeatCount++;
        _emit(_snapshot.copyWith(position: player.position));
      }),
      player
          .createPositionStream(
            minPeriod: const Duration(milliseconds: 250),
            maxPeriod: const Duration(milliseconds: 500),
          )
          .listen((position) {
            if (!identical(player, _player)) {
              return;
            }
            if (_crossfadeRamp != null && !_primaryStillRepresentsSnapshot) {
              return;
            }
            if (_shouldPublishPositionSnapshot(position)) {
              _emit(_snapshot.copyWith(position: position));
            }
            // The crossfade must still use every 250-500 ms source-clock
            // sample, including while the screen is off or silence is skipped.
            _maybeStartCrossfade(positionOverride: position);
          }),
      player.durationStream.listen((duration) {
        if (!identical(player, _player)) {
          return;
        }
        if (_crossfadeRamp != null && !_primaryStillRepresentsSnapshot) {
          return;
        }
        final watch = _remoteStartupWatch;
        if (watch != null && duration != null && !_loggedRemoteDuration) {
          _loggedRemoteDuration = true;
          developer.log(
            'duration available after ${watch.elapsedMilliseconds}ms: $duration',
            name: 'BStreamPlayback',
          );
        }
        if (_usableDuration(duration) == null &&
            _usableDuration(_snapshot.duration) != null) {
          return;
        }
        _emit(_snapshot.copyWith(duration: _usableDuration(duration)));
        _maybeStartCrossfade();
      }),
      player.volumeStream.listen((volume) {
        if (!identical(player, _player) || _crossfadeRamp != null) {
          return;
        }
        final physical = volume.clamp(0, 1).toDouble();
        if ((physical - _masterVolume).abs() <= 0.001) {
          _emit(_snapshot.copyWith(volume: _masterVolume));
        }
      }),
      player.playerStateStream.listen((state) {
        if (!identical(player, _player)) {
          return;
        }
        if (_supportsEqualizer &&
            state.processingState == ProcessingState.ready) {
          unawaited(_scheduleEqualizerApply());
        }
        final wasPlaying = _lastPrimaryPlaying;
        _lastPrimaryPlaying = state.playing;
        if (_snapshot.status == PlayerStatus.failed) {
          // Failure recovery owns the next intent decision. In particular, a
          // technical stop used to interrupt a timed-out native load is not a
          // user/system pause and must not cancel the controller's retry.
          return;
        }
        if (state.playing && !_playbackExplicitlySuppressed) {
          if (!_playWhenReady) _playIntentRevision++;
          _playWhenReady = true;
        } else if (!state.playing &&
            state.processingState != ProcessingState.completed &&
            (wasPlaying || !_sourceLoadPending)) {
          // A native interruption is a real pause. An initially non-playing
          // loading event, however, is not evidence that the user paused.
          if (_playWhenReady) _playIntentRevision++;
          _playWhenReady = false;
        }
        final watch = _remoteStartupWatch;
        if (watch != null) {
          developer.log(
            'state ${state.processingState.name}, playing=${state.playing}, elapsed=${watch.elapsedMilliseconds}ms',
            name: 'BStreamPlayback',
          );
          if (state.processingState == ProcessingState.ready && state.playing) {
            _remoteStartupWatch = null;
          }
        }
        final status = switch (state.processingState) {
          ProcessingState.loading || ProcessingState.buffering =>
            state.playing
                ? PlayerStatus.playing
                : (_playWhenReady ? PlayerStatus.loading : PlayerStatus.paused),
          ProcessingState.completed => PlayerStatus.completed,
          _ => state.playing ? PlayerStatus.playing : PlayerStatus.paused,
        };
        if (_crossfadeRamp != null &&
            state.processingState == ProcessingState.completed) {
          // Silence skipping can consume a long tail faster than the planned
          // gain ramp. Once the outgoing deck has no audio left, promote the
          // already-playing incoming deck instead of stretching a fade-in
          // across several seconds of silence.
          unawaited(_promotePreparedCrossfadeImmediately());
          return;
        }
        if (_crossfadeStartGeneration != null &&
            state.processingState == ProcessingState.completed) {
          return;
        }
        if (state.processingState == ProcessingState.completed) {
          final duration = _usableDuration(_snapshot.duration);
          final position = duration != null && player.position < duration
              ? duration
              : player.position;
          _maybeStartCrossfade(positionOverride: position);
          if (_crossfadeRamp != null || _crossfadeStartGeneration != null) {
            return;
          }
        }
        _emit(_snapshot.copyWith(status: status));
        _maybeStartCrossfade();
      }),
      player.errorStream.listen((error) {
        if (!identical(player, _player)) {
          return;
        }
        if (error.code == _interruptedLoadErrorCode) return;
        final sequenceTags = player.sequence
            .map((source) => source.tag)
            .toList(growable: false);
        final belongsToCurrentItem = justAudioErrorBelongsToSnapshot(
          error,
          sequenceTags: sequenceTags,
          currentIndex: player.currentIndex,
          snapshot: _snapshot,
        );
        final failedTrack =
            _remoteTrackForError(error, sequenceTags) ?? _activeRemoteTrack;
        final failedPlaybackGeneration = _playbackGeneration;
        if (_crossfadeRamp != null) {
          unawaited(
            _promotePreparedCrossfadeImmediately(
              onPromotionFailure: belongsToCurrentItem
                  ? () => _reportPlaybackFailure(
                      error,
                      failedPlaybackGeneration,
                      failedTrack,
                    )
                  : null,
            ),
          );
          return;
        }
        if (!belongsToCurrentItem) {
          developer.log(
            'ignored stale playback error for source index ${error.index}',
            name: 'BStreamPlayback',
            error: error,
          );
          return;
        }
        unawaited(
          _reportPlaybackFailure(error, failedPlaybackGeneration, failedTrack),
        );
      }),
      player.sequenceStateStream.listen((state) {
        if (identical(player, _player)) {
          _handlePrimarySequenceState(state);
        }
      }),
    ]);
  }

  Future<void> _detachPrimaryPlayer() async {
    final subscriptions = List<StreamSubscription<dynamic>>.of(
      _primarySubscriptions,
    );
    _primarySubscriptions.clear();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  }

  void _handlePrimarySequenceState(SequenceState state, {bool force = false}) {
    final tag = state.currentSource?.tag;
    if (tag is! MediaItem) {
      return;
    }
    final queueEntryId = tag.extras?['queueEntryId']?.toString();
    final isRemote = tag.extras?['isRemote'] == true;
    final sameLogicalItem = _isSameLogicalMediaItem(
      snapshot: _snapshot,
      tag: tag,
      queueEntryId: queueEntryId,
    );
    if (_sourceUpgradeActive && !sameLogicalItem) {
      // Native Next must win over an upgrade of the previous recording.
      // Treat this as cancellation, never as an accelerated track crossfade.
      _crossfadeGeneration++;
      unawaited(_resetCrossfadeState(restorePrimaryVolume: true));
    }
    if (!force && _crossfadeStartGeneration != null && !sameLogicalItem) {
      // The native primary queue won the race while crossfade startup was
      // waiting for a serialized AudioSink option write. Cancel the unopened
      // attempt and accept the primary's authoritative transition; starting
      // the standby now would replay the successor from zero on a second deck.
      _crossfadeGeneration++;
      _crossfadeStartGeneration = null;
      unawaited(_resetCrossfadeState(restorePrimaryVolume: true));
    } else if (!force && _crossfadeRamp != null && !sameLogicalItem) {
      // The primary playlist may reach its boundary a few milliseconds before
      // the volume ramp. Its native queue is now decoding the successor that
      // the standby deck already plays, so finish the role swap immediately
      // to prevent an audible duplicate/echo while keeping metadata atomic.
      unawaited(_promotePreparedCrossfadeImmediately());
      return;
    }
    if (isRemote && queueEntryId != null) {
      for (final source in _remoteQueueSources) {
        if (source.queueEntryId == queueEntryId) {
          _activeRemoteTrack = source.track;
          break;
        }
      }
      if (_snapshot.queueEntryId != queueEntryId) {
        _reportedFailureGeneration = null;
        _reportedFailureToken = null;
        _diagnosticGeneration = null;
        _diagnosticFuture = null;
      }
    }
    _emit(
      _snapshot.copyWith(
        title: tag.title,
        artist: tag.artist,
        album: tag.album,
        trackId: tag.id,
        queueEntryId: queueEntryId,
        sourceUrl: tag.extras?['sourceUrl']?.toString(),
        thumbnailUrl: displayArtworkSourceForMediaItem(tag),
        // A native queue advance changes the item and its clock together.
        // Preserve the published clock for same-item metadata refreshes.
        position: sameLogicalItem ? _snapshot.position : _player.position,
        duration:
            _usableDuration(tag.duration) ??
            (sameLogicalItem ? _usableDuration(_snapshot.duration) : null),
        isRemote: isRemote,
        isExternal: tag.extras?['isExternal'] == true,
      ),
    );
  }

  void _reconcilePrimaryAfterCrossfadeAbort(
    AudioPlayer expectedPrimary, {
    int? expectedIndex,
    int? expectedPlaybackGeneration,
  }) {
    if (_disposed || !identical(expectedPrimary, _player)) {
      return;
    }
    if (expectedPlaybackGeneration != null &&
        (expectedPlaybackGeneration != _playbackGeneration ||
            expectedPrimary.currentIndex != expectedIndex)) {
      // An explicit load or a native playlist advance already established a
      // newer authoritative item; never overwrite it with the old terminal
      // event that was deferred during crossfade startup.
      return;
    }
    _handlePrimarySequenceState(expectedPrimary.sequenceState, force: true);
    final processingState = expectedPrimary.processingState;
    final status = switch (processingState) {
      ProcessingState.loading || ProcessingState.buffering =>
        expectedPrimary.playing
            ? PlayerStatus.playing
            : (_playWhenReady ? PlayerStatus.loading : PlayerStatus.paused),
      ProcessingState.completed => PlayerStatus.completed,
      _ => expectedPrimary.playing ? PlayerStatus.playing : PlayerStatus.paused,
    };
    final duration = _usableDuration(_snapshot.duration);
    final reportedPosition =
        processingState == ProcessingState.completed &&
            duration != null &&
            expectedPrimary.position < duration
        ? duration
        : expectedPrimary.position;
    _emit(_snapshot.copyWith(position: reportedPosition, status: status));
  }

  bool get _primaryStillRepresentsSnapshot {
    final tag = _player.sequenceState.currentSource?.tag;
    if (tag is! MediaItem) {
      return true;
    }
    return _isSameLogicalMediaItem(
      snapshot: _snapshot,
      tag: tag,
      queueEntryId: tag.extras?['queueEntryId']?.toString(),
    );
  }

  AudioPlayer _createAudioPlayer() {
    final equalizer = _supportsEqualizer ? BStreamEqualizer() : null;
    final player = AudioPlayer(
      // Preserve the resolver's per-stream User-Agent. A player-wide value
      // overrides that header in just_audio and can invalidate signed YouTube
      // media URLs on Android.
      useProxyForRequestHeaders: false,
      audioLoadConfiguration: _androidAudioLoadConfiguration,
      audioPipeline: equalizer == null
          ? null
          : Platform.isIOS
          ? AudioPipeline(darwinAudioEffects: [equalizer])
          : AudioPipeline(androidAudioEffects: [equalizer]),
    );
    if (equalizer != null) _registerEqualizer(player, equalizer);
    return player;
  }

  late AudioPlayer _player;
  final AudioPlayer? _injectedCrossfadePlayer;
  final JustAudioPlayerFactory? _crossfadePlayerFactory;
  final bool _supportsEqualizer;
  final BStreamEqualizer? Function(AudioPlayer player)?
  _bstreamEqualizerForPlayer;
  final Map<AudioPlayer, _BStreamEqualizerDeck> _equalizerDecks = {};
  EqualizerSettings _equalizerSettings = const EqualizerSettings();
  Future<void> _equalizerWriteTail = Future<void>.value();
  int _equalizerRevision = 0;
  final bool _supportsSkipSilence;
  final Duration _skipSilenceWriteTimeout;
  AudioPlayer? _crossfadePlayer;
  bool _injectedCrossfadePlayerUsed = false;
  final NotificationArtworkService _notificationArtworkService;
  final Duration _operationTimeout;
  final JustAudioOperationDeadline? _operationDeadline;
  final JustAudioRemoteDiagnosticProbe? _remoteDiagnosticProbe;
  final _snapshotController = StreamController<PlayerSnapshot>.broadcast();

  final List<StreamSubscription<dynamic>> _primarySubscriptions = [];

  PlayerSnapshot _snapshot = const PlayerSnapshot(status: PlayerStatus.idle);
  double _masterVolume = 1;
  int _playbackGeneration = 0;
  bool _playWhenReady = false;
  bool _playbackExplicitlySuppressed = false;
  bool _lastPrimaryPlaying = false;
  int _playIntentRevision = 0;
  int? _sourceLoadGeneration;

  bool get _sourceLoadPending => _sourceLoadGeneration == _playbackGeneration;

  void _beginPlaybackIntent(int generation) {
    _playIntentRevision++;
    _playWhenReady = true;
    _playbackExplicitlySuppressed = false;
    _sourceLoadGeneration = generation;
  }

  void _finishSourceLoad(int generation) {
    if (_sourceLoadGeneration == generation) {
      _sourceLoadGeneration = null;
    }
  }

  Future<bool> _prepareForSourceLoad(int generation) async {
    try {
      await _invalidateCrossfadeForExplicitAction();
    } catch (_) {
      _finishSourceLoad(generation);
      rethrow;
    }
    if (generation != _playbackGeneration || _disposed) {
      _finishSourceLoad(generation);
      return false;
    }
    return true;
  }

  int? _reportedFailureGeneration;
  Object? _reportedFailureToken;
  int? _diagnosticGeneration;
  Future<String>? _diagnosticFuture;
  TrackInfo? _activeRemoteTrack;
  bool _shuffleEnabled = false;
  PlaybackRepeatMode _repeatMode = PlaybackRepeatMode.off;
  int _nativeRepeatCount = 0;
  List<String> _localQueueIds = const [];
  List<LocalTrack> _localQueueTracks = const [];
  bool _nativeLocalQueueLoaded = false;
  List<RemotePlaybackSource> _remoteQueueSources = const [];
  bool _remoteHasSingleLogicalItem = false;
  Future<void> _remoteQueueMutationTail = Future<void>.value();
  _JustAudioOperationLease? _activeQueueOperation;
  int _remoteQueueRevision = 0;
  Stopwatch? _remoteStartupWatch;
  bool _loggedRemoteDuration = false;
  bool _crossfadeEnabled = false;
  bool _sourceUpgradeActive = false;
  Duration _crossfadeDuration = const Duration(seconds: 5);
  int _crossfadeGeneration = 0;
  CrossfadePlaybackSource? _preparedCrossfadeSource;
  _JustAudioCrossfadeLoadPlan? _preparedCrossfadePlan;
  Future<void>? _crossfadePreparation;
  CrossfadeRamp? _crossfadeRamp;
  bool _crossfadePromotionInProgress = false;
  Completer<void>? _crossfadePromotionCompletion;
  bool _disableCrossfadeAfterHandoff = false;
  bool _crossfadePaused = false;
  int? _crossfadeStartGeneration;
  bool _skipSilenceEnabled = false;
  bool _appliedSkipSilenceEnabled = false;
  bool _skipSilenceConfigurationPending = false;
  bool _skipSilenceDeckMismatch = false;
  final Set<AudioPlayer> _uncertainSkipSilencePlayers = <AudioPlayer>{};
  final Map<AudioPlayer, Object> _timedOutSkipSilenceWriteTokens =
      <AudioPlayer, Object>{};
  int _skipSilenceRevision = 0;
  Future<void> _skipSilenceWriteTail = Future<void>.value();
  final Map<AudioPlayer, int> _crossfadePlayLeases = <AudioPlayer, int>{};
  int _nextCrossfadePlayLease = 0;
  double _crossfadePrimaryGain = 1;
  double _crossfadeIncomingGain = 0;
  Future<void> _crossfadeVolumeWriteTail = Future<void>.value();
  final Set<Future<void>> _crossfadeRetirements = <Future<void>>{};
  int _standbyRetirementGeneration = 0;
  Future<void> _seekTail = Future<void>.value();
  int _seekRevision = 0;
  StreamSubscription<PlayerException>? _crossfadeErrorSubscription;
  bool _disposed = false;
  bool _appInBackground = false;

  @override
  bool get supportsEqualizer =>
      _supportsEqualizer &&
      (_equalizerDecks[_player]?.effect.supported ?? true) &&
      !(_equalizerDecks[_player]?.unavailable ?? false);

  void _registerInjectedEqualizer(AudioPlayer player) {
    if (!_supportsEqualizer || _equalizerDecks.containsKey(player)) return;
    final effect = _bstreamEqualizerForPlayer?.call(player);
    if (effect != null) _registerEqualizer(player, effect);
  }

  void _registerEqualizer(AudioPlayer player, BStreamEqualizer effect) {
    final deck = _BStreamEqualizerDeck(effect);
    _equalizerDecks[player] = deck;
    deck.statusSubscription = effect.statusStream.listen((status) {
      if (_disposed || !identical(_equalizerDecks[player], deck)) return;
      final wasUnavailable = deck.unavailable;
      final previousSkipSilenceSupport = deck.skipSilenceSupported;
      deck.skipSilenceSupported = status.skipSilenceSupported;
      deck.unavailable = !status.supported;
      if (deck.unavailable) {
        deck.applied = null;
      } else if (wasUnavailable) {
        // A fresh supported PCM format can resume the stored curve.
        deck.applied = null;
        unawaited(_scheduleEqualizerApply());
      }
      if (previousSkipSilenceSupport == false &&
          deck.skipSilenceSupported == true &&
          _supportsSkipSilence) {
        // Darwin retains the desired value even while an asset cannot be
        // analyzed. Reconcile it when a readable item becomes current again.
        unawaited(_scheduleSkipSilenceApply(_skipSilenceRevision));
      }
      if ((wasUnavailable != deck.unavailable ||
              previousSkipSilenceSupport != deck.skipSilenceSupported) &&
          identical(player, _player)) {
        _emit(_snapshot);
      }
    });
  }

  @override
  Future<void> configureEqualizer(EqualizerSettings settings) {
    if (!_supportsEqualizer || _disposed) return Future<void>.value();
    _equalizerSettings = settings.normalized;
    ++_equalizerRevision;
    return _scheduleEqualizerApply(reportFailure: true);
  }

  Future<void> _scheduleEqualizerApply({bool reportFailure = false}) {
    if (!_supportsEqualizer || _disposed || _equalizerDecks.isEmpty) {
      return Future<void>.value();
    }
    final revision = _equalizerRevision;
    final write = _equalizerWriteTail.then<void>((_) async {
      if (_disposed || revision != _equalizerRevision) return;
      Object? failure;
      StackTrace? failureStack;
      for (final entry in List.of(_equalizerDecks.entries)) {
        if (_disposed || revision != _equalizerRevision) return;
        if (!identical(entry.key, _player) &&
            !identical(entry.key, _crossfadePlayer)) {
          continue;
        }
        final deck = entry.value;
        if (deck.applied == _equalizerSettings && !deck.unavailable) continue;
        final desired = _equalizerSettings;
        // Native configuration is a single immutable ten-band update. Clearing
        // the cache first makes returning to an earlier curve safe after errors.
        deck.applied = null;
        try {
          final status = await deck.effect
              .configure(enabled: desired.enabled, gainsDb: desired.gainsDb)
              .timeout(const Duration(seconds: 2));
          if (_disposed || revision != _equalizerRevision) return;
          deck.unavailable = !status.supported;
          if (!_matchesEqualizerStatus(status, desired)) {
            throw StateError(
              'The native PCM processor did not accept the curve.',
            );
          }
          deck.applied = desired;
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
          // DSP owns headroom and bypass. The user/fade gains stay untouched.
          try {
            await deck.effect
                .configure(enabled: false, gainsDb: desired.gainsDb)
                .timeout(const Duration(seconds: 2));
          } catch (_) {}
          if (identical(entry.key, _player)) _emit(_snapshot);
        }
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    });
    _equalizerWriteTail = write.catchError((Object error, StackTrace stack) {
      developer.log(
        'Could not apply BStream PCM equalizer',
        name: 'BStreamPlayback',
        error: error,
        stackTrace: stack,
      );
    });
    return reportFailure ? write : _equalizerWriteTail;
  }

  bool _matchesEqualizerStatus(
    BStreamEqualizerStatus status,
    EqualizerSettings desired,
  ) {
    if (!status.supported ||
        status.engine != 'bstream-dsp' ||
        status.enabled != (desired.enabled && !desired.isFlat) ||
        status.parameters.bands.length != equalizerBandFrequencies.length) {
      return false;
    }
    final preamp = desired.enabled && !desired.isFlat ? desired.preampDb : 0.0;
    if ((status.preampDb - preamp).abs() > .011) return false;
    for (var i = 0; i < equalizerBandFrequencies.length; i++) {
      final band = status.parameters.bands[i];
      if ((band.centerFrequency - equalizerBandFrequencies[i]).abs() > .01 ||
          (band.gain - desired.gainsDb[i]).abs() > .011) {
        return false;
      }
    }
    return true;
  }

  bool _shouldPublishPositionSnapshot(Duration position) {
    if (!_appInBackground) {
      return true;
    }
    final delta = position - _snapshot.position;
    // A seek, a new item or an accelerated silence jump is reported at once.
    return delta < Duration.zero ||
        delta >= _backgroundPositionSnapshotInterval;
  }

  Future<void> _initializeNotificationArtworkSafely() async {
    try {
      await _notificationArtworkService.initialize();
    } catch (error, stackTrace) {
      developer.log(
        'Optional notification artwork initialization failed',
        name: 'BStreamPlayback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Stream<PlayerSnapshot> get snapshotStream => _snapshotController.stream;

  @override
  PlayerSnapshot get currentSnapshot => _snapshot;

  @override
  bool get supportsLocalQueueReplacement => true;

  @override
  bool get crossfadeEnabled => _crossfadeEnabled;

  @override
  bool get supportsSkipSilence =>
      _supportsSkipSilence &&
      _equalizerDecks[_player]?.skipSilenceSupported != false;

  @override
  bool get skipSilenceEnabled => _skipSilenceEnabled;

  Future<Map<String, dynamic>?> readSkipSilenceDiagnostics() async {
    final player = _player;
    final deck = _equalizerDecks[player];
    if (_disposed || deck == null) return null;
    final status = await deck.effect.readSkipSilenceStatus();
    // A handoff may retire this deck while its diagnostic reply is in flight.
    return !_disposed &&
            identical(player, _player) &&
            identical(deck, _equalizerDecks[player])
        ? status
        : null;
  }

  @override
  Future<void> configureSkipSilence({required bool enabled}) async {
    _skipSilenceEnabled = enabled;
    final revision = ++_skipSilenceRevision;
    if (_disposed || !_supportsSkipSilence) {
      return;
    }
    if (_crossfadeRamp != null ||
        _crossfadeStartGeneration != null ||
        _crossfadePromotionInProgress) {
      // Reconfiguring a native audio route while both decks are audible can
      // produce a discontinuity. Keep this transition untouched and apply the
      // newest value immediately after its atomic promotion or reset.
      _skipSilenceConfigurationPending = true;
      return;
    }
    _skipSilenceConfigurationPending = false;
    final synchronized = await _scheduleSkipSilenceApply(revision);
    if (!synchronized && revision == _skipSilenceRevision) {
      final hadMismatchedStandby = _skipSilenceDeckMismatch;
      await _discardUnsynchronizedCrossfadeDeck();
      if (!hadMismatchedStandby && revision == _skipSilenceRevision) {
        // With only the active deck there is nothing to quarantine. Perform
        // one forced, bounded resynchronization now instead of leaving the
        // preference pending until a future standby happens to be prepared.
        await _flushPendingSkipSilenceConfiguration();
      }
    } else if (synchronized &&
        revision == _skipSilenceRevision &&
        !_skipSilenceConfigurationPending) {
      // This write may have superseded a flush that an already-due crossfade
      // was waiting on. Wake that handoff even when the outgoing deck has
      // completed and can no longer publish another position event.
      _maybeStartCrossfade();
    }
  }

  Future<bool> _scheduleSkipSilenceApply(int revision) {
    final previous = _skipSilenceWriteTail;
    final write = previous.catchError((_) {}).then<bool>((_) async {
      if (_disposed ||
          !_supportsSkipSilence ||
          revision != _skipSilenceRevision) {
        return true;
      }
      if (_crossfadeRamp != null ||
          _crossfadeStartGeneration != null ||
          _crossfadePromotionInProgress) {
        _skipSilenceConfigurationPending = true;
        return true;
      }
      final enabled = _skipSilenceEnabled;
      final players = <AudioPlayer>{_player, ?_crossfadePlayer}.toList();
      final results = await Future.wait<_SkipSilenceWriteResult>([
        for (final player in players)
          _applySkipSilenceToPlayer(player, enabled, logFailure: false),
      ]);
      if (_disposed || revision != _skipSilenceRevision) {
        // A newer serialized write will converge every surviving deck. Never
        // let this obsolete result discard a standby prepared for that value.
        return true;
      }
      if (results.contains(_SkipSilenceWriteResult.timedOut)) {
        // The call may have reached ExoPlayer even though its channel response
        // was lost. Do not retry the same value (just_audio may short-circuit
        // it locally) and never let an uncertain standby become audible.
        if (players.length > 1) {
          _skipSilenceDeckMismatch = true;
        }
        _skipSilenceConfigurationPending = true;
        return false;
      }
      final failedPlayers = <AudioPlayer>[
        for (var index = 0; index < players.length; index++)
          if (results[index] == _SkipSilenceWriteResult.failed) players[index],
      ];
      if (failedPlayers.isNotEmpty) {
        // Player activation can briefly race the first platform-channel call.
        // Retry only the failed decks once; successful decks are left alone.
        await Future<void>.delayed(const Duration(milliseconds: 40));
        if (_disposed || revision != _skipSilenceRevision) {
          return true;
        }
        final retryResults = await Future.wait<_SkipSilenceWriteResult>([
          for (final player in failedPlayers)
            _applySkipSilenceToPlayer(player, enabled),
        ]);
        if (_disposed || revision != _skipSilenceRevision) {
          return true;
        }
        if (retryResults.any(
          (result) => result != _SkipSilenceWriteResult.applied,
        )) {
          if (players.length > 1) {
            // Never allow a mismatched standby to become audible.
            _skipSilenceDeckMismatch = true;
          }
          if (revision == _skipSilenceRevision) {
            _skipSilenceConfigurationPending = true;
          }
          return false;
        }
      }
      _appliedSkipSilenceEnabled = enabled;
      _skipSilenceDeckMismatch = false;
      if (revision == _skipSilenceRevision) {
        _skipSilenceConfigurationPending = false;
      }
      return true;
    });
    _skipSilenceWriteTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<_SkipSilenceWriteResult> _applySkipSilenceToPlayer(
    AudioPlayer player,
    bool enabled, {
    bool logFailure = true,
  }) async {
    if (_timedOutSkipSilenceWriteTokens.containsKey(player)) {
      // The original method-channel call is still alive. A second write could
      // appear to succeed and then be rolled back when that older Future
      // finally fails inside just_audio, so wait for its settlement callback.
      _uncertainSkipSilencePlayers.add(player);
      return _SkipSilenceWriteResult.timedOut;
    }
    final requiresForcedResynchronization = _uncertainSkipSilencePlayers
        .contains(player);

    Future<_SkipSilenceWriteResult> writeValue(bool value) async {
      final nativeWrite = player.setSkipSilenceEnabled(value);
      try {
        await nativeWrite.timeout(_skipSilenceWriteTimeout);
        return _SkipSilenceWriteResult.applied;
      } on TimeoutException catch (error, stackTrace) {
        _uncertainSkipSilencePlayers.add(player);
        _trackTimedOutSkipSilenceWrite(player, nativeWrite);
        developer.log(
          'skip silence configuration timed out',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
        return _SkipSilenceWriteResult.timedOut;
      } catch (error, stackTrace) {
        if (requiresForcedResynchronization) {
          _uncertainSkipSilencePlayers.add(player);
        }
        // This is an auxiliary audio processor. Its failure must never stop,
        // seek, reload or dismantle either crossfade deck.
        if (logFailure) {
          developer.log(
            'skip silence configuration failed after retry',
            name: 'BStreamPlayback',
            error: error,
            stackTrace: stackTrace,
          );
        }
        return _SkipSilenceWriteResult.failed;
      }
    }

    // just_audio updates its local value before awaiting the Android method
    // channel. Once an ambiguous call has actually settled, toggle through the
    // opposite value so the desired write cannot be satisfied by that cache.
    if (requiresForcedResynchronization) {
      final reset = await writeValue(!enabled);
      if (reset != _SkipSilenceWriteResult.applied) {
        return reset;
      }
    }
    final result = await writeValue(enabled);
    if (result == _SkipSilenceWriteResult.applied) {
      _uncertainSkipSilencePlayers.remove(player);
    }
    return result;
  }

  void _trackTimedOutSkipSilenceWrite(
    AudioPlayer player,
    Future<void> nativeWrite,
  ) {
    final token = Object();
    _timedOutSkipSilenceWriteTokens[player] = token;
    unawaited(
      nativeWrite.then<void>(
        (_) => _handleTimedOutSkipSilenceWriteSettlement(player, token),
        onError: (Object _, StackTrace _) =>
            _handleTimedOutSkipSilenceWriteSettlement(player, token),
      ),
    );
  }

  void _handleTimedOutSkipSilenceWriteSettlement(
    AudioPlayer player,
    Object token,
  ) {
    if (!identical(_timedOutSkipSilenceWriteTokens[player], token)) {
      return;
    }
    _timedOutSkipSilenceWriteTokens.remove(player);
    if (_disposed ||
        (!identical(player, _player) && !identical(player, _crossfadePlayer))) {
      _uncertainSkipSilencePlayers.remove(player);
      return;
    }
    // Whether the old call eventually succeeded or rolled its optimistic
    // cache back, its ordering is now known and a forced latest-value write is
    // safe. Recover asynchronously without blocking stop/seek/UI operations.
    _skipSilenceConfigurationPending = true;
    unawaited(_recoverSkipSilenceAfterTimedOutWrite());
  }

  Future<void> _recoverSkipSilenceAfterTimedOutWrite() async {
    try {
      await _flushPendingSkipSilenceConfiguration();
    } catch (error, stackTrace) {
      if (!_disposed) {
        developer.log(
          'skip silence timeout recovery failed',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  bool get _hasUncertainSkipSilenceDecks {
    bool isUncertain(AudioPlayer player) =>
        _uncertainSkipSilencePlayers.contains(player) ||
        _timedOutSkipSilenceWriteTokens.containsKey(player);
    final standby = _crossfadePlayer;
    return isUncertain(_player) || (standby != null && isUncertain(standby));
  }

  Future<void> _discardUnsynchronizedCrossfadeDeck() async {
    if (_disposed || !_skipSilenceDeckMismatch || _crossfadePlayer == null) {
      return;
    }
    _crossfadeGeneration++;
    await _resetCrossfadeState(restorePrimaryVolume: true);
  }

  Future<void> _flushPendingSkipSilenceConfiguration() async {
    if (!_skipSilenceConfigurationPending ||
        _disposed ||
        _crossfadeRamp != null ||
        _crossfadeStartGeneration != null ||
        _crossfadePromotionInProgress) {
      return;
    }
    _skipSilenceConfigurationPending = false;
    final revision = _skipSilenceRevision;
    final synchronized = await _scheduleSkipSilenceApply(revision);
    if (!synchronized && revision == _skipSilenceRevision) {
      await _discardUnsynchronizedCrossfadeDeck();
      return;
    }
    if (synchronized &&
        revision == _skipSilenceRevision &&
        !_skipSilenceConfigurationPending) {
      // A crossfade startup may have yielded specifically for this write.
      // Re-evaluate immediately; a completed outgoing deck will not emit
      // another position tick to wake the handoff up.
      _maybeStartCrossfade();
    }
  }

  @override
  Future<bool> upgradeRemoteSource(
    RemotePlaybackSource source, {
    bool Function()? shouldContinue,
  }) async {
    final before = _snapshot;
    final duration = before.duration;
    if (_disposed ||
        _sourceUpgradeActive ||
        _sourceLoadPending ||
        !before.isRemote ||
        before.status != PlayerStatus.playing ||
        before.sourceUrl != source.track.url ||
        before.trackId !=
            (source.track.id.isEmpty ? source.track.url : source.track.id) ||
        before.queueEntryId != source.queueEntryId ||
        duration == null ||
        duration - _player.position <=
            _crossfadeDuration + const Duration(seconds: 3) ||
        _crossfadeRamp != null ||
        _crossfadeStartGeneration != null ||
        _crossfadePreparation != null ||
        _preparedCrossfadeSource != null ||
        _crossfadePromotionInProgress ||
        !(shouldContinue?.call() ?? true)) {
      return false;
    }
    final sources = List<RemotePlaybackSource>.of(_remoteQueueSources);
    final index = sources.indexWhere(
      (entry) => entry.queueEntryId == source.queueEntryId,
    );
    if (index < 0 || index != _player.currentIndex) return false;
    sources[index] = source;
    final plan = _JustAudioCrossfadeLoadPlan(
      audioSources: sources.map(_remoteAudioSource).toList(growable: false),
      initialIndex: index,
      localTracks: const [],
      remoteSources: sources,
      remoteHasSingleLogicalItem: _remoteHasSingleLogicalItem,
      nativeLocalQueueLoaded: false,
      shuffleOrder: null,
    );
    final playbackGeneration = _playbackGeneration;
    final queueRevision = _remoteQueueRevision;
    final intentRevision = _playIntentRevision;
    final seekRevision = _seekRevision;
    final generation = ++_crossfadeGeneration;
    final outgoing = _player;
    final prepared = RemoteCrossfadePlaybackSource(source);
    var committed = false;
    _sourceUpgradeActive = true;
    bool isCurrent() =>
        !_disposed &&
        _sourceUpgradeActive &&
        generation == _crossfadeGeneration &&
        playbackGeneration == _playbackGeneration &&
        queueRevision == _remoteQueueRevision &&
        intentRevision == _playIntentRevision &&
        seekRevision == _seekRevision &&
        _playWhenReady &&
        _snapshot.status == PlayerStatus.playing &&
        _snapshot.queueEntryId == before.queueEntryId &&
        (shouldContinue?.call() ?? true);
    try {
      await _resetCrossfadeState(
        restorePrimaryVolume: true,
        preserveStandby: true,
        preserveSourceUpgrade: true,
      );
      if (!isCurrent()) return false;
      final preparation = _prepareCrossfadeSource(
        prepared,
        plan,
        generation,
        initialPosition: outgoing.position,
      );
      _crossfadePreparation = preparation;
      await preparation;
      if (identical(_crossfadePreparation, preparation)) {
        _crossfadePreparation = null;
      }
      final incoming = _crossfadePlayer;
      if (!isCurrent() ||
          incoming == null ||
          _preparedCrossfadeSource != prepared) {
        return false;
      }
      final detectedDuration = incoming.duration;
      if (detectedDuration != null &&
          (detectedDuration - duration).abs() > audioUpgradeDurationTolerance) {
        return false;
      }
      const alignmentTolerance = Duration(milliseconds: 50);
      bool needsAlignment() =>
          incoming.currentIndex != index ||
          (incoming.position - outgoing.position).abs() > alignmentTolerance;
      // The standby was loaded at the outgoing deck's position. If it is
      // already aligned, seeking again can discard the FLAC buffer and ask
      // the CDN for the very same range. Keep that decoder work instead.
      if (needsAlignment()) {
        await incoming
            .seek(outgoing.position, index: index)
            .timeout(_operationTimeout);
      }
      if (!isCurrent()) return false;
      if (incoming.processingState != ProcessingState.ready) {
        await incoming.playerStateStream
            .firstWhere(
              (state) => state.processingState == ProcessingState.ready,
            )
            .timeout(_operationTimeout);
      }
      if (!isCurrent()) return false;
      // The first alignment may have waited for a decoder buffer. Correct
      // drift only if the outgoing position advanced enough to need it.
      if (needsAlignment()) {
        await incoming
            .seek(outgoing.position, index: index)
            .timeout(_operationTimeout);
      }
      if (!isCurrent()) return false;
      unawaited(_playCrossfadeIncoming(incoming, generation, prepared));
      if (!incoming.playing ||
          incoming.processingState != ProcessingState.ready) {
        await incoming.playerStateStream
            .firstWhere(
              (state) =>
                  state.playing &&
                  state.processingState == ProcessingState.ready,
            )
            .timeout(_operationTimeout);
      }
      if (!isCurrent()) return false;
      // Starting a prepared decoder can buffer after the last seek while the
      // original keeps advancing. Align again after that readiness boundary,
      // before either deck's gain changes, instead of exposing an old clock.
      if (needsAlignment()) {
        await incoming
            .seek(outgoing.position, index: index)
            .timeout(_operationTimeout);
        if (!isCurrent()) return false;
        if (incoming.processingState != ProcessingState.ready) {
          await incoming.playerStateStream
              .firstWhere(
                (state) => state.processingState == ProcessingState.ready,
              )
              .timeout(_operationTimeout);
        }
      }
      if (!isCurrent() ||
          incoming.currentIndex != index ||
          (incoming.position - outgoing.position).abs() >
              const Duration(milliseconds: 250)) {
        return false;
      }
      late final CrossfadeRamp ramp;
      ramp = CrossfadeRamp(
        duration: const Duration(milliseconds: 100),
        tickInterval: const Duration(milliseconds: 20),
        applyGains: (gains) async {
          if (!isCurrent() || !identical(_crossfadeRamp, ramp)) {
            ramp.cancel();
            return;
          }
          _crossfadePrimaryGain = gains.outgoing * gains.outgoing;
          _crossfadeIncomingGain = gains.incoming * gains.incoming;
          await _writeCrossfadeVolumes(
            outgoing: outgoing,
            incoming: incoming,
            outgoingVolume: _crossfadePrimaryGain * _masterVolume,
            incomingVolume: _crossfadeIncomingGain * _masterVolume,
          );
        },
      );
      _crossfadeRamp = ramp;
      if (!await ramp.start() || !isCurrent()) return false;
      await _promoteCrossfadePlayer(
        generation: generation,
        outgoing: outgoing,
        incoming: incoming,
        source: prepared,
      );
      committed = identical(_player, incoming);
      return committed;
    } catch (error, stackTrace) {
      if (!_disposed) {
        developer.log(
          'just_audio source upgrade kept the original source',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return false;
    } finally {
      if (generation == _crossfadeGeneration) {
        _sourceUpgradeActive = false;
        if (!committed) {
          _crossfadeGeneration++;
          await _resetCrossfadeState(restorePrimaryVolume: true);
        }
      }
    }
  }

  Future<void> _cancelSourceUpgradeForAction() async {
    if (!_sourceUpgradeActive) return;
    _sourceUpgradeActive = false;
    _crossfadeGeneration++;
    await _resetCrossfadeState(restorePrimaryVolume: true);
  }

  @override
  Future<void> configureCrossfade({
    required bool enabled,
    required Duration duration,
  }) async {
    if (duration <= Duration.zero) {
      throw ArgumentError.value(duration, 'duration', 'Must be positive.');
    }
    _crossfadeDuration = duration;
    final decision = crossfadeConfigurationDecision(
      currentEnabled: _crossfadeEnabled,
      overlapActive: _crossfadeRamp != null,
      requestedEnabled: enabled,
    );
    _crossfadeEnabled = decision.enabled;
    _disableCrossfadeAfterHandoff = decision.disableAfterHandoff;
    switch (decision.action) {
      case CrossfadeConfigurationAction.checkStart:
        _maybeStartCrossfade();
      case CrossfadeConfigurationAction.reset:
        _crossfadeGeneration++;
        await _resetCrossfadeState(restorePrimaryVolume: true);
      case CrossfadeConfigurationAction.none:
      case CrossfadeConfigurationAction.deferDisable:
        return;
    }
  }

  @override
  Future<void> prepareCrossfade(CrossfadePlaybackSource? source) async {
    if (_disposed || _sourceUpgradeActive) {
      return;
    }
    if (!_crossfadeEnabled || source == null) {
      _crossfadeGeneration++;
      await _resetCrossfadeState(restorePrimaryVolume: true);
      return;
    }
    if (_crossfadeRamp != null) {
      return;
    }

    final effectiveSource = _effectiveCrossfadeSource(source);
    // Capture the physical successor before the first await. This preserves a
    // duplicate occurrence selected by just_audio's native shuffle order.
    final loadPlan = _crossfadeLoadPlan(effectiveSource);
    final existing = _preparedCrossfadeSource;
    final preparation = _crossfadePreparation;
    if (existing?.logicalKey == effectiveSource.logicalKey &&
        _preparedCrossfadePlan?.initialIndex == loadPlan.initialIndex) {
      if (preparation != null) {
        await preparation;
      }
      return;
    }
    final generation = ++_crossfadeGeneration;
    // Promotion schedules a delayed stop for the outgoing deck. Cancel that
    // retirement synchronously, before any awaited volume/reset work, when the
    // same deck is about to be reused for the next preparation.
    _standbyRetirementGeneration++;
    await _resetCrossfadeState(
      restorePrimaryVolume: true,
      preserveStandby: preparation == null,
    );
    if (!_isCrossfadeCurrent(generation)) {
      return;
    }
    final future = _prepareCrossfadeSource(
      effectiveSource,
      loadPlan,
      generation,
    );
    _crossfadePreparation = future;
    try {
      await future;
    } finally {
      if (identical(_crossfadePreparation, future)) {
        _crossfadePreparation = null;
      }
    }
  }

  CrossfadePlaybackSource _effectiveCrossfadeSource(
    CrossfadePlaybackSource requested,
  ) {
    if (_nativeLocalQueueLoaded && requested is LocalCrossfadePlaybackSource) {
      final nextIndex = _player.nextIndex;
      if (nextIndex != null &&
          nextIndex >= 0 &&
          nextIndex < _localQueueTracks.length) {
        // just_audio owns the effective shuffled order for a native local
        // playlist. Use that exact successor instead of a second random plan.
        return LocalCrossfadePlaybackSource(_localQueueTracks[nextIndex]);
      }
    }
    return requested;
  }

  Future<void> _prepareCrossfadeSource(
    CrossfadePlaybackSource source,
    _JustAudioCrossfadeLoadPlan plan,
    int generation, {
    Duration initialPosition = Duration.zero,
  }) async {
    _standbyRetirementGeneration++;
    final incoming = _crossfadePlayer ??= _newCrossfadePlayer();
    _crossfadeErrorSubscription = incoming.errorStream.listen((error) {
      if (_isCrossfadeCurrent(generation) &&
          identical(incoming, _crossfadePlayer)) {
        developer.log(
          'just_audio standby error',
          name: 'BStreamPlayback',
          error: error,
        );
        unawaited(_abortCrossfadeGeneration(generation));
      }
    });
    try {
      // A promoted outgoing deck can still be advancing silently during the
      // short retirement grace. Pause it before replacing its source so a
      // reused standby never auto-starts the next song at volume zero.
      await incoming.pause();
      await incoming.setVolume(0);
      if (_supportsSkipSilence) {
        final synchronized = await _scheduleSkipSilenceApply(
          _skipSilenceRevision,
        );
        if (!synchronized) {
          throw StateError('Crossfade decks could not synchronize silence.');
        }
      }
      if (!_isCrossfadeCurrent(generation) ||
          !identical(incoming, _crossfadePlayer)) {
        return;
      }
      await incoming
          .setAudioSources(
            plan.audioSources,
            initialIndex: plan.initialIndex,
            initialPosition: initialPosition,
            preload: true,
            shuffleOrder: plan.shuffleOrder,
          )
          .timeout(_operationTimeout);
      await _scheduleEqualizerApply();
      if (!_isCrossfadeCurrent(generation) ||
          !identical(incoming, _crossfadePlayer)) {
        return;
      }
      // Publish the physical plan before the option writes. A concurrent
      // shuffle/repeat setter can then target both decks even while this
      // preparation is between its two native option calls.
      _preparedCrossfadePlan = plan;
      await _applyPlaybackOptionsTo(
        incoming,
        hasRemoteQueue: plan.remoteSources.isNotEmpty,
        remoteHasSingleLogicalItem: plan.remoteHasSingleLogicalItem,
      );
      if (!_isCrossfadeCurrent(generation) ||
          !identical(incoming, _crossfadePlayer)) {
        return;
      }
      _preparedCrossfadeSource = source;
      _maybeStartCrossfade();
    } catch (error, stackTrace) {
      if (_isCrossfadeCurrent(generation)) {
        developer.log(
          'just_audio crossfade preload failed',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
        _crossfadeGeneration++;
        await _resetCrossfadeState(restorePrimaryVolume: true);
      }
    }
  }

  AudioPlayer _newCrossfadePlayer() {
    final injected = _injectedCrossfadePlayer;
    if (injected != null && !_injectedCrossfadePlayerUsed) {
      _injectedCrossfadePlayerUsed = true;
      _registerInjectedEqualizer(injected);
      return injected;
    }
    final factory = _crossfadePlayerFactory;
    if (factory == null) return _createAudioPlayer();
    final player = factory();
    _registerInjectedEqualizer(player);
    return player;
  }

  _JustAudioCrossfadeLoadPlan _crossfadeLoadPlan(
    CrossfadePlaybackSource source,
  ) {
    switch (source) {
      case LocalCrossfadePlaybackSource(:final track):
        final tracks = _nativeLocalQueueLoaded
            ? List<LocalTrack>.of(_localQueueTracks)
            : <LocalTrack>[];
        final nativeNextIndex = _nativeLocalQueueLoaded
            ? _player.nextIndex
            : null;
        var targetIndex =
            nativeNextIndex != null &&
                nativeNextIndex >= 0 &&
                nativeNextIndex < tracks.length &&
                tracks[nativeNextIndex].id == track.id &&
                tracks[nativeNextIndex].filePath == track.filePath
            ? nativeNextIndex
            : tracks.indexWhere(
                (candidate) =>
                    candidate.id == track.id &&
                    candidate.filePath == track.filePath,
              );
        if (targetIndex < 0) {
          tracks.add(track);
          targetIndex = tracks.length - 1;
        }
        final activeShuffleIndices = _nativeLocalQueueLoaded
            ? List<int>.of(_player.shuffleIndices)
            : const <int>[];
        final hasCompleteShuffleOrder =
            activeShuffleIndices.length == tracks.length &&
            activeShuffleIndices.toSet().length == tracks.length &&
            activeShuffleIndices.every(
              (index) => index >= 0 && index < tracks.length,
            );
        return _JustAudioCrossfadeLoadPlan(
          audioSources: tracks.map(_localAudioSource).toList(growable: false),
          initialIndex: targetIndex,
          localTracks: tracks,
          remoteSources: const [],
          remoteHasSingleLogicalItem: false,
          nativeLocalQueueLoaded: _nativeLocalQueueLoaded,
          shuffleOrder: hasCompleteShuffleOrder
              ? _FixedShuffleOrder(activeShuffleIndices)
              : null,
        );
      case RemoteCrossfadePlaybackSource(:final source):
        final sources = List<RemotePlaybackSource>.of(_remoteQueueSources);
        var targetIndex = sources.indexWhere(
          (candidate) => candidate.sourceKey == source.sourceKey,
        );
        if (targetIndex < 0) {
          sources.add(source);
          targetIndex = sources.length - 1;
        }
        return _JustAudioCrossfadeLoadPlan(
          audioSources: sources.map(_remoteAudioSource).toList(growable: false),
          initialIndex: targetIndex,
          localTracks: const [],
          remoteSources: sources,
          remoteHasSingleLogicalItem: source.isOnlyLogicalQueueItem,
          nativeLocalQueueLoaded: false,
          shuffleOrder: null,
        );
    }
  }

  bool _isCrossfadeCurrent(int generation) =>
      !_disposed &&
      (_crossfadeEnabled || _sourceUpgradeActive) &&
      generation == _crossfadeGeneration;

  Future<void> _abortCrossfadeGeneration(int generation) async {
    if (!_isCrossfadeCurrent(generation)) {
      return;
    }
    _crossfadeGeneration++;
    await _resetCrossfadeState(restorePrimaryVolume: true);
  }

  Future<void> _resetCrossfadeState({
    required bool restorePrimaryVolume,
    bool preserveStandby = false,
    bool preserveSourceUpgrade = false,
  }) async {
    if (!preserveSourceUpgrade) _sourceUpgradeActive = false;
    _crossfadeRamp?.cancel();
    _crossfadeRamp = null;
    _crossfadeStartGeneration = null;
    _crossfadePrimaryGain = 1;
    _crossfadeIncomingGain = 0;
    if (_disableCrossfadeAfterHandoff) {
      // The user may disable crossfade after both decks became audible and
      // the incoming deck may then fail before promotion. Consume the pending
      // setting synchronously so a late reset cannot leave the service enabled
      // while Settings already says it is off.
      _disableCrossfadeAfterHandoff = false;
      _crossfadeEnabled = false;
    }
    _crossfadePaused = false;
    _preparedCrossfadeSource = null;
    _preparedCrossfadePlan = null;
    _crossfadePreparation = null;
    final incoming = _crossfadePlayer;
    if (!preserveStandby) {
      _standbyRetirementGeneration++;
      // Detach synchronously before the first await. Any setting change that
      // arrives while reset is cancelling subscriptions will then target only
      // the surviving primary deck, never a player about to be disposed.
      _crossfadePlayer = null;
      _skipSilenceDeckMismatch = false;
    }
    await _crossfadeErrorSubscription?.cancel();
    _crossfadeErrorSubscription = null;
    if (incoming != null && !preserveStandby) {
      // A setter already in flight may still reference the detached deck.
      // Let that in-flight native write finish before teardown.
      await _skipSilenceWriteTail;
      await _equalizerWriteTail;
      final equalizerDeck = _equalizerDecks.remove(incoming);
      await equalizerDeck?.cancelSubscriptions();
      _uncertainSkipSilencePlayers.remove(incoming);
      _timedOutSkipSilenceWriteTokens.remove(incoming);
      _crossfadePlayLeases.remove(incoming);
      try {
        await incoming.stop().timeout(const Duration(seconds: 2));
      } catch (_) {
        // A stale standby must never block the logical player.
      }
      try {
        await incoming.dispose().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Native teardown is best effort after an interrupted preload.
      }
    }
    if (restorePrimaryVolume && !_disposed) {
      try {
        // A ramp tick may already be queued when cancellation wins. Restore
        // through the same lane so this write is guaranteed to be last.
        await _writePrimaryCrossfadeVolume(_masterVolume);
      } catch (_) {
        // The next explicit load restores the logical master volume.
      }
    }
    await _flushPendingSkipSilenceConfiguration();
  }

  Future<void> _invalidateCrossfadeForExplicitAction() async {
    _crossfadeGeneration++;
    final promotion = _crossfadePromotionCompletion;
    if (promotion != null) {
      await promotion.future;
    }
    await _resetCrossfadeState(restorePrimaryVolume: true);
  }

  Future<void> _awaitCrossfadeShutdownBarrier() async {
    final promotion = _crossfadePromotionCompletion;
    final timeout = _operationTimeout < _crossfadeShutdownGrace
        ? _operationTimeout
        : _crossfadeShutdownGrace;
    try {
      await Future.wait<void>([
        if (promotion != null) promotion.future,
        _crossfadeVolumeWriteTail,
        _skipSilenceWriteTail,
      ]).timeout(timeout);
    } catch (_) {
      // AudioPlayer.dispose is the bounded fallback for an unresponsive native
      // command. Reaching it only after this grace period keeps the normal path
      // serialized without letting a wedged load block application shutdown.
    }
  }

  void _maybeStartCrossfade({Duration? positionOverride}) {
    if (_sourceUpgradeActive) return;
    if (_skipSilenceDeckMismatch ||
        _skipSilenceConfigurationPending ||
        _hasUncertainSkipSilenceDecks) {
      return;
    }
    final trackDuration = _usableDuration(_snapshot.duration);
    final outgoingCompleted =
        _player.processingState == ProcessingState.completed;
    final effectiveDuration = crossfadeStartDuration(
      enabled: _crossfadeEnabled,
      disposed: _disposed,
      overlapActive:
          _crossfadeRamp != null || _crossfadeStartGeneration != null,
      promotionInProgress: _crossfadePromotionInProgress,
      sourcePrepared: _preparedCrossfadeSource != null,
      standbyReady: _crossfadePlayer != null,
      playing: _snapshot.status == PlayerStatus.playing || outgoingCompleted,
      trackDuration: trackDuration,
      position:
          positionOverride ??
          (outgoingCompleted && trackDuration != null
              ? trackDuration
              : _snapshot.position),
      configuredDuration: _crossfadeDuration,
      allowLateStart:
          outgoingCompleted ||
          (_supportsSkipSilence && _appliedSkipSilenceEnabled),
    );
    if (effectiveDuration == null) return;
    final generation = _crossfadeGeneration;
    _crossfadeStartGeneration = generation;
    unawaited(_runCrossfade(generation, effectiveDuration));
  }

  Future<void> _runCrossfade(int generation, Duration duration) async {
    final startupPrimary = _player;
    final startupPrimaryIndex = startupPrimary.currentIndex;
    final startupPlaybackGeneration = _playbackGeneration;
    try {
      // A native AudioSink option write and the first volume ramp must never
      // start concurrently. Once this lane drains, the pending marker keeps
      // newer skip-silence writes deferred until promotion.
      await _skipSilenceWriteTail;
      final outgoing = _player;
      final incoming = _crossfadePlayer;
      final source = _preparedCrossfadeSource;
      if (incoming == null ||
          source == null ||
          !_isCrossfadeCurrent(generation) ||
          _crossfadeRamp != null ||
          _skipSilenceDeckMismatch ||
          _skipSilenceConfigurationPending ||
          _hasUncertainSkipSilenceDecks ||
          _crossfadeStartGeneration != generation) {
        return;
      }
      final trackDuration = _usableDuration(_snapshot.duration);
      final outgoingCompleted =
          outgoing.processingState == ProcessingState.completed;
      final currentPosition = outgoingCompleted && trackDuration != null
          ? trackDuration
          : outgoing.position;
      final currentRampDuration = crossfadeStartDuration(
        enabled: _crossfadeEnabled,
        disposed: _disposed,
        overlapActive: false,
        promotionInProgress: _crossfadePromotionInProgress,
        sourcePrepared: true,
        standbyReady: true,
        playing: _snapshot.status == PlayerStatus.playing || outgoingCompleted,
        trackDuration: trackDuration,
        position: currentPosition,
        configuredDuration: duration,
        allowLateStart:
            outgoingCompleted ||
            (_supportsSkipSilence && _appliedSkipSilenceEnabled),
      );
      if (currentRampDuration == null) {
        return;
      }
      late final CrossfadeRamp ramp;
      ramp = CrossfadeRamp(
        duration: currentRampDuration,
        applyGains: (gains) async {
          if (!_isCrossfadeCurrent(generation) ||
              !identical(_crossfadeRamp, ramp) ||
              !identical(_player, outgoing) ||
              !identical(_crossfadePlayer, incoming)) {
            return;
          }
          _crossfadePrimaryGain = gains.outgoing;
          _crossfadeIncomingGain = gains.incoming;
          final master = _masterVolume;
          await _writeCrossfadeVolumes(
            outgoing: outgoing,
            incoming: incoming,
            outgoingVolume: gains.outgoing * master,
            incomingVolume: gains.incoming * master,
          );
        },
      );
      _crossfadeRamp = ramp;
      _crossfadeStartGeneration = null;
      unawaited(_playCrossfadeIncoming(incoming, generation, source));
      final completion = ramp.start();
      if (_crossfadePaused ||
          (_snapshot.status != PlayerStatus.playing && !outgoingCompleted)) {
        ramp.pause();
        await incoming.pause();
      }
      final completed = await completion;
      if (!completed ||
          !_isCrossfadeCurrent(generation) ||
          !identical(_crossfadeRamp, ramp) ||
          !identical(_crossfadePlayer, incoming)) {
        return;
      }
      await _promoteCrossfadePlayer(
        generation: generation,
        outgoing: outgoing,
        incoming: incoming,
        source: source,
      );
    } catch (error, stackTrace) {
      if (_isCrossfadeCurrent(generation)) {
        developer.log(
          'just_audio crossfade failed',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
        _crossfadeGeneration++;
        await _resetCrossfadeState(restorePrimaryVolume: true);
        if (!_disposed) {
          // Promotion may already have moved the primary playlist before a
          // later native option/volume write failed. Reflect its authoritative
          // item so metadata can never remain on the outgoing song.
          _reconcilePrimaryAfterCrossfadeAbort(_player);
        }
      }
    } finally {
      final ownedPendingStart = _crossfadeStartGeneration == generation;
      if (ownedPendingStart) {
        _crossfadeStartGeneration = null;
      }
      if (ownedPendingStart) {
        await _flushPendingSkipSilenceConfiguration();
      }
      if (_crossfadeRamp == null &&
          _crossfadeStartGeneration == null &&
          !_crossfadePromotionInProgress &&
          startupPrimary.processingState == ProcessingState.completed) {
        _reconcilePrimaryAfterCrossfadeAbort(
          startupPrimary,
          expectedIndex: startupPrimaryIndex,
          expectedPlaybackGeneration: startupPlaybackGeneration,
        );
      }
    }
  }

  Future<void> _playCrossfadeIncoming(
    AudioPlayer incoming,
    int generation,
    CrossfadePlaybackSource source,
  ) async {
    final lease = ++_nextCrossfadePlayLease;
    _crossfadePlayLeases[incoming] = lease;
    final playbackGeneration = _playbackGeneration;
    final expectedSourceTag = incoming.sequenceState.currentSource?.tag;
    bool ownsSource() =>
        _crossfadePlayLeases[incoming] == lease &&
        expectedSourceTag != null &&
        identical(incoming.sequenceState.currentSource?.tag, expectedSourceTag);
    try {
      await incoming.play();
    } catch (error, stackTrace) {
      try {
        if (ownsSource() &&
            _isCrossfadeCurrent(generation) &&
            identical(incoming, _crossfadePlayer)) {
          developer.log(
            'just_audio standby play failed',
            name: 'BStreamPlayback',
            error: error,
            stackTrace: stackTrace,
          );
          await _abortCrossfadeGeneration(generation);
        } else if (ownsSource() &&
            !_disposed &&
            playbackGeneration == _playbackGeneration &&
            identical(incoming, _player)) {
          // play() may fail after this physical deck has already been promoted.
          // Follow the deck across the role swap instead of dropping that late
          // failure merely because it is no longer named `_crossfadePlayer`.
          developer.log(
            'promoted crossfade deck failed to start',
            name: 'BStreamPlayback',
            error: error,
            stackTrace: stackTrace,
          );
          await _reportPlaybackFailure(
            error,
            playbackGeneration,
            switch (source) {
              RemoteCrossfadePlaybackSource(:final source) => source.track,
              _ => null,
            },
            isStillCurrent: () =>
                ownsSource() &&
                playbackGeneration == _playbackGeneration &&
                identical(incoming, _player),
          );
        }
      } catch (recoveryError, recoveryStackTrace) {
        if (!_disposed) {
          developer.log(
            'crossfade play failure recovery failed',
            name: 'BStreamPlayback',
            error: recoveryError,
            stackTrace: recoveryStackTrace,
          );
        }
      }
    } finally {
      if (_crossfadePlayLeases[incoming] == lease) {
        _crossfadePlayLeases.remove(incoming);
      }
    }
  }

  Future<void> _promotePreparedCrossfadeImmediately({
    Future<void> Function()? onPromotionFailure,
  }) async {
    final outgoing = _player;
    final incoming = _crossfadePlayer;
    final source = _preparedCrossfadeSource;
    final ramp = _crossfadeRamp;
    final generation = _crossfadeGeneration;
    if (incoming == null ||
        source == null ||
        ramp == null ||
        _crossfadePromotionInProgress) {
      return;
    }
    try {
      if (!_isCrossfadeCurrent(generation) ||
          !identical(outgoing, _player) ||
          !identical(incoming, _crossfadePlayer) ||
          !identical(ramp, _crossfadeRamp) ||
          _crossfadePromotionInProgress) {
        return;
      }
      ramp.cancel();
      await _promoteCrossfadePlayer(
        generation: generation,
        outgoing: outgoing,
        incoming: incoming,
        source: source,
      );
      if (!identical(incoming, _player) &&
          !_crossfadePromotionInProgress &&
          _isCrossfadeCurrent(generation) &&
          identical(outgoing, _player) &&
          identical(ramp, _crossfadeRamp)) {
        throw StateError('Immediate crossfade promotion did not complete.');
      }
    } catch (error, stackTrace) {
      if (!_disposed) {
        developer.log(
          'immediate crossfade promotion failed',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        if (_isCrossfadeCurrent(generation) &&
            identical(outgoing, _player) &&
            identical(incoming, _crossfadePlayer)) {
          _crossfadeGeneration++;
          await _resetCrossfadeState(restorePrimaryVolume: true);
          _reconcilePrimaryAfterCrossfadeAbort(outgoing);
          if (onPromotionFailure != null) {
            await onPromotionFailure();
          }
        }
      } catch (recoveryError, recoveryStackTrace) {
        if (!_disposed) {
          developer.log(
            'immediate crossfade recovery failed',
            name: 'BStreamPlayback',
            error: recoveryError,
            stackTrace: recoveryStackTrace,
          );
        }
      }
    }
  }

  Future<void> _promoteCrossfadePlayer({
    required int generation,
    required AudioPlayer outgoing,
    required AudioPlayer incoming,
    required CrossfadePlaybackSource source,
  }) async {
    if (_crossfadePromotionInProgress ||
        !_isCrossfadeCurrent(generation) ||
        !identical(outgoing, _player) ||
        !identical(incoming, _crossfadePlayer)) {
      return;
    }
    _crossfadePromotionInProgress = true;
    final promotionCompletion = Completer<void>();
    _crossfadePromotionCompletion = promotionCompletion;
    try {
      await _enqueueQueueMutation(() async {
        final plan = _preparedCrossfadePlan;
        if (!_isCrossfadeCurrent(generation) ||
            !identical(outgoing, _player) ||
            plan == null ||
            !identical(incoming, _crossfadePlayer)) {
          return;
        }
        // The prepared deck is already rendering the next source and owns its
        // exact decoder clock. Reassert terminal gains, then commit a pure role
        // swap: no seek, reload, or same-track settle is allowed at this seam.
        _crossfadePrimaryGain = 0;
        _crossfadeIncomingGain = 1;
        await _writeCrossfadeVolumes(
          outgoing: outgoing,
          incoming: incoming,
          outgoingVolume: 0,
          incomingVolume: _masterVolume,
        );
        if (!_isCrossfadeCurrent(generation) ||
            !identical(outgoing, _player) ||
            !identical(incoming, _crossfadePlayer)) {
          return;
        }
        var nextSnapshot = _sourceUpgradeActive
            ? _snapshot.copyWith(position: incoming.position)
            : _crossfadeSnapshot(
                source,
                position: incoming.position,
                detectedDuration: incoming.duration,
              );
        if (_crossfadePaused || _snapshot.status == PlayerStatus.paused) {
          nextSnapshot = nextSnapshot.copyWith(status: PlayerStatus.paused);
        }

        await _detachPrimaryPlayer();
        await _crossfadeErrorSubscription?.cancel();
        _crossfadeErrorSubscription = null;
        if (!_isCrossfadeCurrent(generation) ||
            !identical(outgoing, _player) ||
            !identical(incoming, _crossfadePlayer)) {
          if (!_disposed && identical(outgoing, _player)) {
            _attachPrimaryPlayer(outgoing);
          }
          return;
        }

        _player = incoming;
        _crossfadePlayer = outgoing;
        _adoptCrossfadeLoadPlan(plan, source);
        _crossfadeRamp = null;
        _preparedCrossfadeSource = null;
        _preparedCrossfadePlan = null;
        _crossfadePreparation = null;
        _crossfadePrimaryGain = 1;
        _crossfadeIncomingGain = 0;
        _snapshot = nextSnapshot;
        _attachPrimaryPlayer(incoming);
        _emit(nextSnapshot);
        if (_disableCrossfadeAfterHandoff) {
          _disableCrossfadeAfterHandoff = false;
          _crossfadeEnabled = false;
        }
        _scheduleCrossfadeRetirement(outgoing);
      }, label: 'crossfadePromotion');
    } finally {
      if (!promotionCompletion.isCompleted) {
        promotionCompletion.complete();
      }
      if (identical(_crossfadePromotionCompletion, promotionCompletion)) {
        _crossfadePromotionCompletion = null;
      }
      _crossfadePromotionInProgress = false;
      await _flushPendingSkipSilenceConfiguration();
    }
  }

  void _adoptCrossfadeLoadPlan(
    _JustAudioCrossfadeLoadPlan plan,
    CrossfadePlaybackSource source,
  ) {
    if (plan.remoteSources.isNotEmpty) {
      _localQueueIds = const [];
      _localQueueTracks = const [];
      _nativeLocalQueueLoaded = false;
      _remoteQueueSources = List<RemotePlaybackSource>.of(plan.remoteSources);
      _remoteHasSingleLogicalItem = plan.remoteHasSingleLogicalItem;
      _activeRemoteTrack = switch (source) {
        RemoteCrossfadePlaybackSource(:final source) => source.track,
        _ => null,
      };
      return;
    }
    _activeRemoteTrack = null;
    _remoteQueueSources = const [];
    _remoteHasSingleLogicalItem = false;
    _localQueueTracks = List<LocalTrack>.unmodifiable(plan.localTracks);
    _localQueueIds = plan.localTracks
        .map((track) => track.id)
        .toList(growable: false);
    _nativeLocalQueueLoaded = plan.nativeLocalQueueLoaded;
  }

  PlayerSnapshot _crossfadeSnapshot(
    CrossfadePlaybackSource source, {
    required Duration position,
    required Duration? detectedDuration,
  }) {
    return switch (source) {
      LocalCrossfadePlaybackSource(:final track) => PlayerSnapshot(
        status: PlayerStatus.playing,
        title: track.title,
        artist: track.artist,
        album: track.album,
        trackId: track.id,
        sourceUrl: track.sourceUrl,
        thumbnailUrl: track.thumbnailPath ?? track.thumbnailUrl,
        position: position,
        duration: _usableDuration(detectedDuration) ?? track.duration,
        volume: _masterVolume,
        isRemote: false,
        isExternal: track.isExternal,
        shuffleEnabled: _shuffleEnabled,
        repeatMode: _repeatMode,
      ),
      RemoteCrossfadePlaybackSource(:final source) => PlayerSnapshot(
        status: PlayerStatus.playing,
        title: source.track.title,
        artist: source.track.artist,
        album: source.track.album,
        trackId: source.track.id.isEmpty ? source.track.url : source.track.id,
        queueEntryId: source.queueEntryId,
        sourceUrl: source.track.url,
        thumbnailUrl: source.track.thumbnailUrl,
        position: position,
        duration: _usableDuration(detectedDuration) ?? source.track.duration,
        volume: _masterVolume,
        isRemote: true,
        shuffleEnabled: _shuffleEnabled,
        repeatMode: _repeatMode,
      ),
    };
  }

  Future<void> _writeCrossfadeVolumes({
    required AudioPlayer outgoing,
    required AudioPlayer incoming,
    required double outgoingVolume,
    required double incomingVolume,
  }) {
    final write = _crossfadeVolumeWriteTail.then((_) async {
      if (_disposed) {
        return;
      }
      await Future.wait<void>([
        outgoing.setVolume(outgoingVolume.clamp(0, 1).toDouble()),
        incoming.setVolume(incomingVolume.clamp(0, 1).toDouble()),
      ]);
    });
    _crossfadeVolumeWriteTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> _writePrimaryCrossfadeVolume(double volume) {
    final primary = _player;
    final write = _crossfadeVolumeWriteTail.then((_) async {
      if (_disposed) {
        return;
      }
      if (identical(primary, _player)) {
        await primary.setVolume(volume.clamp(0, 1).toDouble());
      }
    });
    _crossfadeVolumeWriteTail = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }

  Future<void> _retireCrossfadePlayer(
    AudioPlayer player,
    int retirementGeneration,
  ) async {
    bool canRetire() =>
        !_disposed &&
        retirementGeneration == _standbyRetirementGeneration &&
        identical(player, _crossfadePlayer) &&
        _preparedCrossfadeSource == null &&
        _crossfadePreparation == null;

    await Future<void>.delayed(_crossfadeRetirementGrace);
    if (!canRetire()) {
      return;
    }
    // Stop/reuse and AudioSink configuration share one lane. Otherwise a
    // preference change arriving exactly at the 250 ms retirement boundary
    // could address a deck while it is being stopped.
    final previous = _skipSilenceWriteTail;
    final retirement = previous.catchError((_) {}).then<void>((_) async {
      if (!canRetire()) {
        return;
      }
      try {
        await player.stop().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Promotion is already complete; retirement cannot affect playback.
      }
      try {
        await player.setVolume(0).timeout(const Duration(seconds: 2));
      } catch (_) {
        // The next preparation will assert the muted standby gain again.
      }
    });
    _skipSilenceWriteTail = retirement.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    await retirement;
  }

  void _scheduleCrossfadeRetirement(AudioPlayer player) {
    final retirementGeneration = ++_standbyRetirementGeneration;
    late final Future<void> retirement;
    retirement = _retireCrossfadePlayer(
      player,
      retirementGeneration,
    ).whenComplete(() => _crossfadeRetirements.remove(retirement));
    _crossfadeRetirements.add(retirement);
    unawaited(retirement);
  }

  @override
  Future<void> playRemote(
    TrackInfo track, {
    Duration initialPosition = Duration.zero,
  }) async {
    final source = track.streamUrl;
    if (source == null || source.isEmpty) {
      throw const app_errors.PlayerException(
        'No hay una URL reproducible. Obtén la información del track primero.',
        code: 'missing_stream_url',
      );
    }
    final uri = Uri.tryParse(source);
    if (uri == null || !uri.hasScheme) {
      throw const app_errors.PlayerException(
        'La URL reproducible no es válida.',
        code: 'invalid_stream_url',
      );
    }
    await playRemoteSource(
      RemotePlaybackSource(
        track: track,
        uri: uri,
        queueEntryId: 'standalone:${track.id.isEmpty ? track.url : track.id}',
        httpHeaders: track.httpHeaders,
        isOnlyLogicalQueueItem: true,
      ),
      initialPosition: initialPosition,
    );
  }

  @override
  Future<void> playRemoteSource(
    RemotePlaybackSource source, {
    Duration initialPosition = Duration.zero,
  }) async {
    final startPosition = initialPosition < Duration.zero
        ? Duration.zero
        : initialPosition;
    final generation = ++_playbackGeneration;
    _beginPlaybackIntent(generation);
    _remoteQueueRevision++;
    _cancelActiveSourceLoad();
    if (!await _prepareForSourceLoad(generation)) {
      return;
    }
    final track = source.track;

    _activeRemoteTrack = track;
    _localQueueIds = const [];
    _localQueueTracks = const [];
    _nativeLocalQueueLoaded = false;
    _reportedFailureGeneration = null;
    _reportedFailureToken = null;
    _diagnosticGeneration = null;
    _diagnosticFuture = null;
    _emit(
      PlayerSnapshot(
        status: PlayerStatus.loading,
        title: track.title,
        artist: track.artist,
        album: track.album,
        trackId: track.id.isEmpty ? track.url : track.id,
        queueEntryId: source.queueEntryId,
        sourceUrl: track.url,
        thumbnailUrl: track.thumbnailUrl,
        duration: track.duration,
        position: startPosition,
        volume: _masterVolume,
        isRemote: true,
      ),
    );
    _remoteStartupWatch = Stopwatch()..start();
    _loggedRemoteDuration = track.duration != null;
    developer.log(
      'playRemote start, hasDuration=${track.duration != null}, '
      'hasHeaders=${track.httpHeaders?.isNotEmpty == true}, '
      'format=${track.streamExtension ?? 'unknown'}',
      name: 'BStreamPlayback',
    );
    await _enqueueQueueMutation(
      () async {
        if (generation != _playbackGeneration) {
          return;
        }
        _localQueueIds = const [];
        _remoteQueueSources = [source];
        _remoteHasSingleLogicalItem = source.isOnlyLogicalQueueItem;
        try {
          final loadedDuration = await _player.setAudioSources(
            [_remoteAudioSource(source)],
            initialIndex: 0,
            initialPosition: startPosition,
            // Validate the signed URL before reporting that playback has
            // started. This turns HTTP/format failures into a catchable error
            // instead of a later, easily lost background event.
            preload: true,
          );
          if (generation == _playbackGeneration &&
              _usableDuration(loadedDuration) != null) {
            _emit(_snapshot.copyWith(duration: loadedDuration));
          }
        } catch (error) {
          if (generation == _playbackGeneration) {
            final baseMessage = _playerErrorMessage(error);
            final message = await _diagnosticMessage(error, generation, track);
            if (message != baseMessage) {
              throw app_errors.PlayerException(
                message,
                code: 'playback_source_error',
                details: error,
              );
            }
          }
          rethrow;
        }
        if (generation != _playbackGeneration) {
          return;
        }
        developer.log(
          'setAudioSources returned after ${_remoteStartupWatch?.elapsedMilliseconds ?? 0}ms',
          name: 'BStreamPlayback',
        );
        await _applyPlaybackOptions();
        if (generation != _playbackGeneration) {
          return;
        }
        _startPlayback(generation);
        developer.log(
          'play requested after ${_remoteStartupWatch?.elapsedMilliseconds ?? 0}ms',
          name: 'BStreamPlayback',
        );
      },
      isSourceLoad: true,
      label: 'setAudioSources',
      onTimeout: () {
        _handleSourceLoadTimeout(generation);
      },
    ).whenComplete(() => _finishSourceLoad(generation));
  }

  @override
  Future<void> updateRemoteQueue(
    List<RemotePlaybackSource> upcoming, {
    bool finalize = true,
  }) {
    final generation = _playbackGeneration;
    final revision = ++_remoteQueueRevision;
    final desired = List<RemotePlaybackSource>.unmodifiable(upcoming);
    return _enqueueQueueMutation(
      () async {
        if (generation != _playbackGeneration ||
            revision != _remoteQueueRevision ||
            _remoteQueueSources.isEmpty) {
          return;
        }
        await _reconcileRemoteQueue(
          desired,
          generation,
          revision,
          finalize: finalize,
        );
      },
      label: 'updateRemoteQueue',
      onTimeout: () {
        if (generation == _playbackGeneration &&
            revision == _remoteQueueRevision) {
          _remoteQueueRevision++;
        }
      },
    );
  }

  Future<void> _reconcileRemoteQueue(
    List<RemotePlaybackSource> upcoming,
    int generation,
    int revision, {
    required bool finalize,
  }) async {
    var currentIndex = _player.currentIndex;
    if (currentIndex == null ||
        currentIndex < 0 ||
        currentIndex >= _remoteQueueSources.length) {
      return;
    }
    final currentEntryId = _remoteQueueSources[currentIndex].queueEntryId;

    bool isCurrent() {
      if (_disposed ||
          generation != _playbackGeneration ||
          revision != _remoteQueueRevision) {
        return false;
      }
      final index = _player.currentIndex;
      return index != null &&
          index >= 0 &&
          index < _remoteQueueSources.length &&
          _remoteQueueSources[index].queueEntryId == currentEntryId;
    }

    if (currentIndex > 1) {
      final removeCount = currentIndex - 1;
      await _player.removeAudioSourceRange(0, removeCount);
      if (!isCurrent()) {
        return;
      }
      _remoteQueueSources.removeRange(0, removeCount);
      currentIndex = 1;
    }

    for (var offset = 0; offset < upcoming.length; offset++) {
      if (!isCurrent()) {
        return;
      }
      final desired = upcoming[offset];
      final targetIndex = currentIndex + 1 + offset;
      if (targetIndex < _remoteQueueSources.length &&
          _remoteQueueSources[targetIndex].sourceKey == desired.sourceKey) {
        continue;
      }

      var existingIndex = -1;
      for (
        var index = targetIndex + 1;
        index < _remoteQueueSources.length;
        index++
      ) {
        if (_remoteQueueSources[index].sourceKey == desired.sourceKey) {
          existingIndex = index;
          break;
        }
      }
      if (existingIndex >= 0) {
        await _player.moveAudioSource(existingIndex, targetIndex);
        if (!isCurrent()) {
          return;
        }
        final moved = _remoteQueueSources.removeAt(existingIndex);
        _remoteQueueSources.insert(targetIndex, moved);
      } else {
        await _player.insertAudioSource(
          targetIndex,
          _remoteAudioSource(desired),
        );
        if (!isCurrent()) {
          return;
        }
        _remoteQueueSources.insert(targetIndex, desired);
      }
    }

    final desiredLength = currentIndex + 1 + upcoming.length;
    while (finalize && _remoteQueueSources.length > desiredLength) {
      if (!isCurrent()) {
        return;
      }
      final removeIndex = _remoteQueueSources.length - 1;
      await _player.removeAudioSourceAt(removeIndex);
      if (!isCurrent()) {
        return;
      }
      _remoteQueueSources.removeAt(removeIndex);
    }
  }

  Future<void> _enqueueQueueMutation(
    Future<void> Function() mutation, {
    bool isSourceLoad = false,
    required String label,
    void Function()? onTimeout,
  }) {
    final operation = _remoteQueueMutationTail.then((_) async {
      if (_disposed) {
        return;
      }
      final lease = _JustAudioOperationLease(isSourceLoad: isSourceLoad);
      _activeQueueOperation = lease;
      try {
        await _runWithDeadline(
          mutation,
          lease,
          label: label,
          onTimeout: onTimeout,
        );
      } finally {
        if (identical(_activeQueueOperation, lease)) {
          _activeQueueOperation = null;
        }
      }
    });
    _remoteQueueMutationTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> _runWithDeadline(
    Future<void> Function() operation,
    _JustAudioOperationLease lease, {
    required String label,
    void Function()? onTimeout,
  }) {
    final result = Completer<void>();
    Future<void>.sync(operation).then(
      (_) {
        if (!result.isCompleted) {
          result.complete();
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!result.isCompleted) {
          result.completeError(error, stackTrace);
        }
      },
    );
    lease.cancelled.then((_) {
      if (!result.isCompleted) {
        result.complete();
      }
    });
    void completeTimeout() {
      if (result.isCompleted || lease.isCancelled) {
        return;
      }
      try {
        onTimeout?.call();
        result.completeError(
          TimeoutException(
            'just_audio $label exceeded $_operationTimeout',
            _operationTimeout,
          ),
        );
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    }

    Timer? timer;
    final injectedDeadline = _operationDeadline;
    if (injectedDeadline == null) {
      timer = Timer(_operationTimeout, completeTimeout);
    } else {
      injectedDeadline(_operationTimeout).then(
        (_) => completeTimeout(),
        onError: (Object error, StackTrace stackTrace) {
          if (!result.isCompleted) {
            result.completeError(error, stackTrace);
          }
        },
      );
    }
    return result.future.whenComplete(() => timer?.cancel());
  }

  Future<void> _runStandaloneWithDeadline(
    Future<void> Function() operation, {
    required String label,
  }) {
    return _runWithDeadline(
      operation,
      _JustAudioOperationLease(isSourceLoad: false),
      label: label,
    );
  }

  void _cancelActiveSourceLoad() {
    final operation = _activeQueueOperation;
    if (operation?.isSourceLoad == true) {
      operation!.cancel();
    }
  }

  void _cancelActiveQueueOperation() {
    _activeQueueOperation?.cancel();
  }

  void _handleSourceLoadTimeout(int generation) {
    if (_disposed || generation != _playbackGeneration) {
      return;
    }
    _playbackGeneration++;
    _remoteQueueRevision++;
    _crossfadeGeneration++;
    _standbyRetirementGeneration++;
    unawaited(_resetCrossfadeState(restorePrimaryVolume: true));
    // Establish failure ownership before stop's synchronous playing=false
    // notification. The controller may recover this source; treating this
    // teardown event as a user pause would cancel that bounded recovery.
    _emit(
      _snapshot.copyWith(
        status: PlayerStatus.failed,
        errorMessage: 'El reproductor tardó demasiado en abrir el audio.',
      ),
    );
    // stop() switches just_audio's platform activation synchronously. That
    // interrupts the still-alive native load before its Future can complete
    // and publish a source after this timeout.
    unawaited(
      _player.stop().catchError((Object error, StackTrace stackTrace) {
        developer.log(
          'failed to interrupt timed-out source load',
          name: 'BStreamPlayback',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
  }

  @override
  Future<void> playLocal(
    LocalTrack track, {
    Duration initialPosition = Duration.zero,
  }) async {
    final startPosition = initialPosition < Duration.zero
        ? Duration.zero
        : initialPosition;
    final generation = ++_playbackGeneration;
    _beginPlaybackIntent(generation);
    _activeRemoteTrack = null;
    _remoteQueueRevision++;
    _cancelActiveSourceLoad();
    if (!await _prepareForSourceLoad(generation)) {
      return;
    }
    _localQueueIds = const [];
    _localQueueTracks = const [];
    _nativeLocalQueueLoaded = false;
    _emit(
      PlayerSnapshot(
        status: PlayerStatus.loading,
        title: track.title,
        artist: track.artist,
        album: track.album,
        trackId: track.id,
        sourceUrl: track.sourceUrl,
        thumbnailUrl: track.thumbnailPath ?? track.thumbnailUrl,
        duration: track.duration,
        position: startPosition,
        volume: _masterVolume,
        isRemote: false,
        isExternal: track.isExternal,
      ),
    );
    await _enqueueQueueMutation(
      () async {
        if (generation != _playbackGeneration) {
          return;
        }
        _remoteQueueSources = const [];
        _remoteHasSingleLogicalItem = false;
        await _player.setAudioSource(
          _localAudioSource(track),
          initialPosition: startPosition,
        );
        if (generation != _playbackGeneration) {
          return;
        }
        await _applyPlaybackOptions();
        if (generation != _playbackGeneration) {
          return;
        }
        _localQueueIds = [track.id];
        _localQueueTracks = [track];
        _nativeLocalQueueLoaded = false;
        _startPlayback(generation);
      },
      isSourceLoad: true,
      label: 'setAudioSource',
      onTimeout: () {
        _handleSourceLoadTimeout(generation);
      },
    ).whenComplete(() => _finishSourceLoad(generation));
  }

  @override
  Future<void> playLocalQueue(
    List<LocalTrack> tracks,
    int initialIndex, {
    Duration initialPosition = Duration.zero,
  }) async {
    if (tracks.isEmpty) {
      return;
    }
    final generation = ++_playbackGeneration;
    _beginPlaybackIntent(generation);
    _activeRemoteTrack = null;
    _remoteQueueRevision++;
    _cancelActiveSourceLoad();
    if (!await _prepareForSourceLoad(generation)) {
      return;
    }
    final safeIndex = initialIndex.clamp(0, tracks.length - 1);
    final current = tracks[safeIndex];
    final startPosition = initialPosition < Duration.zero
        ? Duration.zero
        : initialPosition;
    _emit(
      PlayerSnapshot(
        status: PlayerStatus.loading,
        title: current.title,
        artist: current.artist,
        album: current.album,
        trackId: current.id,
        sourceUrl: current.sourceUrl,
        thumbnailUrl: current.thumbnailPath ?? current.thumbnailUrl,
        duration: current.duration,
        position: startPosition,
        volume: _masterVolume,
        isRemote: false,
        isExternal: current.isExternal,
      ),
    );
    final queueIds = tracks.map((track) => track.id).toList(growable: false);
    await _enqueueQueueMutation(
      () async {
        if (generation != _playbackGeneration) {
          return;
        }
        _remoteQueueSources = const [];
        _remoteHasSingleLogicalItem = false;
        if (_sameQueue(queueIds, _localQueueIds) &&
            _player.sequence.length == tracks.length) {
          await _player.seek(startPosition, index: safeIndex);
        } else {
          await _player.setAudioSources(
            tracks.map(_localAudioSource).toList(growable: false),
            initialIndex: safeIndex,
            initialPosition: startPosition,
          );
          _localQueueIds = queueIds;
        }
        _localQueueTracks = List<LocalTrack>.unmodifiable(tracks);
        _nativeLocalQueueLoaded = true;
        if (generation != _playbackGeneration) {
          return;
        }
        await _applyPlaybackOptions();
        if (generation != _playbackGeneration) {
          return;
        }
        _startPlayback(generation);
      },
      isSourceLoad: true,
      label: 'setAudioSources',
      onTimeout: () {
        _handleSourceLoadTimeout(generation);
      },
    ).whenComplete(() => _finishSourceLoad(generation));
  }

  @override
  Future<void> replaceLocalQueue(
    List<LocalTrack> tracks,
    int preferredIndex,
  ) async {
    await _invalidateCrossfadeForExplicitAction();
    final generation = _playbackGeneration;
    final revision = ++_remoteQueueRevision;
    final desired = List<LocalTrack>.unmodifiable(tracks);
    bool isCurrent() =>
        !_disposed &&
        generation == _playbackGeneration &&
        revision == _remoteQueueRevision &&
        _activeRemoteTrack == null;
    await _enqueueQueueMutation(
      () async {
        // Queue replacement shares the same native mutation lane as remote
        // playback and stop. A request that was superseded before it reached the
        // lane must never overwrite the newer source.
        if (!isCurrent()) {
          return;
        }

        if (desired.isEmpty) {
          await _player.stop();
          if (!isCurrent()) {
            return;
          }
          await _player.clearAudioSources();
          if (!isCurrent()) {
            return;
          }
          _localQueueIds = const [];
          _localQueueTracks = const [];
          _nativeLocalQueueLoaded = false;
          _emit(
            PlayerSnapshot(
              status: PlayerStatus.stopped,
              volume: _masterVolume,
              shuffleEnabled: _shuffleEnabled,
              repeatMode: _repeatMode,
            ),
          );
          return;
        }

        final nextIds = desired
            .map((track) => track.id)
            .toList(growable: false);
        if (_sameQueue(nextIds, _localQueueIds) &&
            _player.sequence.length == desired.length) {
          _localQueueTracks = desired;
          _nativeLocalQueueLoaded = true;
          return;
        }

        final currentTrackId = _snapshot.trackId;
        final currentPosition = _player.position;
        final canUpdateIncrementally =
            _localQueueIds.isNotEmpty &&
            _player.sequence.length == _localQueueIds.length;

        if (canUpdateIncrementally) {
          final workingIds = List<String>.of(_localQueueIds);
          for (var index = 0; index < nextIds.length; index++) {
            final desiredId = nextIds[index];
            if (index < workingIds.length && workingIds[index] == desiredId) {
              continue;
            }

            final existingIndex = workingIds.indexOf(desiredId, index + 1);
            if (existingIndex >= 0) {
              await _player.moveAudioSource(existingIndex, index);
              if (!isCurrent()) {
                return;
              }
              final moved = workingIds.removeAt(existingIndex);
              workingIds.insert(index, moved);
            } else {
              await _player.insertAudioSource(
                index,
                _localAudioSource(desired[index]),
              );
              if (!isCurrent()) {
                return;
              }
              workingIds.insert(index, desiredId);
            }
          }
          while (workingIds.length > nextIds.length) {
            await _player.removeAudioSourceAt(workingIds.length - 1);
            if (!isCurrent()) {
              return;
            }
            workingIds.removeLast();
          }
        } else {
          final retainedIndex = currentTrackId == null
              ? -1
              : nextIds.indexOf(currentTrackId);
          final safeIndex = retainedIndex >= 0
              ? retainedIndex
              : preferredIndex.clamp(0, desired.length - 1).toInt();
          await _player.setAudioSources(
            desired.map(_localAudioSource).toList(growable: false),
            initialIndex: safeIndex,
            initialPosition: retainedIndex >= 0
                ? currentPosition
                : Duration.zero,
          );
          if (!isCurrent()) {
            return;
          }
        }

        if (!isCurrent()) {
          return;
        }
        _localQueueIds = nextIds;
        _localQueueTracks = desired;
        _nativeLocalQueueLoaded = true;

        final retainedIndex = currentTrackId == null
            ? -1
            : nextIds.indexOf(currentTrackId);
        if (retainedIndex >= 0) {
          // just_audio preserves the current item and decoder clock while a
          // playlist is edited incrementally, and setAudioSources above
          // already receives the retained position. A second indexed seek
          // here would restart/rebuffer the song immediately after handoff.
          final activeIndex = _logicalPrimaryIndexForSnapshot(_snapshot);
          if (activeIndex != retainedIndex) {
            await _player.seek(currentPosition, index: retainedIndex);
          }
        } else {
          final safeIndex = preferredIndex.clamp(0, desired.length - 1).toInt();
          await _player.seek(Duration.zero, index: safeIndex);
        }
        if (!isCurrent()) {
          return;
        }
        await _applyPlaybackOptions();
        if (!isCurrent()) {
          return;
        }
        if (_playWhenReady && !_player.playing) {
          _startPlayback(generation);
        } else if (!_playWhenReady && _player.playing) {
          await _player.pause();
        }
      },
      label: 'replaceLocalQueue',
      onTimeout: () {
        if (isCurrent()) {
          _remoteQueueRevision++;
        }
      },
    );
  }

  @override
  Future<void> pause() async {
    final upgradeCancellation = _cancelSourceUpgradeForAction();
    final intentRevision = ++_playIntentRevision;
    final generation = _playbackGeneration;
    _playWhenReady = false;
    _playbackExplicitlySuppressed = true;
    _crossfadePaused = true;
    _crossfadeRamp?.pause();
    final incoming = _crossfadePlayer;
    await Future.wait<void>([
      upgradeCancellation,
      _player.pause(),
      if (_crossfadeRamp != null && incoming != null) incoming.pause(),
    ]);
    if (intentRevision == _playIntentRevision &&
        generation == _playbackGeneration) {
      _emit(_snapshot.copyWith(status: PlayerStatus.paused));
    }
  }

  @override
  Future<void> resume() async {
    _playIntentRevision++;
    _playWhenReady = true;
    _playbackExplicitlySuppressed = false;
    if (!_sourceLoadPending) {
      _startPlayback(_playbackGeneration);
    }
    final incoming = _crossfadePlayer;
    final source = _preparedCrossfadeSource;
    _crossfadePaused = false;
    if (_crossfadeRamp != null && incoming != null && source != null) {
      unawaited(_playCrossfadeIncoming(incoming, _crossfadeGeneration, source));
      _crossfadeRamp?.resume();
    }
    _emit(
      _snapshot.copyWith(
        status: _sourceLoadPending
            ? PlayerStatus.loading
            : PlayerStatus.playing,
      ),
    );
  }

  @override
  Future<void> togglePlayPause() {
    return _playWhenReady ? pause() : resume();
  }

  @override
  Future<void> stop() async {
    _playIntentRevision++;
    _playWhenReady = false;
    _playbackExplicitlySuppressed = true;
    _sourceLoadGeneration = null;
    final generation = ++_playbackGeneration;
    _activeRemoteTrack = null;
    _remoteQueueRevision++;
    _cancelActiveQueueOperation();
    await _invalidateCrossfadeForExplicitAction();
    await _enqueueQueueMutation(() async {
      if (generation != _playbackGeneration) {
        return;
      }
      _remoteQueueSources = const [];
      _remoteHasSingleLogicalItem = false;
      _localQueueTracks = const [];
      _nativeLocalQueueLoaded = false;
      await _player.stop();
      if (generation == _playbackGeneration) {
        // An already-dispatched incremental playlist command may finish after
        // stop on some backends. Forget the optimistic queue identity so the
        // next local request performs a full, authoritative replacement.
        _localQueueIds = const [];
        _emit(_snapshot.copyWith(status: PlayerStatus.stopped));
      }
    }, label: 'stop');
  }

  @override
  Future<void> seek(Duration position) {
    final upgradeCancellation = _cancelSourceUpgradeForAction();
    final generation = _playbackGeneration;
    final revision = ++_seekRevision;
    final target = position < Duration.zero ? Duration.zero : position;
    final logicalIndex = _logicalPrimaryIndexForSnapshot(_snapshot);
    final operation = _seekTail.then((_) async {
      await upgradeCancellation;
      return _performSeek(
        target,
        generation: generation,
        revision: revision,
        logicalIndex: logicalIndex,
      );
    });
    _seekTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> _performSeek(
    Duration target, {
    required int generation,
    required int revision,
    required int? logicalIndex,
  }) async {
    if (_disposed ||
        generation != _playbackGeneration ||
        revision != _seekRevision) {
      return;
    }
    await _invalidateCrossfadeForExplicitAction();
    if (_disposed ||
        generation != _playbackGeneration ||
        revision != _seekRevision) {
      return;
    }
    final index = logicalIndex != null && logicalIndex < _player.sequence.length
        ? logicalIndex
        : null;
    if (index == null) {
      await _player.seek(target);
    } else {
      await _player.seek(target, index: index);
    }
    if (!_disposed &&
        generation == _playbackGeneration &&
        revision == _seekRevision) {
      // Publish the committed target before the controller stages a new
      // standby. Otherwise a stale near-end snapshot can immediately restart
      // the crossfade that this seek just cancelled.
      _emit(_snapshot.copyWith(position: target));
    }
  }

  int? _logicalPrimaryIndexForSnapshot(PlayerSnapshot snapshot) {
    final sequence = _player.sequence;
    for (var index = 0; index < sequence.length; index++) {
      final tag = sequence[index].tag;
      if (tag is MediaItem &&
          _isSameLogicalMediaItem(
            snapshot: snapshot,
            tag: tag,
            queueEntryId: tag.extras?['queueEntryId']?.toString(),
          )) {
        return index;
      }
    }
    return null;
  }

  @override
  Future<void> setVolume(double volume) async {
    final upgradeCancellation = _cancelSourceUpgradeForAction();
    final normalized = volume.clamp(0, 1).toDouble();
    _masterVolume = normalized;
    _emit(_snapshot.copyWith(volume: normalized));
    await upgradeCancellation;
    final outgoing = _player;
    final ramp = _crossfadeRamp;
    final incoming = _crossfadePlayer;
    if (ramp != null && incoming != null) {
      await _writeCrossfadeVolumes(
        outgoing: outgoing,
        incoming: incoming,
        outgoingVolume: _crossfadePrimaryGain * normalized,
        incomingVolume: _crossfadeIncomingGain * normalized,
      );
      return;
    }
    await _writePrimaryCrossfadeVolume(normalized);
  }

  @override
  Future<void> setShuffleEnabled(bool enabled) async {
    _shuffleEnabled = enabled;
    _emit(_snapshot.copyWith(shuffleEnabled: enabled));
    await _applyPlaybackOptionsAcrossDecks();
  }

  @override
  Future<void> setRepeatMode(PlaybackRepeatMode mode) async {
    _repeatMode = mode;
    _emit(_snapshot.copyWith(repeatMode: mode));
    await _applyPlaybackOptionsAcrossDecks();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _playIntentRevision++;
    _playWhenReady = false;
    _playbackExplicitlySuppressed = true;
    _sourceLoadGeneration = null;
    WidgetsBinding.instance.removeObserver(this);
    _playbackGeneration++;
    _remoteQueueRevision++;
    _crossfadeGeneration++;
    _standbyRetirementGeneration++;
    _crossfadeRamp?.cancel();
    _crossfadeRamp = null;
    await _awaitCrossfadeShutdownBarrier();
    _cancelActiveQueueOperation();
    final incoming = _crossfadePlayer;
    _crossfadePlayer = null;
    _uncertainSkipSilencePlayers.clear();
    _timedOutSkipSilenceWriteTokens.clear();
    _crossfadePlayLeases.clear();
    final equalizerDecks = List.of(_equalizerDecks.values);
    _equalizerDecks.clear();
    await Future.wait(equalizerDecks.map((deck) => deck.cancelSubscriptions()));
    await _crossfadeErrorSubscription?.cancel();
    _crossfadeErrorSubscription = null;
    await _detachPrimaryPlayer();
    final retirements = List<Future<void>>.of(_crossfadeRetirements);
    try {
      await Future.wait<void>([
        _runStandaloneWithDeadline(_player.dispose, label: 'dispose'),
        if (incoming != null && !identical(incoming, _player))
          _runStandaloneWithDeadline(incoming.dispose, label: 'disposeStandby'),
        ...retirements,
      ]);
    } on TimeoutException {
      // A native load can wedge during teardown on a broken media stack. The
      // Dart service still has to release its streams and let shutdown finish.
    } finally {
      await _snapshotController.close();
    }
  }

  AudioSource _localAudioSource(LocalTrack track) {
    final source = Uri.tryParse(track.filePath.trim());
    if (source != null &&
        (source.scheme == 'content' ||
            source.scheme == 'file' ||
            source.scheme == 'ipod-library')) {
      return AudioSource.uri(source, tag: _localMediaItem(track));
    }
    return AudioSource.file(track.filePath, tag: _localMediaItem(track));
  }

  AudioSource _remoteAudioSource(RemotePlaybackSource source) {
    return AudioSource.uri(
      _remoteSourceUri(source),
      headers: source.httpHeaders,
      tag: _remoteMediaItem(source),
    );
  }

  Uri _remoteSourceUri(RemotePlaybackSource playbackSource) {
    final source = playbackSource.uri;
    final track = playbackSource.track;
    if (source.scheme == 'file' || source.scheme == 'content') {
      return source;
    }
    if (source.fragment.isNotEmpty || _hasKnownAudioExtension(source.path)) {
      return source;
    }

    final extension = _remoteExtension(track);
    return extension == null ? source : source.replace(fragment: '.$extension');
  }

  String? _remoteExtension(TrackInfo track) {
    final direct = track.streamExtension?.trim().toLowerCase();
    if (direct != null && direct.isNotEmpty) {
      return direct.replaceFirst('.', '');
    }

    final mime = track.streamMimeType?.split(';').first.trim().toLowerCase();
    return switch (mime) {
      'audio/mp4' => 'm4a',
      'audio/aac' => 'aac',
      'audio/mpeg' => 'mp3',
      'audio/webm' => 'webm',
      'audio/ogg' => 'ogg',
      'audio/opus' => 'opus',
      'audio/flac' || 'audio/x-flac' => 'flac',
      'audio/3gpp' || 'video/3gpp' => '3gp',
      'application/vnd.apple.mpegurl' ||
      'application/x-mpegurl' ||
      'audio/mpegurl' => 'm3u8',
      'audio/wav' || 'audio/x-wav' => 'wav',
      _ => null,
    };
  }

  bool _hasKnownAudioExtension(String path) {
    return RegExp(
      r'\.(?:m4a|mp4|aac|mp3|webm|weba|ogg|oga|opus|wav|flac|mka|3gp|m3u8)$',
      caseSensitive: false,
    ).hasMatch(path);
  }

  MediaItem _remoteMediaItem(RemotePlaybackSource source) {
    final track = source.track;
    final artworkSource = track.thumbnailUrl?.trim();
    return MediaItem(
      id: track.id.isEmpty ? track.url : track.id,
      album: track.album ?? 'BStream Music',
      title: track.title,
      artist: track.artist,
      artUri: _notificationArtUri(artworkSource),
      duration: track.duration,
      extras: {
        'sourceUrl': track.url,
        'isRemote': true,
        'queueEntryId': source.queueEntryId,
        if (artworkSource != null && artworkSource.isNotEmpty)
          'displayArtwork': artworkSource,
      },
    );
  }

  MediaItem _localMediaItem(LocalTrack track) {
    final artworkSource = (track.thumbnailPath ?? track.thumbnailUrl)?.trim();
    return MediaItem(
      id: track.id,
      album: track.album ?? 'BStream Music',
      title: track.title,
      artist: track.artist,
      artUri: _notificationArtUri(artworkSource),
      duration: track.duration,
      extras: {
        'sourceUrl': track.sourceUrl,
        'isRemote': false,
        'isExternal': track.isExternal,
        if (artworkSource != null && artworkSource.isNotEmpty)
          'displayArtwork': artworkSource,
      },
    );
  }

  Uri? _notificationArtUri(String? source) {
    return _notificationArtworkService.uriFor(source) ?? _artUri(source);
  }

  Uri? _artUri(String? source) {
    final normalized = source?.trim();
    if (normalized == null || normalized.isEmpty) {
      return null;
    }
    final canonical = canonicalYouTubeThumbnailSource(normalized) ?? normalized;
    // If the loopback artwork transformer is still starting (or is
    // unavailable on a restricted device), hand the native session the same
    // sharp Google CDN rendition used by the player instead of a card-sized
    // thumbnail.
    final stable = highResolutionGoogleArtworkSource(canonical) ?? canonical;
    if (stable.startsWith('http://') || stable.startsWith('https://')) {
      return Uri.tryParse(stable);
    }
    if (stable.startsWith('file://')) {
      return Uri.tryParse(stable);
    }
    final file = File(stable);
    return file.existsSync() ? file.uri : null;
  }

  Future<void> _applyPlaybackOptions() async {
    await _applyPlaybackOptionsTo(
      _player,
      hasRemoteQueue: _remoteQueueSources.isNotEmpty,
      remoteHasSingleLogicalItem: _remoteHasSingleLogicalItem,
    );
  }

  Future<void> _applyPlaybackOptionsAcrossDecks() async {
    final active = _player;
    final standby = _crossfadePlayer;
    final plan = _preparedCrossfadePlan;
    await Future.wait<void>([
      _applyPlaybackOptionsTo(
        active,
        hasRemoteQueue: _remoteQueueSources.isNotEmpty,
        remoteHasSingleLogicalItem: _remoteHasSingleLogicalItem,
      ),
      if (standby != null && plan != null)
        _applyPlaybackOptionsTo(
          standby,
          hasRemoteQueue: plan.remoteSources.isNotEmpty,
          remoteHasSingleLogicalItem: plan.remoteHasSingleLogicalItem,
        ),
    ]);
    // A promotion cannot escape both synchronously captured deck references.
    // This fallback also covers an explicit load that replaced them while the
    // native option writes were in flight.
    final current = _player;
    if (!identical(current, active) && !identical(current, standby)) {
      await _applyPlaybackOptions();
    }
  }

  Future<void> _applyPlaybackOptionsTo(
    AudioPlayer player, {
    required bool hasRemoteQueue,
    required bool remoteHasSingleLogicalItem,
  }) async {
    await player.setShuffleModeEnabled(
      hasRemoteQueue ? false : _shuffleEnabled,
    );
    await player.setLoopMode(
      hasRemoteQueue
          ? (_repeatMode == PlaybackRepeatMode.one ||
                    (_repeatMode == PlaybackRepeatMode.all &&
                        remoteHasSingleLogicalItem)
                ? LoopMode.one
                : LoopMode.off)
          : _loopMode,
    );
  }

  void _startPlayback(int generation) {
    if (_disposed || generation != _playbackGeneration || !_playWhenReady) {
      return;
    }
    // just_audio's play Future completes when playback is paused, stopped, or
    // reaches the end. Awaiting it would keep playRemote/playLocal pending for
    // the entire song and could overwrite a later completed state. Playback
    // state and failures remain authoritative through the subscriptions above.
    unawaited(_playAndReportFailure(generation, _playIntentRevision));
  }

  Future<void> _playAndReportFailure(int generation, int intentRevision) async {
    try {
      if (_supportsEqualizer) {
        await _scheduleEqualizerApply();
      }
      if (_disposed ||
          generation != _playbackGeneration ||
          intentRevision != _playIntentRevision ||
          !_playWhenReady) {
        return;
      }
      await _player.play();
    } catch (error, stackTrace) {
      await _reportPlaybackFailure(
        error,
        generation,
        _activeRemoteTrack,
        isStillCurrent: () =>
            intentRevision == _playIntentRevision && _playWhenReady,
      );
      developer.log(
        'play request failed',
        name: 'BStreamPlayback',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _reportPlaybackFailure(
    Object error,
    int generation,
    TrackInfo? track, {
    bool Function()? isStillCurrent,
  }) async {
    bool stillOwnsReport() {
      try {
        return isStillCurrent?.call() ?? true;
      } catch (_) {
        return false;
      }
    }

    if (generation != _playbackGeneration ||
        _reportedFailureGeneration == generation ||
        !stillOwnsReport()) {
      return;
    }
    final token = Object();
    _reportedFailureGeneration = generation;
    _reportedFailureToken = token;

    final message = await _diagnosticMessage(error, generation, track);
    if (generation != _playbackGeneration ||
        !stillOwnsReport() ||
        !identical(_reportedFailureToken, token)) {
      if (identical(_reportedFailureToken, token)) {
        _reportedFailureGeneration = null;
        _reportedFailureToken = null;
      }
      return;
    }
    developer.log(
      'playback failed: $message',
      name: 'BStreamPlayback',
      error: error,
    );
    _emit(
      _snapshot.copyWith(status: PlayerStatus.failed, errorMessage: message),
    );
  }

  TrackInfo? _remoteTrackForError(
    PlayerException error,
    List<Object?> sequenceTags,
  ) {
    final index = error.index;
    if (index == null || index < 0 || index >= sequenceTags.length) {
      return null;
    }
    final tag = sequenceTags[index];
    if (tag is! MediaItem || tag.extras?['isRemote'] != true) {
      return null;
    }
    final queueEntryId = tag.extras?['queueEntryId']?.toString();
    final sourceUrl = tag.extras?['sourceUrl']?.toString();
    for (final source in _remoteQueueSources) {
      if ((queueEntryId != null && source.queueEntryId == queueEntryId) ||
          (sourceUrl != null && source.track.url == sourceUrl)) {
        return source.track;
      }
    }
    return null;
  }

  Future<String> _diagnosticMessage(
    Object error,
    int generation,
    TrackInfo? track,
  ) {
    final cachedGeneration = _diagnosticGeneration;
    final cachedFuture = _diagnosticFuture;
    if (cachedGeneration == generation && cachedFuture != null) {
      return cachedFuture;
    }

    final baseMessage = _playerErrorMessage(error);
    final future = _buildDiagnosticMessage(baseMessage, track);
    _diagnosticGeneration = generation;
    _diagnosticFuture = future;
    return future;
  }

  Future<String> _buildDiagnosticMessage(
    String baseMessage,
    TrackInfo? track,
  ) async {
    if (!_needsHttpDiagnostic(baseMessage) || track == null) {
      return baseMessage;
    }

    final injectedProbe = _remoteDiagnosticProbe;
    final detail = await (injectedProbe == null
        ? _probeRemoteSource(track)
        : injectedProbe(track));
    return detail == null ? baseMessage : '$baseMessage: $detail';
  }

  bool _needsHttpDiagnostic(String message) {
    final normalized = message.trim().toLowerCase();
    return normalized.isEmpty || normalized.contains('source error');
  }

  Future<String?> _probeRemoteSource(TrackInfo track) async {
    final source = track.streamUrl?.trim();
    final uri = source == null ? null : Uri.tryParse(source);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..idleTimeout = const Duration(seconds: 4);
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 6));
      request.followRedirects = true;
      request.maxRedirects = 3;
      track.httpHeaders?.forEach((key, value) {
        final normalized = key.toLowerCase();
        if (normalized == 'host' ||
            normalized == 'content-length' ||
            normalized == 'range') {
          return;
        }
        request.headers.set(key, value);
      });
      final response = await request.close().timeout(
        const Duration(seconds: 6),
      );
      final status = response.statusCode;
      final reason = response.reasonPhrase.trim();
      final statusText = reason.isEmpty
          ? 'HTTP $status'
          : 'HTTP $status ($reason)';

      // Read only the first response chunk. This is enough to recognize the
      // container while never downloading or retaining the audio stream.
      final firstChunk = await response.first;
      final signature = _mediaSignature(firstChunk);
      final signatureText = signature == null ? '' : '; detected $signature';

      if (status >= 400) {
        return statusText;
      }

      final contentType = response.headers.contentType?.mimeType;
      final typeText = contentType == null ? '' : '; content-type $contentType';
      final decoderName = Platform.isIOS ? 'AVPlayer' : 'ExoPlayer';
      return '$statusText$typeText$signatureText; '
          '$decoderName no pudo decodificar la respuesta';
    } on TimeoutException {
      return 'HTTP timeout';
    } on SocketException {
      return 'error de red';
    } on HttpException {
      return 'error HTTP';
    } catch (_) {
      return 'falló al verificar la URL';
    } finally {
      client.close(force: true);
    }
  }

  String? _mediaSignature(List<int> bytes) {
    if (bytes.length >= 8 &&
        String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp') {
      return 'MP4';
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x1a &&
        bytes[1] == 0x45 &&
        bytes[2] == 0xdf &&
        bytes[3] == 0xa3) {
      return 'WebM';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0x49 &&
        bytes[1] == 0x44 &&
        bytes[2] == 0x33) {
      return 'MP3';
    }
    if (bytes.isNotEmpty && bytes.first == 0x3c) {
      return 'HTML';
    }
    return null;
  }

  String _playerErrorMessage(Object error) {
    if (error is PlayerException) {
      final message = error.message?.trim();
      if (message != null && message.isNotEmpty) {
        return message;
      }
      final playerName = Platform.isIOS ? 'AVPlayer' : 'ExoPlayer';
      return '$playerName error code ${error.code}';
    }
    final message = error.toString().trim();
    return message.isEmpty ? 'Error desconocido de reproducción.' : message;
  }

  LoopMode get _loopMode {
    return switch (_repeatMode) {
      PlaybackRepeatMode.one => LoopMode.one,
      PlaybackRepeatMode.all => LoopMode.all,
      PlaybackRepeatMode.off => LoopMode.off,
    };
  }

  void _emit(PlayerSnapshot snapshot) {
    if (_disposed) {
      return;
    }
    snapshot = snapshot.copyWith(
      playWhenReady: _playWhenReady,
      isBuffering:
          _player.processingState == ProcessingState.buffering ||
          _player.processingState == ProcessingState.loading,
      nativeRepeatCount: _nativeRepeatCount,
    );
    _snapshot = snapshot;
    if (!_snapshotController.isClosed) {
      _snapshotController.add(snapshot);
    }
  }

  bool _sameQueue(List<String> left, List<String> right) {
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
}

Duration? _usableDuration(Duration? duration) {
  return duration != null && duration > Duration.zero ? duration : null;
}

bool _isSameLogicalMediaItem({
  required PlayerSnapshot snapshot,
  required MediaItem tag,
  required String? queueEntryId,
}) {
  final snapshotQueueEntryId = snapshot.queueEntryId?.trim();
  final normalizedQueueEntryId = queueEntryId?.trim();
  if (snapshotQueueEntryId != null && snapshotQueueEntryId.isNotEmpty) {
    return normalizedQueueEntryId != null &&
        normalizedQueueEntryId.isNotEmpty &&
        snapshotQueueEntryId == normalizedQueueEntryId;
  }

  final snapshotSourceUrl = snapshot.sourceUrl?.trim();
  final sourceUrl = tag.extras?['sourceUrl']?.toString().trim();
  if (snapshotSourceUrl != null && snapshotSourceUrl.isNotEmpty) {
    return sourceUrl != null &&
        sourceUrl.isNotEmpty &&
        snapshotSourceUrl == sourceUrl;
  }

  final snapshotTrackId = snapshot.trackId?.trim();
  final sourceTrackId = tag.id.trim();
  return snapshotTrackId != null &&
      snapshotTrackId.isNotEmpty &&
      sourceTrackId.isNotEmpty &&
      snapshotTrackId == sourceTrackId;
}

/// Returns whether a just_audio failure still belongs to the source represented
/// by [snapshot]. Errors for a removed or preloaded queue item must not fail the
/// current song.
bool justAudioErrorBelongsToSnapshot(
  PlayerException error, {
  required List<Object?> sequenceTags,
  required int? currentIndex,
  required PlayerSnapshot snapshot,
}) {
  final errorIndex = error.index;
  if (errorIndex == null) {
    // There is no source identity to distinguish a current failure from a
    // delayed event emitted by a replaced native source. Never relabel it as
    // the current song. Current load and play failures remain observable from
    // their generation-bound setAudioSources/play Futures.
    return false;
  }
  if (errorIndex < 0 || errorIndex >= sequenceTags.length) {
    return false;
  }

  final tag = sequenceTags[errorIndex];
  if (tag is! MediaItem) {
    return currentIndex == errorIndex;
  }

  final snapshotQueueEntryId = snapshot.queueEntryId?.trim();
  final sourceQueueEntryId = tag.extras?['queueEntryId']?.toString().trim();
  if (snapshotQueueEntryId != null &&
      snapshotQueueEntryId.isNotEmpty &&
      sourceQueueEntryId != null &&
      sourceQueueEntryId.isNotEmpty) {
    return snapshotQueueEntryId == sourceQueueEntryId;
  }

  final snapshotSourceUrl = snapshot.sourceUrl?.trim();
  final sourceUrl = tag.extras?['sourceUrl']?.toString().trim();
  if (snapshotSourceUrl != null &&
      snapshotSourceUrl.isNotEmpty &&
      sourceUrl != null &&
      sourceUrl.isNotEmpty) {
    return snapshotSourceUrl == sourceUrl;
  }

  final snapshotTrackId = snapshot.trackId?.trim();
  final sourceTrackId = tag.id.trim();
  if (snapshotTrackId != null &&
      snapshotTrackId.isNotEmpty &&
      sourceTrackId.isNotEmpty) {
    return snapshotTrackId == sourceTrackId;
  }
  return currentIndex == errorIndex;
}

class _JustAudioCrossfadeLoadPlan {
  const _JustAudioCrossfadeLoadPlan({
    required this.audioSources,
    required this.initialIndex,
    required this.localTracks,
    required this.remoteSources,
    required this.remoteHasSingleLogicalItem,
    required this.nativeLocalQueueLoaded,
    required this.shuffleOrder,
  });

  final List<AudioSource> audioSources;
  final int initialIndex;
  final List<LocalTrack> localTracks;
  final List<RemotePlaybackSource> remoteSources;
  final bool remoteHasSingleLogicalItem;
  final bool nativeLocalQueueLoaded;
  final ShuffleOrder? shuffleOrder;
}

class _FixedShuffleOrder extends ShuffleOrder {
  _FixedShuffleOrder(List<int> indices) : _template = List<int>.of(indices);

  final List<int> _template;

  @override
  final List<int> indices = [];

  @override
  void shuffle({int? initialIndex}) {
    // The active deck already chose this order. Keeping it byte-for-byte
    // stable ensures promotion continues after the prepared successor instead
    // of generating a second random plan or returning to an earlier item.
  }

  @override
  void insert(int index, int count) {
    if (indices.isEmpty && index == 0 && count == _template.length) {
      indices.addAll(_template);
      return;
    }
    for (var position = 0; position < indices.length; position++) {
      if (indices[position] >= index) {
        indices[position] += count;
      }
    }
    indices.addAll(List<int>.generate(count, (offset) => index + offset));
  }

  @override
  void removeRange(int start, int end) {
    final count = end - start;
    indices.removeWhere((index) => index >= start && index < end);
    for (var position = 0; position < indices.length; position++) {
      if (indices[position] >= end) {
        indices[position] -= count;
      }
    }
  }

  @override
  void clear() => indices.clear();
}

class _BStreamEqualizerDeck {
  _BStreamEqualizerDeck(this.effect);
  final BStreamEqualizer effect;
  bool unavailable = false;
  bool? skipSilenceSupported;
  EqualizerSettings? applied;
  StreamSubscription<BStreamEqualizerStatus>? statusSubscription;
  Future<void> cancelSubscriptions() async {
    await statusSubscription?.cancel();
  }
}

class _JustAudioOperationLease {
  _JustAudioOperationLease({required this.isSourceLoad});

  final bool isSourceLoad;
  final Completer<void> _cancellation = Completer<void>();
  bool _isCancelled = false;

  Future<void> get cancelled => _cancellation.future;
  bool get isCancelled => _isCancelled;

  void cancel() {
    if (!_cancellation.isCompleted) {
      _isCancelled = true;
      _cancellation.complete();
    }
  }
}

/// Keeps Flutter player surfaces on the original artwork while mobile system
/// controls use a square derivative in [MediaItem.artUri]. Old queue items
/// without the extra retain the legacy fallback.
String? displayArtworkSourceForMediaItem(MediaItem item) {
  final displaySource = item.extras?['displayArtwork']?.toString().trim();
  if (displaySource != null && displaySource.isNotEmpty) {
    return displaySource;
  }
  return item.artUri?.toString();
}
