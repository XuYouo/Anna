import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'workspace_change_notifier.dart';

/// 命令运行状态。
enum WorkspaceCommandState { idle, running, finished, aborted, failedToStart }

/// 单次运行的结束结果。
class WorkspaceCommandResult {
  const WorkspaceCommandResult({
    required this.state,
    this.exitCode,
    this.error,
  });

  final WorkspaceCommandState state;
  final int? exitCode;
  final String? error;

  bool get success => state == WorkspaceCommandState.finished && exitCode == 0;
}

/// cwd 内的命令运行器:实时输出、可中止、带历史记录。
///
/// 一次只允许一个活动进程;[dispose] 会强制结束残留进程。
class WorkspaceTerminal extends WorkspaceChangeNotifier {
  WorkspaceTerminal({required this.cwd, this.maxBufferChars = 120000});

  /// 命令的工作目录(面板 cwd,由 [WorkspaceFs] 规范化过)。
  final String cwd;

  final int maxBufferChars;

  String output = '';
  WorkspaceCommandState state = WorkspaceCommandState.idle;
  int? lastExitCode;
  String? startError;
  String? activeCommand;
  final List<String> history = <String>[];

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  // stdout/stderr 流收尾信号:必须等 EOF 把缓冲尾巴发完再取消订阅,
  // 否则命令输出的最后一段会丢(中止场景尤其明显)。
  final Completer<void> _stdoutDone = Completer<void>();
  final Completer<void> _stderrDone = Completer<void>();
  Timer? _killTimer;
  bool _stopRequested = false;
  bool _flushScheduled = false;
  final StringBuffer _pending = StringBuffer();

  bool get isRunning => state == WorkspaceCommandState.running;

  /// 运行 [rawCommand](trim 后为空则拒绝启动,不影响当前状态)。
  Future<WorkspaceCommandResult> run(String rawCommand) async {
    final command = rawCommand.trim();
    if (command.isEmpty) {
      return const WorkspaceCommandResult(
        state: WorkspaceCommandState.failedToStart,
        error: '命令为空',
      );
    }
    if (isRunning) {
      return const WorkspaceCommandResult(
        state: WorkspaceCommandState.failedToStart,
        error: '已有命令正在运行,请先中止',
      );
    }
    final shell = _resolveShell();
    if (shell == null) {
      return const WorkspaceCommandResult(
        state: WorkspaceCommandState.failedToStart,
        error: '未找到可用的 shell',
      );
    }
    _stopRequested = false;
    startError = null;
    state = WorkspaceCommandState.running;
    activeCommand = command;
    if (history.isEmpty || history.last != command) {
      history.add(command);
      if (history.length > 100) {
        history.removeAt(0);
      }
    }
    _appendOutput('\$ $command\n');
    notifyListeners();

    final Process process;
    try {
      process = await Process.start(
        shell,
        ['-c', command],
        workingDirectory: cwd,
        // Process.start 的 environment 是整体替换而非合并,必须带上父环境,
        // 否则子进程缺 PATH/HOME,常见命令都找不到。
        environment: {...Platform.environment, 'TERM': 'dumb', 'NO_COLOR': '1'},
      );
    } on Object catch (error) {
      state = WorkspaceCommandState.failedToStart;
      startError = error is ProcessException
          ? error.message
          : '无法启动命令: 工作目录不可用?';
      activeCommand = null;
      notifyListeners();
      return WorkspaceCommandResult(state: state, error: startError);
    }
    _process = process;
    if (_stopRequested) {
      // stop() 在 Process.start 返回前就被调用过:拿到句柄立即补杀,
      // 否则命令会一直跑到自然结束,中止失效。
      _beginKill(process);
    }
    _stdoutSub = process.stdout
        .transform(utf8.decoder)
        .listen(
          _appendOutput,
          onDone: () => _completeStream(_stdoutDone),
          onError: (Object _) => _completeStream(_stdoutDone),
        );
    _stderrSub = process.stderr
        .transform(utf8.decoder)
        .listen(
          _appendOutput,
          onDone: () => _completeStream(_stderrDone),
          onError: (Object _) => _completeStream(_stderrDone),
        );

    final exitCode = await process.exitCode;
    _killTimer?.cancel();
    _killTimer = null;
    // 等两个流各自排干(EOF 已到、尾巴已进缓冲)再取消订阅。
    await _drain(_stdoutDone);
    await _drain(_stderrDone);
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    _process = null;
    _flushPending();
    lastExitCode = exitCode;
    activeCommand = null;
    state = _stopRequested
        ? WorkspaceCommandState.aborted
        : WorkspaceCommandState.finished;
    notifyListeners();
    return WorkspaceCommandResult(state: state, exitCode: exitCode);
  }

  /// 中止当前命令:先 SIGTERM,3 秒后仍存活则 SIGKILL。
  Future<void> stop() async {
    if (!isRunning) {
      return;
    }
    _stopRequested = true;
    final process = _process;
    if (process == null) {
      return;
    }
    _beginKill(process);
    notifyListeners();
    await process.exitCode;
  }

  /// 对活动进程发送 SIGTERM,短暂宽限后升级 SIGKILL,保证中止一定生效。
  void _beginKill(Process process) {
    process.kill(ProcessSignal.sigterm);
    _killTimer = Timer(const Duration(milliseconds: 800), () {
      if (_process == process) {
        process.kill(ProcessSignal.sigkill);
      }
    });
  }

  void _completeStream(Completer<void> completer) {
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  /// 排干等待带超时兜底:dispose 后流可能永远不会再发 onDone。
  Future<void> _drain(Completer<void> completer) {
    return completer.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {},
    );
  }

  /// 清空输出缓冲(不影响正在运行的命令)。
  void clearOutput() {
    output = '';
    _pending.clear();
    notifyListeners();
  }

  void _appendOutput(String chunk) {
    _pending.write(chunk);
    if (_flushScheduled) {
      return;
    }
    _flushScheduled = true;
    scheduleMicrotask(_flushPending);
  }

  void _flushPending() {
    _flushScheduled = false;
    if (_pending.isEmpty) {
      return;
    }
    output += _pending.toString();
    _pending.clear();
    if (output.length > maxBufferChars) {
      final marker = '…(前面输出已截断)…\n';
      output = marker + output.substring(output.length - maxBufferChars ~/ 2);
    }
    notifyListeners();
  }

  static String? _resolveShell() {
    for (final candidate in const ['/bin/zsh', '/bin/bash', '/bin/sh']) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _killTimer?.cancel();
    _process?.kill(ProcessSignal.sigkill);
    // 放行所有还在等流收尾的 Future,避免悬挂。
    _completeStream(_stdoutDone);
    _completeStream(_stderrDone);
    _stdoutSub?.cancel();
    _stderrSub?.cancel();
    super.dispose();
  }
}
