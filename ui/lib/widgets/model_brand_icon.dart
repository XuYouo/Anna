import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/theme/theme_context.dart';

/// Maps opaque account and provider ids to their artwork for the current
/// workspace. Sessions and conversation history keep their original ids.
class ModelBrandScope extends InheritedWidget {
  const ModelBrandScope({
    super.key,
    required this.brands,
    required super.child,
  });

  final Map<String, ModelBrand> brands;

  static ModelBrand? agent(BuildContext context, String id) =>
      context
          .dependOnInheritedWidgetOfExactType<ModelBrandScope>()
          ?.brands[id] ??
      ModelBrand.forAgent(id);

  @override
  bool updateShouldNotify(ModelBrandScope oldWidget) =>
      !mapEquals(brands, oldWidget.brands);
}

/// Use the official outline when a tinted glyph is needed. Flattening the
/// color art can hide cut-outs. Two-tone SVGs also use currentColor.
class ModelBrandIcon extends StatelessWidget {
  const ModelBrandIcon(
    this.brand, {
    super.key,
    required this.size,
    this.tint,
    this.foreground,
  });

  final ModelBrand brand;
  final double size;
  final Color? tint;
  final Color? foreground;

  // These fills have little contrast against dark surfaces at menu sizes.
  static const _useOutlineOnDark = {
    ModelBrand.baidu,
    ModelBrand.deepinfra,
    ModelBrand.fireworks,
    ModelBrand.internlm,
    ModelBrand.qwen,
    ModelBrand.tencent,
  };

  @override
  Widget build(BuildContext context) {
    final asset =
        tint != null || context.isDarkTheme && _useOutlineOnDark.contains(brand)
        ? brand.monochromeAsset
        : brand.asset;
    final ink = tint ?? foreground ?? context.omniPalette.textPrimary;
    if (asset.endsWith('.png')) {
      return Image.asset(
        asset,
        width: size,
        height: size,
        color: asset == brand.monochromeAsset ? ink : null,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
      );
    }
    return SvgPicture.asset(
      asset,
      width: size,
      height: size,
      theme: SvgTheme(currentColor: ink),
      excludeFromSemantics: true,
    );
  }
}
