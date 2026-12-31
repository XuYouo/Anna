import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/omni_theme_palette.dart';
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
      final palette = context.omniPalette;
      return ColoredBox(
        color: palette.pageBackground,
        child: Column(
          children: [
            Container(
              decoration: BoxDecoration(
                color: palette.pageBackground,
                border: Border(
                  bottom: BorderSide(color: palette.borderSubtle, width: 1),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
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
                                  fontWeight: active == session
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: active == session
                                      ? palette.textPrimary
                                      : palette.textSecondary,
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
            ),
            Expanded(
              child: DesktopTerminalView(
                key: ObjectKey(active),
                session: active,
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Builds a terminal color theme derived from the current app palette and
/// brightness so the terminal surface and ANSI colors stay legible in both
/// light and dark themes.
TerminalTheme desktopTerminalThemeFor(
  OmniThemePalette palette,
  Brightness brightness,
) {
  if (brightness == Brightness.dark) {
    return TerminalTheme(
      cursor: palette.brandPrimary,
      selection: palette.brandPrimary.withValues(alpha: 0.32),
      foreground: palette.textPrimary,
      background: palette.pageBackground,
      black: const Color(0xFF2B2B2B),
      red: const Color(0xFFFF6B6B),
      green: const Color(0xFF7EE2A8),
      yellow: const Color(0xFFE5C07B),
      blue: const Color(0xFF6EA6FF),
      magenta: const Color(0xFFD2A8FF),
      cyan: const Color(0xFF56D4DD),
      white: const Color(0xFFD8D8D8),
      brightBlack: const Color(0xFF7A7A7A),
      brightRed: const Color(0xFFFF8F8F),
      brightGreen: const Color(0xFF9BEEC0),
      brightYellow: const Color(0xFFF3D599),
      brightBlue: const Color(0xFF95BEFF),
      brightMagenta: const Color(0xFFE4C9FF),
      brightCyan: const Color(0xFF83E4EB),
      brightWhite: const Color(0xFFFFFFFF),
      searchHitBackground: const Color(0x66E5C07B),
      searchHitBackgroundCurrent: const Color(0xB3E5A93C),
      searchHitForeground: palette.pageBackground,
    );
  }
  return TerminalTheme(
    cursor: palette.brandPrimary,
    selection: palette.brandPrimary.withValues(alpha: 0.22),
    foreground: palette.textPrimary,
    background: palette.pageBackground,
    black: const Color(0xFF24292F),
    red: const Color(0xFFCF222E),
    green: const Color(0xFF116329),
    yellow: const Color(0xFF9A6700),
    blue: const Color(0xFF0969DA),
    magenta: const Color(0xFF8250DF),
    cyan: const Color(0xFF1B7C83),
    white: const Color(0xFF6E7781),
    brightBlack: const Color(0xFF57606A),
    brightRed: const Color(0xFFA40E26),
    brightGreen: const Color(0xFF1A7F37),
    brightYellow: const Color(0xFF7D4E00),
    brightBlue: const Color(0xFF218BFF),
    brightMagenta: const Color(0xFFA475F9),
    brightCyan: const Color(0xFF3192AA),
    brightWhite: const Color(0xFF8C959F),
    searchHitBackground: const Color(0x66FFE066),
    searchHitBackgroundCurrent: const Color(0xAAFF9F1C),
    searchHitForeground: palette.textPrimary,
  );
}

TerminalTheme desktopTerminalTheme(BuildContext context) =>
    desktopTerminalThemeFor(context.omniPalette, Theme.of(context).brightness);

class DesktopTerminalView extends StatelessWidget {
  const DesktopTerminalView({
    super.key,
    required this.session,
    this.framed = false,
  });

  final DesktopTerminalSession session;
  final bool framed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final palette = context.omniPalette;
      final brightness = Theme.of(context).brightness;
      final terminalTheme = desktopTerminalThemeFor(palette, brightness);
      final terminalWidget = TerminalView(
        session.terminal,
        theme: terminalTheme,
        readOnly: !session.running,
        autofocus: true,
        keyboardAppearance: brightness,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        textStyle: const TerminalStyle(
          fontSize: 12.5,
          height: 1.38,
          fontFamily: 'Menlo',
          fontFamilyFallback: ['SF Mono', 'Monaco', 'PingFang SC', 'monospace'],
        ),
      );
      final body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: terminalWidget),
          if (!session.running && session.exitCode != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: palette.surfaceSecondary,
                border: Border(
                  top: BorderSide(color: palette.borderSubtle, width: 1),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    session.exitCode == 0
                        ? LucideIcons.circleCheck
                        : LucideIcons.circleAlert,
                    size: 13,
                    color: session.exitCode == 0
                        ? palette.textSecondary
                        : Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '终端进程已退出（退出码 ${session.exitCode}）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
      if (!framed) {
        return ColoredBox(color: terminalTheme.background, child: body);
      }
      return DecoratedBox(
        decoration: BoxDecoration(
          color: terminalTheme.background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.borderSubtle, width: 1),
        ),
        child: ClipRRect(borderRadius: BorderRadius.circular(9.5), child: body),
      );
    },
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
        child: DesktopTerminalView(session: session, framed: true),
      ),
      width: 800,
    );
    return session.exitCode == 0;
  } finally {
    session.dispose();
  }
}
