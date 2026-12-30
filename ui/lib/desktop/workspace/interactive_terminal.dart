import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:xterm/xterm.dart';

/// The desktop target supplies its PTY plugin at startup. This keeps the
/// plugin's native build hooks out of the mobile Flutter module.
typedef DesktopPty = ({
  Stream<String> output,
  Future<int> exitCode,
  void Function(String data) write,
  void Function(int columns, int rows) resize,
  VoidCallback terminate,
});

typedef DesktopPtyLauncher = DesktopPty Function(
  String cwd,
  List<String> command,
  Map<String, String> environment,
);
DesktopPtyLauncher? launchDesktopPty;

class DesktopTerminalSession extends ChangeNotifier {
  DesktopTerminalSession({
    this.id = 1,
    required this.cwd,
    required this.command,
    Map<String, String> environment = const {},
  }) {
    final launcher = launchDesktopPty;
    if (launcher == null) throw StateError('当前宿主未加载交互式终端');
    _pty = launcher(cwd, command, {
      ...Platform.environment,
      'TERM': 'xterm-256color',
      'COLORTERM': 'truecolor',
      'TERM_PROGRAM': 'Anna',
      'PATH': desktopAgentSearchDirectories().join(':'),
      if ((Platform.environment['LANG'] ?? '').isEmpty) 'LANG': 'en_US.UTF-8',
      ...environment,
    });
    terminal.onOutput = (data) {
      if (running) _pty.write(data);
    };
    terminal.onResize = (width, height, _, _) {
      if (running && width > 0 && height > 0) _pty.resize(width, height);
    };
    _subscription = _pty.output.listen(
      terminal.write,
      onError: (Object e) {
        terminal.write('\r\n$e\r\n');
      },
    );
    unawaited(
      _pty.exitCode.then(
        (code) {
          exitCode = code;
          if (_disposed) return;
          terminal.write('\r\n[进程结束 · $code]\r\n');
          notifyListeners();
        },
        onError: (Object e) {
          if (_disposed) return;
          exitCode = -1;
          terminal.write('\r\n$e\r\n');
          notifyListeners();
        },
      ),
    );
  }
  final int id;
  final String cwd;
  final List<String> command;
  late final DesktopPty _pty;
  late final StreamSubscription<String> _subscription;
  final terminal = Terminal(maxLines: 10000);
  int? exitCode;
  bool _disposed = false;
  bool get running => !_disposed && exitCode == null;

  @override
  void dispose() {
    if (_disposed) return;
    final stop = running;
    _disposed = true;
    terminal.onOutput = null;
    terminal.onResize = null;
    unawaited(_subscription.cancel());
    if (stop) _pty.terminate();
    super.dispose();
  }
}

/// A terminal belongs to a project, not to a transient tab or widget. Hiding
/// the workspace, viewing a side thread and changing projects keep it alive.
class DesktopTerminalPool extends ChangeNotifier {
  final _sessions = <String, List<DesktopTerminalSession>>{};
  final _selected = <String, int>{};
  int _nextId = 1;

  Iterable<String> get runningDirectories => _sessions.entries
      .where((e) => e.value.any((s) => s.running))
      .map((e) => e.key);
  List<DesktopTerminalSession> tabs(String cwd) =>
      List.unmodifiable(_sessions[cwd] ?? const <DesktopTerminalSession>[]);
  DesktopTerminalSession? current(String cwd) =>
      _sessions[cwd]?.elementAtOrNull(_selected[cwd] ?? 0);
  DesktopTerminalSession? byId(String cwd, int id) {
    for (final session in _sessions[cwd] ?? const <DesktopTerminalSession>[]) {
      if (session.id == id) return session;
    }
    return null;
  }

  void select(String cwd, int index) {
    _selected[cwd] = index;
    notifyListeners();
  }

  void selectById(String cwd, int id) {
    final list = _sessions[cwd];
    if (list == null) return;
    final index = list.indexWhere((s) => s.id == id);
    if (index >= 0) select(cwd, index);
  }

  DesktopTerminalSession start(String cwd) {
    final shell = Platform.environment['SHELL'];
    final executable =
        shell != null && shell.startsWith('/') && File(shell).existsSync()
        ? shell
        : '/bin/zsh';
    final session = DesktopTerminalSession(
      id: _nextId++,
      cwd: cwd,
      command: [executable, '-l'],
    );
    final list = _sessions.putIfAbsent(cwd, () => []);
    list.add(session);
    select(cwd, list.length - 1);
    return session;
  }

