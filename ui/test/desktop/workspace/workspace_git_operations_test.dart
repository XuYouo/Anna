import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';
import 'package:ui/desktop/workspace/workspace_git.dart';
import 'package:ui/desktop/workspace/workspace_git_graph.dart';

import 'temp_workspace.dart';

void main() {
  late WorkspaceGit git;
  late Directory sandbox;
  late Directory project;
  late Map<String, String> environment;
  final failure = throwsA(isA<WorkspaceGitException>());
  Future<WorkspaceGit> open(Directory dir) async => WorkspaceGit(
    cwd: dir.path,
    fs: await WorkspaceFs.load(dir.path),
    environment: environment,
  );
  Future<void> seed(
    WorkspaceGit target,
    String text, {
    String path = 'note.txt',
  }) async {
    await File('${target.cwd}/$path').writeAsString(text);
    await target.stage(path);
    await target.commit('记录 $text');
  }

  setUp(() async {
    final temp = await createTempWorkspace('omni git ');
    sandbox = Directory(await temp.resolveSymbolicLinks());
    project = await Directory('${sandbox.path}/一个 项目').create();
    environment = {
      ...isolatedGitEnv('/dev/null'),
      'GIT_AUTHOR_NAME': 'Omni',
      'GIT_AUTHOR_EMAIL': 'test@example.org',
      'GIT_COMMITTER_NAME': 'Omni',
      'GIT_COMMITTER_EMAIL': 'test@example.org',
      'GIT_ALLOW_PROTOCOL': 'file',
    };
    git = await open(project);
    await git.initRepository();
  });
  tearDown(() => cleanupTemp(sandbox));

  test('按轮对比只撤销本轮，保留已有脏文件、暂存区与后续改动', () async {
    await seed(git, 'one\n');
    final note = File('${project.path}/note.txt');
    await note.writeAsString('staged\n');
    await git.stage('note.txt');
    await note.writeAsString('staged\nmine\n');
    final start = (await WorkspaceTurnBaseline.begin(project.path))!;
    await note.writeAsString('staged\nmine\n新增\n');
    final created = File('${project.path}/新 文件.txt');
    await created.writeAsString('new\n');
    final changes = (await start.finish())!;
    expect(changes.files.keys, unorderedEquals(['note.txt', '新 文件.txt']));
    expect(changes.canRestore, isTrue);
    final view = await git.compareTurn(
      WorkspaceTurnChanges.fromJson(changes.toJson()),
    );
    final patch = await git.readComparison(view, 'note.txt');
    expect(patch, contains('+新增'));
    expect(patch, isNot(contains('+mine')));
    expect(view.files.firstWhere((f) => f.path == 'note.txt').added, 1);
    await git.restoreTurnFile(changes, 'note.txt');
    expect(await note.readAsString(), 'staged\nmine\n');
    expect(
      await git.diff(relativePath: 'note.txt', staged: true),
      contains('+staged'),
    );
    await git.restoreTurnFile(changes, 'note.txt', redo: true);
    expect(await note.readAsString(), 'staged\nmine\n新增\n');
    await git.restoreTurnFile(changes, '新 文件.txt');
    expect(await created.exists(), isFalse);
    await git.restoreTurnFile(changes, '新 文件.txt', redo: true);
    expect(await created.readAsString(), 'new\n');
    await note.writeAsString('another editor');
    await expectLater(git.restoreTurnFile(changes, 'note.txt'), failure);
    expect(await note.readAsString(), 'another editor');
    await git.stage('note.txt');
    await expectLater(git.restoreTurnFile(changes, '新 文件.txt'), failure);
    expect(await created.exists(), isTrue);
  });

  test('按轮记录限制在子目录，识别删除，过滤链接、凭据、二进制和大文件', () async {
    final sub = await Directory('${project.path}/子目录').create();
    await seed(git, 'normal\n', path: '子目录/改动.md');
    await seed(git, 'remove\n', path: '子目录/删除.md');
    final scoped = await open(sub);
    final start = (await WorkspaceTurnBaseline.begin(sub.path))!;
    final out = File('${project.path}/outside');
    await out.writeAsString('outside');
    await Link('${sub.path}/link').create(out.path);
    await File('${sub.path}/改动.md').writeAsString('text');
    await File('${sub.path}/删除.md').delete();
    for (final file in [
      '.env',
      'key.pem',
      'creds/credentials.json',
      'secret.txt',
      'node_modules/file',
    ]) {
      await (await File('${sub.path}/$file').create(recursive: true))
          .writeAsString('omit');
    }
    await File('${sub.path}/bin').writeAsBytes([0, 255]);
    await File('${sub.path}/huge').writeAsString('x' * 300000);
    final changes = (await start.finish())!;
    expect(changes.files.keys, unorderedEquals(['改动.md', '删除.md']));
    expect(changes.files['改动.md']?.before, 'normal\n');
    final view = await scoped.compareTurn(changes);
    expect(await scoped.readComparison(view, '删除.md'), contains('-remove'));
    await scoped.restoreTurnFile(changes, '删除.md');
    expect(await File('${sub.path}/删除.md').readAsString(), 'remove\n');
    await expectLater(git.restoreTurnFile(changes, '改动.md'), failure);
    await File('${sub.path}/改动.md').delete();
    await Link('${sub.path}/改动.md').create(out.path);
    await expectLater(scoped.restoreTurnFile(changes, '改动.md'), failure);
    expect(await out.readAsString(), 'outside');
  });

  test('同一分支内已提交改动可按轮审阅，禁止自动改写提交历史', () async {
    await seed(git, 'first\n');
    final start = (await WorkspaceTurnBaseline.begin(project.path))!;
    await seed(git, 'second\n');
    final changes = (await start.finish())!;
    expect(changes.files['note.txt'], (before: 'first\n', after: 'second\n'));
    expect(changes.canRestore, isFalse);
    await expectLater(git.restoreTurnFile(changes, 'note.txt'), failure);
    expect((await git.revisions()).length, 2);
    expect((await git.status()).entries, isEmpty);
  });

  test('未首次提交可撤销暂存，路径按字面值解析', () async {
    await File('${project.path}/f*').writeAsString('A');
    await File('${project.path}/foo').writeAsString('B');
    await git.stage('f*');
    expect((await git.status()).stagedEntries.single.path, 'f*');
    await git.unstage('f*');
    expect((await git.status()).stagedEntries, isEmpty);
    await git.stageAll();
    await git.unstageAll();
    expect((await git.status()).unstagedEntries, hasLength(2));
    await expectLater(git.stage('../outside'), failure);
    await expectLater(git.stage('/etc'), failure);
    await expectLater(git.diff(relativePath: '../bad', staged: false), failure);
  });

  test('分支基于共同祖先对比，目标固定在选择时的提交，路径与换行不混淆', () async {
    await seed(git, '原文\n');
    final root = (await git.revisions()).single;
    final first = await git.compareCommit(root);
    expect(first.files.single.path, 'note.txt');
    expect(first.files.single.added, 1);
    final main = (await git.branches()).single;
    await git.createBranch('work');
    const file = '我的\t文件\n[1].md';
    await seed(git, '增加一行\n', path: file);
    await seed(git, '版本 2\n');
    final snapshot = await git.compareTo(main);
    expect(
      snapshot.files.map((f) => f.path),
      unorderedEquals([file, 'note.txt']),
    );
    expect((await git.readComparison(snapshot, file)), contains('+增加一行'));
    final revision = await git.compareCommit((await git.revisions()).first);
    expect(revision.files.single.removed, 1);
    expect(await git.readComparison(revision, 'note.txt'), contains('-原文'));
    await seed(git, '版本 3');
    expect(await git.readComparison(snapshot, 'note.txt'), contains('+版本 2'));
    expect(
      await git.readComparison(snapshot, 'note.txt'),
      isNot(contains('+版本 3')),
    );
    expect(() => git.readComparison(snapshot, '../private'), failure);
    await git.switchBranch(main);
    await seed(git, '另一支');
    await expectLater(git.compareTo(main), failure);
  });

  test('行评论按新旧行号标注位置，保护仅删除的行和跨块选择', () {
    final rows = WorkspaceReviewLine.number(
      WorkspaceGit.parseDiffLines(
        'diff --git a/test b/test\n--- a/test\n+++ b/test\n@@ -10,3 +22,4 @@\n 原文\n-旧行\n+新行\n+新增\n 结尾\n@@ -100 +112 @@\n-a\n+b\n',
      ),
    );
    expect(rows[5].before, 11);
    expect(rows[5].after, isNull);
    expect(rows[6].after, 23);
    expect(rows[7].after, 24);
    expect(rows.last.after, 112);
    String comment(int start, int end) => WorkspaceReviewLine.comment(
      path: 'test',
      source: 'HEAD',
      instruction: '请调整',
      lines: rows,
      start: start,
      end: end,
    );
    expect(comment(5, 5), contains('test:11（HEAD，删除前）'));
    expect(comment(5, 7), contains('test:23-24'));
    expect(comment(5, 7), contains('> -旧行\n> +新行\n> +新增'));
    expect(() => comment(7, 11), failure);
    expect(() => comment(0, 1), failure);
  });

  test('单块暂存与反向暂存不改工作区，过时差异不可恢复', () async {
    final content = List.generate(40, (i) => 'line $i').join('\n');
    await seed(git, content);
    final file = File('${project.path}/note.txt');
    final changed = content
        .replaceFirst('line 0', 'start')
        .replaceFirst('line 39', 'end');
    await file.writeAsString(changed);
    Future<String> diff(bool staged) =>
        git.diff(relativePath: 'note.txt', staged: staged);
    final initial = await diff(false);
    int first(String diff) =>
        diff.split('\n').indexWhere((line) => line.startsWith('@@ '));
    await git.stageHunk(
      path: 'note.txt',
      staged: false,
      preview: initial,
      line: first(initial),
    );
    final staged = await diff(true);
    expect(staged, contains('+start'));
    expect(staged, isNot(contains('+end')));
    expect(await diff(false), contains('+end'));
    await expectLater(git.restoreUnstaged('note.txt', initial), failure);
    await git.stageHunk(
      path: 'note.txt',
      staged: true,
      preview: staged,
      line: first(staged),
    );
    expect(await diff(true), isEmpty);
    expect(await file.readAsString(), changed);
    await git.restoreUnstaged('note.txt', initial);
    expect(await file.readAsString(), content);
  });

  test('分支、快进合并、带未跟踪文件的储藏、提交记录', () async {
    await seed(git, '初始');
    await git.createBranch('feature/一');
    await seed(git, '变更');
    final main = (await git.branches()).singleWhere((b) => b.name == 'main');
    final branch = (await git.branches()).singleWhere((b) => b.current);
    expect(branch.name, 'feature/一');
    await git.switchBranch(main);
    expect((await git.status()).branch, 'main');
    await git.fastForward('main', branch);
    final revisions = await git.revisions();
    expect(revisions, hasLength(2));
    expect(await git.showRevision(revisions.first.id), contains('+变更'));
    final notes = File('${project.path}/notes');
    await notes.writeAsString('暂时');
    await git.saveStash('正在进行');
    expect(await notes.exists(), isFalse);
    final saved = (await git.revisions(stash: true)).single;
    await git.applyStash(saved);
    expect(await notes.readAsString(), '暂时');
    expect((await git.revisions(stash: true)).single.id, saved.id);
    await expectLater(git.createBranch('--help'), failure);
    await expectLater(git.createBranch('a', base: '--help'), failure);
    await expectLater(git.createBranch('a/../b'), failure);
  });

  test('工作树隔离、只允许移除干净的附加树且保留分支', () async {
    await seed(git, 'seed');
    await seed(git, '*.cache\n', path: '.gitignore');
    await File('${project.path}/note.txt').writeAsString('dirty');
    final tree = await git.addWorktree('feature/task');
    expect(tree.branch, 'feature/task');
    expect(await File('${tree.path}/note.txt').readAsString(), 'seed');
    final trees = await git.worktrees();
    expect(trees.first.primary, isTrue);
    expect(trees.first.current, isTrue);
    expect(trees.last.removable, isTrue);
    await expectLater(git.removeWorktree(trees.first), failure);
    await expectLater(git.addWorktree('feature/task'), failure);
    final nested = await open(Directory(tree.path));
    await expectLater(nested.removeWorktree(tree), failure);
    final ignored = await File('${tree.path}/tmp.cache')
        .writeAsString('keep me');
    await expectLater(git.removeWorktree(tree), failure);
    await ignored.delete();
    await seed(nested, 'step');
    await expectLater(git.removeWorktree(tree), failure);
    final changed = (await git.worktrees()).last;
    await git.removeWorktree(changed);
    expect(await Directory(tree.path).exists(), isFalse);
    expect((await git.branches()).map((b) => b.name), contains('feature/task'));
    expect(await File('${project.path}/note.txt').readAsString(), 'dirty');
  });

  test('与临时本地裸仓库交互，跟踪、推、拉、克隆，拒绝过时的操作', () async {
    final remote = '${sandbox.path}/remote.git';
    final result = await Process.run('git', [
      'init',
      '--bare',
      '--initial-branch=main',
      remote,
    ], environment: environment);
    expect(result.exitCode, 0);
    await seed(git, 'base');
    await expectLater(git.addRemote('bad', 'ext::evil'), failure);
    await expectLater(
      git.addRemote('bad', 'https://name:token@example.com/app.git'),
      failure,
    );
    await git.addRemote('origin', remote);
    await git.push('origin', 'main', setUpstream: true);
    expect((await git.status()).upstream, 'origin/main');
    final second = await open(await Directory('${sandbox.path}/copy').create());
    await second.cloneIntoEmptyDirectory(remote);
    await expectLater(second.cloneIntoEmptyDirectory(remote), failure);
    await seed(git, 'upstream');
    await git.push('origin', 'main');
    await second.fetch('origin');
    expect((await second.status()).behind, 1);
    await second.pull('main');
    expect((await second.status()).behind, 0);
    await git.createBranch('feat/remote');
    await git.push('origin', 'feat/remote', setUpstream: true);
    await second.fetch('origin');
    final branch = (await second.branches()).singleWhere(
      (b) => b.name == 'origin/feat/remote',
    );
    await second.switchBranch(branch);
    expect((await second.status()).upstream, 'origin/feat/remote');
    await expectLater(git.push('origin', 'main'), failure);
  });

  test('提交树解析、分支合并拓扑布局与分支/储藏/未跟踪清理', () async {
    final parsedRefs = WorkspaceGraphCommit.parseDecorations(
      'HEAD -> refs/heads/main, refs/remotes/origin/main, refs/remotes/origin/HEAD, tag: refs/tags/v1.0.0, refs/heads/feat/ui',
    );
    expect(
      parsedRefs.map((r) => (r.kind, r.name, r.isCurrent)).toList(),
      [
        (WorkspaceCommitRefKind.localBranch, 'main', true),
        (WorkspaceCommitRefKind.remoteBranch, 'origin/main', false),
        (WorkspaceCommitRefKind.tag, 'v1.0.0', false),
        (WorkspaceCommitRefKind.localBranch, 'feat/ui', false),
      ],
    );

    await seed(git, 'base\n', path: 'base.txt');
    await git.createBranch('feature/tree');
    await seed(git, 'feat work\n', path: 'feat.txt');
    final mainBranch = (await git.branches()).singleWhere(
      (b) => b.name == 'main',
    );
    await git.switchBranch(mainBranch);
    await seed(git, 'main work\n', path: 'main.txt');

    // Create a true merge commit so the graph has a 2-parent merge and 2 lanes.
    final mergeResult = await Process.run(
      (await resolveGitBinary())!,
      ['merge', '--no-ff', 'feature/tree', '-m', 'Merge feature/tree'],
      workingDirectory: project.path,
      environment: environment,
    );
    expect(mergeResult.exitCode, 0, reason: mergeResult.stderr.toString());

    final allCommits = await git.commitGraph(allBranches: true);
    expect(allCommits.length, 4);
    expect(allCommits.first.subject, 'Merge feature/tree');
    expect(allCommits.first.isMerge, isTrue);
    expect(allCommits.first.isHead, isTrue);
    expect(allCommits.first.parents, hasLength(2));

    final layout = WorkspaceCommitGraphLayout.compute(allCommits);
    expect(layout.rows, hasLength(4));
    expect(layout.maxLanes, greaterThanOrEqualTo(2));
    // Primary trunk (merge commit & base commit) stays cleanly on lane 0.
    expect(layout.rows.first.lane, 0);
    expect(layout.rows.last.lane, 0);
    // Merge row draws a curved segment into a secondary lane.
    expect(
      layout.rows.first.segments.any(
        (s) => !s.isTopHalf && s.fromLane == 0 && s.toLane != 0,
      ),
      isTrue,
    );

    // Safe delete of merged branch succeeds; deleting current fails.
    final featBranch = (await git.branches()).singleWhere(
      (b) => b.name == 'feature/tree',
    );
    await git.deleteBranch(featBranch);
    expect(
      (await git.branches()).any((b) => b.name == 'feature/tree'),
      isFalse,
    );
    final currentMain = (await git.branches()).singleWhere((b) => b.current);
    await expectLater(git.deleteBranch(currentMain), failure);

    // Discard untracked file safely removes file inside workspace.
    final tempUntracked = File('${project.path}/scratch.txt');
    await tempUntracked.writeAsString('temp');
    await git.discardUntracked('scratch.txt');
    expect(await tempUntracked.exists(), isFalse);
    await expectLater(git.discardUntracked('../outside'), failure);

    // Save and drop stash.
    await File('${project.path}/base.txt').writeAsString('stashed\n');
    await git.saveStash('temp stash');
    final savedStash = (await git.revisions(stash: true)).single;
    await git.dropStash(savedStash);
    expect(await git.revisions(stash: true), isEmpty);
  });
}
