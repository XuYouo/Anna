import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/dispatch/worktree_service.dart';

void main() {
  late Directory tempRoot;
  late DispatchWorktreeService service;

  Future<ProcessResult> git(String dir, List<String> args) {
    return Process.run('git', ['-C', dir, ...args], runInShell: false);
  }

  Future<void> expectGitOk(String dir, List<String> args) async {
    final result = await git(dir, args);
    expect(result.exitCode, 0, reason: 'git $args failed: ${result.stderr}');
  }

  setUp(() async {
    service = const DispatchWorktreeService();
    final raw = await Directory.systemTemp.createTemp('omni_dispatch_wt_test_');
    // Resolve /var -> /private/var on macOS to match `git rev-parse --show-toplevel`.
    tempRoot = Directory(await raw.resolveSymbolicLinks());
  });

  tearDown(() async {
    // Only temporary test directories are ever removed here.
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<String> createGitRepo({bool commit = true}) async {
    final dir = Directory('${tempRoot.path}/repo');
    await dir.create(recursive: true);
    await expectGitOk(dir.path, ['init', '-b', 'main']);
    await File('${dir.path}/tracked.txt').writeAsString('committed version\n');
    if (commit) {
      await expectGitOk(dir.path, ['add', 'tracked.txt']);
      await expectGitOk(dir.path, [
        '-c',
        'user.name=Dispatch Test',
        '-c',
        'user.email=dispatch-test@example.invalid',
        'commit',
        '-m',
        'initial',
      ]);
    }
    return dir.path;
  }

  test('非 Git 目录与不存在目录返回可共享的检查结果', () async {
    final plain = await Directory('${tempRoot.path}/plain').create();
    final info = await service.inspect(plain.path);
    expect(info.isGit, isFalse);
    expect(info.directoryExists, isTrue);
    expect(info.canUseWorktree, isFalse);

    final missing = await service.inspect('${tempRoot.path}/does-not-exist');
    expect(missing.isGit, isFalse);
    expect(missing.directoryExists, isFalse);
    expect(missing.canUseWorktree, isFalse);
  });

  test('无提交的 Git 仓库 HEAD 不存在，不可创建工作树', () async {
    final repo = await createGitRepo(commit: false);
    final info = await service.inspect(repo);
    expect(info.isGit, isTrue);
    expect(info.headCommit, isNull);
    expect(info.canUseWorktree, isFalse);
    expect(info.message, isNotNull);
  });

  test('计划与批量创建从 HEAD 检出，不带未提交改动且保留目录与分支', () async {
    final repo = await createGitRepo();
    await File('$repo/tracked.txt').writeAsString('dirty local edit\n');
    await File('$repo/untracked.txt').writeAsString('local only\n');

    final info = await service.inspect(repo);
    expect(info.isGit, isTrue);
    expect(info.canUseWorktree, isTrue);
    expect(info.hasUncommittedChanges, isTrue);
    expect(info.currentBranch, 'main');

    final plans = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0, 2],
      agents: const ['Claude Code', '占位智能体', 'Gemini CLI'],
      batchToken: 'batchabc',
    );
    expect(plans, hasLength(2));
    expect(plans[0].branch, isNot(plans[1].branch));
    expect(plans[0].worktreePath, isNot(plans[1].worktreePath));

    // Planned worktrees live outside the repository (sibling directory).
    final repoRoot = info.repoRoot!;
    final parentOfRepo = Directory(repoRoot).parent.path;
    for (final plan in plans) {
      expect(plan.worktreePath.startsWith('$parentOfRepo/'), isTrue);
      expect(Directory(plan.worktreePath).existsSync(), isFalse);
    }

    final result = await service.createWorktrees(plans);
    expect(result.failures, isEmpty);
    expect(result.isFullSuccess, isTrue);
    expect(result.created, hasLength(2));

    for (final plan in plans) {
      final dir = Directory(plan.worktreePath);
      expect(await dir.exists(), isTrue);
      expect(
        await File('${plan.worktreePath}/tracked.txt').readAsString(),
        'committed version\n',
      );
      expect(
        await File('${plan.worktreePath}/untracked.txt').exists(),
        isFalse,
      );
      final branchOut = await git(plan.worktreePath, [
        'rev-parse',
        '--abbrev-ref',
        'HEAD',
      ]);
      expect((branchOut.stdout as String).trim(), plan.branch);
      final headOut = await git(plan.worktreePath, ['rev-parse', 'HEAD']);
      expect((headOut.stdout as String).trim(), info.headCommit);
    }

    // Original working tree dirty edits are untouched, branches retained.
    expect(
      await File('$repo/tracked.txt').readAsString(),
      'dirty local edit\n',
    );
    final branchList = await git(repo, [
      'branch',
      '--list',
      'omni-dispatch/*',
      '--format=%(refname:short)',
    ]);
    final branches = (branchList.stdout as String)
        .trim()
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toSet();
    expect(branches, {plans[0].branch, plans[1].branch});
  });

  test('部分失败显式返回失败明细，绝不删除或覆盖已有用户目录与分支', () async {
    final repo = await createGitRepo();
    final info = await service.inspect(repo);
    final plans = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0, 1, 2],
      agents: const ['A', 'B', 'C'],
      batchToken: 'partialtok',
    );

    // Occupy middle target's path with a pre-existing user directory + marker.
    final userDir = Directory(plans[1].worktreePath);
    await userDir.create(recursive: true);
    final marker = File('${userDir.path}/user-file.txt');
    await marker.writeAsString('do not delete me');

    final result = await service.createWorktrees(plans);

    expect(result.isFullSuccess, isFalse);
    expect(result.hasPartialFailure, isTrue);
    expect(result.created.map((p) => p.agentIndex).toList(), [0, 2]);
    expect(result.failures, hasLength(1));
    expect(result.failures.single.agentIndex, 1);
    expect(result.failures.single.message, contains('已存在'));

    expect(await userDir.exists(), isTrue);
    expect(await marker.readAsString(), 'do not delete me');
    expect(Directory(plans[0].worktreePath).existsSync(), isTrue);
    expect(Directory(plans[2].worktreePath).existsSync(), isTrue);
  });

  test('已存在的同名分支会导致该目标失败而非复用或覆盖', () async {
    final repo = await createGitRepo();
    final info = await service.inspect(repo);
    final plans = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0],
      agents: const ['A'],
      batchToken: 'branchtok',
    );
    await expectGitOk(repo, ['branch', plans.single.branch]);

    final result = await service.createWorktrees(plans);
    expect(result.created, isEmpty);
    expect(result.failures.single.message, contains('分支已存在'));
    expect(Directory(plans.single.worktreePath).existsSync(), isFalse);
  });

  test('中文与特殊字符智能体名生成的分支名均通过 git check-ref-format 校验', () async {
    final repo = await createGitRepo();
    final info = await service.inspect(repo);
    final plans = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0, 1, 2],
      agents: const ['智能体（甲）', 'Claude / Sonnet 4.6!', '..--@@'],
      batchToken: 'refcheck',
    );
    for (final plan in plans) {
      await expectGitOk(repo, [
        'check-ref-format',
        'refs/heads/${plan.branch}',
      ]);
    }
  });

  test('已存在计划路径时自动避开生成新路径', () async {
    final repo = await createGitRepo();
    final info = await service.inspect(repo);
    final first = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0],
      agents: const ['Same Name'],
      batchToken: 'samebatch',
    );
    await Directory(first.single.worktreePath).create(recursive: true);

    final second = service.buildPlans(
      repoInfo: info,
      agentIndices: const [0],
      agents: const ['Same Name'],
      batchToken: 'samebatch',
    );
    expect(second.single.worktreePath, isNot(first.single.worktreePath));
  });
}
