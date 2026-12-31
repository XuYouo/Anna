import 'dart:async';
import 'dart:convert';

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/bridge_server.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart'
    show desktopAgentSearchDirectories;
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';

import 'opencode_isolated_environment.dart';
import 'opencode_mock_provider.dart';
import 'local_sse_provider.dart';

class _LocalClient extends HttpOverrides {}

class _Credentials implements DesktopCredentialStore {
  final values = <String, String>{};

  @override
  Future<void> remove(String id) async {
    values.remove(id);
  }

  @override
  Future<String?> read(String id) async => values[id];
  @override
  Future<void> write(String id, String value) async {
    values[id] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final executable = Platform.environment['OMNI_DESKTOP_PI_BIN'];
  late Directory dir;
  late DesktopWorkbenchController controller;
  late DesktopProviderService service;
  late DesktopLocalStore store;
  late _Credentials secrets;
  late MockOpenCodeProvider provider;
  late DesktopProvider profile;
  final notices = <String>[];

  DesktopWorkbenchController buildController() => DesktopWorkbenchController(
    store: store,
    providerService: service,
    scratchDirectory: '${dir.path}/Scratch',
  )..onNotice = notices.add;

  setUp(() async {
    notices.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'AssistCoreEvent',
      'VoicePlayback',
      'AgentRuntimeEvents',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel('cn.com.omnimind.bot/$name'),
        (call) async => null,
      );
    }
    ChatConversationRuntimeCoordinator.instance.resetForTest();
    dir = await Directory.systemTemp.createTemp('omni-mac-provider-');
    secrets = _Credentials();
    provider = await MockOpenCodeProvider.start();
    service = DesktopProviderService(
      createHttpClient: () => _LocalClient().createHttpClient(null),
      credentials: secrets,
      directory: '${dir.path}/providers',
      bundledLauncher: executable,
    );
    store = DesktopLocalStore(
      MemoryDesktopKeyValueBackend(),
      historyDirectoryPath: '${dir.path}/history',
    );
    controller = buildController();
    await controller.init(restoreSelectedSession: false);
    profile = DesktopProvider(
      id: DesktopProvider.newId(),
      name: '测试模型',
      api: DesktopWireApi.chat,
      baseUrl: provider.baseUri.toString(),
      models: const ['test-a', 'test-b'],
      revision: 1,
      hasCredential: true,
    );
    await controller.saveProvider(
      profile,
      key: 'local-test-secret',
      makeDefault: true,
    );
  });

  Future<void> close() async {
    await controller.drainBackgroundTasks();
    await controller.flushAll();
    await controller.runtime.disposeAll();
    controller.dispose();
    await controller.drainBackgroundWrites();
    await store.historyStore.flushPendingWrites();
    ChatConversationRuntimeCoordinator.instance.resetForTest();
  }

  tearDown(() async {
    await close();
    await provider.close();
    // The delegated CLI may finish flushing its MCP log after ACP closes.
    for (var attempt = 0; ; attempt++) {
      try {
        await dir.delete(recursive: true);
        break;
      } on FileSystemException catch (error) {
        if (attempt >= 3 || error.osError?.errorCode != 66) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  for (final externalFirst in [true, false]) {
    test(
      '自定义 ACP 启动器与内置模型相互委派 · ${externalFirst ? 'OpenCode → Pi' : 'Pi → OpenCode'}',
      () async {
        final environment = await IsolatedOpenCodeEnvironment.create(
          providerBaseUri: provider.baseUri,
        );
        addTearDown(() async {
          await controller.runtime.disposeAll();
          await environment.dispose();
        });
        final external = AgentCliPreset(
          id: 'custom-opencode-loopback',
          name: 'Isolated ACP',
          executable: environment.wrapperPath,
          args: const ['acp'],
        );
        await controller.saveAgentLauncher(external);
        final parent = externalFirst ? external : profile.preset;
        final worker = externalFirst ? profile.preset : external;
        final id = (await controller.createConversation(
          cwd: environment.cwd,
          preset: parent,
          title: 'ACP caller',
          permissionPolicy: DesktopPermissionPolicy.allow,
        ))!;
        final approvals = <String>[];
        controller.confirmAgentAction = (owner, title, details) async {
          approvals.add(details);
          return owner == id && details.contains('isolated-worker-input');
        };
        final available = <String>{};
        var delegated = false;
        provider.toolRequest = (request) {
          if (delegated || request.lastUserText != 'isolated-parent-input') {
            return null;
          }
          for (final entry in request.body['tools'] as List? ?? []) {
            available.add(entry['function']['name'] as String);
          }
          final name = available
              .where((t) => t.endsWith('delegate_task'))
              .firstOrNull;
          if (name == null && !available.contains('execute')) return null;
          delegated = true;
          final input = {
            'task': 'isolated-worker-input',
            'mode': 'wait',
            'target': {
              'providerInstanceId': worker.id,
              if (externalFirst) 'model': 'test-b',
            },
          };
          if (name != null) return (name: name, input: input);
          // Some external launchers expose MCP tools under their namespace
          // inside the built-in execute tool instead of separate functions.
          return (
            name: 'execute',
            input: {
              'code':
                  'return await tools.omni.delegate_task(${jsonEncode(input)});',
            },
          );
        };
        expect(
          await controller.submitComposer(id, 'isolated-parent-input'),
          isTrue,
          reason: notices.toString(),
        );
        await controller.drainBackgroundTasks();
        expect(delegated, isTrue, reason: '$available $notices');
        expect(approvals, hasLength(1), reason: '$notices');
        final child = controller.childrenOf(id).single;
        expect(child.presetId, worker.id);
        final session = controller.runtime.lookup(child.id)!;
        expect(
          session.lastStopReason,
          'end_turn',
          reason: '$notices ${session.error}',
        );
        expect(controller.runtime.lookup(id)!.lastStopReason, 'end_turn');
        expect(controller.selectedConversationId, id);
        final calls = provider.chatRequests;
        final workerCall = calls
            .where((r) => r.lastUserText == 'isolated-worker-input')
            .single;
        expect(workerCall.model, externalFirst ? 'test-b' : 'mock-model');
        expect(workerCall.userTexts, ['isolated-worker-input']);
        expect(jsonEncode(calls.last.messages), contains('MOCK_ACP_REPLY'));
        expect(provider.handlerError, isNull);
      },
      skip:
          executable == null ||
          Platform.environment['OMNI_DESKTOP_OPENCODE_E2E'] != '1',
      timeout: const Timeout(Duration(seconds: 95)),
    );
  }

  test(
    '从无项目草稿到真实 ACP 首轮，切换项目和重启都保持各自的模型、目录和历史',
    () async {
      Future<String> sendFirst(String text) async {
        controller.setDraft(controller.newChatDraftKey, text);
        final id = (await controller.materializeNewChat())!;
        expect(
          await controller.submitComposer(id, controller.draftFor(id)),
          isTrue,
          reason: notices.toString(),
        );
        expect(controller.runtime.lookup(id)!.lastStopReason, 'end_turn');
        expect(
          controller.messagesFor(id).where((item) => item.user == 1),
          hasLength(1),
        );
        expect(controller.draftFor(id), isEmpty);
        return id;
      }

      final project = await Directory('${dir.path}/project with spaces')
          .create();
      controller.beginNewChat(cwd: project.path, initialDraft: '项目里的未发草稿');
      controller.beginNewChat();
      await controller.selectModelForChat(profile.preset, 'test-b');
      controller.setNewChatPermission(DesktopPermissionPolicy.edits);
      await controller.flushAll();
      expect(store.loadConversations(), isEmpty);
      expect(controller.runtime.sessions, isEmpty);
      expect(provider.chatRequests, isEmpty);
      expect(Directory('${dir.path}/Scratch').existsSync(), isFalse);
      final first = await sendFirst('独立消息一');
      final record = controller.recordById(first)!;
      expect(record.projectless, isTrue);
      expect(record.permissionPolicy, DesktopPermissionPolicy.edits);
      expect(record.modelId, 'test-b');
      expect(record.cwd, startsWith('${dir.path}/Scratch/Chat-'));
      expect(record.sessionId, isNotNull);
      await File('${record.cwd}/local.txt').writeAsString('isolated');

      controller.beginNewChat(cwd: project.path);
      expect(controller.draftFor(controller.newChatDraftKey), '项目里的未发草稿');
      expect(controller.newChatPermission, DesktopPermissionPolicy.edits);
      await controller.selectModelForChat(profile.preset, 'test-a');
      final inProject = await sendFirst('项目消息');
      expect(controller.recordById(inProject)!.cwd, project.path);
      expect(controller.recordById(inProject)!.projectless, isFalse);
      controller.beginNewChat();
      final second = await sendFirst('独立消息二');
      final sibling = controller.recordById(second)!;
      expect(sibling.cwd, isNot(record.cwd));
      expect(sibling.sessionId, isNot(record.sessionId));
      expect(await File('${sibling.cwd}/local.txt').exists(), isFalse);
      expect(provider.chatRequests.map((r) => r.model), [
        'test-b',
        'test-a',
        'test-a',
      ]);
      expect(provider.chatRequests.last.userTexts.single, contains('独立消息二'));
      controller.beginNewChat();
      await close();
      controller = buildController();
      await controller.init(restoreSelectedSession: false);
      expect(controller.conversations, hasLength(3));
      expect(controller.selectedConversationId, isNull);
      expect(controller.newChatCwd, isNull);
      expect(controller.recordById(first)!.modelId, 'test-b');
      expect(controller.recordById(first)!.cwd, record.cwd);
      expect(controller.recordById(second)!.cwd, sibling.cwd);
      expect(controller.projects.single.cwd, project.path);
      expect(controller.runtime.sessions, isEmpty);
      expect(provider.chatRequests, hasLength(3));
    },
    skip: executable == null,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  final localPort = Platform.environment['OMNI_DESKTOP_LOCAL_INFERENCE_PORT'];
  if (localPort != null) {
    test('本地推理 · 发现模型并通过打包的 ACP 适配器恢复上一轮信息', () async {
      final port = int.parse(localPort);
      expect(port, inInclusiveRange(1024, 65535));
      expect(executable, isNotNull);
      final url = 'http://127.0.0.1:$port/v1';
      final ids = await service.fetchModels(
        api: DesktopWireApi.chat,
        baseUrl: url,
        key: '',
      );
      expect(ids, isNotEmpty);
      final local = DesktopProvider(
        id: 'provider-local-qa',
        name: '本机推理',
        api: DesktopWireApi.chat,
        baseUrl: url,
        models: [ids.first],
        revision: 1,
        contextSize: 16384,
        maxOutput: 256,
        tools: false,
      );
      await controller.saveProvider(local);
      final id = (await controller.createConversation(preset: local.preset))!;
      final workspace = controller.recordById(id)!.cwd;
      expect(controller.recordById(id)!.projectless, isTrue);
      expect(controller.projects, isEmpty);
      await File('$workspace/isolated.txt').writeAsString('first');
      final sibling = (await controller.createConversation(
        preset: local.preset,
        select: false,
      ))!;
      final other = controller.recordById(sibling)!.cwd;
      expect(other, isNot(workspace));
      expect(await File('$other/isolated.txt').exists(), isFalse);
      Future<String> ask(String prompt) async {
        final session = await controller.ensureSessionOpen(id);
        expect(
          session?.isReady,
          isTrue,
          reason: controller.openErrors.toString(),
        );
        expect(session!.currentModelId, ids.first);
        expect(
          await controller.sendMessage(id, prompt),
          isTrue,
          reason: notices.toString(),
        );
        expect(session.lastStopReason, 'end_turn', reason: session.error);
        final answer = DesktopHandoff.latestAnswer(session.messages);
        expect(answer, isNotNull);
        debugPrint(
          '本机模型 ${ids.first} · ${DesktopHandoff.clipped(answer!, 100)} · ${session.lastUsage}',
        );
        expect(answer, contains('5831'));
        return session.sessionId!;
      }

      final previous = await ask(
        'The project number is 5831. Repeat just the four digits.',
      );
      await close();
      controller = buildController();
      await controller.init(restoreSelectedSession: false);
      final current = await ask(
        'What was the project number? Answer with only the four digits.',
      );
      expect(current, previous);
      expect(controller.projects, isEmpty);
      expect(controller.recordById(id)!.cwd, workspace);
      expect(controller.recordById(sibling)!.cwd, other);
      expect(await File('$workspace/isolated.txt').readAsString(), 'first');
      expect(
        controller.messagesFor(id).where((m) => m.user == 1),
        hasLength(2),
      );
      expect(provider.chatRequests, isEmpty);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  test('密钥与地址绑定，模型列表和偏好不含密钥', () async {
    expect(await service.credential(profile), 'local-test-secret');
    final moved = DesktopProvider.fromJson({
      ...profile.toJson(),
      'baseUrl': 'https://example.com/v1',
    });
    await expectLater(service.credential(moved), throwsStateError);
    expect(
      jsonEncode(store.loadWorkbenchItems('providers')),
      isNot(contains('local-test-secret')),
    );
    expect(
      jsonEncode(profile.modelCatalog),
      isNot(contains('local-test-secret')),
    );
    expect(
      DesktopProvider.normalizeUrl(
        'https://example.com/v1/messages/',
        DesktopWireApi.anthropic,
      ),
      'https://example.com',
    );
    await controller.removeProvider(profile.id);
    expect(secrets.values, isEmpty);
  });

  test('工作区仅带入本项目技能，纯对话禁用工具、路径和项目指令，模式切换保留历史', () async {
    Future<void> skill(String base, String name, String description) async {
      final folder = await Directory('$base/.agents/skills/$name')
          .create(recursive: true);
      await File('${folder.path}/SKILL.md').writeAsString(
        '---\nname: $name\ndescription: $description\n---\nUse the local test data.',
      );
    }

    final workspace = await Directory('${dir.path}/demo').create();
    await File('${workspace.path}/AGENTS.md')
        .writeAsString('project-instructions-4615');
    await skill(
      dir.path,
      'outside-skill',
      'Do not share unrelated information.',
    );
    await skill(workspace.path, 'project-skill', 'Check the selected project.');
    for (var i = 0; i < 30; i++) {
      await skill(
        workspace.path,
        'large-$i',
        'Description of a project action. ' * 20,
      );
    }
    final id = (await controller.createConversation(cwd: workspace.path))!;
    expect(await controller.sendMessage(id, '第一个问题'), isTrue);
    final session = controller.runtime.lookup(id)!;
    expect(session.error, isNull);
    expect(
      session.commands.map((c) => c['name']),
      contains('skill:project-skill'),
    );
    final nativeId = session.sessionId;
    final first = provider.chatRequests.single;
    expect(first.body['tools'], isNotEmpty);
    expect(first.systemPrompt, contains('project-instructions-4615'));
    expect(first.systemPrompt, isNot(contains('outside-skill')));
    expect(first.systemPrompt!.length, lessThan(18000));
    expect(first.systemPrompt, contains('<available_skills>'));
    final chat = DesktopProvider.fromJson({
      ...profile.toJson(),
      'tools': false,
      'revision': 2,
      'contextSize': 8192,
      'maxOutput': 512,
    });
    controller.setPermissionPolicy(id, DesktopPermissionPolicy.allow);
    await controller.saveProvider(chat);
    expect(controller.providerFor(chat.id)?.tools, isFalse);
    expect(
      controller.recordById(id)!.permissionPolicy,
      DesktopPermissionPolicy.ask,
    );
    expect(await controller.sendMessage(id, '第二个问题'), isTrue);
    final restored = controller.runtime.lookup(id)!;
    expect(restored.sessionId, nativeId);
    expect(restored.error, isNull);
    expect(restored.commands.map((command) => command['name']), ['compact']);
    expect(restored.modes.single.id, 'on-request');
    expect(provider.chatRequests, hasLength(2));
    final second = provider.chatRequests.last;
    expect(second.body['tools'] ?? const [], isEmpty);
    expect(second.userTexts, containsAllInOrder(['第一个问题', '第二个问题']));
    expect(second.systemPrompt, isNot(contains(workspace.path)));
    expect(second.systemPrompt, isNot(contains('project-instructions-4615')));
    expect(second.systemPrompt, isNot(contains('<available_skills>')));
    expect(controller.messagesFor(id).where((m) => m.user == 1), hasLength(2));

    await controller.saveProvider(
      DesktopProvider.fromJson({...profile.toJson(), 'revision': 3}),
    );
    expect(await controller.sendMessage(id, '第三个问题'), isTrue);
    final enabled = controller.runtime.lookup(id)!;
    expect(enabled.sessionId, nativeId);
    expect(enabled.permissionPolicy, DesktopPermissionPolicy.ask);
    expect(
      enabled.commands.map((c) => c['name']),
      contains('skill:project-skill'),
    );
    expect(provider.chatRequests, hasLength(3));
    final third = provider.chatRequests.last;
    expect(third.body['tools'], isNotEmpty);
    expect(third.systemPrompt, contains('project-instructions-4615'));
    expect(third.userTexts, containsAllInOrder(['第一个问题', '第二个问题', '第三个问题']));
  }, skip: executable == null);

  test('超过模型窗口时显示可执行的提示，不重放请求或泄露服务返回内容', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) async {
      await request.drain<void>();
      requests++;
      request.response.statusCode = HttpStatus.badRequest;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'error': {
            'message': 'request (42917 tokens) exceeds the available context size (16384 tokens) private-detail',
            'code': 'context_length_exceeded',
          },
        }),
      );
      await request.response.close();
    });
    try {
      final local = DesktopProvider.fromJson({
        ...profile.toJson(),
        'id': 'provider-overflow',
        'baseUrl': 'http://127.0.0.1:${server.port}/v1',
        'hasCredential': false,
        'contextSize': 16384,
      });
      await controller.saveProvider(local);
      final id = (await controller.createConversation(
        cwd: dir.path,
        preset: local.preset,
      ))!;
      await controller.sendMessage(id, '测试模型限制');
      expect(requests, 1);
      final session = controller.runtime.lookup(id)!;
      expect(session.error, contains('上下文上限'));
      expect(session.error, isNot(contains('private-detail')));
      expect(session.busy, isFalse);
      expect(
        controller.messagesFor(id).where((m) => m.user == 1),
        hasLength(1),
      );
    } finally {
      await server.close(force: true);
    }
  }, skip: executable == null);

  test('首条 API 消息后台命名一次，标题请求不带项目、工具、附件或后续消息', () async {
    final file = File('${dir.path}/private.txt')
      ..writeAsStringSync('file-body-not-for-title');
    final id = (await controller.createConversation(
      cwd: dir.path,
      modelId: 'test-b',
    ))!;
    controller.addAttachmentPath(id, file.path);
    expect(await controller.sendMessage(id, '整理购物清单'), isTrue);
    expect(await controller.sendMessage(id, '只买蔬菜'), isTrue);
    await controller.drainBackgroundTasks();
    await controller.drainBackgroundWrites();
    expect(provider.chatRequests, hasLength(2));
    final naming = provider.titleRequests.single;
    expect(naming.model, 'test-b');
    expect(naming.body['tools'] ?? const [], isEmpty);
    expect(naming.userTexts.single, contains('整理购物清单'));
    expect(naming.userTexts.single, isNot(contains('只买蔬菜')));
    expect(naming.userTexts.single, isNot(contains(file.path)));
    expect(naming.userTexts.single, isNot(contains('file-body-not-for-title')));
    expect(naming.systemPrompt, isNot(contains(dir.path)));
    expect(
      store.loadConversations().single.title,
      MockOpenCodeProvider.titleReply,
    );
    expect(
      controller.messagesFor(id).where((item) => item.user == 1),
      hasLength(2),
    );
    expect(controller.runtime.sessions.keys, [id]);
    // The import list excludes the current session.
    expect(await controller.runtime.listSessions(id, dir.path), isEmpty);

    controller.setGenerateApiTitles(false);
    final second = (await controller.createConversation(cwd: dir.path))!;
    expect(await controller.sendMessage(second, '本地标题'), isTrue);
    await controller.drainBackgroundTasks();
    expect(controller.recordById(second)!.title, '本地标题');
    expect(provider.titleRequests, hasLength(1));
  }, skip: executable == null);

  test('提供商握手不计费，主动测试仅发送测试消息给选定模型', () async {
    final id = (await controller.createConversation(cwd: dir.path))!;
    controller.setDraft(id, '不要发送给测试模型');
    final handshake = await controller.checkProvider(profile.preset, dir.path);
    expect(handshake.models, 2);
    expect(provider.chatRequests, isEmpty);
    await controller.testProviderModel(profile, 'test-b');
    final request = provider.chatRequests.single;
    expect(request.model, 'test-b');
    expect(request.lastUserText, contains('Reply with just OK'));
    expect(request.lastUserText, isNot(contains('不要发送')));
    expect(controller.conversations, hasLength(1));
    expect(controller.draftFor(id), '不要发送给测试模型');
    expect(controller.messagesFor(id), isEmpty);
    expect(controller.runtime.sessions, isEmpty);
  }, skip: executable == null);

  test('API 模型列表使用真实 HTTP，拒绝重定向', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final observed = <String?>[];
      final urls = <String>[];
      server.listen((request) async {
        observed.add(
          request.headers.value('authorization') ??
              request.headers.value('x-api-key'),
        );
        urls.add(request.uri.path);
        if (request.uri.path.startsWith('/moved')) {
          request.response.statusCode = 302;
          request.response.headers.set('location', '/redirect');
        } else {
          request.response.write(
            jsonEncode({
              'data': [
                {'id': 'z'},
                {'id': 'a'},
                {'id': 'z'},
              ],
            }),
          );
        }
        await request.response.close();
      });
      final root = 'http://127.0.0.1:${server.port}';
      for (final api in DesktopWireApi.values) {
        expect(
          await service.fetchModels(api: api, baseUrl: '$root/v1', key: 'k'),
          ['a', 'z'],
        );
      }
      await expectLater(
        service.fetchModels(
          api: DesktopWireApi.chat,
          baseUrl: '$root/moved',
          key: 'k',
        ),
        throwsStateError,
      );
      expect(observed, ['Bearer k', 'Bearer k', 'k', 'Bearer k']);
      expect(urls, ['/v1/models', '/v1/models', '/v1/models', '/moved/models']);
    } finally {
      await server.close(force: true);
    }
  });

  test('子进程仅有模型范围内临时授权，密钥仅发往预设地址，进程结束后授权失效', () async {
    final endpoint = await LocalSseProvider.start();
    final scoped = DesktopProvider.fromJson({
      ...profile.toJson(),
      'baseUrl': '${endpoint.address}/v1',
      'api': 'responses',
    });
    await service.saveCredential(scoped, 'private-key');
    final launch = await service.launch(scoped, null);
    final client = _LocalClient().createHttpClient(null);
    final base = launch.environment['OMNIBOT_PI_PROVIDER_BASE_URL']!;
    final grant = launch.environment['OMNIBOT_PI_API_KEY']!;
    final catalog = File(launch.environment['OMNIBOT_PI_MODELS_PATH']!);
    Future<int> request(
      String path,
      String model,
      String auth, {
      bool browser = false,
    }) async {
      final action = await client.postUrl(Uri.parse('$base$path'));
      action.headers.contentType = ContentType.json;
      action.headers.set('authorization', 'Bearer $auth');
      if (browser) action.headers.set('origin', 'http://localhost');
      action.write(jsonEncode({'model': model, 'stream': true}));
      final response = await action.close();
      await response.drain<void>();
      return response.statusCode;
    }

    try {
      expect(jsonEncode(launch.environment), isNot(contains('private-key')));
      expect(await catalog.readAsString(), isNot(contains(grant)));
      expect(await request('/responses', 'test-a', 'wrong'), 403);
      expect(await request('/models', 'test-a', grant), 403);
      expect(await request('/responses', 'test-a', grant, browser: true), 403);
      expect(await request('/responses', 'test-c', grant), 400);
      expect(endpoint.requests, isEmpty);
      expect(await request('/responses', 'test-a', grant), 200);
      expect(endpoint.requests.single.auth, 'Bearer private-key');
      await launch.close();
      expect(await catalog.exists(), isFalse);
      await expectLater(
        request('/responses', 'test-a', grant),
        throwsA(isA<IOException>()),
      );
    } finally {
      client.close(force: true);
      await endpoint.close();
      await launch.close();
    }
  }, skip: executable == null);

  for (final api in [DesktopWireApi.responses, DesktopWireApi.anthropic]) {
    test(
      '真实 Pi · ${api.label} 流式对话，切换提供商交接，再恢复原会话',
      () async {
        final endpoint = await LocalSseProvider.start();
        addTearDown(endpoint.close);
        final second = DesktopProvider(
          id: DesktopProvider.newId(),
          name: api.name,
          api: api,
          baseUrl: api == DesktopWireApi.responses
              ? '${endpoint.address}/v1'
              : endpoint.address,
          models: const ['test-c'],
          revision: 1,
          hasCredential: true,
        );
        await controller.saveProvider(second, key: 'second-key');
        final id = (await controller.createConversation(cwd: dir.path))!;
        expect(await controller.sendMessage(id, '交给其他提供商之前'), isTrue);
        final original = controller.recordById(id)!.sessionId;
        expect(
          await controller.updateConversationPreset(id, second.preset),
          isTrue,
          reason: notices.toString(),
        );
        expect(
          await controller.sendMessage(id, '请继续'),
          isTrue,
          reason: notices.toString(),
        );
        final session = controller.runtime.lookup(id)!;
        expect(session.error, isNull, reason: notices.toString());
        expect(
          DesktopHandoff.latestAnswer(session.messages),
          contains(LocalSseProvider.answer),
        );
        final req = endpoint.requests.single;
        expect(
          req.auth,
          api == DesktopWireApi.responses ? 'Bearer second-key' : 'second-key',
        );
        expect(req.body['model'], 'test-c');
        expect(jsonEncode(req.body), contains('交给其他提供商之前'));
        expect(jsonEncode(req.body), contains('请继续'));
        expect(
          await controller.updateConversationPreset(id, profile.preset),
          isTrue,
          reason: notices.toString(),
        );
        expect(await controller.sendMessage(id, '回到第一个提供商'), isTrue);
        expect(
          controller.recordById(id)!.sessionId,
          original,
          reason: notices.toString(),
        );
        expect(
          provider.chatRequests.last.userTexts.last,
          contains(LocalSseProvider.answer),
        );
        expect(
          provider.chatRequests.last.userTexts.last,
          isNot(contains('交给其他提供商之前')),
        );
        expect(
          controller.messagesFor(id).where((m) => m.user == 1),
          hasLength(3),
        );
      },
      timeout: const Timeout(Duration(minutes: 1)),
      skip: executable == null,
    );
  }

  test('配对桥接经真实 WebSocket 启动已配置的 Pi，回复中不含密钥', () async {
    const token = 'test-only-bridge-token';
    final bridge = BridgeServer(
      token: token,
      cwd: dir.path,
      executable: profile.preset.executable,
      args: const [],
      spawnAgent: (_, _, cwd) =>
          service.startBridgeAgent(profile, 'test-b', cwd),
    );
    await bridge.start();
    final client = _LocalClient().createHttpClient(null);
    final socket = await WebSocket.connect(
      'ws://127.0.0.1:${bridge.port}/codex',
      customClient: client,
    );
    final frames = StreamIterator(socket);
    final updates = <String>[];
    Future<Map<String, dynamic>> next() async {
      expect(
        await frames.moveNext().timeout(const Duration(seconds: 8)),
        isTrue,
      );
      expect(frames.current, isNot(contains('local-test-secret')));
      return jsonDecode(frames.current as String) as Map<String, dynamic>;
    }

    Future<Map<String, dynamic>> rpc(
      int id,
      String method,
      Map<String, dynamic> params,
    ) async {
      socket.add(
        jsonEncode({
          'type': 'stdin',
          'line': jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'method': method,
            'params': params,
          }),
        }),
      );
      while (true) {
        final envelope = await next();
        if (envelope['type'] != 'stdout') continue;
        final response =
            jsonDecode(envelope['line'] as String) as Map<String, dynamic>;
        if (response['id'] == id) {
          expect(response['error'], isNull);
          return response['result'] as Map<String, dynamic>;
        }
        if (response['method'] == 'session/update') {
          final update = response['params']['update'];
          if (update['sessionUpdate'] == 'agent_message_chunk') {
            updates.add(update['content']['text'] as String);
          }
        }
      }
    }

    try {
      socket.add(jsonEncode({'type': 'hello', 'token': token}));
      expect((await next())['ok'], isTrue);
      await rpc(1, 'initialize', {
        'protocolVersion': 1,
        'clientCapabilities': {},
      });
      final created = await rpc(2, 'session/new', {
        'cwd': '/elsewhere',
        'mcpServers': [],
      });
      final result = await rpc(3, 'session/prompt', {
        'sessionId': created['sessionId'],
        'prompt': [
          {'type': 'text', 'text': '来自手机的测试'},
        ],
      });
      expect(result['stopReason'], 'end_turn');
      expect(updates.join(), contains('MOCK_ACP_REPLY'));
      expect(provider.chatRequests.single.model, 'test-b');
      expect(provider.chatRequests.single.lastUserText, contains('来自手机的测试'));
    } finally {
      await frames.cancel();
      await socket.close();
      await bridge.stop();
      client.close(force: true);
    }
  }, skip: executable == null);

  test(
    '真实 Pi 读取文本附件，审批后写文件、记录本轮变化，再经 MCP 派发子任务',
    () async {
      final repo = await Directory('${dir.path}/workspace').create();
      Future<void> git(List<String> args) async {
        final result = await Process.run(
          '/usr/bin/git',
          args,
          workingDirectory: repo.path,
          environment: {
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_CONFIG_GLOBAL': '/dev/null',
          },
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      final id = (await controller.createConversation(cwd: repo.path))!;
      final file = await File('${repo.path}/note.txt')
          .writeAsString('attachment-contents');
      await git(['init', '-b', 'main']);
      await git(['add', 'note.txt']);
      await git([
        '-c',
        'user.name=Local',
        '-c',
        'user.email=test@example.invalid',
        'commit',
        '-m',
        'seed',
      ]);
      final output = File('${repo.path}/result.txt');
      final session = await controller.ensureSessionOpen(id);
      expect(session?.isReady, isTrue, reason: '${controller.openErrors}');
      final permissions = <String>[];
      final seen = <String>{};
      void approve() {
        final request = session?.permission;
        if (request == null ||
            !seen.add(request.requestId ?? request.toolCallId!)) {
          return;
        }
        permissions.add(request.toolTitle ?? '');
        final allow = request.options.firstWhere(
          (option) => option.kind == 'allow_once',
        );
        controller.replyPermission(id, allow.optionId);
      }

      controller.addListener(approve);
      controller.confirmAgentAction = (parent, question, details) async =>
          parent == id;
      final available = <String>[];
      provider.toolRequest = (request) {
        if (provider.requests.length == 1) {
          available.addAll(
            (request.body['tools'] as List).map(
              (v) => v['function']['name'].toString(),
            ),
          );
          return (
            name: 'write',
            input: {'path': 'result.txt', 'content': 'approved modification'},
          );
        }
        if (provider.requests.length == 2) {
          final delegate = available
              .where((v) => v.endsWith('delegate_task'))
              .firstOrNull;
          if (delegate != null) {
            return (
              name: delegate,
              input: {
                'task': 'child test',
                'title': 'worker',
                'mode': 'wait',
                'target': {'model': 'test-b', 'options': []},
              },
            );
          }
        }
        return null;
      };
      controller.addAttachmentPath(id, file.path);
      expect(
        await controller.submitComposer(id, 'parent test'),
        isTrue,
        reason: notices.toString(),
      );
      controller.removeListener(approve);
      expect(session!.error, isNull);
      expect(
        provider.chatRequests.first.lastUserText,
        contains('attachment-contents'),
      );
      expect(permissions, isNotEmpty);
      expect(await output.readAsString(), 'approved modification');
      final user = controller.messagesFor(id).singleWhere((m) => m.user == 1);
      expect(
        user.content?['desktopChangedFiles'],
        1,
        reason: notices.toString(),
      );
      final changes = await store.turnChanges(id, user.id);
      expect(changes!.files['result.txt']?.after, 'approved modification');
      expect(changes.files['result.txt']?.before, isNull);
      expect(
        jsonEncode(user.toJson()),
        isNot(contains('approved modification')),
      );
      await controller.flushAll();
      final reopened = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: '${dir.path}/history',
      );
      expect((await reopened.turnChanges(id, user.id))?.files, changes.files);
      final history = await reopened.loadMessages(id);
      expect(
        history.singleWhere((m) => m.user == 1).content?['desktopChangedFiles'],
        1,
      );
      expect(
        available.any((v) => v.endsWith('delegate_task')),
        isTrue,
        reason: 'available tools $available',
      );
      expect(
        controller.childrenOf(id),
        hasLength(1),
        reason: '$notices ${provider.chatRequests.last.messages.last}',
      );
      await controller.drainBackgroundTasks();
      final child = controller.childrenOf(id).single;
      expect(child.modelId, 'test-b');
      expect(controller.resultFor(child.id), contains('child test'));
      expect(controller.selectedConversationId, id);
      expect(
        controller.messagesFor(id).where((m) => m.user == 1),
        hasLength(1),
      );
      await controller.deleteConversation(id);
      expect(await store.turnChanges(id, user.id), isNull);
      expect(await output.exists(), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 1)),
    skip: executable == null ? '设置 OMNI_DESKTOP_PI_BIN 运行本机适配器' : false,
  );

  final adapterDir = Platform.environment['OMNI_DESKTOP_ADAPTERS_DIR'];
  test(
    '真实 Pi 经 MCP 调用另一 ACP 提供商，异步唤醒一次并保留父会话草稿',
    () async {
      final endpoint = await LocalSseProvider.start();
      addTearDown(endpoint.close);
      final home = await dir.resolveSymbolicLinks();
      final launcher = AgentCliPreset(
        id: 'isolated-worker',
        name: 'Local Worker',
        executable: '/usr/bin/env',
        args: [
          '-i',
          'HOME=$home',
          'TMPDIR=$home',
          'USER=test',
          'LANG=en_US.UTF-8',
          'PATH=${desktopAgentSearchDirectories().join(':')}',
          'CLAUDE_CONFIG_DIR=$home/.claude',
          'ANTHROPIC_API_KEY=local-only-test-key',
          'ANTHROPIC_BASE_URL=${endpoint.address}',
          'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1',
          'DISABLE_AUTOUPDATER=1',
          'HTTP_PROXY=http://127.0.0.1:1',
          'HTTPS_PROXY=http://127.0.0.1:1',
          'NO_PROXY=localhost,127.0.0.1',
          '$adapterDir/claude-agent-acp',
        ],
      );
      await controller.saveAgentLauncher(launcher);
      final id = (await controller.createConversation(
        preset: controller.presetById(profile.id),
      ))!;
      final session = await controller.ensureSessionOpen(id);
      expect(session?.isReady, isTrue, reason: '${controller.openErrors}');
      final seen = <String>{};
      void approve() {
        final p = session?.permission;
        if (p == null || !seen.add(p.requestId ?? p.toolCallId!)) return;
        controller.replyPermission(
          id,
          p.options.firstWhere((o) => o.kind == 'allow_once').optionId,
        );
      }

      controller.addListener(approve);
      controller.confirmAgentAction = (owner, title, details) async =>
          owner == id && details.contains('Local Worker');
      var delegated = false;
      provider.toolRequest = (request) {
        if (delegated) return null;
        final tools = (request.body['tools'] as List).map(
          (v) => v['function']['name'].toString(),
        );
        final name = tools
            .where((t) => t.endsWith('delegate_task'))
            .firstOrNull;
        if (name == null) return null;
        delegated = true;
        return (
          name: name,
          input: {
            'task': 'worker-only-input',
            'clientRequestId': 'unit-001',
            'target': jsonEncode({'providerInstanceId': launcher.id}),
          },
        );
      };
      expect(
        await controller.submitComposer(id, 'parent-only-input'),
        isTrue,
        reason: '$notices',
      );
      controller.setDraft(id, '未发草稿');
      await controller.drainBackgroundTasks();
      controller.removeListener(approve);
      expect(delegated, isTrue);
      expect(
        controller.childrenOf(id),
        hasLength(1),
        reason: '$notices ${provider.chatRequests.last.messages.last}',
      );
      final child = controller.childrenOf(id).single;
      expect(child.presetId, launcher.id);
      expect(child.cwd, controller.recordById(id)!.cwd);
      expect(
        controller.resultFor(child.id),
        contains(LocalSseProvider.answer),
        reason: '$notices ${controller.openErrors}',
      );
      expect(
        endpoint.requests.any(
          (r) => jsonEncode(r.body).contains('worker-only-input'),
        ),
        isTrue,
      );
      expect(
        endpoint.requests.any(
          (r) => jsonEncode(r.body).contains('parent-only-input'),
        ),
        isFalse,
      );
      expect(
        controller.messagesFor(id).where((m) => m.user == 1),
        hasLength(2),
      );
      expect(
        provider.chatRequests.where(
          (r) => r.lastUserText?.contains(LocalSseProvider.answer) == true,
        ),
        hasLength(1),
      );
      expect(controller.draftFor(id), '未发草稿');
      expect(controller.selectedConversationId, id);
    },
    timeout: const Timeout(Duration(minutes: 1)),
    skip: executable == null || adapterDir == null,
  );

  test(
    '真实本机时钟唤醒任务，在独立工作树执行指定模型，记录结果且只发送一次',
    () async {
      final repo = await Directory('${dir.path}/测试项目').create();
      Future<String> git(List<String> args, {String? cwd}) async {
        final result = await Process.run(
          '/usr/bin/git',
          args,
          workingDirectory: cwd ?? repo.path,
          environment: {
            'GIT_CONFIG_NOSYSTEM': '1',
            'GIT_CONFIG_GLOBAL': '/dev/null',
          },
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
        return result.stdout.toString().trim();
      }

      await git(['init', '-b', 'main']);
      await File('${repo.path}/README.md').writeAsString('test');
      await git(['add', 'README.md']);
      await git([
        '-c',
        'user.name=Local',
        '-c',
        'user.email=test@example.invalid',
        'commit',
        '-m',
        'init',
      ]);
      await File('${repo.path}/README.md').writeAsString('unsaved');
      final parent = (await controller.createConversation(cwd: repo.path))!;
      final ready = Completer<DesktopScheduleRun>();
      void check() {
        final run = controller.scheduleById('timer')?.latest;
        if (!ready.isCompleted && run != null && !run.status.pending) {
          ready.complete(run);
        }
      }

      controller.addListener(check);
      await controller.saveSchedule(
        DesktopSchedule(
          id: 'timer',
          title: '查看工作树',
          cwd: repo.path,
          prompt: '仅回复定时任务已完成',
          worktree: true,
          presetId: profile.id,
          modelId: 'test-b',
          destination: DesktopDestination.separate,
          timing: DesktopTiming(
            repeat: DesktopRepeat.once,
            start: DateTime.now().add(const Duration(milliseconds: 950)),
          ),
        ),
      );
      expect(provider.chatRequests, isEmpty);
      final run = await ready.future.timeout(const Duration(seconds: 40));
      controller.removeListener(check);
      expect(
        run.status,
        DesktopRunStatus.succeeded,
        reason: '${run.detail} $notices',
      );
      await controller.drainBackgroundTasks();
      final child = controller.recordById(run.conversationId)!;
      expect(child.thread.kind, DesktopThreadKind.scheduled);
      expect(child.cwd, isNot(repo.path));
      expect(await File('${child.cwd}/README.md').readAsString(), 'test');
      expect(
        await git(['branch', '--show-current'], cwd: child.cwd),
        child.thread.branch,
      );
      expect(controller.selectedConversationId, parent);
      expect(controller.resultFor(child.id), contains('MOCK_ACP_REPLY #1'));
      await controller.runDueSchedules();
      expect(controller.scheduleById('timer')!.enabled, isFalse);
      expect(provider.chatRequests.single.model, 'test-b');
      expect(
        provider.chatRequests.single.userTexts.single,
        contains('仅回复定时任务已完成'),
      );
    },
    timeout: const Timeout(Duration(minutes: 1)),
    skip: executable == null ? '设置 OMNI_DESKTOP_PI_BIN 运行本机适配器' : false,
  );

  test('打包的 Pi 在原生阈值自动压缩，重启仅恢复一次且延续原会话', () async {
    provider.chatReply = (n) => (
      text: n == 3 ? '原生压缩保留的目标' : '回复 $n',
      inputTokens: [86000, 114000, 3000, 26000][n - 1],
    );
    final id = (await controller.createConversation(cwd: dir.path))!;
    final session = (await controller.ensureSessionOpen(id))!;
    final native = session.sessionId;
    expect(controller.backgroundCompactionEnabled(id), isFalse);
    final original = '最早目标 ${'abcd' * 18000}';
    final recent = '保留的最近一轮 ${'abcd' * 21000}';
    expect(await controller.sendMessage(id, original), isTrue);
    expect(session.autoCompactThreshold, 111616);
    expect(provider.chatRequests, hasLength(1));
    expect(await controller.sendMessage(id, recent), isTrue);
    expect(session.error, isNull);
    expect(session.sessionId, native);
    expect(session.messages.where((m) => m.user == 1), hasLength(2));
    expect(provider.chatRequests, hasLength(3));
    final card = session.lastCompaction!;
    expect(card.cardData?['status'], 'success');
    expect(card.cardData?['summary'], contains('原生压缩保留的目标'));
    expect(controller.recordById(id)!.thread.lastCompactionId, card.id);
    expect(session.contextUsed, inInclusiveRange(20000, 30000));
    expect(controller.recordById(id)!.thread.usage.used, session.contextUsed);
    await close();
    controller = buildController();
    await controller.init(restoreSelectedSession: false);
    final resumed = (await controller.ensureSessionOpen(id))!;
    expect(resumed.sessionId, native);
    expect(resumed.messages.where((m) => m.id == card.id), hasLength(1));
    expect(await controller.sendMessage(id, '下一步'), isTrue);
    expect(resumed.error, isNull);
    expect(provider.chatRequests, hasLength(4));
    final users = provider.chatRequests.last.userTexts;
    expect(users, [contains('原生压缩保留的目标'), recent, '下一步']);
    expect(users.first, isNot(contains('最早目标')));
    expect(resumed.messages.where((m) => m.user == 1).map((m) => m.text), [
      '下一步',
      recent,
      original,
    ]);
  }, skip: executable == null);

  test('Pi 在短会话中保留原生压缩限制，无额外模型请求或历史丢失', () async {
    final id = (await controller.createConversation(cwd: dir.path))!;
    final session = (await controller.ensureSessionOpen(id))!;
    final native = session.sessionId;
    expect(controller.supportsBackgroundCompaction(id), isTrue);
    await controller.setAutoCompact(id, true);
    expect(controller.recordById(id)!.thread.autoCompact, isTrue);
    expect(
      session.configOptions.singleWhere(
        (o) => o['id'] == 'background_compaction',
      )['currentValue'],
      'on',
    );
    await controller.setAutoCompact(id, false);
    expect(
      session.configOptions.singleWhere(
        (o) => o['id'] == 'background_compaction',
      )['currentValue'],
      'off',
    );
    expect(await controller.sendMessage(id, '记住这个条件'), isTrue);
    expect(await controller.submitComposer(id, '/compact'), isFalse);
    expect(provider.chatRequests, hasLength(1));
    expect(session.error, contains('当前会话较短'));
    expect(
      session.messages
          .singleWhere((m) => m.cardData?['toolType'] == 'status')
          .cardData?['summary'],
      session.error,
    );
    expect(session.lastCompaction, isNull);
    expect(
      session.messages
          .where((m) => m.cardData?['toolType'] == 'compaction')
          .single
          .cardData?['status'],
      'failed',
    );
    expect(await controller.sendMessage(id, '继续'), isTrue);
    expect(session.sessionId, native);
    expect(provider.chatRequests.last.userTexts, ['记住这个条件', '继续']);
  }, skip: executable == null);

  test(
    '打包的 Pi 通过标准 ACP 启动、切模型、流式发送、重载和压缩',
    () async {
      final id = (await controller.createConversation(cwd: dir.path))!;
      final session = await controller.ensureSessionOpen(id);
      expect(controller.openErrors[id], isNull);
      expect(session?.isReady, isTrue, reason: session?.error);
      expect(session!.currentModeId, 'on-request');
      expect(
        (controller.configFor(id)['configOptions'] as List).where(
          (value) => value['category'] == 'mode',
        ),
        isEmpty,
      );
      expect(await controller.setMode(id, 'full-access'), isFalse);
      expect(controller.modelOptionsFor(id).map((m) => m.id), [
        'test-a',
        'test-b',
      ]);
      expect(
        await controller.sendMessage(id, '第一条真实请求'),
        isTrue,
        reason: notices.toString(),
      );
      expect(session.error, isNull, reason: notices.toString());
      expect(session.lastStopReason, 'end_turn');
      expect(
        DesktopHandoff.latestAnswer(session.messages),
        contains('MOCK_ACP_REPLY #1'),
      );
      expect(
        await controller.setModel(id, 'test-b'),
        isTrue,
        reason: notices.toString(),
      );
      // The loopback provider echoes the question. Keep the last turn above
      // the SDK's native 20k retention cut, split evenly across both roles.
      final recent = '第二条 ${'abcd' * 11000}';
      expect(await controller.sendMessage(id, recent), isTrue);
      expect(session.error, isNull);
      expect(provider.chatRequests.map((r) => r.model), ['test-a', 'test-b']);
      expect(session.messages.where((m) => m.user == 1), hasLength(2));
      final native = session.sessionId;
      await close();
      controller = buildController();
      await controller.init(restoreSelectedSession: false);
      final restored = await controller.ensureSessionOpen(id);
      expect(
        restored?.sessionId,
        native,
        reason: controller.openErrors.toString(),
      );
      expect(restored!.currentModelId, 'test-b');
      expect(restored.messages.where((m) => m.user == 1), hasLength(2));
      expect(
        await controller.compactContext(id),
        isTrue,
        reason: '$notices ${restored.error}',
      );
      expect(controller.recordById(id)!.sessionId, native);
      expect(restored.lastCompaction?.cardData?['status'], 'success');
      expect(
        restored.lastCompaction?.cardData?['summary'],
        contains('MOCK_ACP_REPLY #3'),
      );
      expect(
        controller.messagesFor(id).firstWhere((m) => m.user == 1).text,
        '/compact',
      );
      expect(
        controller.messagesFor(id).where((m) => m.user == 1),
        hasLength(3),
      );
      expect(
        await controller.sendMessage(id, '继续'),
        isTrue,
        reason: notices.toString(),
      );
      expect(controller.runtime.lookup(id)!.error, isNull);
      expect(controller.runtime.lookup(id)!.sessionId, native);
      expect(provider.chatRequests, hasLength(4));
      final after = jsonEncode(provider.chatRequests.last.messages);
      expect(after, contains('MOCK_ACP_REPLY #3'));
      // This fixture echoes its entire summary input. The retired user turn
      // must exist only inside that summary, never as a live history row.
      expect(provider.chatRequests.last.userTexts, [
        allOf(
          contains('<summary>'),
          contains('第一条真实请求'),
          contains('</summary>'),
        ),
        recent,
        '继续',
      ]);
      expect(after, isNot(contains('/compact')));
      expect(provider.chatRequests.last.userTexts.last, contains('继续'));
      expect(controller.recordById(id)!.thread.pendingContext, isEmpty);
      expect(
        controller.messagesFor(id).firstWhere((m) => m.user == 1).text,
        '继续',
      );
      expect(
        await controller.importSession(id, {
          'sessionId': native,
          'cwd': dir.path,
        }),
        id,
      );
      // The picker excludes the active native session.
      await controller.resetContext(id, carryHistory: false);
      expect(
        (await controller.nativeSessions(id)).map((v) => v['sessionId']),
        contains(native),
      );
      final source = (await controller.nativeSessions(id))
          .firstWhere((e) => e['sessionId'] == native);
      final imported = (await controller.importSession(id, source))!;
      expect(imported, isNot(id));
      expect(
        controller.messagesFor(imported).where((m) => m.user == 1),
        hasLength(3),
      );
      expect(
        controller
            .messagesFor(imported)
            .where((m) => m.user == 2 && m.type == 1),
        hasLength(3),
      );
      expect(
        controller
            .messagesFor(imported)
            .where((m) => m.cardData?['toolType'] == 'compaction'),
        hasLength(1),
      );
      expect(controller.runtime.lookup(imported)!.busy, isFalse);
      await controller.closeSession(imported);
      await controller.ensureSessionOpen(imported);
      expect(
        controller.messagesFor(imported).where((m) => m.user == 1),
        hasLength(3),
      );
      expect(provider.chatRequests, hasLength(4));
      expect(provider.handlerError, isNull);
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: executable == null ? '设置 OMNI_DESKTOP_PI_BIN 运行本机适配器' : false,
  );
}
