import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_extension_resolver.dart';
import 'package:bstream_music/services/audio_sources/audio_source_policy.dart';
import 'package:bstream_music/services/audio_sources/bounded_audio_http_transport.dart';
import 'package:bstream_music/services/audio_sources/wio_land_audio_sources.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/wioland_fixture_transport.dart';

void main() {
  late WioLandFixtureTransport transport;
  late AudioExtensionResolver resolver;
  late List<AudioExtension> extensions;

  setUp(() async {
    transport = WioLandFixtureTransport();
    resolver = AudioExtensionResolver(transport: transport);
    extensions = await resolver.loadSources(wioFixtureCatalog);
  });
  tearDown(() => resolver.dispose());

  AudioExtension source(AudioExtensionProtocol protocol) =>
      extensions.singleWhere((entry) => entry.protocol == protocol);

  test('imports all four modules with distinct persisted identities', () {
    expect(extensions.map((entry) => entry.protocol), [
      AudioExtensionProtocol.wiochordLossless,
      AudioExtensionProtocol.monochrome,
      AudioExtensionProtocol.pencariMusic,
      AudioExtensionProtocol.internetArchive,
    ]);
    expect(extensions.map((entry) => entry.manifestUri).toSet().length, 4);
    expect(transport.requests.map((uri) => uri.path), [
      '/bitchord/manifest.json',
      '/bitchord/sources.json',
    ]);
    for (final entry in extensions) {
      final restored = AudioExtension.fromJson(
        jsonDecode(jsonEncode(entry.toJson())),
      )!;
      expect(restored.protocol, entry.protocol);
      expect(restored.manifestUri, entry.manifestUri);
      expect(restored.memberUris, entry.memberUris);
    }
    expect(
      source(AudioExtensionProtocol.wiochordLossless).memberUris,
      extensions.skip(1).map((entry) => entry.manifestUri),
    );
  });

  test(
    'automatic and aggregate choose the highest verified precision without duplicate hosts',
    () async {
      final group = source(AudioExtensionProtocol.wiochordLossless);
      final result = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: extensions,
        preferredManifestUri: group.manifestUri,
      );
      expect(result?.bitDepth, 24);
      expect(result?.sampleRate, 192000);
      expect(Uri.parse(result!.streamUrl).pathSegments.last, '04 Signal.flac');
      expect(
        transport.requests.where((uri) => uri.path == '/search/tracks'),
        hasLength(1),
      );
      expect(
        transport.requests.where((uri) => uri.path.startsWith('/download/')),
        hasLength(1),
      );
      final count = transport.requests.length;
      final download = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: extensions,
        forDownload: true,
      );
      expect(download, same(result));
      expect(transport.requests, hasLength(count));
    },
  );

  for (final forDownload in [false, true]) {
    test(
      'overlap remaining native sources only for aggregate streaming (download=$forDownload)',
      () async {
        final gated = _GatedWioLandTransport(holdPencari: true);
        final resolver = AudioExtensionResolver(transport: gated);
        addTearDown(resolver.dispose);
        final sources = await resolver.loadSources(wioFixtureCatalog);
        final pending = resolver.findUpgrade(
          wioFixtureTrack,
          extensions: sources,
          preferredManifestUri: sources.first.manifestUri,
          forDownload: forDownload,
        );
        try {
          await gated.pencariStarted.future.timeout(const Duration(seconds: 3));
          if (forDownload) {
            await Future<void>.delayed(Duration.zero);
            expect(gated.archiveStarted.isCompleted, isFalse);
          } else {
            // Archive's search starts even though Pencari is still waiting.
            // No wall-clock speed assertion depends on a busy CI runner.
            await gated.archiveStarted.future.timeout(
              const Duration(seconds: 3),
            );
          }
        } finally {
          gated.releasePencari.complete();
          final result = await pending;
          expect(result?.sampleRate, 192000);
        }
      },
    );
  }

  test('maximum first source does not speculate on other origins', () async {
    final gated = _GatedWioLandTransport(monoMaximum: true);
    final resolver = AudioExtensionResolver(transport: gated);
    addTearDown(resolver.dispose);
    final sources = await resolver.loadSources(wioFixtureCatalog);
    final result = await resolver.findUpgrade(
      wioFixtureTrack,
      extensions: sources,
      preferredManifestUri: sources.first.manifestUri,
    );
    expect(result?.sampleRate, 192000);
    expect(gated.pencariStarted.isCompleted, isFalse);
    expect(gated.archiveStarted.isCompleted, isFalse);
  });

  test('maximum result does not wait for or continue a slower peer', () async {
    final gated = _GatedWioLandTransport(
      holdArchive: true,
      pencariMaximum: true,
    );
    final resolver = AudioExtensionResolver(transport: gated);
    addTearDown(resolver.dispose);
    final sources = await resolver.loadSources(wioFixtureCatalog);
    final pending = resolver.findUpgrade(
      wioFixtureTrack,
      extensions: sources,
      preferredManifestUri: sources.first.manifestUri,
    );
    try {
      await gated.archiveStarted.future.timeout(const Duration(seconds: 3));
      final result = await pending.timeout(const Duration(seconds: 3));
      expect(result?.sampleRate, 192000);
      expect(Uri.parse(result!.streamUrl).host, 'media.example');
    } finally {
      gated.releaseArchive.complete();
      await pending;
    }
    await Future<void>.delayed(Duration.zero);
    expect(
      gated.requests.where((uri) => uri.path.startsWith('/metadata/')),
      isEmpty,
    );
  });

  test(
    'direct Pencari preference reads real FLAC header, ignores misleading advertised quality',
    () async {
      final pencari = source(AudioExtensionProtocol.pencariMusic);
      final result = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: extensions,
        preferredManifestUri: pencari.manifestUri,
      );
      expect(result?.streamUrl, 'https://media.example/pencari.flac');
      expect(result?.bitDepth, 24);
      expect(result?.sampleRate, 96000);
      expect(
        transport.requests.where((uri) => uri.host == 'archive.example'),
        isEmpty,
      );
      expect(
        transport.requests.where((uri) => uri.path.contains('/stream/')),
        hasLength(1),
      );
    },
  );

  test(
    'recovers from unavailable Monochrome and forbidden Pencari via the actual matching archive file',
    () async {
      transport.monoUnavailable = true;
      transport.pencariRestricted = true;
      final result = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: extensions,
      );
      expect(result?.sampleRate, 192000);
      expect(Uri.parse(result!.streamUrl).pathSegments.last, '04 Signal.flac');
      expect(
        transport.requests.where((uri) => uri.host == 'media.example'),
        isEmpty,
      );
      expect(
        transport.requests.where((uri) => uri.path.startsWith('/download/')),
        hasLength(1),
      );
    },
  );

  test(
    'rejects restricted, encrypted and wrong-duration streams without substituting another song',
    () async {
      transport.monoUnavailable = true;
      transport.pencariEncrypted = true;
      transport.archiveWrongDuration = true;
      expect(
        await resolver.findUpgrade(wioFixtureTrack, extensions: extensions),
        isNull,
      );
      expect(
        transport.requests.where((uri) => uri.host == 'media.example'),
        isEmpty,
      );
      transport.archiveRestricted = true;
      transport.requests.clear();
      expect(
        await resolver.findUpgrade(
          wioFixtureTrack,
          extensions: extensions,
          allowCached: false,
        ),
        isNull,
      );
      expect(
        transport.requests.where((uri) => uri.path.startsWith('/download/')),
        isEmpty,
      );
    },
  );

  test(
    'aggregate honors disabling or deleting members and download eligibility',
    () async {
      final group = source(AudioExtensionProtocol.wiochordLossless);
      final mono = source(AudioExtensionProtocol.monochrome);
      final pencari = source(AudioExtensionProtocol.pencariMusic);
      final archive = source(AudioExtensionProtocol.internetArchive);
      final enabled = [
        group,
        mono,
        pencari.copyWith(enabled: false),
        archive.copyWith(allowDownloads: false),
      ];
      final result = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: enabled,
        preferredManifestUri: group.manifestUri,
        forDownload: true,
      );
      expect(result?.sampleRate, 44100);
      expect(
        transport.requests.where(
          (uri) =>
              uri.host == 'stream.pencarimovie.com' ||
              uri.host == 'archive.example',
        ),
        isEmpty,
      );
      expect(
        const AudioSourcePreference.automatic().orderedExtensions([
          group,
        ], forDownload: false),
        isEmpty,
      );
      expect(
        await resolver.findUpgrade(wioFixtureTrack, extensions: [group]),
        isNull,
      );
    },
  );

  test('a no-download catalog protects every imported module', () async {
    final readOnly = AudioExtensionResolver(
      transport: WioLandFixtureTransport(allowDownloads: false),
    );
    addTearDown(readOnly.dispose);
    final sources = await readOnly.loadSources(wioFixtureCatalog);
    expect(sources, hasLength(4));
    expect(sources.every((entry) => !entry.allowDownloads), isTrue);
    expect(
      await readOnly.findUpgrade(
        wioFixtureTrack,
        extensions: sources,
        forDownload: true,
      ),
      isNull,
    );
  });

  test(
    'allows the actual Pencari service redirect, not an unrelated host',
    () async {
      final pencari = source(AudioExtensionProtocol.pencariMusic);
      transport.pencariRedirectHost = 'stream1.pencarimovie.com';
      final result = await resolver.findUpgrade(
        wioFixtureTrack,
        extensions: [pencari],
      );
      expect(result?.sampleRate, 96000);
      expect(
        transport.requests.where(
          (uri) => uri.host == 'stream1.pencarimovie.com',
        ),
        hasLength(2),
      );
      transport.requests.clear();
      transport.pencariRedirectHost = 'unrelated.example';
      expect(
        await resolver.findUpgrade(
          wioFixtureTrack,
          extensions: [pencari],
          allowCached: false,
        ),
        isNull,
      );
      expect(
        transport.requests.where((uri) => uri.host == 'unrelated.example'),
        isEmpty,
      );
    },
  );

  test(
    'Archive query uses searchable title and exact creator fields including 24-bit FLAC',
    () {
      final uri = InternetArchiveAudioSource.searchUri(
        Uri.parse('https://archive.org'),
        'skyline mirage',
        artist: 'Artificial.Music',
      );
      expect(
        uri.queryParameters['q'],
        contains('title:("skyline" AND "mirage")'),
      );
      expect(uri.queryParameters['q'], contains('creator:"Artificial.Music"'));
      expect(uri.queryParameters['q'], contains('format:"24bit Flac"'));
    },
  );
}

