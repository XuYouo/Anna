import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/chat_composer_surface.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';

void main() {
  Widget wrapComposer({
    required Widget child,
    Brightness brightness = Brightness.light,
  }) {
    return MaterialApp(
      theme: desktopThemeData(brightness),
      darkTheme: desktopThemeData(Brightness.dark),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      builder: (_, child) => LiquidGlassScope(
        enabled: true,
        child: LiquidGlassHost(enabled: true, child: child!),
      ),
      home: Scaffold(body: child),
    );
  }

  Widget buildComposer({
    required String draft,
    required ValueChanged<String> onDraftChanged,
    required VoidCallback onSend,
    bool workspaceOpen = true,
    VoidCallback? onCustomModel,
  }) {
    return DesktopComposer(
      conversationId: 'layout',
      initialDraft: draft,
      onDraftChanged: onDraftChanged,
      attachments: const [
        DesktopAttachment(path: '/tmp/a.dart', name: 'a.dart', size: 2048),
      ],
      onAddAttachments: () {},
      onRemoveAttachment: (_) {},
      busy: false,
      sending: false,
      onSend: onSend,
      onCancel: () {},
      sendWithEnter: true,
      presets: kDefaultAgentCliPresets,
      presetId: 'claude-code',
      onPresetChanged: (_) {},
      modelOptions: const [
        DesktopChoiceOption(
          id: 'model',
          label: 'Example model with a very long label for narrow widths',
        ),
      ],
      selectedModelId: 'model',
      onModelChanged: (_) {},
      onCustomModel: onCustomModel,
      modeOptions: const [
        DesktopChoiceOption(
          id: 'mode',
          label: 'Ask before editing every single file',
        ),
      ],
      selectedModeId: 'mode',
      onModeChanged: (_) {},
      onOpenWorkspace: () {},
      workspaceOpen: workspaceOpen,
      onDispatch: () {},
      cwd: '/tmp/project',
    );
  }

  testWidgets('切换项目面板和侧栏后，保留草稿且仍可直接发送', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var sends = 0;
    var draft = '';
    const field = ValueKey('desktop-composer-field');
    const send = ValueKey('desktop-send-button');
    for (final (width, sidebar, tools) in [
      (1280.0, 250.0, 420.0),
      (960.0, 0.0, 420.0),
      (960.0, 250.0, 0.0),
      (960.0, 250.0, 420.0),
    ]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pumpWidget(
        wrapComposer(
          child: Row(
            children: [
              SizedBox(width: sidebar),
              Expanded(
                child: buildComposer(
                  draft: draft,
                  onDraftChanged: (value) => draft = value,
                  onSend: () => sends++,
                  workspaceOpen: tools > 0,
                ),
              ),
              SizedBox(width: tools),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (draft.isEmpty) {
        await tester.enterText(find.byKey(field), '检查本地变更');
        await tester.pump();
      }
      expect(find.text('检查本地变更'), findsOneWidget);
      expect(find.byKey(send).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.byKey(send));
    await tester.pump();
    expect(sends, 1);
  });

  for (final width in <double>[420, 540, 610, 960]) {
    testWidgets('宽度 ${width.toInt()} 下桌面紧凑输入卡复用玻璃表面且无溢出（含展开菜单）', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var customModelTaps = 0;

      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          wrapComposer(
            brightness: brightness,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: buildComposer(
                draft: '桌面窄宽度草稿',
                onDraftChanged: (_) {},
                onSend: () {},
                onCustomModel: () => customModelTaps++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.byType(ChatComposerSurface), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(DesktopComposer),
            matching: find.byType(LiquidGlass),
          ),
          findsWidgets,
        );
        expect(
          find.byKey(const ValueKey('chat-minimal-composer')),
          findsOneWidget,
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('desktop-send-button'))),
          const Size(30, 30),
        );
        expect(
          tester.getSize(find.byKey(const ValueKey('desktop-attach-button'))),
          const Size(28, 28),
        );
        final field = tester.widget<TextField>(
          find.byKey(const ValueKey('desktop-composer-field')),
        );
        expect(field.controller!.text, '桌面窄宽度草稿');
        expect(
          find.byKey(const ValueKey('desktop-send-button')).hitTestable(),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('desktop-model-selector')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (brightness == Brightness.light) {
          await tester.tapAt(const Offset(4, 4));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
      }
      await tester.tap(find.text('自定义模型…'));
      await tester.pumpAndSettle();
      expect(customModelTaps, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
