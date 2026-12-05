import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:bstream_music/services/downloader/http_audio_transfer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temporaryDirectory;
  late File destination;

  setUp(() async {
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'http_audio_transfer_test_',
    );
    destination = File(
      '${temporaryDirectory.path}${Platform.pathSeparator}track.mp3',
    );
  });

  tearDown(() async {
    if (await temporaryDirectory.exists()) {
      await temporaryDirectory.delete(recursive: true);
    }
  });

  test('downloads with caller headers and reports progress', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3, 4, 5];
    String? receivedHeader;
    String? receivedMethod;
    final server = await _startServer((request) async {
      receivedHeader = request.headers.value('x-audio-token');
      receivedMethod = request.method;
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);
    final progress = <HttpAudioTransferProgress>[];

    final result = await HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
      headers: const <String, String>{'X-Audio-Token': 'secret'},
      onProgress: progress.add,
    );

    expect(receivedMethod, 'GET');
    expect(receivedHeader, 'secret');
    expect(await destination.readAsBytes(), payload);
    expect(
      await HttpAudioTransfer.partialFileFor(destination).exists(),
      isFalse,
    );
    expect(result.file.path, destination.path);
    expect(result.length, payload.length);
    expect(result.attempts, 1);
    expect(result.resumed, isFalse);
    expect(progress.first.transferredBytes, 0);
    expect(progress.first.totalBytes, payload.length);
    expect(progress.last.transferredBytes, payload.length);
    expect(progress.last.fraction, 1);
  });

  test(
    'coalesces a large continuous transfer and reports its final bytes',
    () async {
      final payload = Uint8List(40 * 1024 * 1024)
        ..setRange(0, 4, [0x66, 0x4c, 0x61, 0x43]);
      var requests = 0;
      final server = await _startServer((request) async {
        requests++;
        expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = payload.length
          ..headers.contentType = ContentType('audio', 'flac')
          ..headers.set(HttpHeaders.etagHeader, '"large"')
          ..add(payload);
        await request.response.close();
      });
      addTearDown(server.close);
      final progress = <HttpAudioTransferProgress>[];
      final clock = Stopwatch()..start();
      final result = await HttpAudioTransfer().download(
        uri: server.uri,
        destination: destination,
        expectedContentLength: payload.length,
        onProgress: progress.add,
      );
      expect(result.length, payload.length);
      expect(requests, 1);
      expect(progress.first.transferredBytes, 0);
      expect(progress.last.transferredBytes, payload.length);
      expect(
        progress.length,
        lessThanOrEqualTo(clock.elapsedMilliseconds ~/ 125 + 5),
      );
      expect(await destination.readAsBytes(), payload);
    },
  );

  test('downloads URL-ranged media in bounded sequential chunks', () async {
    final payload = <int>[
      0x49,
      0x44,
      0x33,
      ...List<int>.generate(22, (index) => index + 1),
    ];
    final requestedRanges = <String>[];
    final server = await _startServer((request) async {
      final range = request.uri.queryParameters['range']!;
      requestedRanges.add(range);
      final bounds = range.split('-').map(int.parse).toList(growable: false);
      final body = payload.sublist(bounds[0], bounds[1] + 1);
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = body.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(body);
      await request.response.close();
    });
    addTearDown(server.close);
    final progress = <HttpAudioTransferProgress>[];

    final result = await HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
      rangePlan: HttpAudioRangePlan(
        totalBytes: payload.length,
        maximumChunkBytes: 8,
        transport: HttpAudioRangeTransport.queryParameter,
      ),
      onProgress: progress.add,
    );

    expect(requestedRanges, <String>['0-7', '8-15', '16-23', '24-24']);
    expect(await destination.readAsBytes(), payload);
    expect(result.length, payload.length);
    expect(result.resumed, isFalse);
    expect(progress.last.transferredBytes, payload.length);
    expect(progress.last.totalBytes, payload.length);
    expect(progress.last.fraction, 1);
  });

  test(
    'resumes a validated URL-ranged partial without duplicating bytes',
    () async {
      final payload = <int>[
        0x49,
        0x44,
        0x33,
        ...List<int>.generate(17, (index) => index + 1),
      ];
      const partialLength = 6;
      await HttpAudioTransfer.partialFileFor(
        destination,
      ).writeAsBytes(payload.take(partialLength).toList());
      final requestedRanges = <String>[];
      final server = await _startServer((request) async {
        final range = request.uri.queryParameters['range']!;
        requestedRanges.add(range);
        final bounds = range.split('-').map(int.parse).toList(growable: false);
        final body = payload.sublist(bounds[0], bounds[1] + 1);
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = body.length
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
          ..add(body);
        await request.response.close();
      });
      addTearDown(server.close);

      final result = await HttpAudioTransfer().download(
        uri: server.uri,
        destination: destination,
        headers: const <String, String>{
          HttpHeaders.ifRangeHeader: '"entity-v1"',
        },
        rangePlan: HttpAudioRangePlan(
          totalBytes: payload.length,
          maximumChunkBytes: 8,
          transport: HttpAudioRangeTransport.queryParameter,
        ),
      );

      expect(requestedRanges, <String>['6-13', '14-19']);
      expect(await destination.readAsBytes(), payload);
      expect(result.resumed, isTrue);
    },
  );

  test('downloads header-ranged media in bounded sequential chunks', () async {
    final payload = <int>[
      0x49,
      0x44,
      0x33,
      ...List<int>.generate(15, (index) => index + 1),
    ];
    final requestedRanges = <String>[];
    final server = await _startServer((request) async {
      final header = request.headers.value(HttpHeaders.rangeHeader)!;
      requestedRanges.add(header);
      final raw = header.substring('bytes='.length);
      final bounds = raw.split('-').map(int.parse).toList(growable: false);
      final body = payload.sublist(bounds[0], bounds[1] + 1);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..contentLength = body.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes ${bounds[0]}-${bounds[1]}/${payload.length}',
        )
        ..add(body);
      await request.response.close();
    });
    addTearDown(server.close);

    final result = await HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
      rangePlan: HttpAudioRangePlan(
        totalBytes: payload.length,
        maximumChunkBytes: 7,
        transport: HttpAudioRangeTransport.header,
      ),
    );

    expect(requestedRanges, <String>['bytes=0-6', 'bytes=7-13', 'bytes=14-17']);
    expect(await destination.readAsBytes(), payload);
    expect(result.length, payload.length);
    expect(result.resumed, isFalse);
  });

  test('gives each completed range a fresh retry budget', () async {
    const payload = [0x49, 0x44, 0x33, 4, 5, 6, 7, 8, 9];
    final failedRanges = <String>{};
    final server = await _startServer((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader)!;
      if (failedRanges.add(range)) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        final [start, end] = range
            .substring(6)
            .split('-')
            .map(int.parse)
            .toList();
        final bytes = payload.sublist(start, end + 1);
        request.response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = bytes.length
          ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/9')
          ..add(bytes);
      }
      await request.response.close();
    });
    addTearDown(server.close);

    final result =
        await HttpAudioTransfer(
          maxRetries: 1,
          retryDelay: Duration.zero,
        ).download(
          uri: server.uri,
          destination: destination,
          rangePlan: const HttpAudioRangePlan(
            totalBytes: 9,
            maximumChunkBytes: 3,
            transport: HttpAudioRangeTransport.header,
          ),
        );

    expect(result.attempts, 4);
    expect(await destination.readAsBytes(), payload);
  });

  test('switches unvalidated header ranges to a complete GET', () async {
    const payload = [0x49, 0x44, 0x33, 4, 5, 6, 7, 8, 9];
    final ranges = <String?>[];
    final server = await _startServer((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      if (range != null) {
        request.response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = 4
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-3/9')
          ..add([0x49, 0x44, 0x33, 99]);
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = payload.length
          ..add(payload);
      }
      await request.response.close();
    });
    addTearDown(server.close);
    final result = await HttpAudioTransfer(maxRetries: 0).download(
      uri: server.uri,
      destination: destination,
      rangePlan: const HttpAudioRangePlan(
        totalBytes: 9,
        maximumChunkBytes: 4,
        transport: HttpAudioRangeTransport.header,
      ),
    );
    expect(ranges, ['bytes=0-3', null]);
    expect(result.resumed, isFalse);
    expect(await destination.readAsBytes(), payload);
  });

  test('resumes a .part file with a validated byte range', () async {
    final payload = <int>[0x49, 0x44, 0x33, 10, 11, 12, 13, 14, 15, 16];
    const partialLength = 4;
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    await partFile.writeAsBytes(payload.take(partialLength).toList());
    String? rangeHeader;
    final server = await _startServer((request) async {
      rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      final remaining = payload.sublist(partialLength);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..contentLength = remaining.length
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $partialLength-${payload.length - 1}/${payload.length}',
        )
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(remaining);
      await request.response.close();
    });
    addTearDown(server.close);
    final progress = <HttpAudioTransferProgress>[];

    final result = await HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
      headers: const <String, String>{HttpHeaders.ifRangeHeader: '"entity-v1"'},
      onProgress: progress.add,
    );

    expect(rangeHeader, 'bytes=$partialLength-');
    expect(await destination.readAsBytes(), payload);
    expect(result.resumed, isTrue);
    expect(progress.first.transferredBytes, partialLength);
    expect(progress.first.totalBytes, payload.length);
    expect(progress.first.resumed, isTrue);
  });

  test(
    'restarts safely when the server ignores Range and returns 200',
    () async {
      final payload = <int>[0x49, 0x44, 0x33, 20, 21, 22, 23];
      final partFile = HttpAudioTransfer.partialFileFor(destination);
      await partFile.writeAsBytes(<int>[0x49, 0x44, 0x33, 99]);
      String? rangeHeader;
      final server = await _startServer((request) async {
        rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = payload.length
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(payload);
        await request.response.close();
      });
      addTearDown(server.close);

      final result = await HttpAudioTransfer().download(
        uri: server.uri,
        destination: destination,
        headers: const <String, String>{
          HttpHeaders.ifRangeHeader: '"entity-v1"',
        },
      );

      expect(rangeHeader, 'bytes=4-');
      expect(await destination.readAsBytes(), payload);
      expect(result.resumed, isFalse);
    },
  );

  test('restarts safely when a legacy part has no validator', () async {
    final payload = <int>[0x49, 0x44, 0x33, 31, 32, 33, 34];
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    await partFile.writeAsBytes(<int>[0x49, 0x44, 0x33, 99]);
    String? rangeHeader;
    final server = await _startServer((request) async {
      rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);

    final result = await HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
    );

    expect(rangeHeader, isNull);
    expect(await destination.readAsBytes(), payload);
    expect(result.resumed, isFalse);
  });

  test(
    'rejects a mismatched Content-Range without changing partial data',
    () async {
      final partFile = HttpAudioTransfer.partialFileFor(destination);
      final partial = <int>[0x49, 0x44, 0x33, 1];
      await partFile.writeAsBytes(partial);
      final server = await _startServer((request) async {
        final body = <int>[2, 3, 4, 5];
        request.response
          ..statusCode = HttpStatus.partialContent
          ..contentLength = body.length
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 3-6/7')
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(body);
        await request.response.close();
      });
      addTearDown(server.close);

      await expectLater(
        HttpAudioTransfer(maxRetries: 0).download(
          uri: server.uri,
          destination: destination,
          headers: const <String, String>{
            HttpHeaders.ifRangeHeader: '"entity-v1"',
          },
        ),
        throwsA(
          isA<HttpAudioTransferException>().having(
            (error) => error.kind,
            'kind',
            HttpAudioTransferFailureKind.invalidRange,
          ),
        ),
      );

      expect(await partFile.readAsBytes(), partial);
      expect(await destination.exists(), isFalse);
    },
  );

  test('rejects a 206 range whose total length is unknown', () async {
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    final partial = <int>[0x49, 0x44, 0x33];
    await partFile.writeAsBytes(partial);
    final server = await _startServer((request) async {
      final body = <int>[1, 2, 3];
      request.response
        ..statusCode = HttpStatus.partialContent
        ..contentLength = body.length
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 3-5/*')
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(body);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: server.uri,
        destination: destination,
        headers: const <String, String>{
          HttpHeaders.ifRangeHeader: '"entity-v1"',
        },
      ),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.invalidRange,
        ),
      ),
    );

    expect(await partFile.readAsBytes(), partial);
  });

  test('does not append bytes beyond the declared Content-Range', () async {
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    final partial = <int>[0x49, 0x44, 0x33];
    await partFile.writeAsBytes(partial);
    final server = await _startServer((request) async {
      request.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 3-5/6')
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(<int>[1, 2, 3, 4]);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: server.uri,
        destination: destination,
        headers: const <String, String>{
          HttpHeaders.ifRangeHeader: '"entity-v1"',
        },
      ),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.invalidResponse,
        ),
      ),
    );

    expect(await partFile.readAsBytes(), partial);
  });

  test('promotes an already complete part confirmed by HTTP 416', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    await partFile.writeAsBytes(payload);
    String? rangeHeader;
    final server = await _startServer((request) async {
      rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      request.response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${payload.length}',
        );
      await request.response.close();
    });
    addTearDown(server.close);

    final result = await HttpAudioTransfer(maxRetries: 0).download(
      uri: server.uri,
      destination: destination,
      headers: const <String, String>{HttpHeaders.ifRangeHeader: '"entity-v1"'},
    );

    expect(rangeHeader, 'bytes=${payload.length}-');
    expect(await destination.readAsBytes(), payload);
    expect(await partFile.exists(), isFalse);
    expect(result.resumed, isTrue);
  });

  test(
    'does not promote a same-length part after 416 without a strong ETag',
    () async {
      final stale = <int>[0x49, 0x44, 0x33, 9, 9, 9];
      final current = <int>[0x49, 0x44, 0x33, 1, 2, 3];
      final partFile = HttpAudioTransfer.partialFileFor(destination);
      await partFile.writeAsBytes(stale);
      final ranges = <String?>[];
      final server = await _startServer((request) async {
        ranges.add(request.headers.value(HttpHeaders.rangeHeader));
        if (ranges.length == 1) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${current.length}',
            );
        } else {
          request.response
            ..statusCode = HttpStatus.ok
            ..contentLength = current.length
            ..headers.contentType = ContentType('audio', 'mpeg')
            ..add(current);
        }
        await request.response.close();
      });
      addTearDown(server.close);

      final result =
          await HttpAudioTransfer(
            maxRetries: 1,
            retryDelay: Duration.zero,
          ).download(
            uri: server.uri,
            destination: destination,
            headers: const <String, String>{
              HttpHeaders.ifRangeHeader: 'W/"entity-v1"',
            },
          );

      expect(ranges, <String?>['bytes=${stale.length}-', null]);
      expect(await destination.readAsBytes(), current);
      expect(result.attempts, 2);
      expect(result.resumed, isFalse);
    },
  );

  test(
    'restarts a same-length part when 416 omits the expected strong ETag',
    () async {
      final stale = <int>[0x49, 0x44, 0x33, 9, 9, 9];
      final current = <int>[0x49, 0x44, 0x33, 1, 2, 3];
      final partFile = HttpAudioTransfer.partialFileFor(destination);
      await partFile.writeAsBytes(stale);
      final ranges = <String?>[];
      final server = await _startServer((request) async {
        ranges.add(request.headers.value(HttpHeaders.rangeHeader));
        if (ranges.length == 1) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes */${current.length}',
            );
        } else {
          request.response
            ..statusCode = HttpStatus.ok
            ..contentLength = current.length
            ..headers.contentType = ContentType('audio', 'mpeg')
            ..headers.set(HttpHeaders.etagHeader, '"entity-v2"')
            ..add(current);
        }
        await request.response.close();
      });
      addTearDown(server.close);

      final result =
          await HttpAudioTransfer(
            maxRetries: 1,
            retryDelay: Duration.zero,
          ).download(
            uri: server.uri,
            destination: destination,
            headers: const <String, String>{
              HttpHeaders.ifRangeHeader: '"entity-v1"',
            },
          );

      expect(ranges, <String?>['bytes=${stale.length}-', null]);
      expect(await destination.readAsBytes(), current);
      expect(result.attempts, 2);
      expect(result.resumed, isFalse);
    },
  );

  test('restarts when the remote entity is shorter than the partial', () async {
    final stale = <int>[0x49, 0x44, 0x33, 9, 9, 9, 9, 9];
    final current = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    await partFile.writeAsBytes(stale);
    final ranges = <String?>[];
    final server = await _startServer((request) async {
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      if (ranges.length == 1) {
        request.response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */${current.length}',
          );
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = current.length
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(HttpHeaders.etagHeader, '"entity-v2"')
          ..add(current);
      }
      await request.response.close();
    });
    addTearDown(server.close);

    final result =
        await HttpAudioTransfer(
          maxRetries: 1,
          retryDelay: Duration.zero,
        ).download(
          uri: server.uri,
          destination: destination,
          headers: const <String, String>{
            HttpHeaders.ifRangeHeader: '"entity-v1"',
          },
        );

    expect(ranges, <String?>['bytes=${stale.length}-', null]);
    expect(await destination.readAsBytes(), current);
    expect(result.attempts, 2);
    expect(result.resumed, isFalse);
  });

  test('exposes status and URL refresh policy for HTTP failures', () async {
    final statuses = <int>[
      HttpStatus.forbidden,
      HttpStatus.gone,
      HttpStatus.notFound,
    ];
    var requestIndex = 0;
    final server = await _startServer((request) async {
      request.response.statusCode = statuses[requestIndex++];
      await request.response.close();
    });
    addTearDown(server.close);
    final transfer = HttpAudioTransfer(maxRetries: 0);

    for (var index = 0; index < statuses.length; index++) {
      final currentDestination = File(
        '${temporaryDirectory.path}${Platform.pathSeparator}status-$index.mp3',
      );
      final partFile = HttpAudioTransfer.partialFileFor(currentDestination);
      await partFile.writeAsBytes(<int>[0x49, 0x44, 0x33]);

      Object? caught;
      try {
        await transfer.download(
          uri: server.uri,
          destination: currentDestination,
        );
      } catch (error) {
        caught = error;
      }

      expect(caught, isA<HttpAudioTransferException>());
      final exception = caught! as HttpAudioTransferException;
      expect(exception.statusCode, statuses[index]);
      expect(
        exception.shouldRefreshUrl,
        statuses[index] == HttpStatus.forbidden ||
            statuses[index] == HttpStatus.gone,
      );
      expect(await partFile.readAsBytes(), <int>[0x49, 0x44, 0x33]);
    }
  });

  test('retries rate limits and transient server responses', () async {
    final payload = <int>[
      0x49,
      0x44,
      0x33,
      ...List<int>.generate(32, (i) => i),
    ];
    var requestCount = 0;
    final server = await _startServer((request) async {
      requestCount += 1;
      if (requestCount == 1) {
        request.response.statusCode = HttpStatus.tooManyRequests;
      } else if (requestCount == 2) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
      } else {
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = payload.length
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(payload);
      }
      await request.response.close();
    });
    addTearDown(server.close);

    final result = await HttpAudioTransfer(
      maxRetries: 2,
      retryDelay: Duration.zero,
    ).download(uri: server.uri, destination: destination);

    expect(result.attempts, 3);
    expect(requestCount, 3);
    expect(await destination.readAsBytes(), payload);
  });

  test('preserves transient HTTP status after retry exhaustion', () async {
    var requestCount = 0;
    final server = await _startServer((request) async {
      requestCount += 1;
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
    });
    addTearDown(server.close);

    Object? caught;
    try {
      await HttpAudioTransfer(
        maxRetries: 1,
        retryDelay: Duration.zero,
      ).download(uri: server.uri, destination: destination);
    } catch (error) {
      caught = error;
    }

    expect(caught, isA<HttpAudioTransferException>());
    expect(
      (caught! as HttpAudioTransferException).statusCode,
      HttpStatus.serviceUnavailable,
    );
    expect(requestCount, 2);
  });

  test('rejects HTML by content type and preserves an existing part', () async {
    final partFile = HttpAudioTransfer.partialFileFor(destination);
    final partial = <int>[0x49, 0x44, 0x33, 1];
    await partFile.writeAsBytes(partial);
    final server = await _startServer((request) async {
      final body = '<html>expired</html>'.codeUnits;
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = body.length
        ..headers.contentType = ContentType.html
        ..add(body);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
      ).download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.invalidContent,
        ),
      ),
    );

    expect(await partFile.readAsBytes(), partial);
  });

  test('sniffs and rejects JSON disguised as audio', () async {
    final server = await _startServer((request) async {
      final body = ' \r\n {"error":"expired"}'.codeUnits;
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = body.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(body);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
      ).download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.invalidContent,
        ),
      ),
    );

    expect(await destination.exists(), isFalse);
    expect(
      await HttpAudioTransfer.partialFileFor(destination).exists(),
      isFalse,
    );
  });

  test('retries an idle network response and resumes the saved bytes', () async {
    final payload = List<int>.generate(32 * 1024, (index) => index & 0xff)
      ..setRange(0, 3, <int>[0x49, 0x44, 0x33]);
    const firstChunkLength = 16 * 1024;
    var requests = 0;
    final ranges = <String?>[];
    final ifRanges = <String?>[];
    final server = await _startServer((request) async {
      requests++;
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      ifRanges.add(request.headers.value(HttpHeaders.ifRangeHeader));
      if (requests == 1) {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
          ..add(payload.take(firstChunkLength).toList());
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        try {
          await request.response.close();
        } on Object {
          // The client is expected to abort this deliberately stalled request.
        }
        return;
      }

      final remaining = payload.sublist(firstChunkLength);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..contentLength = remaining.length
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $firstChunkLength-${payload.length - 1}/${payload.length}',
        )
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..headers.set(HttpHeaders.etagHeader, '"entity-v1"')
        ..add(remaining);
      await request.response.close();
    });
    addTearDown(server.close);
    var clientsCreated = 0;

    final result = await HttpAudioTransfer(
      clientFactory: () {
        clientsCreated++;
        return HttpClient();
      },
      idleTimeout: const Duration(milliseconds: 100),
      totalTimeout: const Duration(seconds: 3),
      retryDelay: Duration.zero,
      maxRetries: 1,
    ).download(uri: server.uri, destination: destination);

    expect(await destination.readAsBytes(), payload);
    expect(requests, 2);
    expect(clientsCreated, 2);
    expect(ranges, <String?>[null, 'bytes=$firstChunkLength-']);
    expect(ifRanges, <String?>[null, '"entity-v1"']);
    expect(result.attempts, 2);
    expect(result.resumed, isTrue);
    expect(await File('${destination.path}.part.if-range').exists(), isFalse);
  });

  test('retries graceful early EOFs while safely saving new bytes', () async {
    final payload = <int>[0x49, 0x44, 0x33, 4, 5, 6, 7, 8, 9, 10, 11, 12];
    final ranges = <String?>[];
    final server = await _startServer((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      final start = range == null
          ? 0
          : int.parse(range.substring(6, range.length - 1));
      final end = start + 4;
      final response = request.response
        ..statusCode = start == 0 ? HttpStatus.ok : HttpStatus.partialContent
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..headers.set(HttpHeaders.etagHeader, '"stable"')
        ..contentLength = -1;
      if (start > 0) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${payload.length - 1}/${payload.length}',
        );
      }
      response.add(payload.sublist(start, end));
      await response.close();
    });
    addTearDown(server.close);

    final result =
        await HttpAudioTransfer(
          maxRetries: 1,
          retryDelay: Duration.zero,
        ).download(
          uri: server.uri,
          destination: destination,
          expectedContentLength: payload.length,
        );
    expect(ranges, [null, 'bytes=4-', 'bytes=8-']);
    expect(result.attempts, 3);
    expect(result.resumed, isTrue);
    expect(await destination.readAsBytes(), payload);
  });

  test('does not reuse validators for a different resource URL', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3, 4, 5];
    final ranges = <String?>[];
    final server = await _startServer((request) async {
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..headers.set(HttpHeaders.etagHeader, '"reused"')
        ..contentLength = -1
        ..add(request.uri.query == 'old=1' ? [0x49, 0x44, 0x33, 9] : payload);
      await request.response.close();
    });
    addTearDown(server.close);
    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: server.uri.replace(query: 'old=1'),
        destination: destination,
        expectedContentLength: payload.length,
      ),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.incomplete,
        ),
      ),
    );
    expect(await destination.exists(), isFalse);
    expect(await HttpAudioTransfer.partialFileFor(destination).length(), 4);
    final result = await HttpAudioTransfer(maxRetries: 0).download(
      uri: server.uri.replace(query: 'new=1'),
      destination: destination,
      expectedContentLength: payload.length,
    );
    expect(ranges, [null, null]);
    expect(result.resumed, isFalse);
    expect(await destination.readAsBytes(), payload);
  });

  test('honors Retry-After without exceeding the total deadline', () async {
    var requests = 0;
    final server = await _startServer((request) async {
      requests++;
      request.response
        ..statusCode = HttpStatus.serviceUnavailable
        ..headers.set(HttpHeaders.retryAfterHeader, '60');
      await request.response.close();
    });
    addTearDown(server.close);
    await expectLater(
      HttpAudioTransfer(
        totalTimeout: const Duration(milliseconds: 500),
        retryDelay: Duration.zero,
        maxRetries: 1,
      ).download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.totalTimeout,
        ),
      ),
    );
    expect(requests, 1);
    expect(await destination.exists(), isFalse);
  });

  test('restarts when a stable URL redirects to a different entity', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3, 4, 5];
    var useNewEntity = false;
    final ranges = <String?>[];
    final server = await _startServer((request) async {
      if (request.uri.path == '/audio') {
        await request.response.redirect(
          Uri.parse(useNewEntity ? '/new-audio' : '/old-audio'),
          status: HttpStatus.temporaryRedirect,
        );
        return;
      }
      final range = request.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      final response = request.response
        ..headers.set(HttpHeaders.etagHeader, '"same-etag"')
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..contentLength = -1;
      if (request.uri.path == '/old-audio') {
        response.add([0x49, 0x44, 0x33, 9]);
      } else if (range != null) {
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 4-7/8')
          ..add(payload.sublist(4));
      } else {
        response.add(payload);
      }
      await response.close();
    });
    addTearDown(server.close);
    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: server.uri,
        destination: destination,
        expectedContentLength: payload.length,
      ),
      throwsA(isA<HttpAudioTransferException>()),
    );
    useNewEntity = true;
    final result =
        await HttpAudioTransfer(
          maxRetries: 1,
          retryDelay: Duration.zero,
        ).download(
          uri: server.uri,
          destination: destination,
          expectedContentLength: payload.length,
        );
    expect(ranges, [null, 'bytes=4-', null]);
    expect(result.resumed, isFalse);
    expect(await destination.readAsBytes(), payload);
  });

  test('persists If-Range metadata across transfer instances', () async {
    final payload = List<int>.generate(32 * 1024, (index) => index & 0xff)
      ..setRange(0, 3, <int>[0x49, 0x44, 0x33]);
    const firstChunkLength = 16 * 1024;
    var requests = 0;
    String? resumedRange;
    String? resumedIfRange;
    final server = await _startServer((request) async {
      requests++;
      if (requests == 1) {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(HttpHeaders.etagHeader, '"persisted-v1"')
          ..add(payload.take(firstChunkLength).toList());
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        try {
          await request.response.close();
        } on Object {
          // The first transfer intentionally times out with a saved partial.
        }
        return;
      }

      resumedRange = request.headers.value(HttpHeaders.rangeHeader);
      resumedIfRange = request.headers.value(HttpHeaders.ifRangeHeader);
      final remaining = payload.sublist(firstChunkLength);
      request.response
        ..statusCode = HttpStatus.partialContent
        ..contentLength = remaining.length
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $firstChunkLength-${payload.length - 1}/${payload.length}',
        )
        ..headers.set(HttpHeaders.etagHeader, '"persisted-v1"')
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(remaining);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
        idleTimeout: const Duration(milliseconds: 100),
        totalTimeout: const Duration(seconds: 2),
      ).download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.idleTimeout,
        ),
      ),
    );
    expect(
      await HttpAudioTransfer.partialFileFor(destination).length(),
      firstChunkLength,
    );

    final result = await HttpAudioTransfer(
      maxRetries: 0,
    ).download(uri: server.uri, destination: destination);

    expect(resumedRange, 'bytes=$firstChunkLength-');
    expect(resumedIfRange, '"persisted-v1"');
    expect(await destination.readAsBytes(), payload);
    expect(result.resumed, isTrue);
    expect(await File('${destination.path}.part.if-range').exists(), isFalse);
  });

  test('applies the connection timeout while waiting for headers', () async {
    final server = await _startServer((request) async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(<int>[0x49, 0x44, 0x33]);
        await request.response.close();
      } on Object {
        // The connection-phase watchdog closes the request before this point.
      }
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
        connectionTimeout: const Duration(milliseconds: 100),
        totalTimeout: const Duration(seconds: 2),
      ).download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.connectionTimeout,
        ),
      ),
    );

    expect(await destination.exists(), isFalse);
  });

  test('does not retry exceptions thrown by the progress callback', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final server = await _startServer((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);
    final callbackError = TimeoutException('consumer stopped');
    var clientsCreated = 0;

    await expectLater(
      HttpAudioTransfer(
        clientFactory: () {
          clientsCreated++;
          return HttpClient();
        },
        maxRetries: 2,
      ).download(
        uri: server.uri,
        destination: destination,
        onProgress: (_) => throw callbackError,
      ),
      throwsA(same(callbackError)),
    );

    expect(clientsCreated, 1);
  });

  test('rejects concurrent writers for the same destination', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final requestStarted = Completer<void>();
    final releaseResponse = Completer<void>();
    var requests = 0;
    final server = await _startServer((request) async {
      requests++;
      if (!requestStarted.isCompleted) {
        requestStarted.complete();
      }
      await releaseResponse.future;
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);
    final firstTransfer = HttpAudioTransfer().download(
      uri: server.uri,
      destination: destination,
    );
    await requestStarted.future;

    await expectLater(
      HttpAudioTransfer().download(uri: server.uri, destination: destination),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.destinationBusy,
        ),
      ),
    );

    releaseResponse.complete();
    await firstTransfer;
    expect(requests, 1);
    expect(await destination.readAsBytes(), payload);
  });

  test('cancellation keeps the partial file for a later call', () async {
    final firstChunk = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final secondChunk = <int>[4, 5, 6, 7, 8, 9];
    final server = await _startServer((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(firstChunk);
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        request.response.add(secondChunk);
        await request.response.close();
      } on Object {
        // Cancellation intentionally closes the connection.
      }
    });
    addTearDown(server.close);
    var cancelled = false;

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
        totalTimeout: const Duration(seconds: 3),
        cancellationPollInterval: const Duration(milliseconds: 10),
      ).download(
        uri: server.uri,
        destination: destination,
        isCancelled: () => cancelled,
        onProgress: (progress) {
          if (progress.transferredBytes >= firstChunk.length) {
            cancelled = true;
          }
        },
      ),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.cancelled,
        ),
      ),
    );

    expect(
      await HttpAudioTransfer.partialFileFor(destination).readAsBytes(),
      firstChunk,
    );
    expect(await destination.exists(), isFalse);
  });

  test('checks cancellation again before promoting a complete part', () async {
    final payload = <int>[0x49, 0x44, 0x33, 1, 2, 3];
    final server = await _startServer((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);
    var cancelled = false;

    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: server.uri,
        destination: destination,
        isCancelled: () => cancelled,
        onProgress: (progress) {
          if (progress.transferredBytes == payload.length) {
            cancelled = true;
          }
        },
      ),
      throwsA(
        isA<HttpAudioTransferException>().having(
          (error) => error.kind,
          'kind',
          HttpAudioTransferFailureKind.cancelled,
        ),
      ),
    );

    expect(
      await HttpAudioTransfer.partialFileFor(destination).readAsBytes(),
      payload,
    );
    expect(await destination.exists(), isFalse);
  });

  test(
    'an explicit cancel aborts a stalled body without periodic checks',
    () async {
      final chunk = <int>[0x49, 0x44, 0x33, 1, 2, 3];
      final release = Completer<void>();
      final written = Completer<void>();
      final events = StreamController<void>.broadcast(sync: true);
      final server = await _startServer((request) async {
        request.response
          ..bufferOutput = false
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(chunk);
        await request.response.flush();
        await release.future;
        await request.response.close();
      });
      addTearDown(() async {
        release.complete();
        await events.close();
        await server.close();
      });
      var checks = 0;
      final result =
          HttpAudioTransfer(
            maxRetries: 0,
            cancellationPollInterval: const Duration(milliseconds: 5),
          ).download(
            uri: server.uri,
            destination: destination,
            isCancelled: () {
              checks++;
              return false;
            },
            cancellationEvents: events.stream,
            onProgress: (progress) {
              if (progress.transferredBytes == chunk.length &&
                  !written.isCompleted) {
                written.complete();
              }
            },
          );
      final cancelled = expectLater(
        result,
        throwsA(
          isA<HttpAudioTransferException>().having(
            (error) => error.kind,
            'kind',
            HttpAudioTransferFailureKind.cancelled,
          ),
        ),
      );
      await written.future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final initialChecks = checks;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(checks, initialChecks);
      events.add(null);
      await cancelled.timeout(const Duration(seconds: 2));
      expect(events.hasListener, isFalse);
      expect(
        await HttpAudioTransfer.partialFileFor(destination).readAsBytes(),
        chunk,
      );
      expect(await destination.exists(), isFalse);
    },
  );

  test(
    'total timeout aborts an active stream and keeps partial bytes',
    () async {
      final initialChunk = List<int>.filled(16 * 1024, 1)
        ..setRange(0, 3, <int>[0x49, 0x44, 0x33]);
      final server = await _startServer((request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('audio', 'mpeg');
        try {
          request.response.add(initialChunk);
          await request.response.flush();
          for (var index = 0; index < 20; index++) {
            await Future<void>.delayed(const Duration(milliseconds: 30));
            request.response.add(<int>[index]);
            await request.response.flush();
          }
          await request.response.close();
        } on Object {
          // The total-time watchdog is expected to close this response early.
        }
      });
      addTearDown(server.close);

      await expectLater(
        HttpAudioTransfer(
          maxRetries: 0,
          idleTimeout: const Duration(seconds: 2),
          totalTimeout: const Duration(milliseconds: 300),
        ).download(uri: server.uri, destination: destination),
        throwsA(
          isA<HttpAudioTransferException>().having(
            (error) => error.kind,
            'kind',
            HttpAudioTransferFailureKind.totalTimeout,
          ),
        ),
      );

      final partFile = HttpAudioTransfer.partialFileFor(destination);
      expect(await partFile.exists(), isTrue);
      expect(
        await partFile.length(),
        greaterThanOrEqualTo(initialChunk.length),
      );
      expect(await destination.exists(), isFalse);
    },
  );

  test('does not wrap FileSystemException', () async {
    final blockingFile = File(
      '${temporaryDirectory.path}${Platform.pathSeparator}not-a-directory',
    );
    await blockingFile.writeAsString('blocking');
    final invalidDestination = File(
      '${blockingFile.path}${Platform.pathSeparator}track.mp3',
    );

    await expectLater(
      HttpAudioTransfer(maxRetries: 0).download(
        uri: Uri.parse('http://127.0.0.1:1/audio'),
        destination: invalidDestination,
      ),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'does not wrap FileSystemException while opening the part file',
    () async {
      final partPath = HttpAudioTransfer.partialFileFor(destination).path;
      await Directory(partPath).create();
      final payload = <int>[0x49, 0x44, 0x33, 1];
      final server = await _startServer((request) async {
        request.response
          ..statusCode = HttpStatus.ok
          ..contentLength = payload.length
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..add(payload);
        await request.response.close();
      });
      addTearDown(server.close);

      await expectLater(
        HttpAudioTransfer(
          maxRetries: 0,
        ).download(uri: server.uri, destination: destination),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('does not wrap FileSystemException from final promotion', () async {
    await Directory(destination.path).create();
    final payload = <int>[0x49, 0x44, 0x33, 1];
    final server = await _startServer((request) async {
      request.response
        ..statusCode = HttpStatus.ok
        ..contentLength = payload.length
        ..headers.contentType = ContentType('audio', 'mpeg')
        ..add(payload);
      await request.response.close();
    });
    addTearDown(server.close);

    await expectLater(
      HttpAudioTransfer(
        maxRetries: 0,
      ).download(uri: server.uri, destination: destination),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      await HttpAudioTransfer.partialFileFor(destination).exists(),
      isTrue,
    );
  });
}

class _LocalAudioServer {
  _LocalAudioServer(this._server);

  final HttpServer _server;

  Uri get uri =>
      Uri.parse('http://${_server.address.address}:${_server.port}/audio');

  Future<void> close() => _server.close(force: true);
}

Future<_LocalAudioServer> _startServer(
  FutureOr<void> Function(HttpRequest request) handler,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    await handler(request);
  });
  return _LocalAudioServer(server);
}
