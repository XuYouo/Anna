import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'workspace_fs.dart';
import 'workspace_path.dart';

part 'workspace_git_operations.dart';
part 'workspace_review.dart';
part 'workspace_turn.dart';

/// Git 文件状态(按 porcelain XY 字符映射)。
enum WorkspaceGitFileState {
  unmodified,
  modified,
  added,
  deleted,
  renamed,
  copied,
  typeChanged,
  untracked,
  conflicted,
}

/// `git status` 里的一条文件记录。
class WorkspaceGitFileEntry {
  const WorkspaceGitFileEntry({
    required this.path,
    required this.indexState,
    required this.worktreeState,
    this.originPath,
  });

  /// 相对面板 cwd 的路径(rename 时为当前路径)。
  final String path;

  /// rename/copy 时的原路径。
  final String? originPath;

  /// 暂存区(index)侧状态,X 列。
  final WorkspaceGitFileState indexState;

  /// 工作区侧状态,Y 列。
  final WorkspaceGitFileState worktreeState;

  bool get hasStagedChange => indexState != WorkspaceGitFileState.unmodified;

  bool get hasUnstagedChange =>
      worktreeState != WorkspaceGitFileState.unmodified;

  bool get isUntracked => worktreeState == WorkspaceGitFileState.untracked;

  /// 列表行用的展示状态:冲突 > 未跟踪 > 暂存侧 > 工作区侧。
  WorkspaceGitFileState get displayState {
    if (indexState == WorkspaceGitFileState.conflicted ||
        worktreeState == WorkspaceGitFileState.conflicted) {
      return WorkspaceGitFileState.conflicted;
    }
    if (hasStagedChange) {
      return indexState;
    }
    if (hasUnstagedChange) {
      return worktreeState;
    }
    return WorkspaceGitFileState.unmodified;
  }
}

/// 一次 `git status --branch --porcelain` 的解析结果。
class WorkspaceGitStatus {
  const WorkspaceGitStatus({
    required this.entries,
    this.branch,
    this.upstream,
    this.ahead = 0,
    this.behind = 0,
    this.detached = false,
    this.noCommitsYet = false,
  });

  final String? branch;
  final String? upstream;
  final int ahead;
  final int behind;
  final bool detached;
  final bool noCommitsYet;
  final List<WorkspaceGitFileEntry> entries;

  List<WorkspaceGitFileEntry> get stagedEntries =>
      entries.where((entry) => entry.hasStagedChange).toList(growable: false);

  List<WorkspaceGitFileEntry> get unstagedEntries =>
      entries.where((entry) => entry.hasUnstagedChange).toList(growable: false);
}

/// diff 渲染行的种类。
enum WorkspaceDiffLineKind { added, removed, context, meta, hunk }

/// diff 的一行(已去换行符)。
class WorkspaceDiffLine {
  const WorkspaceDiffLine(this.kind, this.text);

  final WorkspaceDiffLineKind kind;
  final String text;
}

/// git 调用失败。
class WorkspaceGitException implements Exception {
  const WorkspaceGitException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 面板的 Git 服务:全部通过 `git -C <cwd> ...` 子进程完成,
/// 路径参数都是相对 [cwd] 的面板内路径,操作范围不会越过 cwd。
class WorkspaceGit {
  WorkspaceGit({
    required this.cwd,
    required this.fs,
    this.binary,
    this.environment,
  });

  final String cwd;
  final WorkspaceFs fs;
  final String? binary;

  /// 额外注入子进程的环境变量(测试里用它隔离用户全局 git 配置)。
  final Map<String, String>? environment;

  /// 常见安装路径优先(GUI 启动的应用 PATH 里可能没有 homebrew git)。
  static Future<WorkspaceGit?> tryLoad({
    required String cwd,
    required WorkspaceFs fs,
  }) async {
    final binary = await resolveBinary();
    if (binary == null) {
      return null;
    }
    return WorkspaceGit(cwd: cwd, fs: fs, binary: binary);
  }

