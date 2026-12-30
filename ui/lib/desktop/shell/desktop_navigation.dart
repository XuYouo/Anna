import 'package:flutter/material.dart';
import 'package:ui/theme/theme_context.dart';

/// Shared spacing for persistent destinations and settings categories.
class DesktopNavigationRow extends StatelessWidget {
  const DesktopNavigationRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.trailing,
    this.shortcut,
    this.actionKey,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final Widget? trailing;
  final String? shortcut;
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final ink = palette.textPrimary;
    const radius = BorderRadius.all(Radius.circular(8));
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        animationDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        color: selected
            ? ink.withValues(alpha: context.isDarkTheme ? 0.085 : 0.07)
            : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          key: actionKey,
          onTap: onTap,
          borderRadius: radius,
          hoverColor: ink.withValues(alpha: .052),
          focusColor: palette.brandPrimary.withValues(alpha: .12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 34),
            child: Padding(
              padding: EdgeInsets.only(
                left: 10,
                right: trailing == null ? 10 : 3,
              ),
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 16,
                    child: Icon(icon, size: 16, color: ink),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.3,
                        fontWeight: selected
                            ? FontWeight.w500
                            : FontWeight.w400,
                        color: ink,
                      ),
                    ),
                  ),
                  if (shortcut != null)
                    Text(
                      shortcut!,
                      style: TextStyle(
                        color: palette.textTertiary,
                        fontSize: 11.5,
                      ),
                    ),
                  ?trailing,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DesktopNavigationSection extends StatelessWidget {
  const DesktopNavigationSection(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 10, right: 3, top: 13, bottom: 2),
    child: SizedBox(
      height: 26,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: context.omniPalette.textTertiary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}
