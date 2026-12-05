import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../core/constants/app_constants.dart';
import '../../features/music/domain/entities/track_info.dart';
import '../downloader/audio_stream_resolver.dart';
import '../jiosaavn/jiosaavn_recording_matcher.dart';
import 'audio_extension.dart';
import 'audio_format_details.dart';
import 'audio_source_policy.dart';
import 'bounded_audio_http_transport.dart';
import 'flac_stream_info.dart';
import 'monochrome_audio_source.dart';
import 'wio_land_audio_sources.dart';

enum AudioExtensionError {
  invalidUrl,
  unavailable,
  unsupported,
  restricted,
  officialClientOnly,
  outputRequired,
  moduleIndex,
  noAvailableSources,
}

class AudioExtensionException implements Exception {
  const AudioExtensionException(this.reason);

  final AudioExtensionError reason;
}

class _AudioExtensionModuleIndex extends AudioExtensionException {
  const _AudioExtensionModuleIndex(
    this.uri,
    this.id,
    this.entries,
    this.allowDownloads,
  ) : super(AudioExtensionError.moduleIndex);

  final Uri uri;
  final String id;
  final List<Object?> entries;
  final bool allowDownloads;
}

/// A client for declarative HTTP source manifests. These sources supply audio
/// for a known catalog recording and cannot replace its identity or metadata.
class AudioExtensionResolver {
  AudioExtensionResolver({
    HttpClient? client,
    BoundedAudioHttpTransport? transport,
    DateTime Function()? now,
  }) : _transport = transport ?? IoBoundedAudioHttpTransport(client: client),
       _now = now ?? DateTime.now;

  static const _matcher = JioSaavnRecordingMatcher();
  static const _appUserAgent = 'BStream-Music/${AppConstants.appVersion}';
  static const _jsonHeaders = {
    'Accept': 'application/json',
    'Accept-Encoding': 'identity',
    'User-Agent': _appUserAgent,
  };
  static const _manifestTimeout = Duration(seconds: 5);
  static const _searchTimeout = Duration(seconds: 8);
  static const _streamTimeout = Duration(seconds: 8);
  static const _mediaProbeTimeout = Duration(seconds: 14);
  static const _lookupTimeout = Duration(seconds: 20);
  static const _downloadMediaProbeTimeout = Duration(seconds: 28);
  static const _downloadLookupTimeout = Duration(seconds: 55);
  static const _totalLookupTimeout = Duration(seconds: 35);
  static const _totalDownloadLookupTimeout = Duration(seconds: 90);
  static const _manifestTtl = Duration(minutes: 10);
  static const _verifiedStreamTtl = Duration(minutes: 1);
  static const _maximumVerifiedStreams = 12;
  static const _maximumMatchingCandidates = 5;

  final BoundedAudioHttpTransport _transport;
  final DateTime Function() _now;
  final _manifests = <Uri, ({_Manifest manifest, DateTime expiresAt})>{};
  final _pendingManifests = <Uri, Future<_Manifest>>{};
  final _verifiedStreams =
      <
        (Uri, String, AudioExtensionProtocol, String, Duration),
        ({AudioStreamResolution resolution, DateTime expiresAt})
      >{};
  bool _disposed = false;

  Future<AudioExtension> load(String url) async {
    final parsed = audioExtensionHttpsUri(url);
    if (parsed == null) {
      throw const AudioExtensionException(AudioExtensionError.invalidUrl);
    }
    final segments = parsed.pathSegments;
    final uri =
        segments.isNotEmpty && segments.last.toLowerCase().endsWith('.json,')
        ? _withPath(parsed, [
            ...segments.take(segments.length - 1),
            segments.last.substring(0, segments.last.length - 1),
          ])
        : parsed;
    final path = uri.path.toLowerCase();
    if (uri.origin == 'https://tracks.monochrome.st' &&
        (path.isEmpty || path == '/')) {
      return AudioExtension(
        id: 'monochrome',
        name: 'Monochrome',
        manifestUri: uri,
        protocol: AudioExtensionProtocol.monochrome,
      );
    }
    if (uri.origin == 'https://archive.org' && (path.isEmpty || path == '/')) {
      return AudioExtension(
        id: 'archive-flac',
        name: 'Internet Archive FLAC',
        manifestUri: uri.replace(path: ''),
        protocol: AudioExtensionProtocol.internetArchive,
      );
    }
    if (PencariMusicAudioSource.isServiceUri(uri) &&
        uri.pathSegments.where((segment) => segment.isNotEmpty).lastOrNull ==
            'music') {
      return AudioExtension(
        id: 'pencarimusic',
        name: 'PencariMusic Hi-Res 24-bit',
        manifestUri: uri,
        protocol: AudioExtensionProtocol.pencariMusic,
      );
    }
    if (const [
      '.sflx',
      '.spotiflac-ext',
      '.mornye-ext',
      '.js',
    ].any(path.endsWith)) {
      throw const AudioExtensionException(AudioExtensionError.unsupported);
    }
    if (path.endsWith('.json')) {
      return (await _manifest(uri, refresh: true)).extension;
    }
    final manifestUri = _withPath(uri, [
      ..._baseSegments(uri),
      'manifest.json',
    ]);
    try {
      return (await _manifest(manifestUri, refresh: true)).extension;
    } on AudioExtensionException catch (error) {
      if (error.reason != AudioExtensionError.unsupported) rethrow;
      return (await _manifest(uri, refresh: true)).extension;
    }
  }

  /// Imports a standalone add-on or the HTTP services described by a catalog.
  Future<List<AudioExtension>> loadSources(String url) async {
    try {
      return [await load(url)];
    } on _AudioExtensionModuleIndex catch (catalog) {
      return _loadCatalogSources(catalog);
    }
  }

