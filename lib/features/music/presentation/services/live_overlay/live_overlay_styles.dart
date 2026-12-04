/// Composable CSS component classes for the LIVE overlay banners and visual
/// effects.
library;

import 'live_overlay_theme.dart';

/// Abstract contract for an independent stylesheet section in the LIVE overlay.
abstract class LiveOverlayStyleSection {
  const LiveOverlayStyleSection();

  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  });
}

/// Base viewport, transparency, typography, and queue container rules.
class LiveOverlayBaseStyles extends LiveOverlayStyleSection {
  const LiveOverlayBaseStyles();

  @override
  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  }) =>
      '''${theme.renderRootBlock()}

    * { box-sizing: border-box; }

    html, body {
      width: 100%;
      min-height: 100%;
      margin: 0;
      overflow: hidden;
      background: transparent !important;
    }

    body {
      font-family: ${theme.fontFamily};
      color: var(--text);
      text-rendering: geometricPrecision;
    }

    #overlay {
      position: relative;
      width: min(${layout.maxOverlayWidthPx}px, calc(100vw - 40px));
      margin: 28px auto;
      filter: ${effects.overlayDropShadow};
    }

    #queue {
      position: relative;
      display: grid;
      gap: ${layout.queueGapPx}px;
    }

    #queue:empty { display: none; }''';
}

/// Classic queue and current-track banner card CSS rules.
class LiveOverlayTrackBannerStyles extends LiveOverlayStyleSection {
  const LiveOverlayTrackBannerStyles();

