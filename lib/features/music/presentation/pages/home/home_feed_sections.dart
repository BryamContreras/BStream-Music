part of '../home_page.dart';

class _HomeView extends ConsumerWidget {
  const _HomeView({
    required this.bottomContentPadding,
    required this.onOpenPlayer,
    required this.onAddRemoteTracksToPlaylist,
  });

  final double bottomContentPadding;
  final VoidCallback onOpenPlayer;
  final AddRemoteTracksToPlaylist onAddRemoteTracksToPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final compactViewport = MediaQuery.sizeOf(context).width < 700;
    final strings = ref.watch(appStringsProvider);
    final history = ref.watch(historyProvider);
    final hasHistory = history.value?.isNotEmpty ?? false;
    final recommendationsState = ref.watch(homeRecommendationsProvider);
    final recommendations =
        (recommendationsState.value ?? const <HomeRecommendationSection>[])
            .where((section) => !_isHomeMixSection(section, strings))
            .toList(growable: false);
    final hasPersonalizedContinue = recommendations.any(
      (section) => section.isContinueListening,
    );
    final showLegacyHistory = hasHistory && !hasPersonalizedContinue;
    final localTrackIndex = ref.watch(localTrackIndexProvider);

    return ScrolledUnderTabFrame(
      surfaceKey: const ValueKey('home-tab-header-surface'),
      header: Row(
        children: [
          Expanded(
            child: Text(
              key: const ValueKey('home-tab-title'),
              'BStream Music',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: appTabTitleStyle(context),
            ),
          ),
          SizedBox.square(
            dimension: 48,
            child: IconButton(
              key: const ValueKey('home-recommendations-refresh'),
              tooltip: strings.refreshHomeRecommendations,
              onPressed: recommendationsState.isLoading
                  ? null
                  : () => unawaited(
                      ref.read(homeRecommendationsProvider.notifier).refresh(),
                    ),
              iconSize: 30,
              padding: const EdgeInsets.all(6),
              icon: recommendationsState.isLoading
                  ? SizedBox.square(
                      dimension: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        semanticsLabel: strings.refreshingHomeRecommendations,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
          ),
          SizedBox.square(
            dimension: 48,
            child: YouTubeMusicAccountButton(strings: strings),
          ),
        ],
      ),
      // A compact viewport only needs a few shelves ahead. Retaining almost
      // another full screen of offstage artwork multiplies image/row work
      // while music is playing and the user scrolls through recommendations.
      scrollCacheExtent: compactViewport
          ? const ScrollCacheExtent.pixels(600)
          : const ScrollCacheExtent.pixels(900),
      slivers: [
        if (showLegacyHistory)
          SliverToBoxAdapter(
            child: _HomeRecentSection(
              history: history,
              strings: strings,
              onTrackSelected: (track, queue) {
                final playFuture = ref
                    .read(playerControllerProvider.notifier)
                    .playFromHistory(track, fallbackQueue: queue);
                onOpenPlayer();
                unawaited(playFuture);
              },
            ),
          ),
        if (recommendations.isNotEmpty && showLegacyHistory)
          const SliverToBoxAdapter(child: SizedBox(height: 12)),
        if (recommendationsState.isLoading && recommendations.isEmpty)
          SliverToBoxAdapter(
            child: HomeLoadingContent(
              key: const ValueKey('home-loading-content'),
              label: strings.loadingHomeRecommendations,
            ),
          ),
        for (final section in recommendations)
          SliverToBoxAdapter(
            child: _HomeRemoteRecommendationSection(
              section: section,
              localTrackIndex: localTrackIndex,
              onOpenPlayer: onOpenPlayer,
              onAddRemoteTracksToPlaylist: onAddRemoteTracksToPlaylist,
            ),
          ),
        SliverToBoxAdapter(
          child: SizedBox(
            key: const ValueKey('home-scroll-bottom-reserve'),
            height: math.max(96, bottomContentPadding + 20),
          ),
        ),
      ],
    );
  }
}

class _HomeRemoteRecommendationSection extends ConsumerWidget {
  const _HomeRemoteRecommendationSection({
    required this.section,
    required this.localTrackIndex,
    required this.onOpenPlayer,
    required this.onAddRemoteTracksToPlaylist,
  });

