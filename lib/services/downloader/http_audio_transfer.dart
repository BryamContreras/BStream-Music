import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Creates the [HttpClient] used for one transfer attempt.
///
/// A new client is requested for every retry. This keeps failed sockets out of
/// subsequent attempts and makes the transport straightforward to replace in
/// tests.
typedef HttpAudioClientFactory = HttpClient Function();

typedef HttpAudioTransferProgressCallback =
    void Function(HttpAudioTransferProgress progress);

/// Returns `true` when an in-flight transfer is no longer useful.
typedef HttpAudioTransferCancellationCallback = bool Function();

/// How a bounded byte range is expressed to an audio CDN.
enum HttpAudioRangeTransport { header, queryParameter }

/// Splits one logical media entity into bounded sequential requests.
///
/// Use only for media sources that explicitly need bounded requests. Ordinary
/// HTTP entities should use a continuous GET with validated Range resumption.
final class HttpAudioRangePlan {
  const HttpAudioRangePlan({
    required this.totalBytes,
    required this.transport,
    this.maximumChunkBytes = 8 * 1024 * 1024,
    this.queryParameterName = 'range',
  }) : assert(totalBytes > 0),
       assert(maximumChunkBytes > 0),
       assert(queryParameterName != '');

  final int totalBytes;
  final int maximumChunkBytes;
  final HttpAudioRangeTransport transport;
  final String queryParameterName;
}

enum HttpAudioTransferFailureKind {
  httpStatus,
  invalidRange,
  invalidContent,
  invalidResponse,
  network,
  connectionTimeout,
  idleTimeout,
  totalTimeout,
  incomplete,
  cancelled,
  destinationBusy,
}

/// A transport/protocol failure produced by [HttpAudioTransfer].
///
/// File-system failures intentionally do not use this type. A
/// [FileSystemException] from directory creation, writing, flushing, or the
/// final rename is allowed to reach the caller unchanged.
class HttpAudioTransferException implements Exception {
  const HttpAudioTransferException(
    this.message, {
    required this.kind,
    this.statusCode,
    this.cause,
  });

  final String message;
  final HttpAudioTransferFailureKind kind;
  final int? statusCode;
  final Object? cause;

  /// A signed media URL should be resolved again for these HTTP statuses.
  bool get shouldRefreshUrl =>
      statusCode == HttpStatus.forbidden || statusCode == HttpStatus.gone;

  @override
  String toString() {
    final status = statusCode == null ? '' : ' (HTTP $statusCode)';
    return 'HttpAudioTransferException$status: $message';
  }
}

class HttpAudioTransferProgress {
  const HttpAudioTransferProgress({
    required this.transferredBytes,
    required this.totalBytes,
    required this.attempt,
    required this.resumed,
  });

  /// Bytes currently present in the partial file, including resumed bytes.
  final int transferredBytes;

  /// Complete entity length when supplied by Content-Length/Content-Range.
  final int? totalBytes;

  /// One-based network attempt number.
  final int attempt;

  /// Whether this attempt is appending to a pre-existing partial file.
  final bool resumed;

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) {
      return null;
    }
    return (transferredBytes / total).clamp(0.0, 1.0);
  }
}

class HttpAudioTransferResult {
  const HttpAudioTransferResult({
    required this.file,
    required this.length,
    required this.attempts,
    required this.resumed,
  });

  final File file;
  final int length;
  final int attempts;

  /// Whether at least one successful response appended to a `.part` file.
  final bool resumed;
}

/// Downloads a direct audio URL to a temporary `.part` file and atomically
/// promotes it to [destination] only after the complete response is validated.
class HttpAudioTransfer {
  HttpAudioTransfer({
    HttpAudioClientFactory? clientFactory,
    this.connectionTimeout = const Duration(seconds: 25),
    this.idleTimeout = const Duration(seconds: 45),
    this.totalTimeout = const Duration(minutes: 30),
    this.maxRetries = 4,
    this.retryDelay = const Duration(milliseconds: 750),
    this.cancellationPollInterval = const Duration(milliseconds: 50),
  }) : clientFactory = clientFactory ?? _createHttpClient {
    _requirePositive(connectionTimeout, 'connectionTimeout');
    _requirePositive(idleTimeout, 'idleTimeout');
    _requirePositive(totalTimeout, 'totalTimeout');
    _requirePositive(cancellationPollInterval, 'cancellationPollInterval');
    if (maxRetries < 0) {
      throw ArgumentError.value(maxRetries, 'maxRetries', 'Must be >= 0.');
    }
    if (retryDelay.isNegative) {
      throw ArgumentError.value(retryDelay, 'retryDelay', 'Must be >= 0.');
    }
  }

  final HttpAudioClientFactory clientFactory;

  /// Maximum time for opening a connection or receiving response headers.
  final Duration connectionTimeout;

  /// Maximum silence between response body chunks.
  final Duration idleTimeout;

  /// Wall-clock cap for HTTP work, retries, retry delays, and promotion.
  final Duration totalTimeout;

  /// Number of retries without making new safely resumable progress.
  final int maxRetries;
  final Duration retryDelay;
  final Duration cancellationPollInterval;

  static final Set<String> _activeDestinationPaths = <String>{};

  static File partialFileFor(File destination) =>
      File('${destination.path}.part');

