import 'package:flutter/material.dart';
import 'package:ui/theme/app_icon_controller.dart';
import 'package:ui/theme/app_icon_variant.dart';

/// The current app icon, or a fixed preview in the appearance picker.
class AppIconImage extends StatelessWidget {
  const AppIconImage({super.key, required this.size, this.variant});

  final double size;
  final AppIconVariant? variant;

  @override
  Widget build(BuildContext context) {
    final preview = variant;
    if (preview != null) return _image(context, preview);
    return ValueListenableBuilder<AppIconVariant>(
      valueListenable: AppIconController.currentNotifier,
      builder: (context, selected, _) => _image(context, selected),
    );
  }

  Widget _image(BuildContext context, AppIconVariant icon) {
    final radius = BorderRadius.circular(size * 0.25);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(
          borderRadius: radius,
          side: BorderSide(
            color: Theme.of(context).colorScheme.onSurface
                .withValues(alpha: 0.12),
            width: 1 / MediaQuery.devicePixelRatioOf(context),
          ),
        ),
      ),
      child: ClipRSuperellipse(
        borderRadius: radius,
        child: Image.asset(
          icon.assetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          excludeFromSemantics: true,
          errorBuilder: (context, _, _) =>
              Icon(Icons.smart_toy_outlined, size: size),
        ),
      ),
    );
  }
}
