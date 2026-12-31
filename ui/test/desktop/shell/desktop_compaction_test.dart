import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/features/home/pages/chat/widgets/desktop_tool_call_group.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/card_widget_factory.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_event_reducer.dart';
import 'package:ui/services/agent_message_kinds.dart';
import 'package:ui/theme/app_theme.dart';

void main() {
  late ChatConversationRuntimeState runtime;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
    runtime = ChatConversationRuntimeState(
      conversationId: 42,
      mode: kChatRuntimeModeAgent,
    );
  });
  tearDown(() {
    runtime.dispose();
    LegacyTextLocalizer.clearResolvedLocale();
  });

  void update(Map<String, dynamic> data) {
    const AgentEventReducer().reduce(
      runtime: runtime,
      event: {
        'method': 'session/update',
        'turnId': 'turn',
        'params': {'sessionId': 'session', 'update': data},
      },
    );
  }

  const start = {
    'sessionUpdate': 'tool_call',
    'toolCallId': 'cmp',
    'title': 'Compact conversation',
    'kind': 'think',
    'status': 'in_progress',
  };

  Widget frame(Widget child) => MaterialApp(
    theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh'),
    home: Scaffold(body: SizedBox(width: 355, child: child)),
  );

  Widget single() =>
      frame(CardWidgetFactory.createCard(runtime.messages.single.cardData!));

  const native = {
    'sessionUpdate': 'compaction_update',
    'compactionId': 'native',
  };
  const fragment = {
    'sessionUpdate': 'compaction_summary_chunk',
    'compactionId': 'native',
    'content': {'type': 'text', 'text': '原始'},
  };

  testWidgets('原生压缩流按会话和压缩 ID 就地更新，终态后不再回到进行中', (tester) async {
    runtime.activeAcpSessionId = 'session';
    update(fragment);
    final id = runtime.messages.single.id;
    expect(runtime.messages.single.turnId, 'turn');
    await tester.pumpWidget(single());
    expect(find.text('compacting'), findsOneWidget);
    update({
      ...fragment,
      'content': {'type': 'text', 'text': '摘要'},
    });
    update({
      ...native,
      'status': 'in_progress',
      '_meta': {'v': 1},
    });
    expect(runtime.messages.single.cardData?['summary'], '原始摘要');
    expect(runtime.lastAcpCompaction, isNull);
    update({...native, 'status': 'completed'});
    update(fragment);
    update({...native, 'status': 'in_progress'});
    expect(runtime.messages.single.id, id);
    expect(runtime.messages.single.cardData?['summary'], '原始摘要');
    expect(runtime.lastAcpCompaction?.id, id);
    await tester.pumpWidget(single());
    expect(find.text('上下文已压缩'), findsOneWidget);
    update({
      ...native,
      'status': 'completed',
      '_meta': null,
      'summary': [
        {'type': 'text', 'text': '修正'},
      ],
    });
    expect(runtime.lastAcpCompaction?.cardData?['summary'], '修正');
    expect(runtime.messages.single.cardData?['_meta'], isNull);
    update({...native, 'status': 'completed', 'summary': null});
    expect(runtime.messages.single.cardData?['summary'], isEmpty);
  });

  test('空闲压缩独立于提示，忽略外会话、取消、失败和重连重复块', () {
    runtime.activeAcpSessionId = 'session';
    void idle(
      Map<String, dynamic> data, {
      String session = 'session',
      bool replay = false,
    }) {
      const AgentEventReducer().reduce(
        runtime: runtime,
        event: {
          'method': 'session/update',
          'replay': replay,
          'params': {'sessionId': session, 'update': data},
        },
      );
    }

    idle({...native, 'status': 'completed'}, session: 'other');
    idle(fragment, replay: true);
    expect(runtime.messages, isEmpty);
    idle(fragment);
    idle(fragment, replay: true);
    idle({...native, 'status': 'failed', 'error': '无法生成摘要'});
    idle({...native, 'status': 'completed'});
    expect(runtime.messages.single.turnId, isNull);
    expect(runtime.messages.single.cardData?['summary'], '原始');
    expect(runtime.messages.single.cardData?['error'], '无法生成摘要');
    expect(runtime.messages.single.cardData?['status'], 'failed');
    idle({...native, 'compactionId': 'other', 'status': 'cancelled'});
    expect(runtime.messages.first.cardData?['status'], 'interrupted');
    expect(runtime.lastAcpCompaction, isNull);
    expect(runtime.isAiResponding, isFalse);
    idle({...native, 'compactionId': 'ok', 'status': 'completed'});
    expect(runtime.lastAcpCompaction?.id, runtime.messages.first.id);
    expect(runtime.messages, hasLength(3));
  });

  test('显式导入恢复已有压缩行，历史事件不触发本轮压缩完成', () {
    final updates = [
      fragment,
      {...native, 'status': 'completed'},
    ];
    for (var i = 0; i < 2; i++) {
      const AgentEventReducer().importAcpHistory(
        runtime: runtime,
        sessionId: 'session',
        updates: updates,
      );
    }
    expect(runtime.messages.single.cardData?['summary'], '原始');
    expect(runtime.messages.single.cardData?['status'], 'success');
    expect(runtime.lastAcpCompaction, isNull);
  });

  testWidgets('压缩只在完成后显示勾，稀疏更新与迟到事件不会重复创建或回退', (tester) async {
    update(start);
    final call = runtime.messages.single;
    expect(isAgentPlanMessage(call), isFalse);
    expect(call.cardData!['toolType'], 'compaction');
    await tester.pumpWidget(single());
    expect(find.text('compacting'), findsOneWidget);
    expect(find.text('计划'), findsNothing);
    expect(find.byKey(const ValueKey('compacting-motion')), findsOneWidget);
    expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
    for (final status in ['completed', 'in_progress']) {
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'cmp',
        'status': status,
      });
      expect(runtime.messages.single.id, call.id);
      expect(runtime.messages.single.cardData!['toolType'], 'compaction');
      await tester.pumpWidget(single());
      expect(find.text('compacting'), findsNothing);
      expect(find.byKey(const ValueKey('compacting-motion')), findsNothing);
      expect(find.text('上下文已压缩'), findsOneWidget);
      expect(find.byIcon(LucideIcons.circleCheck), findsOneWidget);
    }
  });

  test('重复 think 类型但省略标题和元数据时，沿用压缩类型、标题和调用标识', () {
    update(start);
    final first = runtime.messages.single;
    for (final status in ['in_progress', 'completed']) {
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'cmp',
        'kind': 'think',
        'status': status,
      });
      final call = runtime.messages.single;
      expect(call.id, first.id);
      expect(call.cardData!['toolCallId'], 'cmp');
      expect(call.cardData!['toolTitle'], start['title']);
      expect(call.cardData!['toolType'], 'compaction');
      expect(isAgentPlanMessage(call), isFalse);
      expect(
        call.cardData!['status'],
        status == 'completed' ? 'success' : 'running',
      );
    }
  });

  testWidgets('压缩失败只显示错误状态，不冒充成功', (tester) async {
    const meta = {
      'claudeCode': {'toolName': 'compact'},
    };
    update({...start, 'title': '压缩上下文', '_meta': meta});
    await tester.pumpWidget(single());
    expect(find.text('compacting'), findsOneWidget);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'cmp',
      'status': 'failed',
      'content': [
        {
          'type': 'content',
          'content': {'type': 'text', 'text': 'Compaction failed: timeout'},
        },
      ],
      'rawOutput': {'error': 'timeout'},
      '_meta': meta,
    });
    await tester.pumpWidget(single());
    expect(find.text('compacting'), findsNothing);
    expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
    expect(find.byIcon(LucideIcons.triangleAlert), findsOneWidget);
  });

  testWidgets('压缩在前后工具组之间单独显示，折叠、展开和完成时不占用标题', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Future<void> render() async {
      await tester.pumpWidget(
        frame(
          ChatMessageList(
            messages: runtime.messages.toList(),
            scrollController: scroll,
            onBeforeTaskExecute: () async {},
            useAcpPresentation: true,
            activeAgentTurnIds: const {'turn'},
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }

    void tool(int i) {
      update({
        'sessionUpdate': 'tool_call',
        'toolCallId': 'cmd-$i',
        'kind': 'execute',
        'title': '检查 $i',
        'status': 'completed',
      });
    }

    final groups = find.byType(DesktopToolCallGroup);
    final toggle = find.byKey(
      const ValueKey('agent-tool-call-group-toggle-turn-cmd-0'),
    );
    final list = find.byKey(
      const PageStorageKey('desktop-tool-list-turn-cmd-0'),
    );
    final status = find.text('compacting');
    for (var i = 0; i < 9; i++) {
      tool(i);
    }
    await render();
    await tester.tap(toggle);
    await tester.pump();
    await tester.drag(list, const Offset(0, -65));
    await tester.pump(const Duration(seconds: 1));
    double offset() => tester
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position
        .pixels;
    final before = offset();
    expect(before, greaterThan(0));
    update(start);
    await render();
    expect(status, findsOneWidget);
    expect(find.descendant(of: groups, matching: status), findsNothing);
    expect(find.textContaining('Compact conversation'), findsNothing);
    expect(tester.widget<DesktopToolCallGroup>(groups).messages, hasLength(9));
    expect(offset(), closeTo(before, .1));
    expect(
      tester.getBottomLeft(groups).dy,
      lessThan(tester.getCenter(status).dy),
    );

    await tester.tap(toggle);
    await tester.pump();
    expect(list, findsNothing);
    expect(status, findsOneWidget);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'cmp',
      'status': 'completed',
    });
    tool(9);
    tool(10);
    await render();
    expect(status, findsNothing);
    expect(groups, findsNWidgets(2));
    final done = find.text('上下文已压缩');
    expect(done, findsOneWidget);
    expect(
      tester.getBottomLeft(groups.first).dy,
      lessThan(tester.getCenter(done).dy),
    );
    expect(
      tester.getTopLeft(groups.last).dy,
      greaterThan(tester.getCenter(done).dy),
    );
    await tester.tap(toggle);
    await tester.pump();
    expect(offset(), closeTo(before, .1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('压缩图标逐帧向中间收拢，文本和状态行位置保持稳定', (tester) async {
    update(start);
    await tester.pumpWidget(single());
    final icon = find.byKey(const ValueKey('compacting-motion'));
    final label = find.text('compacting');
    final origin = tester.getRect(label);
    expect(
      (tester.getTopLeft(icon).dx + origin.right) / 2,
      closeTo(355 / 2, 1),
    );
    Future<int> occupiedHeight() async {
      final render = tester.renderObject<RenderRepaintBoundary>(icon);
      final image = render.toImageSync(pixelRatio: 2);
      final data = (await tester.runAsync(() => image.toByteData()))!;
      final rows = <int>{};
      for (int i = 3; i < data.lengthInBytes; i += 4) {
        if (data.getUint8(i) > 50) rows.add(i ~/ (image.width * 4));
      }
      image.dispose();
      return rows.last - rows.first + 1;
    }

    final initial = await occupiedHeight();
    await tester.pump(const Duration(milliseconds: 850));
    expect(await occupiedHeight(), lessThan(initial - 5));
    expect(tester.getRect(label), origin);
    await tester.pump(const Duration(milliseconds: 850));
    expect(await occupiedHeight(), initial);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'cmp',
      'status': 'cancelled',
    });
    await tester.pumpWidget(single());
    await tester.pumpAndSettle();
    expect(icon, findsNothing);
    expect(find.text('上下文压缩已中断'), findsOneWidget);
    expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
  });

  testWidgets('减少动态效果时保留独立的压缩文字，不启动动画', (tester) async {
    update(start);
    await tester.pumpWidget(
      frame(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: CardWidgetFactory.createCard(
            runtime.messages.single.cardData!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('compacting'), findsOneWidget);
    expect(find.byKey(const ValueKey('compacting-motion')), findsNothing);
    expect(find.byIcon(LucideIcons.foldVertical), findsOneWidget);
  });

  testWidgets('兼容曾投影为计划的历史工具，不改写真实计划', (tester) async {
    const legacy = {
      'type': 'agent_tool_summary',
      'uiStyle': 'agent_tool',
      'toolType': 'plan',
      'toolName': 'agent.plan',
      'toolTitle': 'Compact conversation',
      'toolCallId': 'old',
      'status': 'running',
    };
    expect(isAgentPlanMessage(ChatMessageModel.cardMessage(legacy)), isFalse);
    await tester.pumpWidget(frame(CardWidgetFactory.createCard(legacy)));
    expect(find.text('compacting'), findsOneWidget);
    expect(find.text('计划'), findsNothing);
    expect(
      isAgentPlanMessage(
        ChatMessageModel.cardMessage({
          ...legacy,
          'planEntries': [
            {'content': 'Compact conversation', 'status': 'pending'},
          ],
        }),
      ),
      isTrue,
    );
  });
}
