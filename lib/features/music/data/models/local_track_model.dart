import 'dart:convert';

import '../../../../services/audio_sources/audio_format_details.dart';
import '../../domain/entities/local_track.dart';
import '../../domain/entities/track_info.dart';

class LocalTrackModel extends LocalTrack {
  const LocalTrackModel({
    required super.id,
    required super.title,
    required super.artist,
    required super.filePath,
    required super.addedAt,
    super.sourceUrl,
    super.thumbnailUrl,
    super.catalogThumbnailUrl,
    super.thumbnailPath,
    super.duration,
    super.album,
    super.albumBrowseId,
    super.releaseYear,
    super.artists,
    super.artistBrowseIds,
    super.metadataSource,
    super.sourceId,
    super.lastPlayedAt,
    super.lastPlayedPlaylistId,
    super.audioFormat,
  });

  factory LocalTrackModel.fromMap(
    Map<String, Object?> map, {
    bool useArtistFallback = true,
  }) {
    return LocalTrackModel(
      id: map['id']! as String,
      title: map['title']! as String,
      artist: map['artist']! as String,
      filePath: map['file_path']! as String,
      addedAt: DateTime.parse(map['added_at']! as String),
      sourceUrl: map['source_url'] as String?,
      thumbnailUrl: map['thumbnail_url'] as String?,
      catalogThumbnailUrl: map['catalog_thumbnail_url'] as String?,
      thumbnailPath: map['thumbnail_path'] as String?,
      duration: _duration(map['duration_seconds']),
      album: map['album'] as String?,
      albumBrowseId: map['album_browse_id'] as String?,
      releaseYear: _releaseYear(map['release_year']),
      artists: _artists(
        map['artists_json'],
        useArtistFallback ? map['artist'] as String : '',
      ),
      artistBrowseIds: _artistBrowseIds(map['artist_browse_ids_json']),
      metadataSource: _metadataSource(map['metadata_source']),
      sourceId: map['source_id'] as String?,
      lastPlayedAt: _date(map['last_played_at']),
      lastPlayedPlaylistId: map['last_played_playlist_id'] as String?,
      audioFormat: _audioFormat(map['audio_format_json']),
    );
  }

  factory LocalTrackModel.fromEntity(LocalTrack track) {
    return LocalTrackModel(
      id: track.id,
      title: track.title,
      artist: track.artist,
      filePath: track.filePath,
      addedAt: track.addedAt,
      sourceUrl: track.sourceUrl,
      thumbnailUrl: track.thumbnailUrl,
      catalogThumbnailUrl: track.catalogThumbnailUrl,
      thumbnailPath: track.thumbnailPath,
      duration: track.duration,
      album: track.album,
      albumBrowseId: track.albumBrowseId,
      releaseYear: track.releaseYear,
      artists: track.artists,
      artistBrowseIds: track.artistBrowseIds,
      metadataSource: track.metadataSource,
      sourceId: track.sourceId,
      lastPlayedAt: track.lastPlayedAt,
      lastPlayedPlaylistId: track.lastPlayedPlaylistId,
      audioFormat: track.audioFormat,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'id': id,
      'title': title,
      'artist': artist,
      'file_path': filePath,
      'source_url': sourceUrl,
      'thumbnail_url': thumbnailUrl,
      'catalog_thumbnail_url': catalogThumbnailUrl,
      'thumbnail_path': thumbnailPath,
      'duration_seconds': duration?.inSeconds,
      'album': album,
      'album_browse_id': albumBrowseId,
      'release_year': releaseYear,
      'artists_json': jsonEncode(artists),
      'artist_browse_ids_json': jsonEncode(artistBrowseIds),
      'metadata_source': metadataSource.name,
      'source_id': sourceId,
      'added_at': addedAt.toIso8601String(),
      'last_played_at': lastPlayedAt?.toIso8601String(),
      'last_played_playlist_id': lastPlayedPlaylistId,
      'audio_format_json': audioFormat == null
          ? null
          : jsonEncode(audioFormat!.toMap()),
    };
  }

  static AudioFormatDetails? _audioFormat(Object? value) {
    try {
      final decoded = value is String ? jsonDecode(value) : value;
      return decoded is Map ? AudioFormatDetails.fromMap(decoded) : null;
    } catch (_) {
      // An old or damaged optional format must not hide a playable download.
      return null;
    }
  }

  static Duration? _duration(Object? value) {
    if (value == null) {
      return null;
    }
    final seconds = value is num
        ? value.toInt()
        : int.tryParse(value.toString());
    return seconds == null ? null : Duration(seconds: seconds);
  }

  static int? _releaseYear(Object? value) {
    final year = int.tryParse(value?.toString() ?? '');
    return year != null && year >= 1000 && year <= 9999 ? year : null;
  }

  static DateTime? _date(Object? value) {
    if (value == null) {
      return null;
    }
    return DateTime.tryParse(value.toString());
  }

  static List<String> _artists(Object? value, String fallbackArtist) {
    try {
      final decoded = value is String ? jsonDecode(value) : value;
      if (decoded is List) {
        final artists = <String>[];
        for (final entry in decoded) {
          final artist = entry?.toString().trim();
          if (artist != null &&
              artist.isNotEmpty &&
              !artists.contains(artist)) {
            artists.add(artist);
          }
        }
        if (artists.isNotEmpty) {
          return List.unmodifiable(artists);
        }
      }
    } catch (_) {
      // Older or externally edited backups may contain malformed JSON. The
      // scalar artist below keeps those rows useful instead of rejecting the
      // whole library.
    }

    final fallback = fallbackArtist.trim();
    return fallback.isEmpty || _isPlaceholderArtist(fallback)
        ? const []
        : [fallback];
  }

  static TrackMetadataSource _metadataSource(Object? value) {
    final name = value?.toString().trim();
    return TrackMetadataSource.values.firstWhere(
      (source) => source.name == name,
      orElse: () => TrackMetadataSource.youtube,
    );
  }

  static List<String?> _artistBrowseIds(Object? value) {
    try {
      final decoded = value is String ? jsonDecode(value) : value;
      if (decoded is List) {
        return List<String?>.unmodifiable(
          decoded.map((entry) {
            final id = entry?.toString().trim();
            return id == null || id.isEmpty ? null : id;
          }),
        );
      }
    } catch (_) {
      // Malformed optional recommendation metadata must not hide a download.
    }
    return const [];
  }

  static bool _isPlaceholderArtist(String value) {
    return const {
      'desconocido',
      'unknown',
      'unknown artist',
      'sin artista',
    }.contains(value.toLowerCase());
  }
}
