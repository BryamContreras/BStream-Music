import 'dart:convert';
import 'dart:typed_data';

import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/services/audio_sources/bounded_audio_http_transport.dart';

const wioFixtureTrack = TrackInfo(
  id: 'demo-synthetic',
  title: 'Signal',
  artist: 'Demo Artist',
  album: 'Signal Album',
  url: 'https://example.invalid/synthetic',
  duration: Duration(seconds: 180),
);

const wioFixtureCatalog = 'https://catalog.example/bitchord/manifest.json';

/// A deterministic protocol fixture shared by host tests and Android device
/// tests. Only public synthetic hosts/metadata are used in this fake transport.
class WioLandFixtureTransport implements BoundedAudioHttpTransport {
  WioLandFixtureTransport({this.allowDownloads = true});
  final bool allowDownloads;
  bool monoUnavailable = false;
  bool pencariRestricted = false;
  bool pencariEncrypted = false;
  String? pencariRedirectHost;
  bool archiveRestricted = false;
  bool archiveWrongDuration = false;
  final requests = <Uri>[];

  @override
  Future<BoundedAudioHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
    int maximumBytes = 512 * 1024,
    bool readPrefix = false,
    Duration? timeout,
  }) async {
    requests.add(uri);
    switch ((uri.host, uri.path)) {
      case ('catalog.example', '/bitchord/manifest.json'):
        return _json({
          'id': 'art.wiochord.lossless',
          'allowDownloads': allowDownloads ? 1 : 0,
          'category:music': [
            for (final id in [
              'wiochord-lossless',
              'dial-monochrome',
              'pencarimusic',
              'archive-flac',
            ])
              {
                'id': 'wiojelt-$id',
                'type': 'MODULE',
                'download': 'modules/$id.js',
              },
          ],
        });
      case ('catalog.example', '/bitchord/sources.json'):
        return _json([
          {
            'id': 'wiochord-lossless',
            'type': 'wiochord-lossless',
            'name': 'Wiochord Lossless',
            'url': 'https://mono.example',
          },
          {
            'id': 'dial-monochrome',
            'type': 'monochrome',
            'name': 'Dial Monochrome FLAC',
            'url': 'https://mono.example',
          },
          {
            'id': 'pencarimusic',
            'type': 'pencarimusic',
            'name': 'PencariMusic Hi-Res 24-bit',
            'url': 'https://stream.pencarimovie.com/public/music',
          },
          {
            'id': 'archive-flac',
            'type': 'archive',
            'name': 'Internet Archive FLAC',
            'url': 'https://archive.example',
          },
        ]);
      case ('mono.example', '/search/tracks'):
        if (monoUnavailable) return _status(503);
        return _json({
          'tracks': [
            {
              'id': '100',
              'title': 'Signal',
              'artistNames': ['Demo Artist'],
              'duration': 180000,
              'albumTitle': 'Signal Album',
            },
          ],
        });
      case ('mono.example', '/track/100'):
        return _flac(16, 44100, headers);
      case ('stream.pencarimovie.com', '/public/music/search')
          when pencariRedirectHost != null:
        return BoundedAudioHttpResponse(
          statusCode: 302,
          body: Uint8List(0),
          headers: {
            'location': uri.replace(host: pencariRedirectHost).toString(),
          },
        );
      case (
        'stream.pencarimovie.com' || 'stream1.pencarimovie.com',
        '/public/music/search',
      ):
        return _json({
          'tracks': [
            {
              'id': '../not-a-track',
              'title': 'Signal',
              'artist': 'Demo Artist',
              'duration': 180,
            },
            {
              'id': 'wrong',
              'title': 'Different song',
              'artist': 'Demo Artist',
              'duration': 180,
            },
            {
              'id': 'opaque-safe-id',
              'title': 'Signal',
              'artist': 'Demo Artist',
              'album': 'Signal Album',
              'duration': 180000,
            },
          ],
        });
      case ('stream.pencarimovie.com', '/public/music/stream/opaque-safe-id')
          when pencariRedirectHost != null:
        return BoundedAudioHttpResponse(
          statusCode: 302,
          body: Uint8List(0),
          headers: {
            'location': uri.replace(host: pencariRedirectHost).toString(),
          },
        );
      case (
        'stream.pencarimovie.com' || 'stream1.pencarimovie.com',
        '/public/music/stream/opaque-safe-id',
      ):
        if (pencariRestricted) return _status(403);
        return _json({
          'url': 'https://media.example/pencari.flac',
          'bitDepth': 16,
          'sampleRate': 44100,
          if (pencariEncrypted) 'encrypted': true,
        });
      case ('media.example', '/pencari.flac'):
        return _flac(24, 96000, headers);
      case ('archive.example', '/advancedsearch.php'):
        return _json({
          'response': {
            'docs': [
              {
                'identifier': 'synthetic-album',
                'title': 'Signal Album',
                'creator': 'Demo Artist',
              },
            ],
          },
        });
      case ('archive.example', '/metadata/synthetic-album'):
        return _json({
          if (archiveRestricted) 'is_dark': true,
          'metadata': {
            'identifier': 'synthetic-album',
            'mediatype': 'audio',
            'title': 'Signal Album',
            'creator': 'Demo Artist',
          },
          'files': [
            {
              'name': '01 Unrelated.flac',
              'title': 'Other Song',
              'length': '180',
            },
            {
              'name': '02 Private.flac',
              'title': 'Signal',
              'length': '180',
              'private': 'true',
            },
            {
              'name': '03 Wrong edition.flac',
              'title': 'Signal (live)',
              'length': '180',
            },
            {'name': '../unsafe.flac', 'title': 'Signal', 'length': '180'},
            {
              'name': 'disc 1/04 Signal.flac',
              'title': 'Signal',
              'length': '3:00.000',
            },
          ],
        });
      case (
        'archive.example',
        '/download/synthetic-album/disc%201/04%20Signal.flac',
      ):
        return _flac(
          24,
          192000,
          headers,
          seconds: archiveWrongDuration ? 250 : 180,
        );
      default:
        throw StateError('Unexpected fixture request ${uri.host}${uri.path}');
    }
  }

  @override
  Future<void> close() async {}
}

BoundedAudioHttpResponse _json(Object value) => BoundedAudioHttpResponse(
  statusCode: 200,
  body: Uint8List.fromList(utf8.encode(jsonEncode(value))),
);

BoundedAudioHttpResponse _status(int status) =>
    BoundedAudioHttpResponse(statusCode: status, body: Uint8List(0));

BoundedAudioHttpResponse _flac(
  int bits,
  int rate,
  Map<String, String> headers, {
  int seconds = 180,
}) {
  final bytes = Uint8List(42)
    ..setRange(0, 4, ascii.encode('fLaC'))
    ..[7] = 34;
  ByteData.sublistView(bytes).setUint64(
    18,
    (rate << 44) | (1 << 41) | ((bits - 1) << 36) | (rate * seconds),
  );
  final range = headers.containsKey('Range');
  return BoundedAudioHttpResponse(
    statusCode: range ? 206 : 200,
    body: bytes,
    headers: range
        ? const {'content-range': 'bytes 0-41/40000000'}
        : const {'content-length': '40000000', 'accept-ranges': 'bytes'},
  );
}
