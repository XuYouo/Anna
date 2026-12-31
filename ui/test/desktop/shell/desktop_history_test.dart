import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/models/chat_message_model.dart';

import 'fake_desktop_runtime.dart';

class _History extends InMemoryConversationHistoryStore {
  final reads = <String>[];
  final barriers = <String, Completer<void>>{};
  final failWrites = <String>{};

  @override
  Future<List<ChatMessageModel>> read(String conversationId) async {
    reads.add(conversationId);
    final result = await super.read(conversationId);
    await barriers[conversationId]?.future;
    return result;
  }

  @override
  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) async {
    if (failWrites.contains(conversationId)) throw StateError('disk full');
    await super.writeSnapshot(
      conversationId,
      newestFirstMessages,
      allowEmpty: allowEmpty,
    );
  }
}

DesktopConversationRecord _record(int index) => DesktopConversationRecord(
  id: 'c$index',
  title: 'Chat $index',
  presetId: 'codex',
  executable: 'fixture',
  cwd: '/tmp',
  archived: index == 15,
  createdAt: index,
  updatedAt: index,
  thread: index == 14
      ? const DesktopThreadContext(kind: DesktopThreadKind.side, parentId: 'c0')
      : const DesktopThreadContext(),
);

List<ChatMessageModel> _messages(String id) => [
  ChatMessageModel.assistantMessage('answer for $id', id: 'a-$id'),
  ChatMessageModel.cardMessage({
    'type': 'agent_tool_summary',
    'output': 'hidden $id',
  }, id: 't-$id'),
  ChatMessageModel.userMessage('question for $id', id: 'q-$id'),
];

