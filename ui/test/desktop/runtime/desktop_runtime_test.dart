import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/voice_playback_coordinator.dart';

const _fixtureScriptName = 'fake_acp_agent.dart';

String _fixturePath() {
  // `flutter test` runs with the package root as CWD.
  return File('test/desktop/runtime/$_fixtureScriptName').absolute.path;
}

/// Resolves a real `dart` VM able to run the fixture script.
///
/// Under `flutter test` [Platform.resolvedExecutable] is the engine's
/// `flutter_tester`, not a script-capable dart VM, so the flutter cache's
/// `bin/cache/dart-sdk/bin/dart` is located by walking up from it.
String _testDartExecutable() {
  final override = Platform.environment['DESKTOP_TEST_DART_BIN']?.trim();
  if (override != null && override.isNotEmpty) return override;
  final resolved = Platform.resolvedExecutable;
  if (resolved.endsWith('/dart') && File(resolved).existsSync()) {
    return resolved;
  }
  var directory = File(resolved).parent;
  for (var depth = 0; depth < 8; depth++) {
    final candidate = '${directory.path}/bin/cache/dart-sdk/bin/dart';
    if (File(candidate).existsSync()) return candidate;
    final parent = directory.parent;
    if (parent.path == directory.path) break;
    directory = parent;
  }
  final fromPath = resolveDesktopAgentExecutable('dart');
  if (fromPath != null) return fromPath;
  fail('No dart VM found to run the fake ACP agent fixture.');
}

Future<void> _pumpUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 15),
  String? message,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail(message ?? 'Condition not met within ${timeout.inMilliseconds}ms');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

