import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:ui/services/provider_presets.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';

/// Reuse the same preset labels, marks and selection states in either pane.
class ProviderPresetStrip extends StatelessWidget {
  const ProviderPresetStrip({
    super.key,
    this.presets = kProviderPresets,
    required this.selectedValue,
    required this.english,
    required this.enabled,
    required this.onSelected,
  });

  final List<ProviderPresetOption> presets;
  final String selectedValue;
  final bool english;
  final bool enabled;
  final ValueChanged<ProviderPresetOption> onSelected;

  @override
  Widget build(BuildContext context) {
    final items = [
      for (final preset in presets)
        _PresetChip(
          preset: preset,
          selected: preset.value == selectedValue,
          english: english,
          enabled: enabled,
          onTap: () => onSelected(preset),
        ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        // Leave the save buttons in reach on phones and short split views.
        if (box.maxWidth >= 480 && MediaQuery.sizeOf(context).height >= 700) {
          return Wrap(spacing: 8, runSpacing: 8, children: items);
        }
        final behavior = ScrollConfiguration.of(context);
        return ScrollConfiguration(
          behavior: behavior.copyWith(
            dragDevices: {...behavior.dragDevices, PointerDeviceKind.mouse},
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: 8, children: items),
          ),
        );
      },
    );
  }
}

class _PresetChip extends StatefulWidget {
  const _PresetChip({
    required this.preset,
    required this.selected,
    required this.english,
    required this.enabled,
    required this.onTap,
  });

  final ProviderPresetOption preset;
  final bool selected;
  final bool english;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_PresetChip> createState() => _PresetChipState();
}

class _PresetChipState extends State<_PresetChip> {
  @override
  void initState() {
    super.initState();
    if (!widget.selected) return;
    // Reveal the initial choice on compact layouts without moving the form
    // vertically or re-centering the row after every click.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.selected) return;
      final position = Scrollable.maybeOf(context)?.position;
      final object = context.findRenderObject();
      if (position?.axis == Axis.horizontal && object != null) {
        position!.ensureVisible(object, alignment: .5);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final selected = widget.selected;
    final preset = widget.preset;
    return Material(
      color: selected
          ? palette.accentPrimary.withValues(
              alpha: context.isDarkTheme ? 0.22 : 0.12,
            )
          : palette.surfaceSecondary,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('provider-preset-chip-${preset.value}'),
        onTap: widget.enabled ? widget.onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? palette.accentPrimary.withValues(alpha: 0.7)
                  : palette.borderSubtle,
              width: selected ? 1.1 : 0.75,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProviderVendorIcon.preset(preset, size: 14),
              const SizedBox(width: 6),
              Text(
                preset.displayLabel(english: widget.english),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? palette.accentPrimary : palette.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
