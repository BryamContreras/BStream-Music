import 'package:bstream_music/core/theme/app_theme.dart';
import 'package:bstream_music/features/music/domain/entities/catalog_playlist.dart';
import 'package:bstream_music/features/music/domain/entities/local_track.dart';
import 'package:bstream_music/features/music/domain/entities/playlist.dart';
import 'package:bstream_music/features/music/domain/entities/track_info.dart';
import 'package:bstream_music/features/music/presentation/providers/music_providers.dart';
import 'package:bstream_music/features/music/presentation/widgets/library_panel.dart';
import 'package:bstream_music/features/music/presentation/widgets/source_image.dart';
import 'package:bstream_music/services/live/tiktok_live_command_service.dart';
import 'package:bstream_music/services/player/player_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'downloaded rows prefer sharp catalog art with offline fallback',
    (tester) async {
      final track = LocalTrack(
        id: 'sharp-library-artwork',
        title: 'Bonsai',
        artist: 'BStream Artist',
        filePath: r'C:\Music\bonsai.m4a',
        thumbnailPath: r'C:\Music\soft-bonsai.jpg',
        thumbnailUrl: 'https://i.ytimg.com/vi/bonsai00001/hqdefault.jpg',
        catalogThumbnailUrl:
            'https://lh3.googleusercontent.com/bonsai=w120-h120-l90-rj',
        addedAt: DateTime.utc(2026),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryTracksProvider.overrideWith((ref) async => [track]),
            playlistsControllerProvider.overrideWith(
              _EmptyPlaylistsController.new,
            ),
            catalogPlaylistsProvider.overrideWith(
              (ref) async => const <CatalogPlaylist>[],
            ),
            tiktokLiveControllerProvider.overrideWith(
              _IdleTikTokLiveController.new,
            ),
            playerControllerProvider.overrideWith(_IdlePlayerController.new),
          ],
          child: MaterialApp(
            theme: ThemeData(
              extensions: const [
                AppSurfaceTheme(
                  backgroundMode: SurfaceBackgroundMode.liquidGlass,
                ),
              ],
            ),
            home: Scaffold(body: LibraryPanel(onOpenPlayer: () {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('library-statistics-button')),
        findsNothing,
      );
      final downloadsEntry = find.byKey(
        const ValueKey('library-downloads-entry'),
      );
      final overviewSurface = tester.widget<AnimatedContainer>(
        find
            .descendant(
              of: downloadsEntry,
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      expect((overviewSurface.decoration! as ShapeDecoration).color?.a, 0.68);
      await tester.tap(find.byKey(const ValueKey('library-downloads-entry')));
      await tester.pumpAndSettle();

      final artworkSurface = find.byKey(
        const ValueKey('library-track-artwork-sharp-library-artwork'),
      );
      final trackSurface = tester.widget<AnimatedContainer>(
        find
            .ancestor(
              of: artworkSurface,
              matching: find.byType(AnimatedContainer),
            )
            .first,
      );
      expect((trackSurface.decoration! as BoxDecoration).color?.a, 0.68);
      final image = tester.widget<ProportionalArtwork>(
        find.descendant(
          of: artworkSurface,
          matching: find.byType(ProportionalArtwork),
        ),
      );
      expect(
        image.source,
        'https://lh3.googleusercontent.com/bonsai=w1280-h1280-l90-rj',
      );
      expect(image.fallbackSource, track.thumbnailPath);
    },
  );

  for (final layout in <String, Size>{
    'narrow Android': const Size(320, 568),
    'wide desktop': const Size(1100, 700),
  }.entries) {
    testWidgets(
      'Library overview artwork matches detail rows on ${layout.key}',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = layout.value;
        tester.platformDispatcher.textScaleFactorTestValue = 1.35;
        addTearDown(() {
          tester.view
            ..resetPhysicalSize()
            ..resetDevicePixelRatio();
          tester.platformDispatcher.clearTextScaleFactorTestValue();
        });

        final track = LocalTrack(
          id: 'artwork-track',
          title: 'A deliberately long downloaded song title',
          artist: 'BStream Music',
          filePath: r'C:\Music\artwork-track.mp3',
          thumbnailPath: r'C:\Music\missing-artwork.jpg',
          addedAt: DateTime(2026),
        );
        final catalogPlaylist = _artworkCatalogPlaylist(track);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              libraryTracksProvider.overrideWith((ref) async => [track]),
              playlistsControllerProvider.overrideWith(
                _ArtworkPlaylistsController.new,
              ),
              catalogPlaylistsProvider.overrideWith(
                (ref) async => const <CatalogPlaylist>[],
              ),
              catalogPlaylistProvider.overrideWith((ref, playlistId) async {
                return playlistId == catalogPlaylist.playlist.id
                    ? catalogPlaylist
                    : null;
              }),
              tiktokLiveControllerProvider.overrideWith(
                _IdleTikTokLiveController.new,
              ),
              playerControllerProvider.overrideWith(_IdlePlayerController.new),
            ],
            child: MaterialApp(
              theme: ThemeData(
                platform: layout.key.contains('Android')
                    ? TargetPlatform.android
                    : TargetPlatform.windows,
              ),
              home: Scaffold(body: LibraryPanel(onOpenPlayer: () {})),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final playlistEntry = find.byKey(
          const ValueKey('library-playlist-artwork-size'),
        );
        await tester.scrollUntilVisible(
          playlistEntry,
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        final overviewArtwork = find.byKey(
          const ValueKey('library-playlist-artwork-artwork-size'),
        );
        final overviewArtworkSize = tester.getSize(overviewArtwork);
        expect(overviewArtworkSize.width, 56);
        if (layout.key.contains('Android')) {
          expect(overviewArtworkSize.height, 56);
        }
        final overviewEntryHeight = tester.getSize(playlistEntry).height;
        expect(overviewEntryHeight, lessThanOrEqualTo(72));
        expect(
          tester.getRect(overviewArtwork).left -
              tester.getRect(playlistEntry).left,
          closeTo(12, 1),
        );

        await tester.tap(playlistEntry);
        await tester.pumpAndSettle();

        final detailArtwork = find.byKey(
          const ValueKey('library-track-artwork-artwork-track'),
        );
        expect(detailArtwork, findsOneWidget);
        expect(tester.getSize(detailArtwork), overviewArtworkSize);
        final detailTile = find
            .ancestor(of: detailArtwork, matching: find.byType(ListTile))
            .first;
        final detailEntryHeight = tester.getSize(detailTile).height;
        expect(detailEntryHeight, lessThanOrEqualTo(72));
        expect(
          (detailEntryHeight - overviewEntryHeight).abs(),
          lessThanOrEqualTo(4),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('Android library exposes the TikTok LIVE queue entry', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view
        ..resetPhysicalSize()
        ..resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryTracksProvider.overrideWith(
            (ref) async => const <LocalTrack>[],
          ),
          playlistsControllerProvider.overrideWith(
            _EmptyPlaylistsController.new,
          ),
          catalogPlaylistsProvider.overrideWith(
            (ref) async => const <CatalogPlaylist>[],
          ),
          tiktokLiveControllerProvider.overrideWith(
            _IdleTikTokLiveController.new,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(body: LibraryPanel(onOpenPlayer: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('library-live-entry')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.sensors_rounded), findsOneWidget);
    expect(find.text('LIVE'), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('unrelated LIVE updates stay out of the Library tree', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(430, 800);
    final liveController = _IdleTikTokLiveController();
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view
        ..resetPhysicalSize()
        ..resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _libraryHarness(liveControllerBuilder: () => liveController),
    );
    await tester.pumpAndSettle();

    final downloadsEntry = find.byKey(
      const ValueKey('library-downloads-entry'),
    );
    final liveEntry = find.byKey(const ValueKey('library-live-entry'));
    final downloadsBefore = tester.widget<Widget>(downloadsEntry);
    final liveBefore = tester.widget<Widget>(liveEntry);

    liveController.publishMessage('A chat command changed the status text.');
    await tester.pump();

    expect(tester.widget<Widget>(downloadsEntry), same(downloadsBefore));
    expect(
      tester.widget<Widget>(liveEntry),
      same(liveBefore),
      reason: 'the queue card only depends on the queue itself',
    );
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('${platform.name} LIVE rows can play and remove a request', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = platform == TargetPlatform.android
            ? const Size(320, 568)
            : const Size(1100, 700);
      tester.platformDispatcher.textScaleFactorTestValue =
          platform == TargetPlatform.android ? 3 : 1.35;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view
          ..resetPhysicalSize()
          ..resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      final liveController = _RemoteQueueTikTokLiveController();
      var openedPlayer = false;
      const strings = AppStrings(AppLanguage.spanish);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            libraryTracksProvider.overrideWith(
              (ref) async => const <LocalTrack>[],
            ),
            playlistsControllerProvider.overrideWith(
              _EmptyPlaylistsController.new,
            ),
            catalogPlaylistsProvider.overrideWith(
              (ref) async => const <CatalogPlaylist>[],
            ),
            tiktokLiveControllerProvider.overrideWith(() => liveController),
            playerControllerProvider.overrideWith(_IdlePlayerController.new),
            appStringsProvider.overrideWithValue(strings),
          ],
          child: MaterialApp(
            theme: ThemeData(
              extensions: const [
                AppSurfaceTheme(
                  backgroundMode: SurfaceBackgroundMode.liquidGlass,
                ),
              ],
            ),
            home: Scaffold(
              body: LibraryPanel(onOpenPlayer: () => openedPlayer = true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final liveEntry = find.byKey(const ValueKey('library-live-entry'));
      await tester.scrollUntilVisible(
        liveEntry,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(liveEntry);
      await tester.pumpAndSettle();

      expect(find.text('Remote song'), findsOneWidget);
      expect(find.text(strings.readyForRemotePlayback), findsOneWidget);
      expect(
        tester
            .widget<Material>(
              find.byKey(const ValueKey('library-live-track-remote-item')),
            )
            .color!
            .a,
        0.68,
      );
      final playButton = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      );
      expect(playButton.onPressed, isNotNull);
      final playTarget = tester.getRect(
        find.widgetWithIcon(IconButton, Icons.play_arrow_rounded),
      );
      expect(playTarget.width, greaterThanOrEqualTo(48));
      expect(playTarget.height, greaterThanOrEqualTo(48));

      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();

      expect(openedPlayer, isTrue);
      expect(liveController.playedItemId, 'remote-item');

      openedPlayer = false;
      final removeButton = find.byKey(
        const ValueKey('library-live-remove-remote-item'),
      );
      expect(
        tester.widget<IconButton>(removeButton).tooltip,
        strings.removeFromQueue,
      );
      await tester.tap(removeButton);
      await tester.pumpAndSettle();
      expect(liveController.removedItemId, 'remote-item');
      expect(
        find.byKey(const ValueKey('library-live-track-remote-item')),
        findsNothing,
      );
      expect(find.text(strings.liveQueueEmpty), findsOneWidget);
      expect(openedPlayer, isFalse);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets(
    'Library uses directional push and pop and respects reduced motion',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(430, 800);
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        tester.view
          ..resetPhysicalSize()
          ..resetDevicePixelRatio();
      });

      await tester.pumpWidget(_libraryHarness());
      await tester.pumpAndSettle();
      final switcher = find.byKey(const ValueKey('library-route-switcher'));
      expect(
        tester.widget<AnimatedSwitcher>(switcher).duration,
        const Duration(milliseconds: 260),
      );
      expect(
        tester.widget(find.byKey(const ValueKey('root'))),
        isA<RepaintBoundary>(),
      );

      final liveEntry = find.byKey(const ValueKey('library-live-entry'));
      await tester.scrollUntilVisible(
        liveEntry,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(liveEntry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      SlideTransition routeTransition(String key) =>
          tester.widget<SlideTransition>(
            find
                .ancestor(
                  of: find.descendant(
                    of: switcher,
                    matching: find.byKey(ValueKey(key)),
                  ),
                  matching: find.byType(SlideTransition),
                )
                .first,
          );

      expect(routeTransition('root').position.value.dx, lessThan(0));
      expect(routeTransition('live').position.value.dx, greaterThan(0));
      expect(
        tester.widget(find.byKey(const ValueKey('live'))),
        isA<RepaintBoundary>(),
      );
      expect(find.byKey(const ValueKey('library-tab-title')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('library-detail-header')),
        findsOneWidget,
      );

      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(routeTransition('root').position.value.dx, lessThan(0));
      expect(routeTransition('live').position.value.dx, greaterThan(0));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('library-tab-title')), findsOneWidget);
      expect(find.byKey(const ValueKey('library-detail-header')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(_libraryHarness(disableAnimations: true));
      await tester.pumpAndSettle();
      final reducedSwitcher = find.byKey(
        const ValueKey('library-route-switcher'),
      );
      expect(
        tester.widget<AnimatedSwitcher>(reducedSwitcher).duration,
        Duration.zero,
      );
      final reducedLiveEntry = find.byKey(const ValueKey('library-live-entry'));
      await tester.scrollUntilVisible(
        reducedLiveEntry,
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(reducedLiveEntry);
      await tester.pump();

      expect(find.byKey(const ValueKey('root')), findsNothing);
      expect(find.byKey(const ValueKey('live')), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}

Widget _libraryHarness({
  bool disableAnimations = false,
  TikTokLiveController Function()? liveControllerBuilder,
}) {
  return ProviderScope(
    overrides: [
      libraryTracksProvider.overrideWith((ref) async => const <LocalTrack>[]),
      playlistsControllerProvider.overrideWith(_EmptyPlaylistsController.new),
      catalogPlaylistsProvider.overrideWith(
        (ref) async => const <CatalogPlaylist>[],
      ),
      tiktokLiveControllerProvider.overrideWith(
        liveControllerBuilder ?? _IdleTikTokLiveController.new,
      ),
      appStringsProvider.overrideWithValue(
        const AppStrings(AppLanguage.spanish),
      ),
    ],
    child: MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      builder: disableAnimations
          ? (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            )
          : null,
      home: Scaffold(body: LibraryPanel(onOpenPlayer: () {})),
    ),
  );
}

class _EmptyPlaylistsController extends PlaylistsController {
  @override
  Future<List<Playlist>> build() async => const <Playlist>[];
}

class _ArtworkPlaylistsController extends PlaylistsController {
  @override
  Future<List<Playlist>> build() async => [
    Playlist(
      id: 'artwork-size',
      name: 'A deliberately long playlist name for responsive layout',
      trackIds: const ['artwork-track'],
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];
}

CatalogPlaylist _artworkCatalogPlaylist(LocalTrack track) {
  final timestamp = DateTime(2026);
  final playlist = Playlist(
    id: 'artwork-size',
    name: 'A deliberately long playlist name for responsive layout',
    trackIds: <String>[track.id],
    createdAt: timestamp,
    updatedAt: timestamp,
  );
  return CatalogPlaylist(playlist: playlist, entries: const []);
}

class _IdleTikTokLiveController extends TikTokLiveController {
  @override
  Future<TikTokLiveState> build() async => const TikTokLiveState(
    creatorInput: '',
    status: TikTokLiveStatus.idle,
    message: 'Listo para conectar.',
  );

  void publishMessage(String message) {
    state = AsyncData(state.requireValue.copyWith(message: message));
  }
}

class _RemoteQueueTikTokLiveController extends TikTokLiveController {
  String? playedItemId;
  String? removedItemId;

  @override
  Future<TikTokLiveState> build() async => TikTokLiveState(
    creatorInput: 'creator',
    status: TikTokLiveStatus.connected,
    message: 'Conectado.',
    saveRequestsToLibrary: false,
    liveQueue: [
      LiveQueueItem(
        id: 'remote-item',
        requestedBy: 'viewer',
        query: 'Remote song',
        commandText: '!play Remote song',
        requestedAt: DateTime(2026),
        status: LiveQueueItemStatus.ready,
        remoteTrack: const TrackInfo(
          id: 'youtube-id',
          title: 'Remote song',
          artist: 'Remote artist',
          url: 'https://www.youtube.com/watch?v=youtube-id',
        ),
        saveToLibrary: false,
      ),
    ],
  );

  @override
  Future<void> playLiveQueueItem(String itemId) async {
    playedItemId = itemId;
  }

  @override
  Future<void> removeLiveQueueItem(String itemId) async {
    removedItemId = itemId;
    state = AsyncData(
      state.requireValue.copyWith(
        liveQueue: [
          for (final item in state.requireValue.liveQueue)
            if (item.id != itemId) item,
        ],
      ),
    );
  }
}

class _IdlePlayerController extends PlayerController {
  @override
  Future<PlayerSnapshot> build() async =>
      const PlayerSnapshot(status: PlayerStatus.idle);
}
