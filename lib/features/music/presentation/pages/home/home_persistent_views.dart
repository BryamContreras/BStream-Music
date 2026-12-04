part of '../home_page.dart';

class _PersistentCurrentViews extends StatefulWidget {
  const _PersistentCurrentViews({
    required this.selectedIndex,
    required this.homeIndex,
    required this.searchIndex,
    required this.localIndex,
    required this.playerIndex,
    required this.libraryIndex,
    required this.settingsIndex,
    required this.viewportBottomPadding,
    required this.contentBottomPadding,
    required this.playerTransitionDuration,
    required this.playerReverseTransitionDuration,
    required this.playerTransitionActive,
    required this.libraryNavigationController,
    required this.localMusicNavigationController,
    required this.settingsNavigationController,
    required this.playerStyle,
    required this.playerArtworkStyle,
    required this.animatedArtworkEnabled,
    required this.spotifyCanvasEnabled,
    required this.appleAnimatedArtworkEnabled,
    required this.onOpenPlayer,
    required this.onCollapsePlayer,
    required this.onOpenSearch,
    required this.onAddRemoteTracksToPlaylist,
  });

  final int selectedIndex;
  final int homeIndex;
  final int searchIndex;
  final int localIndex;
  final int playerIndex;
  final int libraryIndex;
  final int settingsIndex;
  final double viewportBottomPadding;
  final double contentBottomPadding;
  final Duration playerTransitionDuration;
  final Duration playerReverseTransitionDuration;
  final bool playerTransitionActive;
  final LibraryNavigationController libraryNavigationController;
  final LocalMusicNavigationController localMusicNavigationController;
  final SettingsNavigationController settingsNavigationController;
  final PlayerStyle playerStyle;
  final PlayerArtworkStyle playerArtworkStyle;
  final bool animatedArtworkEnabled;
  final bool spotifyCanvasEnabled;
  final bool appleAnimatedArtworkEnabled;
  final VoidCallback onOpenPlayer;
  final VoidCallback onCollapsePlayer;
  final VoidCallback onOpenSearch;
  final AddRemoteTracksToPlaylist onAddRemoteTracksToPlaylist;

  // Compare inputs, not widgets or descendants. Inherited themes/locales and
  // Riverpod updates still reach each page normally, while chrome-only shell
  // updates can keep the exact same child widget instance.
  Object get configuration => (
    selectedIndex,
    homeIndex,
    searchIndex,
    localIndex,
    playerIndex,
    libraryIndex,
    settingsIndex,
    viewportBottomPadding,
    contentBottomPadding,
    playerTransitionDuration,
    playerReverseTransitionDuration,
    playerTransitionActive,
    libraryNavigationController,
    localMusicNavigationController,
    settingsNavigationController,
    playerStyle,
    playerArtworkStyle,
    animatedArtworkEnabled,
    spotifyCanvasEnabled,
    appleAnimatedArtworkEnabled,
    onOpenPlayer,
    onCollapsePlayer,
    onOpenSearch,
    onAddRemoteTracksToPlaylist,
  );

  @override
  State<_PersistentCurrentViews> createState() =>
      _PersistentCurrentViewsState();
}

class _PersistentCurrentViewsState extends State<_PersistentCurrentViews> {
  late final Set<int> _visitedIndexes = {widget.selectedIndex};
  final _homeContent = _PersistentViewContentCache();
  final _searchContent = _PersistentViewContentCache();
  final _localContent = _PersistentViewContentCache();
  final _libraryContent = _PersistentViewContentCache();
  final _settingsContent = _PersistentViewContentCache();
  late final bool _playerWasInitialDestination;
  late bool _playerVisuallyCoversBrowsing =
      widget.selectedIndex == widget.playerIndex;
  Timer? _playerTransitionMilestoneTimer;
  int? _playerTransitionOriginIndex;

