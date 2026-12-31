part of 'workspace_git.dart';

class WorkspaceBranch {
  const WorkspaceBranch({
    required this.ref,
    required this.current,
    required this.subject,
    required this.commit,
    this.upstream = '',
    this.remoteName = '',
  });
  final String ref;
  final String commit;
  final String subject;
  final bool current;
  final String upstream;
  final String remoteName;
  bool get remote => ref.startsWith('refs/remotes/');
  String get name =>
      ref.substring(remote ? 'refs/remotes/'.length : 'refs/heads/'.length);
}

class WorkspaceRevision {
  const WorkspaceRevision(
    this.id,
    this.label,
    this.subject,
    this.author,
    this.when,
  );
  final String id;
  final String label;
  final String subject;
  final String author;
  final String when;
}

enum WorkspaceCommitRefKind { head, localBranch, remoteBranch, tag }

class WorkspaceCommitRef {
  const WorkspaceCommitRef({
    required this.kind,
    required this.name,
    this.isCurrent = false,
  });

  final WorkspaceCommitRefKind kind;
  final String name;
  final bool isCurrent;
}

class WorkspaceGraphCommit {
  const WorkspaceGraphCommit({
    required this.id,
    required this.shortId,
    required this.parents,
    required this.refs,
    required this.subject,
    required this.author,
    this.committedAt,
  });

  final String id;
  final String shortId;
  final List<String> parents;
  final List<WorkspaceCommitRef> refs;
  final String subject;
  final String author;
  final DateTime? committedAt;

  bool get isMerge => parents.length > 1;
  bool get isHead =>
      refs.any((r) => r.isCurrent || r.kind == WorkspaceCommitRefKind.head);

