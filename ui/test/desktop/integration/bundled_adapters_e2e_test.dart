import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';

import 'local_sse_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Platform.environment['OMNI_DESKTOP_ADAPTERS_DIR'];
  for (final name in ['codex-acp', 'claude-agent-acp']) {
    test(
      '$name · 真实 CLI 通过应用内适配器发送、恢复、追加、原生子智能体与跨提供商委派',
      () async {
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        for (final channel in [
          'AssistCoreEvent',
          'VoicePlayback',
          'AgentRuntimeEvents',
        ]) {
          messenger.setMockMethodCallHandler(
            MethodChannel('cn.com.omnimind.bot/$channel'),
            (call) async => null,
          );
        }
        final runtime = DesktopRuntime();
        final endpoint = await LocalSseProvider.start();
        final temp = await Directory.systemTemp.createTemp('omni-adapter-');
        final home = await temp.resolveSymbolicLinks();
        final repo = await Directory('$home/project').create();
        final codex = await Directory('$home/.codex').create();
        final cli = resolveDesktopAgentExecutable(
          name == 'codex-acp' ? 'codex' : 'claude',
        );
        addTearDown(() async {
          await runtime.disposeAll();
          await endpoint.close();
          ChatConversationRuntimeCoordinator.instance.resetForTest();
          // A CLI child can finish writing its plugin cache during shutdown.
          for (var attempt = 0; ; attempt++) {
            try {
              await temp.delete(recursive: true);
              break;
            } on FileSystemException catch (error) {
              if (attempt >= 3 || error.osError?.errorCode != 66) rethrow;
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
          }
        });
        expect(cli, isNotNull);
        await File('${codex.path}/config.toml').writeAsString('''
model_provider = "local_test"
model = "gpt-5.4"
cli_auth_credentials_store = "file"
check_for_update_on_startup = false
[analytics]
enabled = false
[model_providers.local_test]
name = "Local Test"
base_url = "${endpoint.address}/v1"
wire_api = "responses"
env_key = "TEST_API_KEY"
request_max_retries = 0
stream_max_retries = 0
''');
        await File(
          '${codex.path}/auth.json',
        ).writeAsString(jsonEncode({'OPENAI_API_KEY': 'local-only-test-key'}));
        // env -i keeps credentials, provider configs and parent session metadata
        // out of the subprocess. All model traffic is limited to a loopback URL.
        final args = [
          '-i',
          'HOME=$home',
          'TMPDIR=$home',
          'USER=test',
          'LANG=en_US.UTF-8',
          'PATH=${desktopAgentSearchDirectories().join(':')}',
          'CODEX_HOME=${codex.path}',
          if (name == 'codex-acp') 'OMNI_CODEX_BACKGROUND_COMPACTION=1',
          if (name == 'claude-agent-acp')
            'OMNI_CLAUDE_IDLE_COMPACTION=onReturn',
          'CLAUDE_CONFIG_DIR=$home/.claude',
          'TEST_API_KEY=local-only-test-key',
          'OPENAI_API_KEY=local-only-test-key',
          'OPENAI_BASE_URL=${endpoint.address}/v1',
          'ANTHROPIC_API_KEY=local-only-test-key',
          'ANTHROPIC_BASE_URL=${endpoint.address}',
          'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1',
          'DISABLE_AUTOUPDATER=1',
          'HTTP_PROXY=http://127.0.0.1:1',
          'HTTPS_PROXY=http://127.0.0.1:1',
          'NO_PROXY=localhost,127.0.0.1',
          '$dir/$name',
        ];
        Future<DesktopSession> open([String? previous]) async {
          await runtime.open(
            conversationId: name,
            cwd: repo.path,
            executable: '/usr/bin/env',
            args: args,
            sessionId: previous,
          );
          final s = runtime.lookup(name)!;
          expect(s.isReady, isTrue, reason: s.error);
          return s;
        }

        if (name == 'codex-acp') {
          final profile = await Directory('$home/account').create();
          await File('${profile.path}/config.toml').writeAsString(
            'cli_auth_credentials_store = "file"\ncheck_for_update_on_startup = false\n'
            '[analytics]\nenabled = false\n',
          );
          final isolated = AgentCliPreset(
            id: 'isolated',
            name: 'Isolated',
            executable: '/usr/bin/env',
            args: [
              '-i',
              'HOME=$home',
              'USER=test',
              'TMPDIR=$home',
              'LANG=en_US.UTF-8',
              'PATH=${desktopAgentSearchDirectories().join(":")}',
              'CODEX_HOME=${profile.path}',
              'OPENAI_BASE_URL=${endpoint.address}/v1',
              'HTTP_PROXY=http://127.0.0.1:1',
              'HTTPS_PROXY=http://127.0.0.1:1',
              'NO_PROXY=localhost,127.0.0.1',
              '$dir/$name',
            ],
          );
          final check = DesktopRuntime.inspection();
          await check.open(
            conversationId: 'before-login',
            cwd: repo.path,
            executable: isolated.executable,
            args: isolated.args,
          );
          final before = check.lookup('before-login')!;
          expect(before.authStatus.state, 'unauthenticated');
          expect(before.models, isNotEmpty);
          expect(before.sessionId, isNull);
          await check.close('before-login');
          check.dispose();
          await runtime.open(
            conversationId: 'signed-out',
            cwd: repo.path,
            executable: isolated.executable,
            args: isolated.args,
          );
          final signedOut = runtime.lookup('signed-out')!;
          expect(signedOut.authStatus.state, 'unauthenticated');
          expect(signedOut.error, contains('模型提供商'));
          expect(signedOut.isReady, isFalse);
          expect(endpoint.requests, isEmpty);
          await runtime.close('signed-out');
          final auth = await DesktopAgentLogin.discover(
            isolated,
            directory: repo.path,
          );
          try {
            expect(auth.status.state, 'unauthenticated');
            expect(
              await auth.authenticate(
                'api-key',
                apiKey: 'local-only-test-key',
                authorize: (_, _) async => false,
                terminal: (_, _) async => false,
              ),
              isTrue,
            );
          } finally {
            await auth.close();
          }
          final second = await DesktopAgentLogin.discover(
            isolated,
            directory: repo.path,
          );
          try {
            expect(second.status.state, 'authenticated');
            await second.logout();
          } finally {
            await second.close();
          }
          final third = await DesktopAgentLogin.discover(
            isolated,
            directory: repo.path,
          );
          try {
            expect(third.status.state, 'unauthenticated');
          } finally {
            await third.close();
          }
          final login = await DesktopAgentLogin.discover(
            AgentCliPreset(
              id: 'codex-local',
              name: 'Local',
              executable: '/usr/bin/env',
              args: args,
            ),
            directory: repo.path,
          );
          try {
            expect(
              login.methods.map((m) => m.id),
              containsAll(['chat-gpt', 'chat-gpt-device-code', 'api-key']),
            );
            expect(login.supportsLogout, isTrue);
            expect(login.status.state, 'authenticated');
          } finally {
            await login.close();
          }
        }
        var session = await open();
        if (name == 'codex-acp') {
          final capable = session.models
              .where((m) => m.efforts.contains('persistent'))
              .firstOrNull;
          expect(
            capable,
            isNotNull,
            reason: 'Expected per-model metadata in configOptions',
          );
          await runtime.setModel(name, capable!.id);
          final meta = DesktopAgentCatalog.fromSession(
            session,
            launchKey: 'test',
            checkedAt: DateTime.now(),
          );
          final m = meta.model(capable.id)!;
          expect(m.effort?.values, contains('persistent'));
          expect(m.speed?.values, contains('fast'));
          await runtime.setConfig(name, m.effort!.id, 'persistent');
          await runtime.setConfig(name, m.speed!.id, 'fast');
          expect(
            DesktopModelOption.read(
              session.configOptions,
              'thought_level',
            )?.current,
            'persistent',
          );
          expect(
            DesktopModelOption.read(session.configOptions, 'speed')?.current,
            'fast',
          );
        }
        final firstId = session.sessionId;
        expect(firstId, isNotEmpty);
        for (var i = 1; i <= 2; i++) {
          if (i == 2) {
            await runtime.close(name);
            session = await open(firstId);
            expect(session.sessionId, firstId);
            final next = session.models.firstWhere(
              (m) =>
                  m.id != session.currentModelId &&
                  (name == 'codex-acp' || m.id == 'sonnet'),
            );
            await runtime.setModel(name, next.id);
            expect(session.currentModelId, next.id);
          }
          final prompt = 'smoke-test-unique-message-$i';
          await runtime.send(name, prompt).timeout(const Duration(seconds: 45));
          final paths = endpoint.requests.map((r) => r.path).toList();
          expect(session.error, isNull, reason: 'requests: $paths');
          expect(session.lastStopReason, 'end_turn');
          if (name == 'claude-agent-acp') {
            expect(session.idleCompactionAllowed, isTrue);
            expect(session.promptCacheTtlMs, 300000);
          }
          expect(
            DesktopHandoff.latestAnswer(session.messages),
            endsWith(LocalSseProvider.answer),
            reason: 'requests: $paths',
          );
          expect(session.messages.where((m) => m.user == 1), hasLength(i));
          final sent = endpoint.requests.where(
            (r) => jsonEncode(r.body).contains(prompt),
          );
          expect(sent, isNotEmpty, reason: 'requests: $paths');
          if (i == 1 && name == 'codex-acp') {
            // Resolve the presentation setting through the real CLI. On the
            // Responses wire persistent is the disabled reasoning budget.
            expect(
              sent.any(
                (r) =>
                    r.path.endsWith('/responses') &&
                    const {
                      'priority',
                      'fast',
                    }.contains(r.body['service_tier']) &&
                    r.body['reasoning']?['effort'] == 'disabled',
              ),
              isTrue,
            );
            final timer = Stopwatch()..start();
            while ((session.promptSuggestion == null ||
                    session.sessionTitle != LocalSseProvider.title) &&
                timer.elapsed < const Duration(seconds: 6)) {
              await Future<void>.delayed(const Duration(milliseconds: 30));
            }
            expect(session.sessionTitle, LocalSseProvider.title);
            expect(
              session.promptSuggestion,
              LocalSseProvider.suggestion,
              reason: '${endpoint.requests.map((r) => r.path)}',
            );
            expect(
              session.messages.any(
                (m) => m.text == LocalSseProvider.suggestion,
              ),
              isFalse,
            );
          }
          if (i == 2) {
            final models = sent.map((r) => r.body['model']).toList();
            expect(
              models.any(
                (model) => model.toString().contains(session.currentModelId!),
              ),
              isTrue,
              reason: '$models',
            );
          }
          if (i == 2) {
            // Providers may issue a separate title-generation request.
            expect(
              sent.any(
                (r) =>
                    jsonEncode(r.body).contains('smoke-test-unique-message-1'),
              ),
              isTrue,
              reason: 'The previous user turn was lost on session/load',
            );
          }
        }
        await runtime.close(name);
        session = await open();
        if (session.supports('list')) {
          final listed = await runtime.listSessions(name, repo.path);
          expect(listed.map((v) => v['sessionId']), contains(firstId));
        }
        await runtime.close(name);
        await runtime.open(
          conversationId: 'import-$name',
          cwd: repo.path,
          executable: '/usr/bin/env',
          args: args,
          sessionId: firstId,
          importHistory: true,
        );
        final imported = runtime.lookup('import-$name')!;
        expect(imported.isReady, isTrue, reason: imported.error);
        expect(imported.messages.where((m) => m.user == 1).map((m) => m.text), [
          'smoke-test-unique-message-2',
          'smoke-test-unique-message-1',
        ]);
        expect(
          DesktopHandoff.latestAnswer(imported.messages),
          endsWith(LocalSseProvider.answer),
        );
        if (name == 'codex-acp') {
          expect(imported.supportsSteering, isTrue);
          final started = Completer<void>();
          final release = Completer<void>();
          endpoint.beforeResponse = (body) async {
            if (started.isCompleted ||
                !jsonEncode(body).contains('test-active-turn') ||
                body['text']?['format']?['name'] == 'codex_output_schema') {
              return;
            }
            started.complete();
            await release.future.timeout(
              const Duration(seconds: 15),
              onTimeout: () {},
            );
          };
          final id = imported.conversationId;
          final prompt = runtime.send(id, 'test-active-turn');
          try {
            await started.future.timeout(const Duration(seconds: 12));
            final turn = imported.activePromptId!;
            expect(
              await runtime.steer(
                id,
                expectedTurnId: 'stale',
                requestId: 'old',
                text: 'stale-request',
              ),
              isFalse,
            );
            expect(
              await runtime.steer(
                id,
                expectedTurnId: turn,
                requestId: 'follow-up',
                text: 'test-live-follow-up',
              ),
              isTrue,
            );
            expect(imported.activePromptId, turn);
            expect(imported.busy, isTrue);
            expect(
              imported.messages.where((m) => m.text == 'test-live-follow-up'),
              hasLength(1),
            );
          } finally {
            release.complete();
            await prompt.timeout(const Duration(seconds: 30));
          }
          expect(imported.lastStopReason, 'end_turn');
          expect(
            imported.messages.where((m) => m.text == 'test-live-follow-up'),
            hasLength(1),
          );
          expect(
            imported.messages.where((m) => m.text == 'stale-request'),
            isEmpty,
          );
          expect(
            endpoint.requests.any(
              (r) => jsonEncode(r.body).contains('test-live-follow-up'),
            ),
            isTrue,
          );
        }
        endpoint.beforeResponse = null;
        await imported.waitForCommands();
        expect(
          DesktopHandoff.supportsCommand(imported.commands, 'compact'),
          isTrue,
        );
        final beforeCompact = imported.messages
            .where((m) => m.user == 1)
            .length;
        await runtime
            .send(imported.conversationId, '/compact')
            .timeout(const Duration(seconds: 45));
        expect(
          imported.error,
          isNull,
          reason: '${endpoint.requests.map((r) => r.path)}',
        );
        expect(imported.sessionId, firstId);
        expect(imported.lastStopReason, 'end_turn');
        expect(
          imported.messages.where((m) => m.user == 1),
          hasLength(beforeCompact + 1),
        );
        final row = imported.messages.singleWhere(
          (m) => m.cardData?['toolType'] == 'compaction',
        );
        expect(
          row.cardData?['status'],
          'success',
          reason: '${row.cardData?['error']}',
        );
        expect(row.cardData?['compactionId'], isNotEmpty);
        expect(imported.lastCompaction?.id, row.id);
        await runtime.close(imported.conversationId);
        final root = await open();
        final history = root.messages
            .where((m) => m.user == 1)
            .map((m) => m.text)
            .toList();
        root.permissionPolicy = DesktopPermissionPolicy.allow;
        endpoint.beforeResponse = null;
        var spawned = false;
        endpoint.toolCall = (body) {
          final tools = body['tools'];
          if (tools is! List ||
              !jsonEncode(body).contains('test-native-subagent')) {
            return null;
          }
          if (spawned) {
            if (tools.any((t) => t['name'] == 'SubagentHandback')) {
              return (
                name: 'SubagentHandback',
                arguments: {'message': LocalSseProvider.answer},
              );
            }
            return null;
          }
          final namespace = tools
              .where(
                (t) =>
                    t['type'] == 'namespace' &&
                    (t['tools'] as List).any((a) => a['name'] == 'spawn_agent'),
              )
              .firstOrNull;
          if (namespace == null &&
              !tools.any(
                (t) => t['name'] == 'spawn_agent' || t['name'] == 'Agent',
              )) {
            return null;
          }
          spawned = true;
          return name == 'codex-acp'
              ? (
                  name: namespace == null
                      ? 'spawn_agent'
                      : '${namespace['name']}.spawn_agent',
                  arguments: {'message': 'test-child-Lotus'},
                )
              : (
                  name: 'Agent',
                  arguments: {
                    'description': 'Find Lotus',
                    'prompt': 'test-child-Lotus',
                    'subagent_type': 'general-purpose',
                  },
                );
        };
        await runtime
            .send(root.conversationId, 'test-native-subagent')
            .timeout(const Duration(seconds: 30));
        final timeout = Stopwatch()..start();
        while ((root.subagents.isEmpty ||
                root.subagents.values.any((s) => s.state != 'idle')) &&
            timeout.elapsed < const Duration(seconds: 18)) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(spawned, isTrue);
        expect(root.error, isNull);
        expect(root.lastStopReason, 'end_turn');
        final child = root.subagents.values.single;
        expect(child.rootSessionId, root.sessionId);
        expect(
          child.stopReason,
          'end_turn',
          reason:
              '${child.state} ${child.error} ${child.transcript.messages.map((m) => m.text)}',
        );
        expect(child.model, isNotEmpty);
        expect(child.parentTurns, hasLength(1));
        expect(child.canCancel, isFalse);
        expect(root.messages.where((m) => m.user == 1).map((m) => m.text), [
          'test-native-subagent',
          ...history,
        ]);
        if (name == 'codex-acp') {
          expect(
            child.transcript.messages
                .where((m) => m.user == 1)
                .map((m) => m.text),
            ['test-child-Lotus'],
          );
        } else {
          expect(child.title, 'Find Lotus');
        }
        expect(
          child.transcript.messages.any(
            (m) => m.user == 2 && m.text == LocalSseProvider.answer,
          ),
          isTrue,
        );
        await runtime.close(root.conversationId);
        await _crossDelegate(runtime, endpoint, repo.path, args, name, dir!);
      },
      skip: dir == null,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<void> _crossDelegate(
  DesktopRuntime runtime,
  LocalSseProvider endpoint,
  String cwd,
  List<String> args,
  String name,
  String dir,
) async {
  final c = DesktopWorkbenchController(
    store: DesktopLocalStore(
      MemoryDesktopKeyValueBackend(),
      historyStore: InMemoryConversationHistoryStore(),
    ),
    runtime: runtime,
    scheduleTimers: false,
  );
  try {
    await c.init(restoreSelectedSession: false);
    final peer = name == 'codex-acp' ? 'claude-agent-acp' : 'codex-acp';
    AgentCliPreset preset(String adapter) => AgentCliPreset(
      id: 'isolated-$adapter',
      name: adapter,
      executable: '/usr/bin/env',
      args: [...args.take(args.length - 1), '$dir/$adapter'],
    );
    final parent = preset(name);
    final worker = preset(peer);
    await c.saveAgentLauncher(parent);
    await c.saveAgentLauncher(worker);
    final id = (await c.createConversation(
      cwd: cwd,
      preset: parent,
      title: 'cross-provider',
      modeId: name == 'codex-acp' ? 'read-only' : null,
    ))!;
    // Exercise the CLI's user-review path with a single fixture-only MCP call.
    final requests = <DesktopPermissionRequest>{};
    void review() {
      final p = runtime.lookup(id)?.permission;
      if (p == null || !requests.add(p)) return;
      final option = p.options.firstWhere((o) => o.kind == 'allow_once');
      unawaited(c.replyPermission(id, option.optionId, request: p));
    }

    c.addListener(review);
    final approvals = <String>[];
    c.confirmAgentAction = (owner, title, description) async {
      approvals.add(description);
      return owner == id && description.contains(peer);
    };
    const prompt = 'cross-provider-Lotus-check';
    var called = false;
    var searched = false;
    final seen = <String>{};
    endpoint.toolCall = (body) {
      if (called || !jsonEncode(body).contains(prompt)) return null;
      final tools = body['tools'];
      if (tools is! List) return null;
      for (final tool in tools) {
        if (tool['type'] == 'namespace') {
          for (final t in tool['tools'] as List) {
            seen.add('${tool['name']}.${t['name']}');
          }
        } else {
          seen.add(tool['name'].toString());
        }
      }
      final selected = seen
          .where((name) => name.endsWith('delegate_task'))
          .firstOrNull;
      if (selected == null && seen.contains('ToolSearch') && !searched) {
        searched = true;
        return (
          name: 'ToolSearch',
          arguments: {'query': 'select:mcp__omni__delegate_task'},
        );
      }
      if (selected == null) return null;
      called = true;
      return (
        name: selected,
        arguments: {
          'task': 'other-adapter-input',
          'mode': 'wait',
          'target': {'providerInstanceId': worker.id},
        },
      );
    };
    final start = endpoint.requests.length;
    final notices = <String>[];
    c.onNotice = notices.add;
    final sent = await c
        .submitComposer(id, prompt)
        .timeout(const Duration(seconds: 55));
    c.removeListener(review);
    final session = runtime.lookup(id);
    expect(sent, isTrue, reason: '$notices ${c.openErrors}');
    final actions = [
      for (final r in endpoint.requests.skip(start))
        for (final element
            in (r.body['input'] ?? r.body['messages'] ?? const []) as List)
          if (element is Map &&
              (element['type'] == 'function_call_output' ||
                  element['type'] == 'function_call' ||
                  element['role'] == 'user' &&
                      element['content'].toString().contains('tool_result')))
            element,
    ];
    expect(
      called,
      isTrue,
      reason:
          '$name $seen ${session?.error} ${DesktopHandoff.clipped(actions.toString(), 900)}',
    );
    expect(
      approvals,
      hasLength(1),
      reason:
          '$name $notices ${session?.error} ${DesktopHandoff.clipped(actions.toString(), 900)}',
    );
    final task = c.childrenOf(id).single;
    expect(task.presetId, worker.id);
    expect(
      c.resultFor(task.id),
      contains(LocalSseProvider.answer),
      reason: '$notices ${c.openErrors}',
    );
    expect(session!.lastStopReason, 'end_turn');
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(1));
    expect(
      endpoint.requests
          .skip(start)
          .any(
            (r) =>
                jsonEncode(r.body).contains('other-adapter-input') &&
                !jsonEncode(r.body).contains(prompt),
          ),
      isTrue,
    );
    expect(
      endpoint.requests
          .skip(start)
          .any(
            (r) =>
                jsonEncode(r.body).contains('result_available') &&
                jsonEncode(r.body).contains(task.id),
          ),
      isTrue,
    );
    await c.drainBackgroundTasks();
  } finally {
    c.dispose();
    await c.drainBackgroundWrites();
  }
}
