import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';
import 'package:ui/desktop/workspace/workspace_git.dart';

import 'temp_workspace.dart';

/// Git 服务的端到端测试:全部运行在临时仓库里(隔离全局配置)。
void main() {
  late Directory repo;
  late String gitBinary;
  late String globalConfig;
  late Map<String, String> env;
  late WorkspaceFs fs;
  late WorkspaceGit git;

  setUpAll(() async {
    final binary = await resolveGitBinary();
    if (binary == null) {
      markTestSkipped('未安装 git,跳过 Git 面板测试');
    }
    gitBinary = binary!;
  });

  setUp(() async {
    repo = await createTempGitRepo();
    globalConfig = '${repo.path}/.git/config-global';
    if (!File(globalConfig).existsSync()) {
      File(globalConfig).writeAsStringSync('');
    }
    env = isolatedGitEnv(globalConfig);
    fs = await WorkspaceFs.load(repo.path);
    git = WorkspaceGit(
      cwd: repo.path,
      fs: fs,
      binary: gitBinary,
      environment: env,
    );
  });

  tearDown(() async {
    await cleanupTemp(repo);
  });

  Future<void> setupGit(List<String> args) async {
    final result = await Process.run(
      gitBinary,
      args,
      workingDirectory: repo.path,
      environment: env,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (result.exitCode != 0) {
      fail('git ${args.join(" ")} 失败: ${result.stderr}');
    }
  }

  group('parseStatus(纯解析)', () {
    test('未跟踪 / 双侧修改 / 重命名 / 冲突', () {
      final status = WorkspaceGit.parseStatus(
        '## main...origin/main [ahead 1, behind 2]\x00'
        '?? new.txt\x00'
        'MM both.txt\x00'
        'R  renamed.txt\x00old_name.txt\x00'
        'UU conflict.txt\x00'
        'A  staged.txt\x00',
      );
      expect(status.branch, 'main');
      expect(status.upstream, 'origin/main');
      expect(status.ahead, 1);
      expect(status.behind, 2);

      final byPath = {for (final entry in status.entries) entry.path: entry};
      expect(byPath['new.txt']!.isUntracked, isTrue);
      expect(byPath['new.txt']!.hasStagedChange, isFalse);
      expect(byPath['new.txt']!.hasUnstagedChange, isTrue);

      expect(byPath['both.txt']!.hasStagedChange, isTrue);
      expect(byPath['both.txt']!.hasUnstagedChange, isTrue);

      final renamed = byPath['renamed.txt']!;
      expect(renamed.originPath, 'old_name.txt');
      expect(renamed.displayState, WorkspaceGitFileState.renamed);

      expect(
        byPath['conflict.txt']!.displayState,
        WorkspaceGitFileState.conflicted,
      );
      expect(byPath['staged.txt']!.indexState, WorkspaceGitFileState.added);
      expect(byPath['staged.txt']!.hasUnstagedChange, isFalse);
    });

    test('尚无提交 / 游离 HEAD / 无上游', () {
      final fresh = WorkspaceGit.parseStatus('## No commits yet on master\x00');
      expect(fresh.noCommitsYet, isTrue);
      expect(fresh.branch, 'master');

      final detached = WorkspaceGit.parseStatus(
        '## HEAD (no branch)\x00?? a\x00',
      );
      expect(detached.detached, isTrue);

      final plain = WorkspaceGit.parseStatus('## main\x00');
      expect(plain.branch, 'main');
      expect(plain.upstream, isNull);
    });

    test('AA/DD 双写冲突态', () {
      final status = WorkspaceGit.parseStatus('AA both_added.txt\x00');
      expect(
        status.entries.single.displayState,
        WorkspaceGitFileState.conflicted,
      );
    });
  });

  group('parseDiffLines(纯解析)', () {
    test('增删/上下文/元信息/块头分类', () {
      final lines = WorkspaceGit.parseDiffLines(
        'diff --git a/a b/a\n'
        'index 111..222 100644\n'
        '--- a/a\n'
        '+++ b/a\n'
        '@@ -1,2 +1,2 @@\n'
        '-old\n'
        '+new\n'
        ' ctx\n',
      );
      expect(lines[0].kind, WorkspaceDiffLineKind.meta);
      expect(lines[4].kind, WorkspaceDiffLineKind.hunk);
      expect(lines[5].kind, WorkspaceDiffLineKind.removed);
      expect(lines[5].text, '-old');
      expect(lines[6].kind, WorkspaceDiffLineKind.added);
      expect(lines.last.kind, WorkspaceDiffLineKind.context);
    });

    test('空 diff 返回空列表', () {
      expect(WorkspaceGit.parseDiffLines(''), isEmpty);
      expect(WorkspaceGit.parseDiffLines('\n'), isEmpty);
    });
  });

  group('端到端(临时仓库)', () {
    test('isInsideWorkTree 与 status', () async {
      expect(await git.isInsideWorkTree(), isTrue);
      await File('${repo.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'a.txt']);
      await setupGit(['commit', '-m', 'init']);
      await File('${repo.path}/a.txt').writeAsString('two');
      await File('${repo.path}/b.txt').writeAsString('b');

      final status = await git.status();
      expect(status.branch, 'main');
      expect(status.noCommitsYet, isFalse);
      final byPath = {for (final entry in status.entries) entry.path: entry};
      expect(byPath['a.txt']!.hasUnstagedChange, isTrue);
      expect(byPath['a.txt']!.displayState, WorkspaceGitFileState.modified);
      expect(byPath['b.txt']!.isUntracked, isTrue);
      expect(status.stagedEntries, isEmpty);
      expect(status.unstagedEntries.length, 2);
    });

    test('stage / unstage / 全部暂存', () async {
      await File('${repo.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'a.txt']);
      await setupGit(['commit', '-m', 'init']);
      await File('${repo.path}/a.txt').writeAsString('two');
      await File('${repo.path}/b.txt').writeAsString('b');

      await git.stage('a.txt');
      var status = await git.status();
      expect(status.stagedEntries.single.path, 'a.txt');
      expect(status.unstagedEntries.single.path, 'b.txt');

      await git.unstage('a.txt');
      status = await git.status();
      expect(status.stagedEntries, isEmpty);
      expect(status.unstagedEntries.length, 2);

      await git.stageAll();
      status = await git.status();
      expect(status.stagedEntries.length, 2);

      await git.unstageAll();
      status = await git.status();
      expect(status.stagedEntries, isEmpty);
    });

    test('diff:未暂存 / 已暂存 / 未跟踪合成', () async {
      await File('${repo.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'a.txt']);
      await setupGit(['commit', '-m', 'init']);
      await File('${repo.path}/a.txt').writeAsString('two');

      final unstaged = WorkspaceGit.parseDiffLines(
        await git.diff(relativePath: 'a.txt', staged: false),
      );
      expect(
        unstaged.any(
          (line) =>
              line.kind == WorkspaceDiffLineKind.removed && line.text == '-one',
        ),
        isTrue,
      );
      expect(
        unstaged.any(
          (line) =>
              line.kind == WorkspaceDiffLineKind.added && line.text == '+two',
        ),
        isTrue,
      );

      await git.stage('a.txt');
      final staged = WorkspaceGit.parseDiffLines(
        await git.diff(relativePath: 'a.txt', staged: true),
      );
      expect(
        staged.any(
          (line) =>
              line.kind == WorkspaceDiffLineKind.added && line.text == '+two',
        ),
        isTrue,
      );
      // 全部暂存后,工作区 diff 为空。
      final worktree = await git.diff(relativePath: 'a.txt', staged: false);
      expect(WorkspaceGit.parseDiffLines(worktree), isEmpty);

      // 未跟踪文件的合成 diff:先创建文件。
      await File('${repo.path}/b.txt').writeAsString('b');
      final untrackedLines = await git.untrackedDiffLines('b.txt');
      expect(untrackedLines.first.kind, WorkspaceDiffLineKind.meta);
      expect(
        untrackedLines
            .where((line) => line.kind == WorkspaceDiffLineKind.added)
            .map((line) => line.text),
        contains('+b'),
      );
    });

    test('commit 只提交暂存内容:同文件叠加的未暂存改动不进提交', () async {
      await File('${repo.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'a.txt']);
      await setupGit(['commit', '-m', 'init']);

      // a.txt:先暂存 'two',再叠加未暂存修改 'three'。
      await File('${repo.path}/a.txt').writeAsString('two');
      await git.stage('a.txt');
      await File('${repo.path}/a.txt').writeAsString('three');
      // 另一个纯未暂存的未跟踪文件。
      await File('${repo.path}/b.txt').writeAsString('b');

      final output = await git.commit('panel 提交测试');
      expect(output, contains('panel 提交测试'));

      final names = await Process.run(
        gitBinary,
        ['show', '--name-only', '--format='],
        workingDirectory: repo.path,
        environment: env,
      );
      final committedNames = names.stdout as String;
      expect(committedNames, contains('a.txt'));
      expect(committedNames, isNot(contains('b.txt')));

      // 提交的是暂存版本 'two',不是工作区版本 'three'。
      final headContent = await Process.run(
        gitBinary,
        ['show', 'HEAD:a.txt'],
        workingDirectory: repo.path,
        environment: env,
      );
      expect((headContent.stdout as String).trim(), 'two');
      // 工作区改动原样保留,没有丢也没有进提交。
      expect(await File('${repo.path}/a.txt').readAsString(), 'three');

      final status = await git.status();
      final byPath = {for (final entry in status.entries) entry.path: entry};
      expect(byPath['a.txt']!.hasUnstagedChange, isTrue);
      expect(byPath['a.txt']!.hasStagedChange, isFalse);
      expect(byPath['b.txt']!.isUntracked, isTrue);

      // 空提交说明、空暂存区都拒绝。
      expect(() => git.commit('   '), throwsA(isA<WorkspaceGitException>()));
      expect(
        () => git.commit('再提交一次'),
        throwsA(
          isA<WorkspaceGitException>().having(
            (error) => error.message,
            'message',
            contains('暂存区为空'),
          ),
        ),
      );
    });

    test('子目录 cwd:范围外有暂存时拒绝提交且不改动它们', () async {
      final panelDir = await Directory('${repo.path}/panel_ws').create();
      await File('${panelDir.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'panel_ws/a.txt']);
      await setupGit(['commit', '-m', 'init']);

      final panelFs = await WorkspaceFs.load(panelDir.path);
      final panelGit = WorkspaceGit(
        cwd: panelDir.path,
        fs: panelFs,
        binary: gitBinary,
        environment: env,
      );

      // cwd 外(仓库根部)暂存一个面板看不见的文件。
      await Directory('${repo.path}/elsewhere').create();
      await File('${repo.path}/elsewhere/x.txt').writeAsString('x');
      await setupGit(['add', 'elsewhere/x.txt']);

      // cwd 内正常暂存。
      await File('${panelDir.path}/a.txt').writeAsString('two');
      await panelGit.stage('a.txt');

      var refused = false;
      try {
        await panelGit.commit('不应发生的提交');
        fail('范围外有暂存时必须拒绝提交');
      } on WorkspaceGitException catch (error) {
        refused = true;
        expect(error.message, contains('范围之外'));
        expect(error.message, contains('elsewhere/x.txt'));
        expect(error.message, contains('已中止'));
      }
      expect(refused, isTrue);

      // 什么都没提交,双方暂存状态原样保留(未被改动)。
      final head = await Process.run(
        gitBinary,
        ['log', '-1', '--format=%s'],
        workingDirectory: repo.path,
        environment: env,
      );
      expect((head.stdout as String).trim(), 'init');
      final repoStatus = await Process.run(
        gitBinary,
        ['status', '--porcelain'],
        workingDirectory: repo.path,
        environment: env,
      );
      final porcelain = repoStatus.stdout as String;
      expect(porcelain, contains('A  elsewhere/x.txt'));
      expect(porcelain, contains('M  panel_ws/a.txt'));
    });

    test('子目录 cwd:范围内干净时正常提交暂存内容', () async {
      final panelDir = await Directory('${repo.path}/panel_ws').create();
      await File('${panelDir.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'panel_ws/a.txt']);
      await setupGit(['commit', '-m', 'init']);

      final panelFs = await WorkspaceFs.load(panelDir.path);
      final panelGit = WorkspaceGit(
        cwd: panelDir.path,
        fs: panelFs,
        binary: gitBinary,
        environment: env,
      );

      // 范围内:暂存 a.txt;未跟踪 b.txt 不该被带走;范围外只有未暂存改动,
      // 不构成拒绝条件。
      await File('${panelDir.path}/a.txt').writeAsString('two');
      await panelGit.stage('a.txt');
      await File('${panelDir.path}/b.txt').writeAsString('b');
      await Directory('${repo.path}/elsewhere').create();
      await File('${repo.path}/elsewhere/y.txt').writeAsString('y-worktree');

      final output = await panelGit.commit('子目录提交');
      expect(output, contains('子目录提交'));

      final names = await Process.run(
        gitBinary,
        ['show', '--name-only', '--format='],
        workingDirectory: repo.path,
        environment: env,
      );
      final committedNames = names.stdout as String;
      expect(committedNames, contains('panel_ws/a.txt'));
      expect(committedNames, isNot(contains('b.txt')));
      expect(committedNames, isNot(contains('elsewhere')));

      final headContent = await Process.run(
        gitBinary,
        ['show', 'HEAD:panel_ws/a.txt'],
        workingDirectory: repo.path,
        environment: env,
      );
      expect((headContent.stdout as String).trim(), 'two');
      // b.txt 与范围外未暂存改动原样保留。
      expect(await File('${panelDir.path}/b.txt').readAsString(), 'b');
      expect(
        await File('${repo.path}/elsewhere/y.txt').readAsString(),
        'y-worktree',
      );
    });

    test('cwd 是仓库子目录:状态路径为 cwd 相对,diff/stage 可用', () async {
      final sub = await Directory('${repo.path}/panel_ws').create();
      await File('${sub.path}/a.txt').writeAsString('one');
      await setupGit(['add', 'panel_ws/a.txt']);
      await setupGit(['commit', '-m', 'init']);
      // 子目录外的文件,不应出现在面板状态里。
      await File('${repo.path}/top.txt').writeAsString('top');

      final panelFs = await WorkspaceFs.load(sub.path);
      final panelGit = WorkspaceGit(
        cwd: sub.path,
        fs: panelFs,
        binary: gitBinary,
        environment: env,
      );

      // 未跟踪 + 未暂存,验证 porcelain 根相对前缀被剥掉。
      await File('${sub.path}/a.txt').writeAsString('two');
      await File('${sub.path}/b.txt').writeAsString('b');

      final status = await panelGit.status();
      expect(status.entries.map((entry) => entry.path).toSet(), {
        'a.txt',
        'b.txt',
      }, reason: '不得出现 panel_ws/ 前缀,也不得混入目录外条目');

      // diff / stage / unstage 都吃 cwd 相对路径。
      final unstaged = WorkspaceGit.parseDiffLines(
        await panelGit.diff(relativePath: 'a.txt', staged: false),
      );
      expect(
        unstaged.any(
          (line) =>
              line.kind == WorkspaceDiffLineKind.added && line.text == '+two',
        ),
        isTrue,
      );

      await panelGit.stage('a.txt');
      var staged = await panelGit.status();
      expect(staged.stagedEntries.single.path, 'a.txt');
      final stagedDiff = WorkspaceGit.parseDiffLines(
        await panelGit.diff(relativePath: 'a.txt', staged: true),
      );
      expect(
        stagedDiff.any(
          (line) =>
              line.kind == WorkspaceDiffLineKind.added && line.text == '+two',
        ),
        isTrue,
      );

      await panelGit.unstage('a.txt');
      staged = await panelGit.status();
      expect(staged.stagedEntries, isEmpty);

      // 目录外文件仍在仓库状态里,但对面板不可见。
      final repoStatus = await Process.run(
        gitBinary,
        ['status', '--porcelain'],
        workingDirectory: repo.path,
        environment: env,
      );
      expect(repoStatus.stdout as String, contains('top.txt'));
    });

    test('非仓库目录报 false', () async {
      final plainDir = await createTempWorkspace('omni_ws_norepo_');
      try {
        final plainFs = await WorkspaceFs.load(plainDir.path);
        final plainGit = WorkspaceGit(
          cwd: plainDir.path,
          fs: plainFs,
          binary: gitBinary,
          environment: env,
        );
        expect(await plainGit.isInsideWorkTree(), isFalse);
      } finally {
        await cleanupTemp(plainDir);
      }
    });
  });
}
