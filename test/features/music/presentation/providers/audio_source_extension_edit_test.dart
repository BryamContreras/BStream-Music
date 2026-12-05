import 'dart:io';

import 'package:bstream_music/core/platform/app_platform.dart';
import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/services/audio_sources/audio_extension.dart';
import 'package:bstream_music/services/audio_sources/audio_source_policy.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

AudioExtension _source(
  String id,
  String url, {
  AudioExtensionProtocol protocol = AudioExtensionProtocol.bitChord,
  bool enabled = true,
  List<Uri> memberUris = const [],
}) => AudioExtension(
  id: id,
  name: id,
  manifestUri: Uri.parse(url),
  protocol: protocol,
  enabled: enabled,
  memberUris: memberUris,
);

AudioSourcePreference _preference(AudioExtension source) =>
    AudioSourcePreference.audioExtension(source.manifestUri);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory sandbox;

  ProviderContainer container() {
    final created = ProviderContainer(
      overrides: [
        settingsControllerProvider.overrideWith(
          () => SettingsController.forPlatform(AppPlatformType.ios),
        ),
      ],
    );
    addTearDown(created.dispose);
    return created;
  }

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('audio-source-edit-');
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'getApplicationDocumentsDirectory'
              ? sandbox.path
              : null,
        );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await sandbox.delete(recursive: true);
  });

  test(
    'editing a native source preserves toggle, group member and all saved preferences',
    () async {
      final scope = container();
      await scope.read(settingsControllerProvider.future);
      final controller = scope.read(settingsControllerProvider.notifier);
      final old = _source(
        'mono',
        'https://old.example/',
        protocol: AudioExtensionProtocol.monochrome,
        enabled: false,
      );
      final peer = _source('peer', 'https://peer.example/manifest.json');
      final group = _source(
        'wio',
        'https://catalog.example/manifest.json',
        protocol: AudioExtensionProtocol.wiochordLossless,
        memberUris: [old.manifestUri],
      );
      final newSource = _source(
        'mono',
        'https://new.example',
        protocol: AudioExtensionProtocol.monochrome,
      );
      await controller.addAudioExtensions([old, peer, group]);
      await controller.setWifiAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(old),
      );
      await controller.setMobileAudioQuality(
        AudioQualityProfile.standard,
        sourcePreference: _preference(old),
      );
      await controller.setDownloadAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(old),
      );

      await controller.replaceAudioExtension(old.manifestUri, [newSource]);
      final restored = await container().read(
        settingsControllerProvider.future,
      );
      expect(restored.audioExtensions.map((source) => source.manifestUri), [
        newSource.manifestUri,
        peer.manifestUri,
        group.manifestUri,
      ]);
      expect(restored.audioExtensions.first.enabled, isFalse);
      expect(restored.audioExtensions[1].enabled, isTrue);
      expect(restored.audioExtensions.last.memberUris, [newSource.manifestUri]);
      expect(restored.wifiAudioSourcePreference, _preference(newSource));
      expect(restored.mobileAudioSourcePreference, _preference(newSource));
      expect(restored.downloadAudioSourcePreference, _preference(newSource));
      expect(restored.mobileAudioQuality, AudioQualityProfile.standard);
    },
  );

  test(
    'editing a catalog migrates its known members and retains independent sources',
    () async {
      final scope = container();
      await scope.read(settingsControllerProvider.future);
      final controller = scope.read(settingsControllerProvider.notifier);
      final mono = _source(
        'mono',
        'https://old-mono.example',
        protocol: AudioExtensionProtocol.monochrome,
        enabled: false,
      );
      final pencari = _source(
        'pencari',
        'https://old-pencari.example/music',
        protocol: AudioExtensionProtocol.pencariMusic,
      );
      final archive = _source(
        'archive',
        'https://archive.example',
        protocol: AudioExtensionProtocol.internetArchive,
      );
      final group = _source(
        'wio',
        'https://old-catalog.example/manifest.json',
        protocol: AudioExtensionProtocol.wiochordLossless,
        enabled: false,
        memberUris: [
          mono.manifestUri,
          pencari.manifestUri,
          archive.manifestUri,
        ],
      );
      final other = _source(
        'standalone',
        'https://local.example/manifest.json',
        enabled: false,
      );
      final monoNew = _source(
        'mono',
        'https://new-mono.example',
        protocol: AudioExtensionProtocol.monochrome,
      );
      final pencariNew = _source(
        'pencari',
        'https://new-pencari.example/music',
        protocol: AudioExtensionProtocol.pencariMusic,
      );
      final groupNew = _source(
        'wio',
        'https://new-catalog.example/manifest.json',
        protocol: AudioExtensionProtocol.wiochordLossless,
        memberUris: [pencariNew.manifestUri, monoNew.manifestUri],
      );
      await controller.addAudioExtensions([
        group,
        mono,
        pencari,
        archive,
        other,
      ]);
      await controller.setWifiAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(group),
      );
      await controller.setMobileAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(mono),
      );
      await controller.setDownloadAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(archive),
      );

      await controller.replaceAudioExtension(group.manifestUri, [
        groupNew,
        pencariNew,
        monoNew,
      ]);
      final restored = await container().read(
        settingsControllerProvider.future,
      );
      expect(restored.audioExtensions.map((source) => source.manifestUri), [
        groupNew.manifestUri,
        monoNew.manifestUri,
        pencariNew.manifestUri,
        archive.manifestUri,
        other.manifestUri,
      ]);
      expect(restored.audioExtensions.map((source) => source.enabled), [
        false,
        false,
        true,
        true,
        false,
      ]);
      expect(restored.audioExtensions.first.memberUris, groupNew.memberUris);
      expect(restored.wifiAudioSourcePreference, _preference(groupNew));
      expect(restored.mobileAudioSourcePreference, _preference(monoNew));
      expect(restored.downloadAudioSourcePreference, _preference(archive));

      // Removing a composite removes only its own configured card; the
      // individual modules are still usable and independently installed.
      await controller.removeAudioExtension(groupNew.manifestUri);
      final afterRemove = await container().read(
        settingsControllerProvider.future,
      );
      expect(afterRemove.audioExtensions.map((source) => source.manifestUri), [
        monoNew.manifestUri,
        pencariNew.manifestUri,
        archive.manifestUri,
        other.manifestUri,
      ]);
    },
  );

  test(
    'editing to an already installed URL keeps that source unique and enabled',
    () async {
      final scope = container();
      await scope.read(settingsControllerProvider.future);
      final controller = scope.read(settingsControllerProvider.notifier);
      final old = _source(
        'editable',
        'https://old.example/manifest.json',
        enabled: false,
      );
      final installed = _source(
        'installed',
        'https://installed.example/manifest.json',
      );
      await controller.addAudioExtensions([old, installed]);
      await controller.setWifiAudioQuality(
        AudioQualityProfile.high,
        sourcePreference: _preference(old),
      );
      await controller.replaceAudioExtension(old.manifestUri, [installed]);
      final restored = await container().read(
        settingsControllerProvider.future,
      );
      expect(
        restored.audioExtensions.single.manifestUri,
        installed.manifestUri,
      );
      expect(restored.audioExtensions.single.enabled, isTrue);
      expect(restored.wifiAudioSourcePreference, _preference(installed));
    },
  );

  test(
    'ambiguous edit and a stale dialog cannot replace or reinstall sources',
    () async {
      final scope = container();
      await scope.read(settingsControllerProvider.future);
      final controller = scope.read(settingsControllerProvider.notifier);
      final old = _source('editable', 'https://old.example/manifest.json');
      final first = _source(
        'mono',
        'https://mono.example',
        protocol: AudioExtensionProtocol.monochrome,
      );
      final second = _source(
        'archive',
        'https://archive.example',
        protocol: AudioExtensionProtocol.internetArchive,
      );
      await controller.addAudioExtension(old);
      await expectLater(
        controller.replaceAudioExtension(old.manifestUri, [first, second]),
        throwsArgumentError,
      );
      expect(
        scope
            .read(settingsControllerProvider)
            .requireValue
            .audioExtensions
            .single
            .manifestUri,
        old.manifestUri,
      );
      await controller.removeAudioExtension(old.manifestUri);
      await controller.replaceAudioExtension(old.manifestUri, [first]);
      expect(
        scope.read(settingsControllerProvider).requireValue.audioExtensions,
        isEmpty,
      );
    },
  );
}