  @override
  void initState() {
    super.initState();
    _playerWasInitialDestination = widget.selectedIndex == widget.playerIndex;
    if (!_playerWasInitialDestination &&
        AppPlatform.isMobileTargetPlatform(defaultTargetPlatform)) {
      // Construct the full player after the first visible frame. Its artwork
      // can then decode while the user is still browsing instead of during
      // the first mini-player expansion.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _visitedIndexes.contains(widget.playerIndex)) {
          return;
        }
        setState(() => _visitedIndexes.add(widget.playerIndex));
      });
    }
  }

  @override
  void didUpdateWidget(covariant _PersistentCurrentViews oldWidget) {
    super.didUpdateWidget(oldWidget);
    _visitedIndexes.add(widget.selectedIndex);
    if (widget.selectedIndex != oldWidget.selectedIndex &&
        (widget.selectedIndex == widget.playerIndex ||
            oldWidget.selectedIndex == widget.playerIndex)) {
      _playerTransitionOriginIndex = oldWidget.selectedIndex;
      _schedulePlayerTransitionMilestone();
    }
    if (!widget.playerTransitionActive) {
      _playerTransitionMilestoneTimer?.cancel();
      _playerTransitionMilestoneTimer = null;
      _playerVisuallyCoversBrowsing =
          widget.selectedIndex == widget.playerIndex;
      _playerTransitionOriginIndex = null;
    }
  }

  void _schedulePlayerTransitionMilestone() {
    _playerTransitionMilestoneTimer?.cancel();
    _playerTransitionMilestoneTimer = null;
    final enteringPlayer = widget.selectedIndex == widget.playerIndex;
    if (!widget.playerTransitionActive) {
      _playerVisuallyCoversBrowsing = enteringPlayer;
      return;
    }

    // Match a maintained route: browsing remains rendered beneath the full
    // player while it enters and is revealed immediately when it reverses.
    _playerVisuallyCoversBrowsing = !enteringPlayer;
    final delay = enteringPlayer
        ? widget.playerTransitionDuration
        : Duration.zero;
    if (delay == Duration.zero) {
      _playerVisuallyCoversBrowsing = enteringPlayer;
      return;
    }
    _playerTransitionMilestoneTimer = Timer(delay, () {
      _playerTransitionMilestoneTimer = null;
      if (mounted) {
        setState(() => _playerVisuallyCoversBrowsing = enteringPlayer);
      }
    });
  }

  @override
  void dispose() {
    _playerTransitionMilestoneTimer?.cancel();
    super.dispose();
  }

  bool _isBrowsingViewSelected(int index) {
    final awaitingExitFade =
        widget.playerTransitionActive &&
        _playerTransitionOriginIndex == widget.playerIndex &&
        _playerVisuallyCoversBrowsing;
    return widget.selectedIndex == index && !awaitingExitFade;
  }

  bool _keepBrowsingViewVisible(int index) {
    return widget.playerTransitionActive &&
        widget.selectedIndex == widget.playerIndex &&
        _playerTransitionOriginIndex == index &&
        !_playerVisuallyCoversBrowsing;
  }

  bool _switchBrowsingViewImmediately(int index) {
    return widget.selectedIndex == widget.playerIndex ||
        (widget.playerTransitionActive && widget.selectedIndex == index);
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_visitedIndexes.contains(widget.homeIndex))
          _PersistentViewSlot(
            key: const ValueKey('home-view'),
            selected: _isBrowsingViewSelected(widget.homeIndex),
            keepVisible: _keepBrowsingViewVisible(widget.homeIndex),
            instantVisibilityChange: _switchBrowsingViewImmediately(
              widget.homeIndex,
            ),
            bottomPadding: widget.viewportBottomPadding,
            child: _homeContent.resolve(
              (
                widget.contentBottomPadding,
                widget.onOpenPlayer,
                widget.onAddRemoteTracksToPlaylist,
              ),
              () => _HomeView(
                bottomContentPadding: widget.contentBottomPadding,
                onOpenPlayer: widget.onOpenPlayer,
                onAddRemoteTracksToPlaylist: widget.onAddRemoteTracksToPlaylist,
              ),
            ),
          ),
        if (_visitedIndexes.contains(widget.searchIndex))
          _PersistentViewSlot(
            key: const ValueKey('search-view'),
            selected: _isBrowsingViewSelected(widget.searchIndex),
            keepVisible: _keepBrowsingViewVisible(widget.searchIndex),
            instantVisibilityChange: _switchBrowsingViewImmediately(
              widget.searchIndex,
            ),
            bottomPadding: widget.viewportBottomPadding,
            child: _searchContent.resolve(
              (
                widget.selectedIndex == widget.searchIndex,
                widget.contentBottomPadding,
                widget.onOpenPlayer,
                widget.onAddRemoteTracksToPlaylist,
              ),
              () => SearchView(
                active: widget.selectedIndex == widget.searchIndex,
                usesShellBackdrop: true,
                bottomContentPadding: widget.contentBottomPadding,
                onOpenPlayer: widget.onOpenPlayer,
                onAddToPlaylist: widget.onAddRemoteTracksToPlaylist,
              ),
            ),
          ),
        if (_visitedIndexes.contains(widget.localIndex))
          _PersistentViewSlot(
            key: const ValueKey('local-view'),
            selected: _isBrowsingViewSelected(widget.localIndex),
            keepVisible: _keepBrowsingViewVisible(widget.localIndex),
            instantVisibilityChange: _switchBrowsingViewImmediately(
              widget.localIndex,
            ),
            bottomPadding: widget.viewportBottomPadding,
            child: _localContent.resolve(
              (
                widget.contentBottomPadding,
                widget.onOpenPlayer,
                widget.localMusicNavigationController,
              ),
              () => LocalMusicPanel(
                bottomContentPadding: widget.contentBottomPadding,
                onOpenPlayer: widget.onOpenPlayer,
                navigationController: widget.localMusicNavigationController,
              ),
            ),
          ),
        if (_visitedIndexes.contains(widget.libraryIndex))
          _PersistentViewSlot(
            key: const ValueKey('library-view'),
            selected: _isBrowsingViewSelected(widget.libraryIndex),
            keepVisible: _keepBrowsingViewVisible(widget.libraryIndex),
            instantVisibilityChange: _switchBrowsingViewImmediately(
              widget.libraryIndex,
            ),
            bottomPadding: widget.viewportBottomPadding,
            child: _libraryContent.resolve(
              (
                widget.contentBottomPadding,
                widget.onOpenPlayer,
                widget.libraryNavigationController,
              ),
              () => LibraryPanel(
                bottomContentPadding: widget.contentBottomPadding,
                onOpenPlayer: widget.onOpenPlayer,
                navigationController: widget.libraryNavigationController,
              ),
            ),
          ),
        if (_visitedIndexes.contains(widget.settingsIndex))
          _PersistentViewSlot(
            key: const ValueKey('settings-view'),
            selected: _isBrowsingViewSelected(widget.settingsIndex),
            keepVisible: _keepBrowsingViewVisible(widget.settingsIndex),
            instantVisibilityChange: _switchBrowsingViewImmediately(
              widget.settingsIndex,
            ),
            bottomPadding: widget.viewportBottomPadding,
            child: _settingsContent.resolve(
              (
                widget.contentBottomPadding,
                widget.selectedIndex == widget.settingsIndex,
                widget.settingsNavigationController,
              ),
              () => SettingsPanel(
                bottomContentPadding: widget.contentBottomPadding,
                active: widget.selectedIndex == widget.settingsIndex,
                navigationController: widget.settingsNavigationController,
              ),
            ),
          ),
        // The player is the transition foreground. Keeping it last lets the
        // outgoing browsing view remain perfectly still underneath, just as
        // it does while the Lyrics route enters and leaves.
        if (_visitedIndexes.contains(widget.playerIndex))
          _PersistentViewSlot(
            key: const ValueKey('player-view'),
            selected: widget.selectedIndex == widget.playerIndex,
            bottomPadding: 0,
            transitionStyle: _PersistentViewTransitionStyle.player,
            transitionDuration: widget.playerTransitionDuration,
            reverseTransitionDuration: widget.playerReverseTransitionDuration,
            keepTickerEnabled: widget.playerTransitionActive,
            animateInitialEntry: !_playerWasInitialDestination,
            child: _MobilePlaybackSystemBars(
              playerVisible: true,
              regionKey: const ValueKey('player-status-bar-style'),
              child: PlayerPanel(
                active:
                    widget.selectedIndex == widget.playerIndex ||
                    widget.playerTransitionActive,
                onOpenSearch: widget.onOpenSearch,
                onCollapse: widget.onCollapsePlayer,
                // Keep the dark artwork backdrop scoped to the player. The
                // navigation and queue remain on the surrounding app theme.
                drawBackground: true,
                style: widget.playerStyle,
                artworkStyle: widget.playerArtworkStyle,
                animatedArtworkEnabled: widget.animatedArtworkEnabled,
                spotifyCanvasEnabled: widget.spotifyCanvasEnabled,
                appleAnimatedArtworkEnabled: widget.appleAnimatedArtworkEnabled,
                trackTransitionsEnabled:
                    widget.selectedIndex == widget.playerIndex ||
                    widget.playerTransitionActive,
              ),
            ),
          ),
      ],
    );
  }
}

