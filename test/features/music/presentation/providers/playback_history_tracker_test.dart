import 'dart:async';

import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/services/player/player_service.dart';
import 'package:bstream_music/services/recommendations/recommendation_storage_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uses 40 percent for short tracks and caps the threshold at 30s', () {
    expect(
      QualifiedPlaybackHistoryTracker.qualificationThreshold(
        const Duration(seconds: 10),
      ),
      const Duration(seconds: 4),
    );
    expect(
      QualifiedPlaybackHistoryTracker.qualificationThreshold(
        const Duration(minutes: 4),
      ),
      const Duration(seconds: 30),
    );
    expect(
      QualifiedPlaybackHistoryTracker.qualificationThreshold(null),
      const Duration(seconds: 30),
    );
  });

  test(
    'counts only monotonic playing time and ignores a seek-like update',
    () async {
      final writes = <PlaybackHistoryWrite>[];
      final tracker = _tracker(writes);
      await tracker.setEnabled(true);
      final track = _track(duration: const Duration(milliseconds: 500));

      tracker.update(track: track, status: PlayerStatus.playing);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // A player position can jump here; the tracker deliberately receives no
      // media position and therefore cannot turn a seek into listened time.
      tracker.update(track: track, status: PlayerStatus.playing);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(writes, isEmpty);

      await _waitUntil(() => writes.isNotEmpty);
      expect(writes, hasLength(1));
      expect(writes.single.event.listenedMs, greaterThanOrEqualTo(200));
      expect(writes.single.event.videoId, 'abcdefghijk');
      expect(writes.single.event.artistBrowseIds, ['UC-artist']);
      expect(writes.single.isInitialQualification, isTrue);

      await tracker.dispose();
    },
  );

  test('pause time is excluded and completion reuses the session id', () async {
    final writes = <PlaybackHistoryWrite>[];
    var nextSession = 0;
    final tracker = _tracker(
      writes,
      sessionIdFactory: () => 'session-${++nextSession}',
    );
    await tracker.setEnabled(true);
    final track = _track(duration: const Duration(seconds: 1));

    tracker.update(track: track, status: PlayerStatus.playing);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    tracker.update(track: track, status: PlayerStatus.paused);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(writes, hasLength(1));
    expect(writes.single.event.qualified, isFalse);

    tracker.update(track: track, status: PlayerStatus.playing);
    await _waitUntil(() => writes.length == 2);
    expect(writes.last.event.sessionId, 'session-1');
    expect(writes.last.event.completed, isFalse);
    expect(writes.last.event.qualified, isTrue);
    expect(writes.last.isInitialQualification, isTrue);

    tracker.update(track: track, status: PlayerStatus.completed);
    await _waitUntil(() => writes.length == 3);
    expect(writes.last.event.sessionId, 'session-1');
    expect(writes.last.event.completed, isTrue);
    expect(writes.last.event.sessionEnded, isTrue);
    expect(writes.last.isInitialQualification, isFalse);

    tracker.update(track: track, status: PlayerStatus.playing);
    await _waitUntil(() => writes.length == 4);
    expect(writes.last.event.sessionId, 'session-2');

    await tracker.dispose();
  });

  test('disabled tracking discards partial listening', () async {
    final writes = <PlaybackHistoryWrite>[];
    final tracker = _tracker(writes);
    final track = _track(duration: const Duration(milliseconds: 500));

    await tracker.setEnabled(true);
    tracker.update(track: track, status: PlayerStatus.playing);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tracker.setEnabled(false);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    expect(writes, isEmpty);

    await tracker.setEnabled(true);
    tracker.update(track: track, status: PlayerStatus.playing);
    await _waitUntil(() => writes.isNotEmpty);
    expect(writes, hasLength(1));

    await tracker.dispose();
  });

  test(
    'a paused short listen records a manual skip once with its last audible time',
    () async {
      final writes = <PlaybackHistoryWrite>[];
      final start = DateTime(2027, 1, 2, 14, 15);
      var elapsed = Duration.zero;
      final tracker = QualifiedPlaybackHistoryTracker(
        onWrite: (write) async => writes.add(write),
        monotonicClock: () => elapsed,
        wallClock: () => start.add(elapsed),
      );
      addTearDown(tracker.dispose);
      await tracker.setEnabled(true);
      final track = _track(duration: const Duration(minutes: 2));
      tracker.update(track: track, status: PlayerStatus.playing);
      elapsed = const Duration(seconds: 5);
      tracker.update(track: track, status: PlayerStatus.paused);
      await tracker.flush();
      expect(writes.single.event.qualified, isFalse);
      expect(writes.single.event.skipped, isFalse);
      expect(writes.single.event.sessionEnded, isFalse);
      elapsed = const Duration(seconds: 25);
      tracker.skipActive();
      tracker.skipActive();
      await tracker.flush();
      expect(writes, hasLength(2));
      final first = writes.first.event;
      final last = writes.last.event;
      expect(last.sessionId, first.sessionId);
      expect(last.startedAt, start);
      expect(last.playedAt, start.add(const Duration(seconds: 5)));
      expect(last.startTimezoneOffsetMinutes, start.timeZoneOffset.inMinutes);
      expect(last.listenedMs, 5000);
      expect(last.album, 'Album');
      expect(last.albumBrowseId, 'MPREb_album');
      expect(last.releaseYear, 1999);
      expect(last.durationMs, 120000);
      expect(last.qualified, isFalse);
      expect(last.completed, isFalse);
      expect(last.skipped, isTrue);
      expect(last.sessionEnded, isTrue);
      expect(writes.last.isInitialQualification, isFalse);
    },
  );

  test(
    'loading alone is ignored and a failed short listen is not a skip',
    () async {
      final writes = <PlaybackHistoryWrite>[];
      var elapsed = Duration.zero;
      final tracker = QualifiedPlaybackHistoryTracker(
        onWrite: (write) async => writes.add(write),
        monotonicClock: () => elapsed,
      );
      addTearDown(tracker.dispose);
      await tracker.setEnabled(true);
      final track = _track(duration: const Duration(minutes: 2));
      tracker.update(track: track, status: PlayerStatus.loading);
      elapsed = const Duration(seconds: 3);
      tracker.update(track: track, status: PlayerStatus.failed);
      tracker.skipActive();
      await tracker.flush();
      expect(writes, isEmpty);
      tracker.update(track: track, status: PlayerStatus.playing);
      elapsed = const Duration(seconds: 8);
      tracker.update(track: track, status: PlayerStatus.failed);
      tracker.skipActive();
      await tracker.flush();
      expect(writes, hasLength(1));
      expect(writes.single.event.listenedMs, 5000);
      expect(writes.single.event.qualified, isFalse);
      expect(writes.single.event.skipped, isFalse);
      expect(writes.single.event.sessionEnded, isTrue);
    },
  );

  test('a terminal skip updates the qualified session listened time', () async {
    final writes = <PlaybackHistoryWrite>[];
    final tracker = _tracker(writes);
    await tracker.setEnabled(true);
    final track = _track(duration: const Duration(milliseconds: 500));

    tracker.update(track: track, status: PlayerStatus.playing);
    await _waitUntil(() => writes.isNotEmpty);
    final qualifiedMs = writes.single.event.listenedMs;
    await Future<void>.delayed(const Duration(milliseconds: 80));

    tracker.update(track: track, status: PlayerStatus.stopped);
    await _waitUntil(() => writes.length == 2);

    expect(writes.last.event.sessionId, writes.first.event.sessionId);
    expect(writes.last.event.listenedMs, greaterThan(qualifiedMs));
    expect(writes.last.event.completed, isFalse);
    expect(writes.last.isInitialQualification, isFalse);

    await tracker.dispose();
  });

  testWidgets('position ticks keep one qualification timer', (tester) async {
    final writes = <PlaybackHistoryWrite>[];
    var now = Duration.zero;
    var timerCount = 0;
    final tracker = QualifiedPlaybackHistoryTracker(
      onWrite: (write) async => writes.add(write),
      monotonicClock: () => now,
      timerFactory: (duration, callback) {
        timerCount++;
        return Timer(duration, callback);
      },
    );
    addTearDown(tracker.dispose);
    await tracker.setEnabled(true);
    final track = _track(duration: const Duration(minutes: 3));
    tracker.update(track: track, status: PlayerStatus.playing);

    for (var index = 0; index < 119; index++) {
      now += const Duration(milliseconds: 250);
      await tester.pump(const Duration(milliseconds: 250));
      tracker.update(track: track, status: PlayerStatus.playing);
    }
    expect(writes, isEmpty);
    expect(timerCount, 1);

    now += const Duration(milliseconds: 250);
    await tester.pump(const Duration(milliseconds: 250));
    expect(writes, hasLength(1));
    expect(writes.single.event.listenedMs, 30000);
    expect(timerCount, 1);
    await tracker.dispose();
  });

  test(
    'checkpoints retain one session across New Year and a native repeat starts another',
    () async {
      final writes = <PlaybackHistoryWrite>[];
      final start = DateTime(2026, 12, 31, 23, 59, 25);
      var elapsed = Duration.zero;
      var ids = 0;
      final tracker = QualifiedPlaybackHistoryTracker(
        monotonicClock: () => elapsed,
        wallClock: () => start.add(elapsed),
        sessionIdFactory: () => 'session-${++ids}',
        onWrite: (write) async => writes.add(write),
      );
      addTearDown(tracker.dispose);
      await tracker.setEnabled(true);
      final track = _track(duration: const Duration(minutes: 2));
      tracker.update(
        track: track,
        status: PlayerStatus.playing,
        nativeRepeatCount: 0,
      );
      elapsed = const Duration(seconds: 31);
      await tracker.flush(); // Database snapshot for a backup.
      elapsed = const Duration(seconds: 34);
      tracker.update(track: track, status: PlayerStatus.loading);
      elapsed = const Duration(seconds: 42);
      tracker.update(track: track, status: PlayerStatus.playing);
      elapsed = const Duration(seconds: 50);
      tracker.update(
        track: track,
        status: PlayerStatus.playing,
        nativeRepeatCount: 1,
      );
      elapsed = const Duration(seconds: 80);
      tracker.update(
        track: track,
        status: PlayerStatus.playing,
        nativeRepeatCount: 1,
      );
      await tracker.flush();

      expect(writes.map((write) => write.event.sessionId), [
        'session-1',
        'session-1',
        'session-1',
        'session-2',
      ]);
      expect(writes.map((write) => write.event.listenedMs), [
        31000,
        34000,
        42000,
        30000,
      ]);
      expect(writes.map((write) => write.event.startedAt.year), [
        2026,
        2026,
        2026,
        2027,
      ]);
      expect(writes[2].event.completed, isTrue);
      expect(
        writes.where((write) => write.isInitialQualification),
        hasLength(2),
      );
    },
  );

  testWidgets('changed duration reschedules the qualification deadline', (
    tester,
  ) async {
    final writes = <PlaybackHistoryWrite>[];
    var now = Duration.zero;
    final scheduledDelays = <Duration>[];
    final tracker = QualifiedPlaybackHistoryTracker(
      onWrite: (write) async => writes.add(write),
      monotonicClock: () => now,
      timerFactory: (duration, callback) {
        scheduledDelays.add(duration);
        return Timer(duration, callback);
      },
    );
    addTearDown(tracker.dispose);
    await tracker.setEnabled(true);
    tracker.update(
      track: _track(duration: const Duration(minutes: 3)),
      status: PlayerStatus.playing,
    );
    now = const Duration(seconds: 2);
    await tester.pump(const Duration(seconds: 2));
    tracker.update(
      track: _track(duration: const Duration(seconds: 10)),
      status: PlayerStatus.playing,
    );
    expect(scheduledDelays, [
      const Duration(seconds: 30),
      const Duration(seconds: 2),
    ]);
    now = const Duration(seconds: 4);
    await tester.pump(const Duration(seconds: 2));
    expect(writes, hasLength(1));
    expect(writes.single.event.listenedMs, 4000);
    expect(writes.single.event.durationMs, 10000);
    await tracker.dispose();
  });

  testWidgets(
    'pause cancels the stable timer and resume excludes paused time',
    (tester) async {
      final writes = <PlaybackHistoryWrite>[];
      var now = Duration.zero;
      final scheduledDelays = <Duration>[];
      final tracker = QualifiedPlaybackHistoryTracker(
        onWrite: (write) async => writes.add(write),
        monotonicClock: () => now,
        timerFactory: (duration, callback) {
          scheduledDelays.add(duration);
          return Timer(duration, callback);
        },
      );
      addTearDown(tracker.dispose);
      await tracker.setEnabled(true);
      final track = _track(duration: const Duration(seconds: 10));
      tracker.update(track: track, status: PlayerStatus.playing);
      now = const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
      tracker.update(track: track, status: PlayerStatus.paused);
      now = const Duration(seconds: 11);
      await tester.pump(const Duration(seconds: 10));
      expect(writes, hasLength(1));
      expect(writes.single.event.listenedMs, 1000);
      expect(writes.single.event.qualified, isFalse);

      tracker.update(track: track, status: PlayerStatus.playing);
      expect(scheduledDelays, [
        const Duration(seconds: 4),
        const Duration(seconds: 3),
      ]);
      now = const Duration(seconds: 14);
      await tester.pump(const Duration(seconds: 3));
      expect(writes, hasLength(2));
      expect(writes.last.event.listenedMs, 4000);
      expect(writes.last.event.qualified, isTrue);
      await tracker.dispose();
    },
  );
}

QualifiedPlaybackHistoryTracker _tracker(
  List<PlaybackHistoryWrite> writes, {
  String Function()? sessionIdFactory,
}) {
  return QualifiedPlaybackHistoryTracker(
    onWrite: (write) async => writes.add(write),
    sessionIdFactory: sessionIdFactory ?? () => 'session',
  );
}

PlaybackHistoryTrack _track({required Duration duration}) {
  return PlaybackHistoryTrack(
    logicalKey: 'remote:queue:0',
    trackId: 'abcdefghijk',
    videoId: 'abcdefghijk',
    title: 'Track',
    artists: const ['Artist'],
    artistBrowseIds: const ['UC-artist'],
    album: 'Album',
    albumBrowseId: 'MPREb_album',
    releaseYear: 1999,
    thumbnailUrl: 'https://example.test/art.jpg',
    duration: duration,
    source: PlaybackEventSource.streaming,
  );
}

Future<void> _waitUntil(bool Function() predicate) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    if (predicate()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Timed out waiting for the qualified playback write.');
}
