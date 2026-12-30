import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/shell/desktop_message_actions.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/features/home/pages/chat/widgets/desktop_tool_call_group.dart';
import 'package:ui/features/home/pages/chat/widgets/hover_reveal_chevron.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/agent_tool_transcript.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/bot_status.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_event_reducer.dart';
import 'package:ui/services/agent_message_kinds.dart';
import 'package:ui/services/agent_tool_call_parser.dart';
import 'package:ui/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUp(() => LegacyTextLocalizer.setResolvedLocale(const Locale('zh')));
  tearDown(() => LegacyTextLocalizer.clearResolvedLocale());
  final toggle = find.byKey(
    const ValueKey('agent-tool-call-group-toggle-turn-call-0'),
  );
  final list = find.byKey(
    const PageStorageKey('desktop-tool-list-turn-call-0'),
  );
  final titleShimmer = find.descendant(
    of: toggle,
    matching: find.byType(ShimmeringStatusText),
  );
  Finder row(int i) => find.byKey(ValueKey('desktop-tool-row-call-$i'));

  Widget chat(
    ScrollController scroll,
    int count, {
    String last = 'success',
    String conversation = 'original',
    int? fileAt,
    bool remap = false,
    bool showList = true,
    List<ChatMessageModel>? projected,
    TargetPlatform platform = TargetPlatform.macOS,
  }) {
    final calls = [
      for (var i = 0; i < count; i++)
        ChatMessageModel.cardMessage({
          'type': 'agent_tool_summary',
          'uiStyle': 'agent_tool',
          'toolType': 'terminal',
          'toolTitle': '检查环境 $i',
          'argsJson': '{"command":"python3 -V $i"}',
          'terminalOutput': '输出 $i',
          'status': i == count - 1 ? last : 'success',
          'toolCallId': 'call-$i',
          if (fileAt == i) ...{
            'toolType': 'file',
            'toolTitle': '更新 main.dart',
            'filePath': 'lib/main.dart',
            'diffText': '''diff --git a/lib/main.dart b/lib/main.dart
--- a/lib/main.dart
+++ b/lib/main.dart
@@ -1,1 +1,1 @@
-old line
+new line
''',
          },
        }, id: remap ? 'snapshot-$i' : 'call-$i').copyWith(
          streamMeta: {
            'runId': 'turn',
            'seq': i + 1,
            'isFinal': i < count - 1 || last != 'running',
          },
        ),
    ];
    return MaterialApp(
      theme: AppTheme.darkTheme.copyWith(platform: platform),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: SizedBox(
          height: 330,
          width: 395,
          child: !showList
              ? const SizedBox.shrink()
              : ChatMessageList(
                  key: ValueKey('message-list-$conversation'),
                  messageDecorator: (message, row) => DesktopMessageActions(
                    message: message,
                    onQuote: (_) {},
                    onSide: (_) {},
                    onFork: () {},
                    onRecall: () {},
                    child: row,
                  ),
                  messages: [
                    ...?projected,
                    if (projected == null) ...calls.reversed,
                    ChatMessageModel.userMessage('检查环境\n' * 20, id: 'u'),
                  ],
                  scrollController: scroll,
                  activeAgentTurnIds: const {'turn'},
                  onBeforeTaskExecute: () async {},
                  useAcpPresentation: true,
                ),
        ),
      ),
    );
  }

  testWidgets('桌面连续调用只创建视口附近行，滚动和追加都保留展开位置', (tester) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    await tester.pumpWidget(chat(outer, 200));
    await tester.pump(const Duration(milliseconds: 300));
    expect(toggle, findsOneWidget);
    expect(list, findsNothing);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      tester.getSize(list).height,
      closeTo(tester.getSize(row(0)).height * 5, 0.1),
    );
    expect(find.text('已执行 python3 -V 0'), findsOneWidget);
    expect(row(100), findsNothing);
    final inner = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    final pos = tester.state<ScrollableState>(inner).position;
    final before = outer.offset;
    expect(outer.position.maxScrollExtent, greaterThan(0));
    await tester.drag(list, const Offset(0, -80));
    await tester.pump(const Duration(seconds: 1));
    expect(pos.pixels, greaterThan(0));
    expect(outer.offset, before);
    final offset = pos.pixels;
    await tester.pumpWidget(chat(outer, 201, last: 'running'));
    expect(find.textContaining('检查环境 200'), findsWidgets);
    expect(tester.state<ScrollableState>(inner).position.pixels, offset);
    await tester.tap(toggle);
    await tester.pump();
    expect(list, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('执行中的标题优先于排队项，等待、结束及减少动态效果时保持静止', (tester) async {
    Future<void> render(
      String status, {
      bool reduced = false,
      bool waiting = false,
      bool queued = false,
    }) async {
      final active = ChatMessageModel.cardMessage({
        'toolTitle': '检查环境',
        'toolType': waiting ? 'clarify' : 'terminal',
        'status': status,
        if (waiting) ...{
          'question': '继续？',
          'missingFields': ['confirmed'],
        },
      }, id: 'call-1');
      final other = ChatMessageModel.cardMessage({
        'toolTitle': '其他调用',
        'toolType': 'terminal',
        'status': queued ? 'pending' : 'success',
      }, id: 'call-0');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Scaffold(
              body: DesktopToolCallGroup(
                groupKey: 'turn-call-0',
                expanded: true,
                onToggle: () {},
                messages: queued ? [active, other] : [other, active],
              ),
            ),
          ),
        ),
      );
    }

    final mask = find.descendant(of: toggle, matching: find.byType(ShaderMask));
    await render('in_progress', queued: true);
    expect(titleShimmer, findsOneWidget);
    expect(mask, findsOneWidget);
    expect(
      find.descendant(of: titleShimmer, matching: find.textContaining('检查环境')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: list, matching: find.byType(ShimmeringStatusText)),
      findsNothing,
    );
    await render('running', reduced: true);
    expect(mask, findsNothing);
    expect(
      find.descendant(of: toggle, matching: find.textContaining('检查环境')),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    await render('running', waiting: true);
    expect(titleShimmer, findsNothing);
    expect(
      find.descendant(of: toggle, matching: find.textContaining('等待确认')),
      findsOneWidget,
    );
    for (final status in [
      'pending',
      'success',
      'error',
      'timeout',
      'interrupted',
    ]) {
      await render(status);
      expect(titleShimmer, findsNothing, reason: status);
    }
  });

  testWidgets('同一轮的并行 ACP 调用逆序完成、再启动下一次调用都不折起已打开的组', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final runtime = ChatConversationRuntimeState(
      conversationId: 42,
      mode: kChatRuntimeModeAgent,
    );
    addTearDown(runtime.dispose);
    Future<void> tool(int i, {bool complete = false}) async {
      const AgentEventReducer().reduce(
        runtime: runtime,
        event: {
          'method': 'session/update',
          'turnId': 'turn',
          'params': {
            'sessionId': 'session',
            'update': {
              'sessionUpdate': complete ? 'tool_call_update' : 'tool_call',
              'toolCallId': 'call-$i',
              if (!complete) 'title': '检查 $i',
              if (!complete) 'kind': 'execute',
              'status': complete ? 'completed' : 'in_progress',
            },
          },
        },
      );
      await tester.pumpWidget(
        chat(scroll, 0, projected: runtime.messages.toList()),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }

    await tool(0);
    await tool(1);
    expect(titleShimmer, findsOneWidget);
    final sweep = tester.element(titleShimmer);
    await tester.tap(toggle);
    await tester.pump();
    expect(list, findsOneWidget);
    expect(tester.element(titleShimmer), same(sweep));
    await tool(1, complete: true);
    expect(list, findsOneWidget);
    expect(tester.element(titleShimmer), same(sweep));
    await tool(0, complete: true);
    expect(list, findsOneWidget);
    expect(titleShimmer, findsNothing);
    await tool(2);
    expect(list, findsOneWidget);
    expect(titleShimmer, findsOneWidget);
    await tool(2, complete: true);
    expect(list, findsOneWidget);
    expect(titleShimmer, findsNothing);
    expect(runtime.messages, hasLength(3));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('工具完成、快照替换和列表重建时保持分组开合、滚动及正在查看的 diff', (tester) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    Future<void> render({
      bool visible = true,
      String id = 'original',
      bool remap = false,
      String last = 'success',
      int count = 18,
    }) async {
      await tester.pumpWidget(
        chat(
          outer,
          count,
          fileAt: 3,
          last: last,
          conversation: id,
          showList: visible,
          remap: remap,
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }

    await render(last: 'running');
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    double position() => tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position
        .pixels;
    await tester.drag(list, const Offset(0, -60));
    await tester.pump(const Duration(seconds: 1));
    final before = position();
    expect(before, greaterThan(0));
    await tester.tap(row(3));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    final diff = find.textContaining('+new line', findRichText: true);
    expect(diff, findsOneWidget);
    await render();
    await render(count: 19, last: 'running');
    await render(visible: false);
    await render(count: 19, last: 'error');
    expect(diff, findsOneWidget);
    Navigator.of(tester.element(find.byKey(kAgentToolDetailSheetKey))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(list, findsOneWidget);
    expect(position(), closeTo(before, .1));
    await render(remap: true);
    expect(list, findsOneWidget);
    expect(position(), closeTo(before, .1));
    await render(id: 'other');
    expect(list, findsNothing);
    await render();
    expect(position(), closeTo(before, .1));
    await tester.tap(toggle);
    await tester.pump();
    await render(visible: false);
    await render(count: 20);
    expect(list, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('单个工具已打开的内联 diff 在后续连续调用中保留，手动收起后也保持', (tester) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    Future<void> render(int count, {bool visible = true}) async {
      await tester.pumpWidget(chat(outer, count, fileAt: 0, showList: visible));
      await tester.pump(const Duration(milliseconds: 350));
    }

    await render(1);
    final title = find.byKey(const ValueKey('inline-file-diff-title-toggle'));
    final diff = find.textContaining('+new line', findRichText: true);
    await tester.tap(title);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(diff, findsOneWidget);
    await render(2);
    expect(diff, findsOneWidget);
    await render(3);
    await render(3, visible: false);
    await render(4);
    expect(diff, findsOneWidget);
    expect(
      find.byKey(const ValueKey('agent-tool-call-group-toggle-turn-call-1')),
      findsOneWidget,
    );
    await tester.tap(title);
    await tester.pump();
    await render(5);
    expect(diff, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('短列表显示异常状态、单条命令可查看完整输出，仅桌面使用紧凑布局', (tester) async {
    final outer = ScrollController();
    addTearDown(outer.dispose);
    await tester.pumpWidget(chat(outer, 2, last: 'error'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byIcon(LucideIcons.triangleAlert), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(
      tester.getSize(list).height,
      closeTo(tester.getSize(row(0)).height * 2, 0.1),
    );
    expect(find.text('失败 python3 -V 1'), findsOneWidget);
    await tester.tap(row(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.byKey(kAgentToolDetailSheetKey), findsOneWidget);
    expect(find.textContaining('输出 1', findRichText: true), findsWidgets);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(chat(outer, 2, platform: TargetPlatform.android));
    await tester.pump(const Duration(milliseconds: 300));
    expect(toggle, findsNothing);
    expect(
      find.byKey(
        const ValueKey('agent-tool-call-group-toggle-turn-call-0-call-1'),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('工具调用条悬停填充贴合内容并保持内部水平与垂直居中', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: SizedBox(
            width: 720,
            child: DesktopToolCallGroup(
              groupKey: 'turn-call-0',
              expanded: true,
              onToggle: () {},
              messages: [
                ChatMessageModel.cardMessage({
                  'type': 'agent_tool_summary',
                  'uiStyle': 'agent_tool',
                  'toolType': 'terminal',
                  'toolTitle': 'echo hello',
                  'argsJson': '{"command":"echo hello"}',
                  'status': 'success',
                  'toolCallId': 'call-0',
                }, id: 'call-0'),
                ChatMessageModel.cardMessage({
                  'type': 'agent_tool_summary',
                  'uiStyle': 'agent_tool',
                  'toolType': 'terminal',
                  'toolTitle': 'pwd',
                  'argsJson': '{"command":"pwd"}',
                  'status': 'success',
                  'toolCallId': 'call-1',
                }, id: 'call-1'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final toggleRect = tester.getRect(toggle);
    final headerRow = find.descendant(of: toggle, matching: find.byType(Row));
    final headerRowRect = tester.getRect(headerRow);
    expect(toggleRect.width, lessThan(400));
    expect(
      headerRowRect.left - toggleRect.left,
      closeTo(toggleRect.right - headerRowRect.right, 0.5),
    );
    expect(headerRowRect.left - toggleRect.left, closeTo(8, 0.5));
    expect(headerRowRect.center.dy, closeTo(toggleRect.center.dy, 0.5));

    final childRect = tester.getRect(row(0));
    final childRowRect = tester.getRect(
      find.descendant(of: row(0), matching: find.byType(Row)),
    );
    expect(childRect.width, lessThan(400));
    expect(
      childRowRect.left - childRect.left,
      closeTo(childRect.right - childRowRect.right, 0.5),
    );
    expect(childRowRect.left - childRect.left, closeTo(8, 0.5));
    expect(childRowRect.center.dy, closeTo(childRect.center.dy, 0.5));

    // Single inline tool call (shared between desktop and mobile) also centers
    // its content inside a content-hugging hover/tap target.
    await tester.pumpWidget(const SizedBox.shrink());
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(chat(scroll, 1));
    await tester.pump(const Duration(milliseconds: 300));
    final single = find.byKey(const ValueKey('inline-file-diff-title-toggle'));
    final singleRect = tester.getRect(single);
    final singleRowRect = tester.getRect(
      find.descendant(of: single, matching: find.byType(Row)).first,
    );
    expect(singleRect.width, lessThan(320));
    expect(
      singleRowRect.left - singleRect.left,
      closeTo(singleRect.right - singleRowRect.right, 0.5),
    );
    expect(singleRowRect.center.dy, closeTo(singleRect.center.dy, 0.5));

    // Mobile multi-tool group keeps the same balanced pill layout.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(chat(scroll, 2, platform: TargetPlatform.android));
    await tester.pump(const Duration(milliseconds: 300));
    final mobileToggle = find.byKey(
      const ValueKey('agent-tool-call-group-toggle-turn-call-0-call-1'),
    );
    final mobileRect = tester.getRect(mobileToggle);
    final mobileRowRect = tester.getRect(
      find.descendant(of: mobileToggle, matching: find.byType(Row)).first,
    );
    expect(mobileRect.width, lessThan(300));
    expect(
      mobileRowRect.left - mobileRect.left,
      closeTo(mobileRect.right - mobileRowRect.right, 0.5),
    );
    expect(mobileRowRect.center.dy, closeTo(mobileRect.center.dy, 0.5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('桌面端展开/折叠箭头默认隐藏，鼠标悬停该行时浮现', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme.copyWith(platform: TargetPlatform.macOS),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: SizedBox(
            width: 560,
            child: DesktopToolCallGroup(
              groupKey: 'turn-call-0',
              expanded: false,
              onToggle: () {},
              messages: [
                ChatMessageModel.cardMessage({
                  'type': 'agent_tool_summary',
                  'uiStyle': 'agent_tool',
                  'toolType': 'terminal',
                  'toolTitle': '检查环境',
                  'status': 'success',
                  'toolCallId': 'call-0',
                }, id: 'call-0'),
                ChatMessageModel.cardMessage({
                  'type': 'agent_tool_summary',
                  'uiStyle': 'agent_tool',
                  'toolType': 'terminal',
                  'toolTitle': '运行测试',
                  'status': 'success',
                  'toolCallId': 'call-1',
                }, id: 'call-1'),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final chevronFade = find.descendant(
      of: find.descendant(
        of: toggle,
        matching: find.byType(HoverRevealChevron),
      ),
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(chevronFade).opacity, 0.0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    await mouse.moveTo(tester.getCenter(toggle));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(chevronFade).opacity, 1.0);

    await mouse.moveTo(const Offset(500, 300));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(chevronFade).opacity, 0.0);
  });

  testWidgets('聊天 UI 适配 agent.tool --steps 计划卡片并支持悬停箭头与折叠', (tester) async {
    final runtime = ChatConversationRuntimeState(
      conversationId: 77,
      mode: kChatRuntimeModeAgent,
    );
    addTearDown(runtime.dispose);
    const AgentEventReducer().reduce(
      runtime: runtime,
      event: {
        'method': 'session/update',
        'turnId': 'turn-steps',
        'params': {
          'sessionId': 'sess-steps',
          'update': {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'steps-1',
            'title': 'agent.tool',
            'kind': 'other',
            'status': 'in_progress',
            'rawInput': {
              'explanation': '按步骤完成聊天 UI 适配',
              'steps': [
                {'step': '解析 --steps 参数', 'status': 'completed'},
                {'step': '渲染计划卡片', 'status': 'in_progress'},
                {'step': '补充单元测试', 'status': 'pending'},
              ],
            },
          },
        },
      },
    );

    expect(runtime.messages, hasLength(1));
    final planMessage = runtime.messages.single;
    expect(isAgentPlanMessage(planMessage), isTrue);
    expect(planMessage.cardData?['toolType'], 'plan');
    expect(extractAgentPlanEntries(planMessage.cardData!), hasLength(3));

    // Numeric `steps` on unrelated tools must never be mistaken for a plan.
    expect(
      extractAgentPlanEntries({
        'type': 'agent_tool_summary',
        'toolType': 'image',
        'argsJson': '{"prompt":"cat","steps":20}',
      }),
      isEmpty,
    );

    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: SizedBox(
            height: 420,
            width: 620,
            child: ChatMessageList(
              messages: [
                ...runtime.messages,
                ChatMessageModel.userMessage('帮我做个计划', id: 'u-plan'),
              ],
              scrollController: scroll,
              activeAgentTurnIds: const {'turn-steps'},
              onBeforeTaskExecute: () async {},
              useAcpPresentation: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('执行计划'), findsOneWidget);
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('按步骤完成聊天 UI 适配'), findsOneWidget);
    expect(find.text('解析 --steps 参数'), findsOneWidget);
    expect(find.text('渲染计划卡片'), findsOneWidget);
    expect(find.text('补充单元测试'), findsOneWidget);

    final planToggle = find.byKey(const ValueKey('agent-plan-card-toggle'));
    final planChevronFade = find.descendant(
      of: find.descendant(
        of: planToggle,
        matching: find.byType(HoverRevealChevron),
      ),
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(planChevronFade).opacity, 0.0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(planToggle));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<AnimatedOpacity>(planChevronFade).opacity, 1.0);

    await tester.tap(planToggle);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('解析 --steps 参数'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('agent 完成后自动折叠历史 trace 时同步隐藏多个 Run update_steps 卡片', (
    tester,
  ) async {
    final runtime = ChatConversationRuntimeState(
      conversationId: 78,
      mode: kChatRuntimeModeAgent,
    );
    addTearDown(runtime.dispose);
    const reducer = AgentEventReducer();
    for (var i = 1; i <= 3; i++) {
      reducer.reduce(
        runtime: runtime,
        event: {
          'method': 'session/update',
          'turnId': 'turn-update-steps',
          'params': {
            'sessionId': 'sess-update-steps',
            'update': {
              'sessionUpdate': 'tool_call',
              'toolCallId': 'update-steps-$i',
              'title': 'Run update_steps',
              'kind': 'other',
              'status': 'completed',
              'rawInput': {
                'steps': [
                  {'title': '步骤一', 'status': 'done'},
                  {
                    'title': '步骤二',
                    'status': i == 3 ? 'done' : 'in_progress',
                  },
                ],
              },
            },
          },
        },
      );
    }

    reducer.reduce(
      runtime: runtime,
      event: {
        'method': 'session/update',
        'turnId': 'turn-update-steps',
        'params': {
          'sessionId': 'sess-update-steps',
          'update': {
            'sessionUpdate': 'agent_message_chunk',
            'content': {'type': 'text', 'text': '这是最终正式回答。'},
          },
        },
      },
    );
    final messages = <ChatMessageModel>[
      ...runtime.messages,
      ChatMessageModel.userMessage('帮我修复', id: 'u-update-steps'),
    ];

    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Widget buildList({required Set<String> activeTurns}) {
      return MaterialApp(
        theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            width: 640,
            child: ChatMessageList(
              messages: messages,
              scrollController: scroll,
              activeAgentTurnIds: activeTurns,
              onBeforeTaskExecute: () async {},
              useAcpPresentation: true,
            ),
          ),
        ),
      );
    }

    // While running: update_steps cards display live as plan checklists.
    await tester.pumpWidget(buildList(activeTurns: const {'turn-update-steps'}));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('执行计划'), findsNWidgets(3));
    expect(find.text('Run update_steps'), findsNothing);

    // Once completed: trace auto-collapses and hides all Run update_steps cards,
    // leaving only the summary header and final answer.
    await tester.pumpWidget(buildList(activeTurns: const <String>{}));
    await tester.pumpAndSettle();
    expect(find.text('执行计划'), findsNothing);
    expect(find.text('Run update_steps'), findsNothing);
    expect(find.textContaining('这是最终正式回答', findRichText: true), findsOneWidget);

    // Tapping the folded header still opens the trace sheet containing them.
    await tester.tap(
      find.byKey(const ValueKey('agent-run-summary-turn-update-steps')),
    );
    await tester.pumpAndSettle();
    expect(find.text('执行计划'), findsNWidgets(3));

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
