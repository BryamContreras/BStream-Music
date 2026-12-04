import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

import '../../../../core/constants/app_constants.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_ui.dart';
import '../../../../core/widgets/app_shared_widgets.dart';
import '../../../../core/widgets/horizontal_shelf_scroll_behavior.dart';
import '../../../../core/widgets/marquee_text.dart';
import '../../../../core/widgets/liquid_glass_surface.dart';
import '../../../../core/utils/image_source.dart';
import '../../../../core/platform/app_platform.dart';
import '../../../../platform_channels/android_app_activation_channel.dart';
import '../../../../platform_channels/android_external_audio_channel.dart';
import '../../../../services/recommendations/recommendation_feed_models.dart';
import '../../../../services/sharing/bstream_track_link.dart';
import '../../../../services/sharing/incoming_csv_file_service.dart';
import '../../../../services/sharing/youtube_music_link.dart';
import '../../../../services/youtube_music/innertube_search_service.dart';
import '../../data/datasources/remote_music_datasource.dart';
import '../../domain/entities/local_track.dart';
import '../../domain/entities/track_info.dart';
import '../../domain/usecases/get_track_info.dart';
import '../providers/music_providers.dart';
import '../providers/local_track_index_provider.dart';
import '../providers/track_selection_controller.dart';
import '../providers/youtube_music_auth_controller.dart';
import '../providers/player/related_radio_queue_extender.dart';
import '../widgets/app_update_dialog.dart';
import '../widgets/bstream_logo.dart';
import '../widgets/favorite_star_badge.dart';
import '../widgets/home_loading_content.dart';
import '../widgets/library_panel.dart';
import '../widgets/library_csv_import_dialog.dart';
import '../widgets/local_music_panel.dart';
import '../widgets/lyrics_page_route.dart';
import '../widgets/mini_player.dart';
import '../widgets/playback_gradient_background.dart';
import '../widgets/playback_page_transition.dart';
import '../widgets/player_panel.dart';
import '../widgets/playlist_actions.dart';
import '../widgets/scrolled_under_tab_frame.dart';
import '../widgets/settings_panel.dart';
import '../widgets/source_image.dart';
import '../widgets/surface_detail_app_bar.dart';
import '../widgets/youtube_music_account_button.dart';
import 'artist_profile_page.dart';
import 'remote_collection_detail_page.dart';
import 'search_view.dart';

part 'home/home_shell_transitions.dart';
part 'home/home_navigation_chrome.dart';
part 'home/home_persistent_views.dart';
part 'home/home_feed_sections.dart';
part 'home/home_media_cards.dart';

double _shellSystemBottomInset(BuildContext context) {
  // Chrome exits behind the keyboard. Retain its system inset so reopening
  // cannot animate the navigation padding after the short keyboard fade ends.
  return math.max(
    MediaQuery.viewPaddingOf(context).bottom,
    MediaQuery.paddingOf(context).bottom,
  );
}

/// The shell supplies a fallback status-bar style for browsing pages without
/// an AppBar. A player foreground uses the same region so its transparent bar
/// wins over any browsing AppBar retained beneath its entrance animation.
class _MobilePlaybackSystemBars extends StatelessWidget {
  const _MobilePlaybackSystemBars({
    required this.playerVisible,
    required this.child,
    this.regionKey,
  });

  final bool playerVisible;
  final Widget child;
  final Key? regionKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!AppPlatform.isMobileTargetPlatform(theme.platform)) return child;
    final lightIcons = playerVisible || theme.brightness == Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      key: regionKey,
      value: SystemUiOverlayStyle(
        statusBarColor: playerVisible
            ? Colors.transparent
            : theme.scaffoldBackgroundColor,
        statusBarIconBrightness: lightIcons
            ? Brightness.light
            : Brightness.dark,
        statusBarBrightness: lightIcons ? Brightness.dark : Brightness.light,
        systemStatusBarContrastEnforced: !playerVisible,
      ),
      child: child,
    );
  }
}

bool _supportsNavigationHover(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };

enum HomeInitialDestination { home, player }

final androidExternalAudioRequestsProvider =
    Provider<Stream<ExternalAudioRequest>?>((ref) {
      if (!AppPlatform.isAndroid) {
        return null;
      }
      return androidExternalAudioChannel.requests;
    });

final androidAppActivationsProvider =
    Provider<Stream<AndroidAppActivationEvent>?>((ref) {
      if (!AppPlatform.isAndroid) {
        return null;
      }
      return androidAppActivationChannel.activations;
    });

class HomePage extends ConsumerStatefulWidget {
  const HomePage({
    super.key,
    this.initialDestination = HomeInitialDestination.home,
    this.checkForUpdatesOnStartup = false,
  });

  final HomeInitialDestination initialDestination;
  final bool checkForUpdatesOnStartup;

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
  static const _liquidGlassKeyboardSettleDelay = Duration(milliseconds: 50);
  bool _appForeground = true;
  bool _activityUpdateScheduled = false;
  bool _rootRouteVisible = true;
  static const _maxViewHistory = 2;
  static const _shellTransitionDuration = Duration(milliseconds: 320);
  static const _playerTransitionDuration = Duration(milliseconds: 320);
  static const _playerReverseTransitionDuration = Duration(milliseconds: 320);
  static const _bottomNavigationHideTravel = 24.0;
  static const _bottomNavigationShowTravel = 12.0;

  late int _selectedIndex;
  int _profileTabRequestId = 0;
  final List<int> _viewHistory = [];
  final LibraryNavigationController _libraryNavigationController =
      LibraryNavigationController();
  final LocalMusicNavigationController _localMusicNavigationController =
      LocalMusicNavigationController();
  final SettingsNavigationController _settingsNavigationController =
      SettingsNavigationController();
  final FocusNode _desktopPlaybackShortcutFocus = FocusNode(
    debugLabel: 'Desktop playback shortcut',
  );
  // The floating Liquid Glass sheets never overlap once laid out. Sharing
  // their backdrop input lets the engine blur the moving tab only once while
  // every sheet keeps its own wash, refraction rim and painted optics.
  final BackdropKey _liquidGlassChromeBackdropKey = BackdropKey();
  // The mini player crosses the navigation chrome while expanding/collapsing.
  // Keep it out of the sibling group during that transient overlap.
  final BackdropKey _liquidGlassMiniPlayerBackdropKey = BackdropKey();
  final ValueNotifier<bool> _liquidGlassChromeMoving = ValueNotifier(false);
  final GlassScrollMotionNotifier _liquidGlassBrowsingMotion =
      GlassScrollMotionNotifier();
  bool _liquidGlassGeometryMoving = false;
  Timer? _liquidGlassChromeSettleTimer;
  Timer? _playerTransitionSettleTimer;
  bool _playerTransitionActive = false;
  int _rootBackCount = 0;
  DateTime? _lastRootBackAt;
  StreamSubscription<ExternalAudioRequest>? _externalAudioSubscription;
  StreamSubscription<AndroidAppActivationEvent>? _appActivationSubscription;
  ProviderSubscription<AsyncValue<BStreamTrackLink>>?
  _incomingTrackLinkSubscription;
  ProviderSubscription<AsyncValue<YouTubeMusicLink>>?
  _incomingYouTubeMusicLinkSubscription;
  ProviderSubscription<AsyncValue<IncomingCsvFile>>?
  _incomingCsvFileSubscription;
  Future<void> _externalAudioWork = Future<void>.value();
  Future<void> _incomingTrackLinkWork = Future<void>.value();
  Future<void> _incomingYouTubeMusicLinkWork = Future<void>.value();
  Future<void> _incomingCsvFileWork = Future<void>.value();
  final Map<String, String> _pendingIncomingCsvSources = {};
  final Set<String> _startedExternalAudioRequests = <String>{};
  final Set<String> _reportedIncompleteExternalFolders = <String>{};
  int _latestAppEntryGeneration = 0;
  LocalHistoryEntry? _playerHistoryEntry;
  bool _playerHistoryRegistrationScheduled = false;
  bool _ignorePlayerHistoryRemoval = false;
  bool _bottomNavigationRevealed = true;
  double _bottomNavigationScrollTravel = 0;
  int _bottomNavigationScrollDirection = 0;
  bool _bottomNavigationUserScrollActive = false;
  bool _bottomNavigationIgnoringOverscroll = false;
  FlutterView? _view;
  bool _keyboardVisible = false;
  double? _lastKeyboardInsetBottom;
  final ValueNotifier<bool> _keyboardGlassEffectsEnabled = ValueNotifier(true);
  Timer? _keyboardGlassSettleTimer;
  _PersistentCurrentViews? _retainedCurrentViews;

