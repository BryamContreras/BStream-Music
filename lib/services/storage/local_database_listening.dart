part of 'local_database_service.dart';

// Metadata is shared across sessions within a year. The small session ledger
// makes threshold, completion and retry writes idempotent even after retention
// has removed the detailed recommendation event.
Future<void> _createListeningTables(DatabaseExecutor db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS listening_tracks (
      year INTEGER NOT NULL,
      track_key TEXT NOT NULL,
      title TEXT NOT NULL,
      artists_json TEXT NOT NULL,
      artist_browse_ids_json TEXT NOT NULL,
      genre TEXT,
      album TEXT,
      album_browse_id TEXT,
      release_year INTEGER,
      PRIMARY KEY (year, track_key)
    )
  ''');
  await db.execute('''
    CREATE TABLE IF NOT EXISTS listening_sessions (
      session_id TEXT PRIMARY KEY,
      year INTEGER NOT NULL,
      day INTEGER NOT NULL,
      track_key TEXT NOT NULL,
      listened_ms INTEGER NOT NULL CHECK (listened_ms >= 0),
      completed INTEGER NOT NULL CHECK (completed IN (0, 1)),
      started_at TEXT,
      played_at TEXT,
      start_timezone_offset_minutes INTEGER,
      duration_ms INTEGER CHECK (duration_ms >= 0),
      source TEXT,
      qualified INTEGER NOT NULL DEFAULT 1 CHECK (qualified IN (0, 1)),
      skipped INTEGER NOT NULL DEFAULT 0 CHECK (skipped IN (0, 1)),
      session_ended INTEGER CHECK (session_ended IN (0, 1)),
      FOREIGN KEY (year, track_key) REFERENCES listening_tracks(year, track_key)
    )
  ''');
}

Future<void> _backfillListeningSessions(DatabaseExecutor db) async {
  // Legacy timestamps were stored in UTC without the device's time zone.
  // Use the zone of this device at migration; future writes freeze the local
  // calendar date at the first listening snapshot.
  const localStart = "substr(started_at, 1, 19) || 'Z', 'localtime'";
  const year = "CAST(strftime('%Y', $localStart) AS INTEGER)";
  const day = "CAST(strftime('%m%d', $localStart) AS INTEGER)";
  await db.execute('''
    INSERT OR IGNORE INTO listening_tracks
      (year, track_key, title, artists_json, artist_browse_ids_json)
    SELECT $year, track_key, title, artists_json, artist_browse_ids_json
    FROM playback_events ORDER BY played_at DESC, session_id DESC
  ''');
  await db.execute('''
    INSERT OR IGNORE INTO listening_sessions
      (session_id, year, day, track_key, listened_ms, completed)
    SELECT session_id, $year, $day, track_key, listened_ms, completed
    FROM playback_events
  ''');
}

/// Extends v12 tables in-place. The former calendar date remains authoritative
/// even when an old backup is restored in a different time zone.
Future<void> _upgradeListeningTables(DatabaseExecutor db) async {
  const columnsByTable = {
    'listening_tracks': _extendedListeningTrackColumns,
    'listening_sessions': _extendedListeningSessionColumns,
  };
  for (final entry in columnsByTable.entries) {
    final existing = await db.rawQuery('PRAGMA table_info(${entry.key})');
    final names = existing.map((row) => row['name']).toSet();
    for (final column in entry.value.entries) {
      if (!names.contains(column.key)) {
        await db.execute(
          'ALTER TABLE ${entry.key} ADD COLUMN ${column.key} ${column.value}',
        );
      }
    }
  }

  // Backfill only matching surviving recommendation rows. The old archive
  // never stored original timezone offsets, release years, album identity,
  // or short listens, and these cannot be inferred from a different session.
  await db.execute('''
    UPDATE listening_sessions
    SET started_at = COALESCE(started_at, (
          SELECT p.started_at FROM playback_events p
          WHERE p.session_id = listening_sessions.session_id
        )),
        played_at = COALESCE(played_at, (
          SELECT p.played_at FROM playback_events p
          WHERE p.session_id = listening_sessions.session_id
        )),
        duration_ms = COALESCE(duration_ms, (
          SELECT p.duration_ms FROM playback_events p
          WHERE p.session_id = listening_sessions.session_id
        )),
        source = COALESCE(source, (
          SELECT p.source FROM playback_events p
          WHERE p.session_id = listening_sessions.session_id
        ))
    WHERE EXISTS (
      SELECT 1 FROM playback_events p
      WHERE p.session_id = listening_sessions.session_id
    )
  ''');
  await db.execute('''
    UPDATE listening_sessions SET session_ended = 1
    WHERE session_ended IS NULL AND completed = 1
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_listening_sessions_year_track '
    'ON listening_sessions(year, track_key)',
  );
  await db.execute('''
    UPDATE listening_tracks
    SET album = (
      SELECT p.album FROM listening_sessions s
      INNER JOIN playback_events p ON p.session_id = s.session_id
      WHERE s.year = listening_tracks.year
        AND s.track_key = listening_tracks.track_key
        AND p.album IS NOT NULL AND TRIM(p.album) <> ''
      ORDER BY p.played_at DESC, p.session_id DESC LIMIT 1
    )
    WHERE album IS NULL
  ''');
}

