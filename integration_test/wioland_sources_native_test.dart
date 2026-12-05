import 'dart:convert';
import 'dart:io';

import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_extension_resolver.dart';
import 'package:bstream_music/services/audio_sources/audio_source_policy.dart';
import 'package:bstream_music/services/audio_sources/bounded_audio_http_transport.dart';
import 'package:bstream_music/services/audio_sources/flac_stream_info.dart';
import 'package:bstream_music/services/audio_sources/monochrome_audio_source.dart';
import 'package:bstream_music/services/audio_sources/wio_land_audio_sources.dart';
import 'package:bstream_music/services/downloader/http_audio_transfer.dart';
import 'package:bstream_music/services/player/just_audio_player_service.dart';
import 'package:bstream_music/services/player/player_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/wioland_fixture_transport.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const fixtureBase = String.fromEnvironment('BSTREAM_FLAC_FIXTURES_URL');
  const testLive = bool.fromEnvironment('BSTREAM_TEST_LIVE_WIOLAND');

  testWidgets(
    'WioLand Android settings, resolver, fallback and FLAC output',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final transport = WioLandFixtureTransport();
      final resolver = AudioExtensionResolver(transport: transport);
      final container = ProviderContainer();
      final directory = await Directory.systemTemp.createTemp('wioland-native');
      final player = JustAudioPlayerService();
      final report = <Map<String, Object?>>[];
      try {
        final extensions = await resolver.loadSources(wioFixtureCatalog);
        expect(extensions.length, 4);
        final group = extensions.first;
        expect(group.protocol, AudioExtensionProtocol.wiochordLossless);
        final mono = extensions[1];
        final controller = container.read(settingsControllerProvider.notifier);
        await container.read(settingsControllerProvider.future);
        // Validate upgrades from an older installation that only had Monochrome.
        final legacyMonoUri = mono.manifestUri.replace(path: '/');
        await controller.addAudioExtension(
          mono.copyWith(enabled: false, manifestUri: legacyMonoUri),
        );
        await controller.addAudioExtensions(extensions);
        final settings = container
            .read(settingsControllerProvider)
            .requireValue;
        expect(settings.audioExtensions, hasLength(4));
        expect(
          settings.audioExtensions
              .singleWhere((entry) => entry.id == mono.id)
              .enabled,
          isFalse,
        );
        expect(
          settings.audioExtensions
              .singleWhere((entry) => entry.id == mono.id)
              .manifestUri,
          legacyMonoUri,
        );
        await controller.setAudioExtensionEnabled(legacyMonoUri, true);
        await controller.setWifiAudioQuality(
          AudioQualityProfile.high,
          sourcePreference: AudioSourcePreference.audioExtension(
            group.manifestUri,
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        final restored = prefs
            .getStringList('settings.audioExtensions')!
            .map((value) => AudioExtension.fromJson(jsonDecode(value))!)
            .toList();
        expect(restored, hasLength(4));
        expect(
          restored.singleWhere((entry) => entry.id == group.id).memberUris,
          hasLength(3),
        );
        expect(
          restored.singleWhere((entry) => entry.id == group.id).memberUris,
          contains(legacyMonoUri),
        );
        final configured = container
            .read(settingsControllerProvider)
            .requireValue;
        expect(
          configured.wifiAudioSourcePreference.preferredExtensionUri,
          group.manifestUri,
        );

        final files = {
          AudioExtensionProtocol.monochrome: '16.flac',
          AudioExtensionProtocol.pencariMusic: '24.flac',
          AudioExtensionProtocol.internetArchive: '24-192.flac',
        };
        for (final extension in restored.where(
          (entry) => files.containsKey(entry.protocol),
        )) {
          final resolution = await resolver.findUpgrade(
            wioFixtureTrack,
            extensions: restored,
            preferredManifestUri: extension.manifestUri,
          );
          expect(resolution, isNotNull);
          expect(
            await resolver.findUpgrade(
              wioFixtureTrack,
              extensions: restored,
              preferredManifestUri: extension.manifestUri,
              forDownload: true,
            ),
            same(resolution),
          );

          final fixture = files[extension.protocol]!;
          final uri = Uri.parse('$fixtureBase/$fixture');
          final destination = File('${directory.path}/$fixture');
          final downloaded = await HttpAudioTransfer().download(
            uri: uri,
            destination: destination,
          );
          final input = await downloaded.file.open();
          final info = FlacStreamInfo.fromPrefix(
            await input.read(FlacStreamInfo.prefixLength),
          )!;
          await input.close();
          expect(info.bitDepth, resolution!.bitDepth);
          expect(info.sampleRate, resolution.sampleRate);
          final duration = Duration(
            microseconds: info.sampleCount * 1000000 ~/ info.sampleRate,
          );
          await player.setVolume(0);
          await player.playRemoteSource(
            RemotePlaybackSource(
              track: wioFixtureTrack.copyWith(
                id: extension.id,
                duration: duration,
                streamExtension: 'flac',
                streamMimeType: 'audio/flac',
                streamBitDepth: info.bitDepth,
                streamSampleRate: info.sampleRate,
                streamChannels: info.channels,
              ),
              uri: uri,
              queueEntryId: extension.id,
              isOnlyLogicalQueueItem: true,
            ),
          );
          final timer = Stopwatch()..start();
          while (player.currentSnapshot.status != PlayerStatus.playing ||
              player.currentSnapshot.position <
                  const Duration(milliseconds: 150)) {
            if (timer.elapsed > const Duration(seconds: 20)) {
              fail('FLAC did not play: ${extension.protocol.name}');
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          expect(player.currentSnapshot.errorMessage, isNull);
          report.add({
            'source': extension.protocol.name,
            'bits': info.bitDepth,
            'sampleRate': info.sampleRate,
            'downloadBytes': downloaded.length,
            'nativePlayback': true,
          });
          await player.stop();
          await destination.delete();
        }
        transport.monoUnavailable = true;
        transport.pencariRestricted = true;
        final fallback = await resolver.findUpgrade(
          wioFixtureTrack,
          extensions: restored,
          preferredManifestUri: group.manifestUri,
          allowCached: false,
        );
        expect(fallback?.sampleRate, 192000);
        expect(
          Uri.parse(fallback!.streamUrl).pathSegments.last,
          '04 Signal.flac',
        );
        report.add({
          'source': 'wiochordLossless',
          'fallback': 'internetArchive',
          'sampleRate': fallback.sampleRate,
        });
        // ignore: avoid_print
        print('WIOLAND_ANDROID_OK: ${jsonEncode(report)}');
      } finally {
        await player.dispose();
        container.dispose();
        await resolver.dispose();
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isAndroid || fixtureBase.isEmpty,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'imports the current public WioLand manifest on Android',
    (tester) async {
      final resolver = AudioExtensionResolver();
      final transport = IoBoundedAudioHttpTransport();
      try {
        final sources = await resolver.loadSources(
          'https://raw.githubusercontent.com/Wiojelt/WioLand/main/bitchord/manifest.json',
        );
        expect(
          sources.map((entry) => entry.protocol),
          containsAll([
            AudioExtensionProtocol.wiochordLossless,
            AudioExtensionProtocol.monochrome,
            AudioExtensionProtocol.pencariMusic,
            AudioExtensionProtocol.internetArchive,
          ]),
        );
        final statuses = <String, Object>{};
        // Read-only public search connectivity check, no copyrighted audio or
        // credentials; provider unavailability is not a local parser failure.
        for (final source in sources) {
          const query = 'BStream deterministic synthetic QA nonexistent track';
          final uri = switch (source.protocol) {
            AudioExtensionProtocol.monochrome =>
              MonochromeAudioSource.searchUri(source.manifestUri, query),
            AudioExtensionProtocol.pencariMusic =>
              PencariMusicAudioSource.searchUri(source.manifestUri, query),
            AudioExtensionProtocol.internetArchive =>
              InternetArchiveAudioSource.searchUri(source.manifestUri, query),
            _ => null,
          };
          if (uri == null) continue;
          try {
            final response = await transport.get(
              uri,
              timeout: const Duration(seconds: 8),
              headers: const {
                'Accept': 'application/json',
                'Accept-Encoding': 'identity',
              },
            );
            final location = response.headers['location'];
            final target = location == null ? null : uri.resolve(location);
            BoundedAudioHttpResponse? redirected;
            if (target != null &&
                source.protocol == AudioExtensionProtocol.pencariMusic &&
                PencariMusicAudioSource.allowsMetadataRedirect(uri, target) &&
                audioExtensionHttpsUri(target.toString()) != null) {
              redirected = await transport.get(
                target,
                timeout: const Duration(seconds: 8),
                headers: const {
                  'Accept': 'application/json',
                  'Accept-Encoding': 'identity',
                },
              );
            }
            statuses[source.protocol.name] = target == null
                ? response.statusCode
                : {
                    'status': response.statusCode,
                    'targetHost': target.host,
                    'sameOrigin':
                        target.scheme == 'https' && target.origin == uri.origin,
                    if (redirected != null)
                      'redirectedStatus': redirected.statusCode,
                  };
          } on Exception {
            statuses[source.protocol.name] = 'unavailable';
          }
        }
        // ignore: avoid_print
        print(
          'WIOLAND_LIVE_IMPORT_OK: ${jsonEncode({'modules': sources.map((source) => source.protocol.name).toList(), 'searchStatus': statuses})}',
        );
      } finally {
        await resolver.dispose();
        await transport.close();
      }
    },
    skip: !Platform.isAndroid || !testLive,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'streams and downloads an actual openly licensed Archive FLAC',
    (tester) async {
      // Skyline Mirage by Artificial.Music, published with CC BY 4.0 at
      // https://archive.org/details/SRS19907. Unmodified audio, no account.
      const track = TrackInfo(
        id: 'archive-qa-SRS19907',
        title: 'Skyline Mirage',
        artist: 'Artificial.Music',
        url: 'https://archive.org/details/SRS19907',
        duration: Duration(milliseconds: 198630),
      );
      final resolver = AudioExtensionResolver();
      final directory = await Directory.systemTemp.createTemp(
        'archive-live-flac',
      );
      final player = JustAudioPlayerService();
      try {
        final sources = await resolver.loadSources('https://archive.org');
        final audio = await resolver.findUpgrade(track, extensions: sources);
        expect(
          audio,
          isNotNull,
          reason: 'The open recording must match its public file metadata',
        );
        expect(audio!.bitDepth, 24);
        final uri = Uri.parse(audio.streamUrl);
        expect(uri.path, contains('SRS19907'));
        await player.setVolume(0);
        final countdown = Stopwatch()..start();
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
          if (countdown.elapsed > const Duration(seconds: 40)) {
            fail('Archive FLAC did not start');
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        final startupMs = countdown.elapsedMilliseconds;
        await player.stop();
        final result =
            await HttpAudioTransfer(
              totalTimeout: const Duration(minutes: 2),
            ).download(
              uri: uri,
              destination: File('${directory.path}/skyline.flac'),
              headers: audio.httpHeaders ?? const {},
              expectedContentLength: audio.contentLength,
            );
        final reader = await result.file.open();
        final info = FlacStreamInfo.fromPrefix(
          await reader.read(FlacStreamInfo.prefixLength),
        )!;
        await reader.close();
        expect(info.bitDepth, audio.bitDepth);
        expect(info.sampleRate, audio.sampleRate);
        expect(result.length, 41580544);
        // ignore: avoid_print
        print(
          'WIOLAND_ARCHIVE_LIVE_OK: ${jsonEncode({'bits': info.bitDepth, 'sampleRate': info.sampleRate, 'bytes': result.length, 'startupMs': startupMs})}',
        );
      } finally {
        await player.dispose();
        await resolver.dispose();
        await directory.delete(recursive: true);
      }
    },
    skip: !Platform.isAndroid || !testLive,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
