import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// Whether expand/collapse trailing chevrons stay hidden until pointer hover.
/// Desktop and web expose hover states; touch-first mobile platforms keep the
/// affordance visible so tappable rows remain discoverable without hover.
bool usesHoverRevealChevron(BuildContext context) {
  if (kIsWeb) return true;
  return switch (Theme.of(context).platform) {
    TargetPlatform.macOS ||
    TargetPlatform.windows ||
    TargetPlatform.linux => true,
    TargetPlatform.android ||
    TargetPlatform.iOS ||
    TargetPlatform.fuchsia => false,
  };
}

/// Fades a trailing expand/collapse indicator in when its owning row is hovered
/// or keyboard-focused on pointer platforms, keeping row geometry stable.
class HoverRevealChevron extends StatelessWidget {
  const HoverRevealChevron({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final show = !usesHoverRevealChevron(context) || visible;
    return AnimatedOpacity(
      opacity: show ? 1 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      child: child,
    );
  }
}