  static Future<String?> resolveBinary() async {
    for (final candidate in const [
      '/usr/bin/git',
      '/opt/homebrew/bin/git',
      '/usr/local/bin/git',
    ]) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
    try {
      final result = await Process.run('git', const ['--version']);
      if (result.exitCode == 0) {
        return 'git';
      }
    } on ProcessException {
      // ignore: fallthrough to null
    }
    return null;
  }

  Future<ProcessResult> _run(
    List<String> args, {
    String? input,
    Duration? timeout,
    bool strictUtf8 = false,
  }) async {
    final bin = binary ?? await resolveBinary();
    if (bin == null) throw const WorkspaceGitException('未找到 git 命令');
    final environment = {
      ...?this.environment,
      'LC_ALL': 'C',
      'GIT_TERMINAL_PROMPT': '0',
    };
    final decoder = Utf8Decoder(allowMalformed: !strictUtf8);
    Timer? deadline;
    try {
      final process = await Process.start(
        bin,
        args,
        workingDirectory: cwd,
        environment: environment,
      );
      if (timeout != null) {
        deadline = Timer(timeout, () => process.kill(ProcessSignal.sigkill));
      }
      final out = process.stdout.transform(decoder).join();
      final err = process.stderr.transform(decoder).join();
      final write = () async {
        if (input != null) process.stdin.add(utf8.encode(input));
        await process.stdin.close();
      }();
      final (code, output, error, _) = await (
        process.exitCode,
        out,
        err,
        write,
      ).wait;
      if (code != 0) {
        final message = error.trim().isEmpty ? output.trim() : error.trim();
        throw WorkspaceGitException(
          message.isEmpty
              ? 'git ${args.first} 失败（退出码 $code）'
              : message.replaceAll(RegExp(r'(?<=://)[^/\s]+@'), '•••@'),
        );
      }
      return ProcessResult(process.pid, code, output, error);
    } on WorkspaceGitException {
      rethrow;
    } on Exception catch (error) {
      throw WorkspaceGitException('git 执行失败，$error');
    } finally {
      deadline?.cancel();
    }
  }

