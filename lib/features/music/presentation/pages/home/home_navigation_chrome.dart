part of '../home_page.dart';

class _AppDestination {
  const _AppDestination({
    required this.index,
    required this.icon,
    required this.label,
  });

  final int index;
  final IconData icon;
  final String label;
}

class _BottomNavigation extends StatelessWidget {
  const _BottomNavigation({
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.onExpandLiquidNavigation,
    required this.destinations,
    required this.detachedSearchDestination,
    required this.liquidGlass,
    required this.liquidCollapsed,
    required this.backdropGroupKey,
    required this.backdropMotion,
    required this.transitionDuration,
    required this.glassyCompact,
    required this.systemBottomInset,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final VoidCallback onExpandLiquidNavigation;
  final List<_AppDestination> destinations;
  final _AppDestination? detachedSearchDestination;
  final bool liquidGlass;
  final bool liquidCollapsed;
  final BackdropKey backdropGroupKey;
  final ValueListenable<bool> backdropMotion;
  final Duration transitionDuration;
  final bool glassyCompact;
  final double systemBottomInset;

  static double baseHeight({required bool glassyCompact}) =>
      glassyCompact ? 72.0 : 78.0;

  static double liquidContentHeight({required bool glassyCompact}) =>
      baseHeight(glassyCompact: glassyCompact) - 8;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surfaceMode = AppColors.surfaceBackgroundModeFor(context);
    final transparent = surfaceMode.usesBackdrop;
    final navigationItems = Row(
      children: [
        for (final destination in destinations)
          Expanded(
            child: _BottomNavigationItem(
              destinationIndex: destination.index,
              icon: destination.icon,
              label: destination.label,
              selected: selectedIndex == destination.index,
              onTap: () => onDestinationSelected(destination.index),
              liquidGlass: liquidGlass,
            ),
          ),
      ],
    );
    if (liquidGlass) {
      final radius = BorderRadius.circular(34);
      final liquidHeight = liquidContentHeight(glassyCompact: glassyCompact);
      final homeDestination = destinations.first;
      final contentTransitionDuration = Duration(
        milliseconds: math.min(220, transitionDuration.inMilliseconds),
      );
      final mainContent = AnimatedSwitcher(
        duration: contentTransitionDuration,
        reverseDuration: contentTransitionDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: <Widget>[...previousChildren, ?currentChild],
        ),
        child: liquidCollapsed
            ? _LiquidNavigationSelectionLayer(
                key: const ValueKey('bottom-navigation-liquid-collapsed'),
                selectedOrdinal: selectedIndex == homeDestination.index
                    ? 0
                    : -1,
                itemCount: 1,
                transitionDuration: transitionDuration,
                child: SizedBox.expand(
                  child: _BottomNavigationItem(
                    semanticsKey: const ValueKey(
                      'bottom-navigation-collapsed-home',
                    ),
                    semanticsHint: MaterialLocalizations.of(
                      context,
                    ).showMenuTooltip,
                    semanticsExpanded: false,
                    destinationIndex: homeDestination.index,
                    icon: homeDestination.icon,
                    label: homeDestination.label,
                    selected: selectedIndex == homeDestination.index,
                    onTap: onExpandLiquidNavigation,
                    liquidGlass: true,
                    iconOnly: true,
                  ),
                ),
              )
            : _LiquidNavigationSelectionLayer(
                key: const ValueKey('bottom-navigation-liquid-expanded'),
                selectedOrdinal: destinations.indexWhere(
                  (destination) => destination.index == selectedIndex,
                ),
                itemCount: destinations.length,
                transitionDuration: transitionDuration,
                onOrdinalSelected: (ordinal) =>
                    onDestinationSelected(destinations[ordinal].index),
                child: navigationItems,
              ),
      );
      final mainGlassContent = DecoratedBox(
        key: const ValueKey('bottom-navigation-surface'),
        decoration: BoxDecoration(
          color: AppColors.surfaceChromeFor(context),
          borderRadius: radius,
        ),
        child: SizedBox(
          key: const ValueKey('bottom-navigation-content'),
          child: mainContent,
        ),
      );
      return Padding(
        // Native safe-area changes follow the viewport immediately. Only the
        // compact/expanded navigation geometry uses the longer shell motion.
        padding: EdgeInsets.only(bottom: systemBottomInset),
        child: AnimatedPadding(
          duration: transitionDuration,
          curve: Curves.easeOutCubic,
          padding: liquidCollapsed
              ? const EdgeInsets.fromLTRB(10, 0, 10, 8)
              : const EdgeInsets.fromLTRB(10, 4, 10, 4),
          child: SizedBox(
            height: liquidHeight,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final searchExtent = detachedSearchDestination == null
                    ? 0.0
                    : liquidHeight + 8;
                final expandedMainWidth = math.max(
                  0.0,
                  constraints.maxWidth - searchExtent,
                );
                final collapsedMainWidth = math.min(
                  liquidHeight,
                  expandedMainWidth,
                );
                return TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: liquidCollapsed ? 0 : 1),
                  duration: transitionDuration,
                  curve: Curves.easeOutCubic,
                  child: mainGlassContent,
                  builder: (context, value, mainGlassContent) {
                    final mainWidth = lerpDouble(
                      collapsedMainWidth,
                      expandedMainWidth,
                      value,
                    )!;
                    final rtl = Directionality.of(context) == TextDirection.rtl;
                    final envelope =
                        glassyCompact &&
                            theme.platform == TargetPlatform.android
                        ? Rect.fromLTWH(
                            rtl ? mainWidth - expandedMainWidth : 0,
                            0,
                            expandedMainWidth,
                            liquidHeight,
                          )
                        : null;
                    final mainGlass = ValueListenableBuilder<bool>(
                      valueListenable: backdropMotion,
                      child: mainGlassContent,
                      builder: (context, moving, child) => LiquidGlassSurface(
                        key: const ValueKey('bottom-navigation-glass'),
                        borderRadius: radius,
                        blurSigma: 8,
                        intensity: LiquidGlassSurface.chromeIntensity,
                        materialOpacity: LiquidGlassSurface.chromeOpacity,
                        backdropGroupKey: backdropGroupKey,
                        backdropEnvelope: envelope,
                        backdropMotion: moving,
                        allowContentOverflow: true,
                        child: child!,
                      ),
                    );
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: mainWidth,
                          // Morph only the geometry. Resampling a live runtime
                          // image filter through a non-identity scale can blur
                          // its thin rim and forces extra GPU work mid-scroll.
                          child: mainGlass,
                        ),
                        const Spacer(),
                        if (detachedSearchDestination case final search?) ...[
                          const SizedBox(width: 8),
                          SizedBox.square(
                            dimension: liquidHeight,
                            child: ValueListenableBuilder<bool>(
                              valueListenable: backdropMotion,
                              builder: (context, moving, child) =>
                                  LiquidGlassSurface(
                                    key: const ValueKey(
                                      'bottom-navigation-search-glass',
                                    ),
                                    borderRadius: BorderRadius.circular(
                                      liquidHeight / 2,
                                    ),
                                    blurSigma: 8,
                                    intensity:
                                        LiquidGlassSurface.chromeIntensity,
                                    materialOpacity:
                                        LiquidGlassSurface.chromeOpacity,
                                    backdropGroupKey: backdropGroupKey,
                                    backdropMotion: moving,
                                    child: child!,
                                  ),
                              child: DecoratedBox(
                                key: const ValueKey(
                                  'bottom-navigation-search-surface',
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.surfaceChromeFor(context),
                                  shape: BoxShape.circle,
                                ),
                                child: _DetachedSearchButton(
                                  destination: search,
                                  selected: selectedIndex == search.index,
                                  onTap: () =>
                                      onDestinationSelected(search.index),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      );
    }
    final content = SafeArea(
      top: false,
      bottom: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: systemBottomInset),
        child: ConstrainedBox(
          key: const ValueKey('bottom-navigation-content'),
          constraints: BoxConstraints(
            minHeight: baseHeight(glassyCompact: glassyCompact),
          ),
          child: navigationItems,
        ),
      ),
    );
    if (!glassyCompact && !transparent) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: AppColors.surfaceChromeFor(context, accentTintAlpha: 0.06),
          border: Border(
            top: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: content,
      );
    }

    final surface = DecoratedBox(
      key: const ValueKey('bottom-navigation-surface'),
      decoration: BoxDecoration(
        color: AppColors.surfaceChromeFor(
          context,
          accentModeAlpha: 0.86,
          transparentDarkAlpha: 0.42,
          transparentLightAlpha: 0.5,
          accentTintAlpha: transparent ? 0.05 : 0.06,
        ),
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: content,
    );
    return ClipRect(
      key: const ValueKey('bottom-navigation-glass'),
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: transparent ? 18 : 32,
          sigmaY: transparent ? 18 : 32,
        ),
        child: surface,
      ),
    );
  }
}

/// One persistent convex lens shared by the navigation items.
///
/// The painted highlights remain cached while a tightly clipped, real
/// refractive lens samples both the backdrop and navigation controls. Its fixed
/// maximum viewport avoids resizing a live texture during the growth animation.
class _LiquidNavigationSelectionLayer extends StatefulWidget {
  const _LiquidNavigationSelectionLayer({
    super.key,
    required this.selectedOrdinal,
    required this.itemCount,
    required this.transitionDuration,
    required this.child,
    this.onOrdinalSelected,
  });

  final int selectedOrdinal;
  final int itemCount;
  final Duration transitionDuration;
  final Widget child;
  final ValueChanged<int>? onOrdinalSelected;

  @override
  State<_LiquidNavigationSelectionLayer> createState() =>
      _LiquidNavigationSelectionLayerState();
}

class _LiquidNavigationSelectionLayerState
    extends State<_LiquidNavigationSelectionLayer>
    with SingleTickerProviderStateMixin {
  static const _activeScale = 1.22;
  late int _lastVisibleOrdinal;
  late final AnimationController _pressGrowth;
  final _dragOrdinal = ValueNotifier<double?>(null);
  int? _pointer;
  bool _dragging = false;

  @override
  void dispose() {
    _pressGrowth.dispose();
    _dragOrdinal.dispose();
    super.dispose();
  }

  void _beginInteraction(PointerDownEvent event) {
    if (_pointer != null ||
        widget.onOrdinalSelected == null ||
        event.buttons != kPrimaryButton) {
      return;
    }
    _pointer = event.pointer;
  }

  void _updateDrag(Offset position, double slotWidth) {
    if (_pointer == null) return;
    if (!_dragging) {
      setState(() => _dragging = true);
      if (widget.transitionDuration != Duration.zero) _pressGrowth.forward();
    }
    // Only the small transform subtree observes pointer motion. The tabs,
    // labels, glass shader and retained lens paint do not rebuild per event.
    _dragOrdinal.value = (position.dx / slotWidth - 0.5).clamp(
      0.0,
      widget.itemCount - 1.0,
    );
  }

  void _endInteraction({bool commit = false}) {
    if (_pointer == null) return;
    _pointer = null;
    if (!_dragging) return;
    final ordinal = commit && _dragging ? _dragOrdinal.value?.round() : null;
    setState(() {
      _dragging = false;
      _dragOrdinal.value = null;
    });
    if (widget.transitionDuration == Duration.zero) {
      _pressGrowth.value = 0;
    } else {
      _pressGrowth.reverse();
    }
    if (ordinal != null) widget.onOrdinalSelected?.call(ordinal);
  }

  @override
  void initState() {
    super.initState();
    _lastVisibleOrdinal = math.max(0, widget.selectedOrdinal);
    _pressGrowth = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
      reverseDuration: const Duration(milliseconds: 180),
    );
  }

  @override
  void didUpdateWidget(_LiquidNavigationSelectionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedOrdinal >= 0) {
      _lastVisibleOrdinal = widget.selectedOrdinal;
    }
    if (widget.itemCount != oldWidget.itemCount ||
        widget.onOrdinalSelected == null) {
      _pointer = null;
      _dragging = false;
      _dragOrdinal.value = null;
      _pressGrowth.value = 0;
    }
    if (widget.transitionDuration == Duration.zero) _pressGrowth.value = 0;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0) {
      return widget.child;
    }
    final reducedMotion = widget.transitionDuration == Duration.zero;
    final travelDuration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final fadeDuration = reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final colors = Theme.of(context).colorScheme;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;

