// Run explicitly with flutter test --no-pub -r expanded test/benchmarks/chat_trace_benchmark.dart.
// Measurements are debug harness timings and resident memory, not device FPS.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/chat/widgets/message_bubble.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/models/chat_message_model.dart';

import '../chat/trace_fixture.dart';

const _pairs = int.fromEnvironment('PAIRS', defaultValue: 120);
const _conversations = 48;
const _messages = 500;

void _report(String name, Map<String, Object> values) {
  stdout.writeln('TRACE_BENCH ${jsonEncode({'case': name, ...values})}');
}

class _History extends InMemoryConversationHistoryStore {
  int reads = 0;

  @override
  Future<List<ChatMessageModel>> read(String conversationId) async {
    if (conversationId.startsWith('subagents:')) return const [];
    reads++;
    return List.generate(
      _messages,
      (i) => ChatMessageModel.fromJson({
        'id': '$conversationId-$i',
        'type': 2,
        'user': 3,
        'content': {
          'cardData': {
            'type': 'agent_tool_summary',
            'toolCallId': 'call-$i',
            'terminalOutput': '$conversationId/$i ${'result ' * 256}',
          },
        },
        'streamMeta': {'runId': 'turn-${i ~/ 10}', 'seq': i, 'isFinal': true},
      }),
    );
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('desktop restore with synthetic tool output', () async {
    final history = _History();
    final store = DesktopLocalStore(
      MemoryDesktopKeyValueBackend(),
      historyStore: history,
    );
    await store.saveConversations([
      for (var i = 0; i < _conversations; i++)
        DesktopConversationRecord(
          id: 'thread-$i',
          cwd: '/tmp',
          title: 'Chat $i',
          presetId: 'local',
          executable: 'fixture',
          createdAt: i,
          updatedAt: i,
        ),
    ]);
    final controller = DesktopWorkbenchController(
      store: store,
      scheduleTimers: false,
    );
    final baseline = ProcessInfo.currentRss;
    final timer = Stopwatch()..start();
    await controller.init(restoreSelectedSession: false);
    timer.stop();
    expect(
      controller.messagesFor(controller.selectedConversationId!),
      hasLength(_messages),
    );
    _report('restore', {
      'threads': _conversations,
      'rowsPerThread': _messages,
      'historyReads': history.reads,
      'initUs': timer.elapsedMicroseconds,
      'rssDeltaBytes': ProcessInfo.currentRss - baseline,
    });
    controller.dispose();
    await controller.drainBackgroundWrites();
  });

  test('bulk history insert', () {
    final data = interleavedTrace(4000);
    final samples = <int>[];
    for (var i = 0; i < 6; i++) {
      final rows = ObservableChatMessageList();
      final watch = Stopwatch()..start();
      rows.addAll(data);
      watch.stop();
      expect(rows.length, data.length);
      if (i > 0) samples.add(watch.elapsedMicroseconds);
      rows.dispose();
    }
    samples.sort();
    _report('insert', {'rows': data.length, 'medianUs': samples[2]});
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets('interleaved active trace on ${platform.name}', (tester) async {
      final rows = ObservableChatMessageList()
        ..replaceAllMessages(interleavedTrace(_pairs));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      addTearDown(rows.dispose);
      Widget page(bool running) => MaterialApp(
        theme: ThemeData(platform: platform),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ChatMessageList(
            messages: rows,
            scrollController: scroll,
            activeAgentTurnIds: running ? const {'run'} : const {},
            useAcpPresentation: true,
          ),
        ),
      );
      final watch = Stopwatch()..start();
      await tester.pumpWidget(page(true));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      watch.stop();
      final firstUs = watch.elapsedMicroseconds;
      final mounted = find
          .byType(MessageBubble, skipOffstage: false)
          .evaluate()
          .length;
      final elements = tester.allElements.length;
      final samples = <int>[];
      for (var i = 0; i < 12; i++) {
        watch
          ..reset()
          ..start();
        rows[0] = rows[0].copyWith(content: {'text': 'Tail update $i'});
        await tester.pump(const Duration(milliseconds: 16));
        watch.stop();
        if (i >= 2) samples.add(watch.elapsedMicroseconds);
      }
      samples.sort();
      expect(
        find.textContaining('Tail update 11', findRichText: true),
        findsOneWidget,
      );
      expect(scroll.position.extentAfter, lessThan(1.0));
      await tester.pumpWidget(page(false));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Tail update 11', findRichText: true),
        findsOneWidget,
      );
      _report(platform.name, {
        'pairs': _pairs,
        'mountedBubbles': mounted,
        'elements': elements,
        'initialSixPumpsUs': firstUs,
        'medianUpdateUs': (samples[4] + samples[5]) ~/ 2,
        'collapsedBubbles': find
            .byType(MessageBubble, skipOffstage: false)
            .evaluate()
            .length,
      });
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
