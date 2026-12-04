import 'dart:io';

import 'package:bstream_music/services/recommendations/recommendation_storage_models.dart';
import 'package:bstream_music/services/storage/local_database_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late _Database service;
  final december = DateTime(2026, 12, 31, 23, 59, 45);
  final january = DateTime(2027, 1, 1, 0, 15);

  setUp(() async {
    sqfliteFfiInit();
    directory = await Directory.systemTemp.createTemp('bstream-stats-');
    service = _Database(p.join(directory.path, 'stats.db'));
  });
  tearDown(() async {
    await service.close();
    await directory.delete(recursive: true);
  });

  test(
    'records short listens and explicit skips independently of qualified plays',
    () async {
      await service.recordPlaybackEvent(
        _play(
          'skipped',
          january,
          track: 'short',
          artists: ['Short artist'],
          genre: 'Short genre',
          milliseconds: 3000,
          qualified: false,
          skipped: true,
          sessionEnded: true,
        ),
      );
      final initial = _play(
        'qualifying',
        january,
        milliseconds: 10000,
        qualified: false,
      );
      await service.recordPlaybackEvent(initial);
      expect(await service.getTopRecommendationSeeds(), isEmpty);
      final before = await service.getListeningStatistics(2027);
      expect(before.playCount, 0);
      expect(before.listenedMs, 13000);
      expect(before.sessionCount, 2);
      expect(before.skipCount, 1);
      expect(before.topTracks, isEmpty);

      final qualified = _play('qualifying', january, milliseconds: 30000);
      await service.recordPlaybackEvent(qualified);
      // A terminal skip at the last checkpoint may have the exact same
      // elapsed duration. It must still enrich the archived session.
      await service.recordPlaybackEvent(
        _play(
          'qualifying',
          january,
          milliseconds: 30000,
          skipped: true,
          sessionEnded: true,
        ),
      );
      await service.recordPlaybackEvent(initial);
      await service.close();
      expect((await service.getTopRecommendationSeeds()).single.playCount, 1);
      final stats = await service.getListeningStatistics(2027);
      expect(stats.playCount, 1);
      expect(stats.sessionCount, 2);
      expect(stats.skipCount, 2);
      expect(stats.completedCount, 0);
      expect(stats.listenedMs, 33000);
      expect(stats.trackCount, 1);
      expect(stats.artistCount, 1);
      expect(stats.topTracks.single.title, 'Song');
      expect(stats.topArtists.single.name, 'Ada');
      expect(stats.topGenres.single.name, 'Rock');
      final db = await service.database;
      final session = (await db.query(
        'listening_sessions',
        where: 'session_id = ?',
        whereArgs: ['qualifying'],
      )).single;
      expect(session['qualified'], 1);
      expect(session['skipped'], 1);
      expect(session['session_ended'], 1);
      expect(session['listened_ms'], 30000);
    },
  );

  test(
    'keeps exact timestamps, original calendar offset and metadata after pruning',
    () async {
      final startedAt = DateTime.utc(2027, 1, 1, 5, 59, 59, 400);
      await service.recordPlaybackEvent(
        _play(
          'offset',
          startedAt,
          startTimezoneOffsetMinutes: -360,
          milliseconds: 30000,
          album: 'Known album',
          albumBrowseId: 'album-id',
          releaseYear: 1998,
          durationMs: 120000,
          source: PlaybackEventSource.streaming,
        ),
      );
      await service.recordPlaybackEvent(
        _play(
          'offset',
          startedAt,
          startTimezoneOffsetMinutes: -120,
          milliseconds: 120000,
          completed: true,
          sessionEnded: true,
        ),
      );
      await service.prunePlaybackEvents(
        policy: const PlaybackEventRetentionPolicy(maxEvents: 0),
      );
      await service.close();
      final db = await service.database;
      final session = (await db.query('listening_sessions')).single;
      final track = (await db.query('listening_tracks')).single;
      expect(session['year'], 2026);
      expect(session['day'], 1231);
      expect(session['started_at'], startedAt.toIso8601String());
      expect(
        session['played_at'],
        startedAt.add(const Duration(minutes: 2)).toIso8601String(),
      );
      expect(session['start_timezone_offset_minutes'], -360);
      expect(session['duration_ms'], 120000);
      expect(session['source'], PlaybackEventSource.streaming.name);
      expect(session['session_ended'], 1);
      expect(track['album'], 'Known album');
      expect(track['album_browse_id'], 'album-id');
      expect(track['release_year'], 1998);
      final stats = await service.getListeningStatistics(2026);
      expect(stats.completedCount, 1);
      expect(stats.playCount, 1);
      expect(stats.listenedMs, 120000);
    },
  );

  test(
    'upgrades v12 sessions using only surviving matching historical metadata',
    () async {
      final time = DateTime.utc(2027, 1, 1, 5);
      await service.recordPlaybackEvent(
        _play(
          'expired',
          time.subtract(const Duration(days: 1)),
          track: 'previous',
          album: 'Expired album',
          durationMs: 90000,
          completed: true,
          startTimezoneOffsetMinutes: -360,
        ),
      );
      await service.recordPlaybackEvent(
        _play(
          'survives',
          time,
          album: 'Known album',
          durationMs: 110000,
          startTimezoneOffsetMinutes: -360,
          source: PlaybackEventSource.downloaded,
        ),
      );
      await service.prunePlaybackEvents(
        policy: const PlaybackEventRetentionPolicy(maxEvents: 1),
      );
      await service.close();
      final legacy = await databaseFactoryFfi.openDatabase(service.path);
      // Remove the additive v13 columns to reproduce an actual old schema.
      final columns = {
        'listening_tracks': ['album', 'album_browse_id', 'release_year'],
        'listening_sessions': [
          'started_at',
          'played_at',
          'start_timezone_offset_minutes',
          'duration_ms',
          'source',
          'qualified',
          'skipped',
          'session_ended',
        ],
        'local_tracks': ['album_browse_id', 'release_year'],
        'catalog_tracks': ['album_browse_id', 'release_year'],
      };
      for (final entry in columns.entries) {
        for (final column in entry.value) {
          await legacy.execute('ALTER TABLE ${entry.key} DROP COLUMN $column');
        }
      }
      await legacy.setVersion(12);
      await legacy.close();
      await service.validateBackupDatabase(service.path);

      final migrated = await service.database;
      final sessions = await migrated.query('listening_sessions');
      final surviving = sessions.singleWhere(
        (s) => s['session_id'] == 'survives',
      );
      final expired = sessions.singleWhere((s) => s['session_id'] == 'expired');
      expect(surviving['year'], 2026);
      expect(surviving['day'], 1231);
      expect(surviving['started_at'], time.toIso8601String());
      expect(
        surviving['played_at'],
        time.add(const Duration(seconds: 30)).toIso8601String(),
      );
      expect(surviving['duration_ms'], 110000);
      expect(surviving['source'], 'downloaded');
      expect(surviving['start_timezone_offset_minutes'], isNull);
      expect(surviving['qualified'], 1);
      expect(surviving['skipped'], 0);
      expect(surviving['session_ended'], isNull);
      expect(expired['started_at'], isNull);
      expect(expired['played_at'], isNull);
      expect(expired['source'], isNull);
      expect(expired['duration_ms'], isNull);
      expect(expired['session_ended'], 1);
      final tracks = await migrated.query('listening_tracks');
      final recoveredAlbum = tracks.singleWhere(
        (t) => t['track_key'] == 'track',
      );
      expect(recoveredAlbum['album'], 'Known album');
      expect(recoveredAlbum['album_browse_id'], isNull);
      expect(recoveredAlbum['release_year'], isNull);
      await service.close();
      await service.validateBackupDatabase(service.path);
      final stats = await service.getListeningStatistics(2026);
      expect(stats.playCount, 2);
      expect(stats.sessionCount, 2);
    },
  );

  test(
    'freezes the local start year, survives pruning and counts each session once',
    () async {
      final first = _play('one', december);
      await service.recordPlaybackEvent(first);
      await service.prunePlaybackEvents(
        policy: const PlaybackEventRetentionPolicy(maxEvents: 0),
      );
      expect(await service.getTopRecommendationSeeds(), isEmpty);

      final finished = _play(
        'one',
        december,
        milliseconds: 90000,
        completed: true,
      );
      await Future.wait([
        service.recordPlaybackEvent(finished),
        service.recordPlaybackEvent(first),
      ]);
      await service.recordPlaybackEvent(
        _play('two', january, artists: ['Another'], genre: 'Soul'),
      );
      await service.close();
      expect(await service.getListeningYears(), [2027, 2026]);
      final previous = await service.getListeningStatistics(2026);
      expect(previous.playCount, 1);
      expect(previous.listenedMs, 90000);
      expect(previous.activeDays, 1);
      expect(previous.topArtists.single.name, 'Ada');
      expect(previous.topGenres.single.name, 'Rock');
      final current = await service.getListeningStatistics(2027);
      expect(current.playCount, 1);
      expect(current.topArtists.single.name, 'Another');
      expect(current.topGenres.single.name, 'Soul');
      final empty = await service.getListeningStatistics(2025);
      expect(empty.playCount, 0);
      expect(empty.topTracks, isEmpty);

      await service.clearRecommendationHistory();
      await service.close();
      expect(await service.getListeningYears(), isEmpty);
    },
  );

  test(
    'credits collaborators once and joins downloads and streams by video ID',
    () async {
      await service.recordPlaybackEvent(
        _play(
          'one',
          january,
          track: 'download',
          video: 'video',
          artists: ['Ada', 'Bea'],
          ids: ['artist-a', 'artist-b'],
        ),
      );
      await service.recordPlaybackEvent(
        _play(
          'two',
          january,
          track: 'video',
          video: 'video',
          artists: ['Ada', 'Bea'],
        ),
      );
      await service.recordDeviceListeningEvent(
        _play(
          'external',
          january.add(const Duration(days: 1)),
          track: 'device:01',
          artists: ['ada', ' ADA '],
          genre: null,
        ),
      );
      await service.recordDeviceListeningEvent(
        _play(
          'untagged',
          january,
          track: 'device:02',
          artists: [],
          genre: null,
        ),
      );

      final stats = await service.getListeningStatistics(2027);
      expect(stats.activeDays, 2);
      expect(stats.playCount, 4);
      expect(stats.trackCount, 3);
      expect(stats.artistCount, 2);
      expect(stats.topTracks.first.playCount, 2);
      expect(stats.topTracks.first.artists, ['Ada', 'Bea']);
      expect(stats.topArtists.map((a) => (a.name, a.playCount)), [
        ('Ada', 3),
        ('Bea', 2),
      ]);
      expect(stats.topGenres.single.playCount, 2);
      expect(stats.genreTaggedPlayCount, 2);
      expect((await service.getTopRecommendationSeeds()).single.playCount, 2);
    },
  );

  test(
    'ranks a large catalog without limiting stored annual listening history',
    () async {
      for (var i = 0; i < 251; i++) {
        final key = i.toString().padLeft(3, '0');
        await service.recordPlaybackEvent(
          _play(
            key,
            january,
            track: key,
            title: 'Song $key',
            artists: ['Artist $key'],
            genre: 'Genre $key',
          ),
        );
      }
      await service.prunePlaybackEvents(
        policy: const PlaybackEventRetentionPolicy(maxEvents: 0),
      );
      await service.close();
      expect(await service.getTopRecommendationSeeds(), isEmpty);
      final stats = await service.getListeningStatistics(2027);
      expect(stats.playCount, 251);
      expect(stats.listenedMs, 251 * 30000);
      expect(stats.trackCount, 251);
      expect(stats.artistCount, 251);
      expect(stats.topTracks, hasLength(15));
      expect(stats.topArtists, hasLength(15));
      expect(stats.topGenres, hasLength(15));
      expect(stats.genreTaggedPlayCount, 251);
      expect(stats.topTracks.last.title, 'Song 014');
      expect(stats.topArtists.last.name, 'Artist 014');
      expect(stats.topGenres.last.name, 'Genre 014');

      final all = await service.getListeningStatistics(
        2027,
        rankingLimit: null,
      );
      expect(all.topTracks, hasLength(251));
      expect(all.topArtists, hasLength(251));
      expect(all.topGenres, hasLength(251));
      expect(all.topTracks.last.title, 'Song 250');
      expect(all.topArtists.last.name, 'Artist 250');
      expect(all.topGenres.last.name, 'Genre 250');
      expect(all.playCount, stats.playCount);

      final custom = await service.getListeningStatistics(
        2027,
        rankingLimit: 30,
      );
      expect(custom.topTracks, hasLength(30));
      expect(custom.topArtists, hasLength(30));
      expect(custom.topGenres, hasLength(30));
      final totals = await service.getListeningStatistics(
        2027,
        rankingLimit: 0,
      );
      expect(totals.playCount, stats.playCount);
      expect(totals.trackCount, stats.trackCount);
      expect(totals.artistCount, stats.artistCount);
      expect(totals.topTracks, isEmpty);
      expect(totals.topArtists, isEmpty);
      expect(totals.topGenres, isEmpty);
      await expectLater(
        service.getListeningStatistics(2027, rankingLimit: -1),
        throwsArgumentError,
      );
    },
  );

  test(
    'imports surviving v11 sessions once and validates the new backup schema',
    () async {
      final initial = _play('legacy', december);
      await service.recordPlaybackEvent(initial);
      await service.close();
      final legacy = await databaseFactoryFfi.openDatabase(service.path);
      await legacy.execute('DROP TABLE listening_sessions');
      await legacy.execute('DROP TABLE listening_tracks');
      await legacy.setVersion(11);
      await legacy.close();
      await service.validateBackupDatabase(service.path);

      final recovered = await service.getListeningStatistics(2026);
      expect(recovered.playCount, 1);
      expect(recovered.topTracks.single.title, 'Song');
      expect(recovered.topArtists.single.name, 'Ada');
      expect(recovered.topGenres, isEmpty);
      expect(recovered.genreTaggedPlayCount, 0);
      expect(await service.getListeningYears(), [2026]);
      await service.recordPlaybackEvent(initial);
      await service.close();
      await service.validateBackupDatabase(service.path);
      expect((await service.getListeningStatistics(2026)).playCount, 1);
      await service.close();
      final broken = await databaseFactoryFfi.openDatabase(service.path);
      await broken.execute('DROP TABLE listening_sessions');
      await broken.close();
      await expectLater(
        service.validateBackupDatabase(service.path),
        throwsFormatException,
      );
    },
  );
}