    return LayoutBuilder(
      builder: (context, constraints) {
        final slotWidth = constraints.maxWidth / widget.itemCount;
        final ordinal = _lastVisibleOrdinal.clamp(0, widget.itemCount - 1);
        final compatibleBlendMode = switch (Theme.of(context).platform) {
          TargetPlatform.android || TargetPlatform.windows => true,
          _ => false,
        };
        final paintedLens = CustomPaint(
          key: const ValueKey('bottom-navigation-selection-lens'),
          painter: _LiquidNavigationSelectionPainter(
            brightness: colors.brightness,
            accent: colors.primary,
            highContrast: highContrast,
            useCompatibleBlendMode: compatibleBlendMode,
          ),
          child: const SizedBox.expand(),
        );
        final lens = AnimatedOpacity(
          key: const ValueKey('bottom-navigation-selection-lens-opacity'),
          opacity: widget.selectedOrdinal >= 0 || _dragging ? 1 : 0,
          duration: fadeDuration,
          curve: Curves.easeOutCubic,
          child: IgnorePointer(
            // Src-over optics can retain the complete shadow and
            // gradients while only their composited position changes. Other
            // platforms retain direct paint: soft-light depends on the live
            // destination and must not be cached against transparent pixels.
            child: compatibleBlendMode
                ? RepaintBoundary(child: paintedLens)
                : paintedLens,
          ),
        );
        Widget refractedLens(Size base, double scale, Widget highlight) =>
            Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: -base.width * (_activeScale - 1) / 2 - 1,
                  top: -base.height * (_activeScale - 1) * 0.7 - 1,
                  width: base.width * _activeScale + 2,
                  height: base.height * _activeScale + 2,
                  child: IgnorePointer(
                    child: LiquidGlassRefractiveLens(
                      baseSize: base,
                      scale: scale,
                      maxScale: _activeScale,
                      // Taps only translate the retained highlight. Capture
                      // and refract the backdrop while dragging and settling.
                      enabled:
                          !reducedMotion &&
                          (_dragging || _pressGrowth.value > 0),
                    ),
                  ),
                ),
                Transform.scale(
                  key: const ValueKey('bottom-navigation-selection-lens-scale'),
                  scale: scale,
                  alignment: const Alignment(0, 0.4),
                  child: highlight,
                ),
              ],
            );
        final selection = Stack(
          key: const ValueKey('bottom-navigation-selection-stack'),
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            // Paint the controls once, before the live lens, so its backdrop
            // includes their actual glyphs. Only pixels covered by the droplet
            // are refracted; the rest of the row and its hit targets stay put.
            // Do not repaint a second, undistorted copy above the filter.
            ClipRRect(
              key: const ValueKey('bottom-navigation-refracted-controls'),
              borderRadius: BorderRadius.circular(34),
              child: widget.child,
            ),
            if (widget.itemCount == 1)
              Positioned(
                key: const ValueKey(
                  'bottom-navigation-selection-lens-position',
                ),
                left: 3,
                top: 2,
                right: 3,
                bottom: 2,
                child: refractedLens(
                  Size(
                    math.max(0, constraints.maxWidth - 6),
                    math.max(0, constraints.maxHeight - 4),
                  ),
                  1,
                  lens,
                ),
              )
            else
              ValueListenableBuilder<double?>(
                valueListenable: _dragOrdinal,
                // Travel only changes this retained subtree's transform.
                // Growth and refraction have their own clock, active only
                // while dragging and during its release animation.
                child: AnimatedBuilder(
                  animation: _pressGrowth,
                  child: lens,
                  builder: (context, child) => refractedLens(
                    Size(
                      math.max(0, slotWidth - 6),
                      math.max(0, constraints.maxHeight - 4),
                    ),
                    1 +
                        Curves.easeOutCubic.transform(_pressGrowth.value) *
                            (_activeScale - 1),
                    child!,
                  ),
                ),
                builder: (context, dragOrdinal, child) =>
                    TweenAnimationBuilder<double>(
                      key: const ValueKey(
                        'bottom-navigation-selection-lens-position',
                      ),
                      tween: Tween<double>(
                        end: slotWidth * (dragOrdinal ?? ordinal) + 3,
                      ),
                      duration: dragOrdinal != null
                          ? Duration.zero
                          : travelDuration,
                      curve: Curves.easeOutQuart,
                      child: child,
                      builder: (context, left, child) => Positioned(
                        left: 0,
                        top: 2,
                        bottom: 2,
                        width: math.max(0, slotWidth - 6),
                        child: Transform.translate(
                          offset: Offset(left, 0),
                          child: child,
                        ),
                      ),
                    ),
              ),
          ],
        );
        if (widget.onOrdinalSelected == null || slotWidth <= 0) {
          return selection;
        }
        return Listener(
          onPointerDown: _beginInteraction,
          onPointerUp: (event) {
            if (event.pointer != _pointer) return;
            _endInteraction(
              commit:
                  event.localPosition.dy >= -12 &&
                  event.localPosition.dy <= constraints.maxHeight + 12,
            );
          },
          onPointerCancel: (event) {
            if (event.pointer == _pointer) _endInteraction();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: (details) =>
                _updateDrag(details.localPosition, slotWidth),
            onHorizontalDragUpdate: (details) =>
                _updateDrag(details.localPosition, slotWidth),
            onHorizontalDragCancel: _endInteraction,
            child: selection,
          ),
        );
      },
    );
  }
}

