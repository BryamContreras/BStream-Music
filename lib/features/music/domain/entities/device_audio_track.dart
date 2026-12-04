import '../../../../core/utils/duration_formatter.dart';
import 'local_track.dart';

/// A playable audio file discovered on the device, outside BStream's library.
///
/// Device tracks are intentionally not database entities. They are converted
/// to transient [LocalTrack] values only at the playback boundary.
class DeviceAudioTrack {
  const DeviceAudioTrack({
    required this.id,
    required this.uri,
    required this.title,
    required this.folderId,
    required this.folderName,
    this.artist,
    this.album,
    this.albumBrowseId,
    this.releaseYear,
    this.genre,
    this.duration,
    this.displayName,
    this.mimeType,
    this.relativePath,
    this.absolutePath,
    this.artworkSource,
  });

  final String id;
  final String uri;
  final String title;
  final String folderId;
  final String folderName;
  final String? artist;
  final String? album;
  final String? albumBrowseId;
  final int? releaseYear;
  final String? genre;
  final Duration? duration;
  final String? displayName;
  final String? mimeType;
  final String? relativePath;
  final String? absolutePath;

  /// Lazy reference to artwork embedded in the audio metadata.
  ///
  /// The reference itself is cheap to create. Its bytes are requested from
  /// the platform only when an image widget needs to paint this track.
  final String? artworkSource;

  LocalTrack toTransientLocalTrack({
    required String unknownArtist,
    DateTime? addedAt,
  }) {
    final normalizedArtist = artist?.trim();
    final resolvedArtist = normalizedArtist == null || normalizedArtist.isEmpty
        ? unknownArtist
        : normalizedArtist;
    return LocalTrack(
      id: id,
      title: title,
      artist: resolvedArtist,
      filePath: uri,
      addedAt: addedAt ?? DateTime.now(),
      duration: duration,
      album: album,
      albumBrowseId: albumBrowseId,
      releaseYear: releaseYear,
      genre: genre,
      thumbnailUrl: artworkSource,
      artists: normalizedArtist == null || normalizedArtist.isEmpty
          ? const <String>[]
          : <String>[normalizedArtist],
      isExternal: true,
      isDeviceLibraryTrack: true,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is DeviceAudioTrack &&
            id == other.id &&
            uri == other.uri &&
            title == other.title &&
            artist == other.artist &&
            album == other.album &&
            albumBrowseId == other.albumBrowseId &&
            releaseYear == other.releaseYear &&
            genre == other.genre &&
            duration == other.duration &&
            folderId == other.folderId &&
            folderName == other.folderName &&
            relativePath == other.relativePath &&
            absolutePath == other.absolutePath &&
            artworkSource == other.artworkSource;
  }

  @override
  int get hashCode => Object.hash(
    id,
    uri,
    title,
    artist,
    album,
    albumBrowseId,
    releaseYear,
    genre,
    duration,
    folderId,
    folderName,
    relativePath,
    absolutePath,
    artworkSource,
  );
}

class DeviceAudioFolder {
  const DeviceAudioFolder({
    required this.id,
    required this.name,
    required this.tracks,
  }) : _durationSummary = null;

  DeviceAudioFolder.withSummary({
    required this.id,
    required this.name,
    required this.tracks,
  }) : _durationSummary = (
         value: sumKnownDurations(tracks.map((track) => track.duration)),
       );

  final String id;
  final String name;
  final List<DeviceAudioTrack> tracks;
  final ({Duration? value})? _durationSummary;

  int get songCount => tracks.length;

  Duration? get totalDuration {
    final summary = _durationSummary;
    return summary == null
        ? sumKnownDurations(tracks.map((track) => track.duration))
        : summary.value;
  }

  Duration get knownDuration => totalDuration ?? Duration.zero;
}
