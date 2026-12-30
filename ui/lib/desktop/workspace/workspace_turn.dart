part of 'workspace_git.dart';

/// A bounded, local comparison of a project's working files. Git's real index,
/// refs, object store and stash are never used to store snapshots.
class WorkspaceTurnBaseline {
  WorkspaceTurnBaseline._(this.git, this._base, this._dirty, this._skipped);

  final WorkspaceGit git;
  final _TurnState _base;
  final Map<String, String?> _dirty;
  final Set<String> _skipped;

  static const int _maxFile = 256 * 1024,
      _maxBytes = 2 * 1024 * 1024,
      _maxFiles = 80;

  static bool _eligible(String path) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains(RegExp(r'[\x00-\x1f\\\uFFFD]'))) {
      return false;
    }
    final segments = path.toLowerCase().split('/');
    if (segments.any(
      (p) =>
          p.isEmpty ||
          p.startsWith('.') ||
          WorkspaceFs.defaultIgnoredNames.contains(p),
    )) {
      return false;
    }
    return !RegExp(
      r'(?:^|[/_.-])(?:credentials?|secrets?|private[-_]?key|id_rsa|id_ed25519|passwords?|tokens?)(?:$|[/_.-])|\.(?:p12|jks|keystore|pem|key|crt|der|pfx|cer|env)$',
    ).hasMatch(segments.join('/'));
  }

  /// This is optional evidence. A large checkout or unavailable Git must
  /// never prevent a prompt from reaching its selected session.
  static Future<WorkspaceTurnBaseline?> begin(String cwd) async {
    try {
      var probe = Directory(cwd);
      while (true) {
        if (FileSystemEntity.typeSync(
              '${probe.path}/.git',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound) {
          break;
        }
        if (probe.parent.path == probe.path) return null;
        probe = probe.parent;
      }
      final fs = await WorkspaceFs.load(cwd);
      final git = WorkspaceGit(
        cwd: fs.root,
        fs: fs,
        environment: const {
          'GIT_OPTIONAL_LOCKS': '0',
          'GIT_NO_LAZY_FETCH': '1',
        },
      );
      final base = await git._turnState();
      final dirty = <String, String?>{};
      final skip = <String>{};
      var bytes = 0;
      for (final path in base.paths) {
        if (!_eligible(path)) {
          skip.add(path);
          continue;
        }
        final file = await git._workingText(path);
        if (file == null) {
          skip.add(path);
          continue;
        }
        bytes += file.$1?.length ?? 0;
        if (bytes > _maxBytes) return null;
        dirty[path] = file.$1;
      }
      return WorkspaceTurnBaseline._(git, base, dirty, skip);
    } catch (_) {
      return null;
    }
  }

  Future<WorkspaceTurnChanges?> finish() async {
    final end = await git._turnState();
    if (end.prefix != _base.prefix || end.branch != _base.branch) return null;
    final paths = {...end.paths, ..._dirty.keys};
    if (end.head != _base.head) {
      // Only include commits on the same line of history. A checkout, pull
      // with merge or rebase cannot safely be attributed to this interval.
      await git._turnGit(['merge-base', '--is-ancestor', _base.head, end.head]);
      final merges = await git._turnGit([
        'rev-list',
        '--merges',
        '-1',
        '${_base.head}..${end.head}',
      ]);
      if (merges.isNotEmpty) return null;
      final committed = await git._turnGit([
        'diff',
        '--no-ext-diff',
        '--no-textconv',
        '--no-renames',
        '--relative',
        '--name-only',
        '-z',
        _base.head,
        end.head,
        '--',
        '.',
      ]);
      paths.addAll(committed.split('\x00').where((p) => p.isNotEmpty));
    }
    if (paths.length > _maxFiles * 2) return null;
    final files = <String, TurnFilePair>{};
    var bytes = 0;
    for (final path in paths) {
      if (!_eligible(path) || _skipped.contains(path)) continue;
      final current = await git._workingText(path);
      if (current == null) continue;
      final (String?,)? original = _dirty.containsKey(path)
          ? (_dirty[path],)
          : await git._trackedText(_base.head, path);
      if (original == null || original.$1 == current.$1) continue;
      final size = (original.$1?.length ?? 0) + (current.$1?.length ?? 0);
      if (bytes + size > _maxBytes || files.length >= _maxFiles) continue;
      bytes += size;
      files[path] = (before: original.$1, after: current.$1);
    }
    if (files.isEmpty) return null;
    return WorkspaceTurnChanges._(
      root: git.fs.root,
      branch: end.branch,
      head: end.head,
      index: end.index,
      files: files,
      canRestore: _base.head == end.head && _base.index == end.index,
    );
  }
}