  Future<List<AudioExtension>> _loadCatalogSources(
    _AudioExtensionModuleIndex catalog,
  ) async {
    // WioLand publishes the source descriptors used to generate its modules
    // in a sibling JSON file. Read the HTTP URLs from those descriptors.
    if (!const {
      'art.wiochord.lossless',
      'art.wiojelt.bitchord.modules',
    }.contains(catalog.id)) {
      throw catalog;
    }
    final entries = <String, String>{
      for (final entry in catalog.entries.whereType<Map>())
        if (entry['type'] == 'MODULE' &&
            entry['id'] is String &&
            entry['download'] is String)
          entry['id'] as String: entry['download'] as String,
    };
    final descriptorsUri = _withPath(catalog.uri, [
      ..._baseSegments(catalog.uri),
      'sources.json',
    ]);
    final Object? descriptors;
    try {
      descriptors = (await _jsonDocument(
        descriptorsUri,
        timeout: _manifestTimeout,
      )).body;
    } on Exception {
      throw const AudioExtensionException(
        AudioExtensionError.noAvailableSources,
      );
    }
    if (descriptors is! List) {
      throw const AudioExtensionException(
        AudioExtensionError.noAvailableSources,
      );
    }
    final urls = <Uri, AudioExtension?>{};
    String? aggregateId;
    String? aggregateName;
    for (final descriptor in descriptors.whereType<Map>()) {
      final id = audioExtensionText(descriptor['id'], maximumLength: 128);
      final uri = audioExtensionHttpsUri(descriptor['url']);
      if (id == null ||
          entries['wiojelt-$id'] != 'modules/$id.js' ||
          uri == null) {
        continue;
      }
      switch (descriptor['type']) {
        case 'addon':
          urls.putIfAbsent(uri, () => null);
        case 'monochrome':
          urls[uri] = AudioExtension(
            id: id,
            name: audioExtensionText(descriptor['name']) ?? 'Monochrome',
            manifestUri: uri,
            protocol: AudioExtensionProtocol.monochrome,
          );
        case 'pencarimusic':
          urls[uri] = AudioExtension(
            id: id,
            name: audioExtensionText(descriptor['name']) ?? 'PencariMusic',
            manifestUri: uri,
            protocol: AudioExtensionProtocol.pencariMusic,
          );
        case 'archive':
          urls[uri] = AudioExtension(
            id: id,
            name:
                audioExtensionText(descriptor['name']) ??
                'Internet Archive FLAC',
            manifestUri: uri,
            protocol: AudioExtensionProtocol.internetArchive,
          );
        case 'wiochord-lossless':
          aggregateId = id;
          aggregateName =
              audioExtensionText(descriptor['name']) ?? 'Wiochord Lossless';
      }
    }
    final extensions = <Uri, AudioExtension>{};
    final loaded = await Future.wait(
      urls.entries.take(8).map((entry) async {
        if (entry.value != null) return entry.value;
        try {
          return await load(entry.key.toString());
        } on Exception {
          // A restricted or unavailable member cannot block usable siblings.
          return null;
        }
      }),
    );
    for (final extension in loaded.whereType<AudioExtension>()) {
      extensions[extension.manifestUri] = catalog.allowDownloads
          ? extension
          : extension.copyWith(allowDownloads: false);
    }
    if (extensions.isEmpty) {
      throw const AudioExtensionException(
        AudioExtensionError.noAvailableSources,
      );
    }
    // The composite module shares Monochrome's URL. Give it the catalog's
    // distinct identity and reference the installed physical sources instead
    // of querying the same backend as two independent services.
    final members = extensions.values
        .where(
          (extension) => const {
            AudioExtensionProtocol.monochrome,
            AudioExtensionProtocol.pencariMusic,
            AudioExtensionProtocol.internetArchive,
          }.contains(extension.protocol),
        )
        .map((extension) => extension.manifestUri)
        .toList();
    return [
      if (aggregateId != null && members.isNotEmpty)
        AudioExtension(
          id: aggregateId,
          name: aggregateName!,
          manifestUri: catalog.uri,
          protocol: AudioExtensionProtocol.wiochordLossless,
          memberUris: List.unmodifiable(members),
          allowDownloads: catalog.allowDownloads,
        ),
      ...extensions.values,
    ];
  }