class _LiquidNavigationSelectionPainter extends CustomPainter {
  const _LiquidNavigationSelectionPainter({
    required this.brightness,
    required this.accent,
    required this.highContrast,
    required this.useCompatibleBlendMode,
  });

  final Brightness brightness;
  final Color accent;
  final bool highContrast;
  final bool useCompatibleBlendMode;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final dark = brightness == Brightness.dark;
    final contrast =
        (highContrast ? 1.25 : 1.0) *
        LiquidGlassSurface.chromeOpacity *
        LiquidGlassSurface.chromeIntensity;
    final opticalBlendMode = useCompatibleBlendMode
        ? BlendMode.srcOver
        : BlendMode.softLight;
    final bounds = (Offset.zero & size).deflate(0.75);
    final radius = BorderRadius.circular(bounds.height / 2);
    final shape = radius.toRSuperellipse(bounds);
    final shadowBounds = bounds.shift(const Offset(0, 1.5));

    canvas.drawRSuperellipse(
      radius.toRSuperellipse(shadowBounds),
      Paint()
        ..color = Colors.black.withValues(
          alpha: ((dark ? 0.19 : 0.11) * contrast).clamp(0.0, 0.26),
        )
        ..maskFilter = const MaskFilter.blur(BlurStyle.outer, 4.5),
    );
    canvas.drawRSuperellipse(
      shape,
      Paint()
        ..blendMode = opticalBlendMode
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? 0.15 : 0.2),
            dark ? const Color(0x08000000) : Colors.transparent,
            Colors.black.withValues(alpha: dark ? 0.125 : 0.065),
            Colors.white.withValues(alpha: dark ? 0.075 : 0.1),
          ],
          stops: const [0, 0.3, 0.72, 1],
        ).createShader(bounds),
    );
    canvas.drawRSuperellipse(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = highContrast ? 1.35 : 1.0
        ..blendMode = opticalBlendMode
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: dark ? 0.66 : 0.74),
            accent.withValues(alpha: dark ? 0.14 : 0.1),
            Colors.white.withValues(alpha: dark ? 0.42 : 0.52),
          ],
          stops: const [0, 0.5, 1],
        ).createShader(bounds),
    );
    final innerBounds = bounds.deflate(1.5);
    if (!innerBounds.isEmpty) {
      canvas.drawRSuperellipse(
        BorderRadius.circular(
          innerBounds.height / 2,
        ).toRSuperellipse(innerBounds),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.65
          ..blendMode = opticalBlendMode
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: dark ? 0.18 : 0.12),
              Colors.transparent,
              Colors.black.withValues(alpha: dark ? 0.13 : 0.08),
            ],
            stops: const [0, 0.56, 1],
          ).createShader(innerBounds),
      );
    }
  }

  @override
  bool shouldRepaint(_LiquidNavigationSelectionPainter oldDelegate) =>
      oldDelegate.brightness != brightness ||
      oldDelegate.accent != accent ||
      oldDelegate.highContrast != highContrast ||
      oldDelegate.useCompatibleBlendMode != useCompatibleBlendMode;
}

