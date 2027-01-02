import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';

Widget wrapDesktopTest(Widget child, {ThemeMode themeMode = ThemeMode.light}) {
  return MaterialApp(
    theme: desktopThemeData(Brightness.light),
    darkTheme: desktopThemeData(Brightness.dark),
    themeMode: themeMode,
    locale: const Locale('zh'),
    supportedLocales: const [Locale('zh'), Locale('en')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Scaffold(body: child),
  );
}

void main() {
  setUp(() => LegacyTextLocalizer.setResolvedLocale(const Locale('zh')));
  tearDown(() => LegacyTextLocalizer.clearResolvedLocale());

  group('DesktopSidebar', () {
    DesktopConversationRecord conv(
      String id, {
      String cwd = '/work/app',
      String? title,
      bool pinned = false,
      bool archived = false,
    }) {
      return DesktopConversationRecord(
        id: id,
        cwd: cwd,
        title: title ?? '会话 $id',
        presetId: 'claude-code',
        executable: 'claude-agent-acp',
        pinned: pinned,
        archived: archived,
        createdAt: 1,
        updatedAt: int.tryParse(id.replaceAll(RegExp(r'[^0-9]'), '')) ?? 1,
      );
    }

    testWidgets('项目分组、置顶排序、折叠分组与底部状态栏', (tester) async {
      var groupCollapsed = false;
      var newConversationTapped = 0;
      var openDirTapped = 0;
      var sidebarToggled = 0;
      var searchTapped = 0;
      var selectedId = '';
      final projects = [
        const DesktopProjectGroup(cwd: '/work/app', name: '应用项目', createdAt: 1),
      ];
      var conversations = [
        conv('c1', title: '普通会话'),
        conv('c2', title: '置顶会话', pinned: true),
      ];

      await tester.pumpWidget(
        wrapDesktopTest(
          StatefulBuilder(
            builder: (context, setState) => DesktopSidebar(
              projects: [projects.first.copyWith(collapsed: groupCollapsed)],
              conversations: conversations,
              presets: kDefaultAgentCliPresets,
              selectedConversationId: selectedId.isEmpty ? 'c2' : selectedId,
              busyIds: const {'c1'},
              attentionIds: const {},
              errorIds: const {},
              permissionIds: const {},
              activeSessionIds: const {'c1'},
              themeMode: ThemeMode.light,
              runningCount: 2,
              phoneBridgeRunning: true,
              callbacks: DesktopSidebarCallbacks(
                onNewConversation: () => newConversationTapped++,
                onNewConversationWithPreset: (_) {},
                onNewConversationInProject: (_) {},
                onOpenDirectory: () => openDirTapped++,
                onOpenSearch: () => searchTapped++,
                onSelectConversation: (id) => setState(() => selectedId = id),
                onRenameConversation: (_, _) {},
                onTogglePin: (_) {},
                onSetArchived: (_, _) {},
                onDeleteConversation: (_) {},
                onCloseSession: (_) {},
                onToggleProjectCollapsed: (cwd) =>
                    setState(() => groupCollapsed = !groupCollapsed),
                onRenameProject: (_, _) {},
                onOpenProjectInFinder: (_) {},
                onCopyProjectPath: (_) {},
                onRemoveProject: (_) {},
                onToggleSidebar: () => sidebarToggled++,
                onOpenSettings: () {},
                onThemeModeChanged: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Anna'), findsOneWidget);
      expect(find.text('应用项目'), findsOneWidget);
      expect(find.text('置顶会话'), findsOneWidget);
      expect(find.text('普通会话'), findsOneWidget);
      expect(find.text('2 个 Agent 运行中'), findsOneWidget);

      // Pinned conversation appears above normal conversation.
      final pinnedDy = tester.getTopLeft(find.text('置顶会话')).dy;
      final normalDy = tester.getTopLeft(find.text('普通会话')).dy;
      expect(pinnedDy, lessThan(normalDy));

      // Collapse project group via header tap: steady folder icon + hover chevron to right of title.
      final projectHeader = find.byKey(const ValueKey('project-header-/work/app'));
      final projectChevron = find.descendant(
        of: projectHeader,
        matching: find.byIcon(LucideIcons.chevronDown),
      );
      final projectChevronOpacity = find.descendant(
        of: projectHeader,
        matching: find.byType(AnimatedOpacity),
      );
      expect(
        find.descendant(
          of: projectHeader,
          matching: find.byIcon(LucideIcons.folder),
        ),
        findsOneWidget,
      );
      expect(
        tester.getRect(projectChevron).left,
        greaterThanOrEqualTo(tester.getRect(find.text('应用项目')).right),
      );
      expect(
        tester.widget<AnimatedOpacity>(projectChevronOpacity).opacity,
        0.0,
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(projectHeader));
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.widget<AnimatedOpacity>(projectChevronOpacity).opacity,
        1.0,
      );
      expect(
        tester
            .widget<AnimatedRotation>(
              find.descendant(
                of: projectHeader,
                matching: find.byType(AnimatedRotation),
              ),
            )
            .turns,
        0.0,
      );
      await tester.tap(projectHeader);
      await tester.pump(const Duration(milliseconds: 350));
      expect(groupCollapsed, isTrue);
      expect(find.text('置顶会话'), findsNothing);
      expect(
        find.descendant(
          of: projectHeader,
          matching: find.byIcon(LucideIcons.folder),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<AnimatedRotation>(
              find.descendant(
                of: projectHeader,
                matching: find.byType(AnimatedRotation),
              ),
            )
            .turns,
        -0.25,
      );
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.widget<AnimatedOpacity>(projectChevronOpacity).opacity,
        0.0,
      );

      final search = find.byKey(const ValueKey('sidebar-search-button'));
      final collapse = find.byKey(const ValueKey('sidebar-collapse-button'));
      expect(find.byKey(const ValueKey('sidebar-search-field')), findsNothing);
      expect(tester.getCenter(search).dy, tester.getCenter(collapse).dy);
      expect(
        tester.getRect(search).right,
        lessThan(tester.getRect(collapse).left),
      );
      await tester.tap(search);
      await tester.pump();
      expect(searchTapped, 1);
      expect(sidebarToggled, 0);
      expect(groupCollapsed, isTrue);

      await tester.tap(find.byKey(const ValueKey('new-conversation-button')));
      await tester.tap(find.byKey(const ValueKey('open-directory-button')));
      await tester.tap(find.byKey(const ValueKey('sidebar-collapse-button')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(newConversationTapped, 1);
      expect(openDirTapped, 1);
      expect(sidebarToggled, 1);

      // Unrelated local variable used earlier retained for harness clarity.
      expect(conversations.length, 2);
      conversations = conversations.reversed.toList();
      expect(conversations.first.id, 'c2');
    });

    testWidgets('右键菜单触发置顶、归档、重命名和删除', (tester) async {
      final actions = <String>[];
      String? renamed;
      final record = conv('c1', title: '原始标题');
      final cb = DesktopSidebarCallbacks(
        onNewConversation: () {},
        onNewConversationWithPreset: (_) {},
        onNewConversationInProject: (_) {},
        onOpenDirectory: () {},
        onOpenSearch: () {},
        onSelectConversation: (_) {},
        onRenameConversation: (id, title) => renamed = title,
        onTogglePin: (id) => actions.add('pin:$id'),
        onSetArchived: (id, archived) => actions.add('archive:$id:$archived'),
        onDeleteConversation: (id) => actions.add('delete:$id'),
        onCloseSession: (_) {},
        onToggleProjectCollapsed: (_) {},
        onRenameProject: (_, _) {},
        onOpenProjectInFinder: (_) {},
        onCopyProjectPath: (_) {},
        onRemoveProject: (_) {},
        onToggleSidebar: () {},
        onOpenSettings: () {},
        onThemeModeChanged: (_) {},
      );

      await tester.pumpWidget(
        wrapDesktopTest(
          DesktopSidebar(
            projects: const [
              DesktopProjectGroup(cwd: '/work/app', name: 'app', createdAt: 1),
            ],
            conversations: [record],
            presets: kDefaultAgentCliPresets,
            selectedConversationId: 'c1',
            busyIds: const {},
            attentionIds: const {},
            errorIds: const {},
            permissionIds: const {},
            activeSessionIds: const {},
            themeMode: ThemeMode.dark,
            runningCount: 0,
            phoneBridgeRunning: false,
            callbacks: cb,
          ),
        ),
      );

      final rowFinder = find.byKey(const ValueKey('sidebar-conv-c1'));
      await tester.tap(rowFinder, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('置顶会话'), findsWidgets);
      await tester.tap(find.text('置顶会话').last);
      await tester.pumpAndSettle();
      expect(actions, contains('pin:c1'));

      await tester.tap(rowFinder, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('归档会话'));
      await tester.pumpAndSettle();
      expect(actions, contains('archive:c1:true'));

      await tester.tap(rowFinder, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      final renameField = find.byKey(const ValueKey('sidebar-rename-field'));
      expect(renameField, findsOneWidget);
      await tester.enterText(renameField, '重命名后的标题');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(renamed, '重命名后的标题');
      expect(find.byKey(const ValueKey('sidebar-rename-field')), findsNothing);

      await tester.tap(rowFinder, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除本地记录'));
      await tester.pumpAndSettle();
      expect(actions, contains('delete:c1'));
    });

    testWidgets('已归档分组可展开并取消归档', (tester) async {
      bool? archivedValue;
      await tester.pumpWidget(
        wrapDesktopTest(
          DesktopSidebar(
            projects: const [
              DesktopProjectGroup(cwd: '/work/app', name: 'app', createdAt: 1),
            ],
            conversations: [conv('c9', title: '归档的历史', archived: true)],
            presets: kDefaultAgentCliPresets,
            selectedConversationId: null,
            busyIds: const {},
            attentionIds: const {},
            errorIds: const {},
            permissionIds: const {},
            activeSessionIds: const {},
            themeMode: ThemeMode.light,
            runningCount: 0,
            phoneBridgeRunning: false,
            callbacks: DesktopSidebarCallbacks(
              onNewConversation: () {},
              onNewConversationWithPreset: (_) {},
              onNewConversationInProject: (_) {},
              onOpenDirectory: () {},
              onOpenSearch: () {},
              onSelectConversation: (_) {},
              onRenameConversation: (_, _) {},
              onTogglePin: (_) {},
              onSetArchived: (id, value) => archivedValue = value,
              onDeleteConversation: (_) {},
              onCloseSession: (_) {},
              onToggleProjectCollapsed: (_) {},
              onRenameProject: (_, _) {},
              onOpenProjectInFinder: (_) {},
              onCopyProjectPath: (_) {},
              onRemoveProject: (_) {},
              onToggleSidebar: () {},
              onOpenSettings: () {},
              onThemeModeChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('归档的历史'), findsNothing);
      final archivedHeader = find.byKey(
        const ValueKey('sidebar-archived-header'),
      );
      final archivedChevron = find.descendant(
        of: archivedHeader,
        matching: find.byIcon(LucideIcons.chevronDown),
      );
      final archivedChevronOpacity = find.descendant(
        of: archivedHeader,
        matching: find.byType(AnimatedOpacity),
      );
      expect(
        tester.getRect(archivedChevron).left,
        greaterThanOrEqualTo(tester.getRect(find.text('已归档')).right),
      );
      expect(
        tester.widget<AnimatedOpacity>(archivedChevronOpacity).opacity,
        0.0,
      );
      final archivedMouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await archivedMouse.addPointer(location: Offset.zero);
      addTearDown(archivedMouse.removePointer);
      await archivedMouse.moveTo(tester.getCenter(archivedHeader));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AnimatedOpacity>(archivedChevronOpacity).opacity,
        1.0,
      );
      await tester.tap(find.text('已归档'));
      await tester.pumpAndSettle();
      expect(find.text('归档的历史'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('sidebar-conv-c9')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消归档'));
      await tester.pumpAndSettle();
      expect(archivedValue, isFalse);
    });
  });

  group('DesktopComposer', () {
    Future<void> pumpComposer(
      WidgetTester tester, {
      required ValueNotifier<String> draft,
      List<DesktopAttachment> attachments = const [],
      bool busy = false,
      bool sendWithEnter = true,
      bool renderMarkdown = true,
      VoidCallback? onSend,
      VoidCallback? onCancel,
      ValueChanged<String>? onModelChanged,
      void Function(String path)? onRemoveAttachment,
      FocusNode? focusNode,
    }) async {
      await tester.pumpWidget(
        wrapDesktopTest(
          Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 700,
              child: DesktopComposer(
                key: const ValueKey('test-composer'),
                conversationId: 'c1',
                initialDraft: draft.value,
                onDraftChanged: (v) => draft.value = v,
                attachments: attachments,
                onAddAttachments: () {},
                onRemoveAttachment: onRemoveAttachment ?? (_) {},
                busy: busy,
                sending: false,
                onSend: onSend ?? () {},
                onCancel: onCancel ?? () {},
                sendWithEnter: sendWithEnter,
                renderMarkdown: renderMarkdown,
                presets: kDefaultAgentCliPresets,
                presetId: 'claude-code',
                onPresetChanged: (_) {},
                modelOptions: const [
                  DesktopChoiceOption(id: 'm1', label: 'Sonnet 4'),
                  DesktopChoiceOption(id: 'm2', label: 'Opus 4'),
                ],
                selectedModelId: 'm1',
                onModelChanged: onModelChanged ?? (_) {},
                onCustomModel: () {},
                externalFocusNode: focusNode,
                cwd: '/work/app',
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('空编辑区预留两行，实时排版保留原文、选区和中文组词', (tester) async {
      final draft = ValueNotifier('');
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var sends = 0;
      await pumpComposer(
        tester,
        draft: draft,
        focusNode: focus,
        onSend: () => sends++,
      );
      final field = find.byKey(const ValueKey('desktop-composer-field'));
      final editor = tester.widget<TextField>(field).controller!;
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      TextSpan rendered() =>
          tester.state<EditableTextState>(editable).buildTextSpan();
      final emptyHeight = tester.getSize(field).height;
      expect(emptyHeight, greaterThanOrEqualTo(40));
      await tester.enterText(field, '**待办**');
      await tester.pump();
      expect(tester.getSize(field).height, emptyHeight);
      const text =
          '# 计划\n**待办** *事项* ~~旧~~ `代码` [链接](https://example.org)\n'
          '> 说明\n- 列表\n```dart\n**保留**\n```\n拼音';
      await tester.enterText(field, text);
      await tester.pump();
      expect(rendered().toPlainText().length, text.length);
      expect(editor.text, text);
      expect(draft.value, text);
      TextStyle spanStyle(String part) => rendered().children!
          .whereType<TextSpan>()
          .firstWhere((s) => s.text == part)
          .style!;
      expect(spanStyle('计划').fontSize, greaterThan(14));
      expect(spanStyle('待办').fontWeight, FontWeight.w700);
      expect(spanStyle('事项').fontStyle, FontStyle.italic);
      expect(spanStyle('旧').decoration, TextDecoration.lineThrough);
      expect(spanStyle('链接').decoration, TextDecoration.underline);
      expect(spanStyle('•').fontWeight, FontWeight.w700);
      expect(spanStyle('**保留**').fontFamily, spanStyle('代码').fontFamily);
      expect(spanStyle('**').color, Colors.transparent);
      editor.selection = TextSelection.collapsed(offset: text.indexOf('办'));
      await tester.pump();
      expect(spanStyle('**').color, isNot(Colors.transparent));
      // Moving caret onto `-` reveals literal `- ` syntax; leaving restores `•`.
      editor.selection = TextSelection.collapsed(offset: text.indexOf('- 列表'));
      await tester.pump();
      expect(
        rendered().children!.whereType<TextSpan>().any((s) => s.text == '- '),
        isTrue,
      );
      editor.selection = TextSelection.collapsed(offset: text.indexOf('列表'));
      await tester.pump();
      expect(
        rendered().children!.whereType<TextSpan>().any((s) => s.text == '•'),
        isTrue,
      );
      editor.value = TextEditingValue(
        text: text,
        selection: const TextSelection.collapsed(offset: text.length),
        composing: TextRange(start: text.length - 2, end: text.length),
      );
      await tester.pump();
      expect(spanStyle('拼音').decoration, TextDecoration.underline);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(sends, 0);
      final before = editor.value;
      await pumpComposer(
        tester,
        draft: draft,
        renderMarkdown: false,
        focusNode: focus,
      );
      expect(tester.widget<TextField>(field).controller, same(editor));
      expect(editor.value, before);
      expect(rendered().toPlainText(), text);
      editor.clearComposing();
      await tester.pump();
      expect(rendered().text, text);
    });

    testWidgets('无序列表、嵌套列表与任务列表实时渲染且保持偏移和原文一致', (tester) async {
      final draft = ValueNotifier('');
      await pumpComposer(tester, draft: draft);
      final field = find.byKey(const ValueKey('desktop-composer-field'));
      final editor = tester.widget<TextField>(field).controller!;
      final editable = find.descendant(
        of: field,
        matching: find.byType(EditableText),
      );
      TextSpan rendered() =>
          tester.state<EditableTextState>(editable).buildTextSpan();

      const source = '- 第一项\n  - 嵌套项\n- [ ] 待办任务\n- [x] 已完成任务';
      await tester.enterText(field, source);
      await tester.pump();

      final span = rendered();
      expect(span.toPlainText().length, source.length);
      expect(editor.text, source);
      expect(draft.value, source);

      final parts = span.children!.whereType<TextSpan>().toList();
      expect(parts.any((s) => s.text == '•'), isTrue);
      expect(parts.any((s) => s.text == '◦'), isTrue);
      expect(parts.any((s) => s.text == '☐'), isTrue);
      expect(parts.any((s) => s.text == '☑'), isTrue);
      expect(
        parts.firstWhere((s) => s.text == '已完成任务').style?.decoration,
        TextDecoration.lineThrough,
      );

      // Moving caret onto the task marker reveals raw `- [x] ` syntax for editing.
      editor.selection = TextSelection.collapsed(
        offset: source.indexOf('- [x]') + 2,
      );
      await tester.pump();
      final editingParts = rendered().children!.whereType<TextSpan>().toList();
      expect(editingParts.any((s) => s.text == '- [x] '), isTrue);
      expect(editingParts.any((s) => s.text == '☑'), isFalse);
      expect(rendered().toPlainText().length, source.length);
    });

    testWidgets('未闭合、转义、文件名和嵌套强调在编辑时保持可用', (tester) async {
      final draft = ValueNotifier('');
      await pumpComposer(tester, draft: draft);
      final field = find.byKey(const ValueKey('desktop-composer-field'));
      for (final text in [
        r'\*原样\*',
        'snake_case_name',
        'src/__init__.py',
        '**未闭合',
        '***嵌套***',
        '**a `b**` c**',
      ]) {
        await tester.enterText(field, text);
        await tester.pump();
        final span = tester
            .state<EditableTextState>(find.byType(EditableText))
            .buildTextSpan();
        expect(span.toPlainText(), text);
        final parts = span.children!.whereType<TextSpan>();
        if (text == '***嵌套***') {
          final body = parts.firstWhere((s) => s.text == '嵌套');
          expect(body.style?.fontStyle, FontStyle.italic);
          expect(body.style?.fontWeight, FontWeight.w700);
        } else if (text.contains('`')) {
          expect(
            parts.firstWhere((s) => s.text == 'b**').style?.fontFamily,
            isNotNull,
          );
          expect(
            parts.firstWhere((s) => s.text == ' c').style?.fontWeight,
            FontWeight.w700,
          );
        } else {
          expect(parts.every((s) => s.style == null), isTrue, reason: text);
        }
      }
    });

    testWidgets('草稿同步、发送、忙碌时根据草稿切换排队和停止', (tester) async {
      final draft = ValueNotifier<String>('');
      var sent = 0;
      var cancelled = 0;
      await pumpComposer(
        tester,
        draft: draft,
        onSend: () => sent++,
        onCancel: () => cancelled++,
      );

      await tester.enterText(
        find.byKey(const ValueKey('desktop-composer-field')),
        '帮我审查代码',
      );
      await tester.pump();
      expect(draft.value, '帮我审查代码');

      await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
      expect(sent, 1);

      await pumpComposer(
        tester,
        draft: draft,
        busy: true,
        onCancel: () => cancelled++,
      );
      expect(
        find.byKey(const ValueKey('desktop-enqueue-button')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('desktop-composer-field')),
        ' ',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('desktop-stop-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('desktop-send-button')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('desktop-stop-button')));
      expect(cancelled, 1);
    });

    testWidgets('Enter / Shift+Enter / ⌘Enter 快捷键行为', (tester) async {
      final draft = ValueNotifier<String>('');
      var sent = 0;
      final focusNode = FocusNode();
      await pumpComposer(
        tester,
        draft: draft,
        focusNode: focusNode,
        onSend: () => sent++,
      );
      await tester.enterText(
        find.byKey(const ValueKey('desktop-composer-field')),
        'hello',
      );
      await tester.pump();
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

      await pumpComposer(
        tester,
        draft: draft,
        sendWithEnter: false,
        focusNode: focusNode,
        onSend: () => sent++,
      );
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
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(sent, 3);
    });

    testWidgets('附件展示与移除、模型选择', (tester) async {
      final draft = ValueNotifier<String>('');
      String? removedPath;
      String? pickedModel;
      await pumpComposer(
        tester,
        draft: draft,
        attachments: [
          DesktopAttachment.fromPath('/work/app/lib/main.dart', size: 2048),
        ],
        onRemoveAttachment: (path) => removedPath = path,
        onModelChanged: (id) => pickedModel = id,
      );

      expect(find.text('main.dart'), findsOneWidget);
      expect(find.text('2.0 KB'), findsOneWidget);
      await tester.tap(
        find.byKey(ValueKey('remove-attachment-/work/app/lib/main.dart')),
      );
      expect(removedPath, '/work/app/lib/main.dart');

      await tester.tap(find.text('Sonnet 4'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus 4'));
      await tester.pumpAndSettle();
      expect(pickedModel, 'm2');
    });
  });
}