  Future<AudioStreamResolution?> findUpgrade(
    TrackInfo track, {
    required List<AudioExtension> extensions,
    bool forDownload = false,
    Uri? preferredManifestUri,
    bool allowCached = true,
    bool Function()? shouldContinue,
  }) async {
    final duration = track.duration;
    if (duration == null || duration <= Duration.zero) return null;
    final queries = _matcher.searchQueries(track);
    if (queries.isEmpty) return null;
    final lookupTimeout = forDownload ? _downloadLookupTimeout : _lookupTimeout;
    final mediaProbeTimeout = forDownload
        ? _downloadMediaProbeTimeout
        : _mediaProbeTimeout;
    final totalTimeout = forDownload
        ? _totalDownloadLookupTimeout
        : _totalLookupTimeout;
    final totalElapsed = Stopwatch()..start();
    bool stillSelected() => !_disposed && (shouldContinue?.call() ?? true);
    AudioStreamResolution? best;

    final eligible = extensions
        .where(
          (extension) =>
              extension.enabled && (!forDownload || extension.allowDownloads),
        )
        .toList();
    final group = eligible
        .where(
          (extension) =>
              extension.manifestUri == preferredManifestUri &&
              extension.protocol == AudioExtensionProtocol.wiochordLossless,
        )
        .firstOrNull;
    final preferredUris = group == null
        ? {?preferredManifestUri}
        : group.memberUris.toSet();
    final concrete = <Uri, AudioExtension>{
      for (final extension in eligible)
        if (extension.protocol != AudioExtensionProtocol.wiochordLossless)
          extension.manifestUri: extension,
    };
    final ordered = [
      for (final uri in preferredUris)
        if (concrete[uri] case final AudioExtension extension) extension,
      ...concrete.values.where(
        (extension) => !preferredUris.contains(extension.manifestUri),
      ),
    ];
    Future<AudioStreamResolution?> resolveSource(
      AudioExtension extension,
      Duration sourceBudget,
      bool Function() batchCurrent,
    ) async {
      final elapsed = Stopwatch()..start();
      Duration timeRemaining() => _limitTimeout(
        sourceBudget - elapsed.elapsed,
        totalTimeout - totalElapsed.elapsed,
      );
      bool selected() => stillSelected() && batchCurrent();
      bool current() => selected() && timeRemaining() > Duration.zero;
      if (!current()) return null;
      try {
        _Manifest? manifest;
        if (extension.protocol == AudioExtensionProtocol.bitChord) {
          manifest = await _manifest(
            extension.manifestUri,
          ).timeout(timeRemaining());
          if (!current() ||
              manifest.extension.id != extension.id ||
              (forDownload && !manifest.extension.allowDownloads)) {
            return null;
          }
        }

        // Reuse the recent verified entity in either direction, including
        // when a queued download/player request has resolved another song.
        // Source eligibility and the fresh-manifest checks above still apply.
        final key = (
          extension.manifestUri,
          extension.id,
          extension.protocol,
          track.id,
          duration,
        );
        final now = _now();
        _verifiedStreams.removeWhere(
          (_, value) => !now.isBefore(value.expiresAt),
        );
        if (!allowCached) _verifiedStreams.remove(key);
        final verified = _verifiedStreams[key];
        final AudioStreamResolution? resolution;
        if (allowCached && track.id.isNotEmpty && verified != null) {
          resolution = verified.resolution;
        } else if (extension.protocol == AudioExtensionProtocol.monochrome) {
          resolution = await _findMonochrome(
            extension,
            track,
            queries,
            current: current,
            timeout: timeRemaining,
            probeTimeout: mediaProbeTimeout,
          );
        } else if (extension.protocol == AudioExtensionProtocol.pencariMusic) {
          resolution = await _findPencariMusic(
            extension,
            track,
            queries,
            current: current,
            timeout: timeRemaining,
            probeTimeout: mediaProbeTimeout,
          );
        } else if (extension.protocol ==
            AudioExtensionProtocol.internetArchive) {
          resolution = await _findInternetArchive(
            extension,
            track,
            queries,
            current: current,
            timeout: timeRemaining,
            probeTimeout: mediaProbeTimeout,
          );
        } else if (manifest != null) {
          resolution = await _findRecording(
            manifest,
            track,
            queries,
            current: current,
            timeout: timeRemaining,
            probeTimeout: mediaProbeTimeout,
          );
        } else {
          resolution = null;
        }
        if (!selected() || resolution == null) return null;
        if (track.id.isNotEmpty && (!allowCached || verified == null)) {
          _verifiedStreams.remove(key);
          _verifiedStreams[key] = (
            resolution: resolution,
            expiresAt: _now().add(_verifiedStreamTtl),
          );
          while (_verifiedStreams.length > _maximumVerifiedStreams) {
            _verifiedStreams.remove(_verifiedStreams.keys.first);
          }
        }
        return resolution;
      } on Exception {
        // An optional source can miss, time out or become unavailable while
        // the already-selected stream continues playing.
        return null;
      }
    }

    bool canCompareTogether(AudioExtension first, AudioExtension second) {
      const nativeProtocols = {
        AudioExtensionProtocol.monochrome,
        AudioExtensionProtocol.pencariMusic,
        AudioExtensionProtocol.internetArchive,
      };
      return !forDownload &&
          (preferredManifestUri == null || group != null) &&
          nativeProtocols.contains(first.protocol) &&
          nativeProtocols.contains(second.protocol) &&
          first.manifestUri.origin != second.manifestUri.origin &&
          (group == null ||
              preferredUris.contains(first.manifestUri) ==
                  preferredUris.contains(second.manifestUri));
    }

    // Try the first preferred/automatic source without speculative traffic.
    // If it is not the maximum supported FLAC, overlap at most two remaining
    // native catalog lookups on different origins. Each verifies only a
    // bounded prefix; explicit preferences and bulk download scans stay serial.
    for (var index = 0; index < ordered.length;) {
      final extension = ordered[index];
      if (!stillSelected()) return null;
      if (totalElapsed.elapsed >= totalTimeout) break;
      if (group != null &&
          best != null &&
          !preferredUris.contains(extension.manifestUri)) {
        break;
      }
      final count =
          index > 0 &&
              index + 1 < ordered.length &&
              canCompareTogether(extension, ordered[index + 1])
          ? 2
          : 1;
      final remaining = totalTimeout - totalElapsed.elapsed;
      final remainingSources = ordered.length - index;
      // A pair shares the wall-clock budget of its two positions, rather
      // than taking time reserved for subsequent sources.
      final budget = _limitTimeout(
        lookupTimeout,
        Duration(
          microseconds: remaining.inMicroseconds * count ~/ remainingSources,
        ),
      );
      var batchActive = true;
      // Capture unexpected errors eagerly while the other member is running.
      // Results are consumed in original preference order for equal quality.
      Future<
        ({AudioStreamResolution? resolution, Object? error, StackTrace? stack})
      >
      lookup(AudioExtension source) async {
        try {
          return (
            resolution: await resolveSource(source, budget, () => batchActive),
            error: null,
            stack: null,
          );
        } catch (error, stack) {
          return (resolution: null, error: error, stack: stack);
        }
      }

      final pending = [
        for (final source in ordered.skip(index).take(count)) lookup(source),
      ];
      try {
        for (var offset = 0; offset < count; offset++) {
          final result = await pending[offset];
          if (!stillSelected()) return null;
          if (result.error != null) {
            Error.throwWithStackTrace(result.error!, result.stack!);
          }
          final resolution = result.resolution;
          if (resolution == null) continue;
          if (_betterFlac(resolution, best)) best = resolution;
          if (ordered[index + offset].manifestUri == preferredManifestUri ||
              _maximumFlacQuality(resolution)) {
            return resolution;
          }
        }
      } finally {
        // A pending peer cannot issue new requests or write the verification
        // cache after this batch yields a decisive result or becomes stale.
        batchActive = false;
      }
      index += count;
    }
    if (!stillSelected()) return null;
    return best;
  }

