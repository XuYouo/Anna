import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/theme/app_colors.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';

/// Hairline width shared across desktop inputs and right-pane new-tab cards.
const double kDesktopInputBorderWidth = 0.8;

/// Calm desktop input surface fill matching `_NewTabActionCard` ("文件" / "Git"
/// / "终端" tiles in the right-pane new tab). Unchanged on focus.
Color desktopInputFillColorFor(OmniThemePalette palette) =>
    palette.surfaceSecondary;

/// Calm desktop input border matching `_NewTabActionCard`. Unchanged on focus.
Color desktopInputBorderColorFor(
  OmniThemePalette palette, {
  required bool isDark,
}) => palette.borderSubtle.withValues(alpha: isDark ? 0.45 : 0.55);

Color desktopInputFillColor(BuildContext context) =>
    desktopInputFillColorFor(context.omniPalette);

Color desktopInputBorderColor(BuildContext context) => desktopInputBorderColorFor(
  context.omniPalette,
  isDark: context.isDarkTheme,
);

/// Desktop-wide [InputDecorationTheme] so standard [TextField]s (dialogs,
/// inline editors, forms) match the calm `_NewTabActionCard` fill/border and
/// never brighten or shift style when focused.
InputDecorationTheme desktopInputDecorationTheme({
  required OmniThemePalette palette,
  required bool isDark,
}) {
  final radius = BorderRadius.circular(10);
  final border = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide(
      color: desktopInputBorderColorFor(palette, isDark: isDark),
      width: kDesktopInputBorderWidth,
    ),
  );
  final errorBorder = OutlineInputBorder(
    borderRadius: radius,
    borderSide: const BorderSide(
      color: AppColors.alertRed,
      width: kDesktopInputBorderWidth,
    ),
  );
  return InputDecorationTheme(
    filled: true,
    fillColor: desktopInputFillColorFor(palette),
    hoverColor: Colors.transparent,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
    suffixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    hintStyle: TextStyle(color: palette.textTertiary, fontSize: 12.5),
    labelStyle: TextStyle(color: palette.textSecondary, fontSize: 12.5),
    floatingLabelStyle: TextStyle(color: palette.textSecondary, fontSize: 12.5),
    border: border,
    enabledBorder: border,
    disabledBorder: border,
    focusedBorder: border,
    errorBorder: errorBorder,
    focusedErrorBorder: errorBorder,
  );
}

/// Builds a calm, focus-invariant [InputDecoration] matching desktop cards.
InputDecoration desktopInputDecoration(
  BuildContext context, {
  String? labelText,
  String? hintText,
  Widget? prefixIcon,
  BoxConstraints? prefixIconConstraints,
  Widget? suffixIcon,
  double borderRadius = 10,
  EdgeInsetsGeometry contentPadding = const EdgeInsets.symmetric(
    horizontal: 12,
    vertical: 11,
  ),
  double fontSize = 13,
}) {
  final palette = context.omniPalette;
  final radius = BorderRadius.circular(borderRadius);
  final border = OutlineInputBorder(
    borderRadius: radius,
    borderSide: BorderSide(
      color: desktopInputBorderColor(context),
      width: kDesktopInputBorderWidth,
    ),
  );
  final errorBorder = OutlineInputBorder(
    borderRadius: radius,
    borderSide: const BorderSide(
      color: AppColors.alertRed,
      width: kDesktopInputBorderWidth,
    ),
  );
  return InputDecoration(
    labelText: labelText,
    hintText: hintText,
    prefixIcon: prefixIcon,
    prefixIconConstraints: prefixIconConstraints,
    suffixIcon: suffixIcon,
    isDense: true,
    filled: true,
    fillColor: desktopInputFillColor(context),
    hoverColor: Colors.transparent,
    labelStyle: TextStyle(fontSize: fontSize, color: palette.textSecondary),
    floatingLabelStyle: TextStyle(
      fontSize: fontSize,
      color: palette.textSecondary,
    ),
    hintStyle: TextStyle(fontSize: fontSize, color: palette.textTertiary),
    contentPadding: contentPadding,
    border: border,
    enabledBorder: border,
    disabledBorder: border,
    focusedBorder: border,
    errorBorder: errorBorder,
    focusedErrorBorder: errorBorder,
  );
}

