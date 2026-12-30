import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';

import 'local_sse_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final dir = Platform.environment['OMNI_DESKTOP_ADAPTERS_DIR'];
  for (final name in ['codex-acp', 'claude-agent-acp']) {
    test(
      '$name · 真实 CLI 通过应用内适配器发送、恢复、追加',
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
          await temp.delete(recursive: true);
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

        var session = await open();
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
      },
      skip: dir == null,
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}
