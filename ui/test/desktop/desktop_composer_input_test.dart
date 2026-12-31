import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_dictation.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/chat_composer_surface.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';

class _Dictation implements DesktopDictation {
  var result = Completer<String?>();
  ValueChanged<String>? preview;
  int cancelled = 0;
  int started = 0;

  @override
  Future<String?> listen(String locale, ValueChanged<String> onPreview) {
    started++;
    preview = onPreview;
    result = Completer<String?>();
    return result.future;
  }

  @override
  Future<void> stop({bool cancel = false}) async {
    if (cancel) {
      cancelled++;
    } else {
      result.complete('听写文本');
    }
  }
}

void main() {
  const modelOptions = [
    DesktopChoiceOption(id: 'm1', label: 'Sonnet 4'),
    DesktopChoiceOption(id: 'm2', label: 'Opus 4'),
  ];
  const modeOptions = [
    DesktopChoiceOption(id: 'ask', label: '默认模式'),
    DesktopChoiceOption(id: 'plan', label: '计划模式'),
  ];

  Widget wrap(
    Widget child, {
    Brightness brightness = Brightness.light,
    bool glassEnabled = true,
  }) {
    return MaterialApp(
      theme: desktopThemeData(brightness),
      darkTheme: desktopThemeData(Brightness.dark),
      themeMode: brightness == Brightness.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      locale: const Locale('zh'),
      // Mirrors desktopThemeData/buildDesktopAppBuilderContent ownership: the
      // app-level scope and host wrap Navigator so overlays share preference.
      builder: (context, navChild) => LiquidGlassScope(
        enabled: glassEnabled,
        quality: LiquidGlassQuality.standard,
        child: LiquidGlassHost(
          enabled: glassEnabled,
          child: navChild ?? const SizedBox.shrink(),
        ),
      ),
      home: Scaffold(
        body: Align(alignment: Alignment.bottomCenter, child: child),
      ),
    );
  }

  Widget buildComposer({
    Key? key,
    String? conversationId = 'c1',
    String initialDraft = '',
    ValueChanged<String>? onDraftChanged,
    List<DesktopAttachment> attachments = const [],
    VoidCallback? onAddAttachments,
    void Function(String)? onRemoveAttachment,
    bool busy = false,
    bool sending = false,
    VoidCallback? onSend,
    VoidCallback? onCancel,
    VoidCallback? onSteer,
    bool preferSteer = false,
    bool sendWithEnter = true,
    ValueChanged<AgentCliPreset>? onPresetChanged,
    ValueChanged<String>? onModelChanged,
    VoidCallback? onCustomModel,
    ValueChanged<String>? onModeChanged,
    FocusNode? externalFocusNode,
    List<Map<String, dynamic>> commands = const [],
    String cwd = '/work/app',
    ValueChanged<String>? onMention,
  }) {
    return DesktopComposer(
      key: key,
      conversationId: conversationId,
      initialDraft: initialDraft,
      onDraftChanged: onDraftChanged ?? (_) {},
      attachments: attachments,
      onAddAttachments: onAddAttachments ?? () {},
      onRemoveAttachment: onRemoveAttachment ?? (_) {},
      busy: busy,
      sending: sending,
      onSend: onSend ?? () {},
      onCancel: onCancel ?? () {},
      onSteer: onSteer,
      preferSteer: preferSteer,
      queueEnabled: true,
      sendWithEnter: sendWithEnter,
      presets: kDefaultAgentCliPresets,
      presetId: 'claude-code',
      onPresetChanged: onPresetChanged,
      modelOptions: modelOptions,
      selectedModelId: 'm1',
      onModelChanged: onModelChanged ?? (_) {},
      onCustomModel: onCustomModel,
      modeOptions: modeOptions,
      selectedModeId: 'ask',
      onModeChanged: onModeChanged ?? (_) {},
      externalFocusNode: externalFocusNode,
      cwd: cwd,
      commands: commands,
      onMention: onMention,
    );
  }

  testWidgets('本机听写只插入光标处，组词中不启动，取消和切换后丢弃延迟结果', (tester) async {
    final speech = _Dictation();
    desktopDictation = speech;
    addTearDown(() => desktopDictation = null);
    var sent = 0;
    await tester.pumpWidget(wrap(buildComposer(onSend: () => sent++)));
    final mic = find.byKey(const ValueKey('desktop-dictation-button'));
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    final editor = tester.widget<TextField>(field).controller!;
    await tester.tap(field);
    editor.value = const TextEditingValue(
      text: 'ni',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    await tester.pump();
    await tester.tap(mic);
    await tester.pump();
    expect(speech.started, 0);
    editor.value = const TextEditingValue(
      text: '前后',
      selection: TextSelection.collapsed(offset: 1),
    );
    await tester.tap(mic);
    await tester.pump();
    expect(speech.started, 1);
    speech.preview!('听写预览');
    await tester.pump();
    expect(find.text('听写预览'), findsOneWidget);
    expect(editor.text, '前后');
    await tester.tap(mic);
    await tester.pump();
    expect(editor.text, '前听写文本后');
    expect(sent, 0);
    await tester.tap(mic);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    speech.result.complete('已经取消');
    await tester.pump();
    expect(speech.cancelled, 1);
    expect(editor.text, '前听写文本后');
    await tester.tap(mic);
    await tester.pump();
    await tester.pumpWidget(
      wrap(buildComposer(conversationId: 'c2', initialDraft: '另一段对话')),
    );
    speech.result.complete('旧的结果');
    await tester.pump();
    expect(speech.cancelled, 2);
    expect(editor.text, '另一段对话');
    expect(sent, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中按偏好选择排队或即时补充，另一快捷键反转一次，附件和命令只排队', (tester) async {
    final actions = <String>[];
    for (final enter in [true, false]) {
      for (final steering in [true, false]) {
        await tester.pumpWidget(
          wrap(
            buildComposer(
              busy: true,
              sendWithEnter: enter,
              preferSteer: steering,
              onSend: () => actions.add('queue'),
              onSteer: () => actions.add('steer'),
            ),
          ),
        );
        final field = find.byKey(const ValueKey('desktop-composer-field'));
        await tester.enterText(field, '新要求');
        await tester.pump();
        expect(
          find.byKey(const ValueKey('desktop-steer-button')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('desktop-stop-button')), findsNothing);
        expect(
          find.byKey(const ValueKey('desktop-enqueue-button')),
          findsOneWidget,
        );
        Future<void> key(bool opposite) async {
          final meta = opposite || !enter;
          final shift = opposite && !enter;
          if (meta) await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          if (shift) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          if (meta) await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pump();
        }

        await key(false);
        await key(true);
        expect(actions, steering ? ['steer', 'queue'] : ['queue', 'steer']);
        actions.clear();
        await tester.enterText(field, '/review path');
        await tester.pump();
        await key(false);
        await key(true);
        expect(actions, ['queue', 'queue']);
        actions.clear();
      }
    }
    await tester.pumpWidget(
      wrap(
        buildComposer(
          busy: true,
          preferSteer: true,
          attachments: [DesktopAttachment.fromPath('/tmp/image.png')],
          onSend: () => actions.add('queue'),
          onSteer: () => actions.add('steer'),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '检查附件');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(actions, ['queue']);
  });

  Future<void> pumpComposer(
    WidgetTester tester, {
    Key? key,
    String? conversationId = 'c1',
    String initialDraft = '',
    ValueChanged<String>? onDraftChanged,
    List<DesktopAttachment> attachments = const [],
    VoidCallback? onAddAttachments,
    void Function(String)? onRemoveAttachment,
    bool busy = false,
    bool sending = false,
    VoidCallback? onSend,
    VoidCallback? onCancel,
    bool sendWithEnter = true,
    ValueChanged<AgentCliPreset>? onPresetChanged,
    ValueChanged<String>? onModelChanged,
    VoidCallback? onCustomModel,
    ValueChanged<String>? onModeChanged,
    FocusNode? externalFocusNode,
    double width = 680,
    bool glassEnabled = true,
  }) {
    return tester.pumpWidget(
      wrap(
        SizedBox(
          width: width,
          child: buildComposer(
            key: key,
            conversationId: conversationId,
            initialDraft: initialDraft,
            onDraftChanged: onDraftChanged,
            attachments: attachments,
            onAddAttachments: onAddAttachments,
            onRemoveAttachment: onRemoveAttachment,
            busy: busy,
            sending: sending,
            onSend: onSend,
            onCancel: onCancel,
            sendWithEnter: sendWithEnter,
            onPresetChanged: onPresetChanged,
            onModelChanged: onModelChanged,
            onCustomModel: onCustomModel,
            onModeChanged: onModeChanged,
            externalFocusNode: externalFocusNode,
          ),
        ),
        glassEnabled: glassEnabled,
      ),
    );
  }

  testWidgets('技能在正文中按原名补全，列表等长时也跟随智能体刷新', (tester) async {
    var draft = '';
    Widget composer(String skill) => wrap(
      buildComposer(
        initialDraft: draft,
        commands: [
          {'name': skill, 'description': '检查完整性'},
          {'name': 'review'},
        ],
        onDraftChanged: (v) => draft = v,
      ),
    );
    await tester.pumpWidget(composer(r'$check'));
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, r'先用 $ch');
    await tester.pumpAndSettle();
    expect(find.text(r'$check'), findsOneWidget);
    expect(find.text('/review'), findsNothing);
    await tester.pumpWidget(composer(r'$change'));
    await tester.pumpAndSettle();
    expect(find.text(r'$check'), findsNothing);
    expect(find.text(r'$change'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(draft, r'先用 $change ');
    await tester.enterText(field, r'/$');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer-suggestions')), findsNothing);
  });

  testWidgets('斜杠提示包含 Agent 命令，Tab 补全，方向键切换，Esc 关闭，中文输入不触发发送', (tester) async {
    var draft = '';
    var submitted = 0;
    await tester.pumpWidget(
      wrap(
        buildComposer(
          commands: const [
            {'name': 'review', 'description': '检查当前改动'},
          ],
          onDraftChanged: (s) => draft = s,
          onSend: () => submitted++,
        ),
      ),
    );
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, '/re');
    await tester.pumpAndSettle();
    expect(find.text('/review'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('composer-suggestions')),
        matching: find.byType(Icon),
      ),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(draft, '/review ');
    expect(submitted, 0);
    await tester.enterText(field, '/c');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(draft, '/context ');
    expect(submitted, 0);
    await tester.enterText(field, '/co');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer-suggestions')), findsNothing);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '/co',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(submitted, 0);
    await tester.enterText(field, '/compact');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(submitted, 1);
  });

  testWidgets('@ 引用真实项目文件，保留正文，切换会话取消旧查找', (tester) async {
    final temp = Directory.systemTemp.createTempSync('omni_completion_');
    addTearDown(() => temp.deleteSync(recursive: true));
    File('${temp.path}/guide.md').writeAsStringSync('notes');
    var draft = '';
    final attached = <String>[];
    Widget body(String id) => wrap(
      buildComposer(
        conversationId: id,
        cwd: temp.path,
        onDraftChanged: (text) => draft = text,
        onMention: attached.add,
      ),
    );
    await tester.pumpWidget(body('one'));
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, '请读 @gui');
    await tester.pump(const Duration(milliseconds: 120));
    for (var i = 0; i < 30 && find.text('guide.md').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer-suggestions')), findsOneWidget);
    await tester.tap(find.text('guide.md').first);
    await tester.pumpAndSettle();
    expect(draft, '请读 ');
    expect(attached.single, '${temp.resolveSymbolicLinksSync()}/guide.md');
    await tester.enterText(field, '@guide');
    await tester.pumpWidget(body('other'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer-suggestions')), findsNothing);
    expect(attached, hasLength(1));
  });

  testWidgets('桌面紧凑输入卡复用共享 ChatComposerSurface 与紧凑桌面按钮比例', (tester) async {
    await pumpComposer(tester);
    await tester.pumpAndSettle();

    expect(find.byType(ChatComposerSurface), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-minimal-composer')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const ValueKey('desktop-send-button'))),
      const Size(30, 30),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('desktop-attach-button'))),
      const Size(28, 28),
    );
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-input-send-or-stop-button')),
      findsNothing,
    );
  });

  testWidgets('玻璃偏好完全跟随外层 LiquidGlassScope，不内嵌强制开启包装', (tester) async {
    for (final glassEnabled in <bool>[false, true, false]) {
      await pumpComposer(tester, glassEnabled: glassEnabled);
      await tester.pumpAndSettle();

      final composerFinder = find.byType(DesktopComposer);
      final surfaceElement = tester.element(find.byType(ChatComposerSurface));
      expect(LiquidGlassScope.of(surfaceElement), glassEnabled);
      expect(
        find.descendant(
          of: composerFinder,
          matching: find.byType(LiquidGlassHost),
        ),
        findsNothing,
      );
      final liquidGlassPanes = find.descendant(
        of: composerFinder,
        matching: find.byType(LiquidGlass),
      );
      if (glassEnabled) {
        expect(liquidGlassPanes, findsWidgets);
      } else {
        expect(liquidGlassPanes, findsNothing);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('外部焦点节点不被销毁，草稿随会话切换与外部更新同步', (tester) async {
    final composerKey = GlobalKey<DesktopComposerState>();
    final externalFocus = FocusNode();
    addTearDown(externalFocus.dispose);
    var convId = 'c1';
    var initialDraft = '';
    String? lastDraft;

    Future<void> pumpState() => tester.pumpWidget(
      wrap(
        DesktopComposer(
          key: composerKey,
          conversationId: convId,
          initialDraft: initialDraft,
          onDraftChanged: (v) => lastDraft = v,
          attachments: const [],
          onAddAttachments: () {},
          onRemoveAttachment: (_) {},
          busy: false,
          sending: false,
          onSend: () {},
          onCancel: () {},
          sendWithEnter: true,
          presets: kDefaultAgentCliPresets,
          presetId: 'claude-code',
          externalFocusNode: externalFocus,
          cwd: '/work/app',
        ),
      ),
    );

    await pumpState();
    await tester.pumpAndSettle();
    const fieldFinder = ValueKey('desktop-composer-field');
    await tester.enterText(find.byKey(fieldFinder), '会话一草稿');
    await tester.pump();
    expect(lastDraft, '会话一草稿');

    composerKey.currentState!.setDraftText('代码片段填充');
    await tester.pump();
    expect(composerKey.currentState!.currentText, '代码片段填充');
    expect(lastDraft, '代码片段填充');

    // Switch conversation: controller adopts the new conversation draft.
    convId = 'c2';
    initialDraft = '会话二草稿';
    await pumpState();
    await tester.pump();
    expect(composerKey.currentState!.currentText, '会话二草稿');

    // External draft refill while field is focused (e.g. quote / failed prompt).
    composerKey.currentState!.requestComposerFocus();
    await tester.pump();
    expect(externalFocus.hasFocus, isTrue);
    initialDraft = '外部填入的新草稿';
    await pumpState();
    await tester.pump();
    expect(composerKey.currentState!.currentText, '外部填入的新草稿');

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Focus(focusNode: externalFocus, child: const SizedBox()),
      ),
    );
    externalFocus.requestFocus();
    expect(externalFocus.hasFocus, isTrue);
  });

  testWidgets('Enter 发送、Shift+Enter 换行、关闭后 Enter 换行与 ⌘Enter 发送', (
    tester,
  ) async {
    var sent = 0;
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await pumpComposer(
      tester,
      initialDraft: 'hello',
      sendWithEnter: true,
      onSend: () => sent++,
      externalFocusNode: focusNode,
    );
    await tester.pumpAndSettle();
    focusNode.requestFocus();
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('desktop-composer-field')),
    );
    expect(textField.keyboardType, TextInputType.multiline);
    expect(textField.textInputAction, TextInputAction.newline);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, 1);
    final controller = textField.controller!;
    expect(controller.text, 'hello');

    // Hardware Shift+Enter is left to the IME; simulate the engine's newline delta.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(sent, 1);
    tester.testTextInput.updateEditingValue(
      TextEditingValue(
        text: '${controller.text}\n',
        selection: TextSelection.collapsed(offset: controller.text.length + 1),
      ),
    );
    await tester.pump();
    expect(controller.text, contains('\n'));

    await pumpComposer(
      tester,
      initialDraft: controller.text,
      sendWithEnter: false,
      externalFocusNode: focusNode,
      onSend: () => sent++,
    );
    await tester.pumpAndSettle();
    focusNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(sent, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(sent, 3);
  });

  testWidgets('发送前禁用重复提交，运行时有内容改成排队按钮，清空后可停止', (tester) async {
    var sent = 0;
    var cancelled = 0;
    await pumpComposer(
      tester,
      initialDraft: '内容',
      sending: true,
      onSend: () => sent++,
    );
    await tester.pumpAndSettle();
    final sendIconButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('desktop-send-button')),
    );
    expect(sendIconButton.onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    expect(sent, 0);

    await pumpComposer(
      tester,
      initialDraft: '内容',
      onSend: () => sent++,
      onCancel: () => cancelled++,
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('desktop-composer-field')),
          )
          .enabled,
      isTrue,
    );

    await pumpComposer(
      tester,
      conversationId: null,
      initialDraft: '内容',
      onSend: () => sent++,
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('desktop-composer-field')),
          )
          .enabled,
      isFalse,
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('desktop-send-button')))
          .onPressed,
      isNull,
    );

    await pumpComposer(
      tester,
      initialDraft: '内容',
      busy: true,
      onCancel: () => cancelled++,
      onSend: () => sent++,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('desktop-send-button')), findsNothing);
    expect(find.byKey(const ValueKey('desktop-stop-button')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('desktop-enqueue-button')));
    expect(sent, 1);
    expect(cancelled, 0);
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      '',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('desktop-enqueue-button')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('desktop-stop-button')));
    expect(cancelled, 1);
    expect(sent, 1);
  });

  testWidgets('附件入口、自定义模型、Agent 预设与模式回调完整', (tester) async {
    var attachTaps = 0;
    String? removedPath;
    AgentCliPreset? pickedPreset;
    String? pickedModel;
    var customModelTaps = 0;
    String? pickedMode;

    await pumpComposer(
      tester,
      attachments: const [
        DesktopAttachment(
          path: '/tmp/readme.md',
          name: 'readme.md',
          size: 1024,
        ),
      ],
      onAddAttachments: () => attachTaps++,
      onRemoveAttachment: (path) => removedPath = path,
      onPresetChanged: (p) => pickedPreset = p,
      onModelChanged: (id) => pickedModel = id,
      onCustomModel: () => customModelTaps++,
      onModeChanged: (id) => pickedMode = id,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('desktop-attach-button')));
    expect(attachTaps, 1);

    await tester.tap(
      find.byKey(const ValueKey('remove-attachment-/tmp/readme.md')),
    );
    expect(removedPath, '/tmp/readme.md');

    // Model menu: custom model row and normal model selection.
    await tester.tap(find.byKey(const ValueKey('desktop-model-selector')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('自定义模型…'));
    await tester.pumpAndSettle();
    expect(customModelTaps, 1);

    await tester.tap(find.byKey(const ValueKey('desktop-model-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Opus 4'));
    await tester.pumpAndSettle();
    expect(pickedModel, 'm2');

    // Agent preset selector.
    await tester.tap(find.text('Claude Code'));
    await tester.pumpAndSettle();
    final otherPreset = kDefaultAgentCliPresets.firstWhere(
      (p) => p.id != 'claude-code',
    );
    await tester.tap(find.text(otherPreset.name).last);
    await tester.pumpAndSettle();
    expect(pickedPreset?.id, otherPreset.id);

    // Mode selector.
    await tester.tap(find.text('默认模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('计划模式'));
    await tester.pumpAndSettle();
    expect(pickedMode, 'plan');

    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭玻璃时菜单、附件增删与 Enter/Shift+Enter/⌘Enter 回车均正常', (tester) async {
    var attachTaps = 0;
    String? removedPath;
    String? pickedModel;
    String? pickedMode;
    var customModelTaps = 0;
    var sent = 0;
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);

    await pumpComposer(
      tester,
      glassEnabled: false,
      initialDraft: '玻璃关闭下发送',
      attachments: const [
        DesktopAttachment(path: '/tmp/a.txt', name: 'a.txt', size: 2048),
      ],
      onAddAttachments: () => attachTaps++,
      onRemoveAttachment: (path) => removedPath = path,
      onModelChanged: (id) => pickedModel = id,
      onCustomModel: () => customModelTaps++,
      onModeChanged: (id) => pickedMode = id,
      onSend: () => sent++,
      externalFocusNode: focusNode,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Attachments render through the shared preview row and remove directly.
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('remove-attachment-/tmp/a.txt')),
    );
    expect(removedPath, '/tmp/a.txt');
    await tester.tap(find.byKey(const ValueKey('desktop-attach-button')));
    expect(attachTaps, 1);

    // Model and mode glass menus fall back to solid menus without blocking taps.
    await tester.tap(find.byKey(const ValueKey('desktop-model-selector')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Opus 4'));
    await tester.pumpAndSettle();
    expect(pickedModel, 'm2');

    await tester.tap(find.byKey(const ValueKey('desktop-model-selector')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义模型…'));
    await tester.pumpAndSettle();
    expect(customModelTaps, 1);

    await tester.tap(find.text('默认模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('计划模式'));
    await tester.pumpAndSettle();
    expect(pickedMode, 'plan');

    // No leftover popup barrier; keyboard send/newline shortcuts still work.
    focusNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(sent, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(sent, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行时切换玻璃开关不丢失草稿或输入焦点', (tester) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    for (final glassEnabled in <bool>[false, true, false]) {
      await pumpComposer(
        tester,
        glassEnabled: glassEnabled,
        initialDraft: '切换玻璃保留的草稿',
        externalFocusNode: focusNode,
      );
      await tester.pumpAndSettle();
      focusNode.requestFocus();
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('desktop-composer-field')),
            )
            .controller!
            .text,
        '切换玻璃保留的草稿',
      );
      expect(tester.takeException(), isNull);
    }
  });
}