typedef TurnFilePair = ({String? before, String? after});
typedef _TurnState = ({
  String head,
  String branch,
  String prefix,
  String index,
  Set<String> paths,
});

class WorkspaceTurnChanges {
  const WorkspaceTurnChanges._({
    required this.root,
    required this.branch,
    required this.head,
    required this.index,
    required this.files,
    required this.canRestore,
  });
  final String root, branch, head, index;
  final bool canRestore;
  final Map<String, TurnFilePair> files;

  Map<String, dynamic> toJson() => {
    'root': root,
    'branch': branch,
    'head': head,
    'index': index,
    'canRestore': canRestore,
    'files': {
      for (final item in files.entries)
        item.key: [item.value.before, item.value.after],
    },
  };

  factory WorkspaceTurnChanges.fromJson(Map<String, dynamic> data) {
    final raw = data['files'] as Map;
    final pairs = <String, TurnFilePair>{};
    if (raw.isEmpty || raw.length > WorkspaceTurnBaseline._maxFiles) {
      throw const FormatException('无效的文件列表');
    }
    for (final item in raw.entries) {
      final path = item.key as String;
      final pair = item.value as List;
      if (!WorkspaceTurnBaseline._eligible(path) ||
          pair.length != 2 ||
          pair.first == pair.last) {
        throw const FormatException('无效的文件改动');
      }
      pairs[path] = (
        before: pair.first as String?,
        after: pair.last as String?,
      );
    }
    return WorkspaceTurnChanges._(
      root: data['root'] as String,
      branch: data['branch'] as String,
      head: data['head'] as String,
      index: data['index'] as String,
      files: pairs,
      canRestore: data['canRestore'] == true,
    );
  }
}

extension WorkspaceTurnReviews on WorkspaceGit {
  Future<String> _turnGit(List<String> args) async =>
      (await _run(
            [
              '--literal-pathspecs',
              '-c',
              'core.fsmonitor=false',
              '-c',
              'core.untrackedCache=false',
              ...args,
            ],
            timeout: const Duration(seconds: 3),
            strictUtf8: true,
          )).stdout
          as String;

  Future<_TurnState> _turnState() async {
    final (commit, prefix, branch, status, index) = await (
      _turnGit(['rev-parse', '--verify', 'HEAD']),
      _turnGit(['rev-parse', '--show-prefix']),
      _turnGit(['rev-parse', '--abbrev-ref', 'HEAD']),
      _turnGit([
        'status',
        '--porcelain=v1',
        '-z',
        '--no-renames',
        '--untracked-files=all',
        '--',
        '.',
      ]),
      _turnGit([
        'diff',
        '--no-ext-diff',
        '--no-textconv',
        '--cached',
        '--no-renames',
        '--raw',
        '--no-abbrev',
        '-z',
        '--',
        '.',
      ]),
    ).wait;
    final dir = prefix.replaceFirst(RegExp(r'\n$'), '');
    final paths = <String>{};
    for (final line in status.split('\x00')) {
      if (line.isEmpty) continue;
      if (line.length < 4 ||
          line[2] != ' ' ||
          !line.substring(3).startsWith(dir)) {
        throw const WorkspaceGitException('无法确认改动范围');
      }
      final xy = line.substring(0, 2);
      if (xy.contains('U') || xy == 'AA' || xy == 'DD') {
        throw const WorkspaceGitException('请先处理合并冲突');
      }
      paths.add(line.substring(3 + dir.length));
      if (paths.length > WorkspaceTurnBaseline._maxFiles) {
        throw const WorkspaceGitException('本次改动较多，请在 Git 面板查看');
      }
    }
    return (
      head: commit.trim(),
      prefix: dir,
      branch: branch.trim(),
      index: sha256.convert(utf8.encode(index)).toString(),
      paths: paths,
    );
  }

  /// null denotes an unsupported path. (null,) denotes a genuinely missing file.
  Future<(String?,)?> _workingText(String path) async {
    final abs = fs.absoluteOf(_file(path));
    if (await WorkspaceFs.canonicalize(abs) != abs) return null;
    final result = await fs.readText(
      path,
      maxBytes: WorkspaceTurnBaseline._maxFile,
    );
    if (result.status == WorkspaceReadStatus.loaded) {
      final text = result.content!.text;
      if (utf8.encode(text).length == result.content!.size) return (text,);
    }
    if (result.status == WorkspaceReadStatus.missing &&
        await FileSystemEntity.type(abs, followLinks: false) ==
            FileSystemEntityType.notFound) {
      return (null,);
    }
    return null;
  }

