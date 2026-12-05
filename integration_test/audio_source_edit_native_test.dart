import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/audio_source_edit_ui_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('BSTREAM_TEST_AUDIO_SOURCE_EDIT');
  testWidgets(
    'Android can edit or remove installed audio sources without toggling the card',
    (tester) async {
      await exerciseAudioSourceEditUi(tester);
      // ignore: avoid_print
      print('AUDIO_SOURCE_EDIT_ANDROID_OK');
    },
    skip: !Platform.isAndroid || !enabled,
  );
}
