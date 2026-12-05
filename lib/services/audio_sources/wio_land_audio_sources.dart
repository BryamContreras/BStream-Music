import '../jiosaavn/jiosaavn_recording_matcher.dart';
import 'audio_extension.dart';

/// Declarative HTTP adapters for the two non-Monochrome WioLand catalogs.
/// Catalog metadata establishes identity only; FLAC precision and duration
/// must be independently verified by the resolver before the stream is used.
abstract final class PencariMusicAudioSource {
  static final _serviceHost = RegExp(
    r'^stream(?:[0-9]{1,2})?\.pencarimovie\.com$',
  );

  static bool isServiceUri(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      _serviceHost.hasMatch(uri.host);

  // The public catalog redirects its API between numbered stream hosts.
  // Permit only this provider's HTTPS service family, never login/other hosts.
  static bool allowsMetadataRedirect(Uri from, Uri to) =>
      isServiceUri(from) && isServiceUri(to);

  static Uri searchUri(Uri base, String query) => _endpoint(base, [
    'search',
  ]).replace(queryParameters: {...base.queryParametersAll, 'q': query});

  static Uri streamUri(Uri base, String id) => _endpoint(base, ['stream', id]);

  static Iterable<JioSaavnSong> parseSearch(Object? body) sync* {
    if (body is! Map || body['tracks'] is! List) return;
    for (final value in (body['tracks'] as List).take(20)) {
      if (value is! Map || value['playable'] == false) continue;
      final id = _identifier(value['id']);
      final title = audioExtensionText(value['title']);
      final artists = _artistNames(value['artist'] ?? value['artists']);
      if (id == null || title == null || artists.isEmpty) continue;
      final length = _number(value['duration']);
      final duration = length == null
          ? Duration.zero
          : _duration(length > 10000 ? length / 1000 : length);
      if (duration == null) continue;
      yield JioSaavnSong(
        id: id,
        title: title,
        artists: artists,
        duration: duration,
        supports320: false,
        explicit: _flag(value['explicit']),
        album: audioExtensionText(value['album']),
      );
    }
  }
}

/// Internet Archive search returns *items*, not songs. Resolve their public
/// file-level catalog before matching; never select the first FLAC blindly.
abstract final class InternetArchiveAudioSource {
  static const resultLimit = 5;
  static final _itemId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$');

  static Uri searchUri(Uri base, String query, {String? artist}) {
    final terms = RegExp(r'[\p{L}\p{N}]+', unicode: true)
        .allMatches(query)
        .take(20)
        .map((match) => '"${match.group(0)}"')
        .join(' AND ');
    final creator = audioExtensionText(artist, maximumLength: 512);
    final creatorClause = creator == null
        ? ''
        : ' AND creator:"${creator.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
    return _endpoint(base, ['advancedsearch.php']).replace(
      queryParameters: {
        'q':
            'mediatype:audio AND (format:Flac OR format:"24bit Flac") AND '
            'title:($terms)$creatorClause AND -access-restricted-item:true',
        'fl[]': ['identifier', 'title', 'creator'],
        'rows': '$resultLimit',
        'output': 'json',
      },
    );
  }

  static Uri metadataUri(Uri base, String id) =>
      _endpoint(base, ['metadata', id]);

  static Iterable<ArchiveAudioItem> parseSearch(Object? body) sync* {
    if (body is! Map || body['response'] is! Map) return;
    final rows = (body['response'] as Map)['docs'];
    if (rows is! List) return;
    for (final value in rows.take(resultLimit)) {
      if (value is! Map) continue;
      final id = audioExtensionText(value['identifier'], maximumLength: 100);
      if (id == null || !_itemId.hasMatch(id)) continue;
      yield ArchiveAudioItem(
        id: id,
        title: audioExtensionText(value['title']),
        artists: _artistNames(value['creator']),
      );
    }
  }

