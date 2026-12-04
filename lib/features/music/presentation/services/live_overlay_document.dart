/// Self-contained document served by the local LIVE overlay server.
///
/// The page deliberately has no canvas/background color: browser sources can
/// composite the cards directly over a scene without chroma keying.
///
/// The overlay frontend is factorized into modular theme, CSS effect, banner
/// style, script, and document builder classes under `live_overlay/` so
/// banners and CSS effects can be customized independently.
library;

import 'live_overlay/live_overlay_document_builder.dart';
import 'live_overlay/live_overlay_theme.dart';

export 'live_overlay/live_overlay_document_builder.dart';
export 'live_overlay/live_overlay_scripts.dart';
export 'live_overlay/live_overlay_styles.dart';
export 'live_overlay/live_overlay_theme.dart';

const liveOverlayDefaultLayout = LiveOverlayBannerLayout();
const liveOverlayCanvasWidth = 1280;
const liveOverlayCanvasHeight = 760;

/// Builds a customizable LIVE overlay HTML document from modular theme,
/// banner layout, stylesheet, and script components.
String buildLiveOverlayHtml({
  LiveOverlayDocumentConfig config = const LiveOverlayDocumentConfig(),
}) => LiveOverlayDocumentBuilder(config: config).build();

/// Default transparent LIVE overlay HTML document.
final String liveOverlayHtml = buildLiveOverlayHtml();