PlaybackEvent _play(
  String session,
  DateTime time, {
  String track = 'track',
  String title = 'Song',
  String? video,
  List<String> artists = const ['Ada'],
  List<String?> ids = const [],
  String? genre = 'Rock',
  String? album,
  String? albumBrowseId,
  int? releaseYear,
  int? durationMs,
  int? startTimezoneOffsetMinutes,
  PlaybackEventSource source = PlaybackEventSource.local,
  int milliseconds = 30000,
  bool completed = false,
  bool qualified = true,
  bool skipped = false,
  bool sessionEnded = false,
}) => PlaybackEvent(
  sessionId: session,
  trackId: track,
  videoId: video,
  title: title,
  artists: artists,
  artistBrowseIds: ids,
  genre: genre,
  album: album,
  albumBrowseId: albumBrowseId,
  releaseYear: releaseYear,
  durationMs: durationMs,
  source: source,
  startedAt: time,
  playedAt: time.add(Duration(milliseconds: milliseconds)),
  startTimezoneOffsetMinutes: startTimezoneOffsetMinutes,
  listenedMs: milliseconds,
  completed: completed,
  qualified: qualified,
  skipped: skipped,
  sessionEnded: sessionEnded,
);

class _Database extends LocalDatabaseService {
  _Database(this.path)
    : super(
        playbackEventRetentionPolicy: const PlaybackEventRetentionPolicy(
          maxAge: null,
        ),
      );

  final String path;

  @override
  Future<String> databasePath() async => path;
}