void main() {
  late _History history;
  late DesktopLocalStore store;
  late MemoryDesktopKeyValueBackend backend;
  late DesktopWorkbenchController controller;
  late FakeDesktopRuntime runtime;

  setUp(() async {
    history = _History();
    backend = MemoryDesktopKeyValueBackend();
    store = DesktopLocalStore(backend, historyStore: history);
    await store.saveConversations(List.generate(16, _record));
    await store.savePreferences(
      const DesktopPreferences(selectedConversationId: 'c0'),
    );
    for (var i = 0; i < 16; i++) {
      await store.saveMessages('c$i', _messages('c$i'));
    }
    runtime = FakeDesktopRuntime();
    controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      scheduleTimers: false,
      resolveExecutable: (_) => null,
    );
  });

  tearDown(() async {
    for (final gate in history.barriers.values) {
      if (!gate.isCompleted) gate.complete();
    }
    controller.dispose();
    await controller.drainBackgroundTasks();
    await controller.drainBackgroundWrites();
  });

  Future<void> init() => controller.init(restoreSelectedSession: false);

  test(
    'only the selected history opens, and pending reads never change selection',
    () async {
      await init();
      expect(history.reads, ['c0', 'subagents:c0']);
      expect(controller.messagesFor('c0').first.text, 'answer for c0');
      final pending = history.barriers['c1'] = Completer();
      controller.selectConversation('c1', ensureOpen: false);
      expect(controller.isLoadingHistory('c1'), isTrue);
      final open = controller.ensureSessionOpen('c1');
      expect(runtime.openCalls, isEmpty);
      controller.selectConversation('c15');
      await controller.ensureHistoryLoaded('c15');
      expect(controller.messagesFor('c15').first.text, 'answer for c15');
      pending.complete();
      await open;
      expect(controller.selectedConversationId, 'c15');
      expect(history.reads.where((id) => id == 'c1'), hasLength(1));
      expect(
        runtime.openCalls.single.initialMessages!.first.text,
        'answer for c1',
      );
      final live = runtime.requireFake('c1').messages;
      expect(controller.timelineMessagesFor('c1'), same(live));
      final capture = controller.messagesFor('c1');
      expect(capture.clear, throwsUnsupportedError);
      live.removeAt(0);
      expect(capture.first.text, 'answer for c1');
    },
  );

  test(
    'pending new chat skips transcript I/O until a thread is selected',
    () async {
      await store.savePreferences(
        const DesktopPreferences(newChatProject: '/tmp'),
      );
      await init();
      expect(controller.selectedConversationId, isNull);
      expect(history.reads, isEmpty);
      controller.selectConversation('c3', ensureOpen: false);
      await controller.drainBackgroundTasks();
      expect(controller.cachedMessagesFor('c3').first.text, 'answer for c3');
    },
  );

  test('side pane and handoff recover unopened conversations', () async {
    await init();
    controller.showRelated('c14');
    await controller.drainBackgroundTasks();
    expect(controller.messagesFor('c14').first.text, 'answer for c14');
    final fork = await controller.startRelated(
      'c8',
      kind: DesktopThreadKind.fork,
      reveal: false,
    );
    expect(
      controller.recordById(fork)!.thread.inherited,
      contains('answer for c8'),
    );
    await controller.resetContext('c7', carryHistory: true);
    expect(
      controller.recordById('c7')!.thread.pendingContext,
      contains('question for c7'),
    );
  });

  test('archive fallback reads the newly selected conversation', () async {
    await init();
    controller.setConversationArchived('c0', true);
    await controller.drainBackgroundTasks();
    expect(controller.selectedConversationId, 'c14');
    expect(controller.messagesFor('c14').first.text, 'answer for c14');
  });

  test(
    'eviction only drops durable copies and cold reads are repeatable',
    () async {
      await init();
      final session = await controller.ensureSessionOpen('c1');
      history.failWrites.add('c1');
      session!.messages.insert(
        0,
        ChatMessageModel.userMessage('unsaved', id: 'new'),
      );
      await controller.closeSession('c1');
      for (var i = 2; i < 16; i++) {
        await controller.ensureHistoryLoaded('c$i');
      }
      expect(controller.messagesFor('c0'), isNotEmpty);
      expect(controller.cachedMessagesFor('c1').first.text, 'unsaved');
      expect(controller.cachedMessagesFor('c2'), isEmpty);
      expect(
        controller.conversations
            .where((c) => controller.cachedMessagesFor(c.id).isNotEmpty)
            .length,
        lessThanOrEqualTo(9),
      );
      await controller.ensureHistoryLoaded('c2');
      expect(controller.messagesFor('c2').first.text, 'answer for c2');
      expect(history.reads.where((id) => id == 'c2'), hasLength(2));
    },
  );

  test(
    'failed subagent snapshot keeps its last transcript during eviction',
    () async {
      await init();
      await controller.ensureSessionOpen('c1');
      final session = runtime.requireFake('c1');
      session.subagents['child'] = AcpSubagentSession.fromJson({
        'root': session.sessionId,
        'parent': session.sessionId,
        'session': 'child',
        'title': 'offline result',
        'turns': ['turn'],
        'start': 1000,
        'end': 6000,
        'state': {'state': 'idle', 'stopReason': 'end_turn'},
        'messages': [
          ChatMessageModel.assistantMessage('kept', id: 'done').toJson(),
        ],
      });
      history.failWrites.add('subagents:c1');
      runtime.emitSubagentUpdate('c1');
      await controller.closeSession('c1');
      await controller.drainBackgroundWrites();
      for (var i = 2; i < 16; i++) {
        await controller.ensureHistoryLoaded('c$i');
      }
      expect(controller.cachedMessagesFor('c2'), isEmpty);
      expect(await history.hasHistory('subagents:c1'), isFalse);
      expect(
        controller
            .nativeThreads('c1')
            .single
            .child
            .transcript
            .messages
            .single
            .text,
        'kept',
      );
      history.failWrites.clear();
      await controller.ensureSessionOpen('c1');
      await controller.closeSession('c1');
      for (var i = 2; i < 16; i++) {
        await controller.ensureHistoryLoaded('c$i');
      }
      expect(controller.nativeThreads('c1'), isEmpty);
      await controller.ensureHistoryLoaded('c1');
      expect(
        controller
            .nativeThreads('c1')
            .single
            .child
            .transcript
            .messages
            .single
            .text,
        'kept',
      );
    },
  );

  test('deletion and fresh start cannot republish an older read', () async {
    await init();
    for (final id in ['c1', 'c2']) {
      final gate = history.barriers[id] = Completer();
      controller.selectConversation(id, ensureOpen: false);
      final done = id == 'c1'
          ? controller.deleteConversation(id)
          : controller.ensureSessionOpen(id, resumeSessionId: false);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await done;
      await controller.drainBackgroundTasks();
      expect(controller.cachedMessagesFor(id), isEmpty);
      expect(await store.loadMessages(id), isEmpty);
    }
    expect(controller.recordById('c1'), isNull);
    expect(runtime.openCalls.single.initialMessages, isEmpty);
  });

  test('search can match archived and legacy history without warming or modifying it', () async {
    await init();
    expect(
      await controller.findStoredTranscript('c15', 'answer for c15'),
      contains('answer for c15'),
    );
    expect(await controller.findStoredTranscript('c15', 'hidden'), isNull);
    expect(controller.cachedMessagesFor('c15'), isEmpty);
    await history.delete('c9');
    const key = 'omni.desktop.history.v1.c9';
    backend.values[key] = jsonEncode(_messages('legacy'));
    expect(
      await controller.findStoredTranscript('c9', 'legacy'),
      contains('answer for legacy'),
    );
    expect(backend.values, contains(key));
    expect(await history.hasHistory('c9'), isFalse);
    await controller.ensureHistoryLoaded('c9');
    expect(controller.messagesFor('c9').first.text, 'answer for legacy');
    expect(backend.values, isNot(contains(key)));
  });

  test('single-row content avoids controller notifications but still saves the latest data', () async {
    await init();
    final session = runtime.seedSession('c0')..busy = true;
    runtime.configurationChanged();
    var changes = 0;
    controller.addListener(() => changes++);
    session.messages.add(
      ChatMessageModel.assistantMessage('start', id: 'answer'),
    );
    expect(changes, 1);
    for (var i = 0; i < 150; i++) {
      session.messages[0] = session.messages[0].copyWith(
        content: {'text': 'chunk $i'},
      );
    }
    expect(changes, 1);
    session.messages[0] = session.messages[0].copyWith(
      turnUsage: {'durationMs': 750},
    );
    expect(changes, 2);
    session.busy = false;
    runtime.configurationChanged();
    await controller.drainBackgroundWrites();
    expect((await store.loadMessages('c0')).single.text, 'chunk 149');
  });

  testWidgets(
    'search abandons an obsolete disk query and keeps only current results',
    (tester) async {
      final slow = Completer<String?>();
      final requests = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopQuickSearchDialog(
              conversations: [_record(1), _record(2)],
              projects: const [],
              busyIds: const {},
              storedTranscript: (id, query) async {
                requests.add('$id:$query');
                if (query == 'stale') return slow.future;
                return id == 'c1' ? 'new match' : null;
              },
            ),
          ),
        ),
      );
      final field = find.byKey(const ValueKey('quick-search-field'));
      await tester.enterText(field, 'stale');
      await tester.pump(const Duration(milliseconds: 200));
      expect(requests, ['c2:stale']);
      await tester.enterText(field, 'new');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();
      slow.complete('stale result');
      await tester.pump();
      expect(requests, ['c2:stale', 'c2:new', 'c1:new']);
      expect(
        find.byKey(const ValueKey('quick-search-item-c1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('quick-search-item-c2')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