const _extendedListeningTrackColumns = <String, String>{
  'album': 'TEXT',
  'album_browse_id': 'TEXT',
  'release_year': 'INTEGER',
};

const _extendedListeningSessionColumns = <String, String>{
  'started_at': 'TEXT',
  'played_at': 'TEXT',
  'start_timezone_offset_minutes': 'INTEGER',
  'duration_ms': 'INTEGER CHECK (duration_ms >= 0)',
  'source': 'TEXT',
  'qualified': 'INTEGER NOT NULL DEFAULT 1 CHECK (qualified IN (0, 1))',
  'skipped': 'INTEGER NOT NULL DEFAULT 0 CHECK (skipped IN (0, 1))',
  'session_ended': 'INTEGER CHECK (session_ended IN (0, 1))',
};

Future<void> _recordListeningSession(
  Transaction txn,
  PlaybackEvent event,
) async {
  final sessionId = _requiredText(event.sessionId, 'sessionId');
  final title = _requiredText(event.title, 'title');
  _requiredText(event.trackId, 'trackId');
  if (event.listenedMs < 0) {
    throw ArgumentError.value(
      event.listenedMs,
      'listenedMs',
      'Must not be negative.',
    );
  }
  if (event.durationMs != null && event.durationMs! < 0) {
    throw ArgumentError.value(
      event.durationMs,
      'durationMs',
      'Must not be negative.',
    );
  }
  final previous = (await txn.query(
    'listening_sessions',
    where: 'session_id = ?',
    whereArgs: [sessionId],
    limit: 1,
  )).firstOrNull;
  final startOffset =
      event.startTimezoneOffsetMinutes ??
      event.startedAt.toLocal().timeZoneOffset.inMinutes;
  final local = event.startedAt.toUtc().add(Duration(minutes: startOffset));
  final year = previous?['year'] as int? ?? local.year;
  final oldKey = previous?['track_key'] as String?;
  final stale =
      previous != null && event.listenedMs < _int(previous['listened_ms']);
  final key = stale
      ? oldKey!
      : _optionalText(event.videoId) ?? oldKey ?? event.trackKey;
  final artists = event.artists.map((name) => name.trim()).toList();
  final ids = _normalizedArtistBrowseIds(event.artistBrowseIds);
  final genre = _optionalText(event.genre);
  final metadata = <String, Object?>{
    'title': title,
    'artists_json': jsonEncode(artists),
    'artist_browse_ids_json': jsonEncode(ids),
    'genre': genre,
    'album': _optionalText(event.album),
    'album_browse_id': _optionalText(event.albumBrowseId),
    'release_year': event.releaseYear,
  };
  final trackIdentity = <String, Object?>{'year': year, 'track_key': key};
  if (!stale) {
    await portableSqliteUpsert(
      txn,
      table: 'listening_tracks',
      keyValues: trackIdentity,
      insertValues: {...trackIdentity, ...metadata},
      updateValues: (current) {
        final updates = <String, Object?>{
          'title': title,
          if (artists.any((name) => name.isNotEmpty)) ...{
            'artists_json': metadata['artists_json'],
            // Retain known IDs when a download omits them for the same credits.
            if (ids.any((id) => id != null) ||
                current['artists_json'] != metadata['artists_json'])
              'artist_browse_ids_json': metadata['artist_browse_ids_json'],
          },
          'genre': ?genre,
          if (metadata['album'] != null) 'album': metadata['album'],
          if (metadata['album_browse_id'] != null ||
              (metadata['album'] != null &&
                  current['album'] != metadata['album']))
            'album_browse_id': metadata['album_browse_id'],
          if (metadata['release_year'] != null)
            'release_year': metadata['release_year'],
        };
        updates.removeWhere((column, value) => current[column] == value);
        return updates;
      },
    );
  }

  final startedAt = event.startedAt.toUtc().toIso8601String();
  final playedAt = event.playedAt.toUtc();
  final source = event.source == PlaybackEventSource.unknown
      ? null
      : event.source.name;
  final completed = event.completed || previous?['completed'] == 1;
  final qualified = event.qualified || previous?['qualified'] == 1;
  final skipped = event.skipped || previous?['skipped'] == 1;
  final ended =
      event.sessionEnded || completed || previous?['session_ended'] == 1;
  final session = <String, Object?>{
    'track_key': key,
    'listened_ms': stale ? previous['listened_ms'] : event.listenedMs,
    'completed': completed ? 1 : 0,
    'qualified': qualified ? 1 : 0,
    'skipped': skipped ? 1 : 0,
    'session_ended': ended ? 1 : 0,
  };

  if (previous == null) {
    await txn.insert('listening_sessions', {
      'session_id': sessionId,
      ...trackIdentity,
      'day': local.month * 100 + local.day,
      ...session,
      'started_at': startedAt,
      'played_at': playedAt.toIso8601String(),
      'start_timezone_offset_minutes': startOffset,
      'duration_ms': event.durationMs,
      'source': source,
    });
    return;
  }

  final previousPlayedAt = DateTime.tryParse(
    previous['played_at']?.toString() ?? '',
  );
  session.addAll({
    // The original local calendar date is frozen by the first insert. If
    // the offset from a legacy start is unknown, preserve that uncertainty.
    'started_at': previous['started_at'] ?? startedAt,
    'played_at': previousPlayedAt == null || playedAt.isAfter(previousPlayedAt)
        ? playedAt.toIso8601String()
        : previous['played_at'],
    'duration_ms': stale
        ? previous['duration_ms'] ?? event.durationMs
        : event.durationMs ?? previous['duration_ms'],
    'source': previous['source'] ?? source,
  });
  await txn.update(
    'listening_sessions',
    session,
    where: 'session_id = ?',
    whereArgs: [sessionId],
  );
  if (oldKey != key) {
    await txn.rawDelete(
      '''
      DELETE FROM listening_tracks WHERE year = ? AND track_key = ?
      AND NOT EXISTS (
        SELECT 1 FROM listening_sessions WHERE year = ? AND track_key = ?
      )
    ''',
      [year, oldKey, year, oldKey],
    );
  }
}

