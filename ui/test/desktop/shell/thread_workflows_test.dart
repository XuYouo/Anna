import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/models/chat_message_model.dart';

import 'fake_desktop_runtime.dart';

void main() {
  late Directory dir;
  late DesktopLocalStore store;
  late FakeDesktopRuntime runtime;
  late DesktopWorkbenchController c;
  late String id;
  late DateTime now;

  Future<void> start() async {
    runtime = FakeDesktopRuntime();
    c = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      now: () => now,
      scheduleTimers: false,
      scratchDirectory: '${dir.path}/Scratch',
      resolveExecutable: (_) => null,
    );
    await c.init(restoreSelectedSession: false);
  }

  Future<void> stop() async {
    await c.flushAll();
    c.dispose();
    await c.drainBackgroundWrites();
    await store.historyStore.flushPendingWrites();
  }

  Future<void> sent(int count) async {
    for (
      var attempt = 0;
      attempt < 100 && runtime.sentPrompts.length < count;
      attempt++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    expect(runtime.sentPrompts, hasLength(count));
  }

  setUp(() async {
    now = DateTime(2030, 1, 4, 9);
    dir = await Directory.systemTemp.createTemp('omni-test-');
    store = DesktopLocalStore(
      MemoryDesktopKeyValueBackend(),
      historyDirectoryPath: '${dir.path}/history',
    );
    await start();
    id = (await c.createConversation(cwd: dir.path))!;
  });
  tearDown(() async {
    await stop();
    await dir.delete(recursive: true);
  });

  test('无项目、侧聊与新会话各有独立目录，重启保留位置和文件，选择项目不挪走文件', () async {
    final first = (await c.createConversation(initialDraft: '第一份草稿'))!;
    final second = (await c.createConversation())!;
    final child = (await c.startRelated(first, reveal: false))!;
    final paths = [
      for (final r in [first, second, child]) c.recordById(r)!.cwd,
    ];
    expect(paths.toSet(), hasLength(3));
    expect(
      paths.every((p) => p.startsWith('${dir.path}/Scratch/Chat-')),
      isTrue,
    );
    final note = File('${paths.first}/note.txt')..writeAsStringSync('保存');
    expect(c.projects, hasLength(1));
    await c.ensureSessionOpen(second);
    expect(c.projects, hasLength(1));
    await stop();
    await start();
    expect(c.recordById(first)!.cwd, paths.first);
    expect(c.recordById(first)!.projectless, isTrue);
    expect(c.draftFor(first), '第一份草稿');
    expect(c.projects.single.cwd, dir.path);
    await c.moveThread(first, dir.path);
    expect(c.recordById(first)!.projectless, isFalse);
    expect(c.recordById(first)!.cwd, dir.path);
    expect(note.readAsStringSync(), '保存');
    expect(c.draftFor(first), '第一份草稿');
    expect(c.recordById(second)!.cwd, paths[1]);
  });

  test('指定项目保留会话的模型选项，权限重置，侧聊切模型不套用原模型选项', () async {
    final before = (await c.createConversation(
      preset: c.presetById('codex'),
      modelId: 'model-a',
      modeId: 'agent-full-access',
      thread: const DesktopThreadContext(
        config: {
          'reasoning_effort': 'persistent',
          'fast-mode': 'fast',
          'sandbox': 'danger-full-access',
        },
      ),
    ))!;
    await c.moveThread(before, dir.path);
    final saved = c.recordById(before)!;
    expect(saved.modeId, isNull);
    expect(saved.permissionPolicy, DesktopPermissionPolicy.ask);
    expect(saved.modelId, 'model-a');
    expect(saved.thread.config, {
      'reasoning_effort': 'persistent',
      'fast-mode': 'fast',
    });
    final other = await c.startRelated(before, reveal: false, model: 'model-b');
    expect(c.recordById(other)!.thread.config, isEmpty);
    final same = await c.startRelated(before, reveal: false);
    expect(c.recordById(same)!.thread.config, saved.thread.config);
  });

  test('同一启动器下的账号分别保留目录、模型偏好和预测开关，移除后不能回落到默认身份', () async {
    final base = c.presetById('codex');
    final folder = await Directory('${dir.path}/personal account').create();
    final profile = base.copyWith(
      name: '独立账号',
      id: 'account-private',
      builtIn: false,
      configHome: folder.path,
    );
    await c.saveAgentLauncher(profile);
    final a = (await c.createConversation(preset: base))!;
    final b = (await c.createConversation(preset: profile))!;
    c.saveModelPreferences(
      profile.id,
      c
          .modelPreferences(profile.id)
          .copyWith(suggestions: false, favorites: {'personal-model'}),
    );
    await stop();
    await start();
    final restored = c.presetById(profile.id);
    expect(restored.brandId, 'codex');
    expect(c.registryFlagsFor(c.recordById(a)!), isEmpty);
    expect(c.registryFlagsFor(c.recordById(b)!), {
      'CODEX_HOME': folder.path,
      'CODEX_ACP_PROMPT_SUGGESTIONS': 'false',
    });
    expect(c.modelPreferences(base.id).favorites, isEmpty);
    expect(c.modelPreferences(profile.id).favorites, {'personal-model'});
    await c.saveAgentLauncher(restored.copyWith(name: '个人'));
    expect(c.presetById(profile.id).configHome, folder.path);
    expect(c.modelPreferences(profile.id).suggestions, isFalse);
    await c.applySettings(
      themeModeName: 'system',
      sendWithEnterValue: true,
      defaultPresetIdValue: base.id,
      customPresetsValue: const [],
      presetOverridesValue: const {},
    );
    expect(c.launcherMissing(c.recordById(b)!), isTrue);
    expect(await c.ensureSessionOpen(b), isNull);
    expect(c.launcherMissing(c.recordById(a)!), isFalse);
    expect(await folder.exists(), isTrue);
  });

  test('侧聊按目标模型的小窗口裁剪交接，保留原目标和最新进展，原会话不变', () async {
    const profile = DesktopProvider(
      id: 'provider-small',
      name: '小窗口',
      api: DesktopWireApi.chat,
      baseUrl: 'http://127.0.0.1:1234/v1',
      models: ['model-a'],
      contextSize: 4096,
      maxOutput: 1024,
      revision: 1,
    );
    await c.saveProvider(profile);
    runtime.autoRespond = false;
    final prompt = '原目标 ${'🧪' * 4000}';
    final sending = c.sendMessage(id, prompt);
    await sent(1);
    runtime.finishTurn(id, assistantText: '最新进展 ${'检查' * 4000}');
    await sending;
    final original = c.messagesFor(id).map((m) => m.text).toList();
    final side = (await c.startRelated(
      id,
      preset: profile.preset,
      reveal: false,
    ))!;
    final context = c.recordById(side)!.thread.pendingContext;
    expect(context.length, lessThanOrEqualTo(1536));
    expect(context, contains('原目标'));
    expect(context, contains('最新进展'));
    expect(utf8.decode(utf8.encode(context)), context);
    expect(c.messagesFor(id).map((m) => m.text), original);
    expect(runtime.sentPrompts, hasLength(1));
  });

  test('父任务可向同一子智能体排队补充、等待回复和取消，不能跨会话引用', () async {
    runtime.autoRespond = false;
    final primary = c.sendMessage(id, '分配任务');
    await sent(1);
    Future<Map<String, dynamic>> tool(
      String name, [
      Map<String, dynamic> args = const {},
    ]) => c.runAgentTool(id, name, args);
    await expectLater(
      tool('delegate_task', {'task': '尚未获批'}),
      throwsStateError,
    );
    expect(c.childrenOf(id), isEmpty);
    c.confirmAgentAction = (owner, title, details) async => owner == id;
    final request = await tool('delegate_task', {
      'task': '先检查',
      'title': '检查项目',
    });
    final target = request['taskId'] as String;
    final args = {'taskId': target};
    expect(c.recordById(target)?.thread.parentId, id);
    await sent(2);
    expect((await tool('task_status', args))['status'], 'running');
    expect(runtime.sentPrompts.last, (target, '先检查'));
    expect((await tool('list_agents'))['children'], hasLength(1));
    await expectLater(
      c.runAgentTool(target, 'delegate_task', {'task': '再派一层'}),
      throwsStateError,
    );
    final other = (await c.createConversation(cwd: dir.path, select: false))!;
    final unrelated = c.sendMessage(other, '无关会话');
    await sent(3);
    await expectLater(
      c.runAgentTool(other, 'task_status', args),
      throwsStateError,
    );
    await expectLater(
      c.runAgentTool(other, 'task_cancel', args),
      throwsStateError,
    );
    await tool('task_send', {...args, 'message': '再核对'});
    expect(c.queuedFor(target).single.text, '再核对');
    final wait = tool('task_wait', {...args, 'timeoutMs': 5000});
    runtime.finishTurn(target, assistantText: '第一轮回复');
    await sent(4);
    expect(runtime.sentPrompts.last, (target, '再核对'));
    runtime.finishTurn(target, assistantText: '第二轮回复');
    final result = await wait;
    expect(result['status'], 'completed');
    expect(result['result'], '第二轮回复');
    await tool('task_send', {...args, 'message': '做第三轮'});
    await sent(5);
    final cancelled = tool('task_wait', {...args, 'timeoutMs': 5000});
    await tool('task_cancel', args);
    expect((await cancelled)['status'], 'cancelled');
    expect(runtime.canceledIds, [target]);
    runtime.finishTurn(id, assistantText: '收尾');
    runtime.finishTurn(other, assistantText: '完成');
    await Future.wait([primary, unrelated]);
    await expectLater(tool('task_status', args), throwsStateError);
  });

  test('迟到的用户批准无法在另一个运行轮启动子任务', () async {
    runtime.autoRespond = false;
    final first = c.sendMessage(id, '先问我');
    await sent(1);
    final answer = Completer<bool>();
    c.confirmAgentAction = (owner, title, details) => answer.future;
    final pending = c.runAgentTool(id, 'delegate_task', {'task': '取消后不能启动'});
    await c.cancel(id);
    await first;
    final next = c.sendMessage(id, '另一轮');
    await sent(2);
    answer.complete(true);
    await expectLater(pending, throwsStateError);
    expect(c.childrenOf(id), isEmpty);
    expect(runtime.sentPrompts, hasLength(2));
    runtime.finishTurn(id);
    await next;
  });

  test('暂存保留附件、追加偏好和每个会话的独立内容，删除会话时清理', () async {
    c.setPreferSteer(true);
    c.setDraft(id, '第一条草稿');
    c.addAttachmentPath(id, '${dir.path}/image.png');
    await c.stashDraft(id);
    expect(c.draftFor(id), isEmpty);
    expect(c.attachmentsFor(id), isEmpty);
    final second = (await c.createConversation(cwd: dir.path))!;
    expect(c.stashedDrafts(second), isEmpty);
    await stop();
    await start();
    expect(c.preferSteer, isTrue);
    expect(c.stashedDrafts(id).single.files.single.name, 'image.png');
    c.setDraft(id, '其他内容');
    await c.takeStash(id, c.stashedDrafts(id).single.id);
    expect(c.draftFor(id), '第一条草稿\n其他内容');
    expect(c.attachmentsFor(id).single.name, 'image.png');
    expect(runtime.openCalls, isEmpty);
    await c.stashDraft(id);
    await c.deleteConversation(id);
    await c.flushAll();
    expect(store.loadWorkbenchItems('stash.$id'), isEmpty);
    expect(runtime.sentPrompts, isEmpty);
  });

  test('启动中停止不提交用户轮，保留原文、附件和后续草稿', () async {
    final gate = runtime.openBarrier = Completer<void>();
    c.addAttachmentPath(id, '${dir.path}/notes.md');
    final send = c.submitComposer(id, '先等等');
    expect(c.isSending(id), isTrue);
    c.setDraft(id, '正在输入');
    await c.cancel(id);
    expect(await send, isFalse);
    expect(c.isSending(id), isFalse);
    expect(c.draftFor(id), '先等等\n正在输入');
    expect(c.attachmentsFor(id).single.path, endsWith('notes.md'));
    gate.complete();
    await c.ensureSessionOpen(id);
    expect(runtime.sentPrompts, isEmpty);
    expect(c.messagesFor(id), isEmpty);
    await c.submitComposer(id, '现在开始');
    expect(runtime.sentPrompts, hasLength(1));
  });

  test('独立会话可全文搜索，移动时保留记录与草稿并暂停原目录的定时任务', () async {
    final scratch = (await c.startScratch(
      root: '${dir.path}/独立目录',
      draft: '出发',
    ))!;
    final source = c.recordById(scratch)!.cwd;
    expect(await Directory(source).exists(), isTrue);
    expect(c.draftFor(scratch), '出发');
    await c.sendMessage(scratch, '为 AppKit 列一份清单 📖');
    await c.sendMessage(scratch, '第二轮');
    await c.sendMessage(scratch, '第三轮');
    final before = c.recordById(scratch)!;
    final target = await dir.createTemp('新的项目 ');
    await c.saveSchedule(
      DesktopSchedule(
        id: 'move',
        title: '移动前',
        prompt: '处理旧目录',
        threadId: scratch,
        cwd: source,
        presetId: before.presetId,
        modelId: before.modelId,
        destination: DesktopDestination.current,
        timing: DesktopTiming(
          repeat: DesktopRepeat.daily,
          start: now.add(const Duration(hours: 1)),
        ),
      ),
    );
    c.setDraft(scratch, '未发出');
    expect(c.findTranscript(scratch, 'appkit'), contains('清单 📖'));
    await c.moveThread(scratch, target.path);
    expect(c.scheduleById('move')!.enabled, isFalse);
    expect(c.recordById(scratch)!.sessionId, isNull);
    expect(c.recordById(scratch)!.cwd, target.path);
    expect(c.draftFor(scratch), '未发出');
    expect(c.messagesFor(scratch).where((m) => m.user == 1), hasLength(3));
    await stop();
    await start();
    expect(c.draftFor(scratch), '未发出');
    await c.sendMessage(scratch, '继续处理');
    expect(runtime.openCalls.last.cwd, target.path);
    expect(runtime.openCalls.last.sessionId, isNull);
    expect(runtime.sentPrompts.last.$2, contains('AppKit'));
  });

  test('提供商切换后无需等待新进程启动即可提交，启动失败恢复草稿', () async {
    final original = c.recordById(id)!.presetId;
    final next = c.effectivePresets.firstWhere((p) => p.id != original);
    final gate = runtime.openBarrier = Completer<void>();
    final change = c.updateConversationPreset(id, next);
    expect(c.recordById(id)!.presetId, next.id);
    final submitted = c.submitComposer(id, '新问题');
    expect(c.pendingPromptFor(id)?.text, '新问题');
    c.setDraft(id, '后续内容');
    runtime.throwOnOpen = true;
    gate.complete();
    expect(await change, isFalse);
    expect(await submitted, isFalse);
    expect(c.pendingPromptFor(id), isNull);
    expect(c.messagesFor(id), isEmpty);
    expect(c.draftFor(id), '新问题\n后续内容');
    expect(runtime.openCalls, hasLength(1));
    expect(runtime.sentPrompts, isEmpty);
  });

  test('切换提供商保持原会话，切回时只补交缺失内容，冷恢复仍按会话选模型', () async {
    final first = c.presetById(c.recordById(id)!.presetId);
    final other = c.effectivePresets.firstWhere((p) => p.id != first.id);
    await c.sendMessage(id, '已经完成 A');
    final a = c.recordById(id)!.sessionId;
    await c.setModel(id, 'model-b');
    expect(await c.updateConversationPreset(id, other), isTrue);
    expect(runtime.openCalls.last.sessionId, isNull);
    expect(c.recordById(id)!.sessionId, isNot(a));
    await c.sendMessage(id, '完成 B');
    expect(runtime.sentPrompts.last.$2, contains('已经完成 A'));
    expect(c.messagesFor(id).where((m) => m.user == 1).map((m) => m.text), [
      '完成 B',
      '已经完成 A',
    ]);
    await stop();
    await start();
    expect(await c.updateConversationPreset(id, first), isTrue);
    expect(runtime.openCalls.last.sessionId, a);
    expect(c.currentModelIdFor(id), 'model-b');
    await c.sendMessage(id, '继续 C');
    expect(runtime.sentPrompts.last.$2, contains('完成 B'));
    expect(runtime.sentPrompts.last.$2, isNot(contains('已经完成 A')));
    expect(c.recordById(id)!.thread.pendingContext, isEmpty);
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(3));
  });

  test('达到阈值后自动压缩，只有正在生成摘要的会话显示进行中', () async {
    c.setAutoCompact(id, true);
    runtime.autoRespond = false;
    final send = c.sendMessage(id, '目标 A');
    await sent(1);
    runtime.controlledSessions[id]!
      ..contextUsed = 85
      ..contextLimit = 100;
    runtime.finishTurn(id, assistantText: '已处理');
    await send;
    await sent(2);
    expect(c.isCompacting(id), isTrue);
    expect(c.isCompacting('other'), isFalse);
    runtime.finishTurn(id, assistantText: '第一段摘要');
    await c.drainBackgroundTasks();
    expect(c.isCompacting(id), isFalse);
    expect(c.recordById(id)!.thread.summary, '第一段摘要');
  });

  test('压缩仅在生成新摘要后换会话，失败不删除历史，清空后旧消息不会进入侧聊', () async {
    await c.sendMessage(id, '目标 A');
    final original = c.recordById(id)!.sessionId;
    runtime.autoRespond = false;
    final failed = c.compactContext(id);
    await sent(2);
    expect(c.isCompacting(id), isTrue);
    runtime.finishTurn(id, error: '摘要失败');
    expect(await failed, isFalse);
    expect(c.isCompacting(id), isFalse);
    expect(c.recordById(id)!.sessionId, original);
    final success = c.compactContext(id);
    await sent(3);
    expect(c.isCompacting(id), isTrue);
    runtime.finishTurn(id, assistantText: '已完成第一步，待测试');
    expect(await success, isTrue);
    expect(c.isCompacting(id), isFalse);
    runtime.autoRespond = true;
    await c.sendMessage(id, '请继续');
    expect(runtime.sentPrompts.last.$2, contains('已完成第一步，待测试'));
    expect(c.recordById(id)!.sessionId, isNot(original));
    await c.resetContext(id, carryHistory: false);
    await c.sendMessage(id, '新任务');
    final side = (await c.startRelated(id))!;
    await c.sendMessage(side, '追问');
    expect(runtime.sentPrompts.last.$2, contains('新任务'));
    expect(runtime.sentPrompts.last.$2, isNot(contains('第一步')));
    expect(c.messagesFor(id).last.text, '目标 A');
    for (final item
        in c
            .messagesFor(id)
            .where((m) => m.text == '目标 A' || m.text == '请继续')) {
      final branch = (await c.startRelated(
        id,
        throughMessageId: item.id,
        reveal: false,
      ))!;
      expect(c.recordById(branch)!.thread.pendingContext, isEmpty);
    }
  });

  test('交接截断时保住原始目标和最新进展，按消息边界增量，屏蔽思考、错误和工具参数', () {
    final messages = [
      ChatMessageModel.assistantMessage(
        '刚刚做完测试',
        id: 'recent',
        reasoningContent: 'hiddenThought',
      ),
      ChatMessageModel(
        id: 'f',
        user: 2,
        type: 1,
        isError: true,
        content: const {'text': 'internalDiagnostic'},
      ),
      ChatMessageModel(
        id: 'tool',
        user: 2,
        type: 2,
        content: const {'text': 'rawToolCall'},
      ),
      for (var i = 30; i > 0; i--)
        ChatMessageModel.assistantMessage('引号"\n🌱' * 470, id: 'item$i'),
      ChatMessageModel.userMessage('最初任务', id: 'goal'),
    ];
    final handoff = DesktopHandoff.compose(
      messages,
      const DesktopThreadContext(),
      maxChars: 1260,
    );
    expect(handoff.length, lessThanOrEqualTo(1260));
    expect(handoff, contains('最初任务'));
    expect(handoff, contains('刚刚做完测试'));
    expect(handoff, contains('context_read'));
    expect(handoff, isNot(contains('hiddenThought')));
    expect(handoff, isNot(contains('internalDiagnostic')));
    expect(handoff, isNot(contains('rawToolCall')));
    for (final line
        in handoff.split('\n').where((line) => line.startsWith('{'))) {
      final row = jsonDecode(line);
      expect(row['id'], isNotEmpty);
      expect((row['text'] as String).contains('�'), isFalse);
    }
    final delta = DesktopHandoff.compose(
      messages,
      const DesktopThreadContext(),
      sinceItemId: 'item30',
    );
    expect(delta, contains('刚刚做完测试'));
    expect(delta, isNot(contains('最初任务')));
    final cleared = const DesktopThreadContext().copyWith(
      resetHistory: true,
      boundaryItemId: 'item5',
    );
    final later = DesktopThreadContext.fromJson(
      cleared.copyWith(boundaryItemId: 'item26', summary: '新的摘要').toJson(),
    );
    expect(DesktopHandoff.compose(messages, later), isNot(contains('最初任务')));
    expect(
      () => DesktopHandoff.page(messages, later, itemId: 'goal'),
      throwsFormatException,
    );
    expect(
      DesktopHandoff.page(messages, later, itemId: 'item6')['role'],
      'assistant',
    );
  });

  test('历史分页保留非 BMP 字符，拒绝越界以及跨会话读取，授权在父轮结束时失效', () async {
    final content = 'a' * 11999 + '🌱最后';
    final messages = [
      ChatMessageModel.userMessage(content, id: 'long'),
      ChatMessageModel.userMessage('old', id: 'old'),
    ];
    final page = DesktopHandoff.page(
      messages,
      const DesktopThreadContext(),
      itemId: 'long',
    );
    expect(page['nextOffset'], 11999);
    expect(
      DesktopHandoff.page(
        messages,
        const DesktopThreadContext(),
        itemId: 'long',
        offset: 11999,
      )['text'],
      '🌱最后',
    );
    expect(
      () => DesktopHandoff.page(
        messages,
        const DesktopThreadContext(),
        itemId: 'long',
        offset: 12000,
      ),
      throwsFormatException,
    );
    final before = DesktopHandoff.page(
      messages,
      const DesktopThreadContext(),
      limit: 1,
    )['nextBefore'];
    expect(
      (DesktopHandoff.page(
                messages,
                const DesktopThreadContext(),
                before: before,
              )['items']
              as List)
          .single['id'],
      'old',
    );

    await c.sendMessage(id, '不再携带这条消息');
    final old = c.messagesFor(id).last.id;
    await c.resetContext(id, carryHistory: false);
    await c.sendMessage(id, '新的目标');
    final item = c.messagesFor(id).firstWhere((m) => m.text == '新的目标');
    runtime.autoRespond = false;
    final running = c.sendMessage(id, '继续');
    await sent(3);
    Future<Map<String, dynamic>> invoke(Map<String, dynamic> args) =>
        c.runAgentTool(id, 'context_read', args);
    await expectLater(invoke({'itemId': item.id}), throwsStateError);
    await expectLater(
      invoke({'conversationId': 'other'}),
      throwsFormatException,
    );
    await expectLater(invoke({'itemId': old}), throwsFormatException);
    c.confirmAgentAction = (origin, question, detail) async =>
        origin == id && detail.contains('新的目标');
    expect((await invoke({'itemId': item.id}))['text'], '新的目标');
    final approval = Completer<bool>();
    c.confirmAgentAction = (origin, question, detail) => approval.future;
    final stale = expectLater(invoke({'itemId': item.id}), throwsStateError);
    runtime.finishTurn(id, assistantText: '完成');
    await running;
    approval.complete(true);
    await stale;
    await expectLater(invoke({}), throwsStateError);
  });

  test('运行中追加、编辑、前移，当前轮结束后按顺序单发，保留输入中的新草稿', () async {
    runtime.autoRespond = false;
    final first = c.submitComposer(id, '第一轮');
    await sent(1);
    await c.submitComposer(id, '第二轮');
    await c.submitComposer(id, '第三轮');
    final last = c.queuedFor(id).last.id;
    await c.changeQueued(id, last, text: '改后优先', position: 0);
    c.setDraft(id, '正在编辑');
    expect(runtime.sentPrompts, hasLength(1));
    runtime.finishTurn(id, assistantText: 'A');
    expect(await first, isTrue);
    await sent(2);
    expect(c.draftFor(id), '正在编辑');
    runtime.finishTurn(id, assistantText: 'B');
    await sent(3);
    runtime.finishTurn(id, assistantText: 'C');
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts.map((p) => p.$2), ['第一轮', '改后优先', '第二轮']);
    expect(c.queuedFor(id), isEmpty);
    expect(store.loadWorkbenchItems('outbox.$id'), isEmpty);
    expect(c.draftFor(id), '正在编辑');
  });

  test('终止不自动重发，重启后显式继续，失败前保留待发内容，恢复附件', () async {
    runtime.autoRespond = false;
    final first = c.submitComposer(id, '第一轮');
    await sent(1);
    c.addAttachmentPath(id, '${dir.path}/note.md');
    await c.submitComposer(id, '第二轮');
    await c.cancel(id);
    await first;
    expect(c.queuePaused(id), isTrue);
    await stop();
    await start();
    expect(c.queuePaused(id), isTrue);
    expect(runtime.sentPrompts, isEmpty);
    runtime.sendFailureTextFragment = '第二轮';
    c.resumeOutbox(id);
    await c.drainBackgroundTasks();
    expect(c.queuePaused(id), isTrue);
    final restored = c.queuedFor(id).single;
    expect(restored.text, '第二轮');
    await c.returnQueuedToDraft(id, restored.id);
    expect(c.draftFor(id), '第二轮');
    expect(c.attachmentsFor(id).single.path, endsWith('note.md'));
  });

  test('优先发送等待官方取消后再发送，运行时拒绝切换', () async {
    runtime.autoRespond = false;
    final first = c.submitComposer(id, '原任务');
    await sent(1);
    await c.submitComposer(id, '普通');
    await c.submitComposer(id, '优先');
    expect(await c.setModel(id, 'model-b'), isFalse);
    await c.prioritizeQueued(id, c.queuedFor(id).last.id);
    await first;
    await sent(2);
    expect(runtime.canceledIds, [id]);
    expect(runtime.sentPrompts.last.$2, '优先');
    expect(c.queuedFor(id).single.text, '普通');
    runtime.autoRespond = true;
    runtime.finishTurn(id);
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts.last.$2, '普通');
  });

  test('独立侧聊继承快照、回复只进父草稿，子任务随父取消，侧聊继续', () async {
    await c.sendMessage(id, '父消息');
    final side = (await c.startRelated(id))!;
    expect(c.sideConversation?.id, side);
    expect(c.selectedConversationId, id);
    await c.sendMessage(side, '独立追问');
    expect(runtime.sentPrompts.last.$2, contains('父消息'));
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(1));
    c.setDraft(id, '原草稿');
    expect(c.bringResultToParent(side), isTrue);
    expect(c.draftFor(id), contains('原草稿'));
    expect(c.draftFor(id), contains('已完成分析'));
    final child = (await c.startRelated(
      id,
      kind: DesktopThreadKind.delegated,
    ))!;
    c.setPermissionPolicy(child, DesktopPermissionPolicy.allow);
    expect(c.recordById(child)!.permissionPolicy, DesktopPermissionPolicy.ask);
    runtime.autoRespond = false;
    final a = c.sendMessage(child, '子任务');
    final b = c.sendMessage(side, '侧聊继续');
    await sent(4);
    await c.cancel(id);
    await a;
    expect(runtime.canceledIds, [child]);
    expect(runtime.lookup(side)!.busy, isTrue);
    runtime.finishTurn(side);
    await b;
    await c.deleteConversation(id);
    expect(c.recordById(child)!.thread.parentId, isNull);
    expect(c.recordById(side)!.thread.parentId, isNull);
  });

  DesktopSchedule job({
    String name = 'daily',
    DesktopRepeat repeat = DesktopRepeat.daily,
    DesktopDestination destination = DesktopDestination.current,
    bool tree = false,
  }) => DesktopSchedule(
    id: name,
    title: name,
    prompt: '任务 $name',
    cwd: dir.path,
    presetId: c.recordById(id)!.presetId,
    timing: DesktopTiming(
      repeat: repeat,
      start: now.add(const Duration(minutes: 5)),
      minutes: 10,
    ),
    destination: destination,
    threadId: destination == DesktopDestination.separate ? null : id,
    worktree: tree,
  );

  test('更新和移除本地命令时保留草稿并暂停计划，重启也不执行已删除的命令', () async {
    const old = AgentCliPreset(
      id: 'custom-runner',
      name: '实验',
      executable: 'run-one',
    );
    Future<void> apply(List<AgentCliPreset> presets) => c.applySettings(
      themeModeName: 'system',
      sendWithEnterValue: true,
      defaultPresetIdValue: old.id,
      customPresetsValue: presets,
      presetOverridesValue: {},
    );
    await apply([old]);
    expect(await c.updateConversationPreset(id, old), isTrue);
    await c.saveSchedule(job());
    runtime.autoRespond = false;
    final running = c.sendMessage(id, '讨论旧项目');
    await sent(1);
    await expectLater(apply([]), throwsStateError);
    expect(c.customPresets.single.id, old.id);
    expect(c.schedules.single.enabled, isTrue);
    runtime.finishTurn(id, assistantText: '旧项目的结论');
    await running;
    c.setDraft(id, '保留草稿');
    await apply([old.copyWith(executable: 'run-two')]);
    expect(c.schedules.single.enabled, isFalse);
    expect(c.recordById(id)!.sessionId, isNull);
    expect(c.recordById(id)!.thread.pendingContext, contains('旧项目的结论'));
    await c.ensureSessionOpen(id);
    expect(runtime.openCalls.last.executable, 'run-two');
    expect(runtime.openCalls.last.sessionId, isNull);
    await c.saveSchedule(job());
    await apply([]);
    expect(c.schedules.single.enabled, isFalse);
    expect(c.defaultPresetId, isNot(old.id));
    expect(c.draftFor(id), '保留草稿');
    expect(runtime.lookup(id), isNull);
    await stop();
    await start();
    final reopened = await c.ensureSessionOpen(id);
    expect(reopened, isNull);
    expect(c.openErrors[id], contains('已移除'));
    expect(c.draftFor(id), '保留草稿');
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(1));
    expect(runtime.openCalls, isEmpty);
    await c.updateConversationPreset(id, c.effectivePresets.first);
    expect(runtime.openCalls.single.sessionId, isNull);
    expect(c.recordById(id)!.thread.pendingContext, contains('旧项目的结论'));
    expect(runtime.sentPrompts, isEmpty);
  });

  test('本地时间计划覆盖每周、工作日、跨月、错过多次间隔和单次', () {
    final fri = DateTime(2030, 1, 4, 10);
    expect(fri.weekday, DateTime.friday);
    expect(
      DesktopTiming(repeat: DesktopRepeat.weekdays, start: fri).after(fri),
      DateTime(2030, 1, 7, 10),
    );
    expect(
      DesktopTiming(
        repeat: DesktopRepeat.weekly,
        start: fri,
        weekdays: const {5},
      ).after(fri),
      DateTime(2030, 1, 11, 10),
    );
    expect(
      DesktopTiming(repeat: DesktopRepeat.once, start: fri).after(fri),
      isNull,
    );
    expect(
      DesktopTiming(
        repeat: DesktopRepeat.daily,
        start: fri,
      ).after(DateTime(2030, 1, 31, 11)),
      DateTime(2030, 2, 1, 10),
    );
    expect(
      DesktopTiming(
        repeat: DesktopRepeat.interval,
        start: fri,
        minutes: 10,
      ).after(DateTime(2030, 2, 1, 11)),
      DateTime(2030, 2, 1, 11, 10),
    );
  });

  test('定时任务重启后补发一次，竞争唤醒不重复触发，支持停用、手动执行、删除', () async {
    await c.saveSchedule(job());
    await stop();
    now = now.add(const Duration(days: 3, hours: 1));
    await start();
    c.setDraft(id, '原草稿');
    await Future.wait([c.runDueSchedules(), c.runDueSchedules()]);
    expect(runtime.sentPrompts, [(id, '任务 daily')]);
    expect(c.draftFor(id), '原草稿');
    expect(c.schedules.single.next, DateTime(2030, 1, 8, 9, 5));
    expect(c.schedules.single.latest?.status, DesktopRunStatus.succeeded);
    await c.enableSchedule('daily', false);
    now = now.add(const Duration(days: 2));
    await c.runDueSchedules();
    expect(runtime.sentPrompts, hasLength(1));
    expect(await c.runSchedule('daily'), isTrue);
    expect(c.schedules.single.enabled, isFalse);
    expect(c.schedules.single.runs, hasLength(2));
    await c.deleteSchedule('daily');
    expect(c.schedules, isEmpty);
  });

  test('到点时目标忙则排队，排队状态重启可恢复，手动继续后更新成真实结果', () async {
    runtime.autoRespond = false;
    final first = c.sendMessage(id, '现有任务');
    await sent(1);
    await c.saveSchedule(job(repeat: DesktopRepeat.once));
    now = now.add(const Duration(minutes: 5));
    await c.runDueSchedules();
    expect(c.queuedFor(id).single.text, '任务 daily');
    expect(c.schedules.single.enabled, isFalse);
    expect(c.schedules.single.latest?.status, DesktopRunStatus.queued);
    await c.cancel(id);
    await first;
    await stop();
    await start();
    await c.runDueSchedules();
    expect(c.schedules.single.latest?.status, DesktopRunStatus.queued);
    expect(runtime.sentPrompts, isEmpty);
    c.resumeOutbox(id);
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts, [(id, '任务 daily')]);
    expect(c.schedules.single.latest?.status, DesktopRunStatus.succeeded);
  });

  test('连接启动过程可以停止定时任务且不会提交或重新排队', () async {
    await c.saveSchedule(job());
    final gate = runtime.openBarrier = Completer<void>();
    final running = c.runSchedule('daily');
    for (var i = 0; i < 200 && !c.isSending(id); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    expect(c.isSending(id), isTrue);
    await c.stopScheduleRun('daily');
    expect(await running, isFalse);
    gate.complete();
    await c.ensureSessionOpen(id);
    expect(c.schedules.single.latest?.status, DesktopRunStatus.cancelled);
    expect(c.queuedFor(id), isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    expect(await c.sendMessage(id, '正常对话'), isTrue);
    expect(runtime.sentPrompts, [(id, '正常对话')]);
  });

  test('停止排队任务不会中止其他用户轮，已获准启动的任务由 ACP 取消', () async {
    runtime.autoRespond = false;
    final manual = c.sendMessage(id, '继续原本的工作');
    await sent(1);
    await c.saveSchedule(job());
    await c.runSchedule('daily');
    expect(c.queuedFor(id), hasLength(1));
    await c.stopScheduleRun('daily');
    expect(runtime.canceledIds, isEmpty);
    expect(c.queuedFor(id), isEmpty);
    expect(c.schedules.single.latest?.status, DesktopRunStatus.cancelled);
    runtime.finishTurn(id, assistantText: '原轮已完成');
    expect(await manual, isTrue);
    final again = c.runSchedule('daily');
    await sent(2);
    await c.stopScheduleRun('daily');
    expect(await again, isFalse);
    expect(runtime.canceledIds, [id]);
    expect(c.schedules.single.latest?.status, DesktopRunStatus.cancelled);
  });

  test('定时执行失败保留说明，不覆盖会话草稿，不向切换后的提供商发送', () async {
    await c.saveSchedule(job());
    final other = c.effectivePresets.firstWhere(
      (p) => p.id != c.recordById(id)!.presetId,
    );
    await c.updateConversationPreset(id, other);
    c.setDraft(id, '草稿');
    now = now.add(const Duration(hours: 1));
    await c.runDueSchedules();
    expect(c.schedules.single.latest?.status, DesktopRunStatus.failed);
    expect(runtime.sentPrompts, isEmpty);
    expect(c.draftFor(id), '草稿');
  });

  test('定时任务新会话不抢焦点，重置会话保留历史并使用新 ACP 会话', () async {
    await c.sendMessage(id, '旧内容');
    final session = c.recordById(id)!.sessionId;
    await c.saveSchedule(
      job(name: 'fresh', destination: DesktopDestination.fresh),
    );
    await c.saveSchedule(
      job(name: 'new', destination: DesktopDestination.separate),
    );
    now = now.add(const Duration(hours: 1));
    await c.runDueSchedules();
    expect(c.selectedConversationId, id);
    expect(c.recordById(id)!.sessionId, isNot(session));
    expect(c.messagesFor(id).last.text, '旧内容');
    expect(c.schedules.map((p) => p.latest?.status).toSet(), {
      DesktopRunStatus.succeeded,
    });
    final child = c.scheduleById('new')!.latest!.conversationId!;
    expect(child, isNot(id));
    expect(c.recordById(child)!.thread.taskId, 'new');
  });
}