  final HomeRecommendationSection section;
  final LocalTrackIndex localTrackIndex;
  final VoidCallback onOpenPlayer;
  final AddRemoteTracksToPlaylist onAddRemoteTracksToPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expandedCards = MediaQuery.sizeOf(context).width >= 700;
    final strings = ref.watch(appStringsProvider);
    final artistOnly = section.items.every(
      (item) => item is HomeRecommendationArtistItem,
    );
    final cardWidth = artistOnly
        ? (expandedCards ? 156.0 : 132.0)
        : (expandedCards ? 196.0 : 164.0);
    return _HomeSection(
      key: ValueKey('home-recommendations-section-${section.title}'),
      title: section.title,
      child: SizedBox(
        key: ValueKey('home-recommendations-shelf-${section.title}'),
        height: _homeShelfHeight(
          context,
          cardWidth: cardWidth,
          minimumHeight: artistOnly
              ? (expandedCards ? 196 : 172)
              : (expandedCards ? 238 : 208),
        ),
        child: HorizontalShelfScroll(
          child: ListView.separated(
            // Keep several cards ready for a fling without mounting nearly an
            // entire twelve-item shelf on a narrow phone.
            scrollCacheExtent: expandedCards
                ? const ScrollCacheExtent.pixels(760)
                : const ScrollCacheExtent.pixels(480),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            scrollDirection: Axis.horizontal,
            itemCount: section.items.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (context, index) {
              final item = section.items[index];
              return switch (item) {
                HomeRecommendationTrackItem() => _trackCard(
                  item,
                  ref,
                  width: cardWidth,
                ),
                HomeRecommendationCollectionItem(:final collection) =>
                  _RecommendedCollectionCard(
                    collection: collection,
                    strings: strings,
                    width: cardWidth,
                    onOpenPlayer: onOpenPlayer,
                    onAddRemoteTracksToPlaylist: onAddRemoteTracksToPlaylist,
                  ),
                HomeRecommendationArtistItem(:final artist) =>
                  _RecommendedArtistCard(
                    artist: artist,
                    width: cardWidth,
                    onTap: () {
                      final request = (
                        artistBrowseId: artist.browseId,
                        artistName: artist.name,
                        artistThumbnailUrl: artist.thumbnailUrl,
                      );
                      // Start the browse request before the route transition;
                      // the short-lived provider cache lets the destination
                      // attach to the same in-flight operation.
                      unawaited(
                        ref
                            .read(artistProfileProvider(request).future)
                            .then<void>(
                              (_) {},
                              onError: (Object _, StackTrace _) {},
                            ),
                      );
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => ArtistProfilePage(
                            artistBrowseId: artist.browseId,
                            artistName: artist.name,
                            artistThumbnailUrl: artist.thumbnailUrl,
                            seedVideoId: artist.seedVideoId,
                            onOpenPlayer: onOpenPlayer,
                          ),
                        ),
                      );
                    },
                  ),
              };
            },
          ),
        ),
      ),
    );
  }

  Widget _trackCard(
    HomeRecommendationTrackItem item,
    WidgetRef ref, {
    required double width,
  }) {
    // Resolve the local entry once per mounted card. The cover, fallback and
    // tap handler all refer to the same library snapshot.
    final localTrack = _localTrackForRecommendation(item);
    return _RecommendedTrackCard(
      track: item.track,
      localArtworkSource: _firstHomeArtworkSource([localTrack?.thumbnailPath]),
      fallbackArtworkSource: _fallbackArtworkSourceForRecommendation(
        item,
        localTrack,
      ),
      width: width,
      onTap: _trackTap(item, ref, localTrack: localTrack),
    );
  }

  VoidCallback? _trackTap(
    HomeRecommendationTrackItem selected,
    WidgetRef ref, {
    required LocalTrack? localTrack,
  }) {
    if (section.personalizedKind != null) {
      final selectedPlayback = RecommendationPlaybackItem(
        track: selected.track,
        localTrack: localTrack,
      );
      final sourceId =
          section.queueSourceId ??
          'personalized-home:${section.personalizedKind!.name}';
      return () {
        // Scrolling only needs artwork and a callback. Constructing this
        // complete queue per visible card repeatedly scanned every shelf item
        // and the local library even when no song was selected.
        final recommendationQueue = section.items
            .whereType<HomeRecommendationTrackItem>()
            .map(
              (item) => RecommendationPlaybackItem(
                track: item.track,
                localTrack: _localTrackForRecommendation(item),
              ),
            )
            .toList(growable: false);
        final player = ref.read(playerControllerProvider.notifier);
        RecommendationQueueExtender? queueExtender;
        final service = ref.read(youtubeMusicSearchProvider);
        final seedVideoId = _radioSeedVideoId(
          selectedPlayback,
          recommendationQueue,
        );
        if (service is YouTubeMusicRelated && seedVideoId != null) {
          queueExtender = buildRelatedRadioQueueExtender(
            related: service as YouTubeMusicRelated,
            seedVideoId: seedVideoId,
            initialQueue: recommendationQueue,
          );
        } else if (service is YouTubeMusicRelated &&
            section.isContinueListening) {
          queueExtender = buildMetadataRelatedRadioQueueExtender(
            search: service,
            related: service as YouTubeMusicRelated,
            selected: selectedPlayback,
            initialQueue: recommendationQueue,
          );
        }
        final playFuture = player.playRecommendation(
          selectedPlayback,
          queue: recommendationQueue,
          queueSourceId: sourceId,
          queueExtender: queueExtender,
        );
        onOpenPlayer();
        unawaited(playFuture);
      };
    }
    if (localTrack != null) {
      return () {
        final localQueue = section.items
            .whereType<HomeRecommendationTrackItem>()
            .map(_localTrackForRecommendation)
            .whereType<LocalTrack>()
            .toList(growable: false);
        final playFuture = ref
            .read(playerControllerProvider.notifier)
            .playLocal(
              localTrack,
              queue: localQueue,
              useNativeQueue: false,
              queueSourceId: section.queueSourceId,
            );
        onOpenPlayer();
        unawaited(playFuture);
      };
    }
    if (selected.track.url.trim().isEmpty) {
      return null;
    }
    return () {
      final remoteQueue = section.items
          .whereType<HomeRecommendationTrackItem>()
          .map((item) => item.track)
          .where((track) => track.url.trim().isNotEmpty)
          .toList(growable: false);
      final playFuture = ref
          .read(playerControllerProvider.notifier)
          .playRemote(
            selected.track,
            queue: remoteQueue,
            queueSourceId: section.queueSourceId,
          );
      onOpenPlayer();
      unawaited(playFuture);
    };
  }

  String? _radioSeedVideoId(
    RecommendationPlaybackItem selected,
    List<RecommendationPlaybackItem> queue,
  ) {
    final selectedSeed = relatedRadioVideoId(selected);
    if (selectedSeed != null || !section.isContinueListening) {
      return selectedSeed;
    }

    // Continue can mix imported local files and catalog songs. An imported
    // selection must not disable radio for the entire queue. Use the nearest
    // linked song, preferring the next one at the same distance, while the
    // selected local file remains the item that actually starts playback.
    final selectedIndex = queue.indexWhere(
      (item) => item.track.id == selected.track.id,
    );
    if (selectedIndex < 0) return null;
    for (var distance = 1; distance < queue.length; distance++) {
      for (final index in [
        selectedIndex + distance,
        selectedIndex - distance,
      ]) {
        if (index < 0 || index >= queue.length) continue;
        final seed = relatedRadioVideoId(queue[index]);
        if (seed != null) return seed;
      }
    }
    return null;
  }

  LocalTrack? _localTrackForRecommendation(HomeRecommendationTrackItem item) {
    return localTrackIndex.firstMatching(
      localId: item.localTrackId,
      sourceId: item.track.id,
    );
  }

  String? _fallbackArtworkSourceForRecommendation(
    HomeRecommendationTrackItem item,
    LocalTrack? localTrack,
  ) {
    return _firstHomeArtworkSource([
      localTrack?.thumbnailUrl,
      localTrack?.catalogThumbnailUrl,
      item.track.thumbnailUrl,
      item.track.catalogThumbnailUrl,
    ]);
  }
}