typedef _ListeningSummaryRows = ({
  int year,
  int activeDays,
  int listenedMs,
  int sessionCount,
  int skipCount,
  int completedCount,
  int? rankingLimit,
  List<Map<String, Object?>> tracks,
});

Future<AnnualListeningStatistics> _readListeningStatistics(
  Database db,
  int year,
  int? rankingLimit,
) async {
  final rows = await db.transaction((txn) async {
    final totals = (await txn.rawQuery(
      '''
      SELECT COUNT(DISTINCT day) AS days,
             COALESCE(SUM(listened_ms), 0) AS listened_ms,
             COUNT(*) AS session_count,
             COALESCE(SUM(skipped), 0) AS skip_count,
             COALESCE(SUM(completed), 0) AS completed_count
      FROM listening_sessions WHERE year = ?
      ''',
      [year],
    )).single;
    final tracks = await txn.rawQuery(
      '''
      SELECT t.title, t.artists_json, t.artist_browse_ids_json, t.genre,
             COUNT(*) AS plays, SUM(s.listened_ms) AS listened_ms
      FROM listening_sessions AS s JOIN listening_tracks AS t
        ON t.year = s.year AND t.track_key = s.track_key
      WHERE s.year = ? AND s.qualified = 1
      GROUP BY s.track_key
      ORDER BY plays DESC, listened_ms DESC, t.title COLLATE NOCASE, s.track_key
    ''',
      [year],
    );
    return (
      year: year,
      activeDays: totals['days'] as int,
      listenedMs: totals['listened_ms'] as int,
      sessionCount: totals['session_count'] as int,
      skipCount: totals['skip_count'] as int,
      completedCount: totals['completed_count'] as int,
      rankingLimit: rankingLimit,
      tracks: tracks,
    );
  });
  return rows.tracks.length < 250
      ? _summarizeListening(rows)
      : runBackgroundTransform(rows, _summarizeListening);
}

