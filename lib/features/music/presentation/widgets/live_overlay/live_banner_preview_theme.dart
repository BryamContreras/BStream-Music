import 'package:flutter/material.dart';

import '../../../../../core/theme/app_theme.dart';

/// Customizable visual tokens for Flutter-rendered LIVE banner previews.
///
/// Mirrors the CSS custom properties and visual effects in
/// `LiveOverlayThemeTokens` and `LiveOverlayCssEffects` so Settings previews
/// and the live browser overlay stay visually aligned.
class LiveBannerPreviewTheme {
  const LiveBannerPreviewTheme({
    required this.accent,
    this.cardSurfaceColor = const Color(0xE8131820),
    this.cardSecondaryColor = const Color(0xE8161B24),
    this.wavePanelColor = const Color(0xDC131820),
    this.waveBackdropBlurSigma = 24,
    this.waveBackdropOpacity = .32,
    this.cardBorderOpacity = .30,
    this.classicCornerRadius = 12,
    this.currentCornerRadius = 14,
    this.wavePanelCornerRadius = 20,
    this.progressTrackOpacity = .42,
  });

  final AppAccent accent;
  final Color cardSurfaceColor;
  final Color cardSecondaryColor;
  final Color wavePanelColor;
  final double waveBackdropBlurSigma;
  final double waveBackdropOpacity;
  final double cardBorderOpacity;
  final double classicCornerRadius;
  final double currentCornerRadius;
  final double wavePanelCornerRadius;
  final double progressTrackOpacity;

  Color get accentSeed => accent.seedColor;
  Color get accentDark => accent.darkColor;

  LiveBannerPreviewTheme copyWith({
    AppAccent? accent,
    Color? cardSurfaceColor,
    Color? cardSecondaryColor,
    Color? wavePanelColor,
    double? waveBackdropBlurSigma,
    double? waveBackdropOpacity,
    double? cardBorderOpacity,
    double? classicCornerRadius,
    double? currentCornerRadius,
    double? wavePanelCornerRadius,
    double? progressTrackOpacity,
  }) {
    return LiveBannerPreviewTheme(
      accent: accent ?? this.accent,
      cardSurfaceColor: cardSurfaceColor ?? this.cardSurfaceColor,
      cardSecondaryColor: cardSecondaryColor ?? this.cardSecondaryColor,
      wavePanelColor: wavePanelColor ?? this.wavePanelColor,
      waveBackdropBlurSigma:
          waveBackdropBlurSigma ?? this.waveBackdropBlurSigma,
      waveBackdropOpacity: waveBackdropOpacity ?? this.waveBackdropOpacity,
      cardBorderOpacity: cardBorderOpacity ?? this.cardBorderOpacity,
      classicCornerRadius: classicCornerRadius ?? this.classicCornerRadius,
      currentCornerRadius: currentCornerRadius ?? this.currentCornerRadius,
      wavePanelCornerRadius:
          wavePanelCornerRadius ?? this.wavePanelCornerRadius,
      progressTrackOpacity: progressTrackOpacity ?? this.progressTrackOpacity,
    );
  }
}