  /// Transfers [uri] into [destination].
  ///
  /// `Range` is managed from the `.part` length and any caller-provided Range
  /// header is ignored. Strong ETag/Last-Modified validators are persisted in
  /// a small resource-bound sidecar and sent as `If-Range`; a caller may also
  /// provide its own `If-Range` header. An unverifiable partial is retained
  /// until valid media bytes arrive, then safely restarted from byte zero.
  /// A known [expectedContentLength] is also enforced for chunked responses.
  /// [cancellationEvents] aborts an active transfer on demand. Use
  /// [isCancelled] to also detect cancellation before a listener is attached.
  Future<HttpAudioTransferResult> download({
    required Uri uri,
    required File destination,
    Map<String, String> headers = const <String, String>{},
    HttpAudioRangePlan? rangePlan,
    int? expectedContentLength,
    HttpAudioTransferProgressCallback? onProgress,
    HttpAudioTransferCancellationCallback? isCancelled,
    Stream<void>? cancellationEvents,
  }) {
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw ArgumentError.value(uri, 'uri', 'Only HTTP(S) URLs are supported.');
    }
    if (rangePlan != null &&
        (rangePlan.totalBytes <= 0 ||
            rangePlan.maximumChunkBytes <= 0 ||
            rangePlan.queryParameterName.trim().isEmpty)) {
      throw ArgumentError.value(
        rangePlan,
        'rangePlan',
        'Range totals, chunk size, and query parameter must be valid.',
      );
    }
    if (expectedContentLength != null &&
        (expectedContentLength <= 0 ||
            (rangePlan != null &&
                expectedContentLength != rangePlan.totalBytes))) {
      throw ArgumentError.value(
        expectedContentLength,
        'expectedContentLength',
        'The expected entity length must be positive and match the range plan.',
      );
    }

    final destinationKey = _destinationKey(destination);
    if (!_activeDestinationPaths.add(destinationKey)) {
      return Future<HttpAudioTransferResult>.error(
        const HttpAudioTransferException(
          'Another audio transfer is already writing to this destination.',
          kind: HttpAudioTransferFailureKind.destinationBusy,
        ),
      );
    }

    final result = _HttpAudioTransferRun(
      owner: this,
      uri: uri,
      destination: destination,
      headers: Map<String, String>.unmodifiable(headers),
      rangePlan: rangePlan,
      expectedContentLength: expectedContentLength ?? rangePlan?.totalBytes,
      onProgress: onProgress,
      isCancelled: isCancelled,
      cancellationEvents: cancellationEvents,
    ).run();
    return result.whenComplete(() {
      _activeDestinationPaths.remove(destinationKey);
    });
  }

  static void _requirePositive(Duration value, String name) {
    if (value <= Duration.zero) {
      throw ArgumentError.value(value, name, 'Must be greater than zero.');
    }
  }

  static String _destinationKey(File destination) {
    final absolutePath = destination.absolute.path;
    return Platform.isWindows ? absolutePath.toLowerCase() : absolutePath;
  }
}

HttpClient _createHttpClient() => HttpClient();

class _HttpAudioTransferRun {
  _HttpAudioTransferRun({
    required this.owner,
    required this.uri,
    required this.destination,
    required this.headers,
    required this.rangePlan,
    required this.expectedContentLength,
    required this.onProgress,
    required this.isCancelled,
    required this.cancellationEvents,
  }) : partFile = HttpAudioTransfer.partialFileFor(destination),
       validatorFile = File('${destination.path}.part.if-range');

  final HttpAudioTransfer owner;
  final Uri uri;
  final File destination;
  final File partFile;
  final File validatorFile;
  final Map<String, String> headers;
  final HttpAudioRangePlan? rangePlan;
  final int? expectedContentLength;
  final HttpAudioTransferProgressCallback? onProgress;
  final HttpAudioTransferCancellationCallback? isCancelled;
  final Stream<void>? cancellationEvents;
  late final String _resourceFingerprint = _fingerprintUri(uri);

  final Completer<void> _terminalAbort = Completer<void>();
  Timer? _totalTimer;
  Timer? _cancellationTimer;
  StreamSubscription<void>? _cancellationSubscription;
  HttpClient? _activeClient;
  HttpClientRequest? _activeRequest;
  HttpAudioTransferException? _terminalException;
  Object? _cancellationCallbackError;
  StackTrace? _cancellationCallbackStack;
  _EntityValidator? _entityValidator;
  bool _resumed = false;
  bool _restartRequired = false;
  bool _disableHeaderRanges = false;
  int _confirmedBytes = 0;

  Future<HttpAudioTransferResult> run() async {
    try {
      _startWatchdogs();
      _pollCancellation();
      _throwIfTerminal();
      await destination.parent.create(recursive: true);

      final maximumAttempts = owner.maxRetries + 1;
      var attemptsSinceProgress = 0;
      var lastConfirmedBytes = await _resumeOffset();

      for (var attempt = 1; ; attempt++) {
        _throwIfTerminal();
        try {
          final completedLength = await _attempt(attempt);
          _pollCancellation();
          _throwIfTerminal();

          await partFile.rename(destination.path);
          _pollCancellation();
          if (_hasTerminalFailure) {
            // rename cannot be interrupted. If a watchdog fired while it was
            // pending, restore the just-created final file to `.part` before
            // surfacing cancellation/timeout.
            await File(destination.path).rename(partFile.path);
            _throwIfTerminal();
          }
          _stopWatchdogs();
          await _deleteValidatorAfterSuccess();
          return HttpAudioTransferResult(
            file: File(destination.path),
            length: completedLength,
            attempts: attempt,
            resumed: _resumed,
          );
        } on FileSystemException {
          rethrow;
        } on HttpAudioTransferException {
          rethrow;
        } catch (error, stackTrace) {
          _throwIfTerminal();
          if (error is _TransferCallbackFailure) {
            Error.throwWithStackTrace(error.error, error.stackTrace);
          }
          final failure = _asRetryableFailure(error);
          if (failure == null) {
            Error.throwWithStackTrace(error, stackTrace);
          }
          // A slowly advancing download may hit independent interruptions.
          // Give newly saved, resumable bytes a fresh retry budget while the
          // global deadline still bounds the complete transfer.
          if (_confirmedBytes > lastConfirmedBytes) {
            lastConfirmedBytes = _confirmedBytes;
            attemptsSinceProgress = 0;
          }
          attemptsSinceProgress++;
          if (attemptsSinceProgress >= maximumAttempts) {
            Error.throwWithStackTrace(
              HttpAudioTransferException(
                '${failure.message} Retry limit reached.',
                kind: failure.kind,
                statusCode: failure.statusCode,
                cause: failure.cause ?? failure,
              ),
              stackTrace,
            );
          }
          developer.log(
            'Retrying audio transfer after ${failure.kind.name}'
            '${failure.statusCode == null ? '' : ' (HTTP ${failure.statusCode})'}'
            '; attempt ${attempt + 1}, saved bytes: $_confirmedBytes.',
            name: 'BStream.AudioTransfer',
          );
          await _waitBeforeRetry(
            attemptsSinceProgress,
            retryAfter: failure.retryAfter,
          );
        }
      }
    } finally {
      _stopWatchdogs();
      _activeRequest = null;
      _activeClient?.close(force: true);
      _activeClient = null;
    }
  }

