import 'package:flutter/material.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';

/// The composer's material and focus shape, without owning any editing state.
/// A stadium resolves against the laid-out size, including accessibility text
/// scaling. The same editor stays mounted throughout the shape transition.
class ChatComposerSurface extends StatelessWidget {
  const ChatComposerSurface({
    super.key,
    required this.expanded,
    required this.duration,
    required this.child,
    this.expandedRadius = 20,
    this.borderColor,
  });

  final bool expanded;
  final Duration duration;
  final Widget child;
  final double expandedRadius;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final glass = LiquidGlassScope.of(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: expanded ? 1 : 0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : duration,
      curve: Curves.easeOutCubic,
      child: child,
      builder: (context, progress, child) {
        final effectiveBorderColor = borderColor ?? palette.borderSubtle;
        final borderSide = borderColor != null
            ? BorderSide(color: effectiveBorderColor, width: 1.0)
            : (context.isDarkTheme
                  ? BorderSide.none
                  : BorderSide(color: effectiveBorderColor, width: 0.75));
        final shape = ShapeBorder.lerp(
          StadiumBorder(side: borderSide),
          RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(expandedRadius)),
            side: borderSide,
          ),
          progress,
        )!;
        if (glass) {
          return LiquidGlass(
            style: LiquidGlassStyle.regular(Theme.of(context).colorScheme),
            // Resolve against layout without profiling a wide stadium path:
            // the glass shader has an exact rounded-rectangle branch.
            borderRadiusResolver: (size) => BorderRadius.circular(
              size.shortestSide / 2 * (1 - progress) +
                  expandedRadius * progress,
            ),
            child: child,
          );
        }
        return DecoratedBox(
          decoration: ShapeDecoration(
            color: palette.surfacePrimary,
            shape: shape,
            shadows: [
              BoxShadow(
                color: palette.shadowColor.withValues(
                  alpha: context.isDarkTheme ? 0.18 : 0.07,
                ),
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: child,
        );
      },
    );
  }
}