  Future<_Manifest> _manifest(Uri uri, {bool refresh = false}) async {
    if (_disposed || audioExtensionHttpsUri(uri.toString()) == null) {
      throw const AudioExtensionException(AudioExtensionError.invalidUrl);
    }
    final cached = _manifests[uri];
    if (!refresh && cached != null && _now().isBefore(cached.expiresAt)) {
      return cached.manifest;
    }
    return _pendingManifests.putIfAbsent(uri, () async {
      try {
        final document = await _jsonDocument(uri, timeout: _manifestTimeout);
        final body = document.body;
        final manifest = _Manifest.parse(
          document.uri,
          body is Map ? body : null,
        );
        if (!_disposed) {
          _manifests.remove(document.uri);
          _manifests[document.uri] = (
            manifest: manifest,
            expiresAt: _now().add(_manifestTtl),
          );
          if (_manifests.length > 32) _manifests.remove(_manifests.keys.first);
        }
        return manifest;
      } on AudioExtensionException {
        rethrow;
      } on Exception {
        throw const AudioExtensionException(AudioExtensionError.unavailable);
      } finally {
        _pendingManifests.remove(uri);
      }
    });
  }

  Future<AudioStreamResolution?> _findRecording(
    _Manifest manifest,
    TrackInfo track,
    List<String> queries, {
    required bool Function() current,
    required Duration Function() timeout,
    required Duration probeTimeout,
  }) async {
    AudioStreamResolution? best;
    for (final quality in manifest.qualities) {
      if (!current()) break;
      try {
        final audio = await _findRecordingAtQuality(
          manifest,
          quality,
          track,
          queries,
          current: current,
          timeout: timeout,
          probeTimeout: probeTimeout,
        );
        if (audio != null && _betterFlac(audio, best)) {
          best = audio;
        }
        if (best != null && _maximumFlacQuality(best)) break;
      } on AudioExtensionException catch (error) {
        if (error.reason == AudioExtensionError.restricted) rethrow;
        // An advertised quality may be unavailable for this recording.
      } on Exception {
        // Keep a verified result while checking other available renditions.
      }
    }
    return best;
  }

  Future<AudioStreamResolution?> _findRecordingAtQuality(
    _Manifest manifest,
    String quality,
    TrackInfo track,
    List<String> queries, {
    required bool Function() current,
    required Duration Function() timeout,
    required Duration probeTimeout,
  }) async {
    final attempted = <String>{};
    AudioStreamResolution? best;
    for (final query in queries) {
      if (!current() || attempted.length >= _maximumMatchingCandidates) break;
      final response = await _json(
        manifest.endpoint(['search'], quality, {'q': query}),
        timeout: _limitTimeout(timeout(), _searchTimeout),
        shouldContinue: current,
      );
      if (!current()) return best;
      final rows = response?['tracks'];
      if (rows is! List) continue;
      final results = <String, _Candidate>{};
      for (final row in rows.take(20)) {
        final candidate = _Candidate.parse(row);
        if (candidate != null) {
          results.putIfAbsent(candidate.recording.id, () => candidate);
        }
      }
      final matches = _matcher.rankedMatches(
        track,
        results.values.map((row) => row.recording),
        // Some HTTP catalogs omit the duration. The FLAC header must still
        // prove that the stream fits the selected recording.
        allowMissingDuration: true,
      );
      for (final match in matches) {
        if (!current() || attempted.length >= _maximumMatchingCandidates) {
          break;
        }
        if (!attempted.add(match.id)) continue;
        try {
          final candidate = results[match.id]!;
          Map<Object?, Object?>? stream;
          if (manifest.hasStream) {
            stream = await _json(
              manifest.endpoint(['stream', match.id], quality),
              timeout: _limitTimeout(timeout(), _streamTimeout),
              shouldContinue: current,
            );
            if (stream == null && candidate.streamUrl == null && current()) {
              // Older bridges use a query argument for the same opaque ID.
              stream = await _json(
                manifest.endpoint(['stream'], quality, {'id': match.id}),
                timeout: _limitTimeout(timeout(), _streamTimeout),
                shouldContinue: current,
              );
            }
          }
          if (!current()) return best;
          if (stream != null &&
              (_flag(stream['encrypted']) ||
                  !const {'none', 'direct', ''}.contains(
                    '${stream['manifest'] ?? ''}'.toLowerCase().trim(),
                  ))) {
            continue;
          }
          final uri = audioExtensionHttpsUri(
            stream?['url'] ??
                stream?['streamURL'] ??
                stream?['streamUrl'] ??
                candidate.streamUrl,
          );
          if (uri == null) continue;
          final identity = jsonEncode([
            manifest.extension.manifestUri.toString(),
            match.id,
          ]);
          final audio = await _probeFlac(
            uri,
            duration: track.duration!,
            formatId: sha256.convert(utf8.encode(identity)).toString(),
            headers: _mediaHeaders(stream?['headers']),
            timeout: _limitTimeout(timeout(), probeTimeout),
            shouldContinue: current,
          );
          if (audio != null && _betterFlac(audio, best)) {
            best = audio;
          }
          if (best != null && _maximumFlacQuality(best)) return best;
        } on AudioExtensionException catch (error) {
          if (error.reason == AudioExtensionError.restricted) rethrow;
        } on Exception {
          // A bad rendition does not disqualify the other verified matches.
        }
      }
      // A broader title-only query is a fallback for the primary query, not
      // a reason to search unrelated releases after verifying this recording.
      if (best != null) break;
    }
    return best;
  }

