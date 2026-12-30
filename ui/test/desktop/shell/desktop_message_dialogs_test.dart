import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/shell/desktop_settings_page.dart';

import 'fake_desktop_runtime.dart';

import 'package:ui/desktop/shell/desktop_message_item.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/features/home/pages/chat/widgets/agent_run_group_message.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_empty_greeting.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/widgets/omnibot_markdown_body.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';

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

  group('消息渲染与复制', () {
    testWidgets('ChatMessageList 复用共享气泡投影渲染用户消息与 AI Markdown', (tester) async {
      final messages = <ChatMessageModel>[
        ChatMessageModel.assistantMessage(
          '这是 **回复** 内容\n\n```dart\nprint("hi");\n```',
          id: 'a1',
        ),
        ChatMessageModel.userMessage('你好，请帮我改代码', id: 'u1'),
      ];
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        wrapDesktopTest(
          SizedBox(
            height: 560,
            child: ChatMessageList(
              messages: messages,
              scrollController: scrollController,
              onBeforeTaskExecute: () async {},
              useAcpPresentation: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('你好，请帮我改代码'), findsWidgets);
      expect(find.byType(OmnibotMarkdownBody), findsOneWidget);
      expect(find.text('print("hi");'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('共享时间线分组折叠工具过程并展示最终回复', (tester) async {
      final messages = <ChatMessageModel>[
        ChatMessageModel(
          id: 'text-final',
          type: 1,
          user: 2,
          content: const {'id': 'text-final', 'text': '全部测试已通过'},
          streamMeta: const {'runId': 'run-1'},
        ),
        ChatMessageModel.cardMessage(const {
          'type': 'agent_tool_summary',
          'uiStyle': 'agent_tool',
          'toolType': 'terminal',
          'toolName': 'terminal',
          'toolTitle': 'flutter test',
          'status': 'success',
        }, id: 'tool-1').copyWith(streamMeta: const {'runId': 'run-1'}),
        ChatMessageModel.userMessage(
          '运行测试',
          id: 'u-1',
        ).copyWith(streamMeta: const {'runId': 'run-1'}),
      ];
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        wrapDesktopTest(
          SizedBox(
            height: 560,
            child: ChatMessageList(
              messages: messages,
              scrollController: scrollController,
              onBeforeTaskExecute: () async {},
              useAcpPresentation: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(AgentRunGroupMessage), findsWidgets);
      expect(
        find.textContaining('全部测试已通过', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('审批卡片点击选项调用回复并防止重复提交', (tester) async {
      final replied = <String>[];
      final approval = DesktopApprovalData(
        title: '允许执行命令？',
        detail: 'ls -la',
        requestId: 'req-1',
        options: const [
          DesktopApprovalChoice(
            optionId: 'opt-1',
            label: '允许一次',
            kind: 'allow_once',
          ),
          DesktopApprovalChoice(
            optionId: 'opt-2',
            label: '拒绝',
            kind: 'reject_once',
          ),
        ],
      );

      await tester.pumpWidget(
        wrapDesktopTest(
          DesktopApprovalCard(
            request: approval,
            onReply: (id) async {
              replied.add(id);
            },
          ),
        ),
      );

      expect(find.text('允许执行命令？'), findsOneWidget);
      expect(find.text('ls -la'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('permission-option-opt-1')));
      await tester.pumpAndSettle();
      expect(replied, ['opt-1']);
      expect(find.text('已提交：允许一次'), findsOneWidget);

      expect(
        find.byKey(const ValueKey('permission-option-opt-1')),
        findsNothing,
      );
    });

    testWidgets('空消息列表渲染共享 ChatEmptyGreeting 并回调快捷提示', (tester) async {
      const prompt = HomeQuickPrompt(
        id: 'qp-1',
        title: '整理代码结构',
        prompt: '请帮我整理这个项目的代码结构',
        iconKey: 'spark',
        builtIn: false,
      );
      HomeQuickPrompt? tapped;

      await tester.pumpWidget(
        wrapDesktopTest(
          ChatMessageList(
            messages: const <ChatMessageModel>[],
            scrollController: ScrollController(),
            onBeforeTaskExecute: () async {},
            emptyGreetingAgentName: 'Codex',
            emptyGreetingQuickPrompts: const <HomeQuickPrompt>[prompt],
            onQuickPromptSelected: (value) => tapped = value,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(ChatEmptyGreeting), findsOneWidget);
      expect(find.textContaining('Codex'), findsWidgets);
      expect(find.text('整理代码结构'), findsOneWidget);
      await tester.tap(find.text('整理代码结构'));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tapped?.id, 'qp-1');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('设置与搜索对话框', () {
    testWidgets('模型提供商统一管理本地命令，保留参数校验、重置和移除', (tester) async {
      final controller = DesktopWorkbenchController(
        store: DesktopLocalStore(MemoryDesktopKeyValueBackend()),
        runtime: FakeDesktopRuntime(),
        scheduleTimers: false,
        pickExecutableHandler: () async => '/opt/homebrew/bin/claude-agent-acp',
      );
      addTearDown(controller.dispose);
      await controller.init(restoreSelectedSession: false);
      await tester.pumpWidget(
        wrapDesktopTest(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => openDesktopSettings(
                  context,
                  controller: controller,
                  initial: DesktopSettingsSection.providers,
                  initialPresetId: 'claude-code',
                ),
                child: const Text('打开设置'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开设置'));
      await tester.pumpAndSettle();

      expect(find.text('Claude Code'), findsWidgets);
      Finder control(String key) => find.byKey(ValueKey(key));
      Future<void> tap(String key) async {
        await tester.ensureVisible(control(key));
        await tester.tap(control(key));
        await tester.pumpAndSettle();
      }

      expect(control('settings-commands'), findsNothing);
      await tap('edit-agent-launcher');
      await tester.tap(find.byTooltip('选择可执行文件'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(const ValueKey('agent-command')),
                matching: find.byType(TextField),
              ),
            )
            .controller!
            .text,
        '/opt/homebrew/bin/claude-agent-acp',
      );

      await tester.enterText(
        find.byKey(const ValueKey('agent-args')),
        '--model "claude sonnet"',
      );
      await tester.pump();
      expect(find.textContaining('解析为 2 个参数'), findsOneWidget);

      // Switching adapters must not pass one account directory to another CLI.
      await tester.enterText(control('agent-home'), '/tmp/claude-profile');
      await tester.enterText(control('agent-command'), '/tmp/codex-acp');
      await tester.pump();
      expect(find.text('/tmp/claude-profile'), findsNothing);
      await tester.enterText(control('agent-home'), '/tmp/codex-profile');
      await tester.tap(find.byTooltip('选择可执行文件'));
      await tester.pumpAndSettle();
      expect(find.text('/tmp/codex-profile'), findsNothing);

      // Unclosed quote blocks saving.
      await tester.enterText(
        find.byKey(const ValueKey('agent-args')),
        '"unclosed',
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('preset-args-error')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('save-agent-launcher')));
      await tester.pumpAndSettle();
      expect(controller.presetOverrides, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('agent-args')),
        '--model "claude sonnet"',
      );
      await tester.pump();

      await tap('save-agent-launcher');
      expect(controller.presetOverrides['claude-code']!['args'], [
        '--model',
        'claude sonnet',
      ]);
      await tap('provider-add');
      await tap('add-custom-preset-button');
      await tester.enterText(
        find.byKey(const ValueKey('agent-display-name')),
        '本地测试 Agent',
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('agent-command')),
        '/tmp/my-acp',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('save-agent-launcher')));
      await tester.pumpAndSettle();
      expect(
        controller.presetOverrides['claude-code']!['executable'],
        '/opt/homebrew/bin/claude-agent-acp',
      );
      expect(controller.presetOverrides['claude-code']!['args'], [
        '--model',
        'claude sonnet',
      ]);
      expect(controller.customPresets.single.name, '本地测试 Agent');
      expect(controller.customPresets.single.executable, '/tmp/my-acp');
      final custom = controller.customPresets.single;
      expect(controller.store.loadCustomPresets().single.id, custom.id);
      expect(find.text('本地测试 Agent'), findsWidgets);
      await tap('edit-agent-launcher');
      await tester.enterText(control('agent-args'), '--acp "a b"');
      await tap('save-agent-launcher');
      expect(controller.customPresets.single.args, ['--acp', 'a b']);
      expect(controller.customPresets.single.id, custom.id);
      controller.setDefaultPreset(custom.id);
      await tester.pumpAndSettle();
      await tap('remove-agent-launcher');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.customPresets, hasLength(1));
      await tap('remove-agent-launcher');
      await tester.tap(find.text('移除'));
      await tester.pumpAndSettle();
      expect(controller.customPresets, isEmpty);
      expect(controller.store.loadCustomPresets(), isEmpty);
      expect(controller.defaultPresetId, 'claude-code');
      await tap('edit-agent-launcher');
      await tap('restore-agent-launcher');
      await tap('save-agent-launcher');
      expect(controller.presetOverrides, isEmpty);
      expect(controller.store.loadPresetOverrides(), isEmpty);
      await tester.tap(find.byKey(const ValueKey('settings-appearance')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('appearance-font-size-slider')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('appearance-chat-width-slider')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('settings-general')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('theme-mode-slider')), findsNothing);
      await tester.ensureVisible(find.text('按 Enter 发送消息'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按 Enter 发送消息'));
      await tester.pumpAndSettle();
      expect(controller.themeMode, ThemeMode.dark);
      expect(controller.sendWithEnter, isFalse);
      await tester.tap(find.byKey(const ValueKey('settings-close-button')));
      await tester.pumpAndSettle();
      expect(find.text('打开设置'), findsOneWidget);
    });

    testWidgets('深色玻璃搜索卡片支持键盘双向滚动、输入法组合与点击外部关闭', (tester) async {
      final records = [
        for (var i = 0; i < 25; i++)
          DesktopConversationRecord(
            id: 'c$i',
            cwd: '/app',
            title: '任务 $i',
            presetId: 'codex',
            executable: 'codex-acp',
            createdAt: i,
            updatedAt: i,
          ),
      ];
      String? selected;
      await tester.pumpWidget(
        LiquidGlassScope(
          enabled: true,
          child: wrapDesktopTest(
            Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    selected = await showDesktopQuickSearchDialog(
                      context,
                      conversations: records,
                      projects: const [],
                      busyIds: const {},
                    );
                  },
                  child: const Text('打开搜索'),
                ),
              ),
            ),
            themeMode: ThemeMode.dark,
          ),
        ),
      );
      Finder key(String s) => find.byKey(ValueKey(s));
      await tester.tap(find.text('打开搜索'));
      await tester.pumpAndSettle();
      expect(find.byType(OmniGlassPanel), findsOneWidget);
      expect(find.byType(LiquidGlassVeil), findsOneWidget);
      expect(key('quick-search-tab-actions'), findsNothing);
      expect(key('quick-search-tab-projects'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(key('quick-search-item-c24').hitTestable(), findsOneWidget);
      expect(key('quick-search-item-c0').hitTestable(), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(key('quick-search-item-c0').hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(key('quick-search-item-c24').hitTestable(), findsOneWidget);
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '任务',
          composing: TextRange(start: 0, end: 2),
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(key('desktop-quick-search-card'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(key('desktop-quick-search-card'), findsNothing);
      expect(selected, isNull);
    });

    testWidgets('快速搜索支持过滤、键盘上下选择和回车确认', (tester) async {
      String? selected;
      final convs = [
        DesktopConversationRecord(
          id: 'c1',
          cwd: '/p/alpha',
          title: '修复登录',
          presetId: 'codex',
          executable: 'codex-acp',
          createdAt: 1,
          updatedAt: 10,
        ),
        DesktopConversationRecord(
          id: 'c2',
          cwd: '/p/beta',
          title: '写单元测试',
          presetId: 'codex',
          executable: 'codex-acp',
          createdAt: 2,
          updatedAt: 20,
        ),
      ];
      await tester.pumpWidget(
        wrapDesktopTest(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () async {
                  selected = await showDesktopQuickSearchDialog(
                    context,
                    conversations: convs,
                    projects: const [],
                    busyIds: const {},
                  );
                },
                child: const Text('搜索'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('quick-search-field')),
        '测试',
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('quick-search-item-c2')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('quick-search-item-c1')), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'c2');

      // Reopen and choose second item via keyboard navigation.
      selected = null;
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(selected, 'c1');
    });
  });
}
