import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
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
                onOpenSearch: () {},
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

      expect(find.text('Omnibot'), findsOneWidget);
      expect(find.text('应用项目'), findsOneWidget);
      expect(find.text('置顶会话'), findsOneWidget);
      expect(find.text('普通会话'), findsOneWidget);
      expect(find.text('2 个 Agent 运行中'), findsOneWidget);

      // Pinned conversation appears above normal conversation.
      final pinnedDy = tester.getTopLeft(find.text('置顶会话')).dy;
      final normalDy = tester.getTopLeft(find.text('普通会话')).dy;
      expect(pinnedDy, lessThan(normalDy));

      // Collapse project group via header tap.
      await tester.tap(find.byKey(const ValueKey('project-header-/work/app')));
      await tester.pump(const Duration(milliseconds: 350));
      expect(groupCollapsed, isTrue);
      expect(find.text('置顶会话'), findsNothing);

      // Search still finds collapsed group items.
      await tester.enterText(
        find.byKey(const ValueKey('sidebar-search-field')),
        '普通',
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('普通会话'), findsOneWidget);
      expect(find.text('置顶会话'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('sidebar-search-field')),
        '',
      );
      await tester.pump(const Duration(milliseconds: 350));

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
      VoidCallback? onSend,
      VoidCallback? onCancel,
      VoidCallback? onDispatch,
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
                onOpenWorkspace: () {},
                workspaceOpen: false,
                onDispatch: onDispatch,
                externalFocusNode: focusNode,
                cwd: '/work/app',
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('草稿同步、发送、忙碌时切换停止按钮', (tester) async {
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
    });

    testWidgets('附件展示与移除、并行派发按钮、模型选择', (tester) async {
      final draft = ValueNotifier<String>('');
      String? removedPath;
      var dispatched = 0;
      String? pickedModel;
      await pumpComposer(
        tester,
        draft: draft,
        attachments: [
          DesktopAttachment.fromPath('/work/app/lib/main.dart', size: 2048),
        ],
        onRemoveAttachment: (path) => removedPath = path,
        onDispatch: () => dispatched++,
        onModelChanged: (id) => pickedModel = id,
      );

      expect(find.text('main.dart'), findsOneWidget);
      expect(find.text('2.0 KB'), findsOneWidget);
      await tester.tap(
        find.byKey(ValueKey('remove-attachment-/work/app/lib/main.dart')),
      );
      expect(removedPath, '/work/app/lib/main.dart');

      await tester.tap(find.byKey(const ValueKey('desktop-dispatch-button')));
      expect(dispatched, 1);

      await tester.tap(find.text('Sonnet 4'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Opus 4'));
      await tester.pumpAndSettle();
      expect(pickedModel, 'm2');
    });
  });
}
