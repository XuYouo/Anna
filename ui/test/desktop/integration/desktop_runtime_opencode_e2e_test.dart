import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/models/chat_message_model.dart';

import 'opencode_isolated_environment.dart';
import 'opencode_mock_provider.dart';

/// Explicit opt-in: offline tests are skipped unless this is set to `1`.
const String _optInEnvironmentVariable = 'OMNI_DESKTOP_OPENCODE_E2E';

final bool _enabled = Platform.environment[_optInEnvironmentVariable] == '1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const assistCoreChannel = MethodChannel(
    'cn.com.omnimind.bot/AssistCoreEvent',
  );
  const voiceChannel = MethodChannel('cn.com.omnimind.bot/VoicePlayback');
  const agentEventsChannel = MethodChannel(
    'cn.com.omnimind.bot/AgentRuntimeEvents',
  );
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    // Each test is a fresh process-shaped runtime: never leak a previous
    // conversation's in-memory projection into the next cold-restore check.
    ChatConversationRuntimeCoordinator.instance.resetForTest();
    // The shared runtime coordinator initializes native channels lazily; the
    // desktop E2E does not use them, but they must answer cleanly in tests.
    messenger.setMockMethodCallHandler(assistCoreChannel, (call) async {
      switch (call.method) {
        case 'getConversations':
          return <Map<String, dynamic>>[];
        case 'getSceneModelBindings':
          return <Map<String, dynamic>>[];
        case 'getSceneVoiceConfig':
          return <String, dynamic>{'autoPlay': false};
        default:
          return 'SUCCESS';
      }
    });
    messenger.setMockMethodCallHandler(voiceChannel, (call) async => true);
    messenger.setMockMethodCallHandler(
      agentEventsChannel,
      (call) async => null,
    );
  });

  tearDown(() {
    ChatConversationRuntimeCoordinator.instance.resetForTest();
    messenger.setMockMethodCallHandler(assistCoreChannel, null);
    messenger.setMockMethodCallHandler(voiceChannel, null);
    messenger.setMockMethodCallHandler(agentEventsChannel, null);
  });

  test(
    'DesktopRuntime projects real opencode acp turns and resumes after close',
    () async {
      final executable = IsolatedOpenCodeEnvironment.defaultExecutable;
      expect(
        File(executable).existsSync(),
        isTrue,
        reason: 'This opt-in E2E needs the local "$executable" runtime.',
      );

      final provider = await MockOpenCodeProvider.start();
      final environment = await IsolatedOpenCodeEnvironment.create(
        providerBaseUri: provider.baseUri,
      );
      final runtime = DesktopRuntime();
      const conversationId = 'desktop-e2e-opencode';

      final debugLogs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) debugLogs.add(message);
      };
      addTearDown(() {
        debugPrint = originalDebugPrint;
      });

      addTearDown(() async {
        await runtime.disposeAll();
        await provider.close();
        await environment.dispose();
      });

      // 1. Real opencode acp initialize + session/new through the isolated
      // wrapper, with no model request yet.
      await runtime.open(
        conversationId: conversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
      );
      final opened = runtime.lookup(conversationId);
      expect(opened, isNotNull);
      expect(opened!.error, isNull);
      expect(opened.isReady, isTrue);
      final sessionId = opened.sessionId;
      expect(sessionId, isNotNull);
      expect(sessionId, isNotEmpty);
      final savedSessionId = sessionId!;
      expect(opened.messages, isEmpty);
      expect(provider.chatRequests, isEmpty);
      // ignore: avoid_print
      print(
        '[opencode-e2e] initialize + session/new ok; sessionId=$sessionId; '
        'models=${opened.models.map((choice) => choice.id).toList()}',
      );

      // 2. One logical send -> session/prompt -> loopback mock Provider ->
      // streamed agent_message_chunk -> official PromptResponse -> projected
      // DesktopSession.messages.
      const firstPrompt = 'hello mock provider';
      await runtime.send(conversationId, firstPrompt);
      final afterSend = runtime.lookup(conversationId);
      expect(afterSend, isNotNull);
      expect(afterSend!.error, isNull);
      expect(afterSend.busy, isFalse);
      expect(provider.chatRequests, hasLength(1));
      final firstProviderRequest = provider.chatRequests.single;
      expect(firstProviderRequest.path, '/v1/chat/completions');
      expect(firstProviderRequest.model, 'mock-model');
      expect(firstProviderRequest.lastUserText, contains(firstPrompt));

      final expectedFirstReply =
          '${MockOpenCodeProvider.replyPrefix} #1: $firstPrompt';
      final firstTurn = (prompt: firstPrompt, reply: expectedFirstReply);
      await _waitForMessages(
        runtime,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply),
      );
      final firstMessages = runtime
          .lookup(conversationId)!
          .messages
          .toList(growable: false);
      expect(
        firstMessages.any(
          (message) =>
              message.user == 1 && (message.text ?? '').contains(firstPrompt),
        ),
        isTrue,
        reason: 'The host-committed user prompt must stay in the projection.',
      );
      final assistantMessages = firstMessages
          .where((message) => message.text == expectedFirstReply)
          .toList(growable: false);
      expect(assistantMessages, hasLength(1));
      expect(assistantMessages.single.user, 2);
      _expectTurnShape(firstMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'initial one-turn send');
      final localUserMessageId = firstMessages
          .singleWhere(
            (message) =>
                message.user == 1 && (message.text ?? '').contains(firstPrompt),
          )
          .id;
      final localAssistantMessageId = assistantMessages.single.id;
      expect(localUserMessageId, isNot(startsWith('replay-')));
      expect(localAssistantMessageId, isNot(startsWith('replay-')));
      final localStore = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: '${environment.rootDir}/history',
      );
      const localOneTurnHistoryKey = 'desktop-e2e-local-one-turn';
      await localStore.saveMessages(localOneTurnHistoryKey, firstMessages);
      final savedOneTurnHistory = await localStore.loadMessages(
        localOneTurnHistoryKey,
      );
      expect(
        savedOneTurnHistory.map((message) => message.id).toList(),
        firstMessages.map((message) => message.id).toList(),
        reason: 'Local stored history must preserve committed message ids.',
      );
      expect(provider.handlerError, isNull);
      // ignore: avoid_print
      print(
        '[opencode-e2e] send projected ${firstMessages.length} messages; '
        'assistant="${assistantMessages.single.text}"',
      );

      // 3. close removes the live session (and kills the process).
      await runtime.close(conversationId);
      expect(runtime.lookup(conversationId), isNull);
      expect(runtime.sessions.containsKey(conversationId), isFalse);

      // 4. Hot reopen the same conversation with the persisted sessionId.
      // The host keeps its locally committed projection and must merge the
      // real ACP session/load replay into it without duplicating any message.
      // Strict identities prove this is local history, not fabricated replay.
      await runtime.open(
        conversationId: conversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: sessionId,
      );
      final resumed = runtime.lookup(conversationId);
      expect(resumed, isNotNull);
      expect(resumed!.error, isNull);
      expect(resumed.isReady, isTrue);
      expect(resumed.sessionId, sessionId);
      expect(provider.chatRequests, hasLength(1));
      // ignore: avoid_print
      print(
        '[opencode-e2e] close -> hot session/load ok; '
        'sessionId=${resumed.sessionId}; '
        'projected messages=${resumed.messages.length}',
      );
      await _waitForMessages(
        runtime,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply) &&
            messages.any(
              (message) =>
                  message.user == 1 &&
                  (message.text ?? '').contains(firstPrompt),
            ),
      );
      final replayedMessages = runtime
          .lookup(conversationId)!
          .messages
          .toList(growable: false);
      expect(
        replayedMessages
            .where((message) => message.text == expectedFirstReply)
            .length,
        1,
      );
      expect(
        replayedMessages.any(
          (message) =>
              message.user == 1 && (message.text ?? '').contains(firstPrompt),
        ),
        isTrue,
      );
      _expectTurnShape(replayedMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'hot recovery one turn');
      final hotUser = replayedMessages.singleWhere(
        (message) =>
            message.user == 1 && (message.text ?? '').contains(firstPrompt),
      );
      final hotAssistant = replayedMessages.singleWhere(
        (message) => message.text == expectedFirstReply,
      );
      expect(
        hotUser.id,
        localUserMessageId,
        reason:
            'Hot reopen must preserve the locally committed user message '
            'identity instead of appending a replay copy.',
      );
      expect(
        hotAssistant.id,
        localAssistantMessageId,
        reason:
            'Hot reopen must preserve the locally committed assistant '
            'message identity instead of appending a replay copy.',
      );
      expect(
        replayedMessages.every((message) => !message.id.startsWith('replay-')),
        isTrue,
        reason:
            'Hot recovery is local-history retention plus merge; replay-only '
            'identities here would mean duplicate history: '
            '${_describeMessages(replayedMessages)}',
      );
      _expectNoQuarantineLogs(debugLogs, context: 'hot recovery');
      // ignore: avoid_print
      print(
        '[opencode-e2e] hot reopen kept local history: '
        'users=${replayedMessages.where((m) => m.user == 1).length}, '
        'assistants=${replayedMessages.where((m) => m.user == 2).length}, '
        'ids=[$localUserMessageId, $localAssistantMessageId]',
      );

      // 5. Cold recovery in a BLANK local Conversation in the same isolated
      // environment. ACP v1 session/load has no wire turn id, so the protocol
      // replay cannot fabricate a turn; the durable local history is the
      // authoritative source for a cold projection. Load it through the real
      // DesktopLocalStore serialization and pass it as the initial seed while
      // opening the same saved sessionId. The live session/load must merge
      // without duplicating or quarantining any item.
      await runtime.close(conversationId);
      expect(runtime.lookup(conversationId), isNull);
      const coldConversationId = 'desktop-e2e-opencode-cold';
      expect(runtime.lookup(coldConversationId), isNull);
      final callsBeforeColdOneTurn = provider.chatRequests.length;
      await runtime.open(
        conversationId: coldConversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: savedSessionId,
        initialMessages: savedOneTurnHistory,
      );
      final coldOneTurnSession = runtime.lookup(coldConversationId);
      expect(coldOneTurnSession, isNotNull);
      expect(coldOneTurnSession!.error, isNull);
      expect(coldOneTurnSession.isReady, isTrue);
      expect(coldOneTurnSession.sessionId, savedSessionId);
      expect(
        coldOneTurnSession.hostConversationId,
        isNot(opened.hostConversationId),
        reason: 'Cold recovery must use a new local conversation projection.',
      );
      expect(provider.chatRequests.length, callsBeforeColdOneTurn);
      await _waitForMessages(
        runtime,
        coldConversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply) &&
            messages.any(
              (message) =>
                  message.user == 1 &&
                  (message.text ?? '').contains(firstPrompt),
            ),
      );
      final coldOneTurnMessages = runtime
          .lookup(coldConversationId)!
          .messages
          .toList(growable: false);
      _expectTurnShape(coldOneTurnMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'cold blank-conversation local-history recovery one turn');
      _expectLocalHistoryProvenance(
        coldOneTurnMessages,
        savedOneTurnHistory,
        context: 'cold one-turn local-history recovery',
      );
      _expectNoQuarantineLogs(
        debugLogs,
        context: 'cold one-turn local-history recovery',
      );
      // ignore: avoid_print
      print(
        '[opencode-e2e] runtime.open(initialMessages:) restored one turn on '
        'new conversation $coldConversationId (host '
        '${coldOneTurnSession.hostConversationId}): '
        '${coldOneTurnMessages.length} messages, '
        'users=${coldOneTurnMessages.where((m) => m.user == 1).length}, '
        'assistants=${coldOneTurnMessages.where((m) => m.user == 2).length}, '
        'provider prompt calls=${provider.chatRequests.length}',
      );
      await runtime.close(coldConversationId);
      expect(runtime.lookup(coldConversationId), isNull);

      // 6. Reopen the hot conversation and send a follow-up turn. All existing
      // follow-up assertions stay on the original conversation id.
      await runtime.open(
        conversationId: conversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: savedSessionId,
      );
      final beforeFollowUp = runtime.lookup(conversationId);
      expect(beforeFollowUp, isNotNull);
      expect(beforeFollowUp!.error, isNull);
      expect(beforeFollowUp.isReady, isTrue);
      _expectTurnShape(
        beforeFollowUp.messages.toList(growable: false),
        <({String prompt, String reply})>[firstTurn],
        context: 'hot reopen before follow-up',
      );
      const followUpPrompt = 'follow up after resume';
      await runtime.send(conversationId, followUpPrompt);
      expect(provider.chatRequests, hasLength(2));
      final secondProviderRequest = provider.chatRequests.last;
      expect(secondProviderRequest.lastUserText, contains(followUpPrompt));
      final sentHistory = secondProviderRequest.userTexts.join('\n');
      expect(sentHistory, contains(firstPrompt));
      expect(sentHistory, contains(followUpPrompt));

      final expectedSecondReply =
          '${MockOpenCodeProvider.replyPrefix} #2: $followUpPrompt';
      final secondTurn = (prompt: followUpPrompt, reply: expectedSecondReply);
      await _waitForMessages(
        runtime,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedSecondReply),
      );
      final finalSession = runtime.lookup(conversationId)!;
      expect(finalSession.error, isNull);
      expect(
        finalSession.messages
            .where((message) => message.text == expectedSecondReply)
            .length,
        1,
      );
      final twoTurnMessages = finalSession.messages.toList(growable: false);
      _expectTurnShape(twoTurnMessages, <({String prompt, String reply})>[
        firstTurn,
        secondTurn,
      ], context: 'follow-up after hot recovery');
      expect(
        twoTurnMessages.every((message) => !message.id.startsWith('replay-')),
        isTrue,
        reason:
            'Follow-up must keep the hot conversation local identities and '
            'must not duplicate history: ${_describeMessages(twoTurnMessages)}',
      );
      expect(provider.handlerError, isNull);
      // ignore: avoid_print
      print(
        '[opencode-e2e] resumed follow-up projected '
        '"$expectedSecondReply"; provider prompt calls='
        '${provider.chatRequests.length}, title calls='
        '${provider.titleRequests.length}',
      );

      // 7. Hot recovery of the completed two-turn conversation must keep both
      // local pairs exactly once (no replay duplicates, no fabricated ids).
      await runtime.close(conversationId);
      expect(runtime.lookup(conversationId), isNull);
      await runtime.open(
        conversationId: conversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: savedSessionId,
      );
      final hotTwoTurnSession = runtime.lookup(conversationId);
      expect(hotTwoTurnSession, isNotNull);
      expect(hotTwoTurnSession!.error, isNull);
      expect(hotTwoTurnSession.isReady, isTrue);
      expect(hotTwoTurnSession.sessionId, savedSessionId);
      expect(provider.chatRequests, hasLength(2));
      await _waitForMessages(
        runtime,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply) &&
            messages.any((message) => message.text == expectedSecondReply),
      );
      final hotTwoTurnMessages = runtime
          .lookup(conversationId)!
          .messages
          .toList(growable: false);
      _expectTurnShape(hotTwoTurnMessages, <({String prompt, String reply})>[
        firstTurn,
        secondTurn,
      ], context: 'hot recovery two turns');
      _expectLocalHistoryProvenance(
        hotTwoTurnMessages,
        twoTurnMessages,
        context: 'hot two-turn recovery',
      );
      _expectNoQuarantineLogs(debugLogs, context: 'hot two-turn recovery');
      // ignore: avoid_print
      print(
        '[opencode-e2e] hot reopen kept two-turn local history: '
        'users=${hotTwoTurnMessages.where((m) => m.user == 1).length}, '
        'assistants=${hotTwoTurnMessages.where((m) => m.user == 2).length}, '
        'provider prompt calls=${provider.chatRequests.length}',
      );
      await runtime.close(conversationId);
      expect(runtime.lookup(conversationId), isNull);

      // 8. Cold recovery of the completed two-turn session into another blank
      // Conversation from serialized local history: exactly two (user,
      // assistant) pairs, one copy each, no protocol replay duplication.
      const localTwoTurnHistoryKey = 'desktop-e2e-local-two-turn';
      await localStore.saveMessages(localTwoTurnHistoryKey, twoTurnMessages);
      final savedTwoTurnHistory = await localStore.loadMessages(
        localTwoTurnHistoryKey,
      );
      expect(
        savedTwoTurnHistory.map((message) => message.id).toList(),
        twoTurnMessages.map((message) => message.id).toList(),
        reason: 'Local stored history must preserve all two-turn message ids.',
      );
      await runtime.close(conversationId);
      expect(runtime.lookup(conversationId), isNull);
      const coldTwoTurnConversationId =
          'desktop-e2e-opencode-cold-after-followup';
      expect(runtime.lookup(coldTwoTurnConversationId), isNull);
      final callsBeforeColdTwoTurns = provider.chatRequests.length;
      await runtime.open(
        conversationId: coldTwoTurnConversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: savedSessionId,
        initialMessages: savedTwoTurnHistory,
      );
      final coldTwoTurnSession = runtime.lookup(coldTwoTurnConversationId);
      expect(coldTwoTurnSession, isNotNull);
      expect(coldTwoTurnSession!.error, isNull);
      expect(coldTwoTurnSession.isReady, isTrue);
      expect(coldTwoTurnSession.sessionId, savedSessionId);
      expect(
        coldTwoTurnSession.hostConversationId,
        isNot(opened.hostConversationId),
        reason: 'Cold recovery must use a new local conversation projection.',
      );
      expect(provider.chatRequests.length, callsBeforeColdTwoTurns);
      await _waitForMessages(
        runtime,
        coldTwoTurnConversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply) &&
            messages.any((message) => message.text == expectedSecondReply) &&
            messages.any(
              (message) =>
                  message.user == 1 &&
                  (message.text ?? '').contains(firstPrompt),
            ) &&
            messages.any(
              (message) =>
                  message.user == 1 &&
                  (message.text ?? '').contains(followUpPrompt),
            ),
      );
      final coldTwoTurnMessages = runtime
          .lookup(coldTwoTurnConversationId)!
          .messages
          .toList(growable: false);
      _expectTurnShape(coldTwoTurnMessages, <({String prompt, String reply})>[
        firstTurn,
        secondTurn,
      ], context: 'cold blank-conversation recovery two turns');
      _expectLocalHistoryProvenance(
        coldTwoTurnMessages,
        savedTwoTurnHistory,
        context: 'cold two-turn local-history recovery',
      );
      _expectNoQuarantineLogs(
        debugLogs,
        context: 'cold two-turn local-history recovery',
      );
      expect(provider.handlerError, isNull);
      // ignore: avoid_print
      print(
        '[opencode-e2e] runtime.open(initialMessages:) restored two turns on '
        'new conversation $coldTwoTurnConversationId (host '
        '${coldTwoTurnSession.hostConversationId}): '
        'users=${coldTwoTurnMessages.where((m) => m.user == 1).length}, '
        'assistants=${coldTwoTurnMessages.where((m) => m.user == 2).length}, '
        'provider prompt calls=${provider.chatRequests.length}',
      );
      await runtime.close(coldTwoTurnConversationId);
      expect(runtime.lookup(coldTwoTurnConversationId), isNull);

      // 9. AGENTS contract: ACP v1 session/load has no wire turnId, so a truly
      // blank history must not fabricate a replay turn or match history by
      // text. The session loads, but the projection stays empty.
      const blankConversationId = 'desktop-e2e-opencode-blank-no-history';
      expect(runtime.lookup(blankConversationId), isNull);
      final callsBeforeBlankHistory = provider.chatRequests.length;
      await runtime.open(
        conversationId: blankConversationId,
        cwd: environment.cwd,
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        sessionId: savedSessionId,
      );
      final blankHistorySession = runtime.lookup(blankConversationId);
      expect(blankHistorySession, isNotNull);
      expect(blankHistorySession!.error, isNull);
      expect(blankHistorySession.isReady, isTrue);
      expect(blankHistorySession.sessionId, savedSessionId);
      expect(provider.chatRequests.length, callsBeforeBlankHistory);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        blankHistorySession.messages,
        isEmpty,
        reason:
            'ACP v1 session/load has no wire turnId; blank history must not '
            'fabricate a replay turn or attribute messages by text matching.',
      );
      _expectNoQuarantineLogs(debugLogs, context: 'blank history');
      // ignore: avoid_print
      print(
        '[opencode-e2e] blank history kept empty (no fabricated replay turn): '
        'messages=${blankHistorySession.messages.length}, '
        'sessionId=${blankHistorySession.sessionId}',
      );
      await runtime.close(blankConversationId);
      expect(runtime.lookup(blankConversationId), isNull);
    },
    skip: _enabled
        ? false
        : 'Offline OpenCode E2E is opt-in. Run with '
              '$_optInEnvironmentVariable=1 and the local opencode acp.',
  );

  test('OpenCode 使用当前 ACP 会话声明的原生压缩能力', () async {
    final provider = await MockOpenCodeProvider.start();
    final environment = await IsolatedOpenCodeEnvironment.create(
      providerBaseUri: provider.baseUri,
    );
    final runtime = DesktopRuntime();
    addTearDown(() async {
      await runtime.disposeAll();
      await provider.close();
      await environment.dispose();
    });
    const id = 'opencode-compact';
    await runtime.open(
      conversationId: id,
      cwd: environment.cwd,
      executable: environment.wrapperPath,
      args: const ['acp'],
    );
    final session = runtime.lookup(id)!;
    final native = session.sessionId;
    await runtime.send(id, 'keep this requirement');
    expect(session.error, isNull);
    await session.waitForCommands();
    final advertised = DesktopHandoff.supportsCommand(
      session.commands,
      'compact',
    );
    debugPrint('[opencode-e2e] /compact advertised=$advertised');
    if (advertised) {
      await runtime.send(id, '/compact');
      expect(session.error, isNull);
      expect(session.lastStopReason, 'end_turn');
      expect(session.lastCompaction?.cardData?['status'], 'success');
      expect(provider.chatRequests, hasLength(2));
      expect(provider.chatRequests.last.lastUserText, isNot('/compact'));
      await runtime.send(id, 'continue after checkpoint');
      expect(session.error, isNull);
      expect(
        provider.chatRequests.last.lastUserText,
        contains('continue after checkpoint'),
      );
      expect(provider.chatRequests.last.userTexts, isNot(contains('/compact')));
    } else {
      await expectLater(runtime.send(id, '/compact'), throwsStateError);
      expect(provider.chatRequests, hasLength(1));
      expect(session.messages.where((m) => m.user == 1), hasLength(1));
      expect(session.lastCompaction, isNull);
    }
    expect(session.sessionId, native);
    expect(
      session.messages.where((m) => m.text == 'keep this requirement'),
      hasLength(1),
    );
    expect(provider.handlerError, isNull);
  }, skip: !_enabled);

  test('OpenCode 原生助手跨越父轮完成，独立显示子会话的回复和状态', () async {
    final provider = await MockOpenCodeProvider.start();
    final environment = await IsolatedOpenCodeEnvironment.create(
      providerBaseUri: provider.baseUri,
    );
    final runtime = DesktopRuntime();
    addTearDown(() async {
      await runtime.disposeAll();
      await provider.close();
      await environment.dispose();
    });
    var requested = false;
    provider.toolRequest = (request) {
      if (requested) return null;
      requested = true;
      return (
        name: 'subagent',
        input: {
          'agent': 'explore',
          'description': 'Read a note',
          'prompt': 'Native worker only',
        },
      );
    };
    const id = 'opencode-parent';
    await runtime.open(
      conversationId: id,
      cwd: environment.cwd,
      executable: environment.wrapperPath,
      args: const ['acp'],
    );
    final session = runtime.lookup(id)!;
    expect(session.isReady, isTrue, reason: session.error);
    await runtime.send(id, 'Native parent only');
    await _waitForMessages(
      runtime,
      id,
      (_) => session.subagents.values.any((s) => s.state == 'idle'),
    );
    final child = session.subagents.values.single;
    expect(child.title, 'Read a note');
    expect(child.parentSessionId, session.sessionId);
    expect(child.stopReason, 'end_turn');
    expect(child.canCancel, isFalse);
    expect(child.parentTurns, hasLength(1));
    expect(
      child.transcript.messages
          .where((m) => m.user == 2)
          .map((m) => m.text)
          .join(),
      contains('Native worker only'),
    );
    expect(session.messages.where((m) => m.user == 1), hasLength(1));
    expect(session.lastStopReason, 'end_turn');
    expect(session.busy, isFalse);
    expect(runtime.sessions.keys, [id]);
    expect(provider.handlerError, isNull);
  }, skip: !_enabled);

  test(
    'DesktopWorkbenchController cold-restores saved conversation and messages',
    () async {
      final executable = IsolatedOpenCodeEnvironment.defaultExecutable;
      expect(
        File(executable).existsSync(),
        isTrue,
        reason: 'This opt-in E2E needs the local "$executable" runtime.',
      );

      final provider = await MockOpenCodeProvider.start();
      final environment = await IsolatedOpenCodeEnvironment.create(
        providerBaseUri: provider.baseUri,
      );
      final databaseDir = '${environment.rootDir}/store';
      final store = DesktopLocalStore(FileDesktopKeyValueBackend(databaseDir));
      final runtime1 = DesktopRuntime();
      final extraRuntimes = <DesktopRuntime>[];
      DesktopWorkbenchController? controller1;
      DesktopWorkbenchController? controller2;

      final debugLogs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) debugLogs.add(message);
      };
      addTearDown(() async {
        controller2?.dispose();
        controller1?.dispose();
        await controller2?.drainBackgroundWrites();
        await controller1?.drainBackgroundWrites();
        debugPrint = originalDebugPrint;
        await runtime1.disposeAll();
        for (final runtime in extraRuntimes) {
          await runtime.disposeAll();
        }
        ChatConversationRuntimeCoordinator.instance.resetForTest();
        await provider.close();
        await environment.dispose();
      });

      // First launch: real controller creates and persists a user conversation
      // plus its messages and ACP session id.
      final firstController = DesktopWorkbenchController(
        store: store,
        runtime: runtime1,
        phoneBridge: null,
      );
      controller1 = firstController;
      await firstController.init(restoreSelectedSession: false);
      final preset = AgentCliPreset(
        id: 'opencode-e2e',
        name: 'OpenCode E2E',
        executable: environment.wrapperPath,
        args: const <String>['acp'],
        builtIn: false,
      );
      final conversationId = await firstController.createConversation(
        cwd: environment.cwd,
        preset: preset,
        title: 'E2E cold recovery',
      );
      expect(conversationId, isNotNull);
      const firstPrompt = 'hello mock provider';
      final sent = await firstController.sendMessage(
        conversationId!,
        firstPrompt,
      );
      expect(sent, isTrue);
      final expectedFirstReply =
          '${MockOpenCodeProvider.replyPrefix} #1: $firstPrompt';
      final firstTurn = (prompt: firstPrompt, reply: expectedFirstReply);
      await _waitForMessages(
        runtime1,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply),
      );
      final liveMessages = firstController.messagesFor(conversationId);
      _expectTurnShape(liveMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'controller live first send');
      final liveMessageIds = liveMessages
          .map((message) => message.id)
          .toList(growable: false);
      final savedSessionId = firstController
          .recordById(conversationId)!
          .sessionId;
      expect(savedSessionId, isNotNull);
      expect(savedSessionId, isNotEmpty);
      expect(provider.chatRequests, hasLength(1));

      await firstController.flushAll();
      await firstController.drainBackgroundWrites();
      final persistedRecord = store.loadConversations().singleWhere(
        (record) => record.id == conversationId,
      );
      expect(persistedRecord.sessionId, savedSessionId);
      expect(persistedRecord.cwd, environment.cwd);
      expect(persistedRecord.executable, environment.wrapperPath);
      expect(persistedRecord.args, const <String>['acp']);
      final persistedMessages = await store.loadMessages(conversationId);
      _expectTurnShape(persistedMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'controller persisted history');
      _expectLocalHistoryProvenance(
        persistedMessages,
        liveMessages,
        context: 'controller persisted history',
      );
      // ignore: avoid_print
      print(
        '[opencode-e2e] controller persisted conversation + messages: '
        'sessionId=$savedSessionId, messages=${persistedMessages.length}',
      );

      // Quit: close the live session, flush, and discard the in-memory
      // projection so the restart truly starts from saved local history.
      await firstController.closeSession(conversationId);
      firstController.dispose();
      await firstController.drainBackgroundWrites();
      controller1 = null;
      await runtime1.disposeAll();
      ChatConversationRuntimeCoordinator.instance.resetForTest();

      // Fresh process-shaped launch over the same storage backend.
      final runtime2 = DesktopRuntime();
      extraRuntimes.add(runtime2);
      final secondController = DesktopWorkbenchController(
        store: DesktopLocalStore(FileDesktopKeyValueBackend(databaseDir)),
        runtime: runtime2,
        phoneBridge: null,
      );
      controller2 = secondController;
      await secondController.init(restoreSelectedSession: false);
      expect(
        secondController.recordById(conversationId)!.sessionId,
        savedSessionId,
      );
      final cachedBeforeOpen = secondController.cachedMessagesFor(
        conversationId,
      );
      _expectTurnShape(cachedBeforeOpen, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'controller cached history after restart');
      _expectLocalHistoryProvenance(
        cachedBeforeOpen,
        persistedMessages,
        context: 'controller cached history after restart',
      );

      final restoredSession = await secondController.ensureSessionOpen(
        conversationId,
      );
      expect(restoredSession, isNotNull);
      expect(restoredSession!.error, isNull);
      expect(restoredSession.isReady, isTrue);
      expect(restoredSession.sessionId, savedSessionId);
      expect(provider.chatRequests, hasLength(1));
      await _waitForMessages(
        runtime2,
        conversationId,
        (messages) =>
            messages.any((message) => message.text == expectedFirstReply),
      );
      final restoredMessages = secondController.messagesFor(conversationId);
      _expectTurnShape(restoredMessages, <({String prompt, String reply})>[
        firstTurn,
      ], context: 'controller cold recovery');
      _expectLocalHistoryProvenance(
        restoredMessages,
        persistedMessages,
        context: 'controller cold recovery',
      );
      expect(
        runtime2.lookup(conversationId)!.messages.map((m) => m.id).toList(),
        liveMessageIds,
      );
      expect(
        secondController.recordById(conversationId)!.sessionId,
        savedSessionId,
      );
      _expectNoQuarantineLogs(debugLogs, context: 'controller cold recovery');
      expect(provider.handlerError, isNull);
      // ignore: avoid_print
      print(
        '[opencode-e2e] controller cold recovery restored saved conversation '
        'and messages: users='
        '${restoredMessages.where((m) => m.user == 1).length}, '
        'assistants=${restoredMessages.where((m) => m.user == 2).length}, '
        'provider prompt calls=${provider.chatRequests.length}',
      );
      await secondController.closeSession(conversationId);
      secondController.dispose();
      controller2 = null;
    },
    skip: _enabled
        ? false
        : 'Offline OpenCode E2E is opt-in. Run with '
              '$_optInEnvironmentVariable=1 and the local opencode acp.',
  );
}

