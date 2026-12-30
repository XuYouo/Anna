part of 'desktop_runtime.dart';

/// Well-known system-wide agent install directories on macOS.
///
/// A GUI app launched from Finder or Dock inherits the minimal system PATH
/// (`/usr/bin:/bin:/usr/sbin:/sbin`). Agents installed through Homebrew or
/// system installers therefore cannot be resolved by name unless these
/// directories are searched explicitly.
const List<String> _kDesktopAgentSystemPathDirectories = <String>[
  '/opt/homebrew/bin',
  '/opt/homebrew/sbin',
  '/usr/local/bin',
  '/usr/local/sbin',
  '/usr/bin',
  '/bin',
  '/usr/sbin',
  '/sbin',
];

/// Per-user agent install directories.
///
/// `~/.kimi-code/bin` and `~/.opencode/bin` are the single-agent installers'
/// locations; the remaining entries cover common toolchains that both agents
/// and their subprocesses resolve against.
List<String> _desktopAgentUserPathDirectories() {
  final home = Platform.environment['HOME']?.trim() ?? '';
  if (home.isEmpty) return const <String>[];
  return <String>[
    '$home/.local/bin',
    '$home/.kimi-code/bin',
    '$home/.opencode/bin',
    '$home/bin',
    '$home/.npm-global/bin',
    '$home/.volta/bin',
    '$home/.bun/bin',
    '$home/.cargo/bin',
    '$home/go/bin',
    '/opt/homebrew/opt/node/bin',
    '/usr/local/opt/node/bin',
  ];
}

/// Node version managers expose one directory per installed version; they
/// are globbed at call time. nvm uses `<version>/bin`, fnm uses
/// `<version>/installation/bin`.
List<String> _desktopAgentGlobbedPathDirectories() {
  final home = Platform.environment['HOME']?.trim() ?? '';
  if (home.isEmpty) return const <String>[];
  final directories = <String>[];
  void addVersionBins(String base, String suffix) {
    final directory = Directory(base);
    if (!directory.existsSync()) return;
    try {
      for (final entry in directory.listSync(followLinks: true)) {
        if (entry is! Directory) continue;
        final candidate = '${entry.path}$suffix';
        if (Directory(candidate).existsSync()) directories.add(candidate);
      }
    } on FileSystemException {
      // A version directory disappearing between stat and list is harmless.
    }
  }

  addVersionBins('$home/.nvm/versions/node', '/bin');
  addVersionBins('$home/.local/share/fnm/node-versions', '/installation/bin');
  return directories;
}

/// Ordered search path for [resolveDesktopAgentExecutable]: the inherited
/// PATH first, then the well-known GUI install locations.
List<String> desktopAgentSearchDirectories() {
  final directories = <String>[];
  void addAll(Iterable<String> candidates) {
    for (final candidate in candidates) {
      final trimmed = candidate.trim();
      if (!trimmed.startsWith('/') || directories.contains(trimmed)) continue;
      directories.add(trimmed);
    }
  }

  final inheritedPath = Platform.environment['PATH'] ?? '';
  addAll(inheritedPath.split(':'));
  addAll(_kDesktopAgentSystemPathDirectories);
  addAll(_desktopAgentUserPathDirectories());
  addAll(_desktopAgentGlobbedPathDirectories());
  return directories;
}

String _expandTilde(String path) {
  if (!path.startsWith('~')) return path;
  final home = Platform.environment['HOME']?.trim() ?? '';
  if (home.isEmpty) return path;
  return home + path.substring(1);
}

/// Resolve only executables shipped inside this app, never a credential-bearing
/// command of the same name found on a project or user PATH.
String? bundledDesktopAgent(String name) {
  if (!const {
    'omnibot-pi-acp',
    'claude-agent-acp',
    'codex-acp',
  }.contains(name)) {
    return null;
  }
  final root = File(Platform.resolvedExecutable).parent.parent;
  final launcher = File('${root.path}/Resources/agents/bin/$name');
  if (!launcher.existsSync()) return null;
  final cli = switch (name) {
    'codex-acp' => 'codex',
    'claude-agent-acp' => 'claude',
    _ => null,
  };
  if (cli != null && resolveDesktopAgentExecutable(cli) == null) return null;
  return launcher.path;
}

