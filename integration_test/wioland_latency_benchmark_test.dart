import 'dart:convert';
import 'dart:io';

import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_extension_resolver.dart';
import 'package:bstream_music/services/audio_sources/bounded_audio_http_transport.dart';
import 'package:bstream_music/services/audio_sources/flac_stream_info.dart';
import 'package:bstream_music/services/audio_sources/monochrome_audio_source.dart';
import 'package:bstream_music/services/downloader/http_audio_transfer.dart';
import 'package:bstream_music/services/jiosaavn/jiosaavn_recording_matcher.dart';
import 'package:bstream_music/services/player/just_audio_player_service.dart';
import 'package:bstream_music/services/player/player_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Opt-in real-network timing on an Android debug build; never required by CI.
/// Fixtures are openly licensed by the recording artists (CC BY 4.0):
/// Carefree and At Rest by Kevin MacLeod (incompetech.com), plus
/// Skyline Mirage and Meadows in the Sky by Artificial.Music on archive.org.
/// Only exact verified matches are streamed or downloaded. No credentials,
/// parallel media downloads, or modified rate limits are used.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const live = bool.fromEnvironment('BSTREAM_TEST_WIOLAND_LATENCY');
  const prefixCompare = bool.fromEnvironment(
    'BSTREAM_TEST_WIOLAND_PREFIX_COMPARE',
  );
  const extended = bool.fromEnvironment('BSTREAM_WIOLAND_EXTENDED_BENCHMARK');
  const downloadSeconds = int.fromEnvironment(
    'BSTREAM_WIOLAND_DOWNLOAD_SECONDS',
    defaultValue: 180,
  );
  const catalog =
      'https://raw.githubusercontent.com/Wiojelt/WioLand/main/bitchord/manifest.json';
  const care = TrackInfo(
    id: 'cc-carefree',
    title: 'Carefree',
    artist: 'Kevin MacLeod',
    url:
        'https://www.incompetech.com/music/royalty-free/index.html?isrc=USUAN1400037',
    duration: Duration(seconds: 205),
  );
  const rest = TrackInfo(
    id: 'cc-at-rest',
    title: 'At Rest',
    artist: 'Kevin MacLeod',
    url:
        'https://incompetech.com/music/royalty-free/index.html?isrc=USUAN1100748',
    duration: Duration(seconds: 207),
  );
  const monkeys = TrackInfo(
    id: 'cc-monkeys',
    title: 'Monkeys Spinning Monkeys',
    artist: 'Kevin MacLeod',
    url:
        'https://incompetech.com/music/royalty-free/index.html?isrc=USUAN1400011',
    duration: Duration(seconds: 125),
  );
  const snitch = TrackInfo(
    id: 'cc-sneaky-snitch',
    title: 'Sneaky Snitch',
    artist: 'Kevin MacLeod',
    url:
        'https://www.incompetech.com/music/royalty-free/index.html?isrc=USUAN1100772',
    duration: Duration(seconds: 137),
  );
  const skyline = TrackInfo(
    id: 'cc-skyline-mirage',
    title: 'Skyline Mirage',
    artist: 'Artificial.Music',
    url: 'https://archive.org/details/SRS19907',
    duration: Duration(milliseconds: 198630),
  );
  const meadows = TrackInfo(
    id: 'cc-meadows',
    title: 'Meadows in the Sky',
    artist: 'Artificial.Music',
    url: 'https://archive.org/details/SRS13307',
    duration: Duration(milliseconds: 214050),
  );

  testWidgets(
    'measure WioLand real selection, streaming and downloads',
    (tester) async {
      final transport = _TimedTransport();
      final resolver = AudioExtensionResolver(transport: transport);
      final player = JustAudioPlayerService();
      final directory = await Directory.systemTemp.createTemp(
        'wioland-latency',
      );
      final reports = <Map<String, Object?>>[];
      try {
        final importClock = Stopwatch()..start();
        final sources = await resolver.loadSources(catalog);
        // ignore: avoid_print
        print(
          'WIOLAND_CATALOG_MS: ${importClock.elapsedMilliseconds} modules=${sources.length}',
        );
        var completed = 0;
        for (final protocol in [
          AudioExtensionProtocol.monochrome,
          AudioExtensionProtocol.pencariMusic,
          AudioExtensionProtocol.internetArchive,
        ]) {
          final matching = sources
              .where((source) => source.protocol == protocol)
              .toList();
          if (matching.isEmpty) continue;
          for (final track
              in protocol == AudioExtensionProtocol.internetArchive
                  ? [skyline, meadows]
                  : [
                      care,
                      rest,
                      if (extended) ...[monkeys, snitch],
                    ]) {
            transport.events.clear();
            final report = <String, Object?>{
              'source': protocol.name,
              'track': track.title,
            };
            final resolveClock = Stopwatch()..start();
            final audio = await resolver.findUpgrade(
              track,
              extensions: matching,
              allowCached: false,
            );
            report['lookupMs'] = resolveClock.elapsedMilliseconds;
            report['requests'] = List.of(transport.events);
            if (audio == null) {
              report['result'] = 'no verified match';
              reports.add(report);
              // ignore: avoid_print
              print('WIOLAND_LATENCY_RESULT: ${jsonEncode(report)}');
              continue;
            }
            report.addAll({
              'bits': audio.bitDepth,
              'sampleRate': audio.sampleRate,
              'expectedBytes': audio.contentLength,
            });
            final uri = Uri.parse(audio.streamUrl);
            try {
              await player.setVolume(0);
              final streamClock = Stopwatch()..start();
              await player.playRemoteSource(
                RemotePlaybackSource(
                  track: track.copyWith(
                    streamExtension: 'flac',
                    streamMimeType: 'audio/flac',
                    streamBitDepth: audio.bitDepth,
                    streamSampleRate: audio.sampleRate,
                    streamChannels: audio.channels,
                  ),
                  uri: uri,
                  httpHeaders: audio.httpHeaders,
                  queueEntryId: track.id,
                  isOnlyLogicalQueueItem: true,
                ),
              );
              while (player.currentSnapshot.status != PlayerStatus.playing ||
                  player.currentSnapshot.position <
                      const Duration(milliseconds: 150)) {
                if (streamClock.elapsed > const Duration(seconds: 45)) {
                  throw const FormatException('stream start timed out');
                }
                await Future<void>.delayed(const Duration(milliseconds: 50));
              }
              report['startupMs'] = streamClock.elapsedMilliseconds;
              final startPosition = player.currentSnapshot.position;
              var bufferingSamples = 0;
              final steadyClock = Stopwatch()..start();
              while (steadyClock.elapsed < const Duration(seconds: 8)) {
                await Future<void>.delayed(const Duration(milliseconds: 250));
                if (player.currentSnapshot.isBuffering) bufferingSamples++;
              }
              report['steadyPlaybackMs'] = steadyClock.elapsedMilliseconds;
              report['steadyAudioAdvanceMs'] =
                  (player.currentSnapshot.position - startPosition)
                      .inMilliseconds;
              report['bufferingSamples250ms'] = bufferingSamples;
            } on Exception catch (error) {
              report['streamError'] = error.runtimeType.toString();
            } finally {
              await player.stop();
            }
            final warmClock = Stopwatch()..start();
            final downloadAudio = await resolver.findUpgrade(
              track,
              extensions: matching,
              forDownload: true,
            );
            report['downloadLookupMs'] = warmClock.elapsedMilliseconds;
            if (downloadAudio != null) {
              final dest = File(
                '${directory.path}/${protocol.name}-${track.id}.flac',
              );
              final downloadClock = Stopwatch()..start();
              int? firstBytesMs;
              var progressEvents = 0;
              try {
                final result =
                    await HttpAudioTransfer(
                      totalTimeout: const Duration(seconds: downloadSeconds),
                    ).download(
                      uri: Uri.parse(downloadAudio.streamUrl),
                      destination: dest,
                      headers: downloadAudio.httpHeaders ?? const {},
                      expectedContentLength: downloadAudio.contentLength,
                      onProgress: (progress) {
                        progressEvents++;
                        if (progress.transferredBytes > 0) {
                          firstBytesMs ??= downloadClock.elapsedMilliseconds;
                        }
                      },
                    );
                final ms = downloadClock.elapsedMilliseconds;
                final reader = await result.file.open();
                final info = FlacStreamInfo.fromPrefix(
                  await reader.read(FlacStreamInfo.prefixLength),
                );
                await reader.close();
                expect(info?.bitDepth, downloadAudio.bitDepth);
                expect(info?.sampleRate, downloadAudio.sampleRate);
                report.addAll({
                  'downloadMs': ms,
                  'firstSavedBytesMs': firstBytesMs,
                  'bytes': result.length,
                  'mbps': result.length * 8 / ms / 1000,
                  'attempts': result.attempts,
                  'progressEvents': progressEvents,
                });
                completed++;
              } on Exception catch (error) {
                report['downloadError'] = error.runtimeType.toString();
                if (error is HttpAudioTransferException) {
                  report['downloadFailureKind'] = error.kind.name;
                }
                report['downloadMs'] = downloadClock.elapsedMilliseconds;
                report['firstSavedBytesMs'] = firstBytesMs;
                final partial = HttpAudioTransfer.partialFileFor(dest);
                report['partialBytes'] = await partial.exists()
                    ? await partial.length()
                    : 0;
              }
            }
            reports.add(report);
            // ignore: avoid_print
            print('WIOLAND_LATENCY_RESULT: ${jsonEncode(report)}');
            if (protocol != AudioExtensionProtocol.internetArchive &&
                report['bytes'] != null) {
              break;
            }
          }
        }
        // Measure the automatic Wiochord decision independently of a particular
        // provider's native startup; this is what the normal automatic mode adds.
        transport.events.clear();
        final group = sources
            .where(
              (item) =>
                  item.protocol == AudioExtensionProtocol.wiochordLossless,
            )
            .firstOrNull;
        if (group != null) {
          final clock = Stopwatch()..start();
          final selected = await resolver.findUpgrade(
            skyline,
            extensions: sources,
            preferredManifestUri: group.manifestUri,
            allowCached: false,
          );
          // ignore: avoid_print
          print(
            'WIOLAND_GROUP_RESULT: ${jsonEncode({'lookupMs': clock.elapsedMilliseconds, 'verified': selected != null, 'bits': selected?.bitDepth, 'sampleRate': selected?.sampleRate, 'requests': transport.events})}',
          );
        }
        expect(
          completed,
          greaterThan(0),
          reason: 'At least one open recording must finish',
        );
        // ignore: avoid_print
        print('WIOLAND_BENCHMARK_DONE: ${jsonEncode(reports)}');
      } finally {
        await player.dispose();
        await resolver.dispose();
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isAndroid || !live,
    timeout: const Timeout(Duration(minutes: 20)),
  );

  testWidgets(
    'compare standard Monochrome FLAC prefix requests',
    (tester) async {
      // Both requests read only STREAMINFO (42 bytes). This is a normal media
      // capability check, not a segmented download or a throughput workaround.
      final transport = IoBoundedAudioHttpTransport();
      final report = <Map<String, Object?>>[];
      final base = Uri.parse('https://tracks.monochrome.st');
      const matcher = JioSaavnRecordingMatcher();
      try {
        final response = await transport.get(
          MonochromeAudioSource.searchUri(base, 'carefree kevin macleod'),
          timeout: const Duration(seconds: 8),
          headers: const {
            'Accept': 'application/json',
            'Accept-Encoding': 'identity',
          },
        );
        final candidates = matcher.rankedMatches(
          care,
          MonochromeAudioSource.parseSearch(
            jsonDecode(utf8.decode(response.body)),
          ),
        );
        if (candidates.isNotEmpty) {
          final uri = MonochromeAudioSource.streamUri(
            base,
            candidates.first.id,
          );
          for (final ranged in [false, true]) {
            final clock = Stopwatch()..start();
            final row = <String, Object?>{
              'mode': ranged ? 'Range prefix' : 'regular prefix',
            };
            try {
              final result = await transport.get(
                uri,
                maximumBytes: FlacStreamInfo.prefixLength,
                readPrefix: true,
                timeout: const Duration(seconds: 10),
                headers: {
                  'User-Agent': 'BStream-Music/1.3.1',
                  'Accept': 'audio/flac, application/octet-stream, */*',
                  'Accept-Encoding': 'identity',
                  if (ranged) 'Range': 'bytes=0-41',
                },
              );
              row['status'] = result.statusCode;
              row['prefixBytes'] = result.body.length;
              row['validFlacHeader'] =
                  FlacStreamInfo.fromPrefix(result.body) != null;
            } on Exception catch (error) {
              row['error'] = error.runtimeType.toString();
            }
            row['ms'] = clock.elapsedMilliseconds;
            report.add(row);
          }
        }
        // ignore: avoid_print
        print('WIOLAND_MONO_PREFIX_COMPARE: ${jsonEncode(report)}');
      } finally {
        await transport.close();
      }
    },
    skip: !Platform.isAndroid || !prefixCompare,
    timeout: const Timeout(Duration(minutes: 1)),
  );
}

class _TimedTransport implements BoundedAudioHttpTransport {
  final _delegate = IoBoundedAudioHttpTransport();
  final events = <Map<String, Object?>>[];

  @override
  Future<BoundedAudioHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maximumBytes = 512 * 1024,
    bool readPrefix = false,
    Duration? timeout,
  }) async {
    final clock = Stopwatch()..start();
    final phase = readPrefix
        ? 'flac-prefix'
        : uri.pathSegments.contains('search') ||
              uri.path.endsWith('advancedsearch.php')
        ? 'search'
        : uri.pathSegments.contains('metadata')
        ? 'item-metadata'
        : uri.pathSegments.contains('stream')
        ? 'stream-json'
        : 'catalog';
    // Hosts are sufficient for timing; never log signed URLs or query data.
    final event = <String, Object?>{'host': uri.host, 'phase': phase};
    try {
      final response = await _delegate.get(
        uri,
        headers: headers,
        maximumBytes: maximumBytes,
        readPrefix: readPrefix,
        timeout: timeout,
      );
      event['status'] = response.statusCode;
      return response;
    } on Exception catch (error) {
      event['error'] = error.runtimeType.toString();
      rethrow;
    } finally {
      event['ms'] = clock.elapsedMilliseconds;
      events.add(event);
    }
  }

  @override
  Future<void> close() => _delegate.close();
}