class _DetachedSearchButton extends StatelessWidget {
  const _DetachedSearchButton({
    required this.destination,
    required this.selected,
    required this.onTap,
  });

  final _AppDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final animatedIcon = TweenAnimationBuilder<double>(
      key: ValueKey('bottom-navigation-selection-${destination.index}'),
      tween: Tween<double>(end: selected ? 1 : 0),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => Transform.scale(
        key: ValueKey('bottom-navigation-icon-scale-${destination.index}'),
        scale: lerpDouble(1, 1.12, value)!,
        child: Icon(
          destination.icon,
          size: 30,
          color: Color.lerp(colors.onSurfaceVariant, colors.primary, value),
        ),
      ),
    );
    final hoverTarget = LiquidGlassHoverTarget(
      key: ValueKey('bottom-navigation-hover-glass-${destination.index}'),
      borderRadius: BorderRadius.circular(32),
      intensity: 0.72,
      // An Android emulator reports the host cursor as a mouse and can leave
      // this droplet latched over a single item. That extra rim intersects the
      // parent capsule and makes one cap look thicker than the Search orb.
      enabled: _supportsNavigationHover(context),
      child: Center(child: animatedIcon),
    );
    return Tooltip(
      message: destination.label,
      excludeFromSemantics: true,
      child: Semantics(
        key: const ValueKey('bottom-navigation-detached-search'),
        label: destination.label,
        button: true,
        selected: selected,
        onTap: onTap,
        excludeSemantics: true,
        child: InkWell(
          key: ValueKey('bottom-navigation-item-${destination.index}'),
          onTap: onTap,
          customBorder: const CircleBorder(),
          splashFactory: NoSplash.splashFactory,
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return colors.primary.withValues(alpha: 0.12);
            }
            return Colors.transparent;
          }),
          child: hoverTarget,
        ),
      ),
    );
  }
}

