import 'package:flutter/material.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';

/// A single identity row for model lists and detail headings. Selection,
/// search, capability tags, and actions stay with the hosting surface.
class ModelIdentityLabel extends StatelessWidget {
  const ModelIdentityLabel({
    super.key,
    required this.modelId,
    this.displayName,
    this.subtitle,
    this.ownedBy,
    this.providerId,
    this.fallbackAgentId,
    this.iconSize = 16,
    this.style,
  });

  final String modelId;
  final String? displayName;
  final String? subtitle;
  final String? ownedBy;
  final String? providerId;
  final String? fallbackAgentId;
  final double iconSize;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final label = displayName?.trim() ?? '';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ProviderVendorIcon.model(
          modelId,
          displayName: label,
          ownedBy: ownedBy,
          providerId: providerId,
          fallbackAgentId: fallbackAgentId,
          size: iconSize,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label.isEmpty ? modelId : label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
              if (subtitle != null && subtitle!.isNotEmpty)
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w400,
                    height: 1.25,
                    color: context.omniPalette.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