  Future<AudioStreamResolution?> _findMonochrome(
    AudioExtension extension,
    TrackInfo track,
    List<String> queries, {
    required bool Function() current,
    required Duration Function() timeout,
    required Duration probeTimeout,
  }) async {
    final attempted = <String>{};
    AudioStreamResolution? best;
    for (final query in queries) {
      if (!current()) break;
      final result = await _jsonDocument(
        MonochromeAudioSource.searchUri(extension.manifestUri, query),
        timeout: _limitTimeout(timeout(), _searchTimeout),
        shouldContinue: current,
      );
      final matches = _matcher.rankedMatches(
        track,
        MonochromeAudioSource.parseSearch(result.body),
      );
      for (final match in matches) {
        if (!current() || attempted.length >= _maximumMatchingCandidates) {
          break;
        }
        if (!attempted.add(match.id)) continue;
        final identity = '${extension.manifestUri}\u0000${match.id}';
        try {
          final audio = await _probeFlac(
            MonochromeAudioSource.streamUri(extension.manifestUri, match.id),
            duration: track.duration!,
            formatId: sha256.convert(utf8.encode(identity)).toString(),
            headers: const {
              'User-Agent': _appUserAgent,
              'Accept': 'audio/flac, application/octet-stream, */*',
            },
            timeout: _limitTimeout(timeout(), probeTimeout),
            shouldContinue: current,
            // Monochrome can send range headers promptly and stall before the
            // first bytes. Probe the same GET used for playback and downloads,
            // then close it as soon as STREAMINFO has arrived.
            requestRange: false,
          );
          if (audio != null && _betterFlac(audio, best)) {
            best = audio;
          }
          if (best != null && _maximumFlacQuality(best)) return best;
        } on AudioExtensionException catch (error) {
          if (error.reason == AudioExtensionError.restricted) rethrow;
        } on Exception {
          // Continue when one rendition's CDN is slow or unavailable.
        }
      }
      if (best != null || attempted.length >= _maximumMatchingCandidates) break;
    }
    return best;
  }

  Future<AudioStreamResolution?> _findPencariMusic(
    AudioExtension extension,
    TrackInfo track,
    List<String> queries, {
    required bool Function() current,
    required Duration Function() timeout,
    required Duration probeTimeout,
  }) async {
    final attempted = <String>{};
    AudioStreamResolution? best;
    for (final query in queries) {
      if (!current() || attempted.length >= _maximumMatchingCandidates) break;
      final response = await _jsonDocument(
        PencariMusicAudioSource.searchUri(extension.manifestUri, query),
        timeout: _limitTimeout(timeout(), _searchTimeout),
        shouldContinue: current,
        allowMetadataRedirect: PencariMusicAudioSource.allowsMetadataRedirect,
      );
      final matches = _matcher.rankedMatches(
        track,
        PencariMusicAudioSource.parseSearch(response.body),
        allowMissingDuration: true,
      );
      for (final match in matches) {
        if (!current() || attempted.length >= _maximumMatchingCandidates) break;
        if (!attempted.add(match.id)) continue;
        try {
          final stream = await _json(
            PencariMusicAudioSource.streamUri(extension.manifestUri, match.id),
            timeout: _limitTimeout(timeout(), _streamTimeout),
            shouldContinue: current,
            allowMetadataRedirect:
                PencariMusicAudioSource.allowsMetadataRedirect,
          );
          if (!current()) return best;
          if (stream == null ||
              _flag(stream['encrypted']) ||
              !const {
                'none',
                'direct',
                '',
              }.contains('${stream['manifest'] ?? ''}'.toLowerCase().trim())) {
            continue;
          }
          final uri = audioExtensionHttpsUri(
            stream['url'] ?? stream['streamUrl'] ?? stream['streamURL'],
          );
          if (uri == null) continue;
          final audio = await _probeFlac(
            uri,
            duration: track.duration!,
            formatId: sha256
                .convert(
                  utf8.encode(
                    jsonEncode([extension.manifestUri.toString(), match.id]),
                  ),
                )
                .toString(),
            headers: _mediaHeaders(stream['headers']),
            timeout: _limitTimeout(timeout(), probeTimeout),
            shouldContinue: current,
          );
          if (audio != null && _betterFlac(audio, best)) best = audio;
          if (best != null && _maximumFlacQuality(best)) return best;
        } on AudioExtensionException catch (error) {
          if (error.reason == AudioExtensionError.restricted) rethrow;
        } on Exception {
          // A failed rendition does not invalidate other matching tracks.
        }
      }
      if (best != null) break;
    }
    return best;
  }

  Future<AudioStreamResolution?> _findInternetArchive(
    AudioExtension extension,
    TrackInfo track,
    List<String> queries, {
    required bool Function() current,
    required Duration Function() timeout,
    required Duration probeTimeout,
  }) async {
    final attemptedItems = <String>{};
    final attemptedFiles = <String>{};
    AudioStreamResolution? best;
    // Album terms can locate an item whose searchable metadata does not
    // include the song title. File-level matching remains mandatory.
    final album = track.album?.trim();
    final artist = track.artists.firstOrNull ?? track.artist;
    final searchQueries = <(String, String?)>{
      (queries.last, artist),
      if (album != null && album.isNotEmpty) (album, artist),
      (queries.last, null),
      if (album != null && album.isNotEmpty) (album, null),
    };
    for (final query in searchQueries) {
      if (!current() ||
          attemptedItems.length >= InternetArchiveAudioSource.resultLimit) {
        break;
      }
      final response = await _jsonDocument(
        InternetArchiveAudioSource.searchUri(
          extension.manifestUri,
          query.$1,
          artist: query.$2,
        ),
        timeout: _limitTimeout(timeout(), _searchTimeout),
        shouldContinue: current,
      );
      final candidates = <String, ArchiveAudioFile>{};
      for (final item in InternetArchiveAudioSource.parseSearch(
        response.body,
      )) {
        // Leave time for the actual media prefix validation rather than
        // spending the complete lookup budget on unrelated item metadata.
        if (!current() ||
            timeout() <= const Duration(seconds: 3) ||
            attemptedItems.length >= InternetArchiveAudioSource.resultLimit) {
          break;
        }
        if (!attemptedItems.add(item.id)) continue;
        try {
          final metadata = await _jsonDocument(
            InternetArchiveAudioSource.metadataUri(
              extension.manifestUri,
              item.id,
            ),
            timeout: _limitTimeout(
              timeout() - const Duration(seconds: 3),
              const Duration(seconds: 4),
            ),
            shouldContinue: current,
            maximumBytes: 1024 * 1024,
          );
          for (final file in InternetArchiveAudioSource.parseFiles(
            extension.manifestUri,
            item,
            metadata.body,
          )) {
            candidates.putIfAbsent(file.recording.id, () => file);
          }
        } on Exception {
          // Public items may disappear or become restricted between queries.
        }
      }
      final matches = _matcher.rankedMatches(
        track,
        candidates.values.map((candidate) => candidate.recording),
        allowMissingDuration: true,
      );
      for (final match in matches) {
        if (!current() || attemptedFiles.length >= _maximumMatchingCandidates) {
          break;
        }
        if (!attemptedFiles.add(match.id)) continue;
        try {
          final audio = await _probeFlac(
            candidates[match.id]!.uri,
            duration: track.duration!,
            formatId: sha256
                .convert(
                  utf8.encode(
                    jsonEncode([extension.manifestUri.toString(), match.id]),
                  ),
                )
                .toString(),
            headers: _mediaHeaders(null),
            timeout: _limitTimeout(timeout(), probeTimeout),
            shouldContinue: current,
          );
          if (audio != null && _betterFlac(audio, best)) best = audio;
          if (best != null && _maximumFlacQuality(best)) return best;
        } on Exception {
          // Never use a different file merely because the first is restricted.
          // Other independently matched public files may still be valid.
        }
      }
      if (best != null) break;
    }
    return best;
  }

