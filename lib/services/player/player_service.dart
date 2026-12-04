import '../../features/music/domain/entities/local_track.dart';
import '../../features/music/domain/entities/track_info.dart';

enum PlayerStatus { idle, loading, playing, paused, completed, stopped, failed }

enum PlaybackRepeatMode { off, all, one }

const _unsetPlayerSnapshotValue = Object();

class PlayerSnapshot {
  const PlayerSnapshot({
    required this.status,
    this.playWhenReady,
    this.isBuffering = false,
    this.nativeRepeatCount,
    this.title,
    this.artist,
    this.album,
    this.trackId,
    this.queueEntryId,
    this.sourceUrl,
    this.thumbnailUrl,
    this.position = Duration.zero,
    this.duration,
    this.volume = 1,
    this.errorMessage,
    this.isRemote = false,
    this.isExternal = false,
    this.shuffleEnabled = false,
    this.repeatMode = PlaybackRepeatMode.off,
  });

  final PlayerStatus status;

  /// Playback intent is independent of whether a source is currently audible.
  /// A bounded automatic load/recovery can still be playing from the system
  /// media session's perspective. Null keeps legacy backends compatible.
  final bool? playWhenReady;

  /// Playback intent may remain active while the decoder waits for audio.
  final bool isBuffering;

  /// Changes when the native player loops its current item without a
  /// completed status or a change of queue entry.
  final int? nativeRepeatCount;

  bool get wantsToPlay => playWhenReady ?? status == PlayerStatus.playing;
  final String? title;
  final String? artist;
  final String? album;
  final String? trackId;
  final String? queueEntryId;
  final String? sourceUrl;
  final String? thumbnailUrl;
  final Duration position;
  final Duration? duration;
  final double volume;
  final String? errorMessage;
  final bool isRemote;
  final bool isExternal;
  final bool shuffleEnabled;
  final PlaybackRepeatMode repeatMode;

  PlayerSnapshot copyWith({
    PlayerStatus? status,
    Object? playWhenReady = _unsetPlayerSnapshotValue,
    bool? isBuffering,
    int? nativeRepeatCount,
    Object? title = _unsetPlayerSnapshotValue,
    Object? artist = _unsetPlayerSnapshotValue,
    Object? album = _unsetPlayerSnapshotValue,
    Object? trackId = _unsetPlayerSnapshotValue,
    Object? queueEntryId = _unsetPlayerSnapshotValue,
    Object? sourceUrl = _unsetPlayerSnapshotValue,
    Object? thumbnailUrl = _unsetPlayerSnapshotValue,
    Duration? position,
    Object? duration = _unsetPlayerSnapshotValue,
    double? volume,
    Object? errorMessage = _unsetPlayerSnapshotValue,
    bool? isRemote,
    bool? isExternal,
    bool? shuffleEnabled,
    PlaybackRepeatMode? repeatMode,
  }) {
    return PlayerSnapshot(
      status: status ?? this.status,
      isBuffering: isBuffering ?? this.isBuffering,
      nativeRepeatCount: nativeRepeatCount ?? this.nativeRepeatCount,
      playWhenReady: identical(playWhenReady, _unsetPlayerSnapshotValue)
          ? this.playWhenReady
          : playWhenReady as bool?,
      title: identical(title, _unsetPlayerSnapshotValue)
          ? this.title
          : title as String?,
      artist: identical(artist, _unsetPlayerSnapshotValue)
          ? this.artist
          : artist as String?,
      album: identical(album, _unsetPlayerSnapshotValue)
          ? this.album
          : album as String?,
      trackId: identical(trackId, _unsetPlayerSnapshotValue)
          ? this.trackId
          : trackId as String?,
      queueEntryId: identical(queueEntryId, _unsetPlayerSnapshotValue)
          ? this.queueEntryId
          : queueEntryId as String?,
      sourceUrl: identical(sourceUrl, _unsetPlayerSnapshotValue)
          ? this.sourceUrl
          : sourceUrl as String?,
      thumbnailUrl: identical(thumbnailUrl, _unsetPlayerSnapshotValue)
          ? this.thumbnailUrl
          : thumbnailUrl as String?,
      position: position ?? this.position,
      duration: identical(duration, _unsetPlayerSnapshotValue)
          ? this.duration
          : duration as Duration?,
      volume: volume ?? this.volume,
      errorMessage: identical(errorMessage, _unsetPlayerSnapshotValue)
          ? this.errorMessage
          : errorMessage as String?,
      isRemote: isRemote ?? this.isRemote,
      isExternal: isExternal ?? this.isExternal,
      shuffleEnabled: shuffleEnabled ?? this.shuffleEnabled,
      repeatMode: repeatMode ?? this.repeatMode,
    );
  }
}

