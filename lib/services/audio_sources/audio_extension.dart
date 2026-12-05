enum AudioExtensionProtocol {
  bitChord,
  monochrome,
  pencariMusic,
  internetArchive,
  wiochordLossless,
}

/// A user-configured HTTP audio source.
class AudioExtension {
  const AudioExtension({
    required this.id,
    required this.name,
    required this.manifestUri,
    this.protocol = AudioExtensionProtocol.bitChord,
    this.enabled = true,
    this.allowDownloads = true,
    this.memberUris = const [],
  });

  final String id;
  final String name;
  final Uri manifestUri;
  final AudioExtensionProtocol protocol;
  final bool enabled;
  final bool allowDownloads;

  /// An aggregate is an ordering of installed sources, not another HTTP host.
  final List<Uri> memberUris;

  AudioExtension copyWith({
    bool? enabled,
    bool? allowDownloads,
    Uri? manifestUri,
    List<Uri>? memberUris,
  }) => AudioExtension(
    id: id,
    name: name,
    manifestUri: manifestUri ?? this.manifestUri,
    protocol: protocol,
    enabled: enabled ?? this.enabled,
    allowDownloads: allowDownloads ?? this.allowDownloads,
    memberUris: memberUris ?? this.memberUris,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'manifestUri': manifestUri.toString(),
    if (protocol != AudioExtensionProtocol.bitChord) 'protocol': protocol.name,
    'enabled': enabled,
    'allowDownloads': allowDownloads,
    if (memberUris.isNotEmpty)
      'memberUris': memberUris.map((uri) => uri.toString()).toList(),
  };

  static AudioExtension? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = audioExtensionText(value['id'], maximumLength: 256);
    final name = audioExtensionText(value['name'], maximumLength: 256);
    final uri = audioExtensionHttpsUri(value['manifestUri']);
    final protocol = switch (value['protocol']) {
      null || 'bitChord' => AudioExtensionProtocol.bitChord,
      'monochrome' => AudioExtensionProtocol.monochrome,
      'pencariMusic' => AudioExtensionProtocol.pencariMusic,
      'internetArchive' => AudioExtensionProtocol.internetArchive,
      'wiochordLossless' => AudioExtensionProtocol.wiochordLossless,
      _ => null,
    };
    if (id == null || name == null || uri == null || protocol == null) {
      return null;
    }
    final rawMembers = value['memberUris'];
    final members =
        protocol == AudioExtensionProtocol.wiochordLossless &&
            rawMembers is List
        ? rawMembers
              .take(8)
              .map(audioExtensionHttpsUri)
              .whereType<Uri>()
              .where((member) => member != uri)
              .toSet()
              .toList()
        : <Uri>[];
    if (protocol == AudioExtensionProtocol.wiochordLossless &&
        members.isEmpty) {
      return null;
    }
    return AudioExtension(
      id: id,
      name: name,
      manifestUri: uri,
      protocol: protocol,
      enabled: value['enabled'] != false,
      allowDownloads: value['allowDownloads'] != false,
      memberUris: List.unmodifiable(members),
    );
  }
}

/// Native HTTP catalog endpoints append path segments, so a trailing slash
/// does not represent a separate source. BitChord manifest paths and saved
/// source preferences keep their existing exact identity.
Uri nativeAudioEndpointKey(Uri uri) {
  final segments = uri.pathSegments.toList();
  while (segments.isNotEmpty && segments.last.isEmpty) {
    segments.removeLast();
  }
  return uri.replace(pathSegments: segments);
}

/// Chooses the logical replacement when editing an installed source URL that
/// resolves to one or more sources. Prefer the same backend and stable ID;
/// never arbitrarily move the user's preference to an unrelated provider.
AudioExtension? audioExtensionReplacement(
  AudioExtension previous,
  List<AudioExtension> candidates, {
  bool sameBackendOnly = false,
}) {
  final sameProtocol = candidates.where(
    (item) => item.protocol == previous.protocol,
  );
  final exact = sameProtocol
      .where((item) => item.manifestUri == previous.manifestUri)
      .firstOrNull;
  if (exact != null) return exact;
  if (previous.protocol != AudioExtensionProtocol.bitChord &&
      previous.protocol != AudioExtensionProtocol.wiochordLossless) {
    final equivalent = sameProtocol
        .where(
          (item) =>
              nativeAudioEndpointKey(item.manifestUri) ==
              nativeAudioEndpointKey(previous.manifestUri),
        )
        .firstOrNull;
    if (equivalent != null) return equivalent;
  }
  final sameId = sameProtocol.where((item) => item.id == previous.id);
  if (sameId.length == 1) return sameId.single;
  if (sameProtocol.length == 1) return sameProtocol.single;
  if (sameBackendOnly) return null;
  final aggregates = candidates.where(
    (item) => item.protocol == AudioExtensionProtocol.wiochordLossless,
  );
  if (aggregates.length == 1) return aggregates.single;
  return candidates.length == 1 ? candidates.single : null;
}

String? audioExtensionText(Object? value, {int maximumLength = 1024}) {
  if (value is! String || value.length > maximumLength) return null;
  final text = value.trim();
  return text.isEmpty || RegExp(r'[\x00-\x1f\x7f]').hasMatch(text)
      ? null
      : text;
}

Uri? audioExtensionHttpsUri(Object? value) {
  final text = audioExtensionText(value, maximumLength: 8192);
  if (text == null) return null;
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535) {
    return null;
  }
  return uri;
}
