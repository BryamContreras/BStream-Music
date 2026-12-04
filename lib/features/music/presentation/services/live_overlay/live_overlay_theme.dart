/// Configurable visual tokens, CSS effects, and banner geometry for the
/// transparent LIVE browser overlay.
library;

/// Color, typography, and surface tokens emitted as CSS custom properties on
/// `:root`.
class LiveOverlayThemeTokens {
  const LiveOverlayThemeTokens({
    this.accentColor = '#f5f7f5',
    this.accentDarkColor = '#59615c',
    this.cardColor = 'rgb(19, 24, 32)',
    this.cardSoftColor = 'rgb(22, 27, 36)',
    this.cardBackgroundOpacity = '.88',
    this.currentCardBackgroundOpacity = '.92',
    this.textColor = '#fff',
    this.mutedTextColor = 'rgba(255, 255, 255, .72)',
    this.fontFamily =
        'Inter, Roboto, "Noto Sans TC", "PingFang TC", "Microsoft JhengHei", "Segoe UI", sans-serif',
  });

  final String accentColor;
  final String accentDarkColor;
  final String cardColor;
  final String cardSoftColor;
  final String cardBackgroundOpacity;
  final String currentCardBackgroundOpacity;
  final String textColor;
  final String mutedTextColor;
  final String fontFamily;

  LiveOverlayThemeTokens copyWith({
    String? accentColor,
    String? accentDarkColor,
    String? cardColor,
    String? cardSoftColor,
    String? cardBackgroundOpacity,
    String? currentCardBackgroundOpacity,
    String? textColor,
    String? mutedTextColor,
    String? fontFamily,
  }) {
    return LiveOverlayThemeTokens(
      accentColor: accentColor ?? this.accentColor,
      accentDarkColor: accentDarkColor ?? this.accentDarkColor,
      cardColor: cardColor ?? this.cardColor,
      cardSoftColor: cardSoftColor ?? this.cardSoftColor,
      cardBackgroundOpacity:
          cardBackgroundOpacity ?? this.cardBackgroundOpacity,
      currentCardBackgroundOpacity:
          currentCardBackgroundOpacity ?? this.currentCardBackgroundOpacity,
      textColor: textColor ?? this.textColor,
      mutedTextColor: mutedTextColor ?? this.mutedTextColor,
      fontFamily: fontFamily ?? this.fontFamily,
    );
  }

  /// Renders the `:root` CSS variable declaration block.
  String renderRootBlock() =>
      '''    :root {
      color-scheme: dark;
      --accent: $accentColor;
      --accent-dark: $accentDarkColor;
      --card: $cardColor;
      --card-soft: $cardSoftColor;
      --card-background-opacity: $cardBackgroundOpacity;
      --current-card-background-opacity: $currentCardBackgroundOpacity;
      --text: $textColor;
      --muted: $mutedTextColor;
    }''';
}

/// Configurable CSS visual effects and motion timings for the LIVE banners.
class LiveOverlayCssEffects {
  const LiveOverlayCssEffects({
    this.overlayDropShadow = 'drop-shadow(0 12px 22px rgba(0, 0, 0, .30))',
    this.cardShadow =
        'inset 0 1px 0 rgba(255, 255, 255, .08), 0 6px 16px rgba(0, 0, 0, .18)',
    this.currentCardShadow =
        'inset 0 1px 0 rgba(255, 255, 255, .12), 0 10px 24px rgba(0, 0, 0, .26)',
    this.artworkShadow = '0 4px 12px rgba(0, 0, 0, .28)',
    this.progressGlowBlurPx = 10,
    this.progressTransitionMs = 420,
    this.waveBackdropBlurPx = 24,
    this.waveBackdropBrightness = '.65',
    this.waveBackdropOpacity = '.64',
    this.waveAnimationDurationMs = 1200,
    this.artworkCrossfadeDurationMs = 220,
    this.exitAnimationDurationMs = 280,
    this.moveAnimationDurationMs = 420,
    this.entryAnimationDurationMs = 320,
    this.customCss = '',
  });

  final String overlayDropShadow;
  final String cardShadow;
  final String currentCardShadow;
  final String artworkShadow;
  final int progressGlowBlurPx;
  final int progressTransitionMs;
  final int waveBackdropBlurPx;
  final String waveBackdropBrightness;
  final String waveBackdropOpacity;
  final int waveAnimationDurationMs;
  final int artworkCrossfadeDurationMs;
  final int exitAnimationDurationMs;
  final int moveAnimationDurationMs;
  final int entryAnimationDurationMs;

  /// Optional CSS appended after all built-in banner rules for custom skins.
  final String customCss;