  void close(DesktopTerminalSession session) {
    final list = _sessions[session.cwd];
    if (list == null || !list.remove(session)) return;
    session.dispose();
    select(session.cwd, list.isEmpty ? 0 : list.length - 1);
  }

  void closeProject(String cwd) {
    _selected.remove(cwd);
    final list = _sessions.remove(cwd);
    if (list == null) return;
    for (final session in list) {
      session.dispose();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    for (final list in _sessions.values) {
      for (final session in list) {
        session.dispose();
      }
    }
    _sessions.clear();
    super.dispose();
  }
}

class DesktopTerminalPane extends StatefulWidget {
  const DesktopTerminalPane({super.key, required this.cwd, required this.pool});
  final String cwd;
  final DesktopTerminalPool pool;
  @override
  State<DesktopTerminalPane> createState() => _DesktopTerminalPaneState();
}

class _DesktopTerminalPaneState extends State<DesktopTerminalPane> {
  String? _error;
  bool _userClosedAll = false;

  @override
  void initState() {
    super.initState();
    _ensureStarted();
  }

  @override
  void didUpdateWidget(covariant DesktopTerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cwd != widget.cwd || oldWidget.pool != widget.pool) {
      _userClosedAll = false;
      _error = null;
      _ensureStarted();
    }
  }

  void _ensureStarted() {
    if (_userClosedAll ||
        launchDesktopPty == null ||
        widget.pool.current(widget.cwd) != null) {
      return;
    }
    try {
      widget.pool.start(widget.cwd);
      _error = null;
    } catch (e) {
      _error = workbenchError(e);
    }
  }

  void _open() {
    try {
      _userClosedAll = false;
      widget.pool.start(widget.cwd);
      setState(() => _error = null);
    } catch (e) {
      setState(() => _error = workbenchError(e));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.pool,
    builder: (context, _) {
      final cwd = widget.cwd;
      final tabs = widget.pool.tabs(cwd);
      final active = widget.pool.current(cwd);
      if (active == null) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                key: const ValueKey('terminal-new'),
                onPressed: _open,
                icon: const Icon(LucideIcons.terminal, size: 16),
                label: const Text('打开交互式终端'),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        );
      }
      return Column(
        children: [
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final (index, session) in tabs.indexed)
                        TextButton(
                          onPressed: () => widget.pool.select(cwd, index),
                          child: Text(
                            '终端 ${index + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              color: active == session
                                  ? context.omniPalette.accentPrimary
                                  : context.omniPalette.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              DesktopToolbarIconButton(
                icon: LucideIcons.plus,
                tooltip: '新终端',
                onPressed: _open,
              ),
              DesktopToolbarIconButton(
                icon: LucideIcons.trash2,
                tooltip: '结束终端',
                onPressed: () async {
                  if (active.running &&
                      !await confirmWorkbenchAction(
                        context,
                        title: '结束终端？',
                        message: '将关闭当前 shell 和其中运行的前台进程。',
                        action: '结束',
                        destructive: true,
                      )) {
                    return;
                  }
                  if (mounted) {
                    _userClosedAll = tabs.length <= 1;
                    widget.pool.close(active);
                  }
                },
              ),
            ],
          ),
          Expanded(
            child: DesktopTerminalView(key: ObjectKey(active), session: active),
          ),
        ],
      );
    },
  );
}

class DesktopTerminalView extends StatelessWidget {
  const DesktopTerminalView({super.key, required this.session});
  final DesktopTerminalSession session;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 6, 6),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: TerminalView(
          session.terminal,
          readOnly: !session.running,
          autofocus: true,
          padding: const EdgeInsets.all(8),
          textStyle: const TerminalStyle(fontSize: 12.5, fontFamily: 'Menlo'),
        ),
      ),
    ),
  );
}

/// CLI sign-in runs in a short-lived PTY. Its contents are never persisted
/// in chat history, command history or application preferences.
Future<bool> showAgentLogin(
  BuildContext context,
  List<String> command, {
  Map<String, String> environment = const {},
}) async {
  final session = DesktopTerminalSession(
    cwd: Platform.environment['HOME'] ?? Directory.systemTemp.path,
    command: command,
    environment: environment,
  );
  try {
    await showWorkbenchSheet<void>(
      context,
      (context) => WorkbenchSheet(
        title: '登录 · ${File(command.first).uri.pathSegments.last}',
        subtitle: '按终端提示完成登录，关闭窗口后会结束当前登录进程。',
        height: 480,
        child: DesktopTerminalView(session: session),
      ),
      width: 800,
    );
    return session.exitCode == 0;
  } finally {
    session.dispose();
  }
}
