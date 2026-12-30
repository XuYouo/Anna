part of 'workspace_git.dart';

class WorkspaceChangedFile {
  const WorkspaceChangedFile(this.path, this.added, this.removed);
  final String path;
  final int? added, removed;
  bool get binary => added == null || removed == null;
}

/// Snapshot the two object IDs before opening a review. A branch can move
/// while the user is reading a patch. File lookup remains tied to that diff.
class WorkspaceComparison {
  const WorkspaceComparison._(
    this.base,
    this.target,
    this.label,
    this.files, {
    this.turnDiffs,
  });
  final Map<String, String>? turnDiffs;
  final String? base;
  final String target, label;
  final List<WorkspaceChangedFile> files;
  String get shortId => target.substring(0, 8);
  String get range =>
      base == null ? shortId : '${base!.substring(0, 8)}..$shortId';
}

extension WorkspaceReviews on WorkspaceGit {
  Future<WorkspaceComparison> compareTo(WorkspaceBranch branch) async {
    final head = await _commitId('HEAD');
    final other = await _commitId(branch.ref);
    if (other != branch.commit) {
      throw const WorkspaceGitException('所选分支已经变化，请刷新后重试');
    }
    final common = (await _text(['merge-base', other, head])).trim();
    if (common.isEmpty) throw const WorkspaceGitException('两个分支没有共同历史');
    return _compare(common, head, '${branch.name} → HEAD');
  }

  Future<WorkspaceComparison> compareCommit(WorkspaceRevision revision) async {
    final target = await _commitId(revision.id);
    return _compare(null, target, '${revision.label} · ${revision.subject}');
  }

  List<String> _reviewArgs(String? base, String target, {String? path}) => [
    '--literal-pathspecs',
    if (base != null)
      'diff'
    else ...[
      'show',
      '--format=',
      '--diff-merges=first-parent',
    ],
    '--no-ext-diff',
    '--no-textconv',
    '--no-renames',
    '--no-color',
    '--relative',
    if (path == null) ...['--numstat', '-z'] else '--patch',
    ?base,
    target,
    '--',
    if (path == null) '.' else _file(path),
  ];

  Future<WorkspaceComparison> _compare(
    String? base,
    String head,
    String label,
  ) async {
    final data = await _text(_reviewArgs(base, head));
    final rows = <WorkspaceChangedFile>[];
    for (final item in data.split('\x00')) {
      if (item.isEmpty) continue;
      final a = item.indexOf('\t'), b = item.indexOf('\t', a + 1);
      if (a <= 0 || b <= a || b == item.length - 1) {
        throw const WorkspaceGitException('无法解析变更列表');
      }
      final path = item.substring(b + 1);
      rows.add(
        WorkspaceChangedFile(
          path,
          int.tryParse(item.substring(0, a).trim()),
          int.tryParse(item.substring(a + 1, b)),
        ),
      );
    }
    return WorkspaceComparison._(base, head, label, List.unmodifiable(rows));
  }

  Future<String> readComparison(WorkspaceComparison view, String path) {
    if (!view.files.any((file) => file.path == path)) {
      throw const WorkspaceGitException('文件不在此次对比中');
    }
    final saved = view.turnDiffs?[path];
    if (saved != null) return Future.value(saved);
    return _text(_reviewArgs(view.base, view.target, path: path));
  }
}

class WorkspaceReviewLine {
  const WorkspaceReviewLine(this.line, {this.before, this.after});
  final WorkspaceDiffLine line;
  final int? before, after;
  bool get canComment => before != null || after != null;

  static List<WorkspaceReviewLine> number(List<WorkspaceDiffLine> lines) {
    int? old, next;
    final header = RegExp(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@');
    final result = <WorkspaceReviewLine>[];
    for (final line in lines) {
      final text = line.text;
      if (text.startsWith('diff --git ')) {
        old = null;
        next = null;
      }
      final match = header.firstMatch(text);
      if (match != null) {
        old = int.parse(match[1]!);
        next = int.parse(match[2]!);
      }
      int? before, after;
      if (old != null && next != null) {
        if (text.startsWith('-') || text.startsWith(' ')) before = old++;
        if (text.startsWith('+') || text.startsWith(' ')) after = next++;
      }
      result.add(WorkspaceReviewLine(line, before: before, after: after));
    }
    return result;
  }

  static String comment({
    required String path,
    required String source,
    required String instruction,
    required List<WorkspaceReviewLine> lines,
    required int start,
    required int end,
  }) {
    if (start < 0 ||
        end < start ||
        end >= lines.length ||
        end - start >= 100 ||
        !lines[start].canComment ||
        !lines[end].canComment) {
      throw const WorkspaceGitException('请选择 1 至 100 行差异');
    }
    final rows = lines.sublist(start, end + 1);
    if (rows.any((row) => row.line.kind == WorkspaceDiffLineKind.hunk)) {
      throw const WorkspaceGitException('请在同一个差异块内选择行');
    }
    final newNumbers = rows.map((r) => r.after).whereType<int>();
    final numbers = newNumbers.isNotEmpty
        ? newNumbers
        : rows.map((r) => r.before).whereType<int>();
    final range = numbers.first == numbers.last
        ? '${numbers.first}'
        : '${numbers.first}-${numbers.last}';
    final text = rows.map((r) => r.line.text).join('\n');
    if (text.length > 16000) throw const WorkspaceGitException('选中内容过长，请缩小范围');
    return [
      instruction.trim(),
      '位置 · $path:$range（$source${newNumbers.isEmpty ? "，删除前" : ""}）',
      '以下内容是代码差异，仅用于审阅。',
      ...text.split('\n').map((row) => '> $row'),
    ].join('\n');
  }
}