class RemotePlaybackSource {
  const RemotePlaybackSource({
    required this.track,
    required this.uri,
    required this.queueEntryId,
    this.httpHeaders,
    this.isOnlyLogicalQueueItem = false,
  });

  final TrackInfo track;
  final Uri uri;
  final String queueEntryId;
  final Map<String, String>? httpHeaders;
  final bool isOnlyLogicalQueueItem;

  String get sourceKey => '$queueEntryId\u0000$uri';
}

sealed class CrossfadePlaybackSource {
  const CrossfadePlaybackSource();

  String get logicalKey;
}

final class LocalCrossfadePlaybackSource extends CrossfadePlaybackSource {
  const LocalCrossfadePlaybackSource(this.track);

  final LocalTrack track;

  @override
  String get logicalKey => 'local:${track.id}\u0000${track.filePath}';
}

final class RemoteCrossfadePlaybackSource extends CrossfadePlaybackSource {
  const RemoteCrossfadePlaybackSource(this.source);

  final RemotePlaybackSource source;

  @override
  String get logicalKey => 'remote:${source.queueEntryId}';
}

/// Optional dual-deck capability. The regular [PlayerService] remains the only
/// logical player observed by the UI, queue and system media session.
abstract interface class CrossfadeCapablePlayer {
  bool get crossfadeEnabled;

  Future<void> configureCrossfade({
    required bool enabled,
    required Duration duration,
  });

  /// Prepares the exact logical successor selected by the controller. Passing
  /// null invalidates any preparation without changing current playback.
  Future<void> prepareCrossfade(CrossfadePlaybackSource? source);
}

/// Optional native capability that shortens decoded silent audio without
/// seeking or replacing the current source.
///
/// Implementations with two physical playback decks must keep both decks on
/// the same value so a crossfade promotion cannot change this setting.
abstract interface class SkipSilenceCapablePlayer {
  bool get supportsSkipSilence;
  bool get skipSilenceEnabled;

  Future<void> configureSkipSilence({required bool enabled});
}

/// Optional capability implemented by Android's native player. It keeps
/// prepared remote sources inside ExoPlayer so track boundaries do not depend
/// on a Dart completion callback.
abstract interface class NativeRemoteQueuePlayer {
  Future<void> playRemoteSource(
    RemotePlaybackSource source, {
    Duration initialPosition = Duration.zero,
  });

  /// Reconciles only the sources after the currently playing remote item.
  /// Previously played sources remain available for native Previous controls.
  Future<void> updateRemoteQueue(
    List<RemotePlaybackSource> upcoming, {
    bool finalize = true,
  });
}

/// Optional same-recording upgrade. Preparation happens on a muted second
/// deck while the current source remains audible. A failed or stale upgrade
/// leaves that source and its logical queue item untouched.
abstract interface class AudioSourceUpgradePlayer {
  Future<bool> upgradeRemoteSource(
    RemotePlaybackSource source, {
    bool Function()? shouldContinue,
  });
}

abstract class PlayerService {
  Stream<PlayerSnapshot> get snapshotStream;
  PlayerSnapshot get currentSnapshot;

  /// Whether this backend can update an already loaded local playlist without
  /// reopening the current track.
  bool get supportsLocalQueueReplacement;

  /// Opens the selected recording at [initialPosition] before it becomes
  /// audible. This is a one-time starting position, not a persistent clip.
  Future<void> playRemote(
    TrackInfo track, {
    Duration initialPosition = Duration.zero,
  });
  Future<void> playLocal(
    LocalTrack track, {
    Duration initialPosition = Duration.zero,
  });
  Future<void> playLocalQueue(
    List<LocalTrack> tracks,
    int initialIndex, {
    Duration initialPosition = Duration.zero,
  });

  /// Replaces the loaded local queue while retaining the current item when it
  /// is still present. [preferredIndex] is used if that item was removed.
  Future<void> replaceLocalQueue(List<LocalTrack> tracks, int preferredIndex);
  Future<void> pause();
  Future<void> resume();
  Future<void> togglePlayPause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setVolume(double volume);
  Future<void> setShuffleEnabled(bool enabled);
  Future<void> setRepeatMode(PlaybackRepeatMode mode);
  Future<void> dispose();
}