  LiveOverlayCssEffects copyWith({
    String? overlayDropShadow,
    String? cardShadow,
    String? currentCardShadow,
    String? artworkShadow,
    int? progressGlowBlurPx,
    int? progressTransitionMs,
    int? waveBackdropBlurPx,
    String? waveBackdropBrightness,
    String? waveBackdropOpacity,
    int? waveAnimationDurationMs,
    int? artworkCrossfadeDurationMs,
    int? exitAnimationDurationMs,
    int? moveAnimationDurationMs,
    int? entryAnimationDurationMs,
    String? customCss,
  }) {
    return LiveOverlayCssEffects(
      overlayDropShadow: overlayDropShadow ?? this.overlayDropShadow,
      cardShadow: cardShadow ?? this.cardShadow,
      currentCardShadow: currentCardShadow ?? this.currentCardShadow,
      artworkShadow: artworkShadow ?? this.artworkShadow,
      progressGlowBlurPx: progressGlowBlurPx ?? this.progressGlowBlurPx,
      progressTransitionMs: progressTransitionMs ?? this.progressTransitionMs,
      waveBackdropBlurPx: waveBackdropBlurPx ?? this.waveBackdropBlurPx,
      waveBackdropBrightness:
          waveBackdropBrightness ?? this.waveBackdropBrightness,
      waveBackdropOpacity: waveBackdropOpacity ?? this.waveBackdropOpacity,
      waveAnimationDurationMs:
          waveAnimationDurationMs ?? this.waveAnimationDurationMs,
      artworkCrossfadeDurationMs:
          artworkCrossfadeDurationMs ?? this.artworkCrossfadeDurationMs,
      exitAnimationDurationMs:
          exitAnimationDurationMs ?? this.exitAnimationDurationMs,
      moveAnimationDurationMs:
          moveAnimationDurationMs ?? this.moveAnimationDurationMs,
      entryAnimationDurationMs:
          entryAnimationDurationMs ?? this.entryAnimationDurationMs,
      customCss: customCss ?? this.customCss,
    );
  }
}

/// Dimensions and spacing tokens shared across classic and wave banner layouts.
class LiveOverlayBannerLayout {
  const LiveOverlayBannerLayout({
    this.canvasWidth = 1280,
    this.canvasHeight = 760,
    this.maxOverlayWidthPx = 1192,
    this.queueGapPx = 11,
    this.cardBorderRadiusPx = 12,
    this.currentCardBorderRadiusPx = 14,
    this.cardMinHeightPx = 104,
    this.currentCardMinHeightPx = 124,
    this.artworkSizePx = 82,
    this.currentArtworkSizePx = 100,
    this.accentStripWidthPx = 4,
    this.maxVisibleItems = 5,
  });

  final int canvasWidth;
  final int canvasHeight;
  final int maxOverlayWidthPx;
  final int queueGapPx;
  final int cardBorderRadiusPx;
  final int currentCardBorderRadiusPx;
  final int cardMinHeightPx;
  final int currentCardMinHeightPx;
  final int artworkSizePx;
  final int currentArtworkSizePx;
  final int accentStripWidthPx;
  final int maxVisibleItems;

  LiveOverlayBannerLayout copyWith({
    int? canvasWidth,
    int? canvasHeight,
    int? maxOverlayWidthPx,
    int? queueGapPx,
    int? cardBorderRadiusPx,
    int? currentCardBorderRadiusPx,
    int? cardMinHeightPx,
    int? currentCardMinHeightPx,
    int? artworkSizePx,
    int? currentArtworkSizePx,
    int? accentStripWidthPx,
    int? maxVisibleItems,
  }) {
    return LiveOverlayBannerLayout(
      canvasWidth: canvasWidth ?? this.canvasWidth,
      canvasHeight: canvasHeight ?? this.canvasHeight,
      maxOverlayWidthPx: maxOverlayWidthPx ?? this.maxOverlayWidthPx,
      queueGapPx: queueGapPx ?? this.queueGapPx,
      cardBorderRadiusPx: cardBorderRadiusPx ?? this.cardBorderRadiusPx,
      currentCardBorderRadiusPx:
          currentCardBorderRadiusPx ?? this.currentCardBorderRadiusPx,
      cardMinHeightPx: cardMinHeightPx ?? this.cardMinHeightPx,
      currentCardMinHeightPx:
          currentCardMinHeightPx ?? this.currentCardMinHeightPx,
      artworkSizePx: artworkSizePx ?? this.artworkSizePx,
      currentArtworkSizePx: currentArtworkSizePx ?? this.currentArtworkSizePx,
      accentStripWidthPx: accentStripWidthPx ?? this.accentStripWidthPx,
      maxVisibleItems: maxVisibleItems ?? this.maxVisibleItems,
    );
  }
}
