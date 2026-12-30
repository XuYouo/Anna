import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/deep_thinking_card.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_event_reducer.dart';
import 'package:ui/theme/app_theme.dart';
import 'package:ui/widgets/agent_avatar.dart';
import 'package:ui/widgets/omnibot_markdown_body.dart';
import 'package:ui/widgets/streaming_text.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });
  tearDown(LegacyTextLocalizer.clearResolvedLocale);

  testWidgets('桌面思考中与结束后均渲染 Markdown，原位追加并可选择', (tester) async {
    Widget card(String text, {bool complete = false}) => MaterialApp(
      theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: DeepThinkingCard(
          thinkingText: text,
          isLoading: !complete,
          stage: complete ? 4 : 2,
          autoCollapseOnComplete: false,
          showStatusAvatar: false,
          isCollapsible: true,
        ),
      ),
    );
    const first = '## 核实计划\n- **确认** 输入\n- 检查 `demo`';
    await tester.pumpWidget(card(first));
    Future<void> reveal() async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await reveal();
    final stream = find.byType(StreamingText);
    final body = find.byType(OmnibotMarkdownBody);
    final state = tester.state(stream);
    expect(tester.widget<StreamingText>(stream).isFinal, isFalse);
    expect(tester.widget<StreamingText>(stream).selectable, isTrue);
    expect(tester.widget<OmnibotMarkdownBody>(body).data, first);
    expect(find.textContaining('## 核实计划', findRichText: true), findsNothing);
    expect(find.textContaining('核实计划', findRichText: true), findsWidgets);
    const update = '$first\n\n> 结论';
    await tester.pumpWidget(card(update, complete: true));
    await reveal();
    expect(tester.state(stream), same(state));
    expect(tester.widget<StreamingText>(stream).isFinal, isTrue);
    expect(tester.widget<OmnibotMarkdownBody>(body).data, update);
    expect(find.textContaining('结论', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ACP 响应中正在思考与上方工具条左对齐，完成后不发生水平跳动', (tester) async {
    final runtime = ChatConversationRuntimeState(
      conversationId: 91,
      mode: kChatRuntimeModeAgent,
    );
    addTearDown(runtime.dispose);
    const reducer = AgentEventReducer();
    reducer.reduce(
      runtime: runtime,
      event: {
        'method': 'session/update',
        'turnId': 'turn-align',
        'params': {
          'sessionId': 'sess-align',
          'update': {
            'sessionUpdate': 'tool_call',
            'toolCallId': 'tool-1',
            'title': 'Read main.dart',
            'kind': 'read',
            'status': 'completed',
          },
        },
      },
    );
    reducer.reduce(
      runtime: runtime,
      event: {
        'method': 'session/update',
        'turnId': 'turn-align',
        'params': {
          'sessionId': 'sess-align',
          'update': {
            'sessionUpdate': 'agent_thought_chunk',
            'content': {'type': 'text', 'text': '正在检查代码对齐问题'},
          },
        },
      },
    );

    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Widget buildList(List<ChatMessageModel> messages) => MaterialApp(
      theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: SizedBox(
          width: 720,
          height: 520,
          child: ChatMessageList(
            messages: messages,
            scrollController: scroll,
            activeAgentTurnIds: const {'turn-align'},
            onBeforeTaskExecute: () async {},
            useAcpPresentation: true,
          ),
        ),
      ),
    );

    final runningMessages = [
      ...runtime.messages,
      ChatMessageModel.userMessage('检查对齐', id: 'u-align'),
    ];
    await tester.pumpWidget(buildList(runningMessages));
    await tester.pump(const Duration(milliseconds: 250));

    final toolIcon = find.descendant(
      of: find.byKey(const ValueKey('inline-file-diff-title-toggle')),
      matching: find.byType(Icon),
    );
    final thinkingLabel = find.text('正在思考');
    expect(toolIcon, findsOneWidget);
    expect(thinkingLabel, findsOneWidget);
    // No duplicate bot avatar on ACP thinking blocks.
    expect(find.byType(AgentAvatarButton), findsNothing);
    // Active "正在思考" shares the exact left alignment of the tool row icon above it.
    final thinkingLeft = tester.getTopLeft(thinkingLabel).dx;
    expect(thinkingLeft, closeTo(tester.getTopLeft(toolIcon).dx, 0.5));

    // Complete thinking while turn is still active: "思考完成" keeps identical left edge.
    final updatedMessages = runningMessages.map((msg) {
      if (msg.cardData?['type'] != 'deep_thinking') return msg;
      return msg.copyWith(
        content: {
          ...?msg.content,
          'cardData': {
            ...msg.cardData!,
            'stage': 4,
            'isLoading': false,
            'isCollapsible': true,
            'endTime': DateTime.now().millisecondsSinceEpoch,
          },
        },
      );
    }).toList();
    await tester.pumpWidget(buildList(updatedMessages));
    await tester.pump(const Duration(milliseconds: 250));

    final doneLabel = find.text('思考完成');
    expect(doneLabel, findsOneWidget);
    expect(tester.getTopLeft(doneLabel).dx, closeTo(thinkingLeft, 0.5));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