/// Retains only the latest constructor configuration for one browsing page.
/// Reusing its widget skips parent-driven rebuilds during a tab transition;
/// provider, Theme and MediaQuery dependencies still notify its Element.
class _PersistentViewContentCache {
  Object? _configuration;
  Widget? _content;

  Widget resolve(Object configuration, Widget Function() create) {
    if (_content == null || _configuration != configuration) {
      _configuration = configuration;
      _content = create();
    }
    return _content!;
  }
}

enum _PersistentViewTransitionStyle { tab, player }

class _PersistentViewSlot extends StatefulWidget {
  const _PersistentViewSlot({
    required this.selected,
    required this.bottomPadding,
    required this.child,
    this.transitionStyle = _PersistentViewTransitionStyle.tab,
    this.transitionDuration,
    this.reverseTransitionDuration,
    this.keepTickerEnabled = false,
    this.animateInitialEntry = true,
    this.keepVisible = false,
    this.instantVisibilityChange = false,
    super.key,
  });

  final bool selected;
  final double bottomPadding;
  final Widget child;
  final _PersistentViewTransitionStyle transitionStyle;
  final Duration? transitionDuration;
  final Duration? reverseTransitionDuration;
  final bool keepTickerEnabled;
  final bool animateInitialEntry;
  final bool keepVisible;
  final bool instantVisibilityChange;

