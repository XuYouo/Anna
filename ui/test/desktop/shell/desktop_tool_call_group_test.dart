import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/shell/desktop_message_actions.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/agent_tool_transcript.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_event_reducer.dart';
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
    await tester.tap(toggle);
    await tester.pump();
    expect(list, findsOneWidget);
    await tool(1, complete: true);
    expect(list, findsOneWidget);
    await tool(0, complete: true);
    expect(list, findsOneWidget);
    await tool(2);
    expect(list, findsOneWidget);
    await tool(2, complete: true);
    expect(list, findsOneWidget);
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
}