  static Iterable<ArchiveAudioFile> parseFiles(
    Uri base,
    ArchiveAudioItem item,
    Object? body,
  ) sync* {
    if (body is! Map || body['files'] is! List || _restricted(body)) return;
    final rawMetadata = body['metadata'];
    if (rawMetadata is! Map || _restricted(rawMetadata)) return;
    if (rawMetadata['identifier'] != null &&
        rawMetadata['identifier'] != item.id) {
      return;
    }
    if (rawMetadata['mediatype'] != null &&
        rawMetadata['mediatype'] != 'audio') {
      return;
    }
    final album = audioExtensionText(rawMetadata['title']) ?? item.title;
    final itemArtists = _artistNames(rawMetadata['creator']);
    for (final value in (body['files'] as List).take(1000)) {
      if (value is! Map || _restricted(value)) continue;
      final file = audioExtensionText(value['name'], maximumLength: 1024);
      if (file == null || !file.toLowerCase().endsWith('.flac')) continue;
      final parts = file.split('/');
      if (parts.any(
        (part) =>
            part.isEmpty || part == '.' || part == '..' || part.contains('\\'),
      )) {
        continue;
      }
      final fileTitle = audioExtensionText(value['title']);
      // Use a tagged title, not the album's title (which may have many songs).
      // A clean filename is a conservative fallback; exact artist, recording
      // edition and verified duration are still mandatory.
      final title =
          fileTitle ??
          audioExtensionText(
            parts.last
                .substring(0, parts.last.length - 5)
                .replaceFirst(RegExp(r'^\d{1,3}[. _-]+'), '')
                .replaceAll('_', ' '),
          );
      final fileArtists = _artistNames(value['artist'] ?? value['creator']);
      final artists = fileArtists.isNotEmpty
          ? fileArtists
          : itemArtists.isNotEmpty
          ? itemArtists
          : item.artists;
      final duration = _archiveDuration(value['length']);
      if (title == null || artists.isEmpty || duration == null) continue;
      yield ArchiveAudioFile(
        recording: JioSaavnSong(
          id: '${item.id}/$file',
          title: title,
          artists: artists,
          duration: duration,
          supports320: false,
          explicit: _flag(value['explicit']),
          album: audioExtensionText(value['album']) ?? album,
        ),
        uri: _endpoint(base, ['download', item.id, ...parts]),
      );
    }
  }
}

class ArchiveAudioItem {
  const ArchiveAudioItem({
    required this.id,
    required this.title,
    required this.artists,
  });
  final String id;
  final String? title;
  final List<String> artists;
}

class ArchiveAudioFile {
  const ArchiveAudioFile({required this.recording, required this.uri});
  final JioSaavnSong recording;
  final Uri uri;
}

Uri _endpoint(Uri base, List<String> suffix) => base.replace(
  pathSegments: [
    ...base.pathSegments.where((part) => part.isNotEmpty),
    ...suffix,
  ],
);

String? _identifier(Object? value) {
  final text = value is int
      ? '$value'
      : audioExtensionText(value, maximumLength: 256);
  return text != null &&
          text != '.' &&
          text != '..' &&
          RegExp(r'^[A-Za-z0-9_.:-]{1,256}$').hasMatch(text)
      ? text
      : null;
}

List<String> _artistNames(Object? value) {
  final entries = value is List ? value.take(20) : [value];
  return List.unmodifiable([
    for (final entry in entries)
      if (audioExtensionText(entry is Map ? entry['name'] : entry)
          case final String name)
        ...name
            .split(RegExp(r'[,;]'))
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty),
  ]);
}

double? _number(Object? value) {
  final number = value is num ? value.toDouble() : double.tryParse('$value');
  return number != null && number.isFinite && number >= 0 ? number : null;
}

Duration? _duration(double seconds) => seconds <= Duration.secondsPerDay
    ? Duration(milliseconds: (seconds * 1000).round())
    : null;

Duration? _archiveDuration(Object? value) {
  if (value == null || value == '') return Duration.zero;
  final number = _number(value);
  if (number != null) return _duration(number);
  if (value is! String) return null;
  final parts = value.split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  var seconds = 0.0;
  for (final part in parts) {
    final n = _number(part);
    if (n == null) return null;
    seconds = seconds * 60 + n;
  }
  return _duration(seconds);
}

bool _flag(Object? value) =>
    value == true ||
    value == 1 ||
    const {'true', '1', 'yes'}.contains('$value'.toLowerCase());

bool _restricted(Map value) => const [
  'private',
  'is_dark',
  'access-restricted-item',
  'nodownload',
].any((key) => _flag(value[key]));