  Future<int> _attempt(int attempt) async {
    var requestedOffset = await _resumeOffset();
    var segmented = _disableHeaderRanges ? null : rangePlan;
    if (segmented != null && requestedOffset >= segmented.totalBytes) {
      // The newly resolved representation must still be read before a complete
      // old `.part` can be trusted. Restart instead of promoting bytes whose
      // identity was only inferred from length.
      await _discardPartialForRestart();
      requestedOffset = 0;
    }
    var resumingExistingPartial = requestedOffset > 0;
    final client = owner.clientFactory();
    _activeClient = client;
    client.autoUncompress = false;
    client.connectionTimeout = _phaseTimeout(owner.connectionTimeout);

    try {
      while (true) {
        _pollCancellation();
        _throwIfTerminal();
        if (segmented?.transport == HttpAudioRangeTransport.header &&
            requestedOffset > 0 &&
            !_hasStrongResumeIdentity) {
          // Separate unvalidated HTTP responses can belong to different
          // representations. Never assemble fixed blocks without a strong
          // identity. Preserve the existing partial until a valid replacement
          // body arrives, and use ordinary GET for all subsequent attempts.
          _disableHeaderRanges = true;
          segmented = null;
          _restartRequired = true;
          _entityValidator = null;
          requestedOffset = 0;
          resumingExistingPartial = false;
        }
        final requestedRange = segmented == null
            ? null
            : _RequestedAudioRange(
                start: requestedOffset,
                end: math.min(
                  segmented.totalBytes - 1,
                  requestedOffset + segmented.maximumChunkBytes - 1,
                ),
                total: segmented.totalBytes,
                transport: segmented.transport,
                queryParameterName: segmented.queryParameterName,
              );
        final completedLength = await _requestAndConsume(
          client,
          attempt: attempt,
          requestedOffset: requestedOffset,
          requestedRange: requestedRange,
          resumingExistingPartial: resumingExistingPartial,
        );
        if (segmented == null || completedLength >= segmented.totalBytes) {
          return completedLength;
        }
        if (completedLength <= requestedOffset) {
          throw const HttpAudioTransferException(
            'The ranged audio transfer did not make progress.',
            kind: HttpAudioTransferFailureKind.invalidRange,
          );
        }
        if (completedLength > _confirmedBytes) {
          _confirmedBytes = completedLength;
        }
        requestedOffset = completedLength;
        resumingExistingPartial = false;
      }
    } finally {
      _activeRequest = null;
      client.close(force: true);
      if (identical(_activeClient, client)) {
        _activeClient = null;
      }
    }
  }