  @override
  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  }) =>
      '''    .track {
      position: relative;
      display: grid;
      grid-template-columns: 94px minmax(0, 1fr);
      align-items: center;
      min-height: ${layout.cardMinHeightPx}px;
      padding: 11px 20px 11px 11px;
      margin-inline: 10px;
      overflow: hidden;
      isolation: isolate;
      border: 1px solid rgba(255, 255, 255, .14);
      border-color: color-mix(in srgb, var(--accent) 20%, transparent);
      border-radius: ${layout.cardBorderRadiusPx}px;
      background: transparent;
      box-shadow: ${effects.cardShadow};
      will-change: transform, opacity;
    }

    .track::before {
      content: "";
      position: absolute;
      z-index: 0;
      inset: 0;
      border-radius: inherit;
      background: var(--card-soft);
      background:
        linear-gradient(115deg,
          color-mix(in srgb, var(--accent-dark) 42%, #111722 58%),
          color-mix(in srgb, var(--card-soft) 94%, var(--accent) 6%));
      opacity: var(--card-background-opacity);
      pointer-events: none;
    }

    .track > .artwork,
    .track > .details,
    .track > .status {
      position: relative;
      z-index: 1;
    }

    .track.has-status {
      grid-template-columns: 94px minmax(0, 1fr) 116px;
    }

    .track.current {
      grid-template-columns: 112px minmax(0, 1fr);
      min-height: ${layout.currentCardMinHeightPx}px;
      padding: 11px 20px 11px 11px;
      margin-inline: 10px;
      border-radius: ${layout.currentCardBorderRadiusPx}px;
      border-color: color-mix(in srgb, var(--accent) 38%, transparent);
      background: transparent;
      box-shadow: ${effects.currentCardShadow};
    }

    .track.current::before {
      background: var(--card);
      background:
        radial-gradient(circle at 12% 20%,
          color-mix(in srgb, var(--accent) 19%, transparent),
          transparent 43%),
        linear-gradient(115deg,
          color-mix(in srgb, var(--accent-dark) 58%, #111722 42%),
          color-mix(in srgb, var(--card) 92%, var(--accent) 8%));
      opacity: var(--current-card-background-opacity);
    }

    .track.current::after {
      content: "";
      position: absolute;
      z-index: 2;
      inset: 0 auto 0 0;
      width: ${layout.accentStripWidthPx}px;
      background: linear-gradient(180deg, var(--accent), var(--accent-dark));
    }

    .artwork {
      position: relative;
      width: ${layout.artworkSizePx}px;
      height: ${layout.artworkSizePx}px;
      overflow: hidden;
      border-radius: 10px;
      background: #252b35;
      background:
        linear-gradient(145deg,
          color-mix(in srgb, var(--accent) 36%, #252b35),
          color-mix(in srgb, var(--accent-dark) 48%, #10141b));
      box-shadow: ${effects.artworkShadow};
    }

    .current .artwork {
      width: ${layout.currentArtworkSizePx}px;
      height: ${layout.currentArtworkSizePx}px;
      border-radius: 12px;
    }

    .artwork img {
      display: block;
      width: 100%;
      height: 100%;
      object-fit: cover;
    }

    .artwork img.pending-artwork {
      position: absolute;
      inset: 0;
    }

    .artwork.fallback::after {
      content: "♪";
      display: grid;
      width: 100%;
      height: 100%;
      place-items: center;
      color: rgba(255, 255, 255, .88);
      font-size: 25px;
      font-weight: 800;
    }

    .details {
      min-width: 0;
      padding-left: 2px;
    }

    .title-row {
      display: flex;
      max-width: 100%;
      min-width: 0;
      align-items: center;
      gap: 10px;
    }

    .title-logo {
      display: none;
      width: 30px;
      height: 30px;
      flex: 0 0 30px;
      object-fit: contain;
      border-radius: 7px;
      filter: drop-shadow(0 2px 5px rgba(0, 0, 0, .28));
    }

    .track.current.is-playing .title-logo {
      display: block;
    }

    .title, .artist {
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }

    .title {
      min-width: 0;
      flex: 1 1 auto;
      font-size: 25px;
      line-height: 1.2;
      font-weight: 800;
      letter-spacing: -.015em;
      text-shadow: 0 1px 4px rgba(0, 0, 0, .3);
    }

    .current .title { font-size: 26px; }

    .artist {
      margin-top: 5px;
      color: var(--muted);
      font-size: 19px;
      line-height: 1.2;
      font-weight: 550;
    }

    .current .artist {
      margin-top: 3px;
      font-size: 18px;
    }

    .status {
      justify-self: end;
      min-width: 102px;
      padding: 7px 14px;
      border: 1px solid color-mix(in srgb, var(--accent) 22%, transparent);
      border-radius: 8px;
      background: #263040;
      background: color-mix(in srgb, var(--accent-dark) 62%, #101722);
      color: var(--accent);
      color: color-mix(in srgb, var(--accent) 82%, white);
      font-size: 13px;
      font-weight: 850;
      letter-spacing: .035em;
      text-align: center;
    }

    .progress {
      position: relative;
      height: 7px;
      overflow: hidden;
      border-radius: 4px;
      background: rgba(255, 255, 255, .16);
      box-shadow: inset 0 1px 2px rgba(0, 0, 0, .22);
    }

    .progress > span {
      display: block;
      width: 0;
      height: 100%;
      border-radius: inherit;
      background: linear-gradient(90deg, var(--accent-dark), var(--accent));
      box-shadow: 0 0 ${effects.progressGlowBlurPx}px color-mix(in srgb, var(--accent) 55%, transparent);
      transition: width ${effects.progressTransitionMs}ms linear;
    }

    .playback { margin-top: 9px; }

    .time-row {
      display: flex;
      justify-content: space-between;
      gap: 16px;
      margin-top: 4px;
      color: var(--muted);
      font-size: 14px;
      line-height: 1;
      font-weight: 650;
      font-variant-numeric: tabular-nums;
    }

    .waveform { display: none; }''';
}

/// Wave banner layout, blurred artwork backdrop effect, and animated equalizer.
class LiveOverlayWaveBannerStyles extends LiveOverlayStyleSection {
  const LiveOverlayWaveBannerStyles();

