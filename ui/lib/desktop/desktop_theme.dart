import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/theme/app_theme.dart';
import 'package:ui/theme/liquid_glass_controller.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/app_background_widgets.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';

/// Direct reuse of the mobile/tablet app theme, background and glass scope.
ThemeData get desktopLightTheme => AppTheme.lightTheme;

ThemeData get desktopDarkTheme => AppTheme.darkTheme;

ThemeData desktopThemeData(
  Brightness brightness, {
  bool transparentScaffold = false,
}) {
  final base = brightness == Brightness.dark
      ? AppTheme.darkTheme
      : AppTheme.lightTheme;
  if (!transparentScaffold) return base;
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    canvasColor: Colors.transparent,
  );
}

/// Builder body matching mobile `MyApp`: system overlay style, glass scope +
/// host and optional custom app background layer behind the routed content.
Widget buildDesktopAppBuilderContent({
  required BuildContext context,
  required AppBackgroundConfig backgroundConfig,
  required LiquidGlassSettings glassSettings,
  required bool glassEffectsEnabled,
  required Widget? child,
}) {
  final theme = Theme.of(context);
  final content = child ?? const SizedBox.shrink();
  final useGlass = glassEffectsEnabled && glassSettings.enabled;

  return AnnotatedRegion<SystemUiOverlayStyle>(
    value: AppTheme.overlayStyleForBrightness(theme.brightness),
    child: LiquidGlassScope(
      enabled: useGlass,
      quality: glassSettings.quality,
      child: LiquidGlassHost(
        enabled: useGlass,
        child: DesktopNotificationHost(
          child: ListenableBuilder(
            listenable: DesktopWindowChrome.instance,
            builder: (context, _) {
              final sidebarInset =
                  DesktopWindowChrome.instance.activeSidebarWidth;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    left: sidebarInset,
                    child: backgroundConfig.isActive
                        ? AppBackgroundLayer(
                            config: backgroundConfig,
                            fallbackColor: context.omniPalette.pageBackground,
                          )
                        : ColoredBox(color: context.omniPalette.pageBackground),
                  ),
                  Positioned.fill(child: content),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