  Future<Map<Object?, Object?>?> _json(
    Uri uri, {
    required Duration timeout,
    bool Function()? shouldContinue,
    bool Function(Uri from, Uri to)? allowMetadataRedirect,
  }) async {
    final document = await _jsonDocument(
      uri,
      timeout: timeout,
      shouldContinue: shouldContinue,
      allowMetadataRedirect: allowMetadataRedirect,
    );
    final body = document.body;
    if (body == null) return null;
    if (body is Map<Object?, Object?>) return body;
    throw const AudioExtensionException(AudioExtensionError.unsupported);
  }

  Future<({Uri uri, Object? body})> _jsonDocument(
    Uri uri, {
    required Duration timeout,
    bool Function()? shouldContinue,
    int maximumBytes = 256 * 1024,
    bool Function(Uri from, Uri to)? allowMetadataRedirect,
  }) async {
    final result = await _get(
      uri,
      headers: _jsonHeaders,
      timeout: timeout,
      shouldContinue: shouldContinue,
      maximumBytes: maximumBytes,
      allowMetadataRedirect: allowMetadataRedirect,
    );
    final response = result.response;
    if (response.statusCode == 404 || response.statusCode == 204) {
      return (uri: result.uri, body: null);
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const AudioExtensionException(AudioExtensionError.restricted);
    }
    if (response.statusCode != 200) {
      throw const AudioExtensionException(AudioExtensionError.unavailable);
    }
    try {
      return (uri: result.uri, body: jsonDecode(utf8.decode(response.body)));
    } on FormatException {
      // HTML application pages and extension archives are different formats.
    }
    throw const AudioExtensionException(AudioExtensionError.unsupported);
  }

