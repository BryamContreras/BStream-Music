import 'package:bstream_music/core/theme/app_dialog.dart';
import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/features/music/presentation/providers/audio_source_providers.dart';
import 'package:bstream_music/features/music/presentation/providers/equalizer_providers.dart';
import 'package:bstream_music/features/music/presentation/providers/youtube_music_auth_controller.dart';
import 'package:bstream_music/features/music/presentation/widgets/settings_panel.dart';
import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_extension_resolver.dart';
import 'package:bstream_music/services/audio_sources/audio_source_policy.dart';
import 'package:bstream_music/services/live/tiktok_live_command_service.dart';
import 'package:bstream_music/services/youtube_music/auth/youtube_music_account_client.dart';
import 'package:bstream_music/services/youtube_music/auth/youtube_music_auth_models.dart';
import 'package:bstream_music/services/youtube_music/auth/youtube_music_session_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Shared widget and Android UI scenario. The link resolver and settings
/// dependencies are synthetic; this does not touch accounts or the network.
Future<void> exerciseAudioSourceEditUi(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  // IntegrationTestWidgetsFlutterBinding leaves the real platform IME
  // attached. Injecting text with tester.enterText while the Android IME is
  // active can race its editing-state messages (in particular after an
  // invalid submission hides and the next edit reopens the keyboard).
  // Use the same deterministic simulated text input as widget tests; the
  // card, switch, dialog, save and delete still use actual device widgets.
  if (!tester.testTextInput.isRegistered) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  const strings = AppStrings(AppLanguage.spanish);
  final old = AudioExtension(
    id: 'editable',
    name: 'Editable FLAC source',
    manifestUri: Uri.https('old.example', '/manifest.json'),
  );
  final replacement = AudioExtension(
    id: old.id,
    name: 'Updated FLAC source',
    manifestUri: Uri.https('new.example', '/manifest.json'),
  );
  final unrelated = AudioExtension(
    id: 'unrelated',
    name: 'Unrelated FLAC source',
    manifestUri: Uri.https('unrelated.example', '/manifest.json'),
  );
  final resolver = _TestAudioExtensionResolver(
    replacement.manifestUri.toString(),
    [replacement],
  );
  await tester.pumpWidget(_harness(extensionResolver: resolver));
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(SettingsPanel)),
  );
  final controller = container.read(settingsControllerProvider.notifier);
  await controller.addAudioExtensions([old, unrelated]);
  await controller.setWifiAudioQuality(
    AudioQualityProfile.high,
    sourcePreference: AudioSourcePreference.audioExtension(old.manifestUri),
  );
  await tester.pumpAndSettle();
  await _open(tester, 'settings-card-audio-sources');
  final toggle = find.descendant(
    of: find.byKey(ValueKey(old.manifestUri)),
    matching: find.byType(Switch),
  );
  await tester.tap(toggle);
  await tester.pumpAndSettle();
  expect(tester.widget<Switch>(toggle).value, isFalse);
  expect(find.byType(AppAlertDialog), findsNothing);

  await tester.tap(find.text(old.name));
  await tester.pumpAndSettle();
  expect(find.text(strings.editAudioSource), findsOneWidget);
  expect(tester.widget<Switch>(toggle).value, isFalse);
  final field = find.byKey(const ValueKey('audio-extension-url'));
  expect(
    tester.widget<TextField>(field).controller?.text,
    old.manifestUri.toString(),
  );
  await tester.tap(find.text(strings.cancel));
  await tester.pumpAndSettle();
  expect(find.text(old.name), findsOneWidget);
  expect(tester.widget<Switch>(toggle).value, isFalse);

  await tester.tap(find.text(old.name));
  await tester.pumpAndSettle();
  await tester.enterText(field, 'invalid link');
  await tester.pumpAndSettle();
  expect(tester.widget<TextField>(field).controller?.text, 'invalid link');
  await _open(tester, 'audio-extension-submit');
  expect(find.text(strings.audioExtensionInvalidUrl), findsOneWidget);
  expect(resolver.requests, ['invalid link']);
  expect(
    container
        .read(settingsControllerProvider)
        .requireValue
        .audioExtensions
        .first
        .manifestUri,
    old.manifestUri,
  );

  await tester.enterText(field, replacement.manifestUri.toString());
  await tester.pumpAndSettle();
  expect(
    tester.widget<TextField>(field).controller?.text,
    replacement.manifestUri.toString(),
    reason: 'The corrected URL must reach the TextField before saving',
  );
  await _open(tester, 'audio-extension-submit');
  expect(resolver.requests, [
    'invalid link',
    replacement.manifestUri.toString(),
  ], reason: 'Save must send the corrected URL to the resolver exactly once');
  expect(find.byType(AppAlertDialog), findsNothing);
  expect(find.text(old.name), findsNothing);
  expect(find.text(replacement.name), findsOneWidget);
  expect(find.text(unrelated.name), findsOneWidget);
  final state = container.read(settingsControllerProvider).requireValue;
  expect(state.audioExtensions.map((source) => source.manifestUri), [
    replacement.manifestUri,
    unrelated.manifestUri,
  ]);
  expect(state.audioExtensions.first.enabled, isFalse);
  expect(state.audioExtensions.last.enabled, isTrue);
  expect(
    state.wifiAudioSourcePreference.preferredExtensionUri,
    replacement.manifestUri,
  );
  final prefs = await SharedPreferences.getInstance();
  expect(
    prefs.getString('settings.wifiAudioSourcePreference'),
    replacement.manifestUri.toString(),
  );

  await tester.tap(find.text(replacement.name));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('audio-extension-remove')));
  await tester.pumpAndSettle();
  expect(find.text(replacement.name), findsNothing);
  expect(find.text(unrelated.name), findsOneWidget);
  expect(
    container
        .read(settingsControllerProvider)
        .requireValue
        .audioExtensions
        .single
        .manifestUri,
    unrelated.manifestUri,
  );
  expect(tester.takeException(), isNull);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, String key) async {
  await _reveal(tester, key);
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, String key) async {
  final target = find.byKey(ValueKey(key));
  await tester.scrollUntilVisible(
    target,
    220,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
}

Widget _harness({AudioExtensionResolver? extensionResolver}) => ProviderScope(
  overrides: [
    audioSourceUsesSingleProfileProvider.overrideWithValue(false),
    if (extensionResolver != null)
      audioExtensionResolverProvider.overrideWithValue(extensionResolver),
    settingsControllerProvider.overrideWith(_TestSettingsController.new),
    equalizerRuntimeProvider.overrideWith(_SupportedRuntime.new),
    equalizerAvailableProvider.overrideWithValue(true),
    appStringsProvider.overrideWithValue(const AppStrings(AppLanguage.spanish)),
    tiktokLiveControllerProvider.overrideWith(_IdleLiveController.new),
    youtubeMusicSessionStoreProvider.overrideWithValue(
      const _AnonymousSessionStore(),
    ),
    youtubeMusicAccountClientProvider.overrideWithValue(
      const UnconfiguredYouTubeMusicAccountClient(),
    ),
  ],
  child: MaterialApp(
    theme: ThemeData(platform: TargetPlatform.android),
    home: const Scaffold(body: SettingsPanel()),
  ),
);

class _TestAudioExtensionResolver extends Fake
    implements AudioExtensionResolver {
  _TestAudioExtensionResolver(this.link, this.extensions);

  final String link;
  final List<AudioExtension> extensions;
  final requests = <String>[];

  @override
  Future<List<AudioExtension>> loadSources(String url) async {
    requests.add(url);
    if (url != link) {
      throw const AudioExtensionException(AudioExtensionError.invalidUrl);
    }
    return extensions;
  }
}

class _TestSettingsController extends SettingsController {
  @override
  Future<SettingsState> build() async => const SettingsState(
    downloadDirectory: '/tmp/BStream-Music',
    language: AppLanguage.spanish,
  );
}

class _SupportedRuntime extends EqualizerRuntimeController {
  @override
  EqualizerRuntimeState build() => const EqualizerRuntimeState(supported: true);
}

class _IdleLiveController extends TikTokLiveController {
  @override
  Future<TikTokLiveState> build() async => const TikTokLiveState(
    creatorInput: '',
    status: TikTokLiveStatus.idle,
    message: 'Idle',
  );
}

class _AnonymousSessionStore implements YouTubeMusicSessionStore {
  const _AnonymousSessionStore();

  @override
  Future<void> delete() async {}

  @override
  Future<YouTubeMusicSessionCredential?> read() async => null;

  @override
  Future<void> write(YouTubeMusicSessionCredential credential) async {}
}
