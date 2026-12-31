import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/l10n/l10n.dart';
import 'package:ui/theme/app_icon_controller.dart';
import 'package:ui/theme/app_icon_variant.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/app_icon.dart';
import 'package:ui/widgets/settings_ui.dart';

class AppIconSetting extends StatelessWidget {
  const AppIconSetting({super.key, this.desktop = false});

  final bool desktop;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        OmniSettingsTile(
          icon: desktop ? null : LucideIcons.layoutGrid,
          title: l10n.appearanceAppIconTitle,
          subtitle: desktop
              ? l10n.appearanceAppIconDesktopSubtitle
              : l10n.appearanceAppIconSubtitle,
          padding: EdgeInsets.symmetric(
            horizontal: desktop ? 1 : 18,
            vertical: 14,
          ),
          translateText: false,
        ),
        Padding(
          padding: EdgeInsets.only(
            left: desktop ? 0 : 18,
            right: desktop ? 0 : 18,
            bottom: 16,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const spacing = 10.0;
              final textScale = MediaQuery.textScalerOf(context).scale(13) / 13;
              final capacity =
                  ((constraints.maxWidth + spacing) /
                          (78 * textScale + spacing))
                      .floor();
              final columns = capacity >= AppIconVariant.values.length
                  ? AppIconVariant.values.length
                  : capacity.clamp(1, 3);
              final width =
                  (constraints.maxWidth - (columns - 1) * spacing) / columns;
              return ValueListenableBuilder<AppIconVariant>(
                valueListenable: AppIconController.currentNotifier,
                builder: (context, selected, _) => Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (final variant in AppIconVariant.values)
                      SizedBox(
                        width: width,
                        child: _AppIconChoice(
                          variant: variant,
                          selected: variant == selected,
                          onTap: () async {
                            final applied = await AppIconController.setVariant(
                              variant,
                            );
                            if (!applied && context.mounted) {
                              if (desktop) {
                                showDesktopNotification(
                                  context,
                                  context.l10n.appearanceAppIconUpdateFailed,
                                  tone: DesktopNotificationTone.error,
                                );
                              } else {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      context
                                          .l10n
                                          .appearanceAppIconUpdateFailed,
                                    ),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _AppIconChoice extends StatelessWidget {
  const _AppIconChoice({
    required this.variant,
    required this.selected,
    required this.onTap,
  });

  final AppIconVariant variant;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.omniPalette;
    final label = switch (variant) {
      AppIconVariant.ink => l10n.appearanceAppIconInk,
      AppIconVariant.cobalt => l10n.appearanceAppIconCobalt,
      AppIconVariant.camellia => l10n.appearanceAppIconCamellia,
      AppIconVariant.paper => l10n.appearanceAppIconPaper,
      AppIconVariant.mint => l10n.appearanceAppIconMint,
      AppIconVariant.orbit => l10n.appearanceAppIconOrbit,
    };
    return Semantics(
      key: ValueKey('appearance-app-icon-${variant.storageValue}'),
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          child: Column(
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  AnimatedContainer(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    padding: const EdgeInsets.all(3),
                    decoration: ShapeDecoration(
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(18),
                        side: BorderSide(
                          color: selected
                              ? palette.accentPrimary
                              : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: AppIconImage(size: 56, variant: variant),
                  ),
                  if (selected)
                    PositionedDirectional(
                      end: -1,
                      bottom: -1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: palette.accentPrimary,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: palette.surfacePrimary,
                            width: 2,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(
                            Icons.check_rounded,
                            size: 12,
                            color: palette.surfacePrimary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: selected ? palette.textPrimary : palette.textSecondary,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              if (variant.isDefault)
                Text(
                  l10n.appearanceAppIconDefault,
                  style: TextStyle(color: palette.textSecondary, fontSize: 11),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