AnnualListeningStatistics _summarizeListening(_ListeningSummaryRows rows) {
  final limit = rows.rankingLimit;
  final tracks = <ListeningTrackRank>[];
  final artists = <String, ListeningRank>{};
  final genres = <String, ListeningRank>{};
  final idsByName = <String, Set<String>>{};
  final creditsByTrack = <List<({String name, String? id})>>[];

  for (final row in rows.tracks) {
    final names = _decodeNullableStringList(row['artists_json']);
    final ids = _decodeNullableStringList(row['artist_browse_ids_json']);
    final credits = <({String name, String? id})>[];
    for (var i = 0; i < names.length; i++) {
      final name = names[i];
      if (name == null) continue;
      final id = i < ids.length ? ids[i] : null;
      if (id == null && _missingArtistNames.contains(name.toLowerCase())) {
        continue;
      }
      credits.add((name: name, id: id));
      if (id != null) (idsByName[name.toLowerCase()] ??= {}).add(id);
    }
    creditsByTrack.add(credits);
  }

  var playCount = 0;
  var genreTaggedPlayCount = 0;
  for (var i = 0; i < rows.tracks.length; i++) {
    final row = rows.tracks[i];
    final plays = _int(row['plays']);
    playCount += plays;
    final credited = <String, String>{};
    for (final credit in creditsByTrack[i]) {
      final name = credit.name.toLowerCase();
      // Match a missing catalog ID to a known artist only if the name
      // identifies exactly one artist among this year's credits.
      final knownIds = idsByName[name];
      final id = credit.id ?? (knownIds?.length == 1 ? knownIds!.single : null);
      final key = id == null ? 'name:$name' : 'id:$id';
      credited.putIfAbsent(key, () => credit.name);
    }
    for (final credit in credited.entries) {
      _addRank(artists, credit.key, credit.value, plays);
    }
    final genre = row['genre'] as String?;
    if (genre != null) {
      genreTaggedPlayCount += plays;
      _addRank(genres, genre.toLowerCase(), genre, plays);
    }
    if (limit == null || tracks.length < limit) {
      tracks.add(
        ListeningTrackRank(
          title: row['title'] as String,
          artists: List.unmodifiable(credited.values),
          playCount: plays,
        ),
      );
    }
  }
  return AnnualListeningStatistics(
    year: rows.year,
    playCount: playCount,
    listenedMs: rows.listenedMs,
    trackCount: rows.tracks.length,
    artistCount: artists.length,
    activeDays: rows.activeDays,
    topTracks: List.unmodifiable(tracks),
    topArtists: _topRanks(artists, limit),
    topGenres: _topRanks(genres, limit),
    genreTaggedPlayCount: genreTaggedPlayCount,
    sessionCount: rows.sessionCount,
    skipCount: rows.skipCount,
    completedCount: rows.completedCount,
  );
}

const _missingArtistNames = {
  '<unknown>',
  'unknown',
  'unknown artist',
  'desconocido',
  'artista desconocido',
};

void _addRank(
  Map<String, ListeningRank> ranks,
  String key,
  String name,
  int plays,
) {
  final current = ranks[key];
  ranks[key] = ListeningRank(
    name: current?.name ?? name,
    playCount: (current?.playCount ?? 0) + plays,
  );
}

List<ListeningRank> _topRanks(Map<String, ListeningRank> ranks, int? limit) {
  final sorted = ranks.entries.toList()
    ..sort((a, b) {
      final count = b.value.playCount.compareTo(a.value.playCount);
      if (count != 0) return count;
      final name = a.value.name.toLowerCase().compareTo(
        b.value.name.toLowerCase(),
      );
      return name != 0 ? name : a.key.compareTo(b.key);
    });
  final selected = limit == null ? sorted : sorted.take(limit);
  return List.unmodifiable(selected.map((entry) => entry.value));
}
