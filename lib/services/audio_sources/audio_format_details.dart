/// Technical details of the selected audio stream, not the device's audio output.
/// Missing values deliberately remain unknown rather than assuming stereo/48k.
class AudioFormatDetails {
  const AudioFormatDetails({
    this.codec,
    this.mimeType,
    this.sampleRate,
    this.bitrate,
    this.channels,
    this.bitDepth,
  });

  final String? codec;
  final String? mimeType;
  final int? sampleRate;
  final int? bitrate;
  final int? channels;

  /// Source precision; never the decoded/output PCM precision of the device.
  final int? bitDepth;

  /// Supported verified external FLAC renditions, including CD and Hi-Res.
  /// This describes source precision, independently of the output device.
  bool get isSupportedExternalFlac =>
      codec?.trim().toLowerCase() == 'flac' &&
      (bitDepth == 16 || bitDepth == 24) &&
      (sampleRate ?? 0) >= 44100 &&
      (sampleRate ?? 0) <= 192000 &&
      channels == 2;

  /// Source resolution above 16-bit/48 kHz, only for verified lossless codecs.
  bool get isHighResolution =>
      isLossless && ((bitDepth ?? 0) > 16 || (sampleRate ?? 0) > 48000);

  bool get isLossless {
    final name = codec?.trim().toLowerCase();
    final mime = mimeType?.split(';').first.trim().toLowerCase();
    return name == 'flac' ||
        name == 'alac' ||
        name == 'pcm' ||
        name?.startsWith('pcm_') == true ||
        const {
          'audio/flac',
          'audio/x-flac',
          'audio/alac',
          'audio/x-alac',
        }.contains(mime);
  }

  static AudioFormatDetails? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    String? text(Object? value) {
      if (value is! String) return null;
      final result = value.trim().toLowerCase();
      return result.isEmpty ||
              result.length > 128 ||
              RegExp(r'[\x00-\x1f\x7f]').hasMatch(result)
          ? null
          : result;
    }

    int? integer(Object? value, int maximum) {
      if (value is! num ||
          !value.isFinite ||
          value != value.truncateToDouble()) {
        return null;
      }
      return value > 0 && value <= maximum ? value.toInt() : null;
    }

    final result = AudioFormatDetails(
      codec: text(map['codec']),
      mimeType: text(map['mimeType']),
      sampleRate: integer(map['sampleRate'], 0x7fffffff),
      bitrate: integer(map['bitrate'], 0x7fffffff),
      channels: integer(map['channels'], 64),
      bitDepth: integer(map['bitDepth'], 64),
    );
    return result.codec == null &&
            result.mimeType == null &&
            result.sampleRate == null &&
            result.bitrate == null &&
            result.channels == null &&
            result.bitDepth == null
        ? null
        : result;
  }

  Map<String, Object?> toMap() => {
    'codec': codec,
    'mimeType': mimeType,
    'sampleRate': sampleRate,
    'bitrate': bitrate,
    'channels': channels,
    if (bitDepth != null) 'bitDepth': bitDepth,
  };

  @override
  bool operator ==(Object other) =>
      other is AudioFormatDetails &&
      codec == other.codec &&
      mimeType == other.mimeType &&
      sampleRate == other.sampleRate &&
      bitrate == other.bitrate &&
      channels == other.channels &&
      bitDepth == other.bitDepth;

  @override
  int get hashCode =>
      Object.hash(codec, mimeType, sampleRate, bitrate, channels, bitDepth);
}
