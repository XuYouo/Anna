import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';
import 'package:ui/theme/app_theme_mode.dart';
import 'package:ui/theme/app_theme.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/tools/desktop_mcp.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';

import 'fake_desktop_runtime.dart';

void main() {
  setUp(() => LegacyTextLocalizer.setResolvedLocale(const Locale('zh')));
  tearDown(() => LegacyTextLocalizer.clearResolvedLocale());

  late MemoryDesktopKeyValueBackend backend;
  late DesktopLocalStore store;
  late Directory historyDir;
  late FakeDesktopRuntime runtime;
  late DesktopWorkbenchController controller;

  setUp(() async {
    historyDir = await Directory.systemTemp.createTemp('omni_ctrl_history_');
    backend = MemoryDesktopKeyValueBackend();
    store = DesktopLocalStore(backend, historyDirectoryPath: historyDir.path);
    runtime = FakeDesktopRuntime();
    controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      phoneBridge: null,
      scratchDirectory: '${historyDir.path}/Scratch',
      pickDirectory: () async => '/Users/test/project-alpha',
      pickFiles: () async => [DesktopAttachment.fromPath('/Users/test/a.png')],
    );
  });

  tearDown(() async {
    controller.dispose();
    await controller.drainBackgroundWrites();
    await store.historyStore.flushPendingWrites();
    if (historyDir.existsSync()) {
      await historyDir.delete(recursive: true);
    }
  });

  test('打开目录和反复新建保留空白页，不生成历史、独立目录或 ACP 会话', () async {
    await controller.init(restoreSelectedSession: false);
    final path = await controller.openDirectoryFlow();
    expect(path, '/Users/test/project-alpha');
    expect(controller.projects.single.name, 'project-alpha');
    for (var i = 0; i < 3; i++) {
      controller.beginNewChat(cwd: path);
      expect(controller.newChatCwd, path);
      controller.setDraft(controller.newChatDraftKey, '  ');
      expect(await controller.materializeNewChat(), isNull);
      controller.beginNewChat();
      expect(controller.newChatCwd, isNull);
      expect(await controller.materializeNewChat(), isNull);
    }
    await controller.drainBackgroundWrites();
    expect(controller.selectedConversationId, isNull);
    expect(store.loadConversations(), isEmpty);
    expect(controller.conversations, isEmpty);
    expect(Directory(controller.scratchDirectory!).existsSync(), isFalse);
    expect(runtime.openCalls, isEmpty);
  });

  test('不同入口保留各自的草稿，选择项目时合并输入，提交只转移一次', () async {
    await controller.init(restoreSelectedSession: false);
    final path = (await controller.openDirectoryFlow())!;
    controller.beginNewChat(cwd: path, initialDraft: '项目草稿');
    final projectKey = controller.newChatDraftKey;
    await controller.pickAndAddAttachments(projectKey);
    controller.beginNewChat(initialDraft: '独立草稿');
    final scratchKey = controller.newChatDraftKey;
    await controller.pickAndAddAttachments(scratchKey);
    expect(controller.wouldMergeNewChatDraft(path), isTrue);
    controller.beginNewChat(cwd: path, carryInput: true);
    expect(controller.draftFor(projectKey), '项目草稿\n独立草稿');
    expect(controller.attachmentsFor(projectKey), hasLength(1));
    expect(controller.draftFor(scratchKey), isEmpty);
    expect(controller.attachmentsFor(scratchKey), isEmpty);
    controller.setNewChatPermission(DesktopPermissionPolicy.edits);
    final id = (await controller.materializeNewChat())!;
    expect(await controller.materializeNewChat(), isNull);
    expect(controller.conversations.single.cwd, path);
    expect(
      controller.selectedConversation!.permissionPolicy,
      DesktopPermissionPolicy.edits,
    );
    expect(controller.draftFor(id), '项目草稿\n独立草稿');
    expect(controller.attachmentsFor(id), hasLength(1));
    expect(controller.draftFor(projectKey), isEmpty);
    expect(controller.attachmentsFor(projectKey), isEmpty);
    controller.beginNewChat();
    expect(controller.newChatPermission, DesktopPermissionPolicy.edits);
    expect(controller.defaultPermissionPolicy, DesktopPermissionPolicy.edits);
    expect(controller.newChatCwd, isNull);
    expect(controller.projects, hasLength(1));
  });

  test('重启恢复未发送的项目草稿和附件，记住权限设置，不唤起之前的会话', () async {
    await controller.init(restoreSelectedSession: false);
    await controller.createConversation(cwd: '/project');
    controller.beginNewChat(cwd: '/project', initialDraft: '稍后检查');
    controller.setNewChatPermission(DesktopPermissionPolicy.allow);
    await controller.pickAndAddAttachments(controller.newChatDraftKey);
    await controller.flushDrafts();
    await controller.drainBackgroundWrites();
    final restored = DesktopWorkbenchController(store: store, runtime: runtime);
    addTearDown(() async {
      restored.dispose();
      await restored.drainBackgroundWrites();
    });
    await restored.init();
    expect(restored.selectedConversationId, isNull);
    expect(restored.conversations, hasLength(1));
    expect(restored.newChatCwd, '/project');
    expect(restored.defaultPermissionPolicy, DesktopPermissionPolicy.allow);
    expect(restored.newChatPermission, DesktopPermissionPolicy.allow);
    expect(restored.draftFor(restored.newChatDraftKey), '稍后检查');
    expect(restored.attachmentsFor(restored.newChatDraftKey), hasLength(1));
    expect(runtime.openCalls, isEmpty);
  });

  test('在已有会话调整权限后会持久化记住，新建会话与切换 Agent 默认继承，子智能体和纯对话不污染默认值', () async {
    await controller.init(restoreSelectedSession: false);
    final first = (await controller.createConversation(cwd: '/project'))!;
    expect(
      controller.recordById(first)!.permissionPolicy,
      DesktopPermissionPolicy.ask,
    );

    controller.setPermissionPolicy(first, DesktopPermissionPolicy.edits);
    expect(controller.defaultPermissionPolicy, DesktopPermissionPolicy.edits);

    // Delegated child changing policy must not overwrite global default.
    final delegated = (await controller.startRelated(
      first,
      kind: DesktopThreadKind.delegated,
      childPolicy: DesktopPermissionPolicy.edits,
      reveal: false,
    ))!;
    controller.setPermissionPolicy(delegated, DesktopPermissionPolicy.ask);
    expect(controller.defaultPermissionPolicy, DesktopPermissionPolicy.edits);

    // Side chat in the same workspace inherits parent permission policy.
    final side = (await controller.startRelated(
      first,
      kind: DesktopThreadKind.side,
      reveal: false,
    ))!;
    expect(
      controller.recordById(side)!.permissionPolicy,
      DesktopPermissionPolicy.edits,
    );

    // New chat and direct createConversation inherit remembered permission.
    controller.beginNewChat(cwd: '/project');
    expect(controller.newChatPermission, DesktopPermissionPolicy.edits);
    controller.setDefaultPreset('codex');
    expect(controller.newChatPermission, DesktopPermissionPolicy.edits);

    final second = (await controller.createConversation(cwd: '/project-b'))!;
    expect(
      controller.recordById(second)!.permissionPolicy,
      DesktopPermissionPolicy.edits,
    );

    await controller.flushAll();
    final restarted = DesktopWorkbenchController(store: store, runtime: runtime);
    addTearDown(() async {
      restarted.dispose();
      await restarted.drainBackgroundWrites();
    });
    await restarted.init(restoreSelectedSession: false);
    expect(restarted.defaultPermissionPolicy, DesktopPermissionPolicy.edits);
    restarted.beginNewChat();
    expect(restarted.newChatPermission, DesktopPermissionPolicy.edits);
  });

  test('发送消息自动连接、自动命名、清空草稿并持久化会话 ID', () async {
    await controller.init(restoreSelectedSession: false);
    final id = await controller.createConversation(cwd: '/Users/test/p1');
    controller.setDraft(id!, '请帮我重构登录模块', notify: false);
    await controller.pickAndAddAttachments(id);
    expect(controller.attachmentsFor(id).single.path, '/Users/test/a.png');

    final ok = await controller.sendMessage(id, '请帮我重构登录模块');
    await Future<void>.delayed(Duration.zero);
    expect(ok, isTrue);

    final record = controller.recordById(id)!;
    expect(record.title, startsWith('请帮我重构登录模块'));
    expect(record.sessionId, 'sess-1');
    expect(controller.draftFor(id), isEmpty);
    expect(controller.attachmentsFor(id), isEmpty);

    final prompt = runtime.sentPrompts.single.$2;
    expect(prompt, '请帮我重构登录模块');
    expect(prompt, isNot(contains('附件文件路径')));
    expect(prompt, isNot(contains('/Users/test/a.png')));
    expect(runtime.sentAttachments.single.$2.single.path, '/Users/test/a.png');

    final session = runtime.requireFake(id);
    final userMessage = session.messages.singleWhere((m) => m.user == 1);
    expect(userMessage.text, '请帮我重构登录模块');
    expect(userMessage.content?['attachments'], hasLength(1));
    expect(session.messages.any((m) => m.user == 2), isTrue);

    await controller.flushDrafts();
    await controller.drainBackgroundWrites();
    expect(
      store.loadConversations().any((c) => c.sessionId == 'sess-1'),
      isTrue,
    );
  });

  test('首页暂存跨重启按项目隔离，长路径不影响草稿写盘', () async {
    final project = '/work/${List.filled(40, '项目').join('/')}';
    final directory = '${historyDir.path}/kv';
    DesktopWorkbenchController openWorkbench() => DesktopWorkbenchController(
      store: DesktopLocalStore(FileDesktopKeyValueBackend(directory)),
      runtime: FakeDesktopRuntime(),
    );
    final first = openWorkbench();
    await first.init(restoreSelectedSession: false);
    first.beginNewChat(cwd: project);
    first.setDraft(first.newChatDraftKey, '**草稿**');
    await first.stashDraft(first.newChatDraftKey);
    expect(first.draftFor(first.newChatDraftKey), isEmpty);
    first.dispose();
    await first.drainBackgroundWrites();
    final next = openWorkbench();
    addTearDown(() async {
      next.dispose();
      await next.drainBackgroundWrites();
    });
    await next.init(restoreSelectedSession: false);
    next.beginNewChat();
    expect(next.stashedDrafts(next.newChatDraftKey), isEmpty);
    next.beginNewChat(cwd: project);
    final key = next.newChatDraftKey;
    await next.takeStash(key, next.stashedDrafts(key).single.id);
    expect(next.draftFor(key), '**草稿**');
    expect(next.conversations, isEmpty);
  });

  test('首条消息提交时即显示临时标题，后台元数据和手动标题按会话隔离', () async {
    await controller.init(restoreSelectedSession: false);
    runtime.autoRespond = false;
    final id = (await controller.createConversation(cwd: '/p1'))!;
    final sending = controller.sendMessage(id, '# **排查崩溃**\n日志如下');
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(controller.recordById(id)!.title, '排查崩溃');
    final session = runtime.requireFake(id);
    expect(session.busy, isTrue);
    final other = (await controller.createConversation(cwd: '/p2'))!;
    runtime.finishTurn(id, assistantText: 'ok');
    expect(await sending, isTrue);
    final updatedAt = controller.recordById(id)!.updatedAt;
    session.sessionTitle = '标题：错误定位';
    runtime.configurationChanged();
    expect(controller.recordById(id)!.title, '错误定位');
    expect(controller.recordById(id)!.updatedAt, updatedAt);
    expect(controller.recordById(other)!.title, '新会话');
    session.sessionTitle = '无效标题\n额外说明';
    runtime.configurationChanged();
    expect(controller.recordById(id)!.title, '错误定位');
    controller.renameConversation(id, '新会话');
    session.sessionTitle = '迟到的标题';
    runtime.configurationChanged();
    expect(controller.recordById(id)!.title, '新会话');
    await controller.drainBackgroundWrites();
    final saved = store.loadConversations().singleWhere((r) => r.id == id);
    expect(saved.autoTitle, isFalse);
    expect(runtime.sentPrompts, hasLength(1));
    await controller.deleteConversation(id);
    runtime.configurationChanged();
    expect(controller.recordById(id), isNull);
  });

  test('仅附件使用文件名，手动指定的标题始终保留', () async {
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(cwd: '/p1'))!;
    await controller.pickAndAddAttachments(id);
    expect(await controller.sendMessage(id, ''), isTrue);
    expect(runtime.sentPrompts.first.$2, isEmpty);
    expect(runtime.sentAttachments.first.$2.single.path, '/Users/test/a.png');
    expect(controller.recordById(id)!.title, 'a.png');
    expect(controller.recordById(id)!.lastPreview, 'a.png');
    final imageOnlyUser = runtime
        .requireFake(id)
        .messages
        .singleWhere((m) => m.user == 1);
    expect(imageOnlyUser.text, isEmpty);
    expect(imageOnlyUser.content?['attachments'], hasLength(1));
    runtime.requireFake(id).sessionTitle = '附件文件路径： - /private/a.png';
    runtime.configurationChanged();
    expect(controller.recordById(id)!.title, 'a.png');
    await controller.sendMessage(id, '第二条消息');
    expect(controller.recordById(id)!.title, 'a.png');
    final manual = (await controller.createConversation(
      cwd: '/p2',
      title: '新会话',
    ))!;
    await controller.sendMessage(manual, '首条消息');
    runtime.requireFake(manual).sessionTitle = '自动命名';
    runtime.configurationChanged();
    expect(controller.recordById(manual)!.title, '新会话');
  });

  test('发送前会话启动失败时保留并恢复草稿', () async {
    runtime.openFailureForCwd = '/Users/test/bad';
    await controller.init(restoreSelectedSession: false);
    final id = await controller.createConversation(cwd: '/Users/test/bad');

    final ok = await controller.sendMessage(id!, '这条消息不应丢失');
    expect(ok, isFalse);
    expect(controller.draftFor(id), '这条消息不应丢失');
    expect(controller.recordById(id)!.title, '新会话');
    expect(runtime.sentPrompts, isEmpty);
    expect(controller.openErrors[id], isNotNull);
  });

  test('多智能体并行运行、切走后完成产生未读提示、切换不串会话', () async {
    await controller.init(restoreSelectedSession: false);
    runtime.autoRespond = false;
    final idA = (await controller.createConversation(cwd: '/Users/test/pA'))!;
    final idB = (await controller.createConversation(cwd: '/Users/test/pB'))!;

    final sendA = controller.sendMessage(idA, '任务 A');
    final sendB = controller.sendMessage(idB, '任务 B');
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(controller.runtime.lookup(idA)!.busy, isTrue);
    expect(controller.runtime.lookup(idB)!.busy, isTrue);
    expect(controller.runningAgentCount, 2);
    expect(controller.busyConversationIds, containsAll([idA, idB]));

    // View A while B finishes -> A stays focused, B gets attention badge.
    controller.selectConversation(idA, ensureOpen: false);
    runtime.finishTurn(idB, assistantText: 'B 的结果');
    expect(controller.runtime.lookup(idB)!.busy, isFalse);
    expect(controller.attentionIds.contains(idB), isTrue);

    // Switching to B clears attention and shows B's own messages only.
    controller.selectConversation(idB, ensureOpen: false);
    expect(controller.attentionIds.contains(idB), isFalse);
    final bMessages = controller.messagesFor(idB);
    expect(bMessages.any((m) => m.text?.contains('B 的结果') ?? false), isTrue);
    expect(bMessages.any((m) => m.text?.contains('任务 A') ?? false), isFalse);

    await controller.cancel(idA);
    await Future.wait([sendA, sendB]);
    expect(runtime.canceledIds, contains(idA));
    expect(controller.runtime.lookup(idA)!.busy, isFalse);
  });

  test('历史快照本地缓存与重启恢复（元数据、草稿、sessionId、消息）', () async {
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(
      cwd: '/Users/test/persist',
    ))!;
    await controller.sendMessage(id, '持久化测试提问');
    await Future<void>.delayed(Duration.zero);
    controller.setDraft(id, '退出前没发完的草稿', notify: false);
    await controller.flushDrafts();
    await controller.drainBackgroundWrites();

    // Simulate quit: closes session (flushes history snapshot synchronously).
    await controller.closeSession(id);
    expect(controller.cachedMessagesFor(id), isNotEmpty);

    // Simulate fresh launch over same storage backend.
    final runtime2 = FakeDesktopRuntime();
    final controller2 = DesktopWorkbenchController(
      store: DesktopLocalStore(backend, historyDirectoryPath: historyDir.path),
      runtime: runtime2,
      phoneBridge: null,
    );
    addTearDown(() async {
      controller2.dispose();
      await controller2.drainBackgroundWrites();
      await controller2.store.historyStore.flushPendingWrites();
    });
    await controller2.init(restoreSelectedSession: false);

    expect(controller2.selectedConversationId, id);
    expect(controller2.draftFor(id), '退出前没发完的草稿');
    expect(controller2.recordById(id)!.sessionId, 'sess-1');
    expect(controller2.cachedMessagesFor(id).length, greaterThanOrEqualTo(2));

    // ensureSessionOpen passes saved sessionId so runtime resumes ACP session.
    final cachedForSeed = controller2.cachedMessagesFor(id);
    expect(cachedForSeed, isNotEmpty);
    final reopened = await controller2.ensureSessionOpen(id);
    expect(reopened, isNotNull);
    expect(runtime2.openCalls.single.sessionId, 'sess-1');
    expect(runtime2.openCalls.single.initialMessages, isNotNull);
    expect(
      runtime2.openCalls.single.initialMessages!.length,
      cachedForSeed.length,
    );
    expect(
      runtime2.requireFake(id).messages.length,
      greaterThanOrEqualTo(cachedForSeed.length),
    );
  });

  test('权限请求映射、一键回复与模型/模式切换', () async {
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(cwd: '/p'))!;
    await controller.ensureSessionOpen(id);

    runtime.emitPendingPermission(
      id,
      toolTitle: '执行 npm test',
      options: const [
        DesktopPermissionOption(
          optionId: 'allow_once',
          name: '允许一次',
          kind: 'allow_once',
        ),
        DesktopPermissionOption(
          optionId: 'reject',
          name: '拒绝',
          kind: 'reject_once',
        ),
      ],
    );
    expect(controller.hasPendingPermission(id), isTrue);
    final approval = controller.approvalFor(id)!;
    expect(approval.title, '执行 npm test');
    expect(approval.options.length, 2);
    expect(controller.permissionConversationIds, contains(id));

    await controller.replyPermission(id, 'allow_once');
    expect(runtime.replies.single, (id, 'allow_once'));
    expect(controller.hasPendingPermission(id), isFalse);

    expect(await controller.setModel(id, 'model-b'), isTrue);
    expect(runtime.modelChanges.single, (id, 'model-b'));
    expect(controller.currentModelIdFor(id), 'model-b');
    expect(controller.modelOptionsFor(id).length, 2);

    expect(await controller.setMode(id, 'mode-plan'), isTrue);
    expect(runtime.modeChanges.single, (id, 'mode-plan'));
    expect(controller.currentModeIdFor(id), 'mode-plan');
  });

  test('置顶、重命名、归档与删除会话维护选择状态与持久化', () async {
    await controller.init(restoreSelectedSession: false);
    final id1 = (await controller.createConversation(cwd: '/p'))!;
    final id2 = (await controller.createConversation(cwd: '/p'))!;

    controller.renameConversation(id1, '核心功能开发');
    expect(controller.recordById(id1)!.title, '核心功能开发');

    controller.togglePinConversation(id1);
    expect(controller.conversationsForProject('/p').first.id, id1);

    controller.setConversationArchived(id2, true);
    expect(controller.recordById(id2)!.archived, isTrue);
    expect(controller.selectedConversationId, isNot(id2));
    expect(controller.conversationsForProject('/p'), hasLength(1));

    await controller.deleteConversation(id1);
    expect(controller.recordById(id1), isNull);
    expect(controller.recordById(id2), isNotNull);
  });

  test('并行派发：不同 cwd 注册项目、按 agentIndex 选预设并发发送、保留失败草稿', () async {
    await controller.init(restoreSelectedSession: false);
    final originId = (await controller.createConversation(
      cwd: '/Users/test/origin',
    ))!;
    final snapshot = controller.effectivePresets;
    runtime.autoRespond = false;
    runtime.openFailureForCwd = '/Users/test/worktree-bad';

    final summary = await controller.dispatchTargets(
      [
        const DispatchTarget(
          agentIndex: 0,
          cwd: '/Users/test/wt-a',
          prompt: '派发任务 A',
        ),
        const DispatchTarget(
          agentIndex: 1,
          cwd: '/Users/test/worktree-bad',
          prompt: '派发任务 B（会启动失败）',
          branch: 'feat/task-b',
        ),
      ],
      agentPresetsSnapshot: snapshot,
      originConversationId: originId,
    );

    expect(summary.createdConversationIds, hasLength(2));
    // Origin stays selected while background sessions work.
    expect(controller.selectedConversationId, originId);
    expect(
      controller.projects.map((p) => p.cwd),
      containsAll([
        '/Users/test/origin',
        '/Users/test/wt-a',
        '/Users/test/worktree-bad',
      ]),
    );

    final okId = summary.createdConversationIds[0];
    final failId = summary.createdConversationIds[1];
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    // Both dispatches run in parallel before either completes.
    expect(controller.runtime.lookup(okId)!.busy, isTrue);
    runtime.finishTurn(okId, assistantText: 'A 已完成');
    await controller.drainBackgroundTasks();

    // Successful target started with its preset executable and got prompt sent.
    final okOpen = runtime.openCalls.firstWhere(
      (c) => c.conversationId == okId,
    );
    expect(okOpen.cwd, '/Users/test/wt-a');
    expect(okOpen.executable, snapshot[0].executable);
    expect(
      runtime.sentPrompts.any((p) => p.$1 == okId && p.$2.contains('派发任务 A')),
      isTrue,
    );
    expect(controller.draftFor(okId), isEmpty);

    // Failed target kept its prompt in its own draft and is marked for banner.
    expect(controller.draftFor(failId), '派发任务 B（会启动失败）');
    expect(controller.dispatchFailedConversationIds, contains(failId));
    expect(runtime.sentPrompts.any((p) => p.$1 == failId), isFalse);
    // Prompt remains persisted after background save.
    await controller.flushDrafts();
    expect(store.loadDrafts()[failId], '派发任务 B（会启动失败）');
  });

  test('并行派发 send 抛异常时也保留目标草稿', () async {
    await controller.init(restoreSelectedSession: false);
    final snapshot = controller.effectivePresets;
    runtime.sendFailureTextFragment = '必失败';

    final summary = await controller.dispatchTargets(const [
      DispatchTarget(
        agentIndex: 2,
        cwd: '/tmp/dispatch-send-fail',
        prompt: '包含必失败的提示',
      ),
    ], agentPresetsSnapshot: snapshot);
    await controller.drainBackgroundTasks();

    final id = summary.createdConversationIds.single;
    expect(controller.draftFor(id), '包含必失败的提示');
    expect(controller.dispatchFailedConversationIds, contains(id));
    final openCall = runtime.openCalls.firstWhere(
      (c) => c.conversationId == id,
    );
    expect(
      desktopFileName(openCall.executable),
      desktopFileName(snapshot[2].executable),
    );
  });

  group('内存默认历史 fakeAsync 安全与收尾/删除竞态', () {
    testWidgets(
      'DesktopLocalStore(MemoryDesktopKeyValueBackend()) 默认纯内存历史在 fakeAsync 下零插件调用不卡死',
      (tester) async {
        var pathProviderCalls = 0;
        const ppChannel = MethodChannel('plugins.flutter.io/path_provider');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(ppChannel, (call) async {
          pathProviderCalls += 1;
          return '/tmp/should-not-be-used';
        });
        addTearDown(() => messenger.setMockMethodCallHandler(ppChannel, null));

        final memBackend = MemoryDesktopKeyValueBackend();
        final memStore = DesktopLocalStore(memBackend);
        expect(memStore.historyStore, isA<InMemoryConversationHistoryStore>());

        final fakeRt = FakeDesktopRuntime();
        final c = DesktopWorkbenchController(store: memStore, runtime: fakeRt);
        addTearDown(c.dispose);
        await tester.pumpWidget(const SizedBox.shrink());
        await c.init(restoreSelectedSession: false);
        final id = await c.createConversation(cwd: '/tmp/mem-fakeasync');
        await c.sendMessage(id!, 'fakeAsync 下的消息');
        await c.flushAll();
        await tester.pumpAndSettle();

        expect(pathProviderCalls, 0);
        expect(c.messagesFor(id).length, greaterThanOrEqualTo(2));

        // Second DesktopLocalStore over same memory backend sees persisted memory history.
        final storeWrapper2 = DesktopLocalStore(memBackend);
        expect(
          (await storeWrapper2.loadMessages(id)).length,
          c.messagesFor(id).length,
        );
        expect(
          memBackend.values.keys.where((k) => k.contains('history')),
          isEmpty,
        );
      },
    );

    test('删除会话与最后 flush/dispose 并发时不会把旧快照写回复活', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(cwd: '/tmp/del-race'))!;
      await controller.sendMessage(id, '将被删除的历史提问');
      await Future<void>.delayed(Duration.zero);

      // Fire flushAll without awaiting and immediately delete the conversation.
      final flushFuture = controller.flushAll();
      await controller.deleteConversation(id);
      await flushFuture;
      await controller.flushAll();
      await store.historyStore.flushPendingWrites();

      expect(controller.recordById(id), isNull);
      expect(await store.loadMessages(id), isEmpty);
      expect(controller.cachedMessagesFor(id), isEmpty);

      // Non-deleted conversation survives concurrent flushAll + dispose intact.
      final keepId = (await controller.createConversation(
        cwd: '/tmp/keep-race',
      ))!;
      await controller.sendMessage(keepId, '保留会话的最后提问');
      await Future<void>.delayed(Duration.zero);
      controller.setDraft(keepId, '保留会话的最后草稿', notify: false);
      controller.dispose();
      await controller.drainBackgroundWrites();
      await store.historyStore.flushPendingWrites();

      final freshStore = DesktopLocalStore(
        backend,
        historyDirectoryPath: historyDir.path,
      );
      expect(freshStore.loadDrafts()[keepId], '保留会话的最后草稿');
      expect(await freshStore.loadMessages(keepId), isNotEmpty);
    });
  });

  group('历史落盘、缓存保护与新会话上下文', () {
    test('flushAll 立即持久化防抖草稿与最新历史快照', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(cwd: '/tmp/flush'))!;
      await controller.sendMessage(id, '触发一轮回复');
      await Future<void>.delayed(Duration.zero);

      controller.setDraft(id, '防抖窗口内的新草稿', notify: false);
      final session = runtime.requireFake(id);
      session.messages.insert(
        0,
        ChatMessageModel.assistantMessage('最后一帧回复', id: 'last-frame'),
      );
      // Let list tick schedule debounce timer, then flush immediately.
      await Future<void>.delayed(Duration.zero);
      await controller.flushAll();

      final store2 = DesktopLocalStore(
        backend,
        historyDirectoryPath: historyDir.path,
      );
      expect(store2.loadDrafts()[id], '防抖窗口内的新草稿');
      expect(
        (await store2.loadMessages(id)).any((m) => m.id == 'last-frame'),
        isTrue,
      );
    });

    test('dispose 尽力刷写未落盘草稿', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(cwd: '/tmp/dispose'))!;
      controller.setDraft(id, '退出瞬间的草稿', notify: false);
      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(store.loadDrafts()[id], '退出瞬间的草稿');
    });

    test('session/resume 无重放时从缓存恢复，且不被瞬时清空覆盖', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(cwd: '/tmp/resume'))!;
      controller.renameConversation(id, '可恢复会话');
      await controller.sendMessage(id, '历史提问');
      await Future<void>.delayed(Duration.zero);
      await controller.closeSession(id);
      await controller.flushAll();

      final cachedBefore = await store.loadMessages(id);
      expect(cachedBefore, isNotEmpty);

      // Fake resume without replay: session opens ready with empty live list.
      final session = FakeDesktopSession(
        conversationId: id,
        hostConversationId: -99,
        sessionId: 'sess-1',
        isReady: true,
      )..messages.add(cachedBefore.first.copyWith(id: 'stale'));
      // Clear to simulate empty resume projection; inject via openFailure path
      // using a custom open that seeds empty messages.
      session.messages.clear();
      final resumeRuntime = _EmptyResumeRuntime(session);
      final c2 = DesktopWorkbenchController(
        store: DesktopLocalStore(
          backend,
          historyDirectoryPath: historyDir.path,
        ),
        runtime: resumeRuntime,
      );
      addTearDown(() async {
        c2.dispose();
        await c2.drainBackgroundWrites();
        await c2.store.historyStore.flushPendingWrites();
      });
      await c2.init(restoreSelectedSession: false);
      final opened = await c2.ensureSessionOpen(id);
      expect(opened, isNotNull);
      expect(opened!.isReady, isTrue);
      expect(c2.messagesFor(id).length, cachedBefore.length);
      expect(c2.isUsingCachedHistory(id), isTrue);

      // Live empty list fires ticks -> local cached snapshot must survive flush.
      session.messages.clear();
      await Future<void>.delayed(Duration.zero);
      await c2.flushAll();
      expect((await store.loadMessages(id)).length, cachedBefore.length);

      // Real replay arrives -> cache follows authoritative live projection.
      session.messages.insert(
        0,
        ChatMessageModel.userMessage('回放的新消息', id: 'replay-1'),
      );
      await Future<void>.delayed(Duration.zero);
      await c2.flushAll();
      expect(
        (await store.loadMessages(id)).any((m) => m.id == 'replay-1'),
        isTrue,
      );
    });

    test('新开会话上下文以 sessionId null 打开并清理过期缓存', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(cwd: '/tmp/fresh'))!;
      await controller.sendMessage(id, '旧上下文消息');
      await Future<void>.delayed(Duration.zero);
      await controller.closeSession(id);
      await controller.flushAll();
      expect(await store.loadMessages(id), isNotEmpty);

      final reopened = await controller.ensureSessionOpen(
        id,
        force: true,
        resumeSessionId: false,
      );
      expect(reopened, isNotNull);
      expect(runtime.openCalls.last.sessionId, isNull);
      expect(await store.loadMessages(id), isEmpty);
      expect(controller.cachedMessagesFor(id), isEmpty);
    });
  });

  test('冷启动恢复（restoreSelectedSession）用 initialMessages 播种后继续追加发送', () async {
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(
      cwd: '/tmp/cold-continue',
    ))!;
    await controller.sendMessage(id, '重启前的第一条提问');
    await Future<void>.delayed(Duration.zero);
    await controller.sendMessage(id, '重启前的第二条提问');
    await Future<void>.delayed(Duration.zero);
    await controller.closeSession(id);
    controller.setDraft(id, '', notify: false);
    await controller.flushAll();
    await store.historyStore.flushPendingWrites();

    final preRestartCount = controller.cachedMessagesFor(id).length;
    expect(preRestartCount, greaterThanOrEqualTo(4));

    // Fresh startup with brand-new runtime (no live sessions) and fresh store objects.
    final runtime2 = FakeDesktopRuntime();
    final store2 = DesktopLocalStore(
      backend,
      historyDirectoryPath: historyDir.path,
    );
    final c2 = DesktopWorkbenchController(store: store2, runtime: runtime2);
    addTearDown(() async {
      c2.dispose();
      await c2.drainBackgroundWrites();
      await c2.store.historyStore.flushPendingWrites();
    });
    await c2.init(restoreSelectedSession: true);

    // init auto-opens restored selected conversation; wait until open+send ready.
    for (var i = 0; i < 20 && runtime2.lookup(id)?.isReady != true; i++) {
      await Future<void>.delayed(Duration(milliseconds: 5));
    }
    expect(c2.selectedConversationId, id);
    expect(runtime2.openCalls, hasLength(1));
    final coldOpen = runtime2.openCalls.single;
    expect(coldOpen.sessionId, isNotNull);
    expect(coldOpen.initialMessages, isNotNull);
    expect(coldOpen.initialMessages!.length, preRestartCount);

    // Continue sending after cold recovery.
    final sent = await c2.sendMessage(id, '重启恢复后的追加提问');
    await Future<void>.delayed(Duration.zero);
    expect(sent, isTrue);

    final sessionMessages = runtime2.requireFake(id).messages.toList();
    // Pre-restart history retained in live projection without duplicate user queries.
    expect(
      sessionMessages.where((m) => m.user == 1 && m.text == '重启前的第一条提问').length,
      1,
    );
    expect(
      sessionMessages
          .where((m) => m.user == 1 && m.text == '重启恢复后的追加提问')
          .length,
      1,
    );
    expect(sessionMessages.length, preRestartCount + 2);

    await c2.flushAll();
    final persistedAgain = await store.loadMessages(id);
    expect(persistedAgain.length, preRestartCount + 2);
  });

  group('本地可执行文件解析与纯文件可用性检查', () {
    test('使用注入解析器与文件可执行位检查、绝对路径写入 open', () async {
      final resolvedMap = <String, String>{
        'claude-agent-acp': '/opt/homebrew/bin/claude-agent-acp',
      };
      final executableFiles = <String>{'/opt/homebrew/bin/claude-agent-acp'};
      final c = DesktopWorkbenchController(
        store: store,
        runtime: runtime,
        resolveExecutable: (cmd) =>
            resolvedMap[cmd] ?? (cmd.contains('/') ? cmd : null),
        isExecutableFile: (p) => executableFiles.contains(p),
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);

      expect(
        c.resolveCliExecutablePath('claude-agent-acp'),
        '/opt/homebrew/bin/claude-agent-acp',
      );
      expect(c.resolveCliExecutablePath('missing-agent'), isNull);

      // Path exists in resolver but lacks execute bit -> rejected.
      executableFiles.remove('/opt/homebrew/bin/claude-agent-acp');
      expect(
        c.resolveCliExecutablePath('claude-agent-acp', forceRefresh: true),
        isNull,
      );

      // Startup/open passes original command if not resolved on disk, or resolved absolute path.
      final preset = c.presetById('claude-code');
      final id = (await c.createConversation(cwd: '/tmp/x', preset: preset))!;
      await c.ensureSessionOpen(id);
      expect(runtime.openCalls.last.executable, 'claude-agent-acp');

      executableFiles.add('/opt/homebrew/bin/claude-agent-acp');
      await c.closeSession(id);
      await c.ensureSessionOpen(id, force: true);
      expect(
        runtime.openCalls.last.executable,
        '/opt/homebrew/bin/claude-agent-acp',
      );
    });

    test('probeAllClis 只做本地文件检查不启动进程，结果跨实例缓存', () async {
      final c = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
        resolveExecutable: (cmd) =>
            cmd == 'opencode' ? '/opt/homebrew/bin/opencode' : null,
        isExecutableFile: (p) => p == '/opt/homebrew/bin/opencode',
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);
      await c.probeAllClis(force: true);

      final oc = c.cliProbeResults['opencode']!;
      expect(oc.installed, isTrue);
      expect(oc.usable, isTrue);
      expect(oc.resolvedPath, '/opt/homebrew/bin/opencode');
      expect(c.cliProbeResults['claude-code']!.installed, isFalse);

      await c.flushAll();
      final c2 = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
        resolveExecutable: (cmd) => null,
        isExecutableFile: (p) => false,
      );
      addTearDown(() async {
        c2.dispose();
        await c2.drainBackgroundWrites();
        await c2.store.historyStore.flushPendingWrites();
      });
      await c2.init(restoreSelectedSession: false);
      expect(c2.cliProbeResults['opencode']!.installed, isTrue);
      expect(c2.cliProbeResults['opencode']!.usable, isTrue);
    });
  });

  group('OmniDesktopApp 引导、失败恢复与 App 主题复用', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await StorageService.init();
    });

    Future<void> pumpBounded(WidgetTester tester, [int count = 16]) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('已初始化 controller 立即就绪不卡 loading 且带 ProviderScope', (
      tester,
    ) async {
      final c = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
      );
      addTearDown(c.dispose);
      await c.init(restoreSelectedSession: false);

      await tester.pumpWidget(
        OmniDesktopApp(
          controller: c,
          probeCliOnLaunch: false,
          enableGlassEffects: false,
          homeBuilder: (ctrl) => Text('就绪:${ctrl.initialized}'),
        ),
      );
      await pumpBounded(tester, 8);

      expect(find.text('就绪:true'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('desktop-bootstrap-loading')),
        findsNothing,
      );
      expect(find.byType(ProviderScope), findsWidgets);
    });

    testWidgets('未初始化外部 controller 由 App 初始化后显示内容', (tester) async {
      final c = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
      );
      addTearDown(c.dispose);

      await tester.pumpWidget(
        OmniDesktopApp(
          controller: c,
          probeCliOnLaunch: false,
          enableGlassEffects: false,
          restoreSelectedSessionOnLaunch: false,
          homeBuilder: (ctrl) => Text('初始化完成:${ctrl.initialized}'),
        ),
      );
      await pumpBounded(tester);

      expect(c.initialized, isTrue);
      expect(find.text('初始化完成:true'), findsOneWidget);
    });

    testWidgets('初始化失败显示错误详情与重试按钮，重试成功后进入主界面', (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        OmniDesktopApp(
          store: null,
          storeOpener: () async {
            attempts += 1;
            if (attempts == 1) throw StateError('模拟会话索引损坏无法读取');
            return store;
          },
          probeCliOnLaunch: false,
          enableGlassEffects: false,
          restoreSelectedSessionOnLaunch: false,
          homeBuilder: (ctrl) => const Text('主界面已恢复'),
        ),
      );
      await pumpBounded(tester);

      expect(attempts, 1);
      expect(
        find.byKey(const ValueKey('desktop-bootstrap-error-title')),
        findsOneWidget,
      );
      expect(find.textContaining('模拟会话索引损坏无法读取'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('desktop-bootstrap-retry-button')),
      );
      await pumpBounded(tester);

      expect(attempts, 2);
      expect(find.text('主界面已恢复'), findsOneWidget);
    });

    testWidgets('StorageService 初始化失败时阻止分栏页面挂载防拖拽崩溃，重试后才挂载', (tester) async {
      var failStorage = true;
      var mountedPageCount = 0;
      await tester.pumpWidget(
        OmniDesktopApp(
          store: store,
          initializeStorage: () async {
            if (failStorage) throw StateError('模拟插件初始化失败');
          },
          probeCliOnLaunch: false,
          enableGlassEffects: false,
          restoreSelectedSessionOnLaunch: false,
          homeBuilder: (ctrl) {
            mountedPageCount += 1;
            return const Text('分栏页面已挂载');
          },
        ),
      );
      await pumpBounded(tester);

      expect(mountedPageCount, 0);
      expect(
        find.byKey(const ValueKey('desktop-bootstrap-error-title')),
        findsOneWidget,
      );
      expect(find.textContaining('StorageService 初始化失败'), findsWidgets);
      final appState = tester.state<OmniDesktopAppState>(
        find.byType(OmniDesktopApp),
      );
      expect(appState.storageReady, isFalse);

      failStorage = false;
      await tester.tap(
        find.byKey(const ValueKey('desktop-bootstrap-retry-button')),
      );
      await pumpBounded(tester);

      expect(mountedPageCount, greaterThan(0));
      expect(appState.storageReady, isTrue);
      await StorageService.setDouble('chat_hd_pad_left_pane_width', 268);
      expect(StorageService.getDouble('chat_hd_pad_left_pane_width'), 268.0);
    });

    testWidgets(
      '真实 DesktopWorkbenchPage（ChatTabletLayout）挂载前已初始化 StorageService 拖拽不崩溃',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues(<String, Object>{});
        await StorageService.init();

        await tester.pumpWidget(
          OmniDesktopApp(
            store: store,
            runtime: FakeDesktopRuntime(),
            probeCliOnLaunch: false,
            enableGlassEffects: false,
            restoreSelectedSessionOnLaunch: false,
          ),
        );
        await pumpBounded(tester, 24);

        expect(tester.takeException(), isNull);
        expect(find.byType(DesktopWorkbenchPage), findsOneWidget);
        expect(find.byType(ProviderScope), findsWidgets);
        final handleFinder = find.byKey(
          const ValueKey('chat-conversation-resize-handle'),
        );
        expect(handleFinder, findsWidgets);

        await tester.dragFrom(
          tester.getCenter(handleFinder.first),
          const Offset(48, 0),
        );
        await pumpBounded(tester, 12);

        expect(tester.takeException(), isNull);
        expect(
          StorageService.getDouble('chat_hd_pad_left_pane_width'),
          isNotNull,
        );
      },
    );

    testWidgets('直接复用 App 主题与玻璃作用域，主题切换双向同步并持久化到 App 存储', (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        StorageService.kThemeOptionKey: 'dark',
      });
      await StorageService.init();
      expect(desktopLightTheme, AppTheme.lightTheme);
      expect(desktopDarkTheme, AppTheme.darkTheme);

      DesktopWorkbenchController? appController;
      await tester.pumpWidget(
        OmniDesktopApp(
          store: store,
          initializeBackground: () async {},
          probeCliOnLaunch: false,
          enableGlassEffects: true,
          restoreSelectedSessionOnLaunch: false,
          homeBuilder: (ctrl) {
            appController = ctrl;
            return Builder(
              builder: (context) => Text(
                '主题:${Theme.of(context).brightness.name}|玻璃:${LiquidGlassScope.of(context)}',
              ),
            );
          },
        ),
      );
      await pumpBounded(tester);

      expect(find.text('主题:dark|玻璃:true'), findsOneWidget);
      appController!.setThemeMode(ThemeMode.light);
      await pumpBounded(tester);
      expect(StorageService.getThemeMode(), AppThemeMode.light);
      final lightText = find.text('主题:light|玻璃:true');
      expect(lightText, findsOneWidget);
      expect(Theme.of(tester.element(lightText)).brightness, Brightness.light);
    });
  });

  group('按会话文件持久化与流式防每字写盘', () {
    test('流式高频文本更新不逐字写盘，turn 完成立即落盘完整文本', () async {
      final countingStore = _CountingHistoryStore(historyDir.path);
      final localStore = DesktopLocalStore(
        backend,
        historyStore: countingStore,
      );
      final localRuntime = FakeDesktopRuntime()..autoRespond = false;
      final c = DesktopWorkbenchController(
        store: localStore,
        runtime: localRuntime,
        historyQuietDebounce: const Duration(milliseconds: 80),
        historyMaxStreamingInterval: const Duration(milliseconds: 320),
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);
      final id = (await c.createConversation(cwd: '/tmp/stream'))!;
      final sendFuture = c.sendMessage(id, '长流式提问');
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final session = localRuntime.requireFake(id);
      expect(session.busy, isTrue);

      session.messages.insert(
        0,
        ChatMessageModel.assistantMessage('', id: 'stream-ai'),
      );
      // 150 rapid token updates synchronously in a burst -> zero file writes.
      for (var i = 1; i <= 150; i++) {
        session.messages[0] = ChatMessageModel.assistantMessage(
          '增量 token 文本 $i',
          id: 'stream-ai',
        );
      }
      expect(countingStore.writes.length, 0);

      // Still inside busy max checkpoint window: quiet debounce fires without writing.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(countingStore.writes.length, 0);

      // Complete turn -> immediate snapshot flush of the latest full text.
      localRuntime.finishTurn(id, assistantText: '最终完整回答内容');
      await sendFuture;
      await c.drainBackgroundWrites();
      await countingStore.flushPendingWrites();

      expect(countingStore.writes.length, greaterThanOrEqualTo(1));
      expect(countingStore.writes.length, lessThanOrEqualTo(3));

      final freshReader = DesktopLocalStore(
        MemoryDesktopKeyValueBackend(),
        historyDirectoryPath: historyDir.path,
      );
      final persisted = await freshReader.loadMessages(id);
      expect(persisted.any((m) => m.text == '最终完整回答内容'), isTrue);
      expect(persisted.any((m) => m.text?.contains('长流式提问') ?? false), isTrue);
    });

    test('持续流式超过最大间隔只按节流上限写检查点而非按 token 写', () async {
      final countingStore = _CountingHistoryStore(historyDir.path);
      final localRuntime = FakeDesktopRuntime()..autoRespond = false;
      final c = DesktopWorkbenchController(
        store: DesktopLocalStore(backend, historyStore: countingStore),
        runtime: localRuntime,
        historyQuietDebounce: const Duration(milliseconds: 50),
        historyMaxStreamingInterval: const Duration(milliseconds: 220),
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);
      final id = (await c.createConversation(cwd: '/tmp/longstream'))!;
      unawaited(c.sendMessage(id, '持续流'));
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      final session = localRuntime.requireFake(id);
      session.messages.insert(
        0,
        ChatMessageModel.assistantMessage('', id: 's'),
      );
      // Simulate ~520ms of rapid streaming with updates every 12ms (~40 updates).
      for (var tick = 0; tick < 40; tick++) {
        session.messages[0] = ChatMessageModel.assistantMessage(
          't$tick',
          id: 's',
        );
        await Future<void>.delayed(const Duration(milliseconds: 12));
      }
      final midWrites = countingStore.writes.length;
      expect(midWrites, greaterThanOrEqualTo(1));
      expect(midWrites, lessThan(12));
      localRuntime.finishTurn(id, assistantText: 's 完成');
      await c.drainBackgroundWrites();
      await countingStore.flushPendingWrites();
    });

    test('重启从按会话文件恢复 >300 条完整历史并经 initialMessages 播种', () async {
      await controller.init(restoreSelectedSession: false);
      final id = (await controller.createConversation(
        cwd: '/tmp/restart-big',
      ))!;
      final bigHistory = <ChatMessageModel>[
        for (var i = 419; i >= 0; i--)
          ChatMessageModel.assistantMessage('第 $i 条历史', id: 'h$i'),
      ];
      await store.saveMessages(id, bigHistory);
      controller.setDraft(id, '重启后的草稿', notify: false);
      await controller.flushAll();
      await store.historyStore.flushPendingWrites();
      controller.dispose();

      final c2 = DesktopWorkbenchController(
        store: DesktopLocalStore(
          backend,
          historyDirectoryPath: historyDir.path,
        ),
        runtime: FakeDesktopRuntime(),
      );
      addTearDown(() async {
        c2.dispose();
        await c2.drainBackgroundWrites();
        await c2.store.historyStore.flushPendingWrites();
      });
      await c2.init(restoreSelectedSession: false);
      expect(c2.cachedMessagesFor(id).length, 420);
      expect(c2.draftFor(id), '重启后的草稿');

      await c2.ensureSessionOpen(id);
      final fakeRt = c2.runtime as FakeDesktopRuntime;
      final openCall = fakeRt.openCalls.single;
      expect(openCall.initialMessages, isNotNull);
      expect(openCall.initialMessages!.length, 420);
      expect(fakeRt.requireFake(id).messages.length, 420);
    });
  });

  group('typed 默认预设持久化、未设置本机优先与真机探测', () {
    test('使用提供商入口设置默认 Agent 并在重启后恢复', () async {
      await controller.init(restoreSelectedSession: false);
      final chosen = controller.presetById('opencode');
      controller.setDefaultPreset(chosen.id);
      await controller.drainBackgroundWrites();
      expect(controller.defaultPresetId, 'opencode');
      expect(store.loadPreferences().defaultPresetId, 'opencode');

      // Explicit choice is respected on next launch even if its binary is not found.
      final c2 = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
        resolveExecutable: (cmd) => null,
        isExecutableFile: (p) => false,
      );
      addTearDown(() async {
        c2.dispose();
        await c2.drainBackgroundWrites();
        await c2.store.historyStore.flushPendingWrites();
      });
      await c2.init(restoreSelectedSession: false);
      expect(c2.defaultPresetId, 'opencode');
      final newId = await c2.createConversation(cwd: '/tmp/default-check');
      expect(c2.recordById(newId)!.presetId, 'opencode');
    });

    test('未设置默认预设时优先选本机找到的 ACP（仅 opencode 可执行）', () async {
      final c = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
        resolveExecutable: (cmd) =>
            cmd == 'opencode' ? '/opt/homebrew/bin/opencode' : null,
        isExecutableFile: (p) => p == '/opt/homebrew/bin/opencode',
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      expect(store.loadPreferences().defaultPresetId, '');
      await c.init(restoreSelectedSession: false);

      expect(c.defaultPresetId, 'opencode');
      expect(c.installedPresets.map((p) => p.id), ['opencode']);
      expect(c.presetsOrderedByAvailability.first.id, 'opencode');

      final newConvId = await c.createConversation(cwd: '/tmp/new-oc');
      final rec = c.recordById(newConvId)!;
      expect(rec.presetId, 'opencode');
      expect(rec.executable, 'opencode');
      expect(rec.args, ['acp']);
    });

    test('自定义已存在可执行路径的默认预设不被覆盖', () async {
      final customDir = <String>{'/opt/custom/my-acp'};
      await store.saveCustomPresets([
        const AgentCliPreset(
          id: 'custom-local',
          name: '本机自定义 ACP',
          executable: '/opt/custom/my-acp',
          builtIn: false,
        ),
      ]);
      await store.savePreferences(
        const DesktopPreferences(defaultPresetId: 'custom-local'),
      );

      final c = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
        isExecutableFile: (p) => customDir.contains(p),
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);
      expect(c.defaultPresetId, 'custom-local');
    });

    test('只安装 OpenCode 时识别出缺失的 Claude 和 Codex 适配器', () async {
      final c = DesktopWorkbenchController(
        store: DesktopLocalStore(
          MemoryDesktopKeyValueBackend(),
          historyDirectoryPath: '${historyDir.path}/real-host',
        ),
        runtime: FakeDesktopRuntime(),
        resolveExecutable: (name) =>
            name == 'opencode' ? Platform.resolvedExecutable : null,
      );
      addTearDown(() async {
        c.dispose();
        await c.drainBackgroundWrites();
        await c.store.historyStore.flushPendingWrites();
      });
      await c.init(restoreSelectedSession: false);

      expect(c.defaultPresetId, isNotEmpty);
      expect(
        c.isPresetInstalled(c.presetById(c.defaultPresetId)),
        isTrue,
        reason: '未设置时默认预设应指向本机已存在可执行文件的预设',
      );

      final oc = await c.probeCliPreset(c.presetById('opencode'), force: true);
      expect(oc.installed, isTrue);
      expect(oc.usable, isTrue);
      expect(oc.resolvedPath, isNotNull);
      expect(oc.message, contains(oc.resolvedPath!));

      final claude = await c.probeCliPreset(
        c.presetById('claude-code'),
        force: true,
      );
      expect(claude.installed, isFalse);
      expect(claude.usable, isFalse);
      expect(claude.message, contains('claude-agent-acp'));
      expect(claude.installCommand, contains('@anthropic-ai/claude-code'));

      final codex = await c.probeCliPreset(c.presetById('codex'), force: true);
      expect(codex.installed, isFalse);
      expect(codex.usable, isFalse);

      expect(c.installedPresets.map((p) => p.id), contains('opencode'));
      expect(
        c.installedPresets.map((p) => p.id),
        isNot(contains('claude-code')),
      );
      expect(c.installedPresets.map((p) => p.id), isNot(contains('codex')));
    });
  });
}

