import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';

void main() {
  setUp(() => LegacyTextLocalizer.setResolvedLocale(const Locale('zh')));
  tearDown(() => LegacyTextLocalizer.clearResolvedLocale());

  Future<void> waitUntil(
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 20),
    String? reason,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('等待条件超时${reason != null ? '：$reason' : ''}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  Future<void> waitUntilAsync(
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 20),
    String? reason,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!await condition()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('等待异步条件超时${reason != null ? '：$reason' : ''}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }

  List<Map<String, dynamic>> readAudit(File logFile) {
    if (!logFile.existsSync()) return const <Map<String, dynamic>>[];
    return logFile
        .readAsLinesSync()
        .where((line) => line.trim().isNotEmpty)
        .map(
          (line) => (jsonDecode(line) as Map).map(
            (key, value) => MapEntry(key.toString(), value),
          ),
        )
        .toList();
  }

  int userMessageCount(List<ChatMessageModel> messages, String text) {
    return messages.where((m) => m.user == 1 && m.text == text).length;
  }

  bool hasText(List<ChatMessageModel> messages, String needle) {
    return messages.any((m) => (m.text ?? '').contains(needle));
  }

  final fixtureScript =
      '${Directory.current.path}/test/desktop/dispatch/fixtures/dispatch_fixture_agent.dart';

  late Directory tempRoot;
  late DesktopRuntime runtime;
  late DesktopWorkbenchController controller;
  late DesktopLocalStore store;
  late List<File> logFiles;

  String? sessionError(String id) => controller.runtime.lookup(id)?.error;

  Future<void> setupHarness() async {
    final raw = await Directory.systemTemp.createTemp('omni_dispatch_xlayer_');
    tempRoot = Directory(await raw.resolveSymbolicLinks());
    runtime = DesktopRuntime();
    store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    controller = DesktopWorkbenchController(store: store, runtime: runtime);
    await controller.init(restoreSelectedSession: false);
    logFiles = [
      File('${tempRoot.path}/agent-a.jsonl'),
      File('${tempRoot.path}/agent-b.jsonl'),
    ];
    expect(File(fixtureScript).existsSync(), isTrue, reason: fixtureScript);
  }

  String dartExecutablePath() {
    // Resolve a script-capable Dart VM from DART_BIN or PATH (never the test
    // harness binary flutter_tester).
    final override = Platform.environment['DART_BIN']?.trim();
    if (override != null && override.isNotEmpty) return override;
    final fromPath = resolveDesktopAgentExecutable('dart');
    if (fromPath != null) return fromPath;
    fail('未在 PATH 找到 dart，可通过环境变量 DART_BIN 指定 Dart 可执行文件。');
  }

  bool isOsProcessAlive(int pid) {
    final result = Process.runSync('kill', ['-0', '$pid']);
    return result.exitCode == 0;
  }

  Future<void> expectOsProcessGone(int pid) async {
    final deadline = DateTime.now().add(const Duration(seconds: 4));
    while (isOsProcessAlive(pid)) {
      if (DateTime.now().isAfter(deadline)) {
        fail('子进程未被回收，仍存活：pid=$pid');
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  List<AgentCliPreset> buildPresets() {
    final dartBin = dartExecutablePath();
    return [
      for (var i = 0; i < 2; i++)
        AgentCliPreset(
          id: 'fixture-agent-$i',
          name: 'Fixture Agent $i',
          executable: dartBin,
          args: [fixtureScript, logFiles[i].path],
          monogram: 'F$i',
        ),
    ];
  }

  Future<List<Directory>> makeWorkDirs() async {
    final a = await Directory('${tempRoot.path}/wt-a').create(recursive: true);
    final b = await Directory('${tempRoot.path}/wt-b').create(recursive: true);
    await File('${a.path}/marker.txt').writeAsString('A');
    await File('${b.path}/marker.txt').writeAsString('B');
    return [a, b];
  }

  tearDown(() async {
    final remainingPids = <int>[
      for (final session in runtime.sessions.values)
        if (session.process != null) session.process!.pid,
    ];
    await runtime.disposeAll();
    runtime.dispose();
    controller.dispose();
    for (final pid in remainingPids) {
      await expectOsProcessGone(pid);
    }
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('dispatchTargets 经真实 stdio ACP 并发启动两进程：同一输入各发一次、审批/目录/消息隔离、关闭后保留记录', () async {
    await setupHarness();
    final dirs = await makeWorkDirs();
    final presets = buildPresets();
    const sharedInput = 'hello 审批[PERMISSION]';

    final summary = await controller.dispatchTargets([
      DispatchTarget(
        agentIndex: 0,
        cwd: dirs[0].path,
        prompt: sharedInput,
        branch: 'feat/a',
      ),
      DispatchTarget(
        agentIndex: 1,
        cwd: dirs[1].path,
        prompt: sharedInput,
        branch: 'feat/b',
      ),
    ], agentPresetsSnapshot: presets);

    expect(summary.targetCount, 2);
    expect(summary.createdConversationIds, hasLength(2));
    final idA = summary.createdConversationIds[0];
    final idB = summary.createdConversationIds[1];

    // Both independent processes must reach pending permission before either
    // can finish — proving real concurrent execution (not serial dispatch).
    await waitUntil(
      () =>
          controller.hasPendingPermission(idA) &&
          controller.hasPendingPermission(idB),
      reason: '两个会话同时进入权限审批',
    );

    final sessionA = controller.runtime.lookup(idA)!;
    final sessionB = controller.runtime.lookup(idB)!;
    expect(sessionA.process, isNotNull);
    expect(sessionB.process, isNotNull);
    expect(sessionA.process!.pid, isNot(sessionB.process!.pid));
    expect(isOsProcessAlive(sessionA.process!.pid), isTrue);
    expect(isOsProcessAlive(sessionB.process!.pid), isTrue);
    expect(sessionA.sessionId, isNot(sessionB.sessionId));
    expect(sessionA.busy, isTrue);
    expect(sessionB.busy, isTrue);
    expect(controller.runningAgentCount, 2);
    expect(controller.permissionConversationIds, containsAll([idA, idB]));

    // Working directory isolation at both record, process cwd and session/new.
    final logA = readAudit(logFiles[0]);
    final logB = readAudit(logFiles[1]);
    expect(
      logA.firstWhere((e) => e['event'] == 'process_start')['pid'],
      sessionA.process!.pid,
    );
    expect(
      logB.firstWhere((e) => e['event'] == 'process_start')['pid'],
      sessionB.process!.pid,
    );
    final newA = logA.firstWhere((e) => e['event'] == 'session_new');
    final newB = logB.firstWhere((e) => e['event'] == 'session_new');
    expect(newA['sessionNewCwd'], dirs[0].path);
    expect(newB['sessionNewCwd'], dirs[1].path);
    expect(newA['processCwd'], dirs[0].path);
    expect(newB['processCwd'], dirs[1].path);
    expect(controller.recordById(idA)!.cwd, dirs[0].path);
    expect(controller.recordById(idB)!.cwd, dirs[1].path);

    // Approval requests belong to separate processes/tool calls.
    final approvalA = controller.approvalFor(idA)!;
    final approvalB = controller.approvalFor(idB)!;
    // Each fixture starts its own JSON-RPC sequence. The same wire id
    // must still produce two distinct approval rows and independent replies.
    expect(sessionA.permission!.requestId, isNotNull);
    expect(sessionA.permission!.requestId, sessionB.permission!.requestId);
    expect(approvalA.requestId, isNotEmpty);
    expect(approvalA.requestId, isNot(approvalB.requestId));

    // Answer only A: A finishes while B must remain untouched and waiting.
    await controller.replyPermission(idA, 'allow-once');
    await waitUntil(
      () => !sessionA.busy && !controller.hasPendingPermission(idA),
      reason: 'A 审批后完成',
    );
    expect(controller.hasPendingPermission(idB), isTrue);
    expect(sessionB.busy, isTrue);
    expect(controller.permissionConversationIds, isNot(contains(idA)));
    expect(controller.permissionConversationIds, contains(idB));

    await controller.replyPermission(idB, 'reject-once');
    await controller.drainBackgroundTasks();
    await waitUntil(
      () => !sessionB.busy && !controller.hasPendingPermission(idB),
      reason: 'B 审批后完成',
    );

    // Same input sent exactly once per fixture and once per conversation UI.
    final promptsA = readAudit(logFiles[0])
        .where((e) => e['event'] == 'session_prompt')
        .toList();
    final promptsB = readAudit(logFiles[1])
        .where((e) => e['event'] == 'session_prompt')
        .toList();
    expect(promptsA, hasLength(1));
    expect(promptsB, hasLength(1));
    expect(promptsA.single['prompt'], sharedInput);
    expect(promptsB.single['prompt'], sharedInput);

    final messagesA = controller.messagesFor(idA);
    final messagesB = controller.messagesFor(idB);
    expect(userMessageCount(messagesA, sharedInput), 1);
    expect(userMessageCount(messagesB, sharedInput), 1);
    expect(hasText(messagesA, 'PERMISSION_RESULT:allow-once'), isTrue);
    expect(hasText(messagesA, 'PERMISSION_RESULT:reject-once'), isFalse);
    expect(hasText(messagesB, 'PERMISSION_RESULT:reject-once'), isTrue);
    expect(hasText(messagesB, 'PERMISSION_RESULT:allow-once'), isFalse);

    // Closing A reaps A's OS process while B's process stays untouched, and
    // keeps conversation record, in-memory cached messages and store history.
    final pidA = sessionA.process!.pid;
    final pidB = sessionB.process!.pid;
    await controller.closeSession(idA);
    await expectOsProcessGone(pidA);
    expect(isOsProcessAlive(pidB), isTrue);
    expect(controller.runtime.lookup(idA), isNull);
    expect(controller.recordById(idA), isNotNull);
    expect(
      readAudit(logFiles[0]).where((e) => e['event'] == 'session_close'),
      hasLength(1),
    );
    final afterCloseA = controller.messagesFor(idA);
    expect(userMessageCount(afterCloseA, sharedInput), 1);
    expect(hasText(afterCloseA, 'PERMISSION_RESULT:allow-once'), isTrue);
    final storedA = await store.loadMessages(idA);
    expect(storedA, isNotEmpty);
    expect(userMessageCount(storedA, sharedInput), 1);
    expect(controller.conversations.map((c) => c.id), containsAll([idA, idB]));

    // Closing B also reaps its OS process cleanly.
    await controller.closeSession(idB);
    await expectOsProcessGone(pidB);
    expect(controller.runtime.lookup(idB), isNull);
    expect(
      readAudit(logFiles[1]).where((e) => e['event'] == 'session_close'),
      hasLength(1),
    );
    expect(userMessageCount(controller.messagesFor(idB), sharedInput), 1);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('普通模式并发完成后各发一次、目录与消息不串线，不关闭也保留历史快照', () async {
    await setupHarness();
    final dirs = await makeWorkDirs();
    final presets = buildPresets();
    const sharedInput = '普通并行同一输入';

    final summary = await controller.dispatchTargets([
      DispatchTarget(agentIndex: 0, cwd: dirs[0].path, prompt: sharedInput),
      DispatchTarget(agentIndex: 1, cwd: dirs[1].path, prompt: sharedInput),
    ], agentPresetsSnapshot: presets);
    final idA = summary.createdConversationIds[0];
    final idB = summary.createdConversationIds[1];

    await controller.drainBackgroundTasks();
    await waitUntil(
      () =>
          controller.runtime.lookup(idA)?.busy == false &&
          controller.runtime.lookup(idB)?.busy == false,
      reason: '两个普通任务均完成',
    );

    final logA = readAudit(logFiles[0]);
    final logB = readAudit(logFiles[1]);
    final promptsA = logA.where((e) => e['event'] == 'session_prompt').toList();
    final promptsB = logB.where((e) => e['event'] == 'session_prompt').toList();
    expect(promptsA.single['prompt'], sharedInput);
    expect(promptsB.single['prompt'], sharedInput);

    final messagesA = controller.messagesFor(idA);
    final messagesB = controller.messagesFor(idB);
    expect(userMessageCount(messagesA, sharedInput), 1);
    expect(userMessageCount(messagesB, sharedInput), 1);
    expect(hasText(messagesA, 'ECHO_CWD=${dirs[0].path}'), isTrue);
    expect(hasText(messagesB, 'ECHO_CWD=${dirs[1].path}'), isTrue);
    expect(hasText(messagesA, dirs[1].path), isFalse);
    expect(hasText(messagesB, dirs[0].path), isFalse);
    expect(sessionError(idA), isNull);
    expect(sessionError(idB), isNull);

    // Completed sessions flush history snapshots without closing records.
    await controller.drainBackgroundWrites();
    await waitUntilAsync(() async {
      final storedA = await store.loadMessages(idA);
      final storedB = await store.loadMessages(idB);
      return storedA.isNotEmpty &&
          storedB.isNotEmpty &&
          controller.cachedMessagesFor(idA).isNotEmpty &&
          controller.cachedMessagesFor(idB).isNotEmpty;
    }, reason: '650ms 历史快照防抖落盘');
    expect(controller.conversations, hasLength(2));
    expect(store.loadConversations(), hasLength(2));
    expect(store.loadConversations().map((c) => c.id), containsAll([idA, idB]));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('单个会话进程崩溃（[CRASH]）不干扰另一会话完成，双方记录保留', () async {
    await setupHarness();
    final dirs = await makeWorkDirs();
    final presets = buildPresets();

    final summary = await controller.dispatchTargets([
      DispatchTarget(agentIndex: 0, cwd: dirs[0].path, prompt: '会崩溃的任务[CRASH]'),
      DispatchTarget(agentIndex: 1, cwd: dirs[1].path, prompt: '正常任务不受崩溃影响'),
    ], agentPresetsSnapshot: presets);
    final idA = summary.createdConversationIds[0];
    final idB = summary.createdConversationIds[1];

    await controller.drainBackgroundTasks();
    await waitUntil(
      () =>
          (controller.runtime.lookup(idA)?.error != null) &&
          controller.runtime.lookup(idB)?.busy == false &&
          hasText(controller.messagesFor(idB), 'ECHO_CWD=${dirs[1].path}'),
      reason: 'A 报错终态、B 正常完成',
    );

    final logA = readAudit(logFiles[0]);
    final logB = readAudit(logFiles[1]);
    expect(logA.where((e) => e['event'] == 'session_prompt').length, 1);
    expect(logB.where((e) => e['event'] == 'session_prompt').length, 1);
    expect(
      logB.lastWhere((e) => e['event'] == 'prompt_done')['outcome'],
      'end_turn',
    );
    expect(sessionError(idB), isNull);
    expect(controller.errorConversationIds, contains(idA));
    expect(controller.errorConversationIds, isNot(contains(idB)));
    expect(hasText(controller.messagesFor(idB), '会崩溃的任务'), isFalse);
    expect(
      controller.recordById(idA) != null && controller.recordById(idB) != null,
      isTrue,
    );
    expect(userMessageCount(controller.messagesFor(idB), '正常任务不受崩溃影响'), 1);
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('单个会话官方 RPC 错误回复（[RPC_ERROR]）不干扰另一会话且错误不串线', () async {
    await setupHarness();
    final dirs = await makeWorkDirs();
    final presets = buildPresets();

    final summary = await controller.dispatchTargets([
      DispatchTarget(
        agentIndex: 0,
        cwd: dirs[0].path,
        prompt: '返回RPC错误的任务[RPC_ERROR]',
      ),
      DispatchTarget(agentIndex: 1, cwd: dirs[1].path, prompt: '隔壁正常完成'),
    ], agentPresetsSnapshot: presets);
    final idA = summary.createdConversationIds[0];
    final idB = summary.createdConversationIds[1];

    await controller.drainBackgroundTasks();
    await waitUntil(
      () =>
          controller.runtime.lookup(idA)?.busy == false &&
          controller.runtime.lookup(idA)?.error != null &&
          controller.runtime.lookup(idB)?.busy == false &&
          hasText(controller.messagesFor(idB), 'ECHO_CWD=${dirs[1].path}'),
      reason: 'A 返回 RPC 错误、B 正常完成',
    );

    expect(sessionError(idB), isNull);
    expect(controller.errorConversationIds, contains(idA));
    expect(controller.errorConversationIds, isNot(contains(idB)));
    // A's partial error stream must never appear in B.
    expect(
      hasText(controller.messagesFor(idB), 'RPC_ERROR_BEFORE_FAIL'),
      isFalse,
    );
    expect(
      userMessageCount(controller.messagesFor(idA), '返回RPC错误的任务[RPC_ERROR]'),
      1,
    );
    expect(userMessageCount(controller.messagesFor(idB), '隔壁正常完成'), 1);
    expect(controller.conversations.map((c) => c.id), containsAll([idA, idB]));
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('单个会话取消（[HOLD]）只向该进程发送 session/cancel，另一会话正常完成', () async {
    await setupHarness();
    final dirs = await makeWorkDirs();
    final presets = buildPresets();

    final summary = await controller.dispatchTargets([
      DispatchTarget(
        agentIndex: 0,
        cwd: dirs[0].path,
        prompt: '需要被取消的任务[HOLD]',
      ),
      DispatchTarget(agentIndex: 1, cwd: dirs[1].path, prompt: '独立继续执行的任务'),
    ], agentPresetsSnapshot: presets);
    final idA = summary.createdConversationIds[0];
    final idB = summary.createdConversationIds[1];

    // Do NOT drainBackgroundTasks yet: A's launch future resolves only after
    // the held prompt turn finishes (on cancel). Wait for both active first.
    await waitUntil(
      () =>
          (controller.runtime.lookup(idA)?.busy ?? false) &&
          (controller.runtime.lookup(idB)?.busy ?? false) &&
          hasText(controller.messagesFor(idA), 'HOLD_STARTED'),
      reason: 'A 处于持有中回合且 B 并发运行',
    );

    await controller.cancel(idA);
    await controller.drainBackgroundTasks();
    await waitUntil(
      () =>
          controller.runtime.lookup(idA)?.busy == false &&
          controller.runtime.lookup(idB)?.busy == false &&
          hasText(controller.messagesFor(idB), 'ECHO_CWD=${dirs[1].path}'),
      reason: 'A 取消完成且 B 正常完成',
    );

    final cancelsA = readAudit(logFiles[0])
        .where((e) => e['event'] == 'session_cancel')
        .toList();
    final cancelsB = readAudit(logFiles[1])
        .where((e) => e['event'] == 'session_cancel')
        .toList();
    expect(cancelsA, hasLength(1));
    expect(cancelsB, isEmpty);

    final doneB = readAudit(logFiles[1])
        .lastWhere((e) => e['event'] == 'prompt_done');
    expect(doneB['outcome'], 'end_turn');
    expect(sessionError(idB), isNull);
    expect(sessionError(idA), isNull, reason: '官方 cancelled 终态不是错误');
    expect(userMessageCount(controller.messagesFor(idA), '需要被取消的任务[HOLD]'), 1);
    expect(userMessageCount(controller.messagesFor(idB), '独立继续执行的任务'), 1);
    expect(hasText(controller.messagesFor(idB), '需要被取消的任务'), isFalse);
    expect(controller.conversations.map((c) => c.id), containsAll([idA, idB]));

    // Closed B afterwards also retains its messages.
    await controller.closeSession(idB);
    expect(userMessageCount(controller.messagesFor(idB), '独立继续执行的任务'), 1);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
