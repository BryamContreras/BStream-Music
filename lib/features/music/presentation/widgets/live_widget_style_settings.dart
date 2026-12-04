import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_theme.dart';
import '../providers/app_strings.dart';
import '../providers/live_widget_style.dart';
import 'live_overlay/live_banner_preview_components.dart';
import 'live_overlay/live_banner_preview_theme.dart';

export 'live_overlay/live_banner_preview_components.dart';
export 'live_overlay/live_banner_preview_theme.dart';

class LiveWidgetStyleSettings extends StatelessWidget {
  const LiveWidgetStyleSettings({
    required this.style,
    required this.accent,
    required this.strings,
    required this.onChanged,
    super.key,
  });

  final LiveWidgetStyle style;
  final AppAccent accent;
  final AppStrings strings;
  final Future<void> Function(LiveWidgetStyle) onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(strings.liveWidgetDescription),
        const SizedBox(height: 20),
        Text(
          strings.liveWidgetPreview,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: CustomPaint(
            painter: const LiveTransparencyGridPainter(),
            child: LiveWidgetPreview(
              key: const ValueKey('live-widget-preview'),
              style: style,
              accent: accent,
              strings: strings,
            ),
          ),
        ),
        const SizedBox(height: 20),
        for (final option in LiveWidgetStyle.values) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: AppColors.cardSurfaceFor(context),
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('live-widget-style-${option.code}'),
                selected: style == option,
                minVerticalPadding: 12,
                leading: Icon(
                  option == LiveWidgetStyle.wave
                      ? Icons.graphic_eq_rounded
                      : Icons.view_agenda_rounded,
                ),
                title: Text(strings.liveWidgetStyleLabel(option)),
                subtitle: Text(strings.liveWidgetStyleDescription(option)),
                trailing: Icon(
                  style == option
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  color: style == option ? accent.seedColor : null,
                ),
                onTap: () => onChanged(option),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Scales the browser-source layout as a whole so the sample stays legible
/// without inventing a different layout at narrow Settings widths.
class LiveWidgetPreview extends StatelessWidget {
  const LiveWidgetPreview({
    required this.style,
    required this.accent,
    required this.strings,
    this.previewTheme,
    super.key,
  });

  final LiveWidgetStyle style;
  final AppAccent accent;
  final AppStrings strings;
  final LiveBannerPreviewTheme? previewTheme;

  bool get _wave => style == LiveWidgetStyle.wave;

  double get _upcomingCoverSize => _wave ? 56 : 82;

  // Match the browser's content-driven cards: 11px padding and a 1px border
  // on each side. Its 78/104px CSS min-height does not include a smaller cover.
  double get _upcomingCardHeight => _upcomingCoverSize + 24;

  @override
  Widget build(BuildContext context) {
    final theme = previewTheme ?? LiveBannerPreviewTheme(accent: accent);
    final sampleTitle = strings.choose(
      'Tu canción favorita',
      'Your favorite song',
    );
    const sampleArtist = 'BStream Music';
    final height = (_wave ? 326 : 124) + _upcomingCardHeight * 2 + 22 + 56;
    return AspectRatio(
      aspectRatio: 1192 / height,
      child: IgnorePointer(
        // This is a scaled browser scene, not app text. Accessibility scaling
        // still applies to the Settings labels, but must not change its fixed
        // CSS-sized geometry independently of the covers and panels.
        child: MediaQuery.withNoTextScaling(
          child: FittedBox(
            child: SizedBox(
              width: 1192,
              height: height,
              child: DefaultTextStyle(
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'Roboto',
                  height: 1.2,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 28,
                  ),
                  child: Column(
                    children: [
                      if (_wave)
                        LiveWaveBannerCard(
                          theme: theme,
                          title: sampleTitle,
                          artist: sampleArtist,
                        )
                      else
                        LiveClassicBannerCard(
                          theme: theme,
                          strings: strings,
                          title: sampleTitle,
                          artist: sampleArtist,
                          current: true,
                          compactUpcoming: false,
                        ),
                      const SizedBox(height: 11),
                      LiveClassicBannerCard(
                        theme: theme,
                        strings: strings,
                        title: sampleTitle,
                        artist: sampleArtist,
                        current: false,
                        compactUpcoming: _wave,
                      ),
                      const SizedBox(height: 11),
                      LiveClassicBannerCard(
                        theme: theme,
                        strings: strings,
                        title: sampleTitle,
                        artist: sampleArtist,
                        current: false,
                        compactUpcoming: _wave,
                        pending: true,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