  String get shortDate {
    final dt = committedAt;
    if (dt == null) return '';
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  WorkspaceRevision toRevision() =>
      WorkspaceRevision(id, shortId, subject, author, shortDate);

  static List<WorkspaceCommitRef> parseDecorations(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const <WorkspaceCommitRef>[];
    final result = <WorkspaceCommitRef>[];
    for (final part in trimmed.split(',')) {
      final token = part.trim();
      if (token.isEmpty) continue;
      if (token.startsWith('HEAD -> ')) {
        final target = token.substring('HEAD -> '.length).trim();
        final name = target.startsWith('refs/heads/')
            ? target.substring('refs/heads/'.length)
            : target;
        if (name.isNotEmpty) {
          result.add(
            WorkspaceCommitRef(
              kind: WorkspaceCommitRefKind.localBranch,
              name: name,
              isCurrent: true,
            ),
          );
        }
        continue;
      }
      if (token == 'HEAD') {
        result.add(
          const WorkspaceCommitRef(
            kind: WorkspaceCommitRefKind.head,
            name: 'HEAD',
            isCurrent: true,
          ),
        );
        continue;
      }
      if (token.startsWith('tag: ')) {
        final target = token.substring('tag: '.length).trim();
        final name = target.startsWith('refs/tags/')
            ? target.substring('refs/tags/'.length)
            : target;
        if (name.isNotEmpty) {
          result.add(
            WorkspaceCommitRef(kind: WorkspaceCommitRefKind.tag, name: name),
          );
        }
        continue;
      }
      if (token.startsWith('refs/heads/')) {
        result.add(
          WorkspaceCommitRef(
            kind: WorkspaceCommitRefKind.localBranch,
            name: token.substring('refs/heads/'.length),
          ),
        );
        continue;
      }
      if (token.startsWith('refs/remotes/')) {
        final remoteRef = token.substring('refs/remotes/'.length);
        if (remoteRef.endsWith('/HEAD')) continue;
        result.add(
          WorkspaceCommitRef(
            kind: WorkspaceCommitRefKind.remoteBranch,
            name: remoteRef,
          ),
        );
        continue;
      }
      if (token.startsWith('refs/tags/')) {
        result.add(
          WorkspaceCommitRef(
            kind: WorkspaceCommitRefKind.tag,
            name: token.substring('refs/tags/'.length),
          ),
        );
        continue;
      }
      if (token.endsWith('/HEAD')) continue;
      result.add(
        WorkspaceCommitRef(kind: WorkspaceCommitRefKind.localBranch, name: token),
      );
    }
    return List<WorkspaceCommitRef>.unmodifiable(result);
  }

  static List<WorkspaceGraphCommit> parseLog(String raw) {
    final commits = <WorkspaceGraphCommit>[];
    for (final record in raw.split('\x00')) {
      final cleaned = record.trim();
      if (cleaned.isEmpty) continue;
      final fields = cleaned.split('\x1f');
      if (fields.length < 7) continue;
      final id = fields[0].trim();
      if (id.isEmpty) continue;
      final shortId = fields[1].trim();
      final parents = fields[2]
          .trim()
          .split(RegExp(r'\s+'))
          .where((p) => p.isNotEmpty)
          .toList(growable: false);
      final refs = parseDecorations(fields[3]);
      final subject = fields[4];
      final author = fields[5];
      final seconds = int.tryParse(fields[6].trim());
      commits.add(
        WorkspaceGraphCommit(
          id: id,
          shortId: shortId.isEmpty ? id.substring(0, id.length.clamp(0, 8)) : shortId,
          parents: List<String>.unmodifiable(parents),
          refs: refs,
          subject: subject,
          author: author,
          committedAt: seconds == null
              ? null
              : DateTime.fromMillisecondsSinceEpoch(seconds * 1000),
        ),
      );
    }
    return List<WorkspaceGraphCommit>.unmodifiable(commits);
  }
}

class WorkspaceWorktree {
  const WorkspaceWorktree({
    required this.path,
    required this.commit,
    this.branch,
    this.primary = false,
    this.current = false,
    this.locked = false,
    this.bare = false,
    this.prunable = false,
  });
  final String path;
  final String commit;
  final String? branch;
  final bool primary;
  final bool current;
  final bool locked;
  final bool bare;
  final bool prunable;
  bool get removable => !primary && !current && !locked && !bare && !prunable;
}

extension WorkspaceRepository on WorkspaceGit {
  Future<String> _text(List<String> args) async =>
      (await _run(args)).stdout as String;
  Future<String> get root async =>
      (await _text(const ['rev-parse', '--show-toplevel']))
          .replaceFirst(RegExp(r'\n$'), '');
  Future<void> _atRoot() async {
    if (await _showPrefix() != null) {
      throw const WorkspaceGitException('此操作会影响整个仓库，请在仓库根目录打开项目');
    }
  }

  Future<void> initRepository({String branch = 'main'}) async {
    await _branchName(branch);
    if (await isInsideWorkTree()) {
      throw const WorkspaceGitException('该目录已经位于仓库内');
    }
    await _run(['init', '--initial-branch=$branch']);
  }

  String _address(String value) {
    final uri = Uri.tryParse(value);
    if (value.contains(RegExp(r'[\x00-\x1f]')) ||
        !(value.startsWith('/') ||
            (uri != null &&
                const {
                  'https',
                  'http',
                  'ssh',
                  'git',
                  'file',
                }.contains(uri.scheme) &&
                (uri.host.isNotEmpty || uri.scheme == 'file') &&
                (uri.userInfo.isEmpty ||
                    (uri.scheme == 'ssh' && !uri.userInfo.contains(':')))) ||
            RegExp(r'^[\w.-]+@[\w.-]+:[^:]+$').hasMatch(value))) {
      throw const WorkspaceGitException('请使用不含密码或令牌的远端地址，或本地绝对路径');
    }
    return value;
  }

  Future<void> cloneIntoEmptyDirectory(String source) async {
    if (await isInsideWorkTree() || !await Directory(cwd).list().isEmpty) {
      throw const WorkspaceGitException('请选择一个空目录');
    }
    await _run(['clone', '--', _address(source), '.']);
  }

  Future<List<String>> remotes() async =>
      (await _text(['remote']))
          .split('\n')
          .where((row) => row.isNotEmpty)
          .toList();