class _BottomNavigationItem extends StatelessWidget {
  const _BottomNavigationItem({
    required this.destinationIndex,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.liquidGlass,
    this.semanticsKey,
    this.semanticsHint,
    this.semanticsExpanded,
    this.iconOnly = false,
  });

  final int destinationIndex;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool liquidGlass;
  final Key? semanticsKey;
  final String? semanticsHint;
  final bool? semanticsExpanded;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = colors.primary;
    final inactive = colors.onSurfaceVariant;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final animatedSelection = TweenAnimationBuilder<double>(
      key: ValueKey('bottom-navigation-selection-$destinationIndex'),
      tween: Tween<double>(end: selected ? 1 : 0),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, value, _) {
        final foreground = Color.lerp(inactive, active, value)!;
        if (iconOnly) {
          return Center(
            child: Transform.scale(
              key: ValueKey('bottom-navigation-icon-scale-$destinationIndex'),
              scale: lerpDouble(1, 1.12, value)!,
              child: Icon(icon, color: foreground, size: 30),
            ),
          );
        }
        return Container(
          margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(22)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Transform.scale(
                key: ValueKey('bottom-navigation-icon-scale-$destinationIndex'),
                scale: lerpDouble(1, 1.12, value)!,
                child: Icon(icon, color: foreground, size: 28),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium!.copyWith(
                  color: foreground,
                  fontWeight: FontWeight.lerp(
                    FontWeight.w600,
                    FontWeight.w800,
                    value,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    final scaledSelection = liquidGlass
        ? MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.35,
            child: animatedSelection,
          )
        : animatedSelection;
    final item = liquidGlass
        ? LiquidGlassHoverTarget(
            key: ValueKey('bottom-navigation-hover-glass-$destinationIndex'),
            borderRadius: BorderRadius.circular(iconOnly ? 32 : 22),
            intensity: 0.72,
            // Bottom navigation is touch chrome on Android, including when it
            // is hosted by an emulator with a desktop mouse attached. Keeping
            // hover droplets desktop-only leaves every mobile edge on the
            // same single LiquidGlassSurface.
            enabled: _supportsNavigationHover(context),
            child: scaledSelection,
          )
        : scaledSelection;
    final control = InkWell(
      key: ValueKey('bottom-navigation-item-$destinationIndex'),
      onTap: onTap,
      borderRadius: iconOnly ? null : BorderRadius.circular(appNavItemRadius),
      customBorder: iconOnly ? const CircleBorder() : null,
      splashFactory: liquidGlass ? NoSplash.splashFactory : null,
      overlayColor: liquidGlass
          ? WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.focused)) {
                return active.withValues(alpha: 0.12);
              }
              return Colors.transparent;
            })
          : null,
      child: item,
    );
    if (!liquidGlass) {
      return control;
    }
    final semantics = Semantics(
      key:
          semanticsKey ??
          ValueKey('bottom-navigation-primary-destination-$destinationIndex'),
      label: label,
      hint: semanticsHint,
      button: true,
      selected: selected,
      expanded: semanticsExpanded,
      onTap: onTap,
      excludeSemantics: true,
      child: control,
    );
    if (!iconOnly) {
      return semantics;
    }
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: semantics,
    );
  }
}