  String _file(String path) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        path
            .split('/')
            .any((part) => part.isEmpty || part == '..' || part == '.') ||
        path.contains('\x00')) {
      throw const WorkspaceGitException('请选择当前工作目录中的文件');
    }
    return path;
  }

  /// cwd 是否位于某个 Git 工作树内。
  Future<bool> isInsideWorkTree() async {
    try {
      final result = await _run(const ['rev-parse', '--is-inside-work-tree']);
      return (result.stdout as String).trim() == 'true';
    } on WorkspaceGitException {
      return false;
    }
  }

  /// 面板 cwd 范围内的状态(含分支信息)。
  ///
  /// porcelain 输出的路径是**仓库根相对**的:cwd 是仓库子目录时必须
  /// 减去 `show-prefix` 前缀,否则后续 diff/stage(用 cwd 相对路径)
  /// 会因前缀对不上而失败、列表也会混入目录外内容。
  Future<WorkspaceGitStatus> status() async {
    final result = await _run(const [
      'status',
      '--porcelain=v1',
      '-z',
      '--branch',
      '--untracked-files=all',
      '--',
      '.',
    ]);
    final status = parseStatus(result.stdout as String);
    final prefix = await _showPrefix();
    if (prefix == null) {
      return status;
    }
    return stripStatusPrefix(status, prefix);
  }

  /// cwd 相对仓库根的前缀(如 `sub/dir/`);cwd 即仓库根时返回 null。
  Future<String?> _showPrefix() async {
    final result = await _run(const ['rev-parse', '--show-prefix']);
    final prefix = (result.stdout as String).trim();
    return prefix.isEmpty ? null : prefix;
  }

  /// 把 porcelain 状态里的仓库根相对路径改写成 cwd 相对路径,
  /// 并丢弃不在前缀下的条目(防御异常输出)。
  static WorkspaceGitStatus stripStatusPrefix(
    WorkspaceGitStatus status,
    String prefix,
  ) {
    final entries = <WorkspaceGitFileEntry>[];
    for (final entry in status.entries) {
      if (!entry.path.startsWith(prefix)) {
        continue;
      }
      final origin = entry.originPath;
      entries.add(
        WorkspaceGitFileEntry(
          path: entry.path.substring(prefix.length),
          originPath: origin != null && origin.startsWith(prefix)
              ? origin.substring(prefix.length)
              : origin,
          indexState: entry.indexState,
          worktreeState: entry.worktreeState,
        ),
      );
    }
    return WorkspaceGitStatus(
      entries: entries,
      branch: status.branch,
      upstream: status.upstream,
      ahead: status.ahead,
      behind: status.behind,
      detached: status.detached,
      noCommitsYet: status.noCommitsYet,
    );
  }

  /// 单文件 diff 原文(staged 取 `--cached`,即 HEAD vs 暂存区)。
  Future<String> diff({
    required String relativePath,
    required bool staged,
  }) async {
    final result = await _run([
      '--literal-pathspecs',
      'diff',
      '--no-textconv',
      '--no-color',
      '--no-ext-diff',
      if (staged) '--cached',
      '--',
      _file(relativePath),
    ]);
    return result.stdout as String;
  }

  /// 未跟踪文件的合成 diff(读文件内容按新增行展示)。
  Future<List<WorkspaceDiffLine>> untrackedDiffLines(
    String relativePath, {
    int maxLines = 2000,
  }) async {
    final read = await fs.readText(relativePath);
    switch (read.status) {
      case WorkspaceReadStatus.loaded:
        final lines = read.content!.text.split('\n');
        if (lines.isNotEmpty && lines.last.isEmpty) {
          lines.removeLast();
        }
        final result = <WorkspaceDiffLine>[
          WorkspaceDiffLine(
            WorkspaceDiffLineKind.meta,
            'diff --git a/$relativePath b/$relativePath',
          ),
          const WorkspaceDiffLine(WorkspaceDiffLineKind.meta, '新文件'),
          WorkspaceDiffLine(
            WorkspaceDiffLineKind.hunk,
            '@@ -0,0 +1,${lines.length} @@',
          ),
        ];
        for (final line in lines.take(maxLines)) {
          result.add(WorkspaceDiffLine(WorkspaceDiffLineKind.added, '+$line'));
        }
        if (lines.length > maxLines) {
          result.add(
            const WorkspaceDiffLine(WorkspaceDiffLineKind.meta, '…内容过长,已截断'),
          );
        }
        return result;
      case WorkspaceReadStatus.tooLarge:
        return const [
          WorkspaceDiffLine(WorkspaceDiffLineKind.meta, '文件过大,跳过内容预览'),
        ];
      case WorkspaceReadStatus.binary:
        return const [
          WorkspaceDiffLine(WorkspaceDiffLineKind.meta, '二进制文件,跳过内容预览'),
        ];
      case WorkspaceReadStatus.missing:
      case WorkspaceReadStatus.notAccessible:
        return const [WorkspaceDiffLine(WorkspaceDiffLineKind.meta, '文件不可读')];
    }
  }

  /// 暂存单个文件(含未跟踪与删除)。
  Future<void> stage(String relativePath) async {
    await _run(['--literal-pathspecs', 'add', '--', _file(relativePath)]);
  }

  /// 暂存 cwd 范围内全部改动。
  Future<void> stageAll() async {
    await _run(const ['add', '-A', '--', '.']);
  }

  /// 取消暂存单个文件。
  Future<void> unstage(String relativePath) async {
    await _unstage(_file(relativePath));
  }

  Future<void> unstageAll() => _unstage('.');

  Future<void> _unstage(String path) async {
    if ((await status()).noCommitsYet) {
      await _run([
        '--literal-pathspecs',
        'rm',
        '-r',
        '--cached',
        '--ignore-unmatch',
        '--',
        path,
      ]);
    } else {
      await _run(['--literal-pathspecs', 'restore', '--staged', '--', path]);
    }
  }

  /// 提交**暂存区**内容。
  ///
  /// 语义与安全边界:
  /// - 只提交暂存区(index)里的内容。刻意不用 `git commit -- <路径>`
  ///   的部分提交模式:那个模式取的是工作树内容,同文件叠加的未暂存
  ///   改动会被一并带进提交。
  /// - cwd 是仓库子目录时,先做全仓库 status 检查:若存在范围之外的
  ///   已暂存条目,直接拒绝提交并给出清晰提示,绝不代替用户改动它们;
  /// - 暂存区没有任何内容时也拒绝,避免抛出难以理解的 git 原始报错。
  Future<String> commit(String message) async {
    final trimmed = message.trim();
    if (trimmed.isEmpty) {
      throw const WorkspaceGitException('提交说明不能为空');
    }
    final prefix = await _showPrefix();
    // 不带 pathspec 的 status 覆盖全仓库,路径为仓库根相对。
    final full = parseStatus(
      (await _run(const [
            'status',
            '--porcelain=v1',
            '-z',
            '--untracked-files=all',
          ])).stdout
          as String,
    );
    final stagedOutside = prefix == null
        ? const <WorkspaceGitFileEntry>[]
        : full.entries
              .where(
                (entry) =>
                    entry.hasStagedChange &&
                    (!entry.path.startsWith(prefix) ||
                        (entry.originPath != null &&
                            !entry.originPath!.startsWith(prefix))),
              )
              .toList(growable: false);
    if (stagedOutside.isNotEmpty) {
      final examples = stagedOutside
          .take(3)
          .map((entry) => entry.path)
          .join('、');
      throw WorkspaceGitException(
        '当前目录范围之外仍有 ${stagedOutside.length} 个已暂存条目'
        '($examples${stagedOutside.length > 3 ? ' 等' : ''}),'
        '为避免误提交已中止;请在仓库根先处理这些暂存内容再提交。',
      );
    }
    final stagedInside = full.entries
        .where((entry) => entry.hasStagedChange)
        .toList(growable: false);
    if (stagedInside.isEmpty) {
      throw const WorkspaceGitException('暂存区为空,请先暂存要提交的文件');
    }
    final result = await _run(['commit', '-m', trimmed]);
    return result.stdout as String;
  }

  /// 解析 `git status --porcelain=v1 -z --branch` 输出。
  static WorkspaceGitStatus parseStatus(String output) {
    String? branchLine;
    final entries = <WorkspaceGitFileEntry>[];
    final tokens = output.split('\x00');
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      if (token.isEmpty) {
        continue;
      }
      if (token.startsWith('## ')) {
        branchLine = token.substring(3);
        continue;
      }
      if (token.length < 4) {
        continue;
      }
      final x = token[0];
      final y = token[1];
      final path = token.substring(3);
      String? originPath;
      if (x == 'R' || x == 'C' || y == 'R' || y == 'C') {
        if (i + 1 < tokens.length) {
          originPath = tokens[++i];
        }
      }
      var indexState = _stateFor(x);
      var worktreeState = _stateFor(y);
      // '??':未跟踪只存在于工作区;暂存区视为无改动。
      if (indexState == WorkspaceGitFileState.untracked &&
          worktreeState == WorkspaceGitFileState.untracked) {
        indexState = WorkspaceGitFileState.unmodified;
      }
      // 'AA' / 'DD' 等双写冲突态。
      if (_isBothSidesConflict(x, y)) {
        indexState = WorkspaceGitFileState.conflicted;
        worktreeState = WorkspaceGitFileState.conflicted;
      }
      entries.add(
        WorkspaceGitFileEntry(
          path: path,
          originPath: originPath,
          indexState: indexState,
          worktreeState: worktreeState,
        ),
      );
    }
    return _parseBranch(branchLine, entries);
  }

  static bool _isBothSidesConflict(String x, String y) =>
      (x == 'A' && y == 'A') ||
      (x == 'D' && y == 'D') ||
      (x == 'U' || y == 'U');

  static WorkspaceGitFileState _stateFor(String ch) {
    switch (ch) {
      case 'M':
        return WorkspaceGitFileState.modified;
      case 'A':
        return WorkspaceGitFileState.added;
      case 'D':
        return WorkspaceGitFileState.deleted;
      case 'R':
        return WorkspaceGitFileState.renamed;
      case 'C':
        return WorkspaceGitFileState.copied;
      case 'T':
        return WorkspaceGitFileState.typeChanged;
      case 'U':
        return WorkspaceGitFileState.conflicted;
      case '?':
        return WorkspaceGitFileState.untracked;
      default:
        return WorkspaceGitFileState.unmodified;
    }
  }

  static WorkspaceGitStatus _parseBranch(
    String? line,
    List<WorkspaceGitFileEntry> entries,
  ) {
    if (line == null) {
      return WorkspaceGitStatus(entries: entries);
    }
    if (line.startsWith('No commits yet on ')) {
      return WorkspaceGitStatus(
        entries: entries,
        branch: line.substring('No commits yet on '.length),
        noCommitsYet: true,
      );
    }
    if (line.startsWith('HEAD (no branch)')) {
      return WorkspaceGitStatus(entries: entries, detached: true);
    }
    final dots = line.indexOf('...');
    if (dots == -1) {
      return WorkspaceGitStatus(entries: entries, branch: line);
    }
    final branch = line.substring(0, dots);
    final rest = line.substring(dots + 3);
    final bracket = rest.indexOf(' [');
    final upstream = bracket == -1 ? rest : rest.substring(0, bracket);
    var ahead = 0;
    var behind = 0;
    if (bracket != -1) {
      final detail = rest.substring(bracket + 2).replaceAll(']', '');
      for (final part in detail.split(',')) {
        final piece = part.trim().split(' ');
        if (piece.length == 2) {
          final value = int.tryParse(piece[1]);
          if (value != null && piece[0] == 'ahead') {
            ahead = value;
          } else if (value != null && piece[0] == 'behind') {
            behind = value;
          }
        }
      }
    }
    return WorkspaceGitStatus(
      entries: entries,
      branch: branch,
      upstream: upstream.isEmpty ? null : upstream,
      ahead: ahead,
      behind: behind,
    );
  }

  /// 解析 unified diff 文本为渲染行。
  static List<WorkspaceDiffLine> parseDiffLines(String raw) {
    final lines = <WorkspaceDiffLine>[];
    for (final line in raw.split('\n')) {
      if (line.startsWith('@@')) {
        lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.hunk, line));
        continue;
      }
      if (line.startsWith('+++') || line.startsWith('---')) {
        lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.meta, line));
        continue;
      }
      if (_metaPrefixes.any(line.startsWith)) {
        lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.meta, line));
        continue;
      }
      if (line.startsWith('+')) {
        lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.added, line));
        continue;
      }
      if (line.startsWith('-')) {
        lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.removed, line));
        continue;
      }
      lines.add(WorkspaceDiffLine(WorkspaceDiffLineKind.context, line));
    }
    while (lines.isNotEmpty && lines.last.text.isEmpty) {
      lines.removeLast();
    }
    return lines;
  }

  static const List<String> _metaPrefixes = [
    'diff --git',
    'index ',
    'new file',
    'deleted file',
    'similarity index',
    'dissimilarity index',
    'rename ',
    'copy ',
    'old mode',
    'new mode',
    'Binary files',
  ];
}
