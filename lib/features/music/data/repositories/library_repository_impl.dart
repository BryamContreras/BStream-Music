import '../../domain/entities/local_track.dart';
import '../../domain/entities/playlist.dart';
import '../../domain/repositories/library_repository.dart';
import '../datasources/local_music_datasource.dart';

class LibraryRepositoryImpl
    implements LibraryRepository, YouTubeDownloadCandidateLookup {
  const LibraryRepositoryImpl(this._localDataSource);

  final LocalMusicDataSource _localDataSource;

  @override
  Future<List<LocalTrack>> getLocalTracks() {
    return _localDataSource.getLocalTracks();
  }

  @override
  Future<List<LocalTrack>> getYouTubeDownloadCandidates(String videoId) {
    return _localDataSource.getYouTubeDownloadCandidates(videoId);
  }

  @override
  Future<void> saveLocalTrack(LocalTrack track) {
    return _localDataSource.saveLocalTrack(track);
  }

  @override
  Future<void> deleteLocalTrack(String trackId) {
    return _localDataSource.deleteLocalTrack(trackId);
  }

  @override
  Future<Set<String>> purgeMissingLocalTracks(List<LocalTrack> tracks) {
    return _localDataSource.purgeMissingLocalTracks(tracks);
  }

  @override
  Future<void> markPlayed(
    String trackId,
    DateTime playedAt, {
    String? playlistId,
  }) {
    return _localDataSource.markPlayed(
      trackId,
      playedAt,
      playlistId: playlistId,
    );
  }

  @override
  Future<List<LocalTrack>> getHistory() {
    return _localDataSource.getHistory();
  }

  @override
  Future<List<Playlist>> getPlaylists() {
    return _localDataSource.getPlaylists();
  }

  @override
  Future<void> savePlaylist(Playlist playlist) {
    return _localDataSource.savePlaylist(playlist);
  }

  @override
  Future<void> deletePlaylist(String playlistId) {
    return _localDataSource.deletePlaylist(playlistId);
  }
}
