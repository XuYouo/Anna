import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/services/model_vendor_catalog.dart';
import 'package:ui/services/provider_presets.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/widgets/model_identity_label.dart';
import 'package:ui/widgets/provider_preset_strip.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'all local presets, vendor groups and supplied endpoints have artwork',
    () async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final actual = manifest
          .listAssets()
          .where(
            (a) =>
                a.startsWith('assets/provider_icons/') && !a.endsWith('.txt'),
          )
          .toSet();
      final expected = {
        for (final item in ModelBrand.values) ...[
          item.asset,
          item.monochromeAsset,
        ],
      };
      expect(actual, unorderedEquals(expected));
      expect(
        await rootBundle.loadString('assets/provider_icons/LICENSE.txt'),
        contains('Copyright (c) 2023 LobeHub'),
      );
      expect(ModelBrand.codex.asset, 'assets/provider_icons/codex.svg');
      expect(
        ModelBrand.codex.monochromeAsset,
        'assets/provider_icons/codex.svg',
      );
      for (final preset in kDefaultAgentCliPresets) {
        expect(
          AgentBrandIcon.hasKnownBrand(preset.id),
          isTrue,
          reason: preset.id,
        );
      }
      for (final vendor in ModelVendorCatalog.vendors) {
        expect(ModelVendorCatalog.byKey(vendor.key), same(vendor));
        expect(actual, contains(vendor.brand.asset));
      }
      for (final preset in kProviderPresets.where((item) => !item.isCustom)) {
        final icon = ProviderVendorIcon.preset(preset);
        expect(icon.brand, isNotNull, reason: preset.label);
      }
    },
  );

  test(
    'model, provider, executable and historical agent aliases stay distinct',
    () {
      for (final entry in {
        'codex-remote': ModelBrand.codex,
        'claude-agent-acp': ModelBrand.claudecode,
        'Claude Code': ModelBrand.claudecode,
        'registry-claude-acp': ModelBrand.claudecode,
        'registry-gemini': ModelBrand.geminicli,
        'registry-kimi-code': ModelBrand.kimi,
        'registry-opencode-v2': ModelBrand.opencode,
        'antigravity-acp': ModelBrand.antigravity,
        'registry-github-copilot-cli': ModelBrand.githubcopilot,
        'omnibot-pi-acp': ModelBrand.pi,
        'deepseek_harness': ModelBrand.deepseek,
        'registry-qwen-code': ModelBrand.qwen,
      }.entries) {
        expect(ModelBrand.forAgent(entry.key), entry.value, reason: entry.key);
      }
      expect(ModelBrand.forAgent('custom-codex-wrapper'), isNull);
      expect(ModelBrand.forAgent('../openai.svg'), isNull);
      expect(AgentBrandIcon.normalizeAgentId(' CODEX-REMOTE '), 'codex-acp');
      expect(ModelVendorCatalog.groupKeyFor('qwen3-32b'), 'alibaba');
      expect(ModelVendorCatalog.groupKeyFor('grok-4'), 'xai');
      expect(ModelVendorCatalog.groupKeyFor('claude-sonnet-4'), 'anthropic');
      for (final entry in {
        'openai/gpt-5.4': ModelBrand.openai,
        'anthropic/claude-sonnet-4': ModelBrand.claude,
        'OpenRouter/google/gemini-2.5-pro': ModelBrand.gemini,
        'qwen/qwen3-32b': ModelBrand.qwen,
        'x-ai/grok-4': ModelBrand.grok,
        'moonshotai/kimi-k2': ModelBrand.kimi,
        'z-ai/glm-4.5': ModelBrand.chatglm,
        'deepseek/deepseek-chat': ModelBrand.deepseek,
      }.entries) {
        expect(
          ProviderVendorIcon.model(entry.key, providerId: 'openrouter').brand,
          entry.value,
          reason: entry.key,
        );
      }
      expect(
        ProviderVendorIcon.model(
          'local',
          displayName: 'Claude Sonnet 4',
          providerId: 'openrouter',
        ).brand,
        ModelBrand.claude,
      );
      expect(
        ProviderVendorIcon.model('internal', ownedBy: 'mistralai').brand,
        ModelBrand.mistral,
      );
      expect(
        ProviderVendorIcon.model(
          'internal',
          baseUrl: 'https://openrouter.ai/api/v1',
        ).brand,
        ModelBrand.openrouter,
      );
      expect(
        ProviderVendorIcon.provider(
          sourceType: 'openai-compatible',
          baseUrl: 'https://api.deepseek.com',
          name: 'OpenAI',
        ).brand,
        ModelBrand.deepseek,
      );
      expect(
        ProviderVendorIcon.provider(baseUrl: 'https://team.openai.azure.com/v1')
            .brand,
        ModelBrand.azure,
      );
      expect(
        ProviderVendorIcon.provider(
          baseUrl: 'https://openai.com.invalid/anthropic.com',
        ).brand,
        isNull,
      );
      expect(
        ProviderVendorIcon.provider(
          baseUrl: 'http://127.0.0.1:11434/v1',
          name: 'Ollama',
        ).brand,
        ModelBrand.ollama,
      );
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'bundled logos paint in both natural and tinted styles on $brightness',
      (tester) async {
        final key = GlobalKey();
        final dark = brightness == Brightness.dark;
        final foreground = dark ? Colors.white : Colors.black;
        final background = dark ? Colors.black : Colors.white;
        const side = 32;
        const columns = 20;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: RepaintBoundary(
                key: key,
                child: ColoredBox(
                  color: background,
                  child: SizedBox(
                    width: side * columns.toDouble(),
                    child: Wrap(
                      children: [
                        for (final brand in ModelBrand.values)
                          for (final tinted in [false, true])
                            SizedBox.square(
                              dimension: side.toDouble(),
                              child: Center(
                                child: ModelBrandIcon(
                                  brand,
                                  size: 24,
                                  tint: tinted ? foreground : null,
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.runAsync(() async {
          for (final brand in ModelBrand.values.where(
            (b) => b.asset.endsWith('.png'),
          )) {
            await precacheImage(AssetImage(brand.asset), key.currentContext!);
          }
        });
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final pixels = await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage();
          try {
            return await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          } finally {
            image.dispose();
          }
        });
        final bad = <String>[];
        for (var index = 0; index < ModelBrand.values.length * 2; index++) {
          final x = index % columns * side;
          final y = index ~/ columns * side;
          var visible = 0;
          for (var dy = 0; dy < side; dy++) {
            for (var dx = 0; dx < side; dx++) {
              final offset = ((y + dy) * side * columns + x + dx) * 4;
              if (List.generate(
                3,
                (c) => pixels!.getUint8(offset + c),
              ).any((channel) => dark ? channel > 60 : channel < 195)) {
                visible++;
              }
            }
          }
          if (visible < 20) {
            final brand = ModelBrand.values[index ~/ 2];
            bad.add(index.isEven ? brand.asset : brand.monochromeAsset);
          }
        }
        expect(bad, isEmpty);
      },
    );
  }

  testWidgets(
    'provider scope changes artwork without rewriting the conversation id',
    (tester) async {
      const id = 'provider-17';
      for (final brand in [ModelBrand.openrouter, ModelBrand.ollama]) {
        await tester.pumpWidget(
          MaterialApp(
            home: ModelBrandScope(
              brands: {id: brand},
              child: const Column(
                children: [
                  AgentBrandIcon(agentId: id),
                  ModelIdentityLabel(modelId: 'private', fallbackAgentId: id),
                  ModelIdentityLabel(
                    modelId: 'claude-sonnet-4',
                    fallbackAgentId: id,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<AgentBrandIcon>(find.byType(AgentBrandIcon)).agentId,
          id,
        );
        expect(
          tester
              .widgetList<ModelBrandIcon>(find.byType(ModelBrandIcon))
              .map((w) => w.brand),
          [brand, brand, ModelBrand.claude],
        );
      }
    },
  );

  for (final size in [
    const Size(320, 660),
    const Size(800, 600),
    const Size(1024, 800),
  ]) {
    testWidgets(
      'preset strip remains usable and returns the selected service at $size',
      (tester) async {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        String? chosen;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ProviderPresetStrip(
                selectedValue: 'openai_compatible',
                enabled: true,
                english: true,
                onSelected: (item) => chosen = item.value,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final selected = find.byKey(
          const Key('provider-preset-chip-openai_compatible'),
        );
        expect(selected.hitTestable(), findsOneWidget);
        if (size.width == 320) {
          final first = find.byKey(
            const Key('provider-preset-chip-gemini_interactions'),
          );
          expect(first.hitTestable(), findsNothing);
          await tester.drag(
            selected,
            const Offset(1250, 0),
            kind: ui.PointerDeviceKind.mouse,
          );
          await tester.pumpAndSettle();
          expect(first.hitTestable(), findsOneWidget);
          expect(chosen, isNull);
        }
        final target = find.byKey(const Key('provider-preset-chip-anthropic'));
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
        expect(chosen, 'anthropic');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