/// Polls the live projection briefly because ACP notifications and the prompt
/// response arrive on the same stdio connection in sequence.
Future<void> _waitForMessages(
  DesktopRuntime runtime,
  String conversationId,
  bool Function(List<ChatMessageModel> messages) predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final session = runtime.lookup(conversationId);
    if (session != null) {
      final messages = session.messages.toList(growable: false);
      if (predicate(messages)) return;
      if (session.error != null) {
        fail('Desktop session failed: ${session.error}');
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  final session = runtime.lookup(conversationId);
  final texts = session?.messages
      .map((message) => '${message.user}: ${message.text}')
      .toList(growable: false);
  fail('Timed out waiting for projected ACP messages. Current: $texts');
}

/// Requires an exact turn count: one user copy and one assistant copy per
/// logical prompt, with no duplicated, merged-away, or extra messages.
void _expectTurnShape(
  List<ChatMessageModel> messages,
  List<({String prompt, String reply})> turns, {
  required String context,
}) {
  expect(
    messages,
    hasLength(turns.length * 2),
    reason:
        '$context: expected exactly ${turns.length * 2} messages '
        '(${turns.length} user + ${turns.length} assistant), got '
        '${messages.length}: ${_describeMessages(messages)}',
  );
  expect(
    messages.where((message) => message.user == 1).length,
    turns.length,
    reason:
        '$context: expected exactly ${turns.length} user message(s), got '
        '${_describeMessages(messages)}',
  );
  expect(
    messages.where((message) => message.user == 2).length,
    turns.length,
    reason:
        '$context: expected exactly ${turns.length} assistant message(s), got '
        '${_describeMessages(messages)}',
  );
  for (final turn in turns) {
    final userMatches = messages
        .where(
          (message) => message.user == 1 && (message.text ?? '') == turn.prompt,
        )
        .toList(growable: false);
    expect(
      userMatches,
      hasLength(1),
      reason:
          '$context: expected exactly one user message for '
          '"${turn.prompt}", got ${_describeMessages(messages)}',
    );
    final assistantMatches = messages
        .where(
          (message) => message.user == 2 && (message.text ?? '') == turn.reply,
        )
        .toList(growable: false);
    expect(
      assistantMatches,
      hasLength(1),
      reason:
          '$context: expected exactly one assistant message for '
          '"${turn.reply}", got ${_describeMessages(messages)}',
    );
  }
}

/// Cold recovery must keep the durable local-history identities it was seeded
/// with: protocol session/load has no wire turn id, so local saved history is
/// the authoritative source and replay must neither invent nor duplicate it.
void _expectLocalHistoryProvenance(
  List<ChatMessageModel> messages,
  List<ChatMessageModel> savedLocalHistory, {
  required String context,
}) {
  expect(
    messages.map((message) => message.id).toList(),
    savedLocalHistory.map((message) => message.id).toList(),
    reason:
        '$context: recovered ids must match the locally stored history ids; '
        'got ${_describeMessages(messages)}',
  );
  expect(
    messages.every((message) => !message.id.startsWith('replay-')),
    isTrue,
    reason:
        '$context: recovered history must not fabricate replay identities: '
        '${_describeMessages(messages)}',
  );
}

void _expectNoQuarantineLogs(List<String> logs, {required String context}) {
  final offending = logs
      .where(
        (log) =>
            log.contains('turn_id_missing') ||
            log.contains('quarantined session/update'),
      )
      .toList(growable: false);
  expect(
    offending,
    isEmpty,
    reason:
        '$context: replay must not quarantine turn-scoped ACP updates: '
        '${offending.join(' | ')}',
  );
}

String _describeMessages(List<ChatMessageModel> messages) {
  return messages
      .map(
        (message) =>
            '{id:${message.id}, user:${message.user}, text:${message.text}}',
      )
      .join(', ');
}