class _EmptyResumeRuntime extends FakeDesktopRuntime {
  final FakeDesktopSession presetSession;

  _EmptyResumeRuntime(this.presetSession);

  @override
  Future<void> open({
    required String conversationId,
    required String cwd,
    required String executable,
    required List<String> args,
    String? sessionId,
    List<ChatMessageModel>? initialMessages,
    bool importHistory = false,
    bool recoverMissingSession = false,
    DesktopToolHandler? toolHandler,
    DesktopProcessResources? resources,
    Map<String, String> environment = const {},
    List<Map<String, dynamic>> mcpServers = const [],
    DesktopPermissionPolicy permissionPolicy = DesktopPermissionPolicy.ask,
  }) async {
    await super.open(
      environment: environment,
      mcpServers: mcpServers,
      permissionPolicy: permissionPolicy,
      conversationId: conversationId,
      cwd: cwd,
      executable: executable,
      args: args,
      sessionId: sessionId,
      initialMessages: initialMessages,
      recoverMissingSession: recoverMissingSession,
    );
    presetSession.sessionId = sessionId ?? presetSession.sessionId;
    controlledSessions[conversationId] = presetSession;
    notifyListeners();
  }
}

class _CountingHistoryStore extends ConversationHistoryFileStore {
  final List<List<ChatMessageModel>> writes = <List<ChatMessageModel>>[];

  _CountingHistoryStore(super.explicitDirectoryPath);

  @override
  Future<void> writeSnapshot(
    String conversationId,
    List<ChatMessageModel> newestFirstMessages, {
    bool allowEmpty = false,
  }) {
    writes.add(List<ChatMessageModel>.unmodifiable(newestFirstMessages));
    return super.writeSnapshot(
      conversationId,
      newestFirstMessages,
      allowEmpty: allowEmpty,
    );
  }
}
