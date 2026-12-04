import 'dart:io';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:path/path.dart' as p;

import '../../core/utils/background_work.dart';
import '../../features/music/domain/entities/device_audio_track.dart';
import 'device_audio_catalog.dart';
import 'device_audio_filter.dart';

typedef DesktopMusicRootsProvider = Future<List<Directory>> Function();

class DesktopDeviceAudioCatalog implements DeviceAudioCatalog {
  DesktopDeviceAudioCatalog([this._rootsProvider = _defaultDesktopMusicRoots]);

  final DesktopMusicRootsProvider _rootsProvider;
  DeviceAudioCatalogSnapshot? _rawSnapshot;
  String? _rawBstreamRoot;
  Future<DeviceAudioCatalogSnapshot>? _scanInFlight;
  String? _scanInFlightRoot;

  @override
  Future<DeviceAudioCatalogResult> load({
    DeviceAudioFilterOptions options = const DeviceAudioFilterOptions(),
    String? bstreamRoot,
  }) async {
    final snapshot = await _rawCatalog(bstreamRoot: bstreamRoot);
    return snapshot.prepare(options: options, bstreamRoot: bstreamRoot);
  }

  @override
  Future<DeviceAudioCatalogResult> refresh({
    DeviceAudioFilterOptions options = const DeviceAudioFilterOptions(),
    String? bstreamRoot,
  }) async {
    final snapshot = await _rawCatalog(
      bstreamRoot: bstreamRoot,
      forceRefresh: true,
    );
    return snapshot.prepare(options: options, bstreamRoot: bstreamRoot);
  }

  @override
  Future<DeviceAudioCatalogResult> requestPermissionAndLoad({
    DeviceAudioFilterOptions options = const DeviceAudioFilterOptions(),
    String? bstreamRoot,
  }) => load(options: options, bstreamRoot: bstreamRoot);

  Future<DeviceAudioCatalogSnapshot> _rawCatalog({
    required String? bstreamRoot,
    bool forceRefresh = false,
  }) {
    final rootIdentity = _pathIdentityOrNull(bstreamRoot);
    final cached = _rawSnapshot;
    if (!forceRefresh && cached != null && _rawBstreamRoot == rootIdentity) {
      return Future.value(cached);
    }
    final active = _scanInFlight;
    if (active != null && _scanInFlightRoot == rootIdentity) {
      return active;
    }
    if (active != null) {
      // Another exclusion root needs its own snapshot. Recheck after waiting:
      // multiple callers waiting for it must still share that next scan.
      return active.then(
        (_) =>
            _rawCatalog(bstreamRoot: bstreamRoot, forceRefresh: forceRefresh),
      );
    }

    // Reserve the whole operation before resolving the roots. A second load
    // can arrive while that asynchronous lookup is still pending.
    late final Future<DeviceAudioCatalogSnapshot> request;
    request = _scanCatalog(bstreamRoot, rootIdentity).whenComplete(() {
      if (identical(_scanInFlight, request)) {
        _scanInFlight = null;
        _scanInFlightRoot = null;
      }
    });
    _scanInFlight = request;
    _scanInFlightRoot = rootIdentity;
    return request;
  }

  Future<DeviceAudioCatalogSnapshot> _scanCatalog(
    String? bstreamRoot,
    String? rootIdentity,
  ) async {
    final roots = await _rootsProvider();
    final rootPaths = roots
        .map((directory) => directory.absolute.path)
        .toSet()
        .toList(growable: false);
    final tracks = await runBackgroundWork(
      () => _scanDesktopAudio(rootPaths, bstreamRoot),
      debugName: 'BStream desktop music scan',
    );
    final snapshot = DeviceAudioCatalogSnapshot(
      DeviceAudioPermissionStatus.notRequired,
      tracks,
    );
    _rawSnapshot = snapshot;
    _rawBstreamRoot = rootIdentity;
    return snapshot;
  }
}

Future<List<Directory>> _defaultDesktopMusicRoots() async {
  final homes = <String>{
    ?_nonEmpty(Platform.environment['HOME']),
    ?_nonEmpty(Platform.environment['USERPROFILE']),
  };
  final roots = <Directory>[];
  for (final home in homes) {
    final music = Directory(p.join(home, 'Music'));
    if (await music.exists()) {
      roots.add(music);
    }
  }
  return roots;
}

Future<List<DeviceAudioTrack>> _scanDesktopAudio(
  List<String> rootPaths,
  String? bstreamRoot,
) async {
  final tracks = <DeviceAudioTrack>[];
  final seenFiles = <String>{};
  for (final rootPath in rootPaths) {
    final root = Directory(rootPath);
    if (!await root.exists() || _isInsideRoot(root.path, bstreamRoot)) {
      continue;
    }
    final pending = <Directory>[root];
    while (pending.isNotEmpty) {
      final directory = pending.removeLast();
      if (_isInsideRoot(directory.path, bstreamRoot)) {
        continue;
      }
      try {
        await for (final entity in directory.list(followLinks: false)) {
          if (entity is Link) {
            continue;
          }
          if (entity is Directory) {
            if (!_isInsideRoot(entity.path, bstreamRoot)) {
              pending.add(entity);
            }
            continue;
          }
          if (entity is! File || !_isSupportedAudioFile(entity.path)) {
            continue;
          }
          final absolutePath = p.normalize(entity.absolute.path);
          final identity = _pathIdentity(absolutePath);
          if (!seenFiles.add(identity)) {
            continue;
          }
          tracks.add(
            _desktopTrack(
              file: entity,
              absolutePath: absolutePath,
              rootPath: root.absolute.path,
            ),
          );
        }
      } on FileSystemException {
        // One inaccessible folder must not hide the rest of the music root.
      }
    }
  }
  tracks.sort((left, right) {
    final title = left.title.toLowerCase().compareTo(right.title.toLowerCase());
    return title != 0 ? title : left.uri.compareTo(right.uri);
  });
  return tracks;
}