  Future<AudioStreamResolution?> _probeFlac(
    Uri uri, {
    required Duration duration,
    required String formatId,
    required Map<String, String> headers,
    required Duration timeout,
    bool requestRange = true,
    bool Function()? shouldContinue,
  }) async {
    final elapsed = Stopwatch()..start();
    Future<
      ({
        Uri uri,
        BoundedAudioHttpResponse response,
        Map<String, String> headers,
      })
    >
    probe(bool range, Duration budget) => _get(
      uri,
      headers: {
        ...headers,
        if (range) 'Range': 'bytes=0-${FlacStreamInfo.prefixLength - 1}',
        'Accept-Encoding': 'identity',
      },
      timeout: budget,
      probe: true,
      shouldContinue: shouldContinue,
    );
    // Some origins implement a regular GET but reject or stall ranged GETs.
    // Keep a bounded portion of the same deadline for a regular-prefix probe.
    final rangeBudget = _limitTimeout(timeout, const Duration(seconds: 3));
    ({Uri uri, BoundedAudioHttpResponse response, Map<String, String> headers})?
    result;
    try {
      result = await probe(requestRange, requestRange ? rangeBudget : timeout);
    } on Exception catch (error) {
      if (!requestRange || !_isTransientNetworkError(error)) rethrow;
    }
    if (shouldContinue?.call() == false) return null;
    if (requestRange &&
        (result == null ||
            const {400, 405, 416, 501}.contains(result.response.statusCode) ||
            (result.response.statusCode == 206 &&
                _flacContentLength(result.response) == null)) &&
        timeout - elapsed.elapsed > Duration.zero) {
      result = await probe(false, timeout - elapsed.elapsed);
    }
    if (result == null) return null;
    final response = result.response;
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const AudioExtensionException(AudioExtensionError.restricted);
    }
    if (response.statusCode != 200 && response.statusCode != 206) return null;
    final info = FlacStreamInfo.fromPrefix(response.body);
    if (info == null ||
        !AudioFormatDetails(
          codec: 'flac',
          sampleRate: info.sampleRate,
          bitDepth: info.bitDepth,
          channels: info.channels,
        ).isSupportedExternalFlac ||
        info.sampleCount == 0) {
      return null;
    }
    final measuredDuration = Duration(
      microseconds:
          info.sampleCount * Duration.microsecondsPerSecond ~/ info.sampleRate,
    );
    final milliseconds = measuredDuration.inMilliseconds;
    if (milliseconds <= 0 ||
        (duration - measuredDuration).abs() > audioUpgradeDurationTolerance) {
      return null;
    }
    final length = _flacContentLength(response);
    if ((response.statusCode == 206 && length == null) ||
        (length != null &&
            (length <= FlacStreamInfo.prefixLength ||
                length > 100 * 1024 * 1024 * 1024))) {
      return null;
    }
    final bitrate = length == null ? null : length * 8000 ~/ milliseconds;
    return AudioStreamResolution(
      source: AudioStreamSource.audioExtension,
      streamUrl: result.uri.toString(),
      streamExtension: 'flac',
      streamMimeType: 'audio/flac',
      codec: 'flac',
      formatId: sha256.convert([
        ...utf8.encode(formatId),
        ...response.body.take(FlacStreamInfo.prefixLength),
      ]).toString(),
      bitrate: bitrate,
      sampleRate: info.sampleRate,
      channels: info.channels,
      bitDepth: info.bitDepth,
      contentLength: length,
      rangedContentLength:
          response.statusCode == 206 ||
              response.headers['accept-ranges']?.toLowerCase() == 'bytes'
          ? length
          : null,
      httpHeaders: Map.unmodifiable({
        for (final key in headers.keys)
          if (result.headers.containsKey(key)) key: result.headers[key]!,
      }),
    );
  }

  int? _flacContentLength(BoundedAudioHttpResponse response) =>
      switch (response.statusCode) {
        206 => int.tryParse(
          RegExp(
                '^bytes 0-${FlacStreamInfo.prefixLength - 1}/([0-9]+)\$',
              ).firstMatch(response.headers['content-range'] ?? '')?.group(1) ??
              '',
        ),
        _ => int.tryParse(response.headers['content-length'] ?? ''),
      };

  Future<
    ({Uri uri, BoundedAudioHttpResponse response, Map<String, String> headers})
  >
  _get(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    int maximumBytes = 256 * 1024,
    bool Function(Uri from, Uri to)? allowMetadataRedirect,
    bool probe = false,
    bool Function()? shouldContinue,
  }) async {
    final elapsed = Stopwatch()..start();
    bool current() => !_disposed && (shouldContinue?.call() ?? true);
    var remainingRedirects = 2;
    var remainingRetries = 1;
    Future<bool> retry([BoundedAudioHttpResponse? response]) async {
      if (remainingRetries == 0 || !current()) return false;
      final seconds = int.tryParse(response?.headers['retry-after'] ?? '');
      final wait = seconds != null && seconds > 0
          ? Duration(seconds: seconds)
          : const Duration(milliseconds: 250);
      if (timeout - elapsed.elapsed <= wait) return false;
      remainingRetries--;
      await Future<void>.delayed(wait);
      return current() && timeout - elapsed.elapsed > Duration.zero;
    }

    while (current()) {
      final remaining = timeout - elapsed.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Audio source request exceeded deadline');
      }
      final BoundedAudioHttpResponse response;
      try {
        response = await _transport.get(
          uri,
          headers: headers,
          maximumBytes: probe ? FlacStreamInfo.prefixLength : maximumBytes,
          readPrefix: probe,
          timeout: remaining,
        );
      } on Exception catch (error) {
        if (_isTransientNetworkError(error) && await retry()) continue;
        rethrow;
      }
      if (const {408, 429, 500, 502, 503, 504}.contains(response.statusCode) &&
          await retry(response)) {
        continue;
      }
      if (!const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        return (uri: uri, response: response, headers: headers);
      }
      final location = response.headers['location'];
      final redirected = location == null
          ? null
          : audioExtensionHttpsUri(uri.resolve(location).toString());
      if (redirected == null ||
          remainingRedirects <= 0 ||
          (!probe &&
              redirected.origin != uri.origin &&
              !(allowMetadataRedirect?.call(uri, redirected) ?? false))) {
        throw const AudioExtensionException(AudioExtensionError.unavailable);
      }
      remainingRedirects--;
      if (redirected.origin != uri.origin) {
        headers = Map.of(headers)
          ..remove('Referer')
          ..remove('Origin');
      }
      uri = redirected;
    }
    throw const AudioExtensionException(AudioExtensionError.unavailable);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _manifests.clear();
    _pendingManifests.clear();
    _verifiedStreams.clear();
    await _transport.close();
  }
}

Duration _limitTimeout(Duration remaining, Duration limit) =>
    remaining < limit ? remaining : limit;

bool _betterFlac(
  AudioStreamResolution candidate,
  AudioStreamResolution? current,
) =>
    current == null ||
    candidate.bitDepth! > current.bitDepth! ||
    (candidate.bitDepth == current.bitDepth &&
        candidate.sampleRate! > current.sampleRate!);

// The decoder supports the selected source range up to stereo 24-bit/192 kHz.
// Once verified, no other supported FLAC can improve on this result.
bool _maximumFlacQuality(AudioStreamResolution audio) =>
    audio.bitDepth == 24 && audio.sampleRate == 192000;

bool _isTransientNetworkError(Object error) =>
    error is TimeoutException ||
    error is SocketException ||
    error is HttpException;

class _Manifest {
  const _Manifest(
    this.extension,
    this.hasStream,
    this.parameters,
    this.qualities,
  );

  final AudioExtension extension;
  final bool hasStream;
  final Map<String, String> parameters;
  final List<String> qualities;

  static _Manifest parse(Uri manifestUri, Map<Object?, Object?>? body) {
    final id = audioExtensionText(body?['id'], maximumLength: 256);
    if (id == null || body == null) {
      throw const AudioExtensionException(AudioExtensionError.unsupported);
    }
    if (_flag(body['bitchordAuth'])) {
      throw const AudioExtensionException(
        AudioExtensionError.officialClientOnly,
      );
    }
    if (_flag(body['checkValidLossless'])) {
      throw const AudioExtensionException(AudioExtensionError.outputRequired);
    }
    final allowDownloads = !_flag(body['allowDownloads'], falseValue: true);
    final modules = body['category:music'];
    if (modules is List) {
      throw _AudioExtensionModuleIndex(
        manifestUri,
        id,
        modules,
        allowDownloads,
      );
    }
    final resources = body['resources'];
    if ((resources is List && !resources.contains('search')) ||
        body['entry'] != null ||
        body['modules'] != null ||
        modules != null) {
      throw const AudioExtensionException(AudioExtensionError.unsupported);
    }
    final extension = AudioExtension(
      id: id,
      name: audioExtensionText(body['name'], maximumLength: 256) ?? id,
      manifestUri: manifestUri,
      allowDownloads: allowDownloads,
    );
    final settings = body['settings'];
    final parameters = <String, String>{};
    var qualities = const ['LOSSLESS'];
    if (settings is List) {
      for (final setting in settings.whereType<Map>().take(20)) {
        final key = audioExtensionText(setting['key'], maximumLength: 128);
        if (key == 'quality' || key == 'audio_quality') {
          qualities = _losslessQualityOptions(
            setting['options'],
            setting['default'],
          );
        } else if (key != null && !const {'q', 'atmos'}.contains(key)) {
          final value = setting['default'];
          final text = switch (value) {
            bool() || num() => value.toString(),
            _ => audioExtensionText(value),
          };
          if (text != null) parameters[key] = text;
        }
      }
    }
    return _Manifest(
      extension,
      resources is! List || resources.contains('stream'),
      parameters,
      qualities,
    );
  }

