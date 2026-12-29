import 'dart:convert';
import 'dart:io';

/// Git repository inspection result used by the multi-agent dispatch flow.
class GitWorktreeRepoInfo {
  const GitWorktreeRepoInfo({
    required this.isGit,
    required this.directoryExists,
    this.repoRoot,
    this.headCommit,
    this.currentBranch,
    this.hasUncommittedChanges = false,
    this.message,
  });

  final bool isGit;
  final bool directoryExists;
  final String? repoRoot;
  final String? headCommit;
  final String? currentBranch;
  final bool hasUncommittedChanges;
  final String? message;

  /// Whether independent worktrees from HEAD can be created for this directory.
  bool get canUseWorktree =>
      isGit &&
      directoryExists &&
      repoRoot != null &&
      headCommit != null &&
      headCommit!.isNotEmpty;
}

/// A planned (or already created) isolated worktree for one agent target.
class DispatchWorktreePlan {
  const DispatchWorktreePlan({
    required this.agentIndex,
    required this.repoRoot,
    required this.worktreePath,
    required this.branch,
    required this.baseCommit,
  });

  final int agentIndex;
  final String repoRoot;
  final String worktreePath;
  final String branch;
  final String baseCommit;

  @override
  String toString() =>
      'DispatchWorktreePlan(agentIndex: $agentIndex, branch: $branch, '
      'worktreePath: $worktreePath, baseCommit: $baseCommit)';
}

/// Describes one failed worktree creation without hiding other outcomes.
class DispatchWorktreeFailure {
  const DispatchWorktreeFailure({required this.plan, required this.message});

  final DispatchWorktreePlan plan;
  final String message;

  int get agentIndex => plan.agentIndex;
}

/// Complete outcome of a batch creation. Partial failures are never silent.
class DispatchWorktreeBatchResult {
  const DispatchWorktreeBatchResult({
    required this.created,
    required this.failures,
  });

  final List<DispatchWorktreePlan> created;
  final List<DispatchWorktreeFailure> failures;

  bool get isFullSuccess => failures.isEmpty;
  bool get hasPartialFailure => created.isNotEmpty && failures.isNotEmpty;
}

/// Creates independent Git worktrees and unique branches from HEAD.
///
/// Safety contract:
/// - Worktrees branch from the inspected HEAD commit, never from uncommitted
///   working tree state.
/// - Existing directories and branches are never overwritten.
/// - This service never deletes directories or branches. Created worktrees and
///   branches stay on disk for later integration.
/// - Batch failures are reported per item alongside succeeded items so callers
///   can surface partial failure explicitly.
class DispatchWorktreeService {
  const DispatchWorktreeService({this.gitExecutable = 'git'});

  final String gitExecutable;