class _SideNavigation extends StatelessWidget {
  const _SideNavigation({
    required this.selectedIndex,
    required this.dimPlaybackBackground,
    required this.transitionDuration,
    required this.onSelected,
    required this.destinations,
  });

  final int selectedIndex;
  final bool dimPlaybackBackground;
  final Duration transitionDuration;
  final ValueChanged<int> onSelected;
  final List<_AppDestination> destinations;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final surfaceMode = AppColors.surfaceBackgroundModeFor(context);
    final transparent = surfaceMode.usesBackdrop;
    final liquidGlass = surfaceMode.isLiquidGlass;
    const liquidRadius = BorderRadius.horizontal(right: Radius.circular(28));
    final surface = AnimatedContainer(
      key: const ValueKey('side-navigation-surface'),
      duration: transitionDuration,
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: AppColors.surfaceChromeFor(
          context,
          accentModeAlpha: dimPlaybackBackground ? 0.72 : 0.9,
          transparentDarkAlpha: dimPlaybackBackground ? 0.28 : 0.34,
          transparentLightAlpha: dimPlaybackBackground ? 0.34 : 0.42,
          accentTintAlpha: transparent ? 0.05 : 0.06,
        ),
        border: liquidGlass
            ? null
            : Border(
                right: BorderSide(color: theme.colorScheme.outlineVariant),
              ),
        borderRadius: liquidGlass ? liquidRadius : null,
      ),
      child: SafeArea(
        right: false,
        child: SizedBox(
          width: 248,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(18, 20, 18, 26),
                child: _SideNavigationBrand(),
              ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: destinations.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final destination = destinations[index];
                    return _SideNavigationItem(
                      destinationIndex: destination.index,
                      icon: destination.icon,
                      label: destination.label,
                      selected: selectedIndex == destination.index,
                      onTap: () => onSelected(destination.index),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (surfaceMode.isLiquidGlass) {
      return LiquidGlassSurface(
        key: const ValueKey('side-navigation-liquid-glass'),
        borderRadius: liquidRadius,
        blurSigma: 8,
        intensity: 1,
        edgeTreatment: LiquidGlassEdgeTreatment.none,
        child: surface,
      );
    }
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: transparent ? 18 : 32,
          sigmaY: transparent ? 18 : 32,
        ),
        child: surface,
      ),
    );
  }
}

