import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/theme/theme_context.dart';

/// A full-height window destination. The header and the list use the same
/// readable width, including when the Mac window is resized.
class DesktopDetailPane extends StatelessWidget {
  const DesktopDetailPane({
    super.key,
    required this.title,
    this.child,
    this.bodyBuilder,
    this.subtitle,
    this.actions = const [],
    this.error,
    this.busy = false,
    this.leading,
    this.insetTrafficLights = false,
    this.maxWidth = 884,
    this.backgroundColor,
  }) : assert(
         (child != null) ^ (bodyBuilder != null),
         'Provide either child or bodyBuilder.',
       );
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? child;

  /// Builds a full-width body that receives the horizontal [EdgeInsets] needed
  /// to align content with the centered header while keeping scrollbars flush
  /// with the window edge.
  final Widget Function(BuildContext context, EdgeInsets contentPadding)?
  bodyBuilder;
  final String? error;
  final bool busy;
  final Widget? leading;
  final bool insetTrafficLights;
  final double maxWidth;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final theme = Theme.of(context);
    const density = VisualDensity(horizontal: -2, vertical: -2);
    const text = TextStyle(fontSize: 13, fontWeight: FontWeight.w500);
    final resolvedBg =
        backgroundColor ??
        (AppBackgroundService.current.isActive
            ? palette.pageBackground.withValues(
                alpha: context.isDarkTheme ? 0.78 : 0.80,
              )
            : palette.pageBackground);
    return Material(
      type: resolvedBg.a == 0
          ? MaterialType.transparency
          : MaterialType.canvas,
      color: resolvedBg,
      child: Theme(
        data: theme.copyWith(
          visualDensity: density,
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size(66, 38),
              textStyle: text,
              padding: const EdgeInsets.symmetric(horizontal: 17),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
            ),
          ),
          textButtonTheme: TextButtonThemeData(
            style: TextButton.styleFrom(
              textStyle: text,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, box) {
            final narrow = box.maxWidth < 570;
            final inset = box.maxWidth < 460
                ? 16.0
                : narrow
                ? 24.0
                : box.maxWidth < 840
                ? 32.0
                : 46.0;
            final contentWidth = math.min(
              math.max(0.0, box.maxWidth - inset * 2),
              maxWidth,
            );
            final horizontalPad = math.max(
              inset,
              (box.maxWidth - contentWidth) / 2,
            );
            final contentPadding = EdgeInsets.symmetric(
              horizontal: horizontalPad,
            );
            final actionBar = Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actions,
            );
            final heading = Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: narrow ? 21 : 24,
                fontWeight: FontWeight.w500,
                color: palette.textPrimary,
                height: 1.32,
                letterSpacing: -.35,
              ),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DesktopWindowDragArea(
                  child: SizedBox(
                    height: kDesktopTopBarHeight,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: EdgeInsets.only(
                          left:
                              insetTrafficLights &&
                                  DesktopWindowChrome
                                      .instance
                                      .hasIntegratedTrafficLights
                              ? kDesktopTrafficLightInset
                              : 10,
                        ),
                        child: leading,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: contentPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(height: box.maxHeight < 680 ? 6 : 20),
                      Row(
                        children: [
                          Expanded(child: heading),
                          if (!narrow) actionBar,
                        ],
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 5),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            color: palette.textSecondary,
                            fontSize: 13.5,
                            height: 1.48,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ],
                      if (narrow && actions.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: actionBar,
                        ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 9),
                          child: SelectableText(
                            error!,
                            maxLines: 3,
                            style: TextStyle(
                              color: theme.colorScheme.error,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      SizedBox(height: box.maxHeight < 680 ? 12 : 22),
                      SizedBox(
                        height: 2,
                        child: busy
                            ? const LinearProgressIndicator(minHeight: 2)
                            : null,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: bodyBuilder != null
                      ? bodyBuilder!(context, contentPadding)
                      : Padding(padding: contentPadding, child: child!),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class DesktopDetailSection extends StatelessWidget {
  const DesktopDetailSection({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
  });
  final String title;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final divider = Divider(
      height: 1,
      thickness: .65,
      color: palette.borderSubtle,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5, bottom: 11),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          divider,
          for (final row in children) ...[row, divider],
        ],
      ),
    );
  }
}

class DesktopBackButton extends StatelessWidget {
  const DesktopBackButton({super.key, required this.onTap, this.label = '返回'});
  final VoidCallback? onTap;
  final String label;
  @override
  Widget build(BuildContext context) => TextButton.icon(
    icon: const Icon(LucideIcons.arrowLeft, size: 16),
    label: Text(label),
    onPressed: onTap,
  );
}
