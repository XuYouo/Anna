import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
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

  testWidgets('压缩只在完成后显示勾，稀疏更新与迟到事件不会重复创建或回退', (tester) async {
    update(start);
    final call = runtime.messages.single;
    expect(isAgentPlanMessage(call), isFalse);
    expect(call.cardData!['toolType'], 'compaction');
    await tester.pumpWidget(single());
    expect(find.text('compacting'), findsOneWidget);
    expect(find.text('计划'), findsNothing);
    expect(find.byIcon(LucideIcons.loader), findsOneWidget);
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

  testWidgets('成组调用的标题和展开行均显示进度，保留普通工具状态', (tester) async {
    update(start);
    await tester.pumpWidget(
      frame(
        DesktopToolCallGroup(
          groupKey: 'group',
          messages: [
            ChatMessageModel.cardMessage({
              'type': 'agent_tool_summary',
              'toolType': 'terminal',
              'toolTitle': '检查环境',
              'status': 'success',
            }, id: 'first'),
            runtime.messages.single,
          ],
          expanded: true,
          onToggle: () {},
        ),
      ),
    );
    expect(find.text('compacting'), findsNWidgets(2));
    expect(find.byIcon(LucideIcons.loader), findsNWidgets(2));
    expect(find.byIcon(LucideIcons.circleCheck), findsNothing);
    expect(find.byIcon(LucideIcons.squareTerminal), findsOneWidget);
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