  @override
  State<_PersistentViewSlot> createState() => _PersistentViewSlotState();
}

class _PersistentViewSlotState extends State<_PersistentViewSlot> {
  bool _hasEntered = false;

  @override
  void initState() {
    super.initState();
    if (widget.selected) {
      // A player restored as the initial destination has no preceding shell
      // state to transition from. Mount it fully visible on its first frame.
      if (!widget.animateInitialEntry) {
        _hasEntered = true;
      } else {
        _scheduleEntryAnimation();
      }
    } else {
      _hasEntered = true;
    }
  }

  @override
  void didUpdateWidget(covariant _PersistentViewSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) {
      if (widget.instantVisibilityChange) {
        _hasEntered = true;
      } else if (!_hasEntered) {
        // Newly mounted destinations still need one hidden frame. A retained
        // destination is already resting at its hidden offset, so changing
        // its target immediately avoids adding a frame of input latency.
        _scheduleEntryAnimation();
      }
    }
  }

  void _scheduleEntryAnimation() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => _hasEntered = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final stableGlassTabGeometry =
        Theme.of(context).platform == TargetPlatform.android &&
        AppColors.surfaceBackgroundModeFor(context).isLiquidGlass;
    final duration = disableAnimations || widget.instantVisibilityChange
        ? Duration.zero
        : widget.transitionDuration ?? const Duration(milliseconds: 320);
    final reverseDuration = disableAnimations || widget.instantVisibilityChange
        ? Duration.zero
        : widget.reverseTransitionDuration ?? duration;
    final visible = widget.selected || widget.keepVisible;
    final entered = visible && (_hasEntered || disableAnimations);
    final playerTransition =
        widget.transitionStyle == _PersistentViewTransitionStyle.player;
    final tickerContent = TickerMode(
      enabled: widget.selected || widget.keepTickerEnabled,
      // Browsing pages keep their original safe viewport throughout player
      // transitions. The full player owns only its controls' inset, allowing
      // its artwork background to paint behind the system status bar.
      child: SafeArea(
        top: !playerTransition,
        left: false,
        right: false,
        bottom: false,
        child: widget.child,
      ),
    );
    final transitionedContent = playerTransition
        // Use exactly the same maintained-page motion as Lyrics: the artwork,
        // metadata, bars, and controls travel and fade as one surface.
        ? PlaybackPageVisibilityTransition(
            fadeKey: const ValueKey('player-view-fade-transition'),
            visible: entered,
            duration: duration,
            reverseDuration: reverseDuration,
            animateInitialEntry: widget.animateInitialEntry,
            slideKey: const ValueKey('player-view-slide-transition'),
            repaintBoundaryKey: const ValueKey('player-view-repaint-boundary'),
            child: tickerContent,
          )
        : AnimatedOpacity(
            opacity: entered ? 1 : 0,
            duration: duration,
            // A symmetric fade keeps the outgoing view visible while a newly
            // visited, data-heavy tab completes its first frame. An ease-out
            // here made both slots nearly transparent at once and produced a
            // brief dark flash on slower Android devices.
            curve: Curves.easeInOutCubic,
            child: AnimatedSlide(
              // Moving a backdrop by even a few pixels changes its intermediate
              // texture bounds every frame. A pure fade keeps Android's glass
              // captures reusable throughout the tab transition.
              offset: entered || stableGlassTabGeometry
                  ? Offset.zero
                  : const Offset(0.018, 0),
              duration: duration,
              curve: Curves.easeOutCubic,
              child: RepaintBoundary(child: tickerContent),
            ),
          );

    return Positioned.fill(
      child: Padding(
        padding: EdgeInsets.only(bottom: widget.bottomPadding),
        child: IgnorePointer(
          ignoring: !widget.selected,
          child: ExcludeFocus(
            excluding: !widget.selected,
            child: ExcludeSemantics(
              excluding: !widget.selected,
              child: transitionedContent,
            ),
          ),
        ),
      ),
    );
  }
}