  Future<(String?,)?> _trackedText(String commit, String path) async {
    final tree = await _turnGit([
      'ls-tree',
      '-l',
      '-z',
      commit,
      '--',
      _file(path),
    ]);
    if (tree.isEmpty) return (null,);
    final match = RegExp(r'^100(?:644|755) blob ([a-f0-9]+) +(\d+)\t')
        .firstMatch(tree);
    if (match == null ||
        int.parse(match[2]!) > WorkspaceTurnBaseline._maxFile) {
      return null;
    }
    try {
      final text = await _turnGit(['cat-file', 'blob', match[1]!]);
      if (text.contains('\x00') ||
          utf8.encode(text).length != int.parse(match[2]!)) {
        return null;
      }
      return (text,);
    } catch (_) {
      return null;
    }
  }

  Future<WorkspaceComparison> compareTurn(WorkspaceTurnChanges snapshot) async {
    final dir = await Directory.systemTemp.createTemp('omni-review-');
    final data = <String, String>{};
    final files = <WorkspaceChangedFile>[];
    try {
      final git = binary ?? await WorkspaceGit.resolveBinary();
      if (git == null) throw const WorkspaceGitException('未找到 git');
      for (final entry in snapshot.files.entries) {
        final path = entry.key;
        final pair = entry.value;
        final old = pair.before, newText = pair.after;
        if (old != null) await File('${dir.path}/before').writeAsString(old);
        if (newText != null) {
          await File('${dir.path}/after').writeAsString(newText);
        }
        final result = await Process.run(
          git,
          [
            'diff',
            '--no-index',
            '--no-ext-diff',
            '--no-textconv',
            '--no-color',
            '--no-renames',
            '--',
            old == null ? '/dev/null' : 'before',
            newText == null ? '/dev/null' : 'after',
          ],
          workingDirectory: dir.path,
          environment: {...?environment, 'LC_ALL': 'C'},
        );
        if (result.exitCode != 1 && result.exitCode != 0) {
          throw const WorkspaceGitException('无法读取本轮差异');
        }
        final body = (result.stdout as String);
        final hunk = body.indexOf('\n@@ ');
        data[path] = [
          'diff --git a/$path b/$path',
          old == null ? '--- /dev/null' : '--- a/$path',
          newText == null ? '+++ /dev/null' : '+++ b/$path',
          if (hunk != -1) body.substring(hunk + 1),
        ].join('\n');
        final lines = WorkspaceGit.parseDiffLines(data[path]!);
        files.add(
          WorkspaceChangedFile(
            path,
            lines.where((l) => l.kind == WorkspaceDiffLineKind.added).length,
            lines.where((l) => l.kind == WorkspaceDiffLineKind.removed).length,
          ),
        );
      }
      return WorkspaceComparison._(
        null,
        snapshot.head,
        '本轮改动',
        files,
        turnDiffs: data,
      );
    } finally {
      await dir.delete(recursive: true);
    }
  }

  /// Never reset the branch or the index. Check the exact working text again
  /// after confirmation. An independent edit or commit makes this view stale.
  Future<void> restoreTurnFile(
    WorkspaceTurnChanges snapshot,
    String path, {
    bool redo = false,
  }) async {
    final pair = snapshot.files[path];
    if (pair == null ||
        !snapshot.canRestore ||
        fs.root != snapshot.root ||
        !WorkspaceTurnBaseline._eligible(path)) {
      throw const WorkspaceGitException('此改动仅支持查看');
    }
    final current = await _turnState();
    if (current.head != snapshot.head ||
        current.branch != snapshot.branch ||
        current.index != snapshot.index) {
      throw const WorkspaceGitException('分支、提交或暂存区已经改变，文件已保留');
    }
    final expected = redo ? pair.before : pair.after;
    final desired = redo ? pair.after : pair.before;
    final now = await _workingText(path);
    if (now == null || now.$1 != expected) {
      throw const WorkspaceGitException('文件已经变化，未覆盖后续修改');
    }
    await fs.restoreReviewedText(path, expected: expected, desired: desired);
  }
}
