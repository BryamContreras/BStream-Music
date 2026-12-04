import '../../../../services/audio_sources/audio_format_details.dart';
import 'track_info.dart';

class LocalTrack {
  const LocalTrack({
    required this.id,
    required this.title,
    required this.artist,
    required this.filePath,
    required this.addedAt,
    this.sourceUrl,
    this.thumbnailUrl,
    this.catalogThumbnailUrl,
    this.thumbnailPath,
    this.duration,
    this.album,
    this.albumBrowseId,
    this.releaseYear,
    this.genre,
    this.artists = const [],
    this.artistBrowseIds = const [],
    this.metadataSource = TrackMetadataSource.youtube,
    this.sourceId,
    this.lastPlayedAt,
    this.lastPlayedPlaylistId,
    this.isExternal = false,
    this.isDeviceLibraryTrack = false,
    this.audioFormat,
  });

  final String id;
  final String title;
  final String artist;
  final String filePath;
  final DateTime addedAt;
  final String? sourceUrl;
  final String? thumbnailUrl;
  final String? catalogThumbnailUrl;
  final String? thumbnailPath;
  final Duration? duration;
  final String? album;
  final String? albumBrowseId;
  final int? releaseYear;
  final String? genre;
  final List<String> artists;
  final List<String?> artistBrowseIds;
  final TrackMetadataSource metadataSource;
  final String? sourceId;
  final DateTime? lastPlayedAt;
  final String? lastPlayedPlaylistId;

  /// True for transient audio outside BStream's managed downloads.
  final bool isExternal;

  /// The user selected this track from the in-app device music catalog.
  final bool isDeviceLibraryTrack;

  /// The format of the downloaded payload, recorded when it was resolved.
  /// Catalog refreshes must never replace it with a different stream's format.
  final AudioFormatDetails? audioFormat;

  LocalTrack copyWith({
    String? id,
    String? title,
    String? artist,
    String? filePath,
    DateTime? addedAt,
    String? sourceUrl,
    String? thumbnailUrl,
    String? catalogThumbnailUrl,
    String? thumbnailPath,
    Duration? duration,
    String? album,
    String? albumBrowseId,
    int? releaseYear,
    String? genre,
    List<String>? artists,
    List<String?>? artistBrowseIds,
    TrackMetadataSource? metadataSource,
    String? sourceId,
    DateTime? lastPlayedAt,
    String? lastPlayedPlaylistId,
    bool? isExternal,
    bool? isDeviceLibraryTrack,
    AudioFormatDetails? audioFormat,
  }) {
    return LocalTrack(
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      filePath: filePath ?? this.filePath,
      addedAt: addedAt ?? this.addedAt,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      catalogThumbnailUrl: catalogThumbnailUrl ?? this.catalogThumbnailUrl,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      duration: duration ?? this.duration,
      album: album ?? this.album,
      albumBrowseId: albumBrowseId ?? this.albumBrowseId,
      releaseYear: releaseYear ?? this.releaseYear,
      genre: genre ?? this.genre,
      artists: artists ?? this.artists,
      artistBrowseIds: artistBrowseIds ?? this.artistBrowseIds,
      metadataSource: metadataSource ?? this.metadataSource,
      sourceId: sourceId ?? this.sourceId,
      lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
      lastPlayedPlaylistId: lastPlayedPlaylistId ?? this.lastPlayedPlaylistId,
      isExternal: isExternal ?? this.isExternal,
      isDeviceLibraryTrack: isDeviceLibraryTrack ?? this.isDeviceLibraryTrack,
      audioFormat: audioFormat ?? this.audioFormat,
    );
  }
}