  @override
  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  }) =>
      '''    /* The scene behind this layout is transparent. Only the two panels have
       their own fill; the cover and full-width rail remain independent. */
    #overlay[data-style="wave"] .track.current {
      align-items: stretch;
      grid-template-columns: 290px minmax(0, 1fr);
      grid-template-rows: 180px 92px 18px;
      gap: 18px 24px;
      min-height: 0;
      padding: 0;
      overflow: visible;
      border: 0;
      border-radius: 0;
      box-shadow: none;
    }

    #overlay[data-style="wave"] .track.current::before,
    #overlay[data-style="wave"] .track.current::after { display: none; }

    #overlay[data-style="wave"] .current .artwork {
      grid-column: 1;
      grid-row: 1 / 3;
      width: 100%;
      height: 100%;
      border-radius: 14px;
    }

    #overlay[data-style="wave"] .current .details {
      grid-column: 2;
      grid-row: 1;
      display: flex;
      flex-direction: column;
      justify-content: center;
      min-height: 0;
      padding: 22px 28px;
      overflow: hidden;
      isolation: isolate;
      border-radius: 20px;
      background: rgba(19, 24, 32, .86);
      box-shadow: inset 0 1px 0 rgba(255, 255, 255, .08);
    }

    #overlay[data-style="wave"] .current .details::before {
      content: "";
      position: absolute;
      z-index: 0;
      inset: -28px;
      background-image: var(--artwork-image, none);
      background-size: cover;
      background-position: center;
      opacity: ${effects.waveBackdropOpacity};
      filter: blur(${effects.waveBackdropBlurPx}px) brightness(${effects.waveBackdropBrightness});
      pointer-events: none;
    }

    #overlay[data-style="wave"] .current .title-row,
    #overlay[data-style="wave"] .current .artist { position: relative; z-index: 1; }
    #overlay[data-style="wave"] .current .title-logo { display: none; }
    #overlay[data-style="wave"] .current .title { font-size: 46px; }
    #overlay[data-style="wave"] .current .artist { font-size: 32px; margin-top: 12px; }
    #overlay[data-style="wave"] .current .playback { display: contents; }

    #overlay[data-style="wave"] .current .time-row {
      grid-column: 2;
      grid-row: 2;
      align-items: center;
      gap: 28px;
      margin: 0;
      padding: 14px 28px;
      border-radius: 20px;
      background: rgba(19, 24, 32, .86);
      color: var(--accent);
      color: color-mix(in srgb, var(--accent) 76%, white);
      font-size: 34px;
      font-weight: 800;
    }

    #overlay[data-style="wave"] .elapsed,
    #overlay[data-style="wave"] .duration { flex: 0 0 auto; }

    #overlay[data-style="wave"] .current .progress {
      grid-column: 1 / -1;
      grid-row: 3;
      height: 18px;
      border-radius: 9px;
      background: color-mix(in srgb, var(--accent-dark) 42%, rgba(0, 0, 0, .6));
    }

    #overlay[data-style="wave"] .waveform {
      display: flex;
      flex: 1 1 0;
      align-items: center;
      justify-content: space-between;
      min-width: 0;
      height: 58px;
      gap: 6px;
    }

    .wave-bar {
      flex: 0 1 11px;
      min-width: 2px;
      border-radius: 6px;
      background: var(--accent);
      animation: live-wave ${effects.waveAnimationDurationMs}ms ease-in-out infinite alternate;
      animation-delay: var(--delay, 0ms);
      animation-play-state: paused;
    }

    .current.is-playing .wave-bar { animation-play-state: running; }
    .page-hidden .current.is-playing .wave-bar { animation-play-state: paused; }

    @keyframes live-wave {
      0%, 100% { transform: scaleY(.45); }
      45% { transform: scaleY(1); }
      75% { transform: scaleY(.7); }
    }

    #overlay[data-style="wave"] .track:not(.current) {
      grid-template-columns: 72px minmax(0, 1fr);
      min-height: 78px;
    }
    #overlay[data-style="wave"] .track:not(.current).has-status {
      grid-template-columns: 72px minmax(0, 1fr) 116px;
    }
    #overlay[data-style="wave"] .track:not(.current) .artwork { width: 56px; height: 56px; }
    #overlay[data-style="wave"] .track:not(.current) .title { font-size: 22px; }
    #overlay[data-style="wave"] .track:not(.current) .artist { font-size: 16px; }''';
}

/// Responsive breakpoints and reduced-motion accessibility overrides.
class LiveOverlayResponsiveStyles extends LiveOverlayStyleSection {
  const LiveOverlayResponsiveStyles();

