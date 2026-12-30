import 'package:flutter/material.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/services/model_provider_config_service.dart';
import 'package:ui/services/model_vendor_catalog.dart';
import 'package:ui/services/provider_presets.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/model_brand_icon.dart';

/// A vendor group, configured API service or individual model. Provider
/// identities are resolved separately from the products they host.
class ProviderVendorIcon extends StatelessWidget {
  const ProviderVendorIcon({
    super.key,
    this.vendor,
    this.brand,
    this.fallbackAgentId,
    this.size = 16,
    this.disabled = false,
    this.monochromeColor,
    this.forceMonochrome = false,
  });

  factory ProviderVendorIcon.preset(
    ProviderPresetOption option, {
    double size = 16,
  }) => ProviderVendorIcon.provider(
    name: option.label,
    sourceType: option.sourceType,
    baseUrl: option.baseUrl,
    vendorKey: option.vendorKey,
    size: size,
  );

  factory ProviderVendorIcon.provider({
    Key? key,
    String? name,
    String? baseUrl,
    String? sourceType,
    String? vendorKey,
    double size = 16,
  }) => ProviderVendorIcon(
    key: key,
    brand: ModelVendorCatalog.providerBrand(
      sourceType: sourceType,
      baseUrl: baseUrl,
      name: name,
    ),
    vendor: ModelVendorCatalog.byKey(vendorKey),
    size: size,
  );

  factory ProviderVendorIcon.option(
    ProviderModelOption model, {
    ModelProviderProfileSummary? profile,
    ModelBrand? fallbackBrand,
    double size = 16,
  }) => ProviderVendorIcon.model(
    model.id,
    displayName: model.displayName,
    ownedBy: model.ownedBy,
    providerId: model.modelsDevProviderId ?? profile?.sourceType,
    providerName: model.modelsDevProviderName ?? profile?.name,
    baseUrl: profile?.baseUrl,
    fallbackBrand: fallbackBrand,
    size: size,
  );

  factory ProviderVendorIcon.model(
    String id, {
    Key? key,
    String? displayName,
    String? ownedBy,
    String? providerId,
    String? providerName,
    String? baseUrl,
    ModelBrand? fallbackBrand,
    String? fallbackAgentId,
    double size = 16,
    bool disabled = false,
    Color? monochromeColor,
    bool forceMonochrome = false,
  }) {
    final identity = ModelVendorCatalog.modelIdentity(
      id,
      displayName: displayName,
      ownedBy: ownedBy,
      providerId: providerId,
      providerName: providerName,
      baseUrl: baseUrl,
    );
    return ProviderVendorIcon(
      key: key,
      brand: identity.brand ?? fallbackBrand,
      vendor: identity.vendor,
      fallbackAgentId: fallbackAgentId,
      size: size,
      disabled: disabled,
      monochromeColor: monochromeColor,
      forceMonochrome: forceMonochrome,
    );
  }

  final ModelVendorInfo? vendor;
  final ModelBrand? brand;
  final String? fallbackAgentId;
  final double size;
  final bool disabled;
  final Color? monochromeColor;
  final bool forceMonochrome;

  @override
  Widget build(BuildContext context) {
    final resolved =
        brand ??
        vendor?.brand ??
        (fallbackAgentId == null
            ? null
            : ModelBrandScope.agent(context, fallbackAgentId!));
    final color = monochromeColor ?? context.omniPalette.textPrimary;
    final icon = resolved == null
        ? Icon(Icons.auto_awesome_rounded, size: size, color: color)
        : ModelBrandIcon(
            resolved,
            size: size,
            foreground: color,
            tint: forceMonochrome ? color : null,
          );
    return SizedBox.square(
      dimension: size,
      child: disabled ? Opacity(opacity: .45, child: icon) : icon,
    );
  }
}
