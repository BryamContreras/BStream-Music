part of '../home_page.dart';

class _ShellVisibilityTransition extends StatelessWidget {
  const _ShellVisibilityTransition({
    required this.visible,
    required this.duration,
    required this.child,
    this.suspended = false,
    this.hiddenTranslation = const Offset(0, 0.08),
    this.hiddenScale = 1,
    this.clipKey,
    this.opacityKey,
    this.translationKey,
    this.scaleKey,
    this.preserveBackdropMaterial = false,
    this.fixedHorizontalClipWidth,
    this.clipTopOutset = 0,
    super.key,
  });

  final bool visible;
  final Duration duration;
  final Widget child;
  // Native IME resizing must not carry the chrome up the screen. Offstage
  // retains playback/navigation state without painting or ticking it.
  final bool suspended;
  final Offset hiddenTranslation;
  final double hiddenScale;
  final Key? clipKey;
  final Key? opacityKey;
  final Key? translationKey;
  final Key? scaleKey;
  final bool preserveBackdropMaterial;
  final double? fixedHorizontalClipWidth;
  final double clipTopOutset;

  @override
  Widget build(BuildContext context) {
    return _KeyboardChromeTransition(
      hidden: suspended,
      disableAnimations: duration == Duration.zero,
      child: ExcludeFocus(
        excluding: !visible || suspended,
        child: IgnorePointer(
          ignoring: !visible || suspended,
          child: ExcludeSemantics(
            excluding: !visible || suspended,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: visible ? 1 : 0),
              duration: duration,
              curve: visible ? Curves.easeOutCubic : Curves.easeInCubic,
              builder: (context, value, child) {
                final scale = lerpDouble(hiddenScale, 1, value)!;
                final movingChild = FractionalTranslation(
                  key: translationKey,
                  translation: Offset.lerp(
                    hiddenTranslation,
                    Offset.zero,
                    value,
                  )!,
                  child: Transform.scale(
                    key: scaleKey,
                    scaleX: scale,
                    // A live backdrop must keep its physical height. Scaling it
                    // vertically stretches the captured pixels and flattens the
                    // rim while the sheet is moving.
                    scaleY: preserveBackdropMaterial ? 1 : scale,
                    alignment: Alignment.bottomCenter,
                    // Keep every visible exit frame (and the live material)
                    // unchanged. Once the sheet has completely left its clip,
                    // its retained marquee/progress clocks must not request
                    // frames behind the full player. This does not mute any
                    // browsing text that is visible underneath Liquid Glass.
                    child: TickerMode(
                      enabled: visible || value > 0,
                      child: child!,
                    ),
                  ),
                );
                return ClipRect(
                  key: clipKey,
                  clipper:
                      fixedHorizontalClipWidth == null && clipTopOutset == 0
                      ? null
                      : _ShellBoundsClipper(
                          fixedHorizontalClipWidth,
                          topOutset: clipTopOutset,
                        ),
                  // Keep Liquid Glass out of an Opacity save layer: fading the
                  // complete BackdropFilter also fades its sampled background and
                  // makes the material look like a flat overlay. Its full-height
                  // translation exits through this clip instead. Other surface
                  // modes retain their established fade.
                  child: preserveBackdropMaterial
                      ? KeyedSubtree(key: opacityKey, child: movingChild)
                      : Opacity(
                          key: opacityKey,
                          opacity:
                              1 -
                              math.pow(1 - value.clamp(0.0, 1.0), 3).toDouble(),
                          child: movingChild,
                        ),
                );
              },
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _KeyboardChromeTransition extends StatelessWidget {
  const _KeyboardChromeTransition({
    required this.hidden,
    required this.disableAnimations,
    required this.child,
  });

  final bool hidden;
  final bool disableAnimations;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: hidden ? 0 : 1),
    duration: disableAnimations
        ? Duration.zero
        : Duration(milliseconds: hidden ? 80 : 100),
    curve: Curves.easeOutCubic,
    child: child,
    builder: (context, value, child) => Offstage(
      offstage: hidden && value == 0,
      child: TickerMode(
        enabled: !hidden || value > 0,
        // Scaffold follows the IME insets. Keep the exiting chrome at the
        // screen bottom, behind the keyboard, during its short fade out.
        // Read the view directly: Scaffold removes the body's MediaQuery insets.
        child: Transform.translate(
          key: const ValueKey('keyboard-chrome-position'),
          offset: Offset(
            0,
            hidden
                ? View.of(context).viewInsets.bottom /
                      View.of(context).devicePixelRatio
                : 0,
          ),
          child: Opacity(
            key: const ValueKey('keyboard-chrome-opacity'),
            opacity: value,
            child: Transform.scale(
              key: const ValueKey('keyboard-chrome-scale'),
              scale: lerpDouble(0.98, 1, value)!,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _ShellBoundsClipper extends CustomClipper<Rect> {
  const _ShellBoundsClipper(this.width, {this.topOutset = 0});

  final double? width;
  final double topOutset;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(
    (size.width - (width ?? size.width)) / 2,
    -topOutset,
    width ?? size.width,
    size.height + topOutset,
  );

  @override
  bool shouldReclip(_ShellBoundsClipper oldClipper) =>
      width != oldClipper.width || topOutset != oldClipper.topOutset;
}