  Future<ProcessResult> _runGit(List<String> args, {String? workingDirectory}) {
    return Process.run(
      gitExecutable,
      args,
      workingDirectory: workingDirectory,
      runInShell: false,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  }

  /// Inspects [cwd] without modifying the repository.
  Future<GitWorktreeRepoInfo> inspect(String cwd) async {
    final dirExists = await Directory(cwd).exists();
    if (!dirExists) {
      return GitWorktreeRepoInfo(
        isGit: false,
        directoryExists: false,
        message: '目录不存在：$cwd',
      );
    }

    try {
      final topLevel = await _runGit([
        '-C',
        cwd,
        'rev-parse',
        '--show-toplevel',
      ]);
      if (topLevel.exitCode != 0) {
        return const GitWorktreeRepoInfo(isGit: false, directoryExists: true);
      }

      final repoRoot = (topLevel.stdout as String).trim();
      final headResult = await _runGit([
        '-C',
        cwd,
        'rev-parse',
        '--verify',
        'HEAD',
      ]);
      final headCommit = headResult.exitCode == 0
          ? (headResult.stdout as String).trim()
          : null;

      final branchResult = await _runGit([
        '-C',
        cwd,
        'symbolic-ref',
        '--short',
        '-q',
        'HEAD',
      ]);
      final currentBranch = branchResult.exitCode == 0
          ? (branchResult.stdout as String).trim()
          : null;

      final statusResult = await _runGit(['-C', cwd, 'status', '--porcelain']);
      final hasUncommittedChanges =
          statusResult.exitCode == 0 &&
          (statusResult.stdout as String).trim().isNotEmpty;

      String? message;
      if (headCommit == null || headCommit.isEmpty) {
        message = '当前 Git 仓库还没有提交（HEAD 尚不存在），无法从 HEAD 创建工作树。';
      }

      return GitWorktreeRepoInfo(
        isGit: true,
        directoryExists: true,
        repoRoot: repoRoot.isEmpty ? null : repoRoot,
        headCommit: headCommit == null || headCommit.isEmpty
            ? null
            : headCommit,
        currentBranch: currentBranch == null || currentBranch.isEmpty
            ? null
            : currentBranch,
        hasUncommittedChanges: hasUncommittedChanges,
        message: message,
      );
    } on ProcessException catch (e) {
      return GitWorktreeRepoInfo(
        isGit: false,
        directoryExists: true,
        message: '无法运行 Git（${e.executable}）：${e.message}',
      );
    }
  }

  /// Builds a preview plan for [agentIndices] without creating anything.
  ///
  /// Planned worktrees live outside the repository in a sibling directory
  /// `<repoName>-worktrees/` so they do not pollute the repository's untracked
  /// files. Branches and paths are unique per agent index and batch token.
  List<DispatchWorktreePlan> buildPlans({
    required GitWorktreeRepoInfo repoInfo,
    required List<int> agentIndices,
    required List<String> agents,
    required String batchToken,
  }) {
    if (!repoInfo.canUseWorktree || repoInfo.repoRoot == null) {
      throw ArgumentError.value(
        repoInfo.message ?? '目录不支持创建 Git 工作树',
        'repoInfo',
      );
    }
    final repoRoot = repoInfo.repoRoot!;
    final baseCommit = repoInfo.headCommit!;
    final parentDir = _dirname(repoRoot);
    final repoName = _basename(repoRoot);
    final worktreesRoot = _joinPath(parentDir, '$repoName-worktrees');

    final plans = <DispatchWorktreePlan>[];
    for (final index in agentIndices) {
      if (index < 0 || index >= agents.length) {
        throw RangeError.index(index, agents, 'agentIndices');
      }
      final slug = _slugify(agents[index]);
      final branch = 'omni-dispatch/$batchToken-${index + 1}-$slug';
      final flatBranch = branch.replaceAll('/', '-');
      var candidate = _joinPath(worktreesRoot, flatBranch);
      var attempt = 2;
      while (Directory(candidate).existsSync()) {
        candidate = _joinPath(worktreesRoot, '$flatBranch-$attempt');
        attempt++;
      }
      plans.add(
        DispatchWorktreePlan(
          agentIndex: index,
          repoRoot: repoRoot,
          worktreePath: candidate,
          branch: branch,
          baseCommit: baseCommit,
        ),
      );
    }
    return plans;
  }

  /// Creates each planned worktree sequentially to avoid git ref lock races.
  ///
  /// Never deletes any directory: pre-existing paths are refused and reported
  /// as failures. Created worktrees remain available for integration.
  Future<DispatchWorktreeBatchResult> createWorktrees(
    List<DispatchWorktreePlan> plans,
  ) async {
    final created = <DispatchWorktreePlan>[];
    final failures = <DispatchWorktreeFailure>[];

    for (final plan in plans) {
      try {
        if (plan.branch.trim().isEmpty || plan.worktreePath.trim().isEmpty) {
          failures.add(
            DispatchWorktreeFailure(plan: plan, message: '分支名或工作树路径为空'),
          );
          continue;
        }

        if (Directory(plan.worktreePath).existsSync()) {
          failures.add(
            DispatchWorktreeFailure(
              plan: plan,
              message: '目标路径已存在，为避免覆盖用户目录已跳过：${plan.worktreePath}',
            ),
          );
          continue;
        }

        final refCheck = await _runGit([
          '-C',
          plan.repoRoot,
          'show-ref',
          '--verify',
          '--quiet',
          'refs/heads/${plan.branch}',
        ]);
        if (refCheck.exitCode == 0) {
          failures.add(
            DispatchWorktreeFailure(
              plan: plan,
              message: '分支已存在，为避免覆盖已跳过：${plan.branch}',
            ),
          );
          continue;
        }

        final result = await _runGit([
          '-C',
          plan.repoRoot,
          'worktree',
          'add',
          '-b',
          plan.branch,
          plan.worktreePath,
          plan.baseCommit,
        ]);

        if (result.exitCode == 0) {
          created.add(plan);
        } else {
          final stderrText = (result.stderr as String).trim();
          final stdoutText = (result.stdout as String).trim();
          final detail = stderrText.isNotEmpty ? stderrText : stdoutText;
          failures.add(
            DispatchWorktreeFailure(
              plan: plan,
              message: detail.isEmpty
                  ? 'git worktree add 退出码 ${result.exitCode}'
                  : detail,
            ),
          );
        }
      } on ProcessException catch (e) {
        failures.add(
          DispatchWorktreeFailure(plan: plan, message: '无法运行 Git：${e.message}'),
        );
      }
    }

    return DispatchWorktreeBatchResult(created: created, failures: failures);
  }

  static String _slugify(String raw) {
    final lowered = raw.toLowerCase();
    final buffer = StringBuffer();
    var lastWasDash = true;
    for (final unit in lowered.codeUnits) {
      final isAlphaNum =
          (unit >= 0x61 && unit <= 0x7A) || (unit >= 0x30 && unit <= 0x39);
      if (isAlphaNum) {
        buffer.writeCharCode(unit);
        lastWasDash = false;
      } else if (!lastWasDash) {
        buffer.write('-');
        lastWasDash = true;
      }
    }
    var slug = buffer.toString();
    while (slug.endsWith('-')) {
      slug = slug.substring(0, slug.length - 1);
    }
    if (slug.length > 24) {
      slug = slug.substring(0, 24);
      while (slug.endsWith('-')) {
        slug = slug.substring(0, slug.length - 1);
      }
    }
    return slug.isEmpty ? 'agent' : slug;
  }

  static String _dirname(String path) {
    final normalized = path
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    final index = normalized.lastIndexOf('/');
    if (index < 0) return '.';
    if (index == 0) return '/';
    return normalized.substring(0, index);
  }

  static String _basename(String path) {
    final normalized = path
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    final index = normalized.lastIndexOf('/');
    return index >= 0 ? normalized.substring(index + 1) : normalized;
  }

  static String _joinPath(String parent, String child) {
    final normalizedParent = parent
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    return '$normalizedParent/$child';
  }
}