class _SideNavigationItem extends StatelessWidget {
  const _SideNavigationItem({
    required this.destinationIndex,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final int destinationIndex;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final active = Theme.of(context).colorScheme.primary;
    final inactive = Theme.of(context).colorScheme.onSurfaceVariant;
    final itemBorderRadius = BorderRadius.circular(10);
    final liquidGlass = AppColors.surfaceBackgroundModeFor(
      context,
    ).isLiquidGlass;
    final selectedSurface = liquidGlass
        ? Colors.transparent
        : AppColors.cardSurfaceFor(context);
    final selectedBorder = liquidGlass
        ? Colors.transparent
        : AppColors.cardBorderFor(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    final animatedSelection = TweenAnimationBuilder<double>(
      key: ValueKey('side-navigation-selection-$destinationIndex'),
      tween: Tween<double>(end: selected ? 1 : 0),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, value, _) {
        final foreground = Color.lerp(inactive, active, value)!;
        return Container(
          height: 62,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: Color.lerp(Colors.transparent, selectedSurface, value),
            borderRadius: itemBorderRadius,
            border: Border.all(
              color: Color.lerp(Colors.transparent, selectedBorder, value)!,
            ),
          ),
          child: Row(
            children: [
              Transform.scale(
                key: ValueKey('side-navigation-icon-scale-$destinationIndex'),
                scale: lerpDouble(1, 1.12, value)!,
                child: Icon(icon, color: foreground, size: 28),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall!.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.lerp(
                      FontWeight.w700,
                      FontWeight.w900,
                      value,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
    final item = liquidGlass
        ? LiquidGlassHoverTarget(
            key: ValueKey('side-navigation-hover-glass-$destinationIndex'),
            borderRadius: BorderRadius.circular(16),
            intensity: 0.7,
            child: animatedSelection,
          )
        : animatedSelection;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('side-navigation-item-$destinationIndex'),
        onTap: onTap,
        borderRadius: itemBorderRadius,
        hoverColor: liquidGlass ? Colors.transparent : const Color(0x12080A08),
        focusColor: const Color(0x18080A08),
        highlightColor: liquidGlass
            ? Colors.transparent
            : const Color(0x22080A08),
        splashFactory: liquidGlass ? NoSplash.splashFactory : null,
        child: item,
      ),
    );
  }
}

class _SideNavigationBrand extends StatelessWidget {
  const _SideNavigationBrand();

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const BStreamLogo(size: 40),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              AppConstants.appName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              strutStyle: const StrutStyle(
                fontSize: 14,
                height: 1.1,
                forceStrutHeight: true,
              ),
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontSize: 15,
                height: 1.1,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