  Future<void> addRemote(String name, String url) async {
    if (!RegExp(r'^[\w][\w.-]*$').hasMatch(name)) {
      throw const WorkspaceGitException('远端名称无效');
    }
    await _run(['remote', 'add', name, _address(url)]);
  }

  Future<String> _remote(String name) async {
    if (name.isEmpty ||
        name.startsWith('-') ||
        !(await remotes()).contains(name)) {
      throw const WorkspaceGitException('远端已变更，请刷新');
    }
    return name;
  }

  Future<void> fetch(String remote) async {
    await _run(['fetch', '--prune', '--', await _remote(remote)]);
  }

  Future<void> pull(String branch) async {
    await _atRoot();
    await _expectCurrent(branch);
    await _run(['pull', '--no-rebase', '--ff-only', '--no-autostash']);
  }

  Future<void> push(
    String remote,
    String branch, {
    bool setUpstream = false,
  }) async {
    await _expectCurrent(branch);
    await _run([
      'push',
      if (setUpstream) '--set-upstream',
      '--',
      await _remote(remote),
      'refs/heads/$branch:refs/heads/$branch',
    ]);
  }

  Future<void> _expectCurrent(String branch) async {
    await _branchName(branch);
    if ((await status()).branch != branch) {
      throw const WorkspaceGitException('当前分支已变化，请刷新后重试');
    }
  }

  Future<void> _branchName(String name) async {
    if (name.startsWith('-') ||
        name.isEmpty ||
        name.contains('@{') ||
        name == 'HEAD' ||
        name.contains('\x00')) {
      throw const WorkspaceGitException('分支名称无效');
    }
    await _run(['check-ref-format', '--branch', name]);
  }

  Future<String> _commitId(String ref) async {
    if (ref.isEmpty || ref.startsWith('-') || ref.contains('\x00')) {
      throw const WorkspaceGitException('请选择有效分支或提交');
    }
    return (await _text([
      'rev-parse',
      '--verify',
      '--end-of-options',
      '$ref^{commit}',
    ])).trim();
  }

  Future<List<WorkspaceBranch>> branches() async {
    final rows = await _text([
      'for-each-ref',
      '--sort=-committerdate',
      '--format=%(refname)%00%(HEAD)%00%(objectname)%00%(subject)%00%(upstream:short)%00%(upstream:remotename)%00%(symref)',
      'refs/heads/',
      'refs/remotes/',
    ]);
    return [
      for (final line in rows.split('\n'))
        if (line.split('\x00') case [
          final ref,
          final head,
          final sha,
          final subject,
          final upstream,
          final remote,
          '',
        ])
          WorkspaceBranch(
            ref: ref,
            current: head == '*',
            commit: sha,
            subject: subject,
            upstream: upstream,
            remoteName: remote,
          ),
    ];
  }

  Future<void> createBranch(String name, {String base = 'HEAD'}) async {
    await _atRoot();
    await _branchName(name);
    await _run(['switch', '-c', name, await _commitId(base)]);
  }

  Future<void> switchBranch(WorkspaceBranch branch, {String? local}) async {
    await _atRoot();
    if (!(await branches()).any((b) => b.ref == branch.ref)) {
      throw const WorkspaceGitException('该分支已变化');
    }
    await _branchName(branch.name);
    if (branch.remote) {
      final name = local ?? branch.name.split('/').skip(1).join('/');
      await _branchName(name);
      await _run(['switch', '--track', '-c', name, branch.ref]);
    } else {
      await _run(['switch', '--no-guess', branch.name]);
    }
  }

  Future<void> fastForward(String current, WorkspaceBranch source) async {
    await _atRoot();
    await _expectCurrent(current);
    if (await _commitId(source.ref) != source.commit) {
      throw const WorkspaceGitException('目标分支已发生变化，请刷新选项');
    }
    await _run(['merge', '--ff-only', '--no-autostash', source.commit]);
  }