DeviceAudioTrack _desktopTrack({
  required File file,
  required String absolutePath,
  required String rootPath,
}) {
  final metadata = _readDesktopAudioMetadata(file);
  final displayName = p.basename(absolutePath);
  final stem = p.basenameWithoutExtension(displayName).trim();
  final separator = stem.indexOf(' - ');
  final parsedArtist = separator > 0
      ? stem.substring(0, separator).trim()
      : null;
  final parsedTitle = separator > 0
      ? stem.substring(separator + 3).trim()
      : stem;
  final parent = p.dirname(absolutePath);
  final relativeParent = p.relative(parent, from: rootPath);
  final folderName = p.basename(parent).trim();
  final extension = p.extension(absolutePath).toLowerCase();
  return DeviceAudioTrack(
    id: 'device-file:${_pathIdentity(absolutePath)}',
    uri: absolutePath,
    title: metadata.title ?? (parsedTitle.isEmpty ? displayName : parsedTitle),
    artist:
        metadata.artist ??
        (parsedArtist == null || parsedArtist.isEmpty ? null : parsedArtist),
    album: metadata.album,
    releaseYear: metadata.releaseYear,
    genre: metadata.genre,
    duration: metadata.duration,
    folderId: 'folder:${_pathIdentity(parent)}',
    folderName: folderName.isEmpty ? 'Music' : folderName,
    displayName: displayName,
    mimeType: _audioMimeTypes[extension],
    relativePath: relativeParent == '.' ? '' : relativeParent,
    absolutePath: absolutePath,
  );
}

_DesktopAudioMetadata _readDesktopAudioMetadata(File file) {
  try {
    // Covers are deliberately skipped here. The catalog only needs lightweight
    // text and timing metadata; retaining embedded image blobs for every song
    // would make a large local library unnecessarily expensive in memory.
    final metadata = readMetadata(file, getImage: false);
    final duration = metadata.duration;
    final year = metadata.year?.year;
    return _DesktopAudioMetadata(
      title: _meaningfulMetadata(metadata.title),
      artist: _meaningfulMetadata(metadata.artist),
      album: _meaningfulMetadata(metadata.album),
      releaseYear: year != null && year >= 1000 && year <= 9999 ? year : null,
      genre: metadata.genres.map(_meaningfulMetadata).nonNulls.firstOrNull,
      duration: duration != null && duration > Duration.zero ? duration : null,
    );
  } catch (_) {
    // Unsupported or malformed files remain playable and keep the filename
    // fallback instead of making one bad tag abort the whole folder scan.
    return const _DesktopAudioMetadata();
  }
}

String? _meaningfulMetadata(String? value) {
  final normalized = value?.trim();
  if (normalized == null ||
      normalized.isEmpty ||
      normalized.toLowerCase() == '<unknown>') {
    return null;
  }
  return normalized;
}

class _DesktopAudioMetadata {
  const _DesktopAudioMetadata({
    this.title,
    this.artist,
    this.album,
    this.releaseYear,
    this.genre,
    this.duration,
  });

  final String? title;
  final String? artist;
  final String? album;
  final int? releaseYear;
  final String? genre;
  final Duration? duration;
}

bool _isSupportedAudioFile(String filePath) =>
    _audioExtensions.contains(p.extension(filePath).toLowerCase());

bool _isInsideRoot(String candidate, String? root) {
  final normalizedRoot = _nonEmpty(root);
  if (normalizedRoot == null) {
    return false;
  }
  try {
    final candidatePath = p.normalize(p.absolute(candidate));
    final rootPath = p.normalize(p.absolute(normalizedRoot));
    return p.equals(candidatePath, rootPath) ||
        p.isWithin(rootPath, candidatePath);
  } on ArgumentError {
    return false;
  }
}

String _pathIdentity(String value) {
  final normalized = p.normalize(p.absolute(value));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

String? _pathIdentityOrNull(String? value) {
  final normalized = _nonEmpty(value);
  return normalized == null ? null : _pathIdentity(normalized);
}

String? _nonEmpty(String? value) {
  final normalized = value?.trim();
  return normalized == null || normalized.isEmpty ? null : normalized;
}

const _audioExtensions = <String>{
  '.3gp',
  '.3gpp',
  '.aac',
  '.aiff',
  '.alac',
  '.flac',
  '.m4a',
  '.m4b',
  '.mka',
  '.mp3',
  '.mp4',
  '.oga',
  '.ogg',
  '.opus',
  '.vorbis',
  '.wav',
  '.weba',
  '.webm',
  '.wma',
};

const _audioMimeTypes = <String, String>{
  '.aac': 'audio/aac',
  '.flac': 'audio/flac',
  '.m4a': 'audio/mp4',
  '.mp3': 'audio/mpeg',
  '.oga': 'audio/ogg',
  '.ogg': 'audio/ogg',
  '.opus': 'audio/opus',
  '.wav': 'audio/wav',
  '.weba': 'audio/webm',
  '.webm': 'audio/webm',
};
