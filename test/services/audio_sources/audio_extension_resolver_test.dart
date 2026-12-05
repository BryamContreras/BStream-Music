import 'dart:convert';
import 'dart:typed_data';

import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_extension_resolver.dart';
import 'package:bstream_music/services/audio_sources/bounded_audio_http_transport.dart';
import 'package:bstream_music/services/downloader/audio_stream_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'loads and persists the selected source without losing URL parameters',
    () async {
      final transport = _Transport((request) {
        expect(request.uri.path, '/personal/source/manifest.json');
        expect(request.uri.queryParametersAll['key'], ['one', 'two']);
        return _json({..._manifest, 'allowDownloads': '0'});
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      final extension = await resolver.load(
        'https://addon.example/personal/source/?key=one&key=two',
      );
      final restored = AudioExtension.fromJson(
        jsonDecode(jsonEncode(extension.copyWith(enabled: false).toJson())),
      );
      expect(restored?.id, 'demo');
      expect(restored?.name, 'Demo audio');
      expect(restored?.manifestUri, extension.manifestUri);
      expect(restored?.enabled, isFalse);
      expect(restored?.allowDownloads, isFalse);
    },
  );

  test('normalizes a pasted manifest URL ending in a comma', () async {
    final transport = _Transport((request) {
      expect(request.uri.path, '/api/manifest.json');
      return _json(_manifest);
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);

    final sources = await resolver.loadSources(
      ' https://addon.example/api/manifest.json, ',
    );

    expect(sources.single.manifestUri.path, '/api/manifest.json');
    expect(transport.requests, hasLength(1));
  });

  test('uses a JSON service root when no manifest file exists', () async {
    final transport = _Transport((request) {
      if (request.uri.host == 'cdn.example') return _flac();
      expect(request.uri.queryParametersAll['key'], ['one', 'two']);
      return switch (request.uri.path) {
        '/personal/source/manifest.json' => _response(404),
        '/personal/source' || '/personal/source/' => _json(_manifest),
        '/personal/source/search' => _json({
          'tracks': [_song('recording')],
        }),
        '/personal/source/stream/recording' => _json({
          'url': 'https://cdn.example/audio.flac',
        }),
        final path => throw StateError('Unexpected path $path'),
      };
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);
    final extensions = await resolver.loadSources(
      'https://addon.example/personal/source?key=one&key=two',
    );

    final audio = await resolver.findUpgrade(_track, extensions: extensions);

    expect(extensions.single.id, 'demo');
    expect(audio?.streamUrl, 'https://cdn.example/audio.flac');
    expect(transport.requests, hasLength(5));
  });

  test(
    'supports a legacy query stream and measures omitted duration',
    () async {
      final transport = _Transport(
        (request) => switch (request.uri.path) {
          '/manifest.json' => _json(_manifest),
          '/search' => _json({
            'tracks': [
              {'id': 456, 'title': 'Signal', 'artist': 'Another artist'},
              {'id': 123, 'title': 'Signal', 'artist': 'Demo Artist'},
            ],
          }),
          '/stream/123' => _response(404),
          '/stream' => () {
            expect(request.uri.queryParameters['id'], '123');
            return _json({'streamUrl': 'https://cdn.example/audio.flac'});
          }(),
          '/audio.flac' => _flac(seconds: 183),
          final path => throw StateError('Unexpected path $path'),
        },
      );
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extensions = await resolver.loadSources('https://addon.example');

      final audio = await resolver.findUpgrade(_track, extensions: extensions);

      expect(audio?.streamUrl, 'https://cdn.example/audio.flac');
      expect(transport.requests.map((request) => request.uri.path), [
        '/manifest.json',
        '/search',
        '/stream/123',
        '/stream',
        '/audio.flac',
      ]);
    },
  );

  test('requests the highest advertised and verified FLAC format', () async {
    final transport = _Transport((request) {
      final uri = request.uri;
      if (uri.path.endsWith('/manifest.json')) {
        return _json({
          ..._manifest,
          'settings': [
            {
              'key': 'audio_quality',
              'default': 'HI_RES_LOSSLESS',
              'options': [
                {'value': 'HI_RES_LOSSLESS', 'label': 'Hi-Res 24-bit / 192kHz'},
                {'value': 'bad-24', 'label': '24-bit / 44.1 kHz FLAC'},
                {'value': 'bad-48', 'label': '16-bit / 48 kHz FLAC'},
                {'value': 'bad-lossy', 'label': '44.1 kHz AAC'},
                {'value': 'infer', 'label': '44.1 kHz FLAC'},
                {
                  'value': 'LOSSLESS',
                  'label': 'Lossless FLAC (16-bit / 44.1kHz)',
                },
              ],
            },
          ],
        });
      }
      if (uri.host == 'cdn.example') {
        expect(request.maximumBytes, 42);
        expect(request.readPrefix, isTrue);
        expect(request.headers['Range'], 'bytes=0-41');
        expect(request.headers['User-Agent'], 'Provider media client');
        expect(request.headers.containsKey('Authorization'), isFalse);
        return _flac(bitDepth: 24, sampleRate: 192000);
      }
      expect(uri.queryParameters['quality'], 'HI_RES_LOSSLESS');
      expect(uri.queryParameters['key'], 'test-secret');
      if (uri.path.endsWith('/search')) {
        expect(uri.queryParameters['q'], 'signal demo artist');
        return _json({
          'tracks': [_song('id/with symbols &+')],
        });
      }
      expect(uri.pathSegments, ['api', 'stream', 'id/with symbols &+']);
      return _json({
        'url': 'https://cdn.example/signed?expires=123',
        'mimeType': 'audio/flac',
        'manifest': 'none',
        'headers': {
          'User-Agent': 'Provider media client',
          'Authorization': 'addon-controlled credential',
        },
      });
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);
    final extension = await resolver.load(
      'https://addon.example/api/manifest.json?key=test-secret',
    );

    final audio = await resolver.findUpgrade(_track, extensions: [extension]);

    expect(audio?.source, AudioStreamSource.audioExtension);
    expect(audio?.streamUrl, 'https://cdn.example/signed?expires=123');
    expect(audio?.formatId, matches(r'^[a-f0-9]{64}$'));
    expect(audio?.codec, 'flac');
    expect(audio?.streamExtension, 'flac');
    expect(audio?.streamMimeType, 'audio/flac');
    expect(audio?.sampleRate, 192000);
    expect(audio?.bitDepth, 24);
    expect(audio?.channels, 2);
    expect(audio?.bitrate, 800000);
    expect(audio?.contentLength, 18000000);
    expect(audio?.improvesOn(320000), isTrue);
    expect(audio?.httpHeaders, {'User-Agent': 'Provider media client'});
    expect(transport.requests, hasLength(4));
  });

  test(
    'compares verified formats while rejecting previews and different recordings',
    () async {
      final transport = _Transport((request) {
        return switch (request.uri.path) {
          '/manifest.json' => _json({
            ..._manifest,
            'resources': ['search'],
          }),
          '/search' => _json({
            'tracks': [
              _song('a0', title: 'Signal (Live)', media: 'different'),
              _song('a1', media: 'cd'),
              _song('a2', media: 'preview'),
              _song('a3', media: 'hires'),
            ],
          }),
          '/hires' => _flac(bitDepth: 24, sampleRate: 96000),
          '/preview' => _flac(seconds: 30),
          '/cd' => _flac(),
          final path => throw StateError('Unexpected path $path'),
        };
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://addon.example');

      final audio = await resolver.findUpgrade(_track, extensions: [extension]);

      expect(audio?.streamUrl, 'https://cdn.example/hires');
      expect(audio?.bitDepth, 24);
      expect(audio?.sampleRate, 96000);
      expect(transport.requests.map((request) => request.uri.path), [
        '/manifest.json',
        '/search',
        '/cd',
        '/preview',
        '/hires',
      ]);
    },
  );

  test(
    'quickly falls back when a generic extension rejects range probes',
    () async {
      final transport = _Transport((request) {
        switch (request.uri.path) {
          case '/manifest.json':
            return _json({
              ..._manifest,
              'resources': ['search'],
            });
          case '/search':
            return _json({
              'tracks': [_song('same', media: 'audio')],
            });
          case '/audio':
            if (request.headers['Range'] != null) {
              expect(
                request.timeout,
                lessThanOrEqualTo(const Duration(seconds: 3)),
              );
              return _response(416);
            }
            return BoundedAudioHttpResponse(
              statusCode: 200,
              body: _flac(bitDepth: 24, sampleRate: 96000).body,
              headers: const {'content-length': '45000000'},
            );
          default:
            throw StateError('Unexpected request ${request.uri}');
        }
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://addon.example');
      final audio = await resolver.findUpgrade(_track, extensions: [extension]);
      expect(audio?.bitDepth, 24);
      expect(audio?.contentLength, 45000000);
      expect(
        transport.requests
            .where((r) => r.uri.path == '/audio')
            .map((r) => r.headers['Range']),
        ['bytes=0-41', null],
      );
    },
  );

  test('falls back to advertised CD FLAC when Hi-Res is unavailable', () async {
    final transport = _Transport((request) {
      final quality = request.uri.queryParameters['quality'];
      return switch (request.uri.path) {
        '/manifest.json' => _json({
          ..._manifest,
          'resources': ['search'],
          'settings': [
            {
              'key': 'quality',
              'default': 'CD',
              'options': [
                {'value': 'CD', 'label': '16-bit / 44.1 kHz FLAC'},
                {'value': 'HI_RES', 'label': '24-bit / 96 kHz FLAC'},
              ],
            },
          ],
        }),
        '/search' => _json({
          'tracks': quality == 'HI_RES' ? [] : [_song('same', media: 'cd')],
        }),
        '/cd' => _flac(),
        final path => throw StateError('Unexpected path $path'),
      };
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);
    final extension = await resolver.load('https://addon.example');
    final audio = await resolver.findUpgrade(_track, extensions: [extension]);

    expect(audio?.bitDepth, 16);
    expect(audio?.sampleRate, 44100);
    expect(
      transport.requests
          .where((request) => request.uri.path == '/search')
          .map((request) => request.uri.queryParameters['quality']),
      ['HI_RES', 'HI_RES', 'CD'],
    );
  });

  test(
    'automatic selection compares extensions while an explicit source wins',
    () async {
      final transport = _Transport((request) {
        final high = request.uri.host == 'hires.example';
        return switch (request.uri.path) {
          '/manifest.json' => _json({
            ..._manifest,
            'resources': ['search'],
          }),
          '/search' => _json({
            'tracks': [_song('same', media: high ? 'hires' : 'cd')],
          }),
          '/cd' => _flac(),
          '/hires' => _flac(bitDepth: 24, sampleRate: 96000),
          final path => throw StateError('Unexpected path $path'),
        };
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final cd = await resolver.load('https://cd.example');
      final hiRes = await resolver.load('https://hires.example');
      final extensions = [cd, hiRes];
      final audio = await resolver.findUpgrade(_track, extensions: extensions);
      expect(audio?.streamUrl, 'https://cdn.example/hires');

      transport.requests.clear();
      final preferred = await resolver.findUpgrade(
        _track,
        extensions: extensions,
        preferredManifestUri: cd.manifestUri,
      );
      expect(preferred?.streamUrl, 'https://cdn.example/cd');
      expect(transport.requests, isEmpty);
      final refreshed = await resolver.findUpgrade(
        _track,
        extensions: extensions,
        preferredManifestUri: cd.manifestUri,
        allowCached: false,
      );
      expect(refreshed?.streamUrl, 'https://cdn.example/cd');
      expect(transport.requests.map((request) => request.uri.path), [
        '/search',
        '/cd',
      ]);
    },
  );

  test(
    'rejects FLAC prefixes outside the supported precision and rate',
    () async {
      final formats = [
        _flac(bitDepth: 8),
        _flac(bitDepth: 24, sampleRate: 32000),
        _flac(bitDepth: 24, sampleRate: 384000),
        _flac(bitDepth: 20, sampleRate: 96000),
      ];
      var index = 0;
      final transport = _Transport(
        (request) => switch (request.uri.path) {
          '/manifest.json' => _json({
            ..._manifest,
            'resources': ['search'],
          }),
          '/search' => _json({
            'tracks': [_song('same', media: 'candidate')],
          }),
          '/candidate' => formats[index],
          final path => throw StateError('Unexpected path $path'),
        },
      );
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://addon.example');
      for (; index < formats.length; index++) {
        expect(
          await resolver.findUpgrade(_track, extensions: [extension]),
          isNull,
        );
      }
    },
  );

  test('skips disabled and streaming-only sources for downloads', () async {
    final transport = _Transport((request) {
      if (request.uri.host == 'disabled.example') {
        return _json(_manifest);
      }
      return _json({..._manifest, 'allowDownloads': 0});
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);
    final disabled = await resolver.load('https://disabled.example');
    final streamingOnly = await resolver.load('https://addon.example');

    expect(
      await resolver.findUpgrade(
        _track,
        extensions: [disabled.copyWith(enabled: false), streamingOnly],
        forDownload: true,
      ),
      isNull,
    );
    expect(transport.requests, hasLength(2));
  });

  for (final (seconds, extraSamples, accepted) in [
    (177, 0, true),
    (183, 0, true),
    (177, -1, false),
    (183, 1, false),
  ]) {
    test(
      'checks actual FLAC duration at ${seconds}s + $extraSamples samples',
      () async {
        final transport = _Transport((request) {
          return switch (request.uri.path) {
            '/manifest.json' => _json({
              ..._manifest,
              'resources': ['search'],
            }),
            '/search' => _json({
              'tracks': [_song('recording', media: 'cd')],
            }),
            '/cd' => _flac(seconds: seconds, extraSamples: extraSamples),
            final path => throw StateError('Unexpected path $path'),
          };
        });
        final resolver = AudioExtensionResolver(transport: transport);
        addTearDown(resolver.dispose);
        final extension = await resolver.load('https://addon.example');

        final audio = await resolver.findUpgrade(
          _track,
          extensions: [extension],
        );

        expect(audio?.streamUrl, accepted ? 'https://cdn.example/cd' : isNull);
        expect(
          transport.requests.any((request) => request.uri.path == '/cd'),
          isTrue,
        );
      },
    );
  }

  test('does not continue resolving after the caller changes songs', () async {
    var current = true;
    final transport = _Transport((request) {
      if (request.uri.path == '/manifest.json') return _json(_manifest);
      expect(request.uri.path, '/search');
      current = false;
      return _json({
        'tracks': [_song('result')],
      });
    });
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);

    final extension = await resolver.load('https://addon.example');
    expect(
      await resolver.findUpgrade(
        _track,
        extensions: [extension],
        shouldContinue: () => current,
      ),
      isNull,
    );
    expect(transport.requests, hasLength(2));
  });

  for (final scenario in [
    (
      flags: {'bitchordAuth': true, 'checkValidLossless': 1},
      reason: AudioExtensionError.officialClientOnly,
    ),
    (
      flags: {'checkValidLossless': '1'},
      reason: AudioExtensionError.outputRequired,
    ),
  ]) {
    test('reports ${scenario.reason.name} without probing audio', () async {
      final transport = _Transport((request) {
        expect(request.uri.path, '/manifest.json');
        return _json({..._manifest, ...scenario.flags});
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      await expectLater(
        resolver.loadSources('https://restricted.example'),
        throwsA(_error(scenario.reason)),
      );
      expect(transport.requests, hasLength(1));
    });
  }

  test(
    'distinguishes generic HTTP authentication from invalid input',
    () async {
      final transport = _Transport((request) => _response(401));
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      await expectLater(
        resolver.loadSources('https://restricted.example'),
        throwsA(_error(AudioExtensionError.restricted)),
      );
      await expectLater(
        resolver.loadSources('file:///manifest.json'),
        throwsA(_error(AudioExtensionError.invalidUrl)),
      );
      expect(transport.requests, hasLength(1));
    },
  );

  test(
    'does not interpret a Mornye repository as an HTTP audio source',
    () async {
      final transport = _Transport(
        (request) => _json({
          'extensions': [
            {'id': 'demo', 'download_url': 'https://addon.example/demo.sflx'},
          ],
        }),
      );
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      await expectLater(
        resolver.load('https://mornye.example/registry.json'),
        throwsA(_error(AudioExtensionError.unsupported)),
      );
      expect(transport.requests.single.uri.path, '/registry.json');
    },
  );

  test('rejects an executable module index and package URLs', () async {
    final transport = _Transport(
      (request) => _json({
        'id': 'demo',
        'category:music': [
          {'id': 'demo-js', 'type': 'MODULE', 'download': 'modules/demo.js'},
        ],
      }),
    );
    final resolver = AudioExtensionResolver(transport: transport);
    addTearDown(resolver.dispose);

    await expectLater(
      resolver.loadSources('https://addons.example/manifest.json'),
      throwsA(_error(AudioExtensionError.moduleIndex)),
    );
    for (final path in ['/demo.sflx', '/module.js']) {
      await expectLater(
        resolver.loadSources('https://addons.example$path'),
        throwsA(_error(AudioExtensionError.unsupported)),
      );
    }
    expect(transport.requests.single.uri.path, '/manifest.json');
  });

  for (final allowDownloads in [false, true]) {
    test(
      'imports available WioLand HTTP add-ons with catalog allowDownloads=$allowDownloads',
      () async {
        final transport = _Transport((request) {
          final uri = request.uri;
          return switch ((uri.host, uri.path)) {
            ('catalog.example', '/bitchord/manifest.json') => _json({
              ..._wioLandIndex,
              'allowDownloads': allowDownloads ? 1 : 0,
            }),
            ('catalog.example', '/bitchord/sources.json') => _json([
              _catalogSource('public', 'https://public.example/podcast'),
              _catalogSource('streaming-only', 'https://streaming.example'),
              _catalogSource('official-only', 'https://official.example'),
              _catalogSource('unavailable', 'https://unavailable.example'),
              _catalogSource('module', 'https://legacy.example', type: 'hifi'),
              _catalogSource('unrelated', 'https://unrelated.example'),
              _catalogSource('insecure', 'http://insecure.example'),
            ]),
            ('public.example', '/podcast/manifest.json') => _json({
              ..._manifest,
              'id': 'public',
            }),
            ('streaming.example', '/manifest.json') => _json({
              ..._manifest,
              'id': 'streaming-only',
              'allowDownloads': 0,
            }),
            ('official.example', '/manifest.json') => _json({
              ..._manifest,
              'id': 'official-only',
              'bitchordAuth': true,
            }),
            ('unavailable.example', '/manifest.json') => _response(503),
            final unexpected => throw StateError(
              'Unexpected request $unexpected',
            ),
          };
        });
        final resolver = AudioExtensionResolver(transport: transport);
        addTearDown(resolver.dispose);

        final extensions = await resolver.loadSources(
          'https://catalog.example/bitchord/manifest.json,',
        );

        expect(extensions.map((extension) => extension.id), [
          'public',
          'streaming-only',
        ]);
        expect(extensions.first.allowDownloads, allowDownloads);
        expect(extensions.last.allowDownloads, isFalse);
        expect(transport.requests, hasLength(7));
        if (!allowDownloads) {
          expect(
            await resolver.findUpgrade(
              _track,
              extensions: extensions,
              forDownload: true,
            ),
            isNull,
          );
          expect(transport.requests, hasLength(7));
        }
      },
    );
  }

  test(
    'uses Monochrome 24-bit for streaming and downloads from WioLand',
    () async {
      const recordingId = '157949442196242432';
      final transport = _Transport((request) {
        final uri = request.uri;
        switch ((uri.host, uri.path)) {
          case ('catalog.example', '/bitchord/manifest.json'):
            return _json({
              'id': 'art.wiochord.lossless',
              'category:music': [_catalogModule('dial-monochrome')],
            });
          case ('catalog.example', '/bitchord/sources.json'):
            return _json([
              _catalogSource(
                'dial-monochrome',
                'https://tracks.monochrome.st',
                type: 'monochrome',
              ),
            ]);
          case ('tracks.monochrome.st', '/search/tracks'):
            expect(uri.queryParameters, {
              'q': 'signal demo artist',
              'limit': '20',
            });
            return _json({
              'tracks': [
                {
                  'id': recordingId,
                  'title': 'Signal',
                  'artistNames': ['Demo Artist'],
                  'duration': 180200,
                  'playable': true,
                },
              ],
            });
          case ('tracks.monochrome.st', '/track/$recordingId'):
            expect(request.maximumBytes, 42);
            expect(request.readPrefix, isTrue);
            expect(request.headers['Range'], isNull);
            expect(request.timeout, greaterThan(const Duration(seconds: 8)));
            return BoundedAudioHttpResponse(
              statusCode: 200,
              body: _flac(bitDepth: 24, sampleRate: 96000).body,
              headers: const {
                'content-length': '18000000',
                'accept-ranges': 'bytes',
              },
            );
          default:
            throw StateError('Unexpected request $uri');
        }
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      final sources = await resolver.loadSources(
        'https://catalog.example/bitchord/manifest.json,',
      );
      expect(sources.single.protocol, AudioExtensionProtocol.monochrome);
      final restored = AudioExtension.fromJson(
        jsonDecode(jsonEncode(sources.single.toJson())),
      );
      expect(restored?.protocol, AudioExtensionProtocol.monochrome);
      final extensions = [restored!];
      final downloaded = await resolver.findUpgrade(
        _track,
        extensions: extensions,
        forDownload: true,
      );
      final audio = await resolver.findUpgrade(_track, extensions: extensions);

      expect(
        audio?.streamUrl,
        'https://tracks.monochrome.st/track/$recordingId',
      );
      expect(audio?.bitDepth, 24);
      expect(audio?.sampleRate, 96000);
      expect(downloaded?.streamUrl, audio?.streamUrl);
      expect(downloaded?.bitDepth, 24);
      expect(downloaded?.rangedContentLength, 18000000);
      expect(
        await resolver.findUpgrade(
          _track,
          extensions: extensions,
          forDownload: true,
        ),
        same(audio),
      );
      expect(
        await resolver.findUpgrade(
          _track,
          extensions: [restored.copyWith(allowDownloads: false)],
          forDownload: true,
        ),
        isNull,
      );
      expect(transport.requests.map((request) => request.uri.path), [
        '/bitchord/manifest.json',
        '/bitchord/sources.json',
        '/search/tracks',
        '/track/$recordingId',
      ]);
    },
  );

  test(
    'retries transient Monochrome search and probes a regular GET directly',
    () async {
      var searchAttempts = 0;
      final transport = _Transport((request) {
        if (request.uri.path == '/search/tracks') {
          searchAttempts++;
          if (searchAttempts == 1) return _response(503);
          return _json({
            'tracks': [
              {
                'id': '123',
                'title': 'Signal',
                'artistNames': ['Demo Artist'],
                'duration': 180200,
                'playable': true,
              },
            ],
          });
        }
        expect(request.uri.path, '/track/123');
        expect(request.readPrefix, isTrue);
        expect(request.headers['Range'], isNull);
        return BoundedAudioHttpResponse(
          statusCode: 200,
          body: _flac(bitDepth: 24, sampleRate: 48000).body,
          headers: const {'content-length': '18000000'},
        );
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://tracks.monochrome.st');
      final audio = await resolver.findUpgrade(_track, extensions: [extension]);

      expect(audio?.bitDepth, 24);
      expect(audio?.sampleRate, 48000);
      expect(audio?.contentLength, 18000000);
      expect(audio?.rangedContentLength, isNull);
      expect(transport.requests.map((request) => request.uri.path), [
        '/search/tracks',
        '/search/tracks',
        '/track/123',
      ]);
    },
  );

  test(
    'refreshed renditions use distinct identities for different FLAC precision',
    () async {
      var depth = 16;
      final transport = _Transport(
        (request) => switch (request.uri.path) {
          '/manifest.json' => _json({
            ..._manifest,
            'resources': ['search'],
          }),
          '/search' => _json({
            'tracks': [_song('same', media: 'audio')],
          }),
          '/audio' => _flac(bitDepth: depth),
          final path => throw StateError('Unexpected path $path'),
        },
      );
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://addon.example');
      final first = await resolver.findUpgrade(_track, extensions: [extension]);

      depth = 24;
      final cached = await resolver.findUpgrade(
        _track,
        extensions: [extension],
        forDownload: true,
      );
      expect(cached, same(first));
      final refreshed = await resolver.findUpgrade(
        _track,
        extensions: [extension],
        forDownload: true,
        allowCached: false,
      );
      expect(refreshed?.bitDepth, 24);
      expect(refreshed?.formatId, isNot(first?.formatId));
    },
  );

  test(
    'retains recent verified tracks independently and expires them',
    () async {
      var now = DateTime.utc(2026, 12, 4);
      var probes = 0;
      final transport = _Transport((request) {
        switch (request.uri.path) {
          case '/manifest.json':
            return _json({
              ..._manifest,
              'resources': ['search'],
            });
          case '/search':
            return _json({
              'tracks': [_song('same', media: 'audio')],
            });
          case '/audio':
            probes++;
            return _flac(bitDepth: 24, sampleRate: 96000);
          default:
            throw StateError('Unexpected request ${request.uri}');
        }
      });
      final resolver = AudioExtensionResolver(
        transport: transport,
        now: () => now,
      );
      addTearDown(resolver.dispose);
      final extension = await resolver.load('https://addon.example');
      final extensions = [extension];
      final first = await resolver.findUpgrade(_track, extensions: extensions);
      await resolver.findUpgrade(
        _track.copyWith(id: 'other'),
        extensions: extensions,
      );
      expect(probes, 2);
      expect(
        await resolver.findUpgrade(
          _track,
          extensions: extensions,
          forDownload: true,
        ),
        same(first),
      );
      expect(probes, 2);
      now = now.add(const Duration(minutes: 1));
      expect(
        await resolver.findUpgrade(_track, extensions: extensions),
        isNot(same(first)),
      );
      expect(probes, 3);
    },
  );

  test(
    'reports an unavailable WioLand catalog when every add-on is closed',
    () async {
      final transport = _Transport((request) {
        final uri = request.uri;
        return switch ((uri.host, uri.path)) {
          ('catalog.example', '/manifest.json') => _json({
            'id': 'art.wiojelt.bitchord.modules',
            'category:music': [_catalogModule('official-only')],
          }),
          ('catalog.example', '/sources.json') => _json([
            _catalogSource('official-only', 'https://official.example'),
          ]),
          ('official.example', '/manifest.json') => _json({
            ..._manifest,
            'bitchordAuth': true,
          }),
          final unexpected => throw StateError(
            'Unexpected request $unexpected',
          ),
        };
      });
      final resolver = AudioExtensionResolver(transport: transport);
      addTearDown(resolver.dispose);

      await expectLater(
        resolver.loadSources('https://catalog.example/manifest.json'),
        throwsA(_error(AudioExtensionError.noAvailableSources)),
      );
    },
  );
}

const _track = TrackInfo(
  id: 'yt-id',
  title: 'Signal',
  artist: 'Demo Artist',
  url: 'https://example.com/track',
  duration: Duration(minutes: 3),
);

const _manifest = {
  'id': 'demo',
  'name': 'Demo audio',
  'resources': ['search', 'stream'],
};

final _wioLandIndex = {
  'id': 'art.wiochord.lossless',
  'category:music': [
    for (final id in [
      'public',
      'streaming-only',
      'official-only',
      'unavailable',
      'module',
      'insecure',
    ])
      _catalogModule(id),
  ],
};

Map<String, Object> _catalogModule(String id) => {
  'id': 'wiojelt-$id',
  'name': id,
  'type': 'MODULE',
  'download': 'modules/$id.js',
};

Map<String, Object> _catalogSource(
  String id,
  String url, {
  String type = 'addon',
}) => {'id': id, 'name': id, 'type': type, 'url': url};

Map<String, Object> _song(
  String id, {
  String title = 'Signal',
  String? media,
}) => {
  'id': id,
  'title': title,
  'artist': 'Demo Artist',
  'duration': 180.2,
  if (media != null) 'streamURL': 'https://cdn.example/$media',
};

BoundedAudioHttpResponse _json(Object data) => BoundedAudioHttpResponse(
  statusCode: 200,
  body: Uint8List.fromList(utf8.encode(jsonEncode(data))),
);

BoundedAudioHttpResponse _response(int status) =>
    BoundedAudioHttpResponse(statusCode: status, body: Uint8List(0));

BoundedAudioHttpResponse _flac({
  int sampleRate = 44100,
  int bitDepth = 16,
  int seconds = 180,
  int extraSamples = 0,
}) {
  final bytes = Uint8List(42)
    ..setRange(0, 4, ascii.encode('fLaC'))
    ..[4] = 0x80
    ..[7] = 34;
  ByteData.sublistView(bytes).setUint64(
    18,
    (sampleRate << 44) |
        (1 << 41) |
        ((bitDepth - 1) << 36) |
        (seconds * sampleRate + extraSamples),
  );
  return BoundedAudioHttpResponse(
    statusCode: 206,
    body: bytes,
    headers: const {'content-range': 'bytes 0-41/18000000'},
  );
}

Matcher _error(AudioExtensionError reason) => isA<AudioExtensionException>()
    .having((error) => error.reason, 'reason', reason);

typedef _Request = ({
  Uri uri,
  Map<String, String> headers,
  int maximumBytes,
  bool readPrefix,
  Duration? timeout,
});

class _Transport implements BoundedAudioHttpTransport {
  _Transport(this.respond);

  final BoundedAudioHttpResponse Function(_Request) respond;
  final requests = <_Request>[];

  @override
  Future<BoundedAudioHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maximumBytes = 512 * 1024,
    bool readPrefix = false,
    Duration? timeout,
  }) async {
    final request = (
      uri: uri,
      headers: headers,
      maximumBytes: maximumBytes,
      readPrefix: readPrefix,
      timeout: timeout,
    );
    requests.add(request);
    return respond(request);
  }

  @override
  Future<void> close() async {}
}
