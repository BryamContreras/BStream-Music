/// A local calendar year of playback sessions.
class AnnualListeningStatistics {
  const AnnualListeningStatistics({
    required this.year,
    required this.playCount,
    required this.listenedMs,
    required this.trackCount,
    required this.artistCount,
    required this.activeDays,
    required this.topTracks,
    required this.topArtists,
    required this.topGenres,
    this.genreTaggedPlayCount = 0,
    required this.sessionCount,
    required this.skipCount,
    required this.completedCount,
  });

  final int year;

  /// Qualified plays form the rankings and distinct-track/artist counts.
  final int playCount;

  /// All recorded listening time, including sessions shorter than the play threshold.
  final int listenedMs;
  final int trackCount;
  final int artistCount;
  final int activeDays;
  final List<ListeningTrackRank> topTracks;
  final List<ListeningRank> topArtists;
  final List<ListeningRank> topGenres;
  final int genreTaggedPlayCount;

  /// All observed sessions, including short ones below the play threshold.
  final int sessionCount;

  /// Explicit skips recorded after support for skip tracking was introduced.
  final int skipCount;
  final int completedCount;
}

class ListeningTrackRank {
  const ListeningTrackRank({
    required this.title,
    required this.artists,
    required this.playCount,
  });

  final String title;
  final List<String> artists;
  final int playCount;
}

class ListeningRank {
  const ListeningRank({required this.name, required this.playCount});

  final String name;
  final int playCount;
}