  Uri endpoint(
    List<String> path,
    String quality, [
    Map<String, String> query = const {},
  ]) {
    final uri = extension.manifestUri;
    return _withPath(uri, [..._baseSegments(uri), ...path]).replace(
      queryParameters: {
        ...uri.queryParametersAll,
        ...parameters,
        'quality': quality,
        ...query,
      },
    );
  }
}

Iterable<String> _baseSegments(Uri uri) {
  final segments = uri.pathSegments;
  if (segments.isEmpty) return segments;
  final last = segments.last.toLowerCase();
  return last.isEmpty || last.endsWith('.json')
      ? segments.take(segments.length - 1)
      : segments;
}

class _Candidate {
  const _Candidate(this.recording, this.streamUrl);

  final JioSaavnSong recording;
  final Object? streamUrl;

  static _Candidate? parse(Object? value) {
    if (value is! Map) return null;
    final rawId = value['id'];
    final id = audioExtensionText(
      rawId is int && rawId >= 0 ? rawId.toString() : rawId,
      maximumLength: 256,
    );
    final title = audioExtensionText(value['title']);
    final artist = audioExtensionText(value['artist']);
    final rawDuration = value['duration'];
    final seconds = rawDuration == null ? 0.0 : double.tryParse('$rawDuration');
    if (id == null ||
        id == '.' ||
        id == '..' ||
        title == null ||
        artist == null ||
        seconds == null ||
        !seconds.isFinite ||
        seconds < 0 ||
        seconds > 86400) {
      return null;
    }
    return _Candidate(
      JioSaavnSong(
        id: id,
        title: title,
        artists: artist.split(RegExp(r'\s*[,;]\s*')).take(20).toList(),
        album: audioExtensionText(value['album']),
        duration: Duration(
          microseconds: (seconds * Duration.microsecondsPerSecond).round(),
        ),
        supports320: false,
        explicit: _flag(value['explicit']),
      ),
      value['streamURL'] ?? value['streamUrl'],
    );
  }
}

Uri _withPath(Uri uri, List<String> segments) => Uri(
  scheme: uri.scheme,
  host: uri.host,
  port: uri.hasPort ? uri.port : null,
  pathSegments: segments,
  query: uri.hasQuery ? uri.query : null,
);

bool _flag(Object? value, {bool falseValue = false}) =>
    (falseValue ? const {'false', '0'} : const {'true', '1'}).contains(
      '$value'.toLowerCase().trim(),
    );

List<String> _losslessQualityOptions(Object? value, Object? defaultValue) {
  final options = <String, int>{};
  for (final option in [
    if (value is List) ...value.take(20),
    // A manifest may expose just the default instead of its option list.
    if (value is! List || value.isEmpty) defaultValue,
  ]) {
    final raw = option is Map ? option['value'] : option;
    if (raw is! String && raw is! num) continue;
    final key = audioExtensionText('$raw', maximumLength: 128);
    if (key == null) continue;
    final label = '${option is Map ? option['label'] ?? '' : ''} $key'
        .toLowerCase()
        .replaceAll('_', ' ');
    if (RegExp(
      r'\b(aac|mp3|opus|vorbis|alac|m4a|atmos|lossy)\b',
    ).hasMatch(label)) {
      continue;
    }
    final depths = RegExp(
      r'\b(\d{1,2})[ -]?bit\b',
    ).allMatches(label).map((match) => int.parse(match.group(1)!)).toList();
    if (depths.any((depth) => depth != 16 && depth != 24)) continue;
    final rates = RegExp(r'\b(\d{2,6}(?:[.,]\d+)?)\s*(khz|hz)\b')
        .allMatches(label)
        .map((match) {
          final number = double.parse(match.group(1)!.replaceAll(',', '.'));
          return (number * (match.group(2) == 'khz' ? 1000 : 1)).round();
        })
        .toList();
    if (rates.any((rate) => rate < 44100 || rate > 192000)) continue;
    final highResolution = RegExp(r'\bhi[ -]?res\b').hasMatch(label);
    if (!highResolution &&
        depths.isEmpty &&
        rates.isEmpty &&
        !RegExp(r'\b(cd|lossless|flac)\b').hasMatch(label)) {
      continue;
    }
    // Unknown Hi-Res rate can be as high as 192 kHz. The actual FLAC prefix
    // determines the accepted quality, never the unverified manifest label.
    final depth = depths.isEmpty
        ? (highResolution ? 24 : 16)
        : depths.reduce((a, b) => a > b ? a : b);
    final rate = rates.isEmpty
        ? (highResolution || depth == 24 ? 192000 : 44100)
        : rates.reduce((a, b) => a > b ? a : b);
    final score = depth * 1000000 + rate;
    if ((options[key] ?? 0) < score) options[key] = score;
  }
  final ranked = options.entries.toList()
    ..sort((a, b) {
      final quality = b.value.compareTo(a.value);
      return quality == 0 ? a.key.compareTo(b.key) : quality;
    });
  return ranked.isEmpty
      ? const ['LOSSLESS']
      : [for (final option in ranked) option.key];
}

Map<String, String> _mediaHeaders(Object? value) {
  if (value is! Map) return const {};
  return {
    for (final entry in value.entries)
      if (entry.key is String && audioExtensionText(entry.value) != null)
        if (const {
              'user-agent': 'User-Agent',
              'referer': 'Referer',
              'origin': 'Origin',
            }[(entry.key as String).toLowerCase()]
            case final String name)
          name: (entry.value as String).trim(),
  };
}