  Future<void> deleteBranch(WorkspaceBranch branch) async {
    await _atRoot();
    if (branch.remote) {
      throw const WorkspaceGitException('仅支持安全删除本地分支');
    }
    if (branch.current) {
      throw const WorkspaceGitException('不能删除当前检出的分支');
    }
    await _branchName(branch.name);
    if (await _commitId(branch.ref) != branch.commit) {
      throw const WorkspaceGitException('分支状态已变化，请刷新后重试');
    }
    await _run(['branch', '-d', '--', branch.name]);
  }

  Future<List<WorkspaceGraphCommit>> commitGraph({
    bool allBranches = true,
    int limit = 60,
    int offset = 0,
  }) async {
    final data = await _text([
      'log',
      '-z',
      if (allBranches) '--all',
      '--topo-order',
      '--decorate=full',
      '--max-count=$limit',
      '--skip=$offset',
      '--format=%H%x1f%h%x1f%P%x1f%D%x1f%s%x1f%an%x1f%at',
    ]);
    return WorkspaceGraphCommit.parseLog(data);
  }

  Future<List<WorkspaceRevision>> revisions({
    bool stash = false,
    int limit = 80,
    int offset = 0,
  }) async {
    final data = await _text([
      if (stash) ...['stash', 'list'] else 'log',
      '--max-count=$limit',
      '--skip=$offset',
      if (!stash) '--date=short',
      '--format=%H%x00${stash ? '%gd' : '%h'}%x00%s%x00%an%x00${stash ? '%as' : '%ad'}',
    ]);
    return [
      for (final line in data.split('\n'))
        if (line.split('\x00') case [
          final id,
          final label,
          final subject,
          final author,
          final date,
        ])
          WorkspaceRevision(id, label, subject, author, date),
    ];
  }

  Future<String> showRevision(String id, {bool stash = false}) async {
    final ref = await _commitId(id);
    return _text([
      'show',
      '--format=medium',
      '--no-color',
      '--no-ext-diff',
      '--no-textconv',
      if (stash) '--diff-merges=first-parent',
      ref,
      '--',
      '.',
    ]);
  }

  Future<void> saveStash(String message) async {
    await _atRoot();
    await _run([
      'stash',
      'push',
      '--include-untracked',
      if (message.isNotEmpty) ...['-m', message],
    ]);
  }

  Future<void> applyStash(WorkspaceRevision stash) async {
    await _atRoot();
    if (await _commitId(stash.label) != stash.id) {
      throw const WorkspaceGitException('储藏列表已变化，请刷新');
    }
    await _run(['stash', 'apply', stash.id]);
  }

  Future<void> dropStash(WorkspaceRevision stash) async {
    await _atRoot();
    if (await _commitId(stash.label) != stash.id) {
      throw const WorkspaceGitException('储藏列表已变化，请刷新');
    }
    await _run(['stash', 'drop', stash.label]);
  }

  Future<void> discardUntracked(String relativePath) async {
    final path = _file(relativePath);
    final current = await status();
    final entry = current.entries.where((e) => e.path == path).firstOrNull;
    if (entry == null || !entry.isUntracked || entry.hasStagedChange) {
      throw const WorkspaceGitException('文件状态已变化，请刷新后重试');
    }
    final abs = fs.absoluteOf(path);
    final parentCanonical = await WorkspaceFs.canonicalize(
      WorkspacePath.dirname(abs),
    );
    if (!WorkspacePath.isWithinOrEqual(fs.root, parentCanonical)) {
      throw const WorkspaceGitException('路径越出当前工作目录');
    }
    final type = await FileSystemEntity.type(abs, followLinks: false);
    if (type == FileSystemEntityType.file) {
      await File(abs).delete();
    } else if (type == FileSystemEntityType.link) {
      await Link(abs).delete();
    } else {
      throw const WorkspaceGitException('无法删除该未跟踪条目');
    }
  }

  Future<void> restoreUnstaged(String path, String preview) async {
    if (preview.isEmpty ||
        preview != await diff(relativePath: path, staged: false)) {
      throw const WorkspaceGitException('文件内容已变化，请重新检查差异');
    }
    await _run([
      '--literal-pathspecs',
      'restore',
      '--worktree',
      '--',
      _file(path),
    ]);
  }