bool _isHomeMixSection(HomeRecommendationSection section, AppStrings strings) {
  if (section.personalizedKind == PersonalizedSectionKind.mixes) {
    return true;
  }
  final normalizedTitle = section.title.trim().toLowerCase();
  final yourMixesTitles = <String>{
    strings.yourMixes.trim().toLowerCase(),
    'tus mixes',
    'your mixes',
  };
  return yourMixesTitles.contains(normalizedTitle) &&
      section.items.isNotEmpty &&
      section.items.every(
        (item) =>
            item is HomeRecommendationCollectionItem && item.collection.isMix,
      );
}

class _HomeRecentSection extends StatelessWidget {
  const _HomeRecentSection({
    required this.history,
    required this.strings,
    required this.onTrackSelected,
  });

  final AsyncValue<List<LocalTrack>> history;
  final AppStrings strings;
  final void Function(LocalTrack track, List<LocalTrack> queue) onTrackSelected;

  @override
  Widget build(BuildContext context) {
    final expandedCards = MediaQuery.sizeOf(context).width >= 700;
    final cardWidth = expandedCards ? 196.0 : 164.0;
    return _HomeSection(
      title: strings.recentlyPlayed,
      child: history.when(
        data: (items) {
          final tracks = items.take(10).toList(growable: false);
          if (tracks.isEmpty) {
            return _HomeEmptyText(strings.noRecentSongs);
          }
          return SizedBox(
            key: const ValueKey('home-recent-shelf'),
            height: _homeShelfHeight(
              context,
              cardWidth: cardWidth,
              minimumHeight: expandedCards ? 238 : 208,
            ),
            child: HorizontalShelfScroll(
              child: ListView.separated(
                scrollCacheExtent: expandedCards
                    ? const ScrollCacheExtent.pixels(760)
                    : const ScrollCacheExtent.pixels(480),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                scrollDirection: Axis.horizontal,
                itemCount: tracks.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (context, index) {
                  final track = tracks[index];
                  return _RecentTrackCard(
                    track: track,
                    width: cardWidth,
                    onTap: () => onTrackSelected(track, tracks),
                  );
                },
              ),
            ),
          );
        },
        loading: () => const _HomeLoadingShelf(),
        error: (error, _) => _HomeEmptyText(error.toString()),
      ),
    );
  }
}

class _HomeSection extends StatelessWidget {
  const _HomeSection({super.key, required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: appTabFirstSectionTopGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: appTabTitleHorizontalPadding,
            ),
            child: AppSectionTitle(
              title,
              key: ValueKey('home-section-title-$title'),
            ),
          ),
          const SizedBox(height: appSectionTitleGap),
          child,
        ],
      ),
    );
  }
}