String _assistantText(DesktopSession session) {
  return session.messages
      .where((message) => message.user == 2)
      .map((message) => message.text ?? '')
      .join('\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final coordinator = ChatConversationRuntimeCoordinator.instance;
  late DesktopRuntime runtime;
  late Directory workspace;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/AssistCoreEvent'),
          (call) async {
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
          },
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/VoicePlayback'),
          (call) async => true,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/AgentRuntimeEvents'),
          (call) async => null,
        );
    coordinator.ensureInitialized();
    await Future<void>.delayed(Duration.zero);
    runtime = DesktopRuntime();
    workspace = await Directory.systemTemp.createTemp(
      'omnibot_desktop_runtime_test_',
    );
  });

  tearDown(() async {
    await runtime.disposeAll();
    coordinator.resetForTest();
    await VoicePlaybackCoordinator.instance.debugResetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/AssistCoreEvent'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/VoicePlayback'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('cn.com.omnimind.bot/AgentRuntimeEvents'),
          null,
        );
    try {
      await workspace.delete(recursive: true);
    } on FileSystemException {
      // A killed fixture child may still hold the directory briefly.
    }
  });

  Future<DesktopSession> openSession(
    String conversationId,
    String script, {
    String? sessionId,
  }) async {
    await runtime.open(
      conversationId: conversationId,
      cwd: workspace.path,
      executable: _testDartExecutable(),
      args: [_fixturePath(), script],
      sessionId: sessionId,
    );
    return runtime.lookup(conversationId)!;
  }

  test('从 ACP 目录安装的官方适配器与内置版本共用账号和能力识别', () {
    const prefix = '/tmp/Agent Library/node_modules/@agentclientprotocol';
    const codex = AgentCliPreset(
      id: 'registry-codex-acp',
      name: 'Codex',
      executable: '$prefix/codex-acp/dist/index.js',
      configHome: '/tmp/agent home',
    );
    expect(isCodexAdapter(codex.executable), isTrue);
    expect(codex.brandId, 'codex');
    expect(codex.launchEnvironment, {'CODEX_HOME': codex.configHome});
    final claude = codex.copyWith(
      executable: '$prefix/claude-agent-acp/dist/index.js',
      configHome: '/tmp/second home',
    );
    expect(claude.brandId, 'claude-code');
    expect(claude.launchEnvironment, {'CLAUDE_CONFIG_DIR': claude.configHome});
    expect(isCodexAdapter(claude.executable), isFalse);
    final other = codex.copyWith(executable: '/tmp/codex-acp/dist/index.js');
    expect(isCodexAdapter(other.executable), isFalse);
    expect(other.homeVariable, isNull);
    expect(other.launchEnvironment, isEmpty);
  });

  test('关闭 ACP 时允许启动器在 stdin 结束后收尾子进程', () async {
    final stopped = File('${workspace.path}/child-stopped');
    final connection = await DesktopAcpConnection.start(
      executable: '/usr/bin/env',
      args: [
        '/bin/sh',
        '-c',
        'cat >/dev/null && printf closed >child-stopped',
        'codex-acp',
      ],
      cwd: workspace.path,
    );
    await connection.terminate();
    expect(await connection.process.exitCode, 0);
    expect(await stopped.readAsString(), 'closed');
  });

  test('ACP 压缩工具沿用同一会话和调用，完成后继续本轮回复', () async {
    final session = await openSession('rt-compact', 'compact');
    final states = <(String, String, bool)>{};
    session.messages.addListener(() {
      for (final message in session.messages) {
        final card = message.cardData;
        if (card?['toolCallId'] == 'compact-1') {
          states.add((
            card!['toolType'].toString(),
            card['status'].toString(),
            session.busy,
          ));
        }
      }
    });
    await runtime.send('rt-compact', 'continue');
    expect(states, containsAllInOrder([
      ('compaction', 'running', true),
      ('compaction', 'success', true),
    ]));
    final call = session.messages.singleWhere(
      (m) => m.cardData?['toolCallId'] == 'compact-1',
    );
    expect(call.cardData?['sessionId'], session.sessionId);
    expect(call.cardData?['status'], 'success');
    expect(_assistantText(session), contains('continued'));
    expect(session.lastStopReason, 'end_turn');
  });

  test(
    'open + send stream into the shared runtime before the terminal',
    () async {
      final session = await openSession('rt-stream', 'echo');
      expect(session.isReady, isTrue);
      expect(session.busy, isFalse);
      expect(session.sessionId, startsWith('fake-session'));
      expect(session.currentModeId, 'code');
      expect(
        session.models.map((choice) => choice.id),
        containsAll(['fake-model-a', 'fake-model-b']),
      );
      expect(session.modes.map((choice) => choice.id), contains('architect'));
      expect(session.configOptions, isNotEmpty);

      // The message list is the coordinator's shared projection, not a copy.
      final sharedRuntime = coordinator.runtimeFor(
        conversationId: session.hostConversationId,
        mode: kChatRuntimeModeAgent,
      );
      expect(sharedRuntime, isNotNull);
      expect(identical(session.messages, sharedRuntime!.messages), isTrue);

      final busyTimeline = <bool>[];
      runtime.addListener(() {
        final current = runtime.lookup('rt-stream');
        if (current != null) busyTimeline.add(current.busy);
      });

      final sendFuture = runtime.send('rt-stream', 'stream it');
      // Real-time projection: text is visible while the turn is still active,
      // strictly before the official PromptResponse terminal.
      await _pumpUntil(
        () => _assistantText(session).contains('Echo: stream it'),
        message: 'first chunk was not rendered while the turn was active',
      );
      expect(session.busy, isTrue);
      await sendFuture;

      expect(session.busy, isFalse);
      expect(session.error, isNull);
      expect(_assistantText(session), contains('(done)'));
      expect(_assistantText(session), isNot(contains('LATE')));
      expect(busyTimeline.first, isTrue);
      expect(busyTimeline.last, isFalse);
      // Both chunks merged into one streamed message by the shared reducer.
      final streamedMessages = session.messages
          .where((message) => message.user == 2)
          .where((message) => (message.text ?? '').contains('Echo: stream it'))
          .length;
      expect(streamedMessages, 1);
      // The host committed the user message before the official turn.
      expect(
        session.messages.any(
          (message) => message.user == 1 && (message.text ?? '') == 'stream it',
        ),
        isTrue,
      );
    },
  );

  test('desktop prompt counters and reply duration share the reserved turn', () async {
    final session = await openSession('rt-usage', 'usage');
    await runtime.send('rt-usage', 'question', promptId: 'desktop-sample');
    final user = session.messages.singleWhere((m) => m.user == 1);
    final reply = session.messages.singleWhere((m) => m.user == 2 && m.type == 1);
    expect(user.id, 'desktop-sample-user');
    expect(user.turnUsage, {'inputTokens': 73, 'outputTokens': 15});
    expect(reply.runId, 'desktop-sample-ai');
    expect(reply.turnUsage?['durationMs'], isNonNegative);
  });

  test('prompt suggestion is scoped to a completed turn and disappears on the next send', () async {
    final session = await openSession('hint', 'suggest');
    await runtime.send('hint', 'one');
    await _pumpUntil(
      () => session.promptSuggestion != null,
      message: 'suggestion missing',
    );
    expect(session.promptSuggestion, 'Next: one');
    expect(session.sessionTitle, '首轮标题');
    expect(_assistantText(session), isNot(contains('Next:')));
    session.dismissPromptSuggestion();
    expect(session.promptSuggestion, isNull);
    await runtime.send('hint', 'two');
    await _pumpUntil(() => session.promptSuggestion == 'Next: two');
    await runtime.send('hint', 'foreign');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(session.promptSuggestion, isNull);
    expect(session.sessionTitle, '首轮标题');
    await runtime.send('hint', 'cancel');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(session.promptSuggestion, isNull);
  });

  AgentCliPreset fixturePreset(String script) => AgentCliPreset(
    id: 'test-$script',
    name: 'Test $script',
    executable: _testDartExecutable(),
    args: [_fixturePath(), script],
  );

  test('未登录或缺少启动器时给出可操作的错误，不透传智能体原始错误', () async {
    final account = await openSession('needs-login', 'account');
    expect(account.isReady, isFalse);
    expect(account.authStatus.state, 'unauthenticated');
    expect(account.error, contains('模型提供商'));
    expect(account.error, isNot(contains('login required')));
    await runtime.open(
      conversationId: 'missing-executable',
      cwd: workspace.path,
      executable: 'omnibot-missing-local-agent-test',
      args: const [],
    );
    expect(runtime.lookup('missing-executable')?.error, contains('未找到'));

    final link = await Link('${workspace.path}/codex-acp')
        .create(_testDartExecutable());
    await runtime.open(
      conversationId: 'missing-profile',
      cwd: workspace.path,
      executable: link.path,
      args: [_fixturePath(), 'echo'],
      environment: {'CODEX_HOME': '${workspace.path}/removed-private-folder'},
    );
    final missing = runtime.lookup('missing-profile')!;
    expect(missing.isReady, isFalse);
    expect(missing.error, contains('配置目录不存在'));
    expect(missing.error, isNot(contains('removed-private-folder')));
  });

  test('ACP key login and logout, redacted error, account update and unauthenticated catalog', () async {
    final preset = fixturePreset('account');
    final account = await DesktopAgentLogin.discover(
      preset,
      directory: workspace.path,
    );
    try {
      expect(account.status.state, 'unauthenticated');
      expect(account.supportsLogout, isTrue);
      expect(account.acceptsKey('api-key'), isTrue);
      Future<bool> login(String key) => account.authenticate(
        'api-key',
        apiKey: key,
        authorize: (_, _) async => false,
        terminal: (_, _) async => false,
      );
      await expectLater(
        login('not-a-real-secret'),
        throwsA(
          isA<StateError>().having(
            (e) => e.toString(),
            'safe',
            isNot(contains('not-a-real-secret')),
          ),
        ),
      );
      expect(await login('test-key'), isTrue);
      await _pumpUntil(() => account.status.state == 'authenticated');
      expect(account.status.email, 'fake@example.test');
      expect(
        jsonEncode(account.status.toJson()),
        isNot(contains('never-store')),
      );
      await account.logout();
      await _pumpUntil(() => account.status.state == 'unauthenticated');
      expect(account.status.email, isEmpty);
    } finally {
      await account.close();
    }
  });

  test('cache first, delayed account status, custom id, grouped model, speed and effort are effective on first send', () async {
    final preset = fixturePreset('catalog');
    final signedOut = fixturePreset('account');
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    await store.saveCustomPresets([preset, signedOut]);
    DesktopWorkbenchController controller() => DesktopWorkbenchController(
      store: store,
      scratchDirectory: workspace.path,
      scheduleTimers: false,
      resolveExecutable: (command) =>
          command == preset.executable ? command : null,
    );
    final first = controller();
    await first.init(restoreSelectedSession: false);
    await first.refreshAllAgents();
    expect(first.agentFailure(preset.id), isNull);
    final info = first.catalogFor(preset.id)!;
    expect(info.auth.state, 'authenticated');
    expect(info.auth.label, 'Test plan');
    expect(info.version, '1.0.2');
    expect(info.models.map((e) => e.id), ['fake-model-a', 'fake-model-b']);
    expect(info.models.first.effort!.values, contains('persistent'));
    expect(info.models.last.effort!.values, isNot(contains('persistent')));
    expect(info.models.last.speed, isNull);
    expect(first.catalogFor(signedOut.id)!.models.single.id, 'known');
    expect(first.catalogFor(signedOut.id)!.ready, isFalse);
    expect(first.conversations, isEmpty);
    expect(first.runtime.sessions, isEmpty);
    first.saveModelPreferences(
      preset.id,
      const DesktopModelPreferences(
        hidden: {'fake-model-b'},
        custom: {'test-custom'},
        favorites: {'fake-model-a'},
      ),
    );
    await first.selectModelForChat(preset, info.models.first.id);
    await first.setModelOption(
      preset,
      info.models.first,
      info.models.first.effort!,
      'persistent',
    );
    await first.setModelOption(
      preset,
      info.models.first,
      info.models.first.speed!,
      'fast',
    );
    await first.flushAll();
    first.dispose();
    await first.drainBackgroundWrites();
    final second = controller();
    addTearDown(() async {
      second.dispose();
      await second.drainBackgroundWrites();
    });
    await second.init(restoreSelectedSession: false);
    expect(second.modelsFor(preset.id).map((m) => m.id), [
      'fake-model-a',
      'test-custom',
    ]);
    expect(
      second.modelPreferences(preset.id).favorites,
      contains('fake-model-a'),
    );
    expect(second.defaultPresetId, preset.id);
    expect(second.catalogFor(preset.id)!.auth.email, 'fake@example.test');
    expect(
      jsonEncode(store.loadWorkbenchItems('agentCatalog')),
      isNot(contains('never-store')),
    );
    final id = (await second.createConversation())!;
    expect(second.recordById(id)!.thread.config, {
      'thinking': 'persistent',
      'fast-mode': 'fast',
    });
    expect(
      await second.sendMessage(id, 'first'),
      isTrue,
      reason: second.openErrors[id],
    );
    final live = second.runtime.lookup(id)!;
    expect(_assistantText(live), contains('fake-model-a/persistent/fast'));
    final baseline = second.catalogFor(preset.id)!.models.first;
    expect(baseline.speed!.current, 'off');
    expect(baseline.effort!.current, 'medium');
    final selected = second.modelsFor(preset.id, conversationId: id).first;
    expect(selected.speed!.current, 'fast');
    expect(selected.effort!.current, 'persistent');
    await expectLater(
      second.changeConfig(id, live.sessionId!, 'thinking', 'unconfirmed'),
      throwsA(isA<StateError>()),
    );
    expect(second.recordById(id)!.thread.config['thinking'], 'persistent');
    expect(second.modelPreferences(preset.id).values['thinking'], 'persistent');
    await second.inspectAgent(preset);
    expect(identical(second.runtime.lookup(id), live), isTrue);
    expect(await second.setModel(id, 'fake-model-b'), isTrue);
    expect(second.recordById(id)!.thread.config, isEmpty);
    expect(second.catalogFor(preset.id)!.model('fake-model-b')?.speed, isNull);
    await second.closeSession(id);
    await second.applySettings(
      themeModeName: 'system',
      sendWithEnterValue: true,
      defaultPresetIdValue: preset.id,
      customPresetsValue: [
        preset.copyWith(args: [_fixturePath(), 'echo']),
      ],
      presetOverridesValue: const {},
    );
    expect(second.catalogFor(preset.id), isNull);
    expect(second.modelPreferences(preset.id).favorites, isEmpty);
  });

  test('authentication uses only advertised methods, URL consent and literal terminal args', () async {
    final account = await DesktopAgentLogin.discover(
      AgentCliPreset(
        id: 'test-login',
        name: 'Test',
        executable: _testDartExecutable(),
        args: [_fixturePath(), 'login'],
      ),
      directory: workspace.path,
    );
    try {
      expect(account.methods.map((e) => e.id), ['browser', 'terminal-id']);
      final urls = <Uri>[];
      final commands = <List<String>>[];
      Future<bool> authenticate(String id) => account.authenticate(
        id,
        authorize: (url, title) async {
          expect(title, 'Sign in');
          urls.add(url);
          return true;
        },
        terminal: (args, env) async {
          commands.add(args);
          expect(env, {'LOGIN': 'yes'});
          return true;
        },
      );
      await expectLater(authenticate('invalid'), throwsStateError);
      expect(await authenticate('browser'), isTrue);
      expect(urls.single.host, 'auth.example.test');
      expect(commands, isEmpty);
      expect(await authenticate('terminal-id'), isTrue);
      expect(commands.single, [...account.command, '--login', 'one argument']);
      expect(runtime.sessions, isEmpty);
    } finally {
      await account.close();
    }
  });

  test('form decisions stay bound to the request and never inherit tool permission', () async {
    final session = await openSession('rt-form', 'questions');
    expect(session.isReady, isTrue, reason: session.error);
    session.permissionPolicy = DesktopPermissionPolicy.allow;
    final turn = runtime.send('rt-form', 'choose');
    await _pumpUntil(() => session.pendingPermissionCount == 2);
    final first = session.permission!;
    expect(first.question!.message, '先选择方案');
    expect(first.question!.fields.first.choices, {'lite': '轻量', 'full': '完整'});
    expect(
      () => runtime.answerQuestion('rt-form', first, content: {}),
      throwsFormatException,
    );
    expect(
      () => runtime.answerQuestion(
        'rt-form',
        first,
        content: {
          'plan': 'lite',
          'dirs': ['a'],
          'count': 100,
        },
      ),
      throwsFormatException,
    );
    runtime.answerQuestion(
      'rt-form',
      first,
      content: {
        'plan': 'full',
        'dirs': ['a', 'b'],
        'count': '3',
        'save': true,
        'extra': 'ignored',
      },
    );
    expect(
      () => runtime.answerQuestion('rt-form', first, declined: true),
      throwsStateError,
    );
    runtime.answerQuestion('rt-form', session.permission!, declined: true);
    await turn;
    expect(session.permission, isNull);
    final replies = jsonDecode(_assistantText(session)) as List;
    expect(replies, [
      {'action': 'cancel'},
      {
        'action': 'accept',
        'content': {
          'plan': 'full',
          'dirs': ['a', 'b'],
          'count': 3,
          'save': true,
        },
      },
      {'action': 'decline'},
    ]);
  });

  test('cancellation clears concurrent questions and late form submissions are rejected', () async {
    final session = await openSession('rt-form-stop', 'questions');
    final turn = runtime.send('rt-form-stop', 'choose');
    await _pumpUntil(() => session.pendingPermissionCount == 2);
    final first = session.permission!;
    await runtime.cancel('rt-form-stop');
    await turn;
    expect(session.pendingPermissionCount, 0);
    expect(
      () => runtime.answerQuestion('rt-form-stop', first, declined: true),
      throwsStateError,
    );
    expect(session.busy, isFalse);
  });

  test(
    'withdraw while preparing an attachment never issues session/prompt',
    () async {
      final session = await openSession('rt-withdraw', 'load');
      final file = await File('${workspace.path}/example')
          .writeAsString('temporary attachment');
      final result = expectLater(
        runtime.send(
          'rt-withdraw',
          'hold',
          attachments: [DesktopAttachment(path: file.path, name: 'example')],
        ),
        throwsStateError,
      );
      await runtime.cancel('rt-withdraw');
      await result;
      expect(session.messages, isEmpty);
      expect(session.busy, isFalse);
      await runtime.send('rt-withdraw', 'selected');
      expect(_assistantText(session), contains('Echo: selected'));
    },
  );

  test(
    'only an explicit empty seed clears a previous local projection',
    () async {
      final session = await openSession('rt-reset', 'load');
      await runtime.send('rt-reset', 'old');
      expect(session.messages, isNotEmpty);
      await runtime.open(
        conversationId: 'rt-reset',
        cwd: workspace.path,
        executable: _testDartExecutable(),
        initialMessages: const [],
        args: [_fixturePath(), 'load'],
      );
      expect(runtime.lookup('rt-reset')!.messages, isEmpty);
      await runtime.send('rt-reset', 'new');
      expect(
        _assistantText(runtime.lookup('rt-reset')!),
        isNot(contains('old')),
      );
    },
  );

  test(
    'session/load merges confirmed history into one question and one answer',
    () async {
      final session = await openSession('rt-replay', 'load');
      expect(session.isReady, isTrue);
      await runtime.send('rt-replay', 'persist me');
      final firstSessionId = session.sessionId!;
      expect(_assistantText(session), contains('Echo: persist me (done)'));

      await runtime.close('rt-replay');
      expect(runtime.lookup('rt-replay'), isNull);
      final reopened = await openSession(
        'rt-replay',
        'load',
        sessionId: firstSessionId,
      );
      expect(reopened.isReady, isTrue);
      // Replay must never become an active prompt.
      expect(reopened.busy, isFalse);
      int userCount(String text) => reopened.messages
          .where((message) => message.user == 1 && (message.text ?? '') == text)
          .length;
      int agentCount(String text) => reopened.messages
          .where((message) => message.user == 2 && (message.text ?? '') == text)
          .length;
      // Real restore: exactly one question and one answer. The replayed user
      // copy has no confirmed identity against the committed bubble and is
      // ignored; the replayed assistant item confirms into its original entry.
      expect(userCount('persist me'), 1);
      expect(agentCount('Echo: persist me (done)'), 1);
      expect(reopened.messages.length, 2);
    },
  );

  test(
    'cold recovery seeds persisted history and ignores unconfirmed replay',
    () async {
      final seedHistory = <Map<String, dynamic>>[
        {
          'role': 'user',
          'messageId': 'persisted-user-1',
          'text': 'persisted question',
        },
        {
          'role': 'agent',
          'messageId': 'persisted-agent-1',
          'text': 'persisted answer',
        },
      ];
      await runtime.open(
        conversationId: 'rt-cold',
        cwd: workspace.path,
        executable: _testDartExecutable(),
        args: [_fixturePath(), 'load', '--history=${jsonEncode(seedHistory)}'],
        sessionId: 'fake-session-cold',
        initialMessages: <ChatMessageModel>[
          ChatMessageModel(
            id: 'persisted-user-1',
            type: 1,
            user: 1,
            content: <String, dynamic>{
              'id': 'persisted-user-1',
              'text': 'persisted question',
            },
          ),
          ChatMessageModel(
            id: 'persisted-agent-1',
            type: 1,
            user: 2,
            content: <String, dynamic>{
              'id': 'persisted-agent-1',
              'text': 'persisted answer',
            },
          ),
        ],
      );
      final session = runtime.lookup('rt-cold')!;
      expect(session.isReady, isTrue);
      expect(session.busy, isFalse);
      // The seeded list keeps its real identities; replay items nobody streamed
      // live in this process are ignored instead of fabricating turn ids, and
      // nothing is duplicated.
      expect(session.messages.length, 2);
      expect(
        session.messages.any((message) => message.id == 'persisted-user-1'),
        isTrue,
      );
      expect(
        session.messages.any((message) => message.id == 'persisted-agent-1'),
        isTrue,
      );
    },
  );

  test(
    'resume falls back from load; unsupported agents fail without loss',
    () async {
      final resumed = await openSession(
        'rt-resume',
        'resumeOnly',
        sessionId: 'fake-session-resume-1',
      );
      expect(resumed.isReady, isTrue);
      expect(resumed.sessionId, 'fake-session-resume-1');

      final unsupported = await openSession(
        'rt-no-restore',
        'noRestore',
        sessionId: 'fake-session-nr',
      );
      expect(unsupported.isReady, isFalse);
      expect(unsupported.error, isNotNull);
      // The failed session stays observable with its error, and no retry ran.
      expect(runtime.lookup('rt-no-restore'), same(unsupported));
      expect(unsupported.busy, isFalse);
    },
  );

  test(
    'permission requests expose options; reply follows the official outcome',
    () async {
      final session = await openSession('rt-permission', 'permission');
      final sendFuture = runtime.send('rt-permission', 'run it');
      await _pumpUntil(() => session.permission != null);
      final permission = session.permission!;
      expect(permission.toolTitle, 'Run risky command');
      expect(permission.options.map((option) => option.optionId), [
        'allow-once',
        'reject-once',
      ]);
      expect(permission.options.first.name, 'Allow once');
      expect(permission.options.first.description, 'Allow this operation once');
      expect(permission.options.first.kind, 'allow_once');

      await runtime.reply('rt-permission', 'allow-once');
      await sendFuture;
      expect(session.permission, isNull);
      expect(session.busy, isFalse);
      expect(_assistantText(session), contains('"outcome":"selected"'));
      expect(_assistantText(session), contains('"optionId":"allow-once"'));
      expect(session.error, isNull);
    },
  );

  test(
    'cancel answers pending permissions with the cancelled outcome',
    () async {
      final session = await openSession('rt-permission-cancel', 'permission');
      final sendFuture = runtime.send('rt-permission-cancel', 'run it');
      await _pumpUntil(() => session.permission != null);
      await runtime.cancel('rt-permission-cancel');
      await sendFuture;
      expect(session.permission, isNull);
      expect(session.busy, isFalse);
      expect(_assistantText(session), contains('"outcome":"cancelled"'));
      expect(session.error, isNull);
    },
  );

  test(
    'cancel ends the active turn at the official cancelled stop reason',
    () async {
      final session = await openSession('rt-cancel', 'cancelEcho');
      final sendFuture = runtime.send('rt-cancel', 'stop me');
      await _pumpUntil(() => session.busy);
      await runtime.cancel('rt-cancel');
      await sendFuture;
      expect(session.busy, isFalse);
      expect(session.error, isNull);
      expect(_assistantText(session), contains('working on: stop me'));
    },
  );

  test(
    'a crashed process fails the turn exactly once, without any retry',
    () async {
      final session = await openSession('rt-crash', 'crash');
      await runtime.send('rt-crash', 'boom');
      expect(session.busy, isFalse);
      expect(session.error, isNotNull);
      expect(session.isReady, isFalse);
      // One logical turn, one terminal: exactly one failure card in the shared
      // projection despite the prompt future failing on the dead process.
      final failureCards = session.messages
          .where((message) => message.id.endsWith('-agent-status'))
          .length;
      expect(failureCards, 1);
    },
  );

  test('idle late turn-scoped updates cannot re-introduce a turn', () async {
    final session = await openSession('rt-late', 'lateChunk');
    await runtime.send('rt-late', 'finish');
    expect(session.busy, isFalse);
    final textAtIdle = _assistantText(session);
    expect(textAtIdle, contains('Echo: finish'));
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(_assistantText(session), textAtIdle);
    expect(_assistantText(session), isNot(contains('LATE-CHUNK')));
    expect(session.busy, isFalse);
  });

  test(
    'idle late updates with wire turn ids cannot recreate ended turns',
    () async {
      final session = await openSession('rt-wire-late', 'wireTurn');
      await runtime.send('rt-wire-late', 'wire me');
      expect(_assistantText(session), contains('Echo: wire me'));
      final snapshot = session.messages.toList(growable: false);
      expect(session.busy, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      // The ended wire turn stays fenced, and a never-admitted turn id cannot
      // create a turn while no prompt is active.
      expect(_assistantText(session), isNot(contains('LATE-WIRE')));
      expect(_assistantText(session), isNot(contains('UNKNOWN-WIRE')));
      expect(session.messages.length, snapshot.length);
      expect(session.busy, isFalse);
    },
  );

  test('two turns with identical text both survive replay', () async {
    final session = await openSession('rt-same-text', 'load');
    await runtime.send('rt-same-text', 'same text');
    await runtime.send('rt-same-text', 'same text');
    final firstSessionId = session.sessionId!;
    expect(_assistantText(session), contains('Echo: same text (done)'));
    await runtime.close('rt-same-text');
    final reopened = await openSession(
      'rt-same-text',
      'load',
      sessionId: firstSessionId,
    );
    final userCount = reopened.messages
        .where(
          (message) => message.user == 1 && (message.text ?? '') == 'same text',
        )
        .length;
    final agentCount = reopened.messages
        .where(
          (message) =>
              message.user == 2 &&
              (message.text ?? '') == 'Echo: same text (done)',
        )
        .length;
    // Identity-based merging keeps both real turns; nothing is lost.
    expect(userCount, 2);
    expect(agentCount, 2);
    expect(reopened.busy, isFalse);
  });

  test('foreign-session updates never reach this conversation', () async {
    final session = await openSession('rt-foreign', 'foreignSession');
    await runtime.send('rt-foreign', 'hello');
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(_assistantText(session), isNot(contains('FOREIGN')));
    expect(session.busy, isFalse);
  });

  test(
    'boot crash and close-during-startup races stay terminal-safe',
    () async {
      final crashed = await openSession('rt-crash-boot', 'crashBoot');
      expect(crashed.isReady, isFalse);
      expect(crashed.error, isNotNull);
      expect(runtime.lookup('rt-crash-boot'), same(crashed));

      final openFuture = runtime.open(
        conversationId: 'rt-slow-init',
        cwd: workspace.path,
        executable: _testDartExecutable(),
        args: [_fixturePath(), 'slowInit'],
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await runtime.close('rt-slow-init');
      await openFuture;
      expect(runtime.lookup('rt-slow-init'), isNull);

      final pending = runtime.open(
        conversationId: 'rt-immediate-close',
        cwd: workspace.path,
        executable: _testDartExecutable(),
        args: [_fixturePath(), 'slowInit'],
      );
      final closing = runtime.lookup('rt-immediate-close')!;
      await runtime.close('rt-immediate-close');
      await pending;
      expect(closing.isReady, isFalse);
      expect(runtime.lookup('rt-immediate-close'), isNull);
    },
  );

  test('parallel conversations never cross-stream', () async {
    final sessionA = await openSession('rt-parallel-a', 'echo');
    final sessionB = await openSession('rt-parallel-b', 'echo');
    await Future.wait([
      runtime.send('rt-parallel-a', 'from-a'),
      runtime.send('rt-parallel-b', 'from-b'),
    ]);
    final textA = _assistantText(sessionA);
    final textB = _assistantText(sessionB);
    expect(textA, contains('Echo: from-a'));
    expect(textA, isNot(contains('from-b')));
    expect(textB, contains('Echo: from-b'));
    expect(textB, isNot(contains('from-a')));
    expect(sessionA.busy, isFalse);
    expect(sessionB.busy, isFalse);
  });

  test('setMode and setModel use the official config methods', () async {
    final session = await openSession('rt-config', 'echo');
    await runtime.setMode('rt-config', 'architect');
    expect(session.currentModeId, 'architect');
    await runtime.setModel('rt-config', 'fake-model-b');
    expect(session.currentModelId, 'fake-model-b');
    expect(() => runtime.setMode('rt-config', 'nope'), throwsArgumentError);
  });

  test('close tears down the session, even mid-turn', () async {
    final session = await openSession('rt-close', 'closeCapable');
    expect(session.isReady, isTrue);
    await runtime.close('rt-close');
    expect(runtime.lookup('rt-close'), isNull);

    final busySession = await openSession('rt-close-busy', 'cancelEcho');
    final sendFuture = runtime.send('rt-close-busy', 'closing mid-turn');
    await _pumpUntil(() => busySession.busy);
    await runtime.close('rt-close-busy');
    await sendFuture;
    expect(runtime.lookup('rt-close-busy'), isNull);
    expect(busySession.busy, isFalse);
  });

  test(
    'numeric conversation ids map onto the shared coordinator identity',
    () async {
      final session = await openSession('42', 'echo');
      expect(session.hostConversationId, 42);
    },
  );

  test('GUI PATH discovery covers agent install locations', () {
    final home = Platform.environment['HOME'] ?? '';
    final directories = desktopAgentSearchDirectories();
    expect(directories, contains('/opt/homebrew/bin'));
    if (home.isNotEmpty) {
      expect(directories, contains('$home/.kimi-code/bin'));
      expect(directories, contains('$home/.opencode/bin'));
    }
    // Absolute paths pass through unchanged; unknown names resolve to null.
    expect(resolveDesktopAgentExecutable('/bin/echo'), '/bin/echo');
    expect(
      resolveDesktopAgentExecutable('definitely-missing-agent-xyz'),
      isNull,
    );
  });

  test(
    'startDesktopAgent is a shared stdio launcher for bridge consumers',
    () async {
      final process = await startDesktopAgent('echo', [
        'desktop-launcher-ok',
      ], workspace.path);
      final stdoutLines = process.stdout
          .transform(const Utf8Decoder())
          .transform(const LineSplitter());
      expect(await stdoutLines.first, 'desktop-launcher-ok');
      expect(await process.exitCode, 0);
    },
  );
}