  Widget _retainCurrentViews(_PersistentCurrentViews next) {
    final previous = _retainedCurrentViews;
    if (previous != null && previous.configuration == next.configuration) {
      return previous;
    }
    return _retainedCurrentViews = next;
  }

  @override
  void initState() {
    super.initState();
    _liquidGlassBrowsingMotion.addListener(_updateLiquidGlassBackdropMotion);
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _appForeground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _selectedIndex = switch (widget.initialDestination) {
      HomeInitialDestination.home => _homeIndex,
      HomeInitialDestination.player => _playerIndex,
    };
    unawaited(
      Future.wait([
        ref.read(downloaderWarmupProvider.future),
        ref.read(settingsControllerProvider.future),
      ]).catchError((_) => <Object?>[]),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _ensurePlayerHistoryEntry();
        unawaited(_reconcileLocalLibrary());
        if (widget.checkForUpdatesOnStartup) {
          unawaited(_checkForAppUpdateAtStartup());
        }
      }
    });
    _externalAudioSubscription = ref
        .read(androidExternalAudioRequestsProvider)
        ?.listen(
          _queueExternalAudioRequest,
          onError: (Object error, StackTrace stackTrace) {
            debugPrint('External audio channel failed: $error');
            debugPrintStack(stackTrace: stackTrace);
          },
        );
    _appActivationSubscription = ref
        .read(androidAppActivationsProvider)
        ?.listen(
          _handleAndroidAppActivation,
          onError: (Object error, StackTrace stackTrace) {
            debugPrint('Android app activation channel failed: $error');
            debugPrintStack(stackTrace: stackTrace);
          },
        );
    _incomingTrackLinkSubscription = ref
        .listenManual<AsyncValue<BStreamTrackLink>>(
          incomingTrackLinkProvider,
          (_, next) => next.whenData(_queueIncomingTrackLink),
          fireImmediately: true,
        );
    _incomingYouTubeMusicLinkSubscription = ref
        .listenManual<AsyncValue<YouTubeMusicLink>>(
          incomingYouTubeMusicLinkProvider,
          (_, next) => next.whenData(_queueIncomingYouTubeMusicLink),
          fireImmediately: true,
        );
    _incomingCsvFileSubscription = ref
        .listenManual<AsyncValue<IncomingCsvFile>>(incomingCsvFileProvider, (
          _,
          next,
        ) {
          if (next is AsyncData<IncomingCsvFile>) {
            _queueIncomingCsvFile(next.value);
          } else if (next is AsyncError<IncomingCsvFile>) {
            _showIncomingCsvError(next.error);
          }
        }, fireImmediately: true);
  }

  void _queueIncomingCsvFile(IncomingCsvFile file) {
    final service = ref.read(incomingCsvFileServiceProvider);
    final pendingPath = _pendingIncomingCsvSources[file.source];
    if (pendingPath != null) {
      if (pendingPath != file.path) {
        unawaited(
          service.release(file).catchError((Object error) {
            debugPrint('Could not release duplicate CSV: $error');
          }),
        );
      }
      return;
    }
    _pendingIncomingCsvSources[file.source] = file.path;
    _incomingCsvFileWork = _incomingCsvFileWork.then((_) async {
      try {
        // Cold-start activations can arrive before the shell's first build.
        if (!mounted) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        await showLibraryCsvImportFlow(
          context: context,
          ref: ref,
          path: file.path,
          fileName: file.name,
        );
      } catch (error) {
        _showIncomingCsvError(error);
      } finally {
        _pendingIncomingCsvSources.remove(file.source);
        try {
          await service.release(file);
        } catch (error) {
          debugPrint('Could not release imported CSV copy: $error');
        }
      }
    });
  }

  void _showIncomingCsvError(Object error) {
    debugPrint('Could not open incoming CSV: $error');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final strings = ref.read(appStringsProvider);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              '${strings.csvImportFailed} ${readableCsvError(error)}',
            ),
          ),
        );
    });
  }

  void _queueIncomingTrackLink(BStreamTrackLink link) {
    _incomingTrackLinkWork = _incomingTrackLinkWork
        .then((_) => _handleIncomingTrackLink(link))
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('Could not open shared BStream track: $error');
          debugPrintStack(stackTrace: stackTrace);
        });
  }

  Future<void> _handleIncomingTrackLink(BStreamTrackLink link) async {
    if (!mounted) {
      return;
    }
    _openPlayerFromExternalEntry();

    final watchUrl = link.youtubeUri.toString();
    final strings = ref.read(appStringsProvider);
    final fallbackTrack = TrackInfo(
      id: link.videoId,
      title: strings.sharedSong,
      artist: 'YouTube',
      url: watchUrl,
      thumbnailUrl: youtubeThumbnailSourceForVideoId(link.videoId),
    );
    final search = ref.read(youtubeMusicSearchProvider);
    final getTrackInfo = ref.read(getTrackInfoProvider);

    if (!mounted) {
      return;
    }
    await ref.read(playerControllerProvider.future);
    if (!mounted) {
      return;
    }
    final controller = ref.read(playerControllerProvider.notifier);
    final playback = controller.playRemote(
      fallbackTrack,
      queueSourceId: 'shared-link:${link.videoId}',
    );
    unawaited(
      _enrichIncomingTrackMetadata(
        link: link,
        watchUrl: watchUrl,
        search: search,
        getTrackInfo: getTrackInfo,
        playback: playback,
      ),
    );
    await playback;
  }

  Future<void> _enrichIncomingTrackMetadata({
    required BStreamTrackLink link,
    required String watchUrl,
    required YouTubeMusicSearch search,
    required GetTrackInfo getTrackInfo,
    required Future<void> playback,
  }) async {
    TrackInfo? resolved;
    if (search case final YouTubeMusicTrackLookup lookup) {
      try {
        final song = await lookup.getSong(link.videoId);
        if (song != null) {
          resolved = trackInfoFromInnerTubeSong(song);
        }
      } catch (error) {
        debugPrint('Shared track InnerTube player lookup failed: $error');
      }
    }

    if (resolved == null && search is YouTubeMusicRelated) {
      try {
        final page = await (search as YouTubeMusicRelated).getNext(
          link.videoId,
          limit: 8,
        );
        for (final song in page.songs) {
          if (song.videoId == link.videoId) {
            resolved = trackInfoFromInnerTubeSong(song);
            break;
          }
        }
      } catch (error) {
        debugPrint('Shared track InnerTube watch-next lookup failed: $error');
      }
    }

    // The playback lookup can fill the same canonical fields when watch-next
    // omits them. Run it only after the audio load settles so metadata work
    // does not compete with active InnerTube stream resolution.
    if (resolved == null) {
      try {
        await playback;
      } catch (_) {
        // Metadata remains useful even when playback itself failed.
      }
      if (!mounted) {
        return;
      }
      final controller = ref.read(playerControllerProvider.notifier);
      if (controller.currentRemoteTrackFor(watchUrl) == null) {
        return;
      }
      try {
        resolved = await getTrackInfo(
          watchUrl,
        ).timeout(const Duration(seconds: 20));
      } catch (error) {
        debugPrint('Shared track extractor metadata lookup failed: $error');
      }
    }

    if (!mounted || resolved == null) {
      return;
    }
    ref
        .read(playerControllerProvider.notifier)
        .enrichCurrentRemoteTrackMetadata(
          resolved.copyWith(id: link.videoId, url: watchUrl),
        );
  }

  void _queueIncomingYouTubeMusicLink(YouTubeMusicLink link) {
    _incomingYouTubeMusicLinkWork = _incomingYouTubeMusicLinkWork
        .then((_) => _handleIncomingYouTubeMusicLink(link))
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('Could not open YouTube Music link: $error');
          debugPrintStack(stackTrace: stackTrace);
        });
  }

  Future<void> _handleIncomingYouTubeMusicLink(YouTubeMusicLink link) async {
    if (!mounted) return;
    if (link.isTrack && link.videoId != null) {
      await _handleIncomingTrackLink(BStreamTrackLink(videoId: link.videoId!));
      return;
    }
    final collectionId = link.collectionId;
    if (collectionId == null || collectionId.isEmpty) return;
    final strings = ref.read(appStringsProvider);
    final isAlbum = link.kind == YouTubeMusicLinkKind.album;
    final isPlaylist = link.kind == YouTubeMusicLinkKind.playlist;
    final title = switch (link.kind) {
      YouTubeMusicLinkKind.album => strings.album,
      YouTubeMusicLinkKind.mix => strings.mix,
      _ => strings.playlist,
    };
    final tracksProvider = isAlbum
        ? homeAlbumTracksProvider(collectionId)
        : isPlaylist
        ? incomingYouTubeMusicPlaylistTracksProvider(collectionId)
        : homeCollectionTracksProvider(collectionId);
    final navigator = Navigator.of(context);
    navigator.popUntil((route) => route.isFirst);
    unawaited(
      navigator.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => RemoteCollectionDetailPage(
            title: title,
            subtitle: strings.youtubeMusic,
            artworkSource: null,
            metadata: const [],
            queueSourceId: 'incoming-youtube:${link.kind.name}:$collectionId',
            tracksProvider: tracksProvider,
            preferCollectionArtworkForTracks: isAlbum,
            detailsProvider: isAlbum
                ? null
                : isPlaylist
                ? incomingYouTubeMusicPlaylistDetailProvider(collectionId)
                : homeCollectionDetailProvider(collectionId),
            emptyMessage: strings.homeCollectionEmpty,
            errorMessage: strings.homeCollectionLoadError,
            onOpenPlayer: _openPlayer,
            onAddToPlaylist: _addRemoteTracksToPlaylist,
          ),
        ),
      ),
    );
  }

  Future<void> _checkForAppUpdateAtStartup() async {
    try {
      final result = await ref.read(settingsReleaseCheckerProvider)(
        currentVersion: AppConstants.appVersion,
      );
      if (!mounted || !result.updateAvailable) {
        return;
      }
      await showAppUpdateAvailableDialog(
        context: context,
        strings: ref.read(appStringsProvider),
        release: result,
        onDownload: _openStartupUpdateDownloadPage,
      );
    } catch (_) {
      // Startup update checks are optional. Offline launches and transient
      // GitHub failures must never interrupt, delay or notify the user.
    }
  }

  Future<void> _openStartupUpdateDownloadPage() async {
    final strings = ref.read(appStringsProvider);
    try {
      final opened = await ref.read(settingsExternalLauncherProvider)(
        Uri.parse(AppConstants.appDownloadUrl),
      );
      if (!mounted || opened) {
        return;
      }
    } catch (_) {
      if (!mounted) {
        return;
      }
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(strings.updateDownloadOpenFailed)));
  }

  Future<void> _addRemoteTracksToPlaylist(
    BuildContext context,
    List<TrackInfo> tracks, {
    String? initialPlaylistName,
  }) async {
    await addCollectionToPlaylist(
      context,
      ref,
      tracks,
      initialPlaylistName: initialPlaylistName,
    );
  }

  void _queueExternalAudioRequest(ExternalAudioRequest request) {
    _externalAudioWork = _externalAudioWork
        .then((_) => _handleExternalAudioRequest(request))
        .catchError((Object error, StackTrace stackTrace) {
          debugPrint('Could not open external audio: $error');
          debugPrintStack(stackTrace: stackTrace);
        });
  }

  void _handleAndroidAppActivation(AndroidAppActivationEvent event) {
    if (!mounted) {
      return;
    }
    if (event.entryGeneration < _latestAppEntryGeneration) {
      return;
    }
    _latestAppEntryGeneration = event.entryGeneration;
    switch (event.activation) {
      case AndroidAppActivation.home:
        _openHomeFromExternalEntry();
        break;
      case AndroidAppActivation.player:
        _openPlayerFromExternalEntry();
        break;
    }
  }

  Future<void> _handleExternalAudioRequest(ExternalAudioRequest request) async {
    if (!mounted) {
      return;
    }
    final isLatestAppEntry =
        request.entryGeneration >= _latestAppEntryGeneration;
    if (request.entryGeneration > _latestAppEntryGeneration) {
      _latestAppEntryGeneration = request.entryGeneration;
    }
    final strings = ref.read(appStringsProvider);
    final tracks = request.toLocalTracks(unknownArtist: strings.unknownArtist);
    final player = ref.read(playerControllerProvider.notifier);

    if (_startedExternalAudioRequests.add(request.requestId)) {
      if (request.openPlayer && isLatestAppEntry) {
        _openPlayerFromExternalEntry();
      }
      await ref.read(playerControllerProvider.future);
      await player.playLocal(
        tracks[request.selectedIndex],
        queue: tracks,
        useNativeQueue: true,
        queueSourceId: request.queueSourceId,
      );
    } else if (player.isLocalQueueSourceActive(request.queueSourceId)) {
      await player.syncLocalQueueSource(request.queueSourceId, tracks);
    }

    if (!mounted ||
        request.permissionPending ||
        request.folderQueueComplete ||
        !_reportedIncompleteExternalFolders.add(request.requestId)) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(strings.externalAudioFolderUnavailable)),
      );
  }

  Future<void> _reconcileLocalLibrary() async {
    try {
      await ref.read(localLibraryReconciliationProvider.future);
    } catch (error, stackTrace) {
      // A background catalog cleanup must never prevent the app from opening.
      debugPrint('Local library reconciliation failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  bool get _usesMobileNavigation =>
      AppPlatform.isMobileTargetPlatform(defaultTargetPlatform);

  int get _homeIndex => 0;
  int get _searchIndex => 1;
  int get _localIndex => 2;
  int get _playerIndex => _usesMobileNavigation ? 5 : 3;
  int get _libraryIndex => _usesMobileNavigation ? 3 : 4;
  int get _settingsIndex => _usesMobileNavigation ? 4 : 5;

  bool get _isPlayerSelected => _selectedIndex == _playerIndex;

  void _selectIndex(int index) {
    _setSelectedIndex(index);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _view = View.of(context);
    final keyboardInsetBottom = _view!.viewInsets.bottom;
    if (_lastKeyboardInsetBottom == null) {
      _lastKeyboardInsetBottom = keyboardInsetBottom;
      _keyboardVisible = keyboardInsetBottom > 0;
    } else {
      _handleKeyboardInsetChange(keyboardInsetBottom);
    }
    _resetChromeForViewportChange();
  }

  @override
  void didChangeMetrics() {
    final keyboardInsetBottom = _view?.viewInsets.bottom;
    if (keyboardInsetBottom == null) return;
    _handleKeyboardInsetChange(keyboardInsetBottom);
  }

  void _handleKeyboardInsetChange(double keyboardInsetBottom) {
    if (!mounted) return;
    final keyboardVisible = keyboardInsetBottom > 0;
    final insetChanged = keyboardInsetBottom != _lastKeyboardInsetBottom;
    final visibilityChanged = keyboardVisible != _keyboardVisible;
    if (!insetChanged && !visibilityChanged) return;

    _lastKeyboardInsetBottom = keyboardInsetBottom;
    if (insetChanged) {
      _keyboardGlassSettleTimer?.cancel();
      _keyboardGlassSettleTimer = Timer(_liquidGlassKeyboardSettleDelay, () {
        _keyboardGlassSettleTimer = null;
        if (!mounted) return;
        _keyboardGlassEffectsEnabled.value = true;
      });
    }

    // Notify only the glass surfaces. Pausing a filter does not change the
    // shell's layout or require rebuilding the retained tabs.
    if (insetChanged) _keyboardGlassEffectsEnabled.value = false;
    if (!visibilityChanged) return;
    // The Scaffold follows native IME insets for focused fields. The bottom
    // chrome stays mounted but does not paint while the keyboard is present.
    // Other glass surfaces resume after the inset settles; only a visibility
    // change needs to rebuild the retained shell.
    setState(() {
      _keyboardVisible = keyboardVisible;
      _resetChromeForViewportChange();
    });
  }

  void _resetChromeForViewportChange() {
    _resetBottomNavigationScrollIntent();
    _bottomNavigationUserScrollActive = false;
    _bottomNavigationIgnoringOverscroll = false;
    _liquidGlassChromeSettleTimer?.cancel();
    _liquidGlassChromeSettleTimer = null;
    _setLiquidGlassChromeMoving(false);
    if (_keyboardVisible) {
      // Restore expanded navigation after editing, including when the user
      // opened the keyboard from the compact search control.
      _bottomNavigationRevealed = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appForeground = state == AppLifecycleState.resumed;
    if (_appForeground) {
      unawaited(
        ref.read(youtubeMusicAuthControllerProvider.notifier).refreshProfile(),
      );
    }
    ref
        .read(homeFeedActivityProvider.notifier)
        .setVisible(
          _appForeground && _rootRouteVisible && _selectedIndex == _homeIndex,
        );
  }

  void _scheduleHomeFeedActivityUpdate() {
    _rootRouteVisible = ModalRoute.isCurrentOf(context) ?? true;
    if (_activityUpdateScheduled) return;
    _activityUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activityUpdateScheduled = false;
      if (!mounted) return;
      ref
          .read(homeFeedActivityProvider.notifier)
          .setVisible(
            _appForeground && _rootRouteVisible && _selectedIndex == _homeIndex,
          );
    });
  }

  void _resetBottomNavigationScrollIntent() {
    _bottomNavigationScrollTravel = 0;
    _bottomNavigationScrollDirection = 0;
  }

  void _setLiquidGlassChromeMoving(bool moving) {
    _liquidGlassGeometryMoving = moving;
    _updateLiquidGlassBackdropMotion();
  }

  void _updateLiquidGlassBackdropMotion() {
    final moving =
        _liquidGlassGeometryMoving || _liquidGlassBrowsingMotion.value;
    if (_liquidGlassChromeMoving.value != moving) {
      _liquidGlassChromeMoving.value = moving;
    }
  }

  Duration _resolvedMotionDuration(Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  void _beginLiquidGlassChromeMotion() {
    _liquidGlassChromeSettleTimer?.cancel();
    _liquidGlassChromeSettleTimer = null;
    _setLiquidGlassChromeMoving(true);
  }

  void _scheduleLiquidGlassChromeSettled(Duration transitionDuration) {
    _liquidGlassChromeSettleTimer?.cancel();
    _liquidGlassChromeSettleTimer = null;
    if (transitionDuration == Duration.zero) {
      _setLiquidGlassChromeMoving(false);
      return;
    }
    _liquidGlassChromeSettleTimer = Timer(transitionDuration, () {
      _liquidGlassChromeSettleTimer = null;
      if (mounted) {
        _setLiquidGlassChromeMoving(false);
      }
    });
  }

  void _beginPlayerTransition() {
    _playerTransitionSettleTimer?.cancel();
    _playerTransitionSettleTimer = null;
  }

  void _schedulePlayerTransitionSettled(Duration transitionDuration) {
    _playerTransitionSettleTimer?.cancel();
    _playerTransitionSettleTimer = null;
    if (transitionDuration == Duration.zero) {
      if (_playerTransitionActive && mounted) {
        setState(() => _playerTransitionActive = false);
      }
      return;
    }
    _playerTransitionSettleTimer = Timer(transitionDuration, () {
      _playerTransitionSettleTimer = null;
      if (mounted && _playerTransitionActive) {
        setState(() => _playerTransitionActive = false);
      }
    });
  }

  void _setBottomNavigationRevealed(bool revealed) {
    if (_bottomNavigationRevealed == revealed || !mounted) {
      return;
    }
    final transitionDuration = _resolvedMotionDuration(
      _shellTransitionDuration,
    );
    _beginLiquidGlassChromeMotion();
    setState(() => _bottomNavigationRevealed = revealed);
    _scheduleLiquidGlassChromeSettled(transitionDuration);
  }

  bool _handleBrowsingScroll(ScrollNotification notification) {
    // Scroll-driven chrome changes are part of the Liquid Glass interaction.
    // Opaque and transparent legacy surfaces keep their navigation anchored
    // so browsing never makes the menu disappear unexpectedly.
    final configuredSurfaceMode = ref
        .read(settingsControllerProvider)
        .value
        ?.surfaceBackgroundMode;
    final surfaceMode =
        configuredSurfaceMode ?? AppColors.surfaceBackgroundModeFor(context);
    if (!surfaceMode.isLiquidGlass) {
      return false;
    }
    final usesSideNavigation =
        MediaQuery.sizeOf(context).width >= 920 && !_usesMobileNavigation;
    if (_isPlayerSelected ||
        usesSideNavigation ||
        notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical ||
        _keyboardVisible) {
      return false;
    }

    _liquidGlassBrowsingMotion.handleNotification(notification);
    final metrics = notification.metrics;
    if (notification is ScrollStartNotification) {
      // Pointer-signal scrolling announces its UserScroll direction just
      // before a ScrollStart without dragDetails; retain that user intent.
      _bottomNavigationUserScrollActive =
          notification.dragDetails != null || _bottomNavigationUserScrollActive;
      _bottomNavigationIgnoringOverscroll = false;
      _resetBottomNavigationScrollIntent();
      if (_bottomNavigationUserScrollActive && metrics.extentBefore <= 1) {
        _setBottomNavigationRevealed(true);
      }
      return false;
    }
    if (notification is UserScrollNotification) {
      _bottomNavigationUserScrollActive =
          notification.direction != ScrollDirection.idle;
      if (!_bottomNavigationUserScrollActive) {
        _resetBottomNavigationScrollIntent();
      }
      if (_bottomNavigationUserScrollActive && metrics.extentBefore <= 1) {
        _setBottomNavigationRevealed(true);
      }
      return false;
    }
    if (notification is ScrollEndNotification) {
      _bottomNavigationUserScrollActive = false;
      _bottomNavigationIgnoringOverscroll = false;
      _resetBottomNavigationScrollIntent();
      return false;
    }
    if (metrics.maxScrollExtent <= 0) {
      _bottomNavigationUserScrollActive = false;
      _bottomNavigationIgnoringOverscroll = false;
      _resetBottomNavigationScrollIntent();
      _setBottomNavigationRevealed(true);
      return false;
    }
    if (notification is OverscrollNotification || metrics.outOfRange) {
      _bottomNavigationIgnoringOverscroll = true;
      _resetBottomNavigationScrollIntent();
      return false;
    }
    if (notification is! ScrollUpdateNotification ||
        _bottomNavigationIgnoringOverscroll ||
        (!_bottomNavigationUserScrollActive &&
            notification.dragDetails == null)) {
      return false;
    }
    if (metrics.extentBefore <= 1) {
      _resetBottomNavigationScrollIntent();
      _setBottomNavigationRevealed(true);
      return false;
    }

    final rawDelta = notification.scrollDelta ?? 0;
    if (rawDelta.abs() < 0.5) {
      return false;
    }
    final towardsEnd = switch (metrics.axisDirection) {
      AxisDirection.down => rawDelta > 0,
      AxisDirection.up => rawDelta < 0,
      AxisDirection.left || AxisDirection.right => false,
    };
    final direction = towardsEnd ? 1 : -1;
    if (_bottomNavigationScrollDirection != direction) {
      _bottomNavigationScrollDirection = direction;
      _bottomNavigationScrollTravel = 0;
    }
    _bottomNavigationScrollTravel += rawDelta.abs();
    final threshold = towardsEnd
        ? _bottomNavigationHideTravel
        : _bottomNavigationShowTravel;
    if (_bottomNavigationScrollTravel >= threshold) {
      _bottomNavigationScrollTravel = 0;
      _setBottomNavigationRevealed(!towardsEnd);
    }
    return false;
  }

  void _setSelectedIndex(
    int index, {
    bool recordHistory = true,
    bool revealBottomNavigation = true,
  }) {
    if (index == _selectedIndex) {
      if (index == _playerIndex) {
        _schedulePlayerHistoryEntry();
      }
      return;
    }

    // Profile-only markers distinguish the first newly built tab frame from
    // the end of the decorative lens animation. Release builds omit this.
    final profileRequestId = kProfileMode ? ++_profileTabRequestId : 0;
    if (kProfileMode) {
      developer.Timeline.instantSync(
        'BStream.tab.request',
        arguments: {
          'requestId': profileRequestId,
          'from': _selectedIndex,
          'to': index,
        },
      );
    }

    _liquidGlassBrowsingMotion.reset();

    final leavingPlayer = _isPlayerSelected && index != _playerIndex;
    final enteringPlayer = !_isPlayerSelected && index == _playerIndex;
    final revealsBottomNavigation =
        index != _playerIndex &&
        revealBottomNavigation &&
        !_bottomNavigationRevealed;
    final chromeTransitionDuration = enteringPlayer
        ? _resolvedMotionDuration(_playerTransitionDuration)
        : leavingPlayer
        ? _resolvedMotionDuration(_playerReverseTransitionDuration)
        : revealsBottomNavigation
        ? _resolvedMotionDuration(_shellTransitionDuration)
        : null;
    final playerTransition = enteringPlayer || leavingPlayer;
    if (chromeTransitionDuration != null) {
      _beginLiquidGlassChromeMotion();
    }
    if (playerTransition) {
      _beginPlayerTransition();
    }
    if (leavingPlayer) {
      _removePlayerHistoryEntry();
    }
    _releaseFocusForViewChange();
    setState(() {
      _rootBackCount = 0;
      _lastRootBackAt = null;
      if (recordHistory) {
        _viewHistory.add(_selectedIndex);
        while (_viewHistory.length > _maxViewHistory) {
          _viewHistory.removeAt(0);
        }
      }
      _selectedIndex = index;
      if (playerTransition) {
        // Keep the complete player, including its decoded artwork, alive
        // until the shell finishes moving it out of view.
        _playerTransitionActive = true;
      }
      if (index != _playerIndex && revealBottomNavigation) {
        _bottomNavigationRevealed = true;
      }
      _resetBottomNavigationScrollIntent();
    });
    if (kProfileMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        developer.Timeline.instantSync(
          'BStream.tab.firstBuildComplete',
          arguments: {
            'requestId': profileRequestId,
            'to': index,
            'stillSelected': _selectedIndex == index,
          },
        );
      });
    }
    if (chromeTransitionDuration != null) {
      _scheduleLiquidGlassChromeSettled(chromeTransitionDuration);
    }
    if (playerTransition && chromeTransitionDuration != null) {
      _schedulePlayerTransitionSettled(chromeTransitionDuration);
    }
    if (index == _playerIndex) {
      _schedulePlayerHistoryEntry();
    }
  }

  void _openPlayer() {
    _setSelectedIndex(_playerIndex);
  }

  void _openPlayerFromExternalEntry() {
    Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    _viewHistory.clear();
    _rootBackCount = 0;
    _lastRootBackAt = null;
    _setSelectedIndex(_playerIndex, recordHistory: false);
  }

  void _openHomeFromExternalEntry() {
    Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
    _viewHistory.clear();
    _rootBackCount = 0;
    _lastRootBackAt = null;
    _setSelectedIndex(_homeIndex, recordHistory: false);
    _setBottomNavigationRevealed(true);
  }

  void _openSearch() {
    _viewHistory.clear();
    _setSelectedIndex(_searchIndex, recordHistory: false);
  }

  void _openLyrics() {
    Navigator.of(context).push<void>(buildLyricsPageRoute(context));
  }

  void _releaseFocusForViewChange() {
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus != null &&
        !identical(primaryFocus, _desktopPlaybackShortcutFocus)) {
      primaryFocus.unfocus(disposition: UnfocusDisposition.scope);
    }
    if (AppPlatform.isDesktop &&
        _desktopPlaybackShortcutFocus.canRequestFocus) {
      _desktopPlaybackShortcutFocus.requestFocus();
    }
  }

  KeyEventResult _handleDesktopPlaybackKey(
    FocusNode shortcutFocus,
    KeyEvent event,
  ) {
    if (!AppPlatform.isDesktop ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed ||
        !identical(FocusManager.instance.primaryFocus, shortcutFocus)) {
      return KeyEventResult.ignored;
    }

    unawaited(ref.read(playerControllerProvider.notifier).togglePlayPause());
    return KeyEventResult.handled;
  }

  void _handleSystemBack() {
    final strings = ref.read(appStringsProvider);
    if (_selectedIndex == _searchIndex &&
        ref.read(trackSelectionProvider(searchTrackSelectionScope)).clear()) {
      return;
    }
    if (_selectedIndex == _localIndex &&
        _localMusicNavigationController.maybePop()) {
      return;
    }
    if (_selectedIndex == _libraryIndex &&
        _libraryNavigationController.maybePop()) {
      return;
    }
    if (_selectedIndex == _settingsIndex &&
        _settingsNavigationController.maybePop()) {
      return;
    }
    // The player can be opened directly by a media notification, without a
    // previous in-app tab. Keep Back inside the app in that case.
    if (_selectedIndex == _playerIndex &&
        _restorePreviousView(fallback: _homeIndex)) {
      return;
    }
    if (_restorePreviousView()) {
      return;
    }
    if (_selectedIndex != _homeIndex) {
      _setSelectedIndex(_homeIndex, recordHistory: false);
      return;
    }
    final now = DateTime.now();
    if (_lastRootBackAt == null ||
        now.difference(_lastRootBackAt!) > const Duration(seconds: 2)) {
      _rootBackCount = 0;
    }
    _lastRootBackAt = now;
    _rootBackCount += 1;

    if (_rootBackCount >= 3) {
      SystemNavigator.pop();
      return;
    }

    final remaining = 3 - _rootBackCount;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(milliseconds: 900),
          content: Text(strings.exitPressesRemaining(remaining)),
        ),
      );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _removePlayerHistoryEntry();
    unawaited(_externalAudioSubscription?.cancel());
    unawaited(_appActivationSubscription?.cancel());
    _incomingTrackLinkSubscription?.close();
    _incomingYouTubeMusicLinkSubscription?.close();
    _incomingCsvFileSubscription?.close();
    _localMusicNavigationController.dispose();
    _libraryNavigationController.dispose();
    _settingsNavigationController.dispose();
    _desktopPlaybackShortcutFocus.dispose();
    _liquidGlassChromeSettleTimer?.cancel();
    _keyboardGlassSettleTimer?.cancel();
    _playerTransitionSettleTimer?.cancel();
    _liquidGlassBrowsingMotion.removeListener(_updateLiquidGlassBackdropMotion);
    _liquidGlassBrowsingMotion.dispose();
    _liquidGlassChromeMoving.dispose();
    _keyboardGlassEffectsEnabled.dispose();
    super.dispose();
  }

  bool _restorePreviousView({int? fallback}) {
    int? previous;
    while (_viewHistory.isNotEmpty) {
      final candidate = _viewHistory.removeLast();
      if (candidate != _selectedIndex) {
        previous = candidate;
        break;
      }
    }
    previous ??= fallback;
    final target = previous;
    if (target == null || target == _selectedIndex) {
      return false;
    }

    final leavingPlayer = _isPlayerSelected && target != _playerIndex;
    final enteringPlayer = !_isPlayerSelected && target == _playerIndex;
    final playerTransition = leavingPlayer || enteringPlayer;
    final playerTransitionDuration = enteringPlayer
        ? _resolvedMotionDuration(_playerTransitionDuration)
        : leavingPlayer
        ? _resolvedMotionDuration(_playerReverseTransitionDuration)
        : null;
    if (playerTransition) {
      _beginPlayerTransition();
      _beginLiquidGlassChromeMotion();
    }
    if (leavingPlayer) {
      _removePlayerHistoryEntry();
    }
    _releaseFocusForViewChange();
    setState(() {
      _selectedIndex = target;
      if (playerTransition) {
        _playerTransitionActive = true;
      }
      if (target != _playerIndex) {
        _bottomNavigationRevealed = true;
      }
      _resetBottomNavigationScrollIntent();
    });
    if (target == _playerIndex) {
      _schedulePlayerHistoryEntry();
    }
    if (playerTransitionDuration != null) {
      _schedulePlayerTransitionSettled(playerTransitionDuration);
      _scheduleLiquidGlassChromeSettled(playerTransitionDuration);
    }
    return true;
  }

  void _schedulePlayerHistoryEntry() {
    if (_playerHistoryRegistrationScheduled ||
        _playerHistoryEntry != null ||
        !_isPlayerSelected) {
      return;
    }
    _playerHistoryRegistrationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _playerHistoryRegistrationScheduled = false;
      if (mounted) {
        _ensurePlayerHistoryEntry();
      }
    });
  }

  void _ensurePlayerHistoryEntry() {
    if (_playerHistoryEntry != null || !_isPlayerSelected) {
      return;
    }
    final route = ModalRoute.of(context);
    if (route == null) {
      _schedulePlayerHistoryEntry();
      return;
    }

    late final LocalHistoryEntry entry;
    entry = LocalHistoryEntry(
      impliesAppBarDismissal: false,
      onRemove: () => _handlePlayerHistoryRemoval(entry),
    );
    _playerHistoryEntry = entry;
    route.addLocalHistoryEntry(entry);
    // Rebuild PopScope with canPop enabled only after the route owns the local
    // entry. A Back event racing the first frame still uses the explicit Home
    // fallback in _handleSystemBack.
    setState(() {});
  }

  void _handlePlayerHistoryRemoval(LocalHistoryEntry entry) {
    if (identical(_playerHistoryEntry, entry)) {
      _playerHistoryEntry = null;
    }
    if (!mounted || _ignorePlayerHistoryRemoval || !_isPlayerSelected) {
      return;
    }
    _handleSystemBack();
  }

  void _removePlayerHistoryEntry() {
    final entry = _playerHistoryEntry;
    if (entry == null) {
      return;
    }
    _playerHistoryEntry = null;
    _ignorePlayerHistoryRemoval = true;
    try {
      entry.remove();
    } finally {
      _ignorePlayerHistoryRemoval = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    _scheduleHomeFeedActivityUpdate();
    final width = MediaQuery.sizeOf(context).width;
    final useSideNavigation = width >= 920 && !_usesMobileNavigation;
    final showBottomNavigation = !useSideNavigation && !_isPlayerSelected;
    final systemBottomInset = _shellSystemBottomInset(context);
    final defaultMode = defaultMiniPlayerModeForPlatform(
      Theme.of(context).platform,
    );
    final miniPlayerAppearance = ref.watch(
      settingsControllerProvider.select(
        (settings) => (
          mode: settings.value?.miniPlayerMode ?? defaultMode,
          backgroundMode:
              settings.value?.miniPlayerBackgroundMode ??
              defaultMiniPlayerBackgroundMode,
          surfaceMode: settings.value?.surfaceBackgroundMode,
          playerStyle: settings.value?.playerStyle ?? defaultPlayerStyle,
          playerArtworkStyle:
              settings.value?.playerArtworkStyle ?? defaultPlayerArtworkStyle,
          animatedArtworkEnabled:
              settings.value?.animatedArtworkEnabled ??
              defaultAnimatedArtworkEnabled,
          spotifyCanvasEnabled: settings.value?.spotifyCanvasEnabled ?? false,
          appleAnimatedArtworkEnabled:
              settings.value?.appleAnimatedArtworkEnabled ?? false,
        ),
      ),
    );
    final miniPlayerMode = miniPlayerAppearance.mode;
    final playerStyle = miniPlayerAppearance.playerStyle;
    final playerArtworkStyle = miniPlayerAppearance.playerArtworkStyle;
    final animatedArtworkEnabled = miniPlayerAppearance.animatedArtworkEnabled;
    final spotifyCanvasEnabled = miniPlayerAppearance.spotifyCanvasEnabled;
    final appleAnimatedArtworkEnabled =
        miniPlayerAppearance.appleAnimatedArtworkEnabled;
    // ThemeExtension modes switch halfway through AnimatedTheme.lerp. Use the
    // persisted setting for structural shell behavior so a scroll gesture
    // cannot briefly choose the non-Liquid hide policy during that animation.
    final surfaceMode =
        miniPlayerAppearance.surfaceMode ??
        AppColors.surfaceBackgroundModeFor(context);
    final transparentSurfaces = surfaceMode.usesBackdrop;
    final miniPlayerHeight = miniPlayerHeightFor(context, mode: miniPlayerMode);
    final bottomNavigationHeight = useSideNavigation
        ? 0.0
        : _BottomNavigation.baseHeight(glassyCompact: _usesMobileNavigation) +
              systemBottomInset;
    final bottomNavigationBaseHeight = useSideNavigation
        ? 0.0
        : _BottomNavigation.baseHeight(glassyCompact: _usesMobileNavigation);
    final browsingViewportBottomPadding =
        _keyboardVisible || transparentSurfaces ? 0.0 : bottomNavigationHeight;
    final browsingContentBottomPadding = _keyboardVisible
        ? 0.0
        : miniPlayerHeight +
              (transparentSurfaces ? bottomNavigationHeight : 0.0);
    final shellTransitionDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _shellTransitionDuration;
    final playerTransitionDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _playerTransitionDuration;
    final playerReverseTransitionDuration =
        MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _playerReverseTransitionDuration;
    final chromeVisibilityDuration = _playerTransitionActive
        ? _isPlayerSelected
              ? playerTransitionDuration
              : playerReverseTransitionDuration
        : shellTransitionDuration;
    final strings = ref.watch(appStringsProvider);
    final destinations = _usesMobileNavigation
        ? [
            _AppDestination(
              index: _homeIndex,
              icon: Icons.home_rounded,
              label: strings.home,
            ),
            _AppDestination(
              index: _searchIndex,
              icon: Icons.search_rounded,
              label: strings.search,
            ),
            _AppDestination(
              index: _localIndex,
              icon: Icons.folder_rounded,
              label: strings.localTab,
            ),
            _AppDestination(
              index: _libraryIndex,
              icon: Icons.library_music_rounded,
              label: strings.library,
            ),
            _AppDestination(
              index: _settingsIndex,
              icon: Icons.settings_rounded,
              label: strings.settings,
            ),
          ]
        : [
            _AppDestination(
              index: _homeIndex,
              icon: Icons.home_rounded,
              label: strings.home,
            ),
            _AppDestination(
              index: _searchIndex,
              icon: Icons.search_rounded,
              label: strings.search,
            ),
            _AppDestination(
              index: _localIndex,
              icon: Icons.folder_rounded,
              label: strings.localTab,
            ),
            _AppDestination(
              index: _playerIndex,
              icon: Icons.graphic_eq_rounded,
              label: strings.player,
            ),
            _AppDestination(
              index: _libraryIndex,
              icon: Icons.library_music_rounded,
              label: strings.library,
            ),
            _AppDestination(
              index: _settingsIndex,
              icon: Icons.settings_rounded,
              label: strings.settings,
            ),
          ];
    final useLiquidBottomNavigation =
        surfaceMode.isLiquidGlass && !useSideNavigation;
    _AppDestination destinationAt(int destinationIndex) => destinations
        .firstWhere((destination) => destination.index == destinationIndex);
    final bottomNavigationDestinations = useLiquidBottomNavigation
        ? <_AppDestination>[
            destinationAt(_homeIndex),
            destinationAt(_localIndex),
            destinationAt(_libraryIndex),
            destinationAt(_settingsIndex),
          ]
        : destinations;
    final detachedSearchDestination = useLiquidBottomNavigation
        ? destinationAt(_searchIndex)
        : null;
    final liquidNavigationGeometryCompact = !_bottomNavigationRevealed;
    // Keep the offscreen filter allocation stable while the visible lens
    // morphs. Other mini-player materials retain their original shell clip.
    final stableMiniGlassEnvelope =
        useLiquidBottomNavigation &&
        miniPlayerAppearance.backgroundMode.isLiquidGlass &&
        !_playerTransitionActive &&
        !_isPlayerSelected &&
        miniPlayerMode == MiniPlayerMode.capsule &&
        Theme.of(context).platform == TargetPlatform.android;
    final liquidBottomNavigationCollapsed =
        showBottomNavigation &&
        useLiquidBottomNavigation &&
        liquidNavigationGeometryCompact;
    // Non-Liquid surfaces are always present. Liquid Glass keeps its shell
    // mounted as well; its content compacts around the mini player instead of
    // fading a flat menu in and out.
    final bottomNavigationVisible = showBottomNavigation;
    final miniPlayerNavigationOffset =
        useLiquidBottomNavigation &&
            !useSideNavigation &&
            liquidNavigationGeometryCompact
        ? bottomNavigationBaseHeight
        : 0.0;
    final liquidNavigationHeight = _BottomNavigation.liquidContentHeight(
      glassyCompact: _usesMobileNavigation,
    );
    // Capsule mini players already contribute an 8 px horizontal margin. Keep
    // that transparent margin beside the two navigation controls so the
    // actual glass surfaces retain an even 8 px gap at narrow widths.
    final collapsedMiniPlayerHorizontalInset = liquidBottomNavigationCollapsed
        ? 10.0 +
              liquidNavigationHeight +
              (miniPlayerMode == MiniPlayerMode.capsule ? 0.0 : 8.0)
        : 0.0;

    void selectBottomNavigationDestination(int index) {
      final keepLiquidNavigationCollapsed =
          liquidBottomNavigationCollapsed && index == _searchIndex;
      _setSelectedIndex(
        index,
        revealBottomNavigation: !keepLiquidNavigationCollapsed,
      );
    }

    return Focus(
      key: const ValueKey('desktop-playback-keyboard-shortcut'),
      focusNode: _desktopPlaybackShortcutFocus,
      autofocus: AppPlatform.isDesktop,
      skipTraversal: true,
      includeSemantics: false,
      onKeyEvent: _handleDesktopPlaybackKey,
      child: PopScope(
        // The player is represented as local route history so native Android
        // Back (including predictive Back) cannot discard the app's root
        // route. Browsing roots keep the existing guarded exit behavior.
        canPop: _isPlayerSelected && _playerHistoryEntry != null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            _handleSystemBack();
          }
        },
        child: LiquidGlassEffectsScope(
          enabled: _keyboardGlassEffectsEnabled,
          child: _MobilePlaybackSystemBars(
            playerVisible: _isPlayerSelected || _playerTransitionActive,
            regionKey: const ValueKey('shell-status-bar-style'),
            child: Scaffold(
              // Keep the body edge-to-edge on Android. The bottom chrome is hosted
              // inside the body so its animation cannot resize the Scaffold.
              extendBody: !useSideNavigation && _usesMobileNavigation,
              body: SafeArea(
                top: !AppPlatform.isMobileTargetPlatform(
                  Theme.of(context).platform,
                ),
                bottom: false,
                // BrowsingTabBackground always starts with its own opaque base,
                // including the photo path. Painting another full-window gradient
                // below it only adds overdraw and cannot affect the visible result.
                child: Stack(
                  key: const ValueKey('shell-content-stack'),
                  fit: StackFit.expand,
                  children: [
                    SizedBox.expand(
                      key: const ValueKey('shell-background-browsing'),
                      child: BrowsingTabBackground(
                        showCustomPhoto:
                            _selectedIndex == _homeIndex ||
                            _selectedIndex == _searchIndex ||
                            _selectedIndex == _localIndex ||
                            _selectedIndex == _libraryIndex ||
                            _selectedIndex == _settingsIndex,
                      ),
                    ),
                    PlaybackPageVisibilityTransition(
                      fadeKey: const ValueKey(
                        'shell-player-background-fade-transition',
                      ),
                      slideKey: const ValueKey(
                        'shell-player-background-slide-transition',
                      ),
                      repaintBoundaryKey: const ValueKey(
                        'shell-player-background-repaint-boundary',
                      ),
                      visible: _isPlayerSelected,
                      duration: playerTransitionDuration,
                      reverseDuration: playerReverseTransitionDuration,
                      animateInitialEntry: false,
                      // The browsing background below this layer already fills
                      // the shell. Keep only the transition marker here: a
                      // second identical gradient forced an unnecessary
                      // full-screen paint during every player entrance.
                      child: const SizedBox.expand(
                        key: ValueKey('shell-background-player'),
                      ),
                    ),
                    SafeArea(
                      top: false,
                      bottom: false,
                      child: Row(
                        children: [
                          if (useSideNavigation)
                            _SideNavigation(
                              selectedIndex: _selectedIndex,
                              dimPlaybackBackground: _isPlayerSelected,
                              transitionDuration: shellTransitionDuration,
                              onSelected: _selectIndex,
                              destinations: destinations,
                            ),
                          Expanded(
                            child: ClipRect(
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Positioned.fill(
                                    child: NotificationListener<ScrollNotification>(
                                      onNotification: _handleBrowsingScroll,
                                      // Chrome compacts at the start of a
                                      // scroll gesture. Reuse the browsing
                                      // subtree when none of its inputs
                                      // changed: rebuilding every retained
                                      // tab here also rebuilt offscreen Home
                                      // shelves inside the scroll's layout.
                                      child: _retainCurrentViews(
                                        _PersistentCurrentViews(
                                          selectedIndex: _selectedIndex,
                                          homeIndex: _homeIndex,
                                          searchIndex: _searchIndex,
                                          localIndex: _localIndex,
                                          playerIndex: _playerIndex,
                                          libraryIndex: _libraryIndex,
                                          settingsIndex: _settingsIndex,
                                          viewportBottomPadding:
                                              browsingViewportBottomPadding,
                                          contentBottomPadding:
                                              browsingContentBottomPadding,
                                          playerTransitionDuration:
                                              playerTransitionDuration,
                                          playerReverseTransitionDuration:
                                              playerReverseTransitionDuration,
                                          playerTransitionActive:
                                              _playerTransitionActive,
                                          libraryNavigationController:
                                              _libraryNavigationController,
                                          localMusicNavigationController:
                                              _localMusicNavigationController,
                                          settingsNavigationController:
                                              _settingsNavigationController,
                                          playerStyle: playerStyle,
                                          playerArtworkStyle:
                                              playerArtworkStyle,
                                          animatedArtworkEnabled:
                                              animatedArtworkEnabled,
                                          spotifyCanvasEnabled:
                                              spotifyCanvasEnabled,
                                          appleAnimatedArtworkEnabled:
                                              appleAnimatedArtworkEnabled,
                                          onOpenPlayer: _openPlayer,
                                          onCollapsePlayer: _handleSystemBack,
                                          onOpenSearch: _openSearch,
                                          onAddRemoteTracksToPlaylist:
                                              _addRemoteTracksToPlaylist,
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (!useSideNavigation)
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: 0,
                                      child: _ShellVisibilityTransition(
                                        key: const ValueKey(
                                          'bottom-navigation-shell-transition',
                                        ),
                                        clipKey: const ValueKey(
                                          'bottom-navigation-shell-clip',
                                        ),
                                        opacityKey: const ValueKey(
                                          'bottom-navigation-shell-opacity',
                                        ),
                                        visible: bottomNavigationVisible,
                                        suspended: _keyboardVisible,
                                        duration: chromeVisibilityDuration,
                                        hiddenTranslation: Offset(
                                          0,
                                          useLiquidBottomNavigation ? 1.2 : 1,
                                        ),
                                        clipTopOutset: useLiquidBottomNavigation
                                            ? 10
                                            : 0,
                                        preserveBackdropMaterial:
                                            useLiquidBottomNavigation,
                                        child: _BottomNavigation(
                                          selectedIndex: _selectedIndex,
                                          onDestinationSelected:
                                              selectBottomNavigationDestination,
                                          onExpandLiquidNavigation: () =>
                                              _setBottomNavigationRevealed(
                                                true,
                                              ),
                                          destinations:
                                              bottomNavigationDestinations,
                                          detachedSearchDestination:
                                              detachedSearchDestination,
                                          liquidGlass:
                                              useLiquidBottomNavigation,
                                          liquidCollapsed:
                                              liquidBottomNavigationCollapsed,
                                          backdropGroupKey:
                                              _liquidGlassChromeBackdropKey,
                                          backdropMotion:
                                              _liquidGlassChromeMoving,
                                          transitionDuration:
                                              shellTransitionDuration,
                                          glassyCompact: _usesMobileNavigation,
                                          systemBottomInset: systemBottomInset,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      // Keep the layout bounds around the complete vertical
                      // travel. A paint-only translation outside a box whose
                      // bottom stayed above the navigation looked correct, but
                      // taps on the compact mini player were rejected by that
                      // ancestor and reached the browsing content underneath.
                      bottom:
                          bottomNavigationHeight - bottomNavigationBaseHeight,
                      child: AnimatedPadding(
                        key: const ValueKey('mini-player-horizontal-inset'),
                        padding: EdgeInsets.symmetric(
                          horizontal: collapsedMiniPlayerHorizontalInset,
                        ),
                        duration: shellTransitionDuration,
                        curve: Curves.easeOutCubic,
                        child: SizedBox(
                          height: miniPlayerHeight + bottomNavigationBaseHeight,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: TweenAnimationBuilder<double>(
                              key: const ValueKey(
                                'mini-player-navigation-offset',
                              ),
                              tween: Tween<double>(
                                end: miniPlayerNavigationOffset,
                              ),
                              duration: shellTransitionDuration,
                              curve: Curves.easeOutCubic,
                              builder: (context, offset, child) =>
                                  Transform.translate(
                                    key: const ValueKey(
                                      'mini-player-shell-position',
                                    ),
                                    offset: Offset(0, offset),
                                    child: child,
                                  ),
                              child: _ShellVisibilityTransition(
                                key: const ValueKey(
                                  'mini-player-shell-transition',
                                ),
                                clipKey: const ValueKey(
                                  'mini-player-shell-clip',
                                ),
                                opacityKey: const ValueKey(
                                  'mini-player-shell-opacity',
                                ),
                                visible: !_isPlayerSelected,
                                suspended: _keyboardVisible,
                                duration: chromeVisibilityDuration,
                                hiddenTranslation:
                                    miniPlayerAppearance
                                        .backgroundMode
                                        .isLiquidGlass
                                    ? const Offset(0, 1)
                                    : const Offset(0, 0.36),
                                hiddenScale: 0.94,
                                preserveBackdropMaterial: miniPlayerAppearance
                                    .backgroundMode
                                    .isLiquidGlass,
                                fixedHorizontalClipWidth:
                                    stableMiniGlassEnvelope ? width : null,
                                translationKey: const ValueKey(
                                  'mini-player-shell-translation',
                                ),
                                scaleKey: const ValueKey(
                                  'mini-player-shell-scale',
                                ),
                                child: SizedBox(
                                  height: miniPlayerHeight,
                                  child: MiniPlayer(
                                    mode: miniPlayerMode,
                                    backgroundMode:
                                        miniPlayerAppearance.backgroundMode,
                                    liquidGlassBackdropGroupKey:
                                        _liquidGlassMiniPlayerBackdropKey,
                                    liquidGlassBackdropMotion:
                                        _liquidGlassChromeMoving,
                                    liquidGlassBackdropEnvelopeWidth:
                                        stableMiniGlassEnvelope ? width : null,
                                    onOpenPlayer: _openPlayer,
                                    onOpenLyrics: _openLyrics,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