  Future<int> _requestAndConsume(
    HttpClient client, {
    required int attempt,
    required int requestedOffset,
    required _RequestedAudioRange? requestedRange,
    required bool resumingExistingPartial,
  }) async {
    final requestUri = requestedRange?.applyTo(uri) ?? uri;
    final request = await _awaitConnectionPhase(
      client.getUrl(requestUri),
      'Timed out while connecting to the audio host.',
    );
    _activeRequest = request;

    for (final entry in headers.entries) {
      // The Range value is derived from the actual .part length. Accepting a
      // caller-provided value could append bytes at the wrong offset.
      if (entry.key.toLowerCase() == HttpHeaders.rangeHeader) {
        continue;
      }
      request.headers.set(entry.key, entry.value);
    }
    if (!_containsHeader(headers, HttpHeaders.acceptEncodingHeader)) {
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    }
    final headerRange =
        requestedRange?.transport == HttpAudioRangeTransport.header
        ? requestedRange
        : null;
    if (headerRange != null) {
      request.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=${headerRange.start}-${headerRange.end}',
      );
    } else if (requestedRange == null && requestedOffset > 0) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$requestedOffset-');
    }
    if ((headerRange != null && requestedOffset > 0 ||
            requestedRange == null && requestedOffset > 0) &&
        !_containsHeader(headers, HttpHeaders.ifRangeHeader) &&
        _entityValidator != null) {
      request.headers.set(HttpHeaders.ifRangeHeader, _entityValidator!.value);
    }

    final response = await _awaitConnectionPhase(
      request.close(),
      'Timed out while waiting for audio response headers.',
    );
    _pollCancellation();
    _throwIfTerminal();

    // Stable provider URLs often redirect to temporary storage URLs. Validators
    // are scoped to the final resource, not merely the redirecting endpoint.
    final responseFingerprint = response.redirects.isEmpty
        ? _resourceFingerprint
        : _fingerprintUri(
            response.redirects.fold(
              requestUri,
              (Uri current, redirect) => current.resolveUri(redirect.location),
            ),
          );
    if (response.statusCode == HttpStatus.requestedRangeNotSatisfiable &&
        requestedOffset > 0) {
      final remoteLength = _parseUnsatisfiedContentRangeTotal(
        response.headers.value(HttpHeaders.contentRangeHeader),
      );
      if (remoteLength == requestedOffset &&
          (expectedContentLength == null ||
              remoteLength == expectedContentLength) &&
          _hasStrongResumeIdentity &&
          (_entityValidator == null ||
              _entityValidator!.responseFingerprint == responseFingerprint) &&
          _strongResumeIdentityMatches(response.headers)) {
        _resumed = true;
        _reportProgress(
          transferredBytes: requestedOffset,
          totalBytes: remoteLength,
          attempt: attempt,
          resumed: true,
        );
        return requestedOffset;
      }
      if (remoteLength != null && remoteLength <= requestedOffset) {
        // Length equality alone does not identify the representation: an
        // unrelated stale `.part` can have exactly the same size. Without a
        // strong ETag, fetch the entity again and validate its bytes. A
        // shorter remote entity always requires the same clean restart.
        await _discardPartialForRestart();
        throw _RetryableTransferFailure(
          remoteLength < requestedOffset
              ? 'The remote audio is shorter than the saved partial.'
              : 'HTTP 416 did not strongly identify the saved partial.',
          kind: HttpAudioTransferFailureKind.invalidRange,
          statusCode: HttpStatus.requestedRangeNotSatisfiable,
        );
      }
    }

    if (response.statusCode != HttpStatus.ok &&
        response.statusCode != HttpStatus.partialContent) {
      final failure = HttpAudioTransferException(
        response.reasonPhrase.isEmpty
            ? 'The audio server rejected the request.'
            : 'The audio server rejected the request: '
                  '${response.reasonPhrase}.',
        kind: HttpAudioTransferFailureKind.httpStatus,
        statusCode: response.statusCode,
      );
      if (_isRetryableHttpStatus(response.statusCode)) {
        throw _RetryableTransferFailure(
          failure.message,
          kind: failure.kind,
          statusCode: response.statusCode,
          cause: failure,
          retryAfter: _retryAfter(response.headers),
        );
      }
      throw failure;
    }

    final plan = _ResponsePlan.fromResponse(
      response,
      requestedOffset: requestedOffset,
      requestedRange: requestedRange,
      expectedContentLength: expectedContentLength,
    );
    _validateContentType(response.headers);
    final responseValidator = _extractResponseValidator(
      response.headers,
      responseFingerprint,
    );
    if (plan.append &&
        _entityValidator != null &&
        (!_entityValidator!.matches(response.headers) ||
            _entityValidator!.responseFingerprint != responseFingerprint)) {
      // Start a new entity without appending incompatible bytes. Retain the
      // previous partial until the new response passes prefix validation.
      _restartRequired = true;
      if (requestedRange != null &&
          _entityValidator!.responseFingerprint != responseFingerprint) {
        // A provider may issue a fresh redirect for every request. Fixed
        // blocks cannot safely be assembled from different resources; let
        // the downloader switch to its existing ordinary-GET fallback.
        throw const HttpAudioTransferException(
          'The ranged audio resource changed between requests.',
          kind: HttpAudioTransferFailureKind.invalidRange,
        );
      }
      throw const _RetryableTransferFailure(
        'The remote audio entity changed. Restarting the transfer.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }
    _entityValidator = plan.append
        ? responseValidator ?? _entityValidator
        : responseValidator;
    if (plan.append && resumingExistingPartial) {
      _resumed = true;
    }
    _reportProgress(
      transferredBytes: plan.startingBytes,
      totalBytes: plan.totalBytes,
      attempt: attempt,
      resumed: _resumed,
    );
    _pollCancellation();
    _throwIfTerminal();

    final received = await _consumeResponse(
      response,
      request: request,
      plan: plan,
      attempt: attempt,
      validator: _entityValidator,
    );

    if (plan.expectedResponseBytes != null &&
        received != plan.expectedResponseBytes) {
      if (received < plan.expectedResponseBytes!) {
        throw _RetryableTransferFailure(
          'The audio response ended before all declared bytes arrived.',
          kind: HttpAudioTransferFailureKind.incomplete,
        );
      }
      throw const HttpAudioTransferException(
        'The audio response exceeded its declared byte range.',
        kind: HttpAudioTransferFailureKind.invalidResponse,
      );
    }

    final completedLength = plan.startingBytes + received;
    final total = plan.totalBytes;
    if (total != null && completedLength != total) {
      final completedRequestedSegment =
          requestedRange != null &&
          completedLength == requestedRange.end + 1 &&
          completedLength < total;
      if (!completedRequestedSegment && completedLength < total) {
        throw _RetryableTransferFailure(
          'The audio response did not complete the advertised entity.',
          kind: HttpAudioTransferFailureKind.incomplete,
        );
      }
      if (completedLength > total) {
        throw const HttpAudioTransferException(
          'The downloaded audio is larger than the advertised entity.',
          kind: HttpAudioTransferFailureKind.invalidResponse,
        );
      }
    }
    if (completedLength == 0) {
      throw const HttpAudioTransferException(
        'The audio server returned an empty response.',
        kind: HttpAudioTransferFailureKind.invalidContent,
      );
    }

    return completedLength;
  }

  Future<int> _consumeResponse(
    HttpClientResponse response, {
    required HttpClientRequest request,
    required _ResponsePlan plan,
    required int attempt,
    required _EntityValidator? validator,
  }) async {
    RandomAccessFile? output;
    var outputClosed = false;
    var receivedBytes = 0;
    var writtenBytes = 0;
    var validatorCommitted = false;
    final sniffPayload = plan.startingBytes == 0;
    final pendingChunks = <List<int>>[];
    final prefix = <int>[];
    // Bound memory and combine small socket reads before crossing the file I/O
    // boundary. Persist the first bytes immediately for cancellation/resume.
    final buffered = BytesBuilder(copy: false);
    final writeClock = Stopwatch()..start();
    final progressClock = Stopwatch()..start();
    int? lastReportedBytes;
    const writeBatchBytes = 256 * 1024;
    const progressInterval = Duration(milliseconds: 125);

    Future<void> openOutput() async {
      if (output != null) {
        return;
      }
      if (plan.append) {
        final currentLength = await _partialLength();
        if (currentLength != plan.startingBytes) {
          throw const HttpAudioTransferException(
            'The partial file changed while the range request was active.',
            kind: HttpAudioTransferFailureKind.invalidRange,
          );
        }
      } else {
        // A crash after truncation must not leave the old validator attached
        // to the replacement entity's prefix.
        await _deleteValidatorIfPresent();
      }
      output = await partFile.open(
        mode: plan.append ? FileMode.append : FileMode.write,
      );
    }

    void reportWritten({bool force = false}) {
      final total = plan.startingBytes + writtenBytes;
      if (lastReportedBytes == total ||
          (!force && progressClock.elapsed < progressInterval)) {
        return;
      }
      _reportProgress(
        transferredBytes: total,
        totalBytes: plan.totalBytes,
        attempt: attempt,
        resumed: _resumed,
      );
      lastReportedBytes = total;
      progressClock.reset();
    }

    Future<void> flushBuffered({bool forceProgress = false}) async {
      if (buffered.isNotEmpty) {
        final chunk = buffered.takeBytes();
        await output!.writeFrom(chunk);
        final firstWrite = !validatorCommitted;
        if (firstWrite) {
          await _commitValidatorForPartial(validator);
          validatorCommitted = true;
          _restartRequired = false;
        }
        writtenBytes += chunk.length;
        if (validator != null) {
          _confirmedBytes = math.max(
            _confirmedBytes,
            plan.startingBytes + writtenBytes,
          );
        }
        writeClock.reset();
        reportWritten(force: firstWrite || forceProgress);
      } else if (forceProgress && writtenBytes > 0) {
        reportWritten(force: true);
      }
    }

    Future<void> writeChunk(List<int> chunk) async {
      buffered.add(chunk);
      if (!validatorCommitted ||
          buffered.length >= writeBatchBytes ||
          writeClock.elapsed >= progressInterval) {
        await flushBuffered();
      }
    }

    if (!sniffPayload) {
      await openOutput();
    }

    final stream = response.timeout(
      owner.idleTimeout,
      onTimeout: (sink) {
        final failure = _RetryableTransferFailure(
          'The audio response was idle for too long.',
          kind: HttpAudioTransferFailureKind.idleTimeout,
        );
        request.abort(failure, StackTrace.current);
        sink.addError(failure);
        sink.close();
      },
    );

    try {
      await for (final chunk in stream) {
        _pollCancellation();
        _throwIfTerminal();
        if (chunk.isEmpty) {
          continue;
        }
        final expectedBytes = plan.expectedResponseBytes;
        if (expectedBytes != null &&
            chunk.length > expectedBytes - receivedBytes) {
          throw const HttpAudioTransferException(
            'The audio response exceeded its declared byte range.',
            kind: HttpAudioTransferFailureKind.invalidResponse,
          );
        }
        receivedBytes += chunk.length;

        if (output == null) {
          pendingChunks.add(chunk);
          _appendPrefix(prefix, chunk);
          final disposition = _inspectPayloadPrefix(prefix);
          if (disposition == _PayloadDisposition.html) {
            throw const HttpAudioTransferException(
              'The audio URL returned HTML instead of media bytes.',
              kind: HttpAudioTransferFailureKind.invalidContent,
            );
          }
          if (disposition == _PayloadDisposition.json) {
            throw const HttpAudioTransferException(
              'The audio URL returned JSON instead of media bytes.',
              kind: HttpAudioTransferFailureKind.invalidContent,
            );
          }
          if (disposition == _PayloadDisposition.emptyOrWhitespace) {
            throw const HttpAudioTransferException(
              'The audio URL returned text instead of media bytes.',
              kind: HttpAudioTransferFailureKind.invalidContent,
            );
          }
          if (disposition == _PayloadDisposition.undecided) {
            continue;
          }

          await openOutput();
          for (final pending in pendingChunks) {
            await writeChunk(pending);
          }
          pendingChunks.clear();
          continue;
        }

        await writeChunk(chunk);
      }

      if (output == null) {
        final disposition = _inspectPayloadPrefix(prefix, endOfStream: true);
        if (disposition != _PayloadDisposition.media) {
          throw const HttpAudioTransferException(
            'The audio URL did not return media bytes.',
            kind: HttpAudioTransferFailureKind.invalidContent,
          );
        }
        await openOutput();
        for (final pending in pendingChunks) {
          await writeChunk(pending);
        }
      }

      await flushBuffered(forceProgress: true);
      await output!.flush();
      await output!.close();
      outputClosed = true;
      return receivedBytes;
    } catch (error) {
      // Preserve bytes already received on a transient network interruption.
      // Never append buffered bytes from a rejected response or after cancel.
      if (!_hasTerminalFailure &&
          output != null &&
          buffered.isNotEmpty &&
          _asRetryableFailure(error) != null) {
        await flushBuffered(forceProgress: true);
      }
      rethrow;
    } finally {
      if (output != null && !outputClosed) {
        await output!.close();
      }
    }
  }

  Future<int> _partialLength() async {
    if (!await partFile.exists()) {
      return 0;
    }
    return partFile.length();
  }

  Future<int> _resumeOffset() async {
    if (_restartRequired) {
      _entityValidator = null;
      return 0;
    }
    final length = await _partialLength();
    if (length == 0) {
      _entityValidator = null;
      await _deleteValidatorIfPresent();
      return 0;
    }

    if (_containsHeader(headers, HttpHeaders.ifRangeHeader)) {
      return length;
    }
    _entityValidator ??= await _readPartialValidator();
    if (_entityValidator == null) {
      // A partial without a representation validator cannot be appended to
      // safely: the URL may now identify different bytes. Keep it untouched
      // until a valid 200 body is sniffed, then restart it from byte zero.
      return 0;
    }
    return length;
  }

  bool get _hasStrongResumeIdentity {
    final callerIfRange = _headerValue(headers, HttpHeaders.ifRangeHeader);
    if (callerIfRange != null) {
      return _isStrongEntityTag(callerIfRange);
    }
    final persisted = _entityValidator;
    return persisted != null &&
        persisted.kind == _ValidatorKind.etag &&
        _isStrongEntityTag(persisted.value);
  }

  bool _strongResumeIdentityMatches(HttpHeaders responseHeaders) {
    final callerIfRange = _headerValue(headers, HttpHeaders.ifRangeHeader);
    final expected = callerIfRange != null && _isStrongEntityTag(callerIfRange)
        ? callerIfRange
        : _entityValidator?.kind == _ValidatorKind.etag &&
              _isStrongEntityTag(_entityValidator!.value)
        ? _entityValidator!.value
        : null;
    final responseEtag = responseHeaders.value(HttpHeaders.etagHeader)?.trim();
    return expected != null && responseEtag == expected;
  }

  Future<void> _discardPartialForRestart() async {
    if (await partFile.exists()) {
      await partFile.delete();
    }
    await _deleteValidatorIfPresent();
    _entityValidator = null;
  }

  Future<_EntityValidator?> _readPartialValidator() async {
    if (!await validatorFile.exists()) {
      return null;
    }
    final validator = _EntityValidator.tryParse(
      await validatorFile.readAsString(),
      resourceFingerprint: _resourceFingerprint,
    );
    if (validator == null) {
      await validatorFile.delete();
    }
    return validator;
  }

  Future<void> _commitValidatorForPartial(_EntityValidator? validator) async {
    if (validator == null) {
      await _deleteValidatorIfPresent();
      return;
    }
    await validatorFile.writeAsString(
      validator.serialize(resourceFingerprint: _resourceFingerprint),
      flush: true,
    );
  }

  Future<void> _deleteValidatorIfPresent() async {
    if (await validatorFile.exists()) {
      await validatorFile.delete();
    }
  }

  Future<void> _deleteValidatorAfterSuccess() async {
    try {
      await _deleteValidatorIfPresent();
    } on FileSystemException {
      // The media file has already been atomically promoted. A stale tiny
      // validator is harmless and will be removed before the next fresh GET;
      // do not turn a completed download into a false failure.
    }
  }

  Future<T> _awaitConnectionPhase<T>(
    Future<T> operation,
    String timeoutMessage,
  ) async {
    final timeout = _phaseTimeout(owner.connectionTimeout);
    final timedOperation = operation.timeout(
      timeout,
      onTimeout: () {
        final failure = _RetryableTransferFailure(
          timeoutMessage,
          kind: HttpAudioTransferFailureKind.connectionTimeout,
        );
        _abortAttempt(failure);
        throw failure;
      },
    );

    return Future.any(<Future<T>>[
      timedOperation,
      _terminalAbort.future.then<T>((_) {
        _throwIfTerminal();
        throw StateError('Unreachable terminal transfer state.');
      }),
    ]);
  }

  Duration _phaseTimeout(Duration requested) {
    // The global watchdog is the authoritative total timeout. A phase should
    // never get a longer standalone timeout than that complete-transfer cap.
    return requested < owner.totalTimeout ? requested : owner.totalTimeout;
  }

  Future<void> _waitBeforeRetry(
    int failedAttempt, {
    Duration? retryAfter,
  }) async {
    final exponent = (failedAttempt - 1).clamp(0, 4).toInt();
    final multiplier = 1 << exponent;
    final backoff = owner.retryDelay * multiplier;
    final delay = retryAfter != null && retryAfter > backoff
        ? retryAfter
        : backoff;
    if (delay == Duration.zero) {
      _throwIfTerminal();
      return;
    }
    final retry = Completer<void>();
    final timer = Timer(delay, retry.complete);
    try {
      await Future.any<void>(<Future<void>>[
        retry.future,
        _terminalAbort.future,
      ]);
    } finally {
      timer.cancel();
    }
    _throwIfTerminal();
  }

  Duration? _retryAfter(HttpHeaders headers) {
    final value = headers.value(HttpHeaders.retryAfterHeader)?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = int.tryParse(value);
    final Duration wait;
    if (seconds != null) {
      if (seconds < 0) return null;
      // A long server-requested delay is still interrupted by the deadline.
      wait = seconds > owner.totalTimeout.inSeconds
          ? owner.totalTimeout
          : Duration(seconds: seconds);
    } else {
      try {
        wait = HttpDate.parse(value).difference(DateTime.now());
      } on Object {
        return null;
      }
    }
    if (wait <= Duration.zero) return null;
    return wait < owner.totalTimeout ? wait : owner.totalTimeout;
  }

  _RetryableTransferFailure? _asRetryableFailure(Object error) {
    if (error is _RetryableTransferFailure) {
      return error;
    }
    if (error is SocketException ||
        error is HttpException ||
        error is TlsException) {
      return _RetryableTransferFailure(
        'A network error interrupted the audio transfer.',
        kind: HttpAudioTransferFailureKind.network,
        cause: error,
      );
    }
    if (error is TimeoutException) {
      return _RetryableTransferFailure(
        'A network operation timed out during the audio transfer.',
        kind: HttpAudioTransferFailureKind.network,
        cause: error,
      );
    }
    return null;
  }

  void _startWatchdogs() {
    _totalTimer = Timer(owner.totalTimeout, () {
      _requestTerminalAbort(
        const HttpAudioTransferException(
          'The total audio transfer timeout elapsed.',
          kind: HttpAudioTransferFailureKind.totalTimeout,
        ),
      );
    });
    final events = cancellationEvents;
    if (events != null) {
      _cancellationSubscription = events.listen(
        (_) => _cancelTransfer(),
        onError: _abortForCancellationError,
      );
    } else if (isCancelled != null) {
      _cancellationTimer = Timer.periodic(
        owner.cancellationPollInterval,
        (_) => _pollCancellation(),
      );
    }
  }

  void _stopWatchdogs() {
    _totalTimer?.cancel();
    _totalTimer = null;
    _cancellationTimer?.cancel();
    _cancellationTimer = null;
    unawaited(_cancellationSubscription?.cancel());
    _cancellationSubscription = null;
  }

  void _pollCancellation() {
    if (_terminalException != null ||
        _cancellationCallbackError != null ||
        isCancelled == null) {
      return;
    }
    try {
      if (isCancelled!()) {
        _cancelTransfer();
      }
    } catch (error, stackTrace) {
      _abortForCancellationError(error, stackTrace);
    }
  }

  void _cancelTransfer() => _requestTerminalAbort(
    const HttpAudioTransferException(
      'The audio transfer was cancelled.',
      kind: HttpAudioTransferFailureKind.cancelled,
    ),
  );

  void _abortForCancellationError(Object error, StackTrace stackTrace) {
    if (_hasTerminalFailure) return;
    _cancellationCallbackError = error;
    _cancellationCallbackStack = stackTrace;
    _abortActive(error, stackTrace);
    if (!_terminalAbort.isCompleted) _terminalAbort.complete();
  }

  void _throwIfTerminal() {
    final callbackError = _cancellationCallbackError;
    if (callbackError != null) {
      Error.throwWithStackTrace(
        callbackError,
        _cancellationCallbackStack ?? StackTrace.current,
      );
    }
    final terminalException = _terminalException;
    if (terminalException != null) {
      throw terminalException;
    }
  }

  bool get _hasTerminalFailure =>
      _terminalException != null || _cancellationCallbackError != null;

  void _requestTerminalAbort(HttpAudioTransferException exception) {
    if (_terminalException != null || _cancellationCallbackError != null) {
      return;
    }
    _terminalException = exception;
    _abortActive(exception, StackTrace.current);
    if (!_terminalAbort.isCompleted) {
      _terminalAbort.complete();
    }
  }

  void _abortAttempt(Object error) {
    _abortActive(error, StackTrace.current);
  }

  void _abortActive(Object error, [StackTrace? stackTrace]) {
    _activeRequest?.abort(error, stackTrace);
    _activeClient?.close(force: true);
  }

  void _reportProgress({
    required int transferredBytes,
    required int? totalBytes,
    required int attempt,
    required bool resumed,
  }) {
    try {
      onProgress?.call(
        HttpAudioTransferProgress(
          transferredBytes: transferredBytes,
          totalBytes: totalBytes,
          attempt: attempt,
          resumed: resumed,
        ),
      );
    } catch (error, stackTrace) {
      throw _TransferCallbackFailure(error, stackTrace);
    }
  }
}

