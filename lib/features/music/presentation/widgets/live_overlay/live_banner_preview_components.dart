import 'dart:ui';

import 'package:flutter/material.dart';

import '../../providers/app_strings.dart';
import 'live_banner_preview_theme.dart';

/// Rounded artwork thumbnail used across LIVE banner preview cards.
class LiveBannerArtwork extends StatelessWidget {
  const LiveBannerArtwork({
    required this.size,
    this.assetPath = 'assets/icons/bstream_icon.png',
    super.key,
  });

  final double size;
  final String assetPath;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size > 120 ? 14 : 10),
      child: Image.asset(
        assetPath,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
      ),
    );
  }
}

/// Title and artist column shared by classic and wave banner cards.
class LiveBannerMetadata extends StatelessWidget {
  const LiveBannerMetadata({
    required this.title,
    required this.artist,
    required this.titleSize,
    required this.artistSize,
    this.artistGap = 5,
    super.key,
  });

  final String title;
  final String artist;
  final double titleSize;
  final double artistSize;
  final double artistGap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: titleSize, fontWeight: FontWeight.w800),
        ),
        SizedBox(height: artistGap),
        Text(
          artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: artistSize, color: Colors.white70),
        ),
      ],
    );
  }
}

/// Accent gradient playback progress rail for LIVE banner previews.
class LiveBannerProgressBar extends StatelessWidget {
  const LiveBannerProgressBar({
    required this.height,
    required this.theme,
    this.progress = .58,
    super.key,
  });

  final double height;
  final LiveBannerPreviewTheme theme;
  final double progress;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: Container(
        height: height,
        color: theme.accentDark.withValues(alpha: theme.progressTrackOpacity),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: progress,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(height / 2),
              gradient: LinearGradient(
                colors: [theme.accentDark, theme.accentSeed],
              ),
            ),
            child: SizedBox(height: height),
          ),
        ),
      ),
    );
  }
}

/// Wave-style current track banner with blurred artwork panel and waveform bar.
class LiveWaveBannerCard extends StatelessWidget {
  const LiveWaveBannerCard({
    required this.theme,
    required this.title,
    required this.artist,
    this.elapsedText = '02:42',
    this.durationText = '04:38',
    super.key,
  });

  final LiveBannerPreviewTheme theme;
  final String title;
  final String artist;
  final String elapsedText;
  final String durationText;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            const LiveBannerArtwork(size: 290),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(
                      theme.wavePanelCornerRadius,
                    ),
                    child: SizedBox(
                      height: 180,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(color: theme.wavePanelColor),
                          ImageFiltered(
                            imageFilter: ImageFilter.blur(
                              sigmaX: theme.waveBackdropBlurSigma,
                              sigmaY: theme.waveBackdropBlurSigma,
                            ),
                            child: Opacity(
                              opacity: theme.waveBackdropOpacity,
                              child: const LiveBannerArtwork(size: 180),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 28),
                            child: LiveBannerMetadata(
                              title: title,
                              artist: artist,
                              titleSize: 46,
                              artistSize: 32,
                              artistGap: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    height: 92,
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    decoration: BoxDecoration(
                      color: theme.wavePanelColor,
                      borderRadius: BorderRadius.circular(
                        theme.wavePanelCornerRadius,
                      ),
                    ),
                    child: Row(
                      children: [
                        Text(
                          elapsedText,
                          style: TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w800,
                            color: theme.accentSeed,
                          ),
                        ),
                        const SizedBox(width: 28),
                        Expanded(
                          child: CustomPaint(
                            size: const Size(double.infinity, 58),
                            painter: LiveWavePreviewPainter(theme.accentSeed),
                          ),
                        ),
                        const SizedBox(width: 28),
                        Text(
                          durationText,
                          style: TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w800,
                            color: theme.accentSeed,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        LiveBannerProgressBar(height: 18, theme: theme),
      ],
    );
  }
}

/// Classic horizontal banner card used for current or queued tracks.
class LiveClassicBannerCard extends StatelessWidget {
  const LiveClassicBannerCard({
    required this.theme,
    required this.strings,
    required this.title,
    required this.artist,
    required this.current,
    required this.compactUpcoming,
    this.pending = false,
    this.elapsedText = '02:42',
    this.durationText = '04:38',
    super.key,
  });

  final LiveBannerPreviewTheme theme;
  final AppStrings strings;
  final String title;
  final String artist;
  final bool current;
  final bool compactUpcoming;
  final bool pending;
  final String elapsedText;
  final String durationText;

  double get _coverSize => current ? 100.0 : (compactUpcoming ? 56.0 : 82.0);
  double get _height => current ? 124.0 : _coverSize + 24.0;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: _height,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(
          current ? theme.currentCornerRadius : theme.classicCornerRadius,
        ),
        border: Border.all(
          color: theme.accentSeed.withValues(alpha: theme.cardBorderOpacity),
        ),
        gradient: LinearGradient(
          colors: [
            Color.lerp(theme.cardSurfaceColor, theme.accentDark, .4)!,
            theme.cardSecondaryColor,
          ],
        ),
      ),
      child: Row(
        children: [
          LiveBannerArtwork(size: _coverSize),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                LiveBannerMetadata(
                  title: title,
                  artist: artist,
                  titleSize: current ? 26 : (compactUpcoming ? 22 : 25),
                  artistSize: current ? 18 : (compactUpcoming ? 16 : 19),
                  artistGap: current ? 3 : 5,
                ),
                if (current) ...[
                  const SizedBox(height: 9),
                  LiveBannerProgressBar(height: 7, theme: theme),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        elapsedText,
                        style: const TextStyle(fontSize: 14, height: 1),
                      ),
                      Text(
                        durationText,
                        style: const TextStyle(fontSize: 14, height: 1),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (pending) ...[
            const SizedBox(width: 16),
            Text(
              strings.liveOverlayLoading,
              style: TextStyle(
                color: theme.accentSeed,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Renders the static equalizer waveform bars inside [LiveWaveBannerCard].
class LiveWavePreviewPainter extends CustomPainter {
  const LiveWavePreviewPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const heights = [
      .32,
      .22,
      .55,
      .84,
      .62,
      .94,
      .46,
      .7,
      .88,
      .98,
      .4,
      .7,
      .8,
      .36,
      .5,
      .62,
      .3,
    ];
    final cell = size.width / heights.length;
    final paint = Paint()..color = color;
    for (var index = 0; index < heights.length; index++) {
      final height = size.height * heights[index];
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            cell * index + cell * .3,
            (size.height - height) / 2,
            cell * .4,
            height,
          ),
          const Radius.circular(6),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(LiveWavePreviewPainter oldDelegate) =>
      color != oldDelegate.color;
}

/// Renders a dark transparency checkerboard behind LIVE banner previews.
class LiveTransparencyGridPainter extends CustomPainter {
  const LiveTransparencyGridPainter({
    this.cellSize = 12.0,
    this.evenColor = const Color(0xFF25282E),
    this.oddColor = const Color(0xFF30333B),
  });

  final double cellSize;
  final Color evenColor;
  final Color oddColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var row = 0; row < (size.height / cellSize).ceil(); row++) {
      for (var column = 0; column < (size.width / cellSize).ceil(); column++) {
        paint.color = (row + column).isEven ? evenColor : oddColor;
        canvas.drawRect(
          Rect.fromLTWH(column * cellSize, row * cellSize, cellSize, cellSize),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(LiveTransparencyGridPainter oldDelegate) =>
      cellSize != oldDelegate.cellSize ||
      evenColor != oldDelegate.evenColor ||
      oddColor != oldDelegate.oddColor;
}