  @override
  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  }) => r'''    @media (max-width: 560px) {
      #overlay { width: calc(100vw - 24px); margin: 12px auto; }
      #queue { gap: 7px; }
      .track { border-radius: 13px; }
      .track:not(.current) { grid-template-columns: 72px minmax(0, 1fr); }
      .track.current { grid-template-columns: 92px minmax(0, 1fr); }
      .track:not(.current) .artwork { width: 62px; height: 62px; }
      .status { display: none; }
      .current .artwork { width: 78px; height: 78px; }
      .title-row { gap: 8px; }
      .title-logo { width: 24px; height: 24px; flex-basis: 24px; }
      .current .title { font-size: 21px; }
    }

    @media (prefers-reduced-motion: reduce) {
      .progress > span { transition: none; }
      .wave-bar { animation: none; }
    }

    @media (max-width: 900px) {
      #overlay[data-style="wave"] .track.current {
        grid-template-columns: 190px minmax(0, 1fr);
        grid-template-rows: 116px 60px 14px;
        gap: 14px 16px;
      }
      #overlay[data-style="wave"] .current .details { padding: 16px 20px; }
      #overlay[data-style="wave"] .current .title { font-size: 28px; }
      #overlay[data-style="wave"] .current .artist { font-size: 20px; margin-top: 8px; }
      #overlay[data-style="wave"] .current .time-row { padding: 10px 20px; font-size: 24px; gap: 16px; }
      #overlay[data-style="wave"] .waveform { height: 38px; gap: 4px; }
      #overlay[data-style="wave"] .current .progress { height: 14px; }
    }

    @media (max-width: 560px) {
      #overlay[data-style="wave"] .track.current {
        grid-template-columns: 130px minmax(0, 1fr);
        grid-template-rows: 76px 44px 10px;
        gap: 10px 12px;
        margin-inline: 0;
      }
      #overlay[data-style="wave"] .current .details { padding: 10px 12px; border-radius: 12px; }
      #overlay[data-style="wave"] .current .title { font-size: 18px; }
      #overlay[data-style="wave"] .current .artist { font-size: 14px; margin-top: 6px; }
      #overlay[data-style="wave"] .current .time-row { padding: 8px 12px; font-size: 16px; gap: 10px; border-radius: 12px; }
      #overlay[data-style="wave"] .waveform { height: 28px; gap: 2px; }
      #overlay[data-style="wave"] .current .progress { height: 10px; }
      #overlay[data-style="wave"] .track:not(.current) { margin-inline: 0; }
    }

    @media (max-width: 400px) {
      #overlay[data-style="wave"] .track.current {
        grid-template-columns: 96px minmax(0, 1fr);
        grid-template-rows: 54px 34px 8px;
        gap: 8px 10px;
      }
      #overlay[data-style="wave"] .current .details { padding: 8px; }
      #overlay[data-style="wave"] .current .title { font-size: 16px; }
      #overlay[data-style="wave"] .current .artist { font-size: 12px; margin-top: 4px; }
      #overlay[data-style="wave"] .current .time-row { padding: 6px 8px; font-size: 14px; gap: 6px; }
      #overlay[data-style="wave"] .waveform { height: 22px; gap: 1px; }
      #overlay[data-style="wave"] .wave-bar { min-width: 1px; }
      #overlay[data-style="wave"] .current .progress { height: 8px; }
    }''';
}

/// Composes multiple [LiveOverlayStyleSection] chunks and optional custom CSS
/// into a single stylesheet string.
class LiveOverlayStylesheet {
  const LiveOverlayStylesheet({this.sections = defaultSections});

  static const List<LiveOverlayStyleSection> defaultSections =
      <LiveOverlayStyleSection>[
        LiveOverlayBaseStyles(),
        LiveOverlayTrackBannerStyles(),
        LiveOverlayWaveBannerStyles(),
        LiveOverlayResponsiveStyles(),
      ];

  final List<LiveOverlayStyleSection> sections;

  String render({
    required LiveOverlayThemeTokens theme,
    required LiveOverlayCssEffects effects,
    required LiveOverlayBannerLayout layout,
  }) {
    final buffer = StringBuffer();
    for (var index = 0; index < sections.length; index++) {
      if (index > 0) buffer.writeln('\n');
      buffer.write(
        sections[index].render(theme: theme, effects: effects, layout: layout),
      );
    }
    final extra = effects.customCss.trim();
    if (extra.isNotEmpty) {
      buffer
        ..writeln('\n')
        ..write('    /* Custom CSS overrides */\n')
        ..write(extra);
    }
    return buffer.toString();
  }
}