class _GatedWioLandTransport extends WioLandFixtureTransport {
  _GatedWioLandTransport({
    this.holdPencari = false,
    this.holdArchive = false,
    this.monoMaximum = false,
    this.pencariMaximum = false,
  });

  final bool holdPencari;
  final bool holdArchive;
  final bool monoMaximum;
  final bool pencariMaximum;
  final pencariStarted = Completer<void>();
  final archiveStarted = Completer<void>();
  final releasePencari = Completer<void>();
  final releaseArchive = Completer<void>();

  @override
  Future<BoundedAudioHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maximumBytes = 512 * 1024,
    bool readPrefix = false,
    Duration? timeout,
  }) async {
    if (uri.path == '/public/music/search' && !pencariStarted.isCompleted) {
      pencariStarted.complete();
      if (holdPencari) await releasePencari.future;
    }
    if (uri.path == '/advancedsearch.php' && !archiveStarted.isCompleted) {
      archiveStarted.complete();
      if (holdArchive) await releaseArchive.future;
    }
    final response = await super.get(
      uri,
      headers: headers,
      maximumBytes: maximumBytes,
      readPrefix: readPrefix,
      timeout: timeout,
    );
    if ((monoMaximum && uri.path == '/track/100') ||
        (pencariMaximum && uri.path == '/pencari.flac')) {
      const sampleRate = 192000;
      final bytes = Uint8List.fromList(response.body);
      ByteData.sublistView(bytes).setUint64(
        18,
        (sampleRate << 44) | (1 << 41) | (23 << 36) | (sampleRate * 180),
      );
      return BoundedAudioHttpResponse(
        statusCode: response.statusCode,
        body: bytes,
        headers: response.headers,
      );
    }
    return response;
  }
}