/// Shared desktop pill search input: matches the right-pane new-tab card color
/// (`surfaceSecondary` + subtle `0.8px` hairline border) and keeps identical
/// appearance whether idle, hovered, or focused.
class DesktopSearchField extends StatefulWidget {
  const DesktopSearchField({
    super.key,
    this.fieldKey,
    this.controller,
    this.focusNode,
    required this.hintText,
    this.onChanged,
    this.onSubmitted,
    this.onClear,
    this.height = 36,
    this.fontSize = 13,
    this.iconSize = 15,
    this.horizontalPadding = 12,
    this.translucentSurface = false,
    this.unfocusOnTapOutside = false,
    this.clearTooltip = '清空搜索',
  });

  final Key? fieldKey;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onClear;
  final double height;
  final double fontSize;
  final double iconSize;
  final double horizontalPadding;

  /// When true (e.g. inside a translucent macOS vibrancy sidebar), uses a
  /// subtle translucent ink veil instead of an opaque surface fill so the
  /// sidebar material shows through cleanly.
  final bool translucentSurface;
  final bool unfocusOnTapOutside;
  final String clearTooltip;

  @override
  State<DesktopSearchField> createState() => _DesktopSearchFieldState();
}

class _DesktopSearchFieldState extends State<DesktopSearchField> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(
        _onTextChanged,
      );
      _controller.addListener(_onTextChanged);
    }
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _ownedController?.dispose();
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _handleClear() {
    if (widget.onClear != null) {
      widget.onClear!();
    } else {
      _controller.clear();
      widget.onChanged?.call('');
    }
    _focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final hasQuery = _controller.text.isNotEmpty;
    final radius = widget.height / 2;
    final fillColor = widget.translucentSurface
        ? palette.textPrimary.withValues(alpha: isDark ? 0.065 : 0.055)
        : desktopInputFillColor(context);
    final borderColor = widget.translucentSurface
        ? palette.textPrimary.withValues(alpha: isDark ? 0.09 : 0.085)
        : desktopInputBorderColor(context);

    Widget shell = MouseRegion(
      cursor: SystemMouseCursors.text,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _focusNode.requestFocus,
        child: Container(
          height: widget.height,
          decoration: BoxDecoration(
            color: fillColor,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: borderColor,
              width: kDesktopInputBorderWidth,
            ),
          ),
          padding: EdgeInsets.only(
            left: widget.horizontalPadding,
            right: hasQuery ? 6 : widget.horizontalPadding,
          ),
          child: Row(
            children: [
              Icon(
                LucideIcons.search,
                size: widget.iconSize,
                color: palette.textTertiary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: widget.fieldKey,
                  controller: _controller,
                  focusNode: _focusNode,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  textInputAction: TextInputAction.search,
                  cursorWidth: 1.5,
                  cursorColor: palette.accentPrimary,
                  style: TextStyle(
                    fontSize: widget.fontSize,
                    height: 1.35,
                    color: palette.textPrimary,
                  ),
                  decoration: InputDecoration(
                    filled: false,
                    fillColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    isDense: true,
                    isCollapsed: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
                    hintText: widget.hintText,
                    hintStyle: TextStyle(
                      fontSize: widget.fontSize,
                      height: 1.35,
                      color: palette.textTertiary,
                    ),
                  ),
                ),
              ),
              if (hasQuery) ...[
                const SizedBox(width: 4),
                DesktopToolbarIconButton(
                  tooltip: widget.clearTooltip,
                  icon: LucideIcons.x,
                  size: (widget.height - 12).clamp(22.0, 26.0),
                  iconSize: 13.5,
                  borderRadius: 12,
                  foregroundColor: palette.textTertiary,
                  onPressed: _handleClear,
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (widget.unfocusOnTapOutside) {
      shell = TapRegion(
        onTapOutside: (_) {
          if (_focusNode.hasFocus) _focusNode.unfocus();
        },
        child: shell,
      );
    }

    return shell;
  }
}