class _ResponsePlan {
  const _ResponsePlan({
    required this.startingBytes,
    required this.expectedResponseBytes,
    required this.totalBytes,
    required this.append,
  });

  final int startingBytes;
  final int? expectedResponseBytes;
  final int? totalBytes;
  final bool append;

  factory _ResponsePlan.fromResponse(
    HttpClientResponse response, {
    required int requestedOffset,
    required _RequestedAudioRange? requestedRange,
    required int? expectedContentLength,
  }) {
    if (response.statusCode == HttpStatus.ok) {
      final length = response.contentLength < 0 ? null : response.contentLength;
      if (requestedRange != null &&
          requestedRange.transport == HttpAudioRangeTransport.queryParameter) {
        if (length == null || length == requestedRange.length) {
          return _ResponsePlan(
            startingBytes: requestedRange.start,
            expectedResponseBytes: requestedRange.length,
            totalBytes: requestedRange.total,
            append: requestedRange.start > 0,
          );
        }
        // A server may ignore the query range and return the complete entity.
        // Accept that only when its size proves it is the full expected file;
        // FileMode.write then restarts safely instead of appending it.
        if (length == requestedRange.total) {
          return _ResponsePlan(
            startingBytes: 0,
            expectedResponseBytes: length,
            totalBytes: length,
            append: false,
          );
        }
        throw const HttpAudioTransferException(
          'The audio server ignored or changed the requested URL range.',
          kind: HttpAudioTransferFailureKind.invalidRange,
        );
      }
      if (requestedRange != null) {
        if (length != null && length != requestedRange.total) {
          throw const HttpAudioTransferException(
            'The audio server ignored the byte range with an unexpected size.',
            kind: HttpAudioTransferFailureKind.invalidRange,
          );
        }
        return _ResponsePlan(
          startingBytes: 0,
          expectedResponseBytes: length ?? requestedRange.total,
          totalBytes: requestedRange.total,
          append: false,
        );
      }
      if (length != null &&
          expectedContentLength != null &&
          length != expectedContentLength) {
        throw const HttpAudioTransferException(
          'The audio server returned an unexpected entity length.',
          kind: HttpAudioTransferFailureKind.invalidRange,
        );
      }
      return _ResponsePlan(
        startingBytes: 0,
        expectedResponseBytes: length ?? expectedContentLength,
        totalBytes: length ?? expectedContentLength,
        append: false,
      );
    }

    final rawContentRange = response.headers.value(
      HttpHeaders.contentRangeHeader,
    );
    final contentRange = rawContentRange == null
        ? null
        : _ParsedContentRange.tryParse(rawContentRange);
    if (contentRange == null) {
      throw const HttpAudioTransferException(
        'A 206 response did not contain a valid Content-Range header.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }
    if (contentRange.start != requestedOffset) {
      throw HttpAudioTransferException(
        'Content-Range started at ${contentRange.start}, but '
        '$requestedOffset was requested.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }

    if (requestedRange != null &&
        (contentRange.end != requestedRange.end ||
            contentRange.total != requestedRange.total)) {
      throw const HttpAudioTransferException(
        'The media server returned a different byte range than requested.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }
    if (expectedContentLength != null &&
        contentRange.total != expectedContentLength) {
      throw const HttpAudioTransferException(
        'The media server changed the expected entity length.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }

    final rangeLength = contentRange.end - contentRange.start + 1;
    if (response.contentLength >= 0 && response.contentLength != rangeLength) {
      throw const HttpAudioTransferException(
        'Content-Length does not match the declared Content-Range.',
        kind: HttpAudioTransferFailureKind.invalidRange,
      );
    }

    return _ResponsePlan(
      startingBytes: requestedOffset,
      expectedResponseBytes: rangeLength,
      totalBytes: contentRange.total,
      append: requestedOffset > 0,
    );
  }
}

class _RequestedAudioRange {
  const _RequestedAudioRange({
    required this.start,
    required this.end,
    required this.total,
    required this.transport,
    required this.queryParameterName,
  });

  final int start;
  final int end;
  final int total;
  final HttpAudioRangeTransport transport;
  final String queryParameterName;

  int get length => end - start + 1;

  Uri applyTo(Uri source) {
    if (transport != HttpAudioRangeTransport.queryParameter) {
      return source;
    }
    return source.replace(
      queryParameters: <String, String>{
        ...source.queryParameters,
        queryParameterName: '$start-$end',
      },
    );
  }
}

class _ParsedContentRange {
  const _ParsedContentRange({
    required this.start,
    required this.end,
    required this.total,
  });

  final int start;
  final int end;
  final int total;

  static final RegExp _pattern = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  static _ParsedContentRange? tryParse(String value) {
    final match = _pattern.firstMatch(value.trim());
    if (match == null) {
      return null;
    }
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final total = int.tryParse(match.group(3)!);
    if (start == null ||
        end == null ||
        start < 0 ||
        end < start ||
        total == null ||
        total <= 0 ||
        end >= total) {
      return null;
    }
    return _ParsedContentRange(start: start, end: end, total: total);
  }
}

bool _containsHeader(Map<String, String> headers, String name) => headers.keys
    .any((headerName) => headerName.toLowerCase() == name.toLowerCase());

String? _headerValue(Map<String, String> headers, String name) {
  final normalizedName = name.toLowerCase();
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == normalizedName) {
      return entry.value.trim();
    }
  }
  return null;
}

bool _isStrongEntityTag(String value) {
  final normalized = value.trim();
  if (normalized.length < 2 ||
      normalized.startsWith('W/') ||
      !normalized.startsWith('"') ||
      !normalized.endsWith('"')) {
    return false;
  }
  return normalized
      .substring(1, normalized.length - 1)
      .runes
      .every(
        (value) =>
            value == 0x21 ||
            (value >= 0x23 && value <= 0x7e) ||
            (value >= 0x80 && value <= 0xff),
      );
}

String _fingerprintUri(Uri uri) =>
    sha256.convert(utf8.encode(uri.removeFragment().toString())).toString();

_EntityValidator? _extractResponseValidator(
  HttpHeaders headers,
  String responseFingerprint,
) {
  final etag = headers.value(HttpHeaders.etagHeader)?.trim();
  if (etag != null && _isStrongEntityTag(etag)) {
    return _EntityValidator(_ValidatorKind.etag, etag, responseFingerprint);
  }
  final lastModified = headers.value(HttpHeaders.lastModifiedHeader)?.trim();
  return lastModified == null || lastModified.isEmpty
      ? null
      : _EntityValidator(
          _ValidatorKind.lastModified,
          lastModified,
          responseFingerprint,
        );
}

enum _ValidatorKind { etag, lastModified }

class _EntityValidator {
  const _EntityValidator(this.kind, this.value, this.responseFingerprint);

  final _ValidatorKind kind;
  final String value;
  final String responseFingerprint;

  bool matches(HttpHeaders headers) {
    final headerName = switch (kind) {
      _ValidatorKind.etag => HttpHeaders.etagHeader,
      _ValidatorKind.lastModified => HttpHeaders.lastModifiedHeader,
    };
    final responseValue = headers.value(headerName)?.trim();
    return responseValue == null || responseValue == value;
  }

  String serialize({required String resourceFingerprint}) =>
      '${kind.name}\n$value\n$resourceFingerprint\n$responseFingerprint';

  static _EntityValidator? tryParse(
    String serialized, {
    required String resourceFingerprint,
  }) {
    final fields = serialized.split('\n');
    if (fields.length != 4 ||
        fields[2] != resourceFingerprint ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(fields[3])) {
      return null;
    }
    final [kindName, value, _, responseFingerprint] = fields;
    final kind = switch (kindName) {
      'etag' => _ValidatorKind.etag,
      'lastModified' => _ValidatorKind.lastModified,
      _ => null,
    };
    if (kind == null ||
        value.isEmpty ||
        value.contains('\r') ||
        (kind == _ValidatorKind.etag && !_isStrongEntityTag(value))) {
      return null;
    }
    return _EntityValidator(kind, value, responseFingerprint);
  }
}

int? _parseUnsatisfiedContentRangeTotal(String? value) {
  if (value == null) {
    return null;
  }
  final match = RegExp(
    r'^bytes\s+\*/(\d+)$',
    caseSensitive: false,
  ).firstMatch(value.trim());
  return match == null ? null : int.tryParse(match.group(1)!);
}

void _validateContentType(HttpHeaders headers) {
  final value = headers.value(HttpHeaders.contentTypeHeader);
  if (value == null) {
    return;
  }
  final mimeType = value.split(';').first.trim().toLowerCase();
  if (mimeType == 'text/html' ||
      mimeType == 'application/xhtml+xml' ||
      mimeType == 'application/json' ||
      mimeType == 'text/json' ||
      mimeType.endsWith('+json')) {
    throw HttpAudioTransferException(
      'The audio URL returned $mimeType instead of media bytes.',
      kind: HttpAudioTransferFailureKind.invalidContent,
    );
  }
}

const int _maximumSniffBytes = 512;

enum _PayloadDisposition { undecided, media, html, json, emptyOrWhitespace }

void _appendPrefix(List<int> prefix, List<int> chunk) {
  if (prefix.length >= _maximumSniffBytes) {
    return;
  }
  final remaining = _maximumSniffBytes - prefix.length;
  prefix.addAll(chunk.take(remaining));
}

_PayloadDisposition _inspectPayloadPrefix(
  List<int> bytes, {
  bool endOfStream = false,
}) {
  var index = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xef &&
      bytes[1] == 0xbb &&
      bytes[2] == 0xbf) {
    index = 3;
  }
  while (index < bytes.length && _isAsciiWhitespace(bytes[index])) {
    index++;
  }
  if (index >= bytes.length) {
    if (endOfStream || bytes.length >= _maximumSniffBytes) {
      return _PayloadDisposition.emptyOrWhitespace;
    }
    return _PayloadDisposition.undecided;
  }

  final first = bytes[index];
  if (first == 0x3c) {
    return _PayloadDisposition.html;
  }
  if (first == 0x7b || first == 0x5b) {
    return _PayloadDisposition.json;
  }
  return _PayloadDisposition.media;
}

bool _isAsciiWhitespace(int value) =>
    value == 0x20 || value == 0x09 || value == 0x0a || value == 0x0d;

class _RetryableTransferFailure implements Exception {
  const _RetryableTransferFailure(
    this.message, {
    required this.kind,
    this.statusCode,
    this.cause,
    this.retryAfter,
  });

  final String message;
  final HttpAudioTransferFailureKind kind;
  final int? statusCode;
  final Object? cause;
  final Duration? retryAfter;
}

bool _isRetryableHttpStatus(int statusCode) =>
    statusCode == 408 ||
    statusCode == 425 ||
    statusCode == HttpStatus.tooManyRequests ||
    statusCode >= HttpStatus.internalServerError;

class _TransferCallbackFailure implements Exception {
  const _TransferCallbackFailure(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}
