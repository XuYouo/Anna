import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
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
    await c.setAutoCompact(b, true);
    expect(c.registryFlagsFor(c.recordById(b)!), {
      'CODEX_HOME': folder.path,
      'CODEX_ACP_PROMPT_SUGGESTIONS': 'false',
      'OMNI_CODEX_BACKGROUND_COMPACTION': '1',
    });
    expect(c.registryFlagsFor(c.recordById(a)!), isEmpty);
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

  test('子模型选项已失效时保留任务，删除子任务回到父会话', () async {
    final worker = (await c.startRelated(
      id,
      kind: DesktopThreadKind.delegated,
      reveal: false,
      inherit: false,
      childConfig: {'reasoning_effort': 'high'},
    ))!;
    await c.createConversation(cwd: dir.path, title: '别的工作');
    c.selectConversation(worker, ensureOpen: false);
    expect(await c.sendMessage(worker, '检查选项', delegatedLaunch: true), isFalse);
    expect(c.openErrors[worker], contains('reasoning_effort'));
    expect(c.draftFor(worker), '检查选项');
    expect(runtime.sentPrompts, isEmpty);
    await c.deleteConversation(worker);
    expect(c.selectedConversationId, id);
  });

  test('委派到独立工作树时固定已提交内容、子模型及分支，原目录保留本地修改', () async {
    final repo = await Directory('${dir.path}/project').create();
    Future<String> git(List<String> args, {String? cwd}) async {
      final output = await Process.run(
        'git',
        args,
        workingDirectory: cwd ?? repo.path,
        environment: const {
          'GIT_CONFIG_GLOBAL': '/dev/null',
          'GIT_CONFIG_NOSYSTEM': '1',
        },
      );
      expect(output.exitCode, 0, reason: output.stderr.toString());
      return output.stdout.toString().trim();
    }

    final source = File('${repo.path}/example.txt');
    await git(['init', '-b', 'main']);
    await source.writeAsString('committed');
    await git(['add', 'example.txt']);
    await git([
      '-c',
      'user.name=Test',
      '-c',
      'user.email=test@example.invalid',
      'commit',
      '-m',
      'fixture',
    ]);
    await source.writeAsString('uncommitted');
    final parent = (await c.createConversation(cwd: repo.path))!;
    runtime.autoRespond = false;
    final primary = c.sendMessage(parent, '分开检查');
    await sent(1);
    c.confirmAgentAction = (owner, _, details) async =>
        owner == parent && details.contains('HEAD');
    final start = await c.runAgentTool(parent, 'delegate_task', {
      'task': '检查已提交的实现',
      'isolation': 'worktree',
      'target': {'model': 'model-b'},
    });
    final worker = c.recordById(start['taskId'] as String)!;
    await sent(2);
    expect(worker.cwd, isNot(repo.path));
    expect(worker.thread.branch, startsWith('omni-dispatch/'));
    expect(
      await git(['branch', '--show-current'], cwd: worker.cwd),
      worker.thread.branch,
    );
    expect(await File('${worker.cwd}/example.txt').readAsString(), 'committed');
    expect(await source.readAsString(), 'uncommitted');
    expect(runtime.lookup(worker.id)?.currentModelId, 'model-b');
    expect(runtime.lookup(parent)?.currentModelId, 'model-a');
    runtime.finishTurn(worker.id, assistantText: '已检查');
    final result = await c.runAgentTool(parent, 'task_wait', {
      'taskId': worker.id,
      'timeoutMs': 5000,
    });
    expect(result['result'], '已检查');
    runtime.finishTurn(parent, assistantText: '已汇总');
    await primary;
    expect(runtime.sentPrompts, hasLength(2));
  });

  test('模型引用识别中文紧邻文本、引号和成对括号，忽略代码、文件和邮件', () async {
    final provider = c.recordById(id)!.presetId;
    c.saveModelPreferences(
      provider,
      c.modelPreferences(provider).copyWith(custom: {'org/demo[1m]'}),
    );
    final tagged = '@model-b:$provider';
    final long = 'model:$provider/org/demo[1m]';
    final prompt = '请交给$tagged检查，再请“$long”复核。($tagged)';
    await c.sendMessage(id, prompt);
    final sent = runtime.sentPrompts.single.$2;
    expect(sent, contains('"model":"org/demo[1m]"'));
    expect('"model":"model-b"'.allMatches(sent), hasLength(1));
    expect(sent, endsWith(prompt));
    const fences = '```';
    final example =
        'user@model-b @model-b.dart `$tagged` $fences\n$long\n$fences';
    await c.sendMessage(id, example);
    expect(runtime.sentPrompts.last.$2, example);
  });

  test('委派沿用当前模型速度，换模型或清空选项时不自动加速，尊重显式选择与已保存偏好', () async {
    runtime.autoRespond = false;
    void speed(String current) {
      runtime.initialConfigOptions = [
        {
          'category': 'speed',
          'id': 'fast-mode',
          'currentValue': current,
          'options': [
            for (final v in ['off', 'fast', 'ultrafast', 'flex'])
              {'value': v, 'name': v},
          ],
        },
      ];
    }

    speed('fast');
    final primary = c.sendMessage(id, '分配任务');
    await sent(1);
    c.confirmAgentAction = (owner, title, details) async => owner == id;
    var count = 1;
    Future<void> check(Map<String, dynamic> target, String expected) async {
      final task = await c.runAgentTool(id, 'delegate_task', {
        'task': '检查',
        'target': target,
      });
      await sent(++count);
      final child = task['taskId'] as String;
      expect(
        runtime.lookup(child)!.configOptions.single['currentValue'],
        expected,
      );
      runtime.finishTurn(child, assistantText: '完成');
      await c.runAgentTool(id, 'task_wait', {
        'taskId': child,
        'timeoutMs': 5000,
      });
    }

    await check({'model': 'model-b'}, 'off');
    await check({}, 'fast');
    await check({'options': []}, 'off');
    await check({
      'model': 'model-b',
      'options': {'fast-mode': 'ultrafast'},
    }, 'ultrafast');
    speed('flex');
    await check({'model': 'model-b'}, 'flex');
    final provider = c.recordById(id)!.presetId;
    c.saveModelPreferences(
      provider,
      c
          .modelPreferences(provider)
          .copyWith(selected: 'model-b', values: {'fast-mode': 'ultrafast'}),
    );
    final caps = await c.runAgentTool(id, 'orchestrator_capabilities', {});
    final active = (caps['providers'] as List).singleWhere((p) => p['current']);
    final models = active['models'] as List;
    final model = models.singleWhere((m) => m['id'] == 'model-b');
    expect(model['options'].single['default'], 'ultrafast');
    await check({'model': 'model-b'}, 'ultrafast');
    runtime.finishTurn(id);
    await primary;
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

  test('显式继承仍需审批，仅传此前的历史，续派复用子会话', () async {
    await c.sendMessage(id, '已确认的用户要求');
    c.setPermissionPolicy(id, DesktopPermissionPolicy.allow);
    runtime.autoRespond = false;
    final running = c.sendMessage(id, '主线本轮内部说明');
    await sent(2);
    const args = {'task': '单独核验', 'inheritContext': true};
    await expectLater(
      c.runAgentTool(id, 'delegate_task', args),
      throwsStateError,
    );
    expect(c.childrenOf(id), isEmpty);
    c.confirmAgentAction = (owner, title, details) async =>
        owner == id && details.contains('本轮之前');
    final result = await c.runAgentTool(id, 'delegate_task', args);
    final child = result['taskId'] as String;
    await sent(3);
    final opened = c.recordById(child)!.sessionId;
    expect(runtime.sentPrompts.last.$2, contains('已确认的用户要求'));
    expect(runtime.sentPrompts.last.$2, isNot(contains('主线本轮内部说明')));
    expect(runtime.sentPrompts.last.$2, endsWith('单独核验'));
    expect(c.recordById(child)!.thread.pendingContext, isEmpty);
    await expectLater(
      c.runAgentTool(child, 'context_read', {'source': 'parent'}),
      throwsStateError,
    );
    await c.runAgentTool(id, 'task_send', {'taskId': child, 'message': '追加测试'});
    runtime.finishTurn(child, assistantText: '结果一');
    await sent(4);
    expect(c.recordById(child)!.sessionId, opened);
    expect(runtime.sentPrompts.last, (child, '追加测试'));
    runtime.finishTurn(child, assistantText: '全部完成');
    await c.runAgentTool(id, 'task_wait', {'taskId': child, 'timeoutMs': 5000});
    runtime.finishTurn(id);
    await running;
  });

  test('同一委派请求并发重入和后续重复查询都只执行一次，异步结果不抢占父轮', () async {
    runtime.autoRespond = false;
    final primary = c.sendMessage(id, '分配任务');
    await sent(1);
    c.setDraft(id, '不要覆盖');
    final approved = Completer<bool>();
    var count = 0;
    c.confirmAgentAction = (owner, title, details) async {
      count++;
      return approved.future;
    };
    final args = {
      'task': '检查',
      'clientRequestId': 'check-1',
      'role': 'review',
      'target': jsonEncode({
        'providerInstanceId': c.recordById(id)!.presetId,
        'options': {},
      }),
    };
    final first = c.runAgentTool(id, 'delegate_task', args);
    final second = c.runAgentTool(id, 'delegate_task', args);
    approved.complete(true);
    final result = await first;
    final target = result['taskId'] as String;
    expect((await second)['taskId'], target);
    expect((await c.runAgentTool(id, 'delegate_task', args))['taskId'], target);
    expect(count, 1);
    await sent(2);
    expect(runtime.sentPrompts.last, (
      target,
      'Act as the review sub-agent for this task.\n\n检查',
    ));
    expect(c.recordById(target)!.thread.parentTurns, [
      runtime.lookup(id)!.activePromptId,
    ]);
    c.setConversationArchived(id, true);
    expect(c.recordById(id)!.archived, isFalse);
    expect(await c.removeProject(dir.path), isFalse);
    expect(c.childrenOf(id).single.id, target);
    runtime.finishTurn(target, assistantText: '子任务结果');
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts, hasLength(2));
    runtime.finishTurn(id, assistantText: '先完成别的工作');
    await primary;
    await sent(3);
    expect(runtime.sentPrompts.last.$1, id);
    expect(runtime.sentPrompts.last.$2, contains('子任务结果'));
    expect(c.draftFor(id), '不要覆盖');
    runtime.finishTurn(id, assistantText: '总结');
    await c.drainBackgroundTasks();
    expect(c.hasActiveSubagents(id), isFalse);
    expect(c.childrenOf(id), hasLength(1));
    c.setConversationArchived(id, true);
    expect(c.recordById(id)!.archived, isTrue);
  });

  test('孙任务完成只唤醒直接上级，上级提交最终答复后再唤醒根会话', () async {
    runtime.autoRespond = false;
    c.confirmAgentAction = (_, _, _) async => true;
    final primary = c.sendMessage(id, '拆分');
    await sent(1);
    final worker =
        (await c.runAgentTool(id, 'delegate_task', {'task': '检查'}))['taskId']
            as String;
    await sent(2);
    final leaf =
        (await c.runAgentTool(worker, 'delegate_task', {
              'task': '复核',
            }))['taskId']
            as String;
    await sent(3);
    runtime.finishTurn(worker, assistantText: '等待复核');
    await Future<void>.delayed(Duration.zero);
    final interim = await c.runAgentTool(id, 'task_status', {'taskId': worker});
    expect(interim['workState'], 'waiting_for_children');
    expect(interim['result'], isNull);
    runtime.finishTurn(id, assistantText: '等待检查');
    await primary;
    runtime.finishTurn(leaf, assistantText: '复核结果');
    await sent(4);
    expect(runtime.sentPrompts.last.$1, worker);
    expect(runtime.sentPrompts.last.$2, contains('复核结果'));
    runtime.finishTurn(worker, assistantText: '最终报告');
    await sent(5);
    expect(runtime.sentPrompts.last.$1, id);
    expect(runtime.sentPrompts.last.$2, contains('最终报告'));
    expect(runtime.sentPrompts.last.$2, isNot(contains('等待复核')));
    runtime.finishTurn(id, assistantText: '已接收');
    await c.drainBackgroundTasks();
    expect(c.hasActiveSubagents(id), isFalse);
  });

  test('取消时移除父任务的待发追加指令，保留用户手动排队的消息', () async {
    runtime.autoRespond = false;
    c.confirmAgentAction = (_, _, _) async => true;
    final primary = c.sendMessage(id, '拆分');
    await sent(1);
    final worker =
        (await c.runAgentTool(id, 'delegate_task', {'task': '检查'}))['taskId']
            as String;
    await sent(2);
    await c.runAgentTool(id, 'task_send', {
      'taskId': worker,
      'message': '追加检查',
    });
    await c.queueMessage(worker, '手动排队');
    await c.cancel(id);
    await primary;
    await c.drainBackgroundTasks();
    expect(c.queuedFor(worker).map((p) => p.text), ['手动排队']);
    expect(c.queuePaused(worker), isTrue);
    expect(runtime.sentPrompts, hasLength(2));
  });

  test('等待超时不会停子任务，审批中提前返回，主动读取后不会再发结果', () async {
    runtime.autoRespond = false;
    c.confirmAgentAction = (_, _, _) async => true;
    final primary = c.sendMessage(id, '等待');
    await sent(1);
    final start = await c.runAgentTool(id, 'delegate_task', {
      'task': '查阅',
      'mode': 'wait',
      'timeoutMs': 100,
    });
    expect(start['waitTimedOut'], isTrue);
    final target = start['taskId'] as String;
    final args = {'taskId': target};
    final wait = c.runAgentTool(id, 'task_wait', args);
    runtime.emitPendingPermission(target, options: const []);
    expect((await wait)['pendingApproval'], isNotNull);
    (runtime.lookup(target)! as FakeDesktopSession).permission = null;
    runtime.finishTurn(target, assistantText: '查阅结果');
    await c.drainBackgroundTasks();
    final result = await c.runAgentTool(id, 'task_status', args);
    expect(result['workState'], 'result_available');
    expect(result['result'], '查阅结果');
    expect(
      jsonEncode(await c.runAgentTool(id, 'task_read', args)),
      contains('查阅结果'),
    );
    runtime.finishTurn(id, assistantText: '完成');
    await primary;
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts, hasLength(2));
  });

  test('跨层委派遵守权限上限，停止父任务时递归取消，拒绝未知模型与远端', () async {
    runtime.autoRespond = false;
    c.confirmAgentAction = (_, _, _) async => true;
    final primary = c.sendMessage(id, '父任务');
    await sent(1);
    final capabilities = await c.runAgentTool(
      id,
      'orchestrator_capabilities',
      {},
    );
    expect(capabilities['providers'], isNotEmpty);
    for (final field in [
      {'isolation': 'invalid'},
      {'mode': 'invalid'},
      {'runtimeMode': 'full-access'},
      {
        'target': {'environmentId': 'missing'},
      },
      {
        'target': {'model': 'hidden'},
      },
      {
        'target': {
          'options': {'mode': 'yolo'},
        },
      },
    ]) {
      await expectLater(
        c.runAgentTool(id, 'delegate_task', {'task': '失败', ...field}),
        throwsA(anything),
      );
    }
    expect(c.childrenOf(id), isEmpty);
    final worker =
        (await c.runAgentTool(id, 'delegate_task', {'task': '子任务'}))['taskId']
            as String;
    await sent(2);
    final nested =
        (await c.runAgentTool(worker, 'delegate_task', {
              'task': '孙任务',
            }))['taskId']
            as String;
    await sent(3);
    expect(c.delegatedDescendants(id).map((c) => c.id), [worker, nested]);
    c.setPermissionPolicy(nested, DesktopPermissionPolicy.allow);
    expect(c.recordById(nested)!.permissionPolicy, DesktopPermissionPolicy.ask);
    final waiting = c.runAgentTool(id, 'task_wait', {'taskId': worker});
    final check = expectLater(waiting, throwsStateError);
    await c.cancel(id);
    await check;
    await primary;
    await c.drainBackgroundTasks();
    expect(runtime.canceledIds, unorderedEquals([id, worker, nested]));
    expect(runtime.sentPrompts, hasLength(3));
  });

  test('父级收紧权限会覆盖已归档的后代、活动连接及重新打开的会话', () async {
    c.setPermissionPolicy(id, DesktopPermissionPolicy.allow);
    Future<String> worker(String owner) async => (await c.startRelated(
      owner,
      kind: DesktopThreadKind.delegated,
      childPolicy: DesktopPermissionPolicy.allow,
      reveal: false,
    ))!;
    final child = await worker(id);
    final leaf = await worker(child);
    await c.ensureSessionOpen(leaf);
    expect(
      runtime.lookup(leaf)!.permissionPolicy,
      DesktopPermissionPolicy.allow,
    );
    c.setConversationArchived(leaf, true);
    c.setConversationArchived(child, true);
    expect(c.childrenOf(id), isEmpty);
    c.setPermissionPolicy(id, DesktopPermissionPolicy.edits);
    expect(c.recordById(leaf)!.permissionPolicy, DesktopPermissionPolicy.edits);
    expect(
      runtime.lookup(leaf)!.permissionPolicy,
      DesktopPermissionPolicy.edits,
    );
    await stop();
    await start();
    c.setConversationArchived(child, false);
    c.setConversationArchived(leaf, false);
    c.setPermissionPolicy(id, DesktopPermissionPolicy.allow);
    expect(
      c.recordById(child)!.permissionPolicy,
      DesktopPermissionPolicy.edits,
    );
    expect(c.recordById(leaf)!.permissionPolicy, DesktopPermissionPolicy.edits);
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

  test('连续切换与冷恢复保留每个 Agent 的交接位置，原生命令延迟交接', () async {
    final first = c.presetById(c.recordById(id)!.presetId);
    final other = c.effectivePresets.firstWhere((p) => p.id != first.id);
    await c.sendMessage(id, '仅 A 已知');
    final original = c.recordById(id)!.sessionId;
    await c.updateConversationPreset(id, other);
    final b = c.recordById(id)!.sessionId;
    expect(await c.submitComposer(id, '/compact'), isFalse);
    expect(runtime.sentPrompts, hasLength(1));
    expect(await c.submitComposer(id, '/help'), isTrue);
    expect(runtime.sentPrompts.last.$2, '/help');
    expect(c.recordById(id)!.thread.pendingContext, contains('仅 A 已知'));
    runtime.controlledSessions[id]!.commands = [
      {'name': 'git/scan'},
    ];
    await c.submitComposer(id, '/git/scan current');
    expect(runtime.sentPrompts.last.$2, '/git/scan current');
    await c.submitComposer(id, '/tmp/project/file.dart');
    expect(runtime.sentPrompts.last.$2, contains('仅 A 已知'));
    expect(runtime.sentPrompts.last.$2, isNot(contains('/help')));
    await c.updateConversationPreset(id, first);
    expect(c.recordById(id)!.sessionId, original);
    await c.updateConversationPreset(id, other);
    expect(c.recordById(id)!.sessionId, b);
    await c.sendMessage(id, '来自 B 的补充');
    await stop();
    await start();
    await c.updateConversationPreset(id, first);
    expect(runtime.openCalls.last.sessionId, original);
    await c.sendMessage(id, '继续处理');
    final transfer = runtime.sentPrompts.last.$2;
    expect(transfer, contains('来自 B 的补充'));
    expect(transfer, contains('/tmp/project/file.dart'));
    expect(transfer, isNot(contains('仅 A 已知')));
    expect(transfer, contains('/\u2060help'));
    await c.sendMessage(id, '下一轮');
    expect(runtime.sentPrompts.last.$2, '下一轮');
  });

  test('发送前拒绝保留交接，已提交的轮次取消或重启都不再次携带交接', () async {
    final first = c.recordById(id)!.presetId;
    final other = c.effectivePresets.firstWhere((p) => p.id != first);
    await c.sendMessage(id, '需要移交的约束');
    await c.updateConversationPreset(id, other);
    runtime.sendFailureTextFragment = '未入场';
    expect(await c.sendMessage(id, '未入场'), isFalse);
    expect(c.recordById(id)!.thread.pendingContext, contains('需要移交的约束'));
    expect(runtime.sentPrompts, hasLength(1));
    runtime.sendFailureTextFragment = null;
    runtime.autoRespond = false;
    final active = c.sendMessage(id, '已提交');
    await sent(2);
    expect(runtime.sentPrompts.last.$2, contains('需要移交的约束'));
    expect(c.recordById(id)!.thread.pendingContext, isEmpty);
    await c.cancel(id);
    await active;
    await stop();
    await start();
    expect(c.recordById(id)!.thread.pendingContext, isEmpty);
    await c.sendMessage(id, '重新开始');
    expect(runtime.sentPrompts.last.$2, '重新开始');
    final users = c.messagesFor(id).where((m) => m.user == 1);
    expect(users.map((m) => m.text), ['重新开始', '已提交', '需要移交的约束']);
  });

  test('目标会话接近满载时先换新会话再交接，用户请求只发送一次', () async {
    final first = c.presetById(c.recordById(id)!.presetId);
    final other = c.effectivePresets.firstWhere((p) => p.id != first.id);
    await c.sendMessage(id, '最初的工作');
    final session = runtime.controlledSessions[id]!;
    session.contextUsed = 31000;
    session.contextLimit = 64000;
    session.autoCompactThreshold = 32000;
    await c.updateConversationPreset(id, other);
    await c.sendMessage(id, '另一项工作');
    await c.updateConversationPreset(id, first);
    expect(runtime.openCalls.last.sessionId, session.sessionId);
    expect(await c.sendMessage(id, '请继续'), isTrue);
    expect(runtime.openCalls.last.sessionId, isNull);
    expect(c.recordById(id)!.sessionId, isNot(session.sessionId));
    expect(runtime.sentPrompts, hasLength(3));
    final text = runtime.sentPrompts.last.$2;
    expect(text, contains('最初的工作'));
    expect(text, contains('另一项工作'));
    expect('请继续'.allMatches(text), hasLength(1));
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(3));
  });

  test('原生命令跟普通消息一起排队，压缩成功后旧提供商会话不再恢复', () async {
    final first = c.presetById(c.recordById(id)!.presetId);
    final other = c.effectivePresets.firstWhere((p) => p.id != first.id);
    await c.sendMessage(id, '工作 A');
    await c.updateConversationPreset(id, other);
    runtime.autoRespond = false;
    final turn = c.submitComposer(id, '工作 B');
    await sent(2);
    final session = runtime.controlledSessions[id]!;
    session.commands = [
      {'name': 'compact'},
    ];
    session.supportsSteering = true;
    expect(await c.submitComposer(id, '/compact'), isTrue);
    expect(await c.submitComposer(id, '后续操作'), isTrue);
    expect(c.queuedFor(id).map((p) => p.text), ['/compact', '后续操作']);
    expect(runtime.sentPrompts, hasLength(2));
    runtime.finishTurn(id, assistantText: 'B 完成');
    await turn;
    await sent(3);
    expect(runtime.sentPrompts.last.$2, '/compact');
    expect(c.isCompacting(id), isTrue);
    session.lastCompaction = ChatMessageModel.cardMessage(
      const {
        'type': 'agent_tool_summary',
        'toolType': 'compaction',
        'status': 'success',
      },
      id: 'completed-compact',
      streamMeta: {'sessionId': session.sessionId},
    );
    runtime.finishTurn(id);
    await sent(4);
    expect(runtime.sentPrompts.last.$2, '后续操作');
    expect(runtime.lookup(id), session);
    runtime.finishTurn(id);
    await c.drainBackgroundTasks();
    expect(c.queuedFor(id), isEmpty);
    expect(c.recordById(id)!.thread.bookmarks, isEmpty);
    await c.updateConversationPreset(id, first);
    expect(runtime.openCalls.last.sessionId, isNull);
  });

  test('首次侧聊补上主线活动，普通分支仍固定，侧聊可经批准回读主线', () async {
    await c.sendMessage(id, '分支起点');
    runtime.autoRespond = false;
    final main = c.sendMessage(id, '正在进行的主线任务');
    await sent(2);
    final side = (await c.startRelated(id, reveal: false))!;
    expect(c.recordById(side)!.thread.inherited, isNot(contains('正在进行的主线任务')));
    final fork = (await c.startRelated(
      id,
      kind: DesktopThreadKind.fork,
      reveal: false,
    ))!;
    runtime.finishTurn(id, assistantText: '分支之后的主线结果');
    await main;
    runtime.autoRespond = true;
    await c.sendMessage(id, '第二条进展');
    await c.sendMessage(fork, '普通分支');
    expect(runtime.sentPrompts.last.$2, isNot(contains('第二条进展')));
    await c.sendMessage(side, '/help');
    expect(runtime.sentPrompts.last.$2, '/help');
    await c.sendMessage(side, '只回答问题');
    final input = runtime.sentPrompts.last.$2;
    expect(input, contains('side chat'));
    expect(input, contains('分支起点'));
    expect('正在进行的主线任务'.allMatches(input), hasLength(1));
    expect(input, contains('分支之后的主线结果'));
    expect(input, contains('第二条进展'));
    expect(input, endsWith('只回答问题'));
    final item = c.messagesFor(id).firstWhere((m) => m.text == '第二条进展');
    runtime.autoRespond = false;
    final next = c.sendMessage(side, '继续问');
    await sent(7);
    expect(runtime.sentPrompts.last.$2, '继续问');
    Future<Map<String, dynamic>> read() => c.runAgentTool(
      side,
      'context_read',
      {'source': 'parent', 'itemId': item.id},
    );
    await expectLater(read(), throwsStateError);
    c.confirmAgentAction = (origin, question, detail) async =>
        origin == side && detail.contains('第二条进展');
    expect((await read())['text'], '第二条进展');
    await c.resetContext(id, carryHistory: false);
    await expectLater(read(), throwsStateError);
    runtime.finishTurn(side);
    await next;
  });

  test('缓存过期后按选择先压缩再交付，保留仅对本次发送生效', () async {
    id = (await c.createConversation(
      cwd: dir.path,
      preset: c.presetById('claude-code'),
    ))!;
    final session = (await c.ensureSessionOpen(id))! as FakeDesktopSession;
    session
      ..commands = [
        {'name': 'compact'},
      ]
      ..contextUsed = 200000
      ..contextLimit = 1000000
      ..idleCompactionAllowed = true
      ..promptCacheTtlMs = 300000;
    await c.sendMessage(id, '用户目标');
    now = now.add(const Duration(minutes: 4));
    expect(c.offerResumeCompaction(id), isFalse);
    now = now.add(const Duration(minutes: 1));
    expect(c.offerResumeCompaction(id), isTrue);
    session.idleCompactionAllowed = false;
    expect(c.offerResumeCompaction(id), isFalse);
    session.idleCompactionAllowed = true;
    c.toggleResumeCompaction(id);
    expect(c.keepOnResume(id), isTrue);
    await c.submitComposer(id, '保留的这一轮');
    expect(runtime.sentPrompts.last.$2, '保留的这一轮');
    expect(c.keepOnResume(id), isFalse);
    now = now.add(const Duration(minutes: 5));
    expect(c.offerResumeCompaction(id), isTrue);
    runtime.autoRespond = false;
    final file = DesktopAttachment.fromPath('/tmp/图.png', size: 42);
    expect(await c.submitComposer(id, '携带附件的新问题', attachments: [file]), isTrue);
    await sent(3);
    expect(runtime.sentPrompts.last.$2, '/compact');
    expect(runtime.sentAttachments.last.$2, isEmpty);
    expect(c.queuedFor(id).single.text, '携带附件的新问题');
    session.contextUsed = 10000;
    runtime.finishTurn(id);
    await sent(4);
    expect(runtime.sentPrompts.last.$2, '携带附件的新问题');
    expect(runtime.sentAttachments.last.$2.single.path, file.path);
    runtime.finishTurn(id);
    await c.drainBackgroundTasks();
    expect(c.queuedFor(id), isEmpty);
    expect(c.resumeCompactionDeadline(id), isNull);
  });

  test('未知缓存按 70 分钟提示，失败暂停原消息，关闭偏好或切模型后不再提示', () async {
    final preset = c.presetById('claude-code');
    id = (await c.createConversation(cwd: dir.path, preset: preset))!;
    final session = (await c.ensureSessionOpen(id))! as FakeDesktopSession;
    session
      ..commands = [
        {'name': 'compact'},
      ]
      ..contextUsed = 199999
      ..contextLimit = 1000000
      ..idleCompactionAllowed = true;
    await c.sendMessage(id, '历史不足');
    expect(c.resumeCompactionDeadline(id), isNull);
    session.contextUsed = 230000;
    await c.sendMessage(id, '大量历史');
    now = now.add(const Duration(minutes: 69));
    expect(c.offerResumeCompaction(id), isFalse);
    now = now.add(const Duration(minutes: 1));
    expect(c.offerResumeCompaction(id), isTrue);
    final prefs = c.modelPreferences(preset.id);
    c.saveModelPreferences(
      preset.id,
      prefs.copyWith(idleCompaction: DesktopIdleCompaction.off),
    );
    expect(c.offerResumeCompaction(id), isFalse);
    expect(
      c.registryFlagsFor(c.recordById(id)!)['OMNI_CLAUDE_IDLE_COMPACTION'],
      'off',
    );
    c.saveModelPreferences(preset.id, prefs);
    expect(c.offerResumeCompaction(id), isTrue);
    expect(await c.setModel(id, 'model-b'), isTrue);
    expect(c.offerResumeCompaction(id), isFalse);
    await c.sendMessage(id, '切换后继续');
    now = now.add(const Duration(minutes: 71));
    runtime.autoRespond = false;
    await c.submitComposer(id, '先不要丢弃我');
    await sent(4);
    expect(runtime.sentPrompts.last.$2, '/compact');
    runtime.finishTurn(id, error: '压缩失败');
    await c.drainBackgroundTasks();
    expect(c.queuedFor(id).single.text, '先不要丢弃我');
    expect(runtime.sentPrompts, hasLength(4));
  });

  test('Codex 后台压缩变化在下一轮恢复同一会话，不中断活跃请求', () async {
    id = (await c.createConversation(
      cwd: dir.path,
      preset: c.presetById('codex'),
    ))!;
    await c.sendMessage(id, '已提交的目标');
    final record = c.recordById(id)!;
    final native = record.sessionId;
    expect(native, isNotNull);
    await c.setAutoCompact(id, true);
    expect(runtime.lookup(id), isNull);
    expect(c.recordById(id)!.sessionId, native);
    expect(
      c.registryFlagsFor(c.recordById(id)!)['OMNI_CODEX_BACKGROUND_COMPACTION'],
      '1',
    );
    runtime.autoRespond = false;
    final run = c.sendMessage(id, '接下来的工作');
    await sent(2);
    expect(runtime.openCalls.last.sessionId, native);
    expect(runtime.sentPrompts.last.$2, '接下来的工作');
    expect(c.messagesFor(id).where((m) => m.text == '已提交的目标'), hasLength(1));
    await c.setAutoCompact(id, false);
    expect(c.backgroundCompactionEnabled(id), isTrue);
    expect(runtime.lookup(id)!.busy, isTrue);
    expect(runtime.canceledIds, isEmpty);
    runtime.finishTurn(id);
    await run;
    await c.setAutoCompact(id, false);
    expect(
      c.registryFlagsFor(c.recordById(id)!),
      isNot(contains('OMNI_CODEX_BACKGROUND_COMPACTION')),
    );
    expect(c.recordById(id)!.sessionId, native);
  });

  test('保留 ACP 原生后台压缩默认值，显式关闭后重连仍生效', () async {
    final session = (await c.ensureSessionOpen(id))! as FakeDesktopSession;
    const settings = [
      {'id': 'background_compaction', 'type': 'boolean', 'currentValue': true},
    ];
    session.configOptions = settings;
    expect(c.backgroundCompactionEnabled(id), isTrue);
    await c.sendMessage(id, '使用原生默认值');
    expect(session.configOptions.single['currentValue'], true);
    await c.setAutoCompact(id, false);
    expect(c.backgroundCompactionEnabled(id), isFalse);
    final saved = c.recordById(id)!.thread.toJson();
    expect(DesktopThreadContext.fromJson(saved).autoCompact, isFalse);
    await c.closeSession(id);
    final reopened = (await c.ensureSessionOpen(id))! as FakeDesktopSession;
    reopened.configOptions = settings;
    await c.sendMessage(id, '使用已选择的配置');
    expect(reopened.configOptions.single['currentValue'], false);
  });

  test('用量达到 85% 不向会话注入额外摘要轮次，未声明命令时保留草稿', () async {
    await c.setAutoCompact(id, true);
    runtime.autoRespond = false;
    final send = c.sendMessage(id, '目标 A');
    await sent(1);
    runtime.controlledSessions[id]!
      ..contextUsed = 85
      ..contextLimit = 100;
    runtime.finishTurn(id, assistantText: '已处理');
    await send;
    await c.drainBackgroundTasks();
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.isCompacting(id), isFalse);
    c.setDraft(id, '/compact');
    expect(await c.submitComposer(id, '/compact'), isFalse);
    expect(c.draftFor(id), '/compact');
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.recordById(id)!.thread.summary, isEmpty);
  });

  test('压缩结果只归属本次提交的会话和轮次，旧压缩迟到不覆盖当前结果', () async {
    await c.sendMessage(id, '目标');
    final session = runtime.controlledSessions[id]!;
    session.commands = [
      {'name': 'compact'},
    ];
    runtime.autoRespond = false;
    final result = c.compactContext(id);
    await sent(2);
    void report(String? nativeId, String? runId, String status) {
      session.messages.insert(
        0,
        ChatMessageModel.cardMessage(
          {
            'type': 'agent_tool_summary',
            'toolType': 'compaction',
            'status': status,
          },
          id: '$nativeId:$runId:$status',
          streamMeta: {'sessionId': nativeId, 'runId': runId},
        ),
      );
    }

    report(session.sessionId, session.activePromptId, 'failed');
    report('other-session', session.activePromptId, 'success');
    report(session.sessionId, 'previous-turn', 'success');
    runtime.finishTurn(id);
    expect(await result, isFalse);
    final next = c.compactContext(id);
    await sent(3);
    report(session.sessionId, session.activePromptId, 'success');
    report(session.sessionId, 'previous-turn', 'failed');
    runtime.finishTurn(id);
    expect(await next, isTrue);
  });

  test('原生压缩仅发送命令且保持原会话，失败不删除历史，清空后旧消息不会进入侧聊', () async {
    await c.sendMessage(id, '目标 A');
    final original = c.recordById(id)!.sessionId;
    runtime.controlledSessions[id]!.commands = [
      {'name': 'compact'},
    ];
    runtime.autoRespond = false;
    final failed = c.compactContext(id);
    await sent(2);
    expect(runtime.sentPrompts.last.$2, '/compact');
    expect(c.isCompacting(id), isTrue);
    runtime.finishTurn(id, error: '摘要失败');
    expect(await failed, isFalse);
    expect(c.isCompacting(id), isFalse);
    expect(c.recordById(id)!.sessionId, original);
    final success = c.compactContext(id);
    await sent(3);
    expect(c.isCompacting(id), isTrue);
    runtime.finishTurn(id);
    expect(await success, isTrue);
    expect(c.isCompacting(id), isFalse);
    runtime.autoRespond = true;
    await c.sendMessage(id, '请继续');
    expect(runtime.sentPrompts.last.$2, '请继续');
    expect(c.recordById(id)!.sessionId, original);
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

  test('纯附件与图文消息在历史交接、分页和搜索中保持结构化附件且不拼接路径正文', () async {
    final attachmentOnly = DesktopSession.promptMessage('p1', '', [
      DesktopAttachment.fromPath('/tmp/preview.png', size: 42),
    ]);
    final textAndAttachment = DesktopSession.promptMessage('p2', '请看这个截图', [
      DesktopAttachment.fromPath('/tmp/detail.png', size: 84),
    ]);
    final reply = ChatMessageModel.assistantMessage('已查看截图', id: 'r2');
    final messages = [reply, textAndAttachment, attachmentOnly];

    expect(DesktopHandoff.visibleText(attachmentOnly), isNull);
    expect(DesktopHandoff.hasVisibleContent(attachmentOnly), isTrue);
    final handoff = DesktopHandoff.compose(
      messages,
      const DesktopThreadContext(),
    );
    expect(handoff, isNot(contains('附件文件路径')));
    final rows = handoff
        .split('\n')
        .where((line) => line.startsWith('{'))
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();
    expect(rows, hasLength(3));
    expect(rows[0]['id'], attachmentOnly.id);
    expect(rows[0].containsKey('text'), isFalse);
    expect(rows[0]['attachments'], ['/tmp/preview.png']);
    expect(rows[1]['id'], textAndAttachment.id);
    expect(rows[1]['text'], '请看这个截图');
    expect(rows[1]['attachments'], ['/tmp/detail.png']);

    final pageItem = DesktopHandoff.page(
      messages,
      const DesktopThreadContext(),
      itemId: attachmentOnly.id,
    );
    expect(pageItem['text'], '');
    expect(
      (pageItem['attachments'] as List).single['path'],
      '/tmp/preview.png',
    );
    expect(
      () => DesktopHandoff.page(
        messages,
        const DesktopThreadContext(),
        itemId: attachmentOnly.id,
        offset: 1,
      ),
      throwsFormatException,
    );

    final file = File('${dir.path}/screen.png')
      ..writeAsBytesSync(const [1, 2, 3]);
    c.addAttachmentPath(id, file.path);
    await c.sendMessage(id, '');
    await sent(1);
    expect(c.findTranscript(id, 'screen.png'), '你 · 附件 screen.png');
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
