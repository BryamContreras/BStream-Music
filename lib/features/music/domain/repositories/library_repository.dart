import '../entities/local_track.dart';
import '../entities/playlist.dart';

abstract class LibraryRepository {
  Future<List<LocalTrack>> getLocalTracks();
  Future<void> saveLocalTrack(LocalTrack track);
  Future<void> deleteLocalTrack(String trackId);
  Future<Set<String>> purgeMissingLocalTracks(List<LocalTrack> tracks);
  Future<void> markPlayed(
    String trackId,
    DateTime playedAt, {
    String? playlistId,
  });
  Future<List<LocalTrack>> getHistory();
  Future<List<Playlist>> getPlaylists();
  Future<void> savePlaylist(Playlist playlist);
  Future<void> deletePlaylist(String playlistId);
}

/// Optional narrow read for download identity matching. The caller must still
/// verify the canonical URL (or legacy metadata) and the on-disk audio file.
abstract interface class YouTubeDownloadCandidateLookup {
  Future<List<LocalTrack>> getYouTubeDownloadCandidates(String videoId);
}
