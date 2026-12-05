import 'dart:convert';
import 'dart:io';

import 'package:bstream_music/core/constants/app_constants.dart';
import 'package:bstream_music/features/music/domain/entities/local_track.dart';
import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/services/audio_sources/audio_format_details.dart';
import 'package:bstream_music/services/storage/local_database_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test(
    'download candidate queries avoid materializing unrelated library rows',
    () async {
      sqfliteFfiInit();
      final directory = await Directory.systemTemp.createTemp(
        'bstream-download-candidates-',
      );
      final service = _TestLocalDatabaseService(
        p.join(directory.path, 'library.db'),
      );
      addTearDown(() async {
        await service.close();
        await directory.delete(recursive: true);
      });
      const videoId = 'aBcdefGhiJ_';
      Future<void> save(String id, String? sourceUrl, {String? sourceId}) =>
          service.saveLocalTrack(
            LocalTrack(
              id: id,
              title: 'Track $id',
              artist: 'Artist',
              filePath: p.join(directory.path, '$id.flac'),
              addedAt: DateTime.utc(2026),
              sourceUrl: sourceUrl,
              sourceId: sourceId,
            ),
          );
      for (var index = 0; index < 200; index++) {
        final otherId = index.toString().padLeft(11, '0');
        await save(
          'other-$index',
          'https://music.youtube.com/watch?v=$otherId',
          sourceId: otherId,
        );
      }
      await save('watch', 'https://www.youtube.com/watch?v=$videoId');
      await save('short-link', 'https://youtu.be/$videoId?t=9');
      await save('live', 'https://youtube.com/live/$videoId');
      await save('escaped', 'https://music.youtube.com/watch?v=%61BcdefGhiJ_');
      await save(
        'indexed-id',
        'https://custom.example/download',
        sourceId: videoId,
      );
      await save('legacy-null', null);
      await save('legacy-blank', '\t\u00a0');
      final all = await service.getLocalTracks();
      expect(all, hasLength(207));
      final orderedIds = all
          .map((entry) => entry.id)
          .toList()
          .reversed
          .toList();
      await service.reorderLocalTracks(orderedIds);
      final eligible = {
        'watch',
        'short-link',
        'live',
        'escaped',
        'indexed-id',
        'legacy-null',
        'legacy-blank',
      };
      final candidates = await service.getYouTubeDownloadCandidates(videoId);
      expect(
        candidates.map((entry) => entry.id),
        orderedIds.where(eligible.contains),
      );
      expect(candidates.length, 7);
      expect(
        await service.getYouTubeDownloadCandidates('invalid'),
        hasLength(all.length),
      );
    },
  );

  test(
    'v10 downloads and backups gain optional audio format losslessly',
    () async {
      sqfliteFfiInit();
      final directory = await Directory.systemTemp.createTemp(
        'bstream-v10-audio-format-',
      );
      final path = p.join(directory.path, 'library.db');
      final service = _TestLocalDatabaseService(path);
      addTearDown(() async {
        await service.close();
        await directory.delete(recursive: true);
      });
      final original = LocalTrack(
        id: 'download-before-formats',
        title: 'Existing download',
        artist: 'Artist',
        filePath: p.join(directory.path, 'download.webm'),
        addedAt: DateTime.utc(2026),
        sourceUrl: 'https://music.youtube.com/watch?v=abcdefghijk',
      );
      await service.saveLocalTrack(original);
      await service.close();
      final legacy = await databaseFactoryFfi.openDatabase(path);
      await legacy.execute(
        'ALTER TABLE local_tracks DROP COLUMN audio_format_json',
      );
      await legacy.setVersion(10);
      await legacy.close();
      // Validation must accept older backups without mutating their schema.
      await service.validateBackupDatabase(path);
      final migrated = (await service.getLocalTracks()).single;
      expect(migrated.title, original.title);
      expect(migrated.filePath, original.filePath);
      expect(migrated.sourceUrl, original.sourceUrl);
      expect(migrated.audioFormat, isNull);

      const format = AudioFormatDetails(
        codec: 'opus',
        mimeType: 'audio/webm',
        bitrate: 135000,
        sampleRate: 48000,
        channels: 2,
      );
      await service.saveLocalTrack(migrated.copyWith(audioFormat: format));
      await service.close();
      await service.validateBackupDatabase(path);
      expect((await service.getLocalTracks()).single.audioFormat, format);
    },
  );

  test('migrates v4 metadata and backfills canonical source IDs', () async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp(
      'bstream-metadata-migration-',
    );
    final databasePath = p.join(directory.path, 'library.db');
    final legacyDatabase = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (database, _) async {
          await database.execute('''
            CREATE TABLE local_tracks (
              id TEXT PRIMARY KEY,
              title TEXT NOT NULL,
              artist TEXT NOT NULL,
              file_path TEXT NOT NULL,
              source_url TEXT,
              thumbnail_url TEXT,
              thumbnail_path TEXT,
              duration_seconds INTEGER,
              added_at TEXT NOT NULL,
              last_played_at TEXT,
              last_played_playlist_id TEXT
            )
          ''');
          await database.execute('''
            CREATE TABLE playlists (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              track_ids TEXT NOT NULL,
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            )
          ''');
        },
      ),
    );
    await legacyDatabase.insert('local_tracks', {
      'id': 'legacy-track',
      'title': 'Legacy track',
      'artist': 'Legacy artist',
      'file_path': p.join(directory.path, 'legacy.m4a'),
      'source_url': 'https://www.youtube.com/watch?v=legacy12345',
      'added_at': DateTime.utc(2025).toIso8601String(),
    });
    await legacyDatabase.insert('local_tracks', {
      'id': 'raw-video-id',
      'title': 'Raw source identity',
      'artist': 'Legacy artist',
      'file_path': p.join(directory.path, 'raw.m4a'),
      'source_url': 'AbCdEfGhIj1',
      'added_at': DateTime.utc(2025).toIso8601String(),
    });
    await legacyDatabase.insert('local_tracks', {
      'id': 'external-source',
      'title': 'External source',
      'artist': 'Legacy artist',
      'file_path': p.join(directory.path, 'external.m4a'),
      'source_url': 'https://example.com/audio/AbCdEfGhIj2',
      'added_at': DateTime.utc(2025).toIso8601String(),
    });
    await legacyDatabase.close();

    final service = _TestLocalDatabaseService(databasePath);
    addTearDown(() async {
      await service.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    final database = await service.database;
    final versionRows = await database.rawQuery('PRAGMA user_version');
    expect(versionRows.single['user_version'], AppConstants.databaseVersion);
    expect(AppConstants.databaseVersion, 13);

    final tableInfo = await database.rawQuery(
      'PRAGMA table_info(local_tracks)',
    );
    final columnNames = tableInfo
        .map((column) => column['name'])
        .whereType<String>()
        .toSet();
    expect(
      columnNames,
      containsAll(const {
        'album',
        'artists_json',
        'artist_browse_ids_json',
        'metadata_source',
        'source_id',
        'catalog_thumbnail_url',
        'audio_format_json',
      }),
    );

    final migratedTracks = <String, LocalTrack>{
      for (final track in await service.getLocalTracks()) track.id: track,
    };
    final migratedTrack = migratedTracks['legacy-track']!;
    expect(migratedTrack.album, isNull);
    expect(migratedTrack.artists, const ['Legacy artist']);
    expect(migratedTrack.metadataSource, TrackMetadataSource.youtube);
    expect(migratedTrack.sourceId, 'legacy12345');
    expect(migratedTrack.catalogThumbnailUrl, isNull);
    expect(migratedTracks['raw-video-id']!.sourceId, 'AbCdEfGhIj1');
    expect(migratedTracks['external-source']!.sourceId, isNull);

    final downloadedTrack = LocalTrack(
      id: 'new-track',
      title: 'New track',
      artist: 'Artist One, Artist Two',
      artists: const ['Artist One', 'Artist Two'],
      album: 'InnerTube album',
      albumBrowseId: 'MPREtestalbum',
      releaseYear: 2024,
      filePath: p.join(directory.path, 'new-track.m4a'),
      addedAt: DateTime.utc(2026, 8, 13),
      sourceUrl: 'https://www.youtube.com/watch?v=abcdefghijk',
      sourceId: 'abcdefghijk',
      thumbnailUrl: 'https://i.ytimg.com/vi/abcdefghijk/hq720.jpg',
      catalogThumbnailUrl: 'https://example.com/innertube.jpg',
      metadataSource: TrackMetadataSource.youtubeMusic,
      audioFormat: const AudioFormatDetails(
        codec: 'opus',
        mimeType: 'audio/webm',
        bitrate: 135000,
        sampleRate: 48000,
        channels: 2,
      ),
    );
    await service.saveLocalTrack(downloadedTrack);
    expect(
      (await service.getLocalTracks())
          .firstWhere((track) => track.id == downloadedTrack.id)
          .audioFormat,
      downloadedTrack.audioFormat,
    );

    final savedRows = await database.query(
      'local_tracks',
      where: 'id = ?',
      whereArgs: const ['new-track'],
    );
    final savedRow = savedRows.single;
    expect(savedRow['album'], 'InnerTube album');
    expect(savedRow['album_browse_id'], 'MPREtestalbum');
    expect(savedRow['release_year'], 2024);
    final savedTrack = (await service.getLocalTracks()).firstWhere(
      (track) => track.id == downloadedTrack.id,
    );
    expect(savedTrack.albumBrowseId, 'MPREtestalbum');
    expect(savedTrack.releaseYear, 2024);
    await service.linkCatalogDownload(
      videoId: 'abcdefghijk',
      localTrackId: downloadedTrack.id,
    );
    final catalog = await service.resolveCatalogTrack(videoId: 'abcdefghijk');
    expect(catalog?.albumBrowseId, 'MPREtestalbum');
    expect(catalog?.releaseYear, 2024);
    expect(jsonDecode(savedRow['artists_json']! as String), const [
      'Artist One',
      'Artist Two',
    ]);
    expect(savedRow['metadata_source'], TrackMetadataSource.youtubeMusic.name);
    expect(savedRow['source_id'], 'abcdefghijk');
    expect(
      savedRow['catalog_thumbnail_url'],
      'https://example.com/innertube.jpg',
    );
  });

  test('migrates a v1 database before creating v5 indexes', () async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp(
      'bstream-v1-metadata-migration-',
    );
    final databasePath = p.join(directory.path, 'library.db');
    final legacyDatabase = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (database, _) async {
          await database.execute('''
            CREATE TABLE local_tracks (
              id TEXT PRIMARY KEY,
              title TEXT NOT NULL,
              artist TEXT NOT NULL,
              file_path TEXT NOT NULL,
              source_url TEXT,
              thumbnail_url TEXT,
              duration_seconds INTEGER,
              added_at TEXT NOT NULL,
              last_played_at TEXT
            )
          ''');
          await database.execute('''
            CREATE TABLE playlists (
              id TEXT PRIMARY KEY,
              name TEXT NOT NULL,
              track_ids TEXT NOT NULL,
              created_at TEXT NOT NULL,
              updated_at TEXT NOT NULL
            )
          ''');
        },
      ),
    );
    await legacyDatabase.insert('local_tracks', {
      'id': 'v1-track',
      'title': 'Very old track',
      'artist': 'Legacy artist',
      'file_path': p.join(directory.path, 'legacy.m4a'),
      'added_at': DateTime.utc(2020).toIso8601String(),
    });
    await legacyDatabase.close();

    final service = _TestLocalDatabaseService(databasePath);
    addTearDown(() async {
      await service.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });

    final database = await service.database;
    final indexes = await database.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'index'",
    );
    expect(
      indexes.map((row) => row['name']),
      contains('idx_local_tracks_source_id'),
    );
    final migrated = (await service.getLocalTracks()).single;
    expect(migrated.id, 'v1-track');
    expect(migrated.artists, const ['Legacy artist']);
    expect(migrated.metadataSource, TrackMetadataSource.youtube);
  });

  test(
    'rejects external device audio before opening or writing the database',
    () async {
      sqfliteFfiInit();
      final directory = await Directory.systemTemp.createTemp(
        'bstream-external-persistence-guard-',
      );
      final databasePath = p.join(directory.path, 'library.db');
      final service = _TestLocalDatabaseService(databasePath);
      addTearDown(() async {
        await service.close();
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });

      final externalTrack = LocalTrack(
        id: 'external:content://media/external/audio/media/42',
        title: 'Device song',
        artist: 'Device artist',
        album: 'Device album',
        filePath: 'content://media/external/audio/media/42',
        duration: const Duration(minutes: 3),
        addedAt: DateTime.utc(2026, 8, 25),
        isExternal: true,
      );

      await expectLater(
        service.saveLocalTrack(externalTrack),
        throwsA(
          isA<ArgumentError>()
              .having((error) => error.name, 'name', 'track')
              .having(
                (error) => error.message,
                'message',
                contains('cannot be persisted in the BStream library'),
              ),
        ),
      );
      expect(await File(databasePath).exists(), isFalse);
      expect(await service.getLocalTracks(), isEmpty);
    },
  );

  test('rewrites and restores only the exact media rows affected', () async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp(
      'bstream-media-root-rewrite-',
    );
    final databasePath = p.join(directory.path, 'library.db');
    final oldRoot = p.join(directory.path, 'OldRootAlias');
    final canonicalOldRoot = p.join(directory.path, 'CanonicalOldRoot');
    final targetRoot = p.join(directory.path, 'TargetRoot');
    final service = _TestLocalDatabaseService(databasePath);
    addTearDown(() async {
      await service.close();
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final now = DateTime.utc(2026, 8, 20);
    final originalAudio = p.join(oldRoot, 'audio', 'song.m4a');
    final originalThumbnail = p.join(oldRoot, 'thumbnails', 'song.jpg');
    final canonicalOriginalAudio = p.join(
      canonicalOldRoot,
      'audio',
      'canonical-song.m4a',
    );
    final existingTargetAudio = p.join(
      targetRoot,
      'audio',
      'already-there.m4a',
    );
    await service.saveLocalTrack(
      LocalTrack(
        id: 'migrated',
        title: 'Migrated',
        artist: 'Artist',
        filePath: originalAudio,
        thumbnailPath: originalThumbnail,
        addedAt: now,
      ),
    );
    await service.saveLocalTrack(
      LocalTrack(
        id: 'canonical-source',
        title: 'Canonical source',
        artist: 'Artist',
        filePath: canonicalOriginalAudio,
        addedAt: now,
      ),
    );
    await service.saveLocalTrack(
      LocalTrack(
        id: 'preexisting-target',
        title: 'Preexisting',
        artist: 'Artist',
        filePath: existingTargetAudio,
        addedAt: now,
      ),
    );

    final oldRootArgument = Platform.isWindows
        ? oldRoot.toUpperCase()
        : oldRoot;
    final rewrite = await service.rewriteLocalTrackMediaRootWithSnapshot(
      mediaRoot: targetRoot,
      oldMediaRoot: oldRootArgument,
      canonicalOldMediaRoot: canonicalOldRoot,
    );

    expect(
      rewrite.rows.map((row) => row.id),
      unorderedEquals(const <String>['migrated', 'canonical-source']),
    );
    var tracks = {
      for (final track in await service.getLocalTracks()) track.id: track,
    };
    expect(
      tracks['migrated']!.filePath,
      p.join(targetRoot, 'audio', 'song.m4a'),
    );
    expect(
      tracks['migrated']!.thumbnailPath,
      p.join(targetRoot, 'thumbnails', 'song.jpg'),
    );
    expect(tracks['preexisting-target']!.filePath, existingTargetAudio);
    expect(
      tracks['canonical-source']!.filePath,
      p.join(targetRoot, 'audio', 'canonical-song.m4a'),
    );

    await service.restoreLocalTrackMediaPaths(rewrite);
    tracks = {
      for (final track in await service.getLocalTracks()) track.id: track,
    };
    expect(tracks['migrated']!.filePath, originalAudio);
    expect(tracks['migrated']!.thumbnailPath, originalThumbnail);
    expect(tracks['preexisting-target']!.filePath, existingTargetAudio);
    expect(tracks['canonical-source']!.filePath, canonicalOriginalAudio);

    final concurrentRewrite = await service
        .rewriteLocalTrackMediaRootWithSnapshot(
          mediaRoot: targetRoot,
          oldMediaRoot: oldRoot,
        );
    final database = await service.database;
    final concurrentThumbnail = p.join(
      targetRoot,
      'thumbnails',
      'changed-after-rewrite.jpg',
    );
    await database.update(
      'local_tracks',
      <String, Object?>{'thumbnail_path': concurrentThumbnail},
      where: 'id = ?',
      whereArgs: const <Object?>['migrated'],
    );

    await expectLater(
      service.restoreLocalTrackMediaPaths(concurrentRewrite),
      throwsStateError,
    );
    tracks = {
      for (final track in await service.getLocalTracks()) track.id: track,
    };
    expect(
      tracks['migrated']!.filePath,
      p.join(targetRoot, 'audio', 'song.m4a'),
    );
    expect(tracks['migrated']!.thumbnailPath, concurrentThumbnail);
  });
}

class _TestLocalDatabaseService extends LocalDatabaseService {
  _TestLocalDatabaseService(this.path);

  final String path;

  @override
  Future<String> databasePath() async => path;
}
