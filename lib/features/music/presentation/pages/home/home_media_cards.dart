part of '../home_page.dart';

class _RecommendedTrackCard extends StatelessWidget {
  const _RecommendedTrackCard({
    required this.track,
    required this.width,
    required this.onTap,
    this.localArtworkSource,
    this.fallbackArtworkSource,
  });

  final TrackInfo track;
  final String? localArtworkSource;
  final String? fallbackArtworkSource;
  final double width;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final track = this.track;
    final remoteArtworkSource =
        fallbackArtworkSource ??
        _firstHomeArtworkSource([
          track.thumbnailUrl,
          track.catalogThumbnailUrl,
        ]);
    return SizedBox(
      key: ValueKey('home-recommendation-${track.id}'),
      width: width,
      child: Material(
        color: AppColors.homeCardSurfaceFor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appCardRadius),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(appCardRadius),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _HomeArtwork(
                  source: localArtworkSource ?? remoteArtworkSource,
                  fallbackSource: localArtworkSource == null
                      ? null
                      : remoteArtworkSource,
                  surfaceKey: ValueKey(
                    'home-recommendation-artwork-${track.id}',
                  ),
                ),
                const SizedBox(height: 8),
                MarqueeText(
                  track.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  track.artist,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecommendedArtistCard extends ConsumerWidget {
  const _RecommendedArtistCard({
    required this.artist,
    required this.width,
    required this.onTap,
  });

  final HomeRecommendationArtist artist;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final artworkExtent = width - 16;
    final suppliedThumbnail = artist.thumbnailUrl?.trim();
    final profileRequest = (
      artistBrowseId: artist.browseId,
      artistName: artist.name,
      artistThumbnailUrl: suppliedThumbnail == null || suppliedThumbnail.isEmpty
          ? null
          : suppliedThumbnail,
    );
    // A few fallback artists can arrive after Home's bounded enrichment
    // window. Resolve only visible missing portraits now; this same provider
    // response is reused if the user opens the artist profile.
    final progressiveThumbnail =
        suppliedThumbnail == null || suppliedThumbnail.isEmpty
        ? ref
              .watch(artistProfileProvider(profileRequest))
              .value
              ?.artist
              .thumbnailUrl
        : suppliedThumbnail;
    return SizedBox(
      key: ValueKey('home-artist-${artist.browseId}'),
      width: width,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(appCardRadius),
        child: Semantics(
          button: true,
          label: artist.name,
          child: InkWell(
            key: ValueKey('home-artist-open-${artist.browseId}'),
            borderRadius: BorderRadius.circular(appCardRadius),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Column(
                children: [
                  ClipOval(
                    key: ValueKey('home-artist-artwork-${artist.browseId}'),
                    child: SizedBox.square(
                      dimension: artworkExtent,
                      child: SourceImage(
                        source: progressiveThumbnail,
                        cacheWidth: 384,
                        fallback: ColoredBox(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Icon(
                            Icons.person_rounded,
                            size: artworkExtent * 0.42,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    artist.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecommendedCollectionCard extends StatelessWidget {
  const _RecommendedCollectionCard({
    required this.collection,
    required this.strings,
    required this.width,
    required this.onOpenPlayer,
    required this.onAddRemoteTracksToPlaylist,
  });

  final HomeRecommendationCollection collection;
  final AppStrings strings;
  final double width;
  final VoidCallback onOpenPlayer;
  final AddRemoteTracksToPlaylist onAddRemoteTracksToPlaylist;

  @override
  Widget build(BuildContext context) {
    final collection = this.collection;
    final theme = Theme.of(context);
    final rawSubtitle = collection.subtitle?.trim();
    final subtitle = rawSubtitle == null || rawSubtitle.isEmpty
        ? _collectionKindLabel(collection, strings)
        : rawSubtitle;
    return SizedBox(
      key: ValueKey('home-collection-${collection.browseId}'),
      width: width,
      child: Material(
        color: AppColors.homeCardSurfaceFor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appCardRadius),
        ),
        child: Semantics(
          button: true,
          label: strings.openCollection(collection.title),
          child: InkWell(
            key: ValueKey('home-collection-open-${collection.browseId}'),
            borderRadius: BorderRadius.circular(appCardRadius),
            onTap: () => _openCollection(context, subtitle),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Stack(
                    children: [
                      _HomeArtwork(
                        source: collection.thumbnailUrl,
                        surfaceKey: ValueKey(
                          'home-collection-artwork-${collection.browseId}',
                        ),
                      ),
                      Positioned(
                        right: 7,
                        bottom: 7,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.surface.withValues(alpha: 0.88),
                            shape: BoxShape.circle,
                          ),
                          child: const Padding(
                            padding: EdgeInsets.all(7),
                            child: Icon(Icons.chevron_right_rounded, size: 20),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  MarqueeText(
                    collection.title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openCollection(BuildContext context, String subtitle) {
    final kind = _collectionKindLabel(collection, strings);
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => RemoteCollectionDetailPage(
          title: collection.title,
          subtitle: subtitle,
          artworkSource: collection.thumbnailUrl,
          metadata: subtitle == kind ? const [] : [kind],
          queueSourceId: 'home-collection:${collection.browseId}',
          tracksProvider: collection.isAlbum
              ? homeAlbumTracksProvider(collection.browseId)
              : homeCollectionTracksProvider(collection.browseId),
          preferCollectionArtworkForTracks: collection.isAlbum,
          emptyMessage: strings.homeCollectionEmpty,
          errorMessage: strings.homeCollectionLoadError,
          onOpenPlayer: onOpenPlayer,
          onAddToPlaylist: onAddRemoteTracksToPlaylist,
        ),
      ),
    );
  }

  String _collectionKindLabel(
    HomeRecommendationCollection collection,
    AppStrings strings,
  ) {
    return switch (collection.kind) {
      HomeRecommendationCollectionKind.mix => strings.mix,
      HomeRecommendationCollectionKind.playlist => strings.playlist,
      HomeRecommendationCollectionKind.album => strings.album,
    };
  }
}

class _RecentTrackCard extends ConsumerWidget {
  const _RecentTrackCard({
    required this.track,
    required this.width,
    required this.onTap,
  });

  final LocalTrack track;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isFavorite = ref.watch(
      favoriteTrackIdsProvider.select((ids) => ids.contains(track.id)),
    );
    return SizedBox(
      key: const ValueKey('home-recent-card'),
      width: width,
      child: Material(
        color: AppColors.homeCardSurfaceFor(context),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appCardRadius),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(appCardRadius),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    _HomeArtwork(
                      source: track.thumbnailPath ?? track.thumbnailUrl,
                      surfaceKey: ValueKey('home-recent-artwork-${track.id}'),
                    ),
                    if (isFavorite)
                      const Positioned(
                        top: 2,
                        right: 2,
                        child: FavoriteStarBadge(iconSize: 18),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                MarqueeText(
                  track.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  track.artist,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeArtwork extends StatelessWidget {
  const _HomeArtwork({
    required this.source,
    required this.surfaceKey,
    this.fallbackSource,
  });

  final String? source;
  final String? fallbackSource;
  final Key surfaceKey;

  @override
  Widget build(BuildContext context) {
    return _HomeArtworkFrame(
      surfaceKey: surfaceKey,
      child: ProportionalArtwork(
        source: source,
        fallbackSource: fallbackSource,
        cacheWidth: 512,
        fallback: const _HomeImageFallback(icon: Icons.music_note_rounded),
      ),
    );
  }
}

class _HomeArtworkFrame extends StatelessWidget {
  const _HomeArtworkFrame({required this.surfaceKey, required this.child});

  final Key surfaceKey;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      key: surfaceKey,
      aspectRatio: 1,
      child: ClipRRect(borderRadius: BorderRadius.circular(8), child: child),
    );
  }
}

class _HomeImageFallback extends StatelessWidget {
  const _HomeImageFallback({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Icon(
        icon,
        size: 28,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _HomeEmptyText extends StatelessWidget {
  const _HomeEmptyText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Text(
        text,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _HomeLoadingShelf extends StatelessWidget {
  const _HomeLoadingShelf();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 110,
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

String? _firstHomeArtworkSource(Iterable<String?> candidates) {
  for (final candidate in candidates) {
    final normalized = candidate?.trim();
    if (normalized != null && normalized.isNotEmpty) {
      return normalized;
    }
  }
  return null;
}

double _homeShelfHeight(
  BuildContext context, {
  required double cardWidth,
  required double minimumHeight,
}) {
  final theme = Theme.of(context);
  final textHeight =
      _singleLineTextHeight(
        context,
        theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w800),
      ) +
      _singleLineTextHeight(context, theme.textTheme.bodySmall);
  final artworkExtent = cardWidth - 16;
  final requiredHeight = 16 + artworkExtent + 8 + 2 + textHeight;
  // Leave a little breathing room for Flutter's actual font metrics and
  // accessibility scaling. Fredoka's line box can be a few pixels taller than
  // TextPainter's measured glyph height, which otherwise clips the last row.
  return math.max(minimumHeight, requiredHeight.ceilToDouble() + 8);
}

double _singleLineTextHeight(BuildContext context, TextStyle? style) {
  final painter = TextPainter(
    text: TextSpan(text: 'Ag', style: style),
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final height = painter.height;
  painter.dispose();
  return height;
}
