import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_terminal.dart';

import 'temp_workspace.dart';

/// 命令运行器测试:临时目录内执行 echo/pwd/sleep,不动真实工作区。

/// 等待进入运行态;带截止时间,异常时给出失败原因而非无限挂住。
Future<void> waitForRunning(WorkspaceTerminal terminal) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!terminal.isRunning) {
    if (DateTime.now().isAfter(deadline)) {
      fail('命令 5 秒内未进入运行状态: ${terminal.startError ?? terminal.output}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory dir;
  late WorkspaceTerminal terminal;

  setUp(() async {
    dir = await createTempWorkspace('omni_ws_term_');
    terminal = WorkspaceTerminal(cwd: dir.path);
  });

  tearDown(() async {
    terminal.dispose();
    await cleanupTemp(dir);
  });

  test('echo:捕获 stdout 与命令回显', () async {
    final result = await terminal.run('echo ws-term-ok');
    expect(result.success, isTrue);
    expect(result.exitCode, 0);
    expect(terminal.output, contains('\$ echo ws-term-ok'));
    expect(terminal.output, contains('ws-term-ok'));
    expect(terminal.state, WorkspaceCommandState.finished);
  });

  test('stderr 也被捕获', () async {
    await terminal.run("echo ws-term-err >&2");
    expect(terminal.output, contains('ws-term-err'));
  });

  test('工作目录就是给定的 cwd', () async {
    final result = await terminal.run('pwd');
    expect(result.success, isTrue);
    // 用唯一前缀匹配,规避 /var -> /private/var 这类系统符号链接差异。
    expect(terminal.output, contains(dir.path.split('/').last));
  });

  test('非零退出码被报告', () async {
    final result = await terminal.run('exit 3');
    expect(result.success, isFalse);
    expect(result.exitCode, 3);
    expect(terminal.state, WorkspaceCommandState.finished);
  });

  test('中止长时间命令', () async {
    final stopwatch = Stopwatch()..start();
    final done = terminal.run('sleep 30');
    await waitForRunning(terminal);
    await terminal.stop();
    final result = await done;
    stopwatch.stop();
    expect(result.state, WorkspaceCommandState.aborted);
    expect(terminal.state, WorkspaceCommandState.aborted);
    // sleep 30 不应真跑满(留出 SIGTERM 处理时间)。
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 20)));
  }, timeout: Timeout(const Duration(seconds: 60)));

  test('空命令与并发运行被拒绝且不影响状态', () async {
    final empty = await terminal.run('   ');
    expect(empty.state, WorkspaceCommandState.failedToStart);
    expect(empty.error, contains('命令为空'));
    expect(terminal.state, WorkspaceCommandState.idle);

    final running = terminal.run('sleep 5');
    await waitForRunning(terminal);
    final conflict = await terminal.run('echo another');
    expect(conflict.state, WorkspaceCommandState.failedToStart);
    expect(conflict.error, contains('已有命令正在运行'));
    await terminal.stop();
    await running;
    // 被拒绝的运行不会污染输出缓冲。
    expect(terminal.output, isNot(contains('another')));
  });

  test('历史记录:去重相邻、按序保存', () async {
    await terminal.run('echo first');
    await terminal.run('echo second');
    await terminal.run('echo second');
    expect(terminal.history, ['echo first', 'echo second']);
  });

  test('clearOutput 清空缓冲', () async {
    await terminal.run('echo keep-me');
    expect(terminal.output, contains('keep-me'));
    terminal.clearOutput();
    expect(terminal.output, isEmpty);
  });
}