  /// Apply only a hunk of the exact diff the user reviewed. The header,
  /// path and body come from Git itself, never from an edited patch.
  Future<void> stageHunk({
    required String path,
    required bool staged,
    required String preview,
    required int line,
  }) async {
    final current = await diff(relativePath: path, staged: staged);
    if (current != preview) throw const WorkspaceGitException('差异已变化，请刷新后重新选择');
    final lines = current.split('\n');
    bool header(String s) => s.startsWith('@@ ');
    final first = lines.indexWhere(header);
    if (first < 1 ||
        line < first ||
        line >= lines.length ||
        !header(lines[line]) ||
        lines.any(
          (s) =>
              s.startsWith('new file ') ||
              s.startsWith('deleted file ') ||
              s.startsWith('old mode ') ||
              s.startsWith('rename from '),
        ) ||
        lines.where((s) => s.startsWith('diff --git ')).length != 1) {
      throw const WorkspaceGitException('该项需要按整个文件暂存或取消暂存');
    }
    final body = [
      ...lines.take(first),
      lines[line],
      ...lines.skip(line + 1).takeWhile((s) => !header(s)),
    ];
    final patch = body.join('\n');
    await _run([
      'apply',
      '--cached',
      '--whitespace=nowarn',
      if (staged) '--reverse',
      '-',
    ], input: patch.endsWith('\n') ? patch : '$patch\n');
  }

  Future<List<WorkspaceWorktree>> worktrees() async {
    final here = await root;
    final raw = await _text(['worktree', 'list', '--porcelain', '-z']);
    final trees = <WorkspaceWorktree>[];
    for (final entry in raw.split('\x00\x00')) {
      if (!entry.startsWith('worktree ')) continue;
      final fields = <String, String>{};
      for (final line in entry.split('\x00')) {
        final i = line.indexOf(' ');
        fields[i < 0 ? line : line.substring(0, i)] = i < 0
            ? ''
            : line.substring(i + 1);
      }
      final path = fields['worktree']!;
      trees.add(
        WorkspaceWorktree(
          path: path,
          branch: fields['branch']?.replaceFirst('refs/heads/', ''),
          commit: fields['HEAD'] ?? '',
          primary: trees.isEmpty,
          current: here == path,
          bare: fields.containsKey('bare'),
          locked: fields.containsKey('locked'),
          prunable: fields.containsKey('prunable'),
        ),
      );
    }
    return trees;
  }

  Future<WorkspaceWorktree> addWorktree(
    String branch, {
    String base = 'HEAD',
  }) async {
    await _branchName(branch);
    final trees = await worktrees();
    final parent = '${trees.first.path}-worktrees';
    final type = await FileSystemEntity.type(parent, followLinks: false);
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.notFound) {
      throw const WorkspaceGitException('工作树父目录不可用');
    }
    final name = branch.replaceAll('/', '-');
    final path = WorkspacePath.join(parent, name);
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const WorkspaceGitException('工作树目录已存在，请使用其他名称');
    }
    final sha = await _commitId(base);
    await _run(['worktree', 'add', '-b', branch, '--', path, sha]);
    return (await worktrees()).firstWhere((tree) => tree.path == path);
  }

  Future<void> removeWorktree(WorkspaceWorktree reviewed) async {
    final tree = (await worktrees())
        .where((t) => t.path == reviewed.path)
        .firstOrNull;
    if (tree == null ||
        !tree.removable ||
        tree.commit != reviewed.commit ||
        tree.branch != reviewed.branch) {
      throw const WorkspaceGitException('此工作树正在使用、已锁定或状态发生变化');
    }
    // git worktree remove also deletes ignored files. Require the user
    // to move those first, alongside tracked and untracked changes.
    if ((await _text([
      '-C',
      tree.path,
      'status',
      '--porcelain=v1',
      '-z',
      '--ignored',
      '--untracked-files=all',
    ])).isNotEmpty) {
      throw const WorkspaceGitException('工作树中仍有改动、未跟踪或忽略的文件，请先处理');
    }
    await _run(['worktree', 'remove', '--', tree.path]);
  }
}
