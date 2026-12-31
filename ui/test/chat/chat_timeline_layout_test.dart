import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/chat/timeline/agent_run_details_sheet.dart';
import 'package:ui/chat/timeline/agent_run_header.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/chat/timeline/chat_timeline_layout.dart';
import 'package:ui/chat/timeline/desktop_tool_call_group.dart';
import 'package:ui/chat/widgets/message_bubble.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/models/chat_message_model.dart';

import 'trace_fixture.dart';

ChatTimelineLayout _layout(
  List<ChatMessageModel> source, {
  bool running = true,
}) => ChatTimelineLayout(
  source,
  activeTaskIds: running ? const {'run'} : const {},
  agentId: null,
  hideToolCards: false,
  useAcpPresentation: true,
  desktop: true,
);

Widget _page(
  ObservableChatMessageList source,
  ScrollController scroll, {
  required TargetPlatform platform,
  ChatMessageListNavigator? navigator,
  bool running = true,
  String id = 'conversation',
}) => MaterialApp(
  theme: ThemeData(platform: platform),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: ChatMessageList(
      key: ValueKey(id),
      messages: source,
      navigator: navigator,
      scrollController: scroll,
      activeAgentTurnIds: running ? const {'run'} : const {},
      useAcpPresentation: true,
    ),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('one logical turn retains all items, keys, and one detail history', () {
    final messages = interleavedTrace(120);
    final layout = _layout(messages);
    final rows = layout.rows.where((row) => row.slice != null).toList();
    expect(rows.length, greaterThan(10));
    expect(
      rows.where((row) => row.slice!.startsTurn).single.key,
      'agent-run-run',
    );
    expect(rows.map((row) => row.entry.group).toSet(), hasLength(1));
    expect(rows.map((row) => row.slice!.primaryId).toSet(), {'text-119'});
    expect(
      rows.reversed
          .expand((row) => row.slice!.segments)
          .expand((segment) => segment.messages),
      messages.take(240).toList().reversed,
    );
    expect(layout.rowIndices.length, layout.rows.length);
    final extended = _layout(interleavedTrace(121));
    expect(
      extended.rows.skip(1).map((row) => row.key),
      layout.rows.map((row) => row.key),
    );
    final completed = _layout(messages, running: false);
    expect(completed.rows, hasLength(2));
    final history = agentRunDetailMessages(completed.rows.first.entry.group!);
    expect(history, messages.skip(1).take(239).toList().reversed);
  });

  test(
    'a long process-only segment splits between controls, never within a batch',
    () {
      final calls = interleavedTrace(80).where((m) => m.type == 2).toList();
      expect(_layout(calls).rows, hasLength(1));
      final messages = [
        for (int i = 0; i < 20; i++) ...[
          ChatMessageModel.cardMessage(
            {'type': 'deep_thinking'},
            id: 'think-$i',
            streamMeta: const {'runId': 'run'},
          ),
          ...calls.skip(i * 4).take(4),
        ],
      ];
      final layout = _layout(messages);
      expect(layout.rows.length, greaterThan(1));
      for (final row in layout.rows) {
        final process = row.slice!.segments.single;
        expect(process.isProcess, isTrue);
        expect(
          process.messages.where((m) => m.id.startsWith('call-')),
          hasLength(8),
        );
      }
      expect(
        layout.rows.reversed.expand((r) => r.slice!.segments.single.messages),
        messages.reversed,
      );
    },
  );

  testWidgets('desktop themes share batched calls and keep media separate', (
    tester,
  ) async {
    final calls = interleavedTrace(3).where((m) => m.type == 2).toList();
    final source = ObservableChatMessageList()
      ..addAll([
        ...calls,
        calls.last.copyWith(
          id: 'clip',
          content: {
            'cardData': {
              ...calls.last.cardData!,
              'audioDataUrl': 'data:audio/ogg;base64,YQ==',
              'toolCallId': 'clip',
            },
          },
        ),
      ]);
    addTearDown(source.dispose);
    for (final platform in [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _page(source, scroll, platform: platform, id: platform.name),
      );
      await tester.pump(const Duration(milliseconds: 50));
      final groups = find.byType(DesktopToolCallGroup);
      if (platform == TargetPlatform.android ||
          platform == TargetPlatform.iOS) {
        expect(groups, findsNothing);
      } else {
        expect(groups, findsOneWidget);
        expect(
          tester.widget<DesktopToolCallGroup>(groups).messages,
          calls.reversed,
        );
        expect(find.byType(MessageBubble), findsOneWidget);
      }
      // Start each platform with a fresh theme, outside theme interpolation.
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets(
      'stream growing through the split follows the latest row on ${platform.name}',
      (tester) async {
        final trace = interleavedTrace(80);
        final rows = ObservableChatMessageList()..add(trace.last);
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        addTearDown(rows.dispose);
        await tester.pumpWidget(_page(rows, scroll, platform: platform));
        for (var i = 0; i < 80; i++) {
          final start = trace.length - 3 - 2 * i;
          rows.insert(0, trace[start + 1]);
          rows.insert(0, trace[start]);
          await tester.pump(const Duration(milliseconds: 16));
          if (i == 4 || i == 30 || i == 79) {
            await tester.pump(const Duration(milliseconds: 32));
            expect(
              scroll.position.extentAfter,
              lessThan(1.0),
              reason: 'pair $i',
            );
            expect(
              find.textContaining('Step $i ', findRichText: true),
              findsOneWidget,
            );
            expect(
              find.byType(MessageBubble, skipOffstage: false).evaluate().length,
              lessThan(40),
            );
          }
        }
        await tester.pumpWidget(
          _page(rows, scroll, platform: platform, running: false),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AgentRunHeader), findsOneWidget);
        expect(
          find.textContaining('Step 79 ', findRichText: true),
          findsOneWidget,
        );
        expect(scroll.position.extentAfter, lessThan(1.0));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
    testWidgets(
      'long live trace stays lazy, rehydrates offscreen content and folds on ${platform.name}',
      (tester) async {
        final rows = ObservableChatMessageList()..addAll(interleavedTrace(160));
        final scroll = ScrollController();
        final navigator = ChatMessageListNavigator();
        addTearDown(scroll.dispose);
        addTearDown(rows.dispose);
        await tester.pumpWidget(
          _page(rows, scroll, platform: platform, navigator: navigator),
        );
        await tester.pump(const Duration(milliseconds: 32));
        final mounted = find.byType(MessageBubble, skipOffstage: false);
        expect(mounted.evaluate().length, lessThan(40));
        expect(
          find.textContaining('Step 159', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.textContaining('Step 0 ', findRichText: true),
          findsNothing,
        );
        final oldRevision = rows.structureRevision;
        final first = rows.indexOfId('text-0');
        rows[first] = rows[first].copyWith(
          content: {'text': 'Updated offscreen'},
        );
        rows[0] = rows[0].copyWith(content: {'text': 'Updated tail'});
        await tester.pump(const Duration(milliseconds: 16));
        expect(rows.structureRevision, oldRevision);
        expect(
          find.textContaining('Updated tail', findRichText: true),
          findsOneWidget,
        );
        expect(scroll.position.extentAfter, lessThan(1.0));
        bool? jumped;
        navigator
            .animateToEntry('agent-run-run')
            .then((success) => jumped = success);
        for (var i = 0; i < 130 && jumped == null; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(jumped, isTrue);
        expect(find.byType(AgentRunHeader), findsOneWidget);
        expect(
          find.textContaining('Updated offscreen', findRichText: true),
          findsOneWidget,
        );
        final before = scroll.offset;
        rows[0] = rows[0].copyWith(content: {'text': 'Final answer'});
        await tester.pump(const Duration(milliseconds: 16));
        expect(scroll.offset, closeTo(before, 1.0));
        await tester.pumpWidget(
          _page(
            rows,
            scroll,
            platform: platform,
            navigator: navigator,
            running: false,
          ),
        );
        expect(mounted.evaluate().length, lessThan(40));
        await tester.pumpAndSettle();
        expect(find.byType(AgentRunHeader), findsOneWidget);
        expect(
          find.textContaining('Final answer', findRichText: true),
          findsOneWidget,
        );
        await tester.tap(find.byType(AgentRunHeader));
        await tester.pumpAndSettle();
        expect(find.byType(AgentRunDetailsSheet), findsOneWidget);
        expect(
          find.byKey(const ValueKey('agent-run-details-row-text-0')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'expanded mobile tool batch is bounded and remains open on append',
    (tester) async {
      final source = ObservableChatMessageList()
        ..addAll(interleavedTrace(200).where((m) => m.type == 2));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      addTearDown(source.dispose);
      await tester.pumpWidget(
        _page(source, scroll, platform: TargetPlatform.android),
      );
      await tester.pump(const Duration(milliseconds: 32));
      final toggle = find.byKey(
        const ValueKey('agent-tool-call-group-toggle-run-call-0-call-1'),
      );
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final bubbles = find.byType(MessageBubble, skipOffstage: false);
      expect(bubbles.evaluate().length, inInclusiveRange(1, 40));
      source.insert(0, interleavedTrace(201)[1]);
      await tester.pump();
      expect(bubbles.evaluate().length, inInclusiveRange(1, 40));
      expect(toggle, findsOneWidget);
      await tester.pumpWidget(
        _page(source, scroll, platform: TargetPlatform.android, id: 'other'),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(toggle, findsOneWidget);
      expect(bubbles, findsNothing);
      await tester.pumpWidget(
        _page(source, scroll, platform: TargetPlatform.android),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(bubbles.evaluate().length, inInclusiveRange(1, 40));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
