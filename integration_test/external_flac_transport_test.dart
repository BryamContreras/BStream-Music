import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/services/audio_sources/flac_stream_info.dart';
import 'package:bstream_music/services/downloader/http_audio_transfer.dart';
import 'package:bstream_music/services/player/just_audio_player_service.dart';
import 'package:bstream_music/services/player/player_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:just_audio/just_audio.dart';

/// On Android, supply generated fixtures via a loopback URL (adb reverse).
/// See tool/generate_flac_transport_fixtures.py. No external catalog/account
/// or copyrighted media is involved in this test.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const fixtureBase = String.fromEnvironment('BSTREAM_FLAC_FIXTURES_URL');

  testWidgets(
    'large external FLAC downloads and native streaming',
    (tester) async {
      final directory = await Directory.systemTemp.createTemp('flac-transport');
      final report = <Map<String, Object?>>[];
      try {
        for (final bits in [16, 24]) {
          final fixture = File('${directory.path}/$bits.flac');
          final fixtureUrl = Uri.parse('$fixtureBase/$bits.flac');
          await HttpAudioTransfer().download(
            uri: fixtureUrl,
            destination: fixture,
          );
          final length = await fixture.length();
          expect(length, greaterThan(30 * 1000 * 1000));
          final reader = await fixture.open();
          final info = FlacStreamInfo.fromPrefix(
            await reader.read(FlacStreamInfo.prefixLength),
          )!;
          await reader.close();
          expect(info.bitDepth, bits);
          final duration = Duration(
            microseconds: info.sampleCount * 1000000 ~/ info.sampleRate,
          );
          final digest = await sha256.bind(fixture.openRead()).first;
          final origin = await _FixtureOrigin.start(fixture, duration);
          try {
            // Compare the old mandatory 4 MiB strategy with a continuous GET.
            // A real FLAC entity and identical simulated response latency make
            // this a controlled test rather than an Internet speed claim.
            for (final segmented in [true, false]) {
              final destination = File('${directory.path}/copy-$bits.flac');
              origin.requests.clear();
              var progressEvents = 0;
              final clock = Stopwatch()..start();
              await HttpAudioTransfer().download(
                uri: origin.uri('/download.flac'),
                destination: destination,
                expectedContentLength: length,
                rangePlan: segmented
                    ? HttpAudioRangePlan(
                        totalBytes: length,
                        maximumChunkBytes: 4 * 1024 * 1024,
                        transport: HttpAudioRangeTransport.header,
                      )
                    : null,
                onProgress: (_) => progressEvents++,
              );
              clock.stop();
              expect(await sha256.bind(destination.openRead()).first, digest);
              expect(origin.requests.length, segmented ? greaterThan(1) : 1);
              report.add({
                'bits': bits,
                'bytes': length,
                'mode': segmented ? 'old blocks' : 'continuous',
                'ms': clock.elapsedMilliseconds,
                'requests': origin.requests.length,
                'progressEvents': progressEvents,
              });
              await destination.delete();
            }

            final recovered = File('${directory.path}/recover-$bits.flac');
            origin.requests.clear();
            final result =
                await HttpAudioTransfer(
                  idleTimeout: const Duration(milliseconds: 350),
                  retryDelay: const Duration(milliseconds: 20),
                ).download(
                  uri: origin.uri('/interrupt.flac'),
                  destination: recovered,
                  expectedContentLength: length,
                );
            expect(result.resumed, isTrue);
            expect(result.attempts, 2);
            expect(await sha256.bind(recovered.openRead()).first, digest);
            expect(origin.requests.last, startsWith('bytes='));
            report.add({'bits': bits, 'resumedRange': origin.requests.last});
            await recovered.delete();

            final sourceUri = origin.uri('/stream.flac');
            if (bits == 24) {
              final old = AudioPlayer(
                useProxyForRequestHeaders: false,
                audioLoadConfiguration: const AudioLoadConfiguration(
                  androidLoadControl: AndroidLoadControl(
                    minBufferDuration: Duration(seconds: 6),
                    maxBufferDuration: Duration(seconds: 24),
                    bufferForPlaybackDuration: Duration(seconds: 5),
                    bufferForPlaybackAfterRebufferDuration: Duration(
                      seconds: 5,
                    ),
                    prioritizeTimeOverSizeThresholds: true,
                    backBufferDuration: Duration(seconds: 1),
                  ),
                ),
              );
              try {
                await old.setVolume(0);
                final clock = Stopwatch()..start();
                await old.setAudioSource(AudioSource.uri(sourceUri));
                unawaited(old.play());
                await _until(
                  () => old.position > const Duration(milliseconds: 100),
                );
                report.add({
                  'bits': bits,
                  'oldStartupMs': clock.elapsedMilliseconds,
                });
              } finally {
                await old.dispose();
              }
            }
            final service = JustAudioPlayerService();
            try {
              await service.setVolume(0);
              final clock = Stopwatch()..start();
              await service.playRemoteSource(
                RemotePlaybackSource(
                  track: TrackInfo(
                    id: 'synthetic-$bits',
                    title: 'Synthetic FLAC $bits',
                    artist: 'BStream QA',
                    url: 'https://example.invalid/$bits',
                    duration: duration,
                    streamExtension: 'flac',
                    streamMimeType: 'audio/flac',
                    streamBitDepth: bits,
                    streamSampleRate: info.sampleRate,
                    streamChannels: info.channels,
                  ),
                  uri: sourceUri,
                  queueEntryId: 'qa-$bits',
                  isOnlyLogicalQueueItem: true,
                ),
              );
              await _until(
                () =>
                    service.currentSnapshot.status == PlayerStatus.playing &&
                    service.currentSnapshot.position >
                        const Duration(milliseconds: 100),
              );
              final startup = clock.elapsedMilliseconds;
              await service.seek(const Duration(seconds: 12));
              await _until(
                () =>
                    service.currentSnapshot.status == PlayerStatus.playing &&
                    !service.currentSnapshot.isBuffering &&
                    service.currentSnapshot.position >
                        const Duration(milliseconds: 12100),
              );
              expect(service.currentSnapshot.errorMessage, isNull);
              report.add({'bits': bits, 'startupMs': startup, 'seekOk': true});
            } finally {
              await service.dispose();
            }
          } finally {
            await origin.server.close(force: true);
          }
        }
        // ignore: avoid_print
        print('EXTERNAL_FLAC_TRANSPORT_OK: ${jsonEncode(report)}');
      } finally {
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isAndroid || fixtureBase.isEmpty,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<void> _until(bool Function() condition) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > const Duration(seconds: 30)) {
      fail('Native FLAC playback did not advance');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

class _FixtureOrigin {
  _FixtureOrigin(this.server, this.file, this.duration);
  final HttpServer server;
  final File file;
  final Duration duration;
  final requests = <String?>[];
  bool interrupted = false;

  static Future<_FixtureOrigin> start(File file, Duration duration) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final origin = _FixtureOrigin(server, file, duration);
    server.listen((request) => unawaited(origin._serve(request)));
    return origin;
  }

  Uri uri(String path) => Uri.http('127.0.0.1:${server.port}', path);

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    try {
      final length = await file.length();
      final range = request.headers.value(HttpHeaders.rangeHeader);
      requests.add(range);
      final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range ?? '');
      final start = match == null ? 0 : int.parse(match.group(1)!);
      final end = match == null || match.group(2)!.isEmpty
          ? length - 1
          : math.min(length - 1, int.parse(match.group(2)!));
      response
        ..bufferOutput = false
        ..statusCode = match == null ? 200 : 206
        ..contentLength = end - start + 1
        ..headers.contentType = ContentType('audio', 'flac')
        ..headers.set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..headers.set(HttpHeaders.etagHeader, '"qa-$length"');
      if (match != null) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$length',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (request.uri.path == '/interrupt.flac' && !interrupted) {
        interrupted = true;
        await response.addStream(file.openRead(0, 1024 * 1024 + 10000));
        await response.flush();
        await Future<void>.delayed(const Duration(seconds: 1));
        await response.close();
      } else if (request.uri.path == '/stream.flac') {
        final bytesPerSecond = length / duration.inMicroseconds * 1000000 * 1.5;
        await for (final chunk in file.openRead(start, end + 1)) {
          response.add(chunk);
          await response.flush();
          await Future<void>.delayed(
            Duration(
              microseconds: (chunk.length / bytesPerSecond * 1000000).round(),
            ),
          );
        }
        await response.close();
      } else {
        await response.addStream(file.openRead(start, end + 1));
        await response.close();
      }
    } on Object {
      // The interruption/seek/disposal intentionally closes an active socket.
      try {
        await response.close();
      } on Object {
        // The socket may already have been closed by the reader.
      }
    }
  }
}
