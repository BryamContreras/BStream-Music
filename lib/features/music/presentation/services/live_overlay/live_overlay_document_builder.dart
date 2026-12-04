/// Composes the transparent LIVE browser overlay document from modular theme,
/// banner layout, stylesheet, and client script components.
library;

import 'live_overlay_scripts.dart';
import 'live_overlay_styles.dart';
import 'live_overlay_theme.dart';

/// Full configuration bundle for constructing a LIVE overlay HTML document.
class LiveOverlayDocumentConfig {
  const LiveOverlayDocumentConfig({
    this.title = 'BStream LIVE',
    this.defaultLocale = 'zh-TW',
    this.theme = const LiveOverlayThemeTokens(),
    this.effects = const LiveOverlayCssEffects(),
    this.layout = const LiveOverlayBannerLayout(),
    this.stylesheet = const LiveOverlayStylesheet(),
    this.localizationScript = const LiveOverlayLocalizationScript(),
    this.bannerDomScript = const LiveOverlayBannerDomScript(),
    this.motionScript = const LiveOverlayMotionScript(),
    this.socketScript = const LiveOverlaySocketScript(),
  });

  final String title;
  final String defaultLocale;
  final LiveOverlayThemeTokens theme;
  final LiveOverlayCssEffects effects;
  final LiveOverlayBannerLayout layout;
  final LiveOverlayStylesheet stylesheet;
  final LiveOverlayLocalizationScript localizationScript;
  final LiveOverlayBannerDomScript bannerDomScript;
  final LiveOverlayMotionScript motionScript;
  final LiveOverlaySocketScript socketScript;

  LiveOverlayDocumentConfig copyWith({
    String? title,
    String? defaultLocale,
    LiveOverlayThemeTokens? theme,
    LiveOverlayCssEffects? effects,
    LiveOverlayBannerLayout? layout,
    LiveOverlayStylesheet? stylesheet,
    LiveOverlayLocalizationScript? localizationScript,
    LiveOverlayBannerDomScript? bannerDomScript,
    LiveOverlayMotionScript? motionScript,
    LiveOverlaySocketScript? socketScript,
  }) {
    return LiveOverlayDocumentConfig(
      title: title ?? this.title,
      defaultLocale: defaultLocale ?? this.defaultLocale,
      theme: theme ?? this.theme,
      effects: effects ?? this.effects,
      layout: layout ?? this.layout,
      stylesheet: stylesheet ?? this.stylesheet,
      localizationScript: localizationScript ?? this.localizationScript,
      bannerDomScript: bannerDomScript ?? this.bannerDomScript,
      motionScript: motionScript ?? this.motionScript,
      socketScript: socketScript ?? this.socketScript,
    );
  }
}

/// Assembles the self-contained HTML, CSS, and JS document served by the local
/// LIVE overlay server.
class LiveOverlayDocumentBuilder {
  const LiveOverlayDocumentBuilder({
    this.config = const LiveOverlayDocumentConfig(),
  });

  final LiveOverlayDocumentConfig config;

  String buildStylesheet() => config.stylesheet.render(
    theme: config.theme,
    effects: config.effects,
    layout: config.layout,
  );

  String buildBodyMarkup() => '''  <main id="overlay">
    <section id="queue" aria-live="polite"></section>
  </main>''';

  String buildScript() =>
      '''    (() => {
      const queue = document.getElementById('queue');
      const overlay = document.getElementById('overlay');
      let overlayStyle = 'classic';
      let retry = 0;
      let socket;
      let reconnectTimer;
      let socketGeneration = 0;
      let lastLayoutSignature = '';
      const cardsByKey = new Map();
      const leavingCards = new Map();
      const reducedMotion = window.matchMedia(
        '(prefers-reduced-motion: reduce)');
      const updateVisibility = () => document.documentElement.classList.toggle(
        'page-hidden', document.hidden);
      document.addEventListener('visibilitychange', updateVisibility);
      updateVisibility();

${config.localizationScript.render()}

${config.bannerDomScript.render(config.effects)}

${config.motionScript.render(config.effects)}

${config.socketScript.render(theme: config.theme, layout: config.layout)}
    })();''';

  String build() =>
      '''<!doctype html>
<html lang="${config.defaultLocale}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>${config.title}</title>
  <style>
${buildStylesheet()}
  </style>
</head>
<body>
${buildBodyMarkup()}
  <script>
${buildScript()}
  </script>
</body>
</html>
''';
}
