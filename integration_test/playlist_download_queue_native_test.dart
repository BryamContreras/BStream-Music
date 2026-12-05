import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/playlist_download_queue_stress_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const enabled = bool.fromEnvironment('BSTREAM_TEST_QUEUE_STRESS');
  testWidgets(
    'Android playlist queue remains bounded for 512 tracks and cancels cleanly',
    (tester) async {
      final report = await exercisePlaylistDownloadQueueStress();
      // Machine-readable debug report for local emulator comparisons.
      // ignore: avoid_print
      print('PLAYLIST_QUEUE_STRESS_OK: ${jsonEncode(report)}');
    },
    skip: !Platform.isAndroid || !enabled,
  );
}