String get desktopAgentRegistryDirectory =>
    '${Platform.environment['HOME']}/$desktopSupportPath/Agents';

/// Only packaged launchers and installed registry Node packages are managed. User-supplied commands
/// keep their own execution environment and need no runtime download.
bool desktopAgentNeedsNode(String executable) {
  if (executable.startsWith('$desktopAgentRegistryDirectory/') &&
      executable.contains('/node_modules/')) {
    return true;
  }
  final bin = File(Platform.resolvedExecutable).parent.parent.path;
  return const [
    'omnibot-pi-acp',
    'codex-acp',
    'claude-agent-acp',
  ].any((name) => executable == '$bin/Resources/agents/bin/$name');
}

/// Resolves a bare executable name against the inherited PATH and the known
/// macOS GUI install directories. Absolute or relative paths are returned
/// expanded but otherwise unchanged, so a caller-provided binary always wins.
String? resolveDesktopAgentExecutable(String executable) {
  final trimmed = executable.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError.value(executable, 'executable');
  }
  final expanded = _expandTilde(trimmed);
  if (expanded.contains(Platform.pathSeparator)) {
    return expanded;
  }
  final bundled = bundledDesktopAgent(expanded);
  if (bundled != null) return bundled;
  // 73 == 0o111: any execute bit set. Dart has no octal literal syntax.
  const executeBits = 73;
  for (final directory in desktopAgentSearchDirectories()) {
    final candidate = '$directory/$expanded';
    try {
      final stat = File(candidate).statSync();
      if (stat.type == FileSystemEntityType.file &&
          stat.mode & executeBits != 0) {
        return candidate;
      }
    } on FileSystemException {
      continue;
    }
  }
  return null;
}

bool isCodexAdapter(String executable, [List<String> args = const []]) {
  // A launcher can be wrapped in env to isolate a profile.
  bool matches(String path) => desktopAdapterName(path) == 'codex-acp';
  return matches(executable) ||
      (desktopFileName(executable) == 'env' && args.any(matches));
}

/// Spawns an Agent process on stdio with a GUI-complete PATH.
///
/// This is the shared stdio launcher for every desktop consumer, including
/// the phone remote bridge: the returned [Process] exposes the Agent's real
/// stdin/stdout/stderr so an external bridge can multiplex the same official
/// JSON-RPC bytes without a second protocol.
///
/// The child PATH is the resolved search path, so the Agent's own subprocess
/// invocations (node, git, python, ...) resolve the same way they would in a
/// login shell.
Future<Process> startDesktopAgent(
  String executable,
  List<String> args,
  String cwd, {
  Map<String, String> environment = const {},
  bool Function()? canStart,
}) async {
  final resolved = resolveDesktopAgentExecutable(executable);
  if (resolved == null) {
    final requiredCli = switch (executable) {
      'claude-agent-acp' => 'claude',
      'codex-acp' => 'codex',
      _ => executable,
    };
    throw _DesktopAgentProblem(
      '未找到「${desktopFileName(requiredCli)}」，请安装命令行工具或在「模型提供商」中更换启动命令。',
    );
  }
  if (isCodexAdapter(resolved)) {
    final profile =
        environment['CODEX_HOME'] ?? Platform.environment['CODEX_HOME'];
    if (profile != null &&
        profile.startsWith('/') &&
        !await Directory(profile).exists()) {
      // A removed account directory must not silently select a different login.
      throw _DesktopAgentProblem('Codex 配置目录不存在，请在「模型提供商 → 启动设置」中重新选择配置目录。');
    }
  }
  final node = desktopAgentNeedsNode(resolved)
      ? await DesktopNodeRuntime.shared.ensureReady()
      : null;
  if (canStart?.call() == false) throw StateError('会话已关闭');
  final normalizedCwd = cwd.trim();
  return Process.start(
    resolved,
    List<String>.from(args),
    workingDirectory: normalizedCwd.isEmpty ? null : normalizedCwd,
    environment: <String, String>{
      ...environment,
      if (node != null) ...{
        'OMNI_AGENT_NODE': node.path,
        'NODE_OPTIONS': '',
        'NODE_PATH': '',
      },
      'PATH': <String>{
        if (node != null) File(node.path).parent.path,
        ...desktopAgentSearchDirectories(),
      }.join(':'),
    },
  );
}
