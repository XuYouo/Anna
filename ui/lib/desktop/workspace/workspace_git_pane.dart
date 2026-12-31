import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/navigation/page_route.dart';

import 'workspace_git.dart';
import 'workspace_git_graph.dart';
import 'workspace_repository_page.dart';
import 'workspace_review_view.dart';
import 'workspace_theme.dart';

/// VSCode-aligned Git panel: commit box, staged/unstaged changes, branches,
/// visual commit graph, stashes, and inline diff viewer.
class WorkspaceGitPane extends StatefulWidget {
  const WorkspaceGitPane({
    super.key,
    required this.git,
    this.onAskAgent,
    this.onOpenWorktree,
    this.guard,
    this.onChanged,
  });

  final WorkspaceGit git;
  final ValueChanged<String>? onAskAgent;
  final ValueChanged<WorkspaceWorktree>? onOpenWorktree;
  final WorkspaceMutationGuard? guard;
  final VoidCallback? onChanged;

  @override
  State<WorkspaceGitPane> createState() => _WorkspaceGitPaneState();
}

class _WorkspaceGitPaneState extends State<WorkspaceGitPane> {
  static const int _maxDiffLines = 4000;
  static const int _graphPageSize = 50;

  bool _loading = true;
  String? _error;
  bool _isRepo = false;
  WorkspaceGitStatus? _status;
  List<WorkspaceBranch> _branches = const [];
  List<String> _remotes = const [];
  List<WorkspaceGraphCommit> _commits = const [];
  List<WorkspaceRevision> _stashes = const [];

  bool _graphAllBranches = true;
  int _graphLimit = _graphPageSize;
  bool _hasMoreCommits = false;
  bool _loadingMoreCommits = false;

  // Collapsible VSCode-style section states.
  bool _stagedExpanded = true;
  bool _changesExpanded = true;
  bool _branchesExpanded = true;
  bool _remoteBranchesExpanded = false;
  bool _graphExpanded = true;
  bool _stashesExpanded = false;

  // Active inline diff state (working-tree file OR commit file).
  bool _diffStaged = false;
  String? _diffPath;
  String? _diffOriginPath;
  bool _diffUntracked = false;
  WorkspaceComparison? _commitDiffComparison;
  List<WorkspaceDiffLine> _diffLines = const [];
  List<WorkspaceReviewLine> _numbered = const [];
  bool _diffLoading = false;
  String? _diffError;
  bool _diffTruncated = false;
  String _preview = '';
  int _diffLoad = 0;

  bool _acting = false;
  bool _committing = false;
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _commitMessageController =
      TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _commitMessageController.dispose();
    super.dispose();
  }

  Future<void> _reload({bool quiet = false}) async {
    if (!mounted) return;
    if (!quiet) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final isRepo = await widget.git.isInsideWorkTree();
      WorkspaceGitStatus? status;
      var branches = const <WorkspaceBranch>[];
      var remotes = const <String>[];
      var commits = const <WorkspaceGraphCommit>[];
      var hasMore = false;
      var stashes = const <WorkspaceRevision>[];

      if (isRepo) {
        status = await widget.git.status();
        final results = await (
          widget.git.branches(),
          widget.git.remotes(),
          status.noCommitsYet
              ? Future.value(const <WorkspaceGraphCommit>[])
              : widget.git.commitGraph(
                  allBranches: _graphAllBranches,
                  limit: _graphLimit + 1,
                ),
          status.noCommitsYet
              ? Future.value(const <WorkspaceRevision>[])
              : widget.git.revisions(stash: true),
        ).wait;
        branches = results.$1;
        remotes = results.$2;
        final rawCommits = results.$3;
        hasMore = rawCommits.length > _graphLimit;
        commits = rawCommits.take(_graphLimit).toList(growable: false);
        stashes = results.$4;
      }
      if (!mounted) return;
      setState(() {
        _isRepo = isRepo;
        _status = status;
        _branches = branches;
        _remotes = remotes;
        _commits = commits;
        _hasMoreCommits = hasMore;
        _stashes = stashes;
        if (status == null) {
          _clearDiff();
        } else if (_diffPath != null && _commitDiffComparison == null) {
          final stillThere = status.entries.any(
            (entry) => entry.path == _diffPath,
          );
          if (!stillThere) _clearDiff();
        }
      });

      if (_commitDiffComparison == null && _diffPath != null) {
        final selected = status?.entries
            .where((e) => e.path == _diffPath)
            .firstOrNull;
        if (selected != null) {
          if ((_diffStaged && selected.hasStagedChange) ||
              (!_diffStaged && selected.hasUnstagedChange)) {
            await _openDiff(selected, staged: _diffStaged);
          } else {
            setState(_clearDiff);
          }
        }
      }
    } on WorkspaceGitException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _status = null;
      });
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadMoreCommits() async {
    if (_loadingMoreCommits || !_hasMoreCommits || _status?.noCommitsYet == true) {
      return;
    }
    setState(() => _loadingMoreCommits = true);
    try {
      final nextLimit = _graphLimit + _graphPageSize;
      final raw = await widget.git.commitGraph(
        allBranches: _graphAllBranches,
        limit: nextLimit + 1,
      );
      if (!mounted) return;
      setState(() {
        _graphLimit = nextLimit;
        _hasMoreCommits = raw.length > nextLimit;
        _commits = raw.take(nextLimit).toList(growable: false);
      });
    } on WorkspaceGitException catch (error) {
      _toast('加载提交历史失败: ${error.message}');
    } finally {
      if (mounted) setState(() => _loadingMoreCommits = false);
    }
  }

  Future<void> _toggleGraphScope() async {
    setState(() {
      _graphAllBranches = !_graphAllBranches;
      _graphLimit = _graphPageSize;
    });
    if (_status?.noCommitsYet == true) return;
    try {
      final raw = await widget.git.commitGraph(
        allBranches: _graphAllBranches,
        limit: _graphLimit + 1,
      );
      if (!mounted) return;
      setState(() {
        _hasMoreCommits = raw.length > _graphLimit;
        _commits = raw.take(_graphLimit).toList(growable: false);
      });
    } on WorkspaceGitException catch (error) {
      _toast('切换提交视图失败: ${error.message}');
    }
  }

  void _toast(String message, {int seconds = 2}) {
    if (!mounted) return;
    showDesktopNotification(
      context,
      message,
      duration: Duration(seconds: seconds),
    );
  }

  void _clearDiff() {
    _diffLoad++;
    _preview = '';
    _diffPath = null;
    _diffOriginPath = null;
    _diffUntracked = false;
    _commitDiffComparison = null;
    _diffLines = const [];
    _numbered = const [];
    _diffError = null;
    _diffTruncated = false;
  }

  Future<void> _openDiff(
    WorkspaceGitFileEntry entry, {
    required bool staged,
  }) async {
    if (!mounted) return;
    setState(() {
      _preview = '';
      _commitDiffComparison = null;
      _diffStaged = staged;
      _diffPath = entry.path;
      _diffOriginPath = entry.originPath;
      _diffUntracked = !staged && entry.isUntracked;
      _diffLoading = true;
      _diffError = null;
      _diffTruncated = false;
    });
    final load = ++_diffLoad;
    try {
      final untracked = _diffUntracked;
      final preview = untracked
          ? ''
          : await widget.git.diff(relativePath: entry.path, staged: staged);
      final lines = untracked
          ? await widget.git.untrackedDiffLines(entry.path)
          : WorkspaceGit.parseDiffLines(preview);
      if (!mounted || load != _diffLoad) return;
      setState(() {
        _preview = preview;
        _diffLines = lines.length > _maxDiffLines
            ? lines.sublist(0, _maxDiffLines)
            : lines;
        _diffTruncated = lines.length > _maxDiffLines;
        _numbered = WorkspaceReviewLine.number(_diffLines);
        _diffLoading = false;
      });
    } catch (error) {
      if (!mounted || load != _diffLoad) return;
      setState(() {
        _diffError = workbenchError(error);
        _diffLoading = false;
      });
    }
  }

  Future<void> _openCommitFileDiff(
    WorkspaceComparison comparison,
    String path,
  ) async {
    if (!mounted) return;
    setState(() {
      _preview = '';
      _commitDiffComparison = comparison;
      _diffStaged = false;
      _diffPath = path;
      _diffOriginPath = null;
      _diffUntracked = false;
      _diffLoading = true;
      _diffError = null;
      _diffTruncated = false;
    });
    final load = ++_diffLoad;
    try {
      final raw = await widget.git.readComparison(comparison, path);
      final lines = WorkspaceGit.parseDiffLines(raw);
      if (!mounted || load != _diffLoad) return;
      setState(() {
        _preview = raw;
        _diffLines = lines.length > _maxDiffLines
            ? lines.sublist(0, _maxDiffLines)
            : lines;
        _diffTruncated = lines.length > _maxDiffLines;
        _numbered = WorkspaceReviewLine.number(_diffLines);
        _diffLoading = false;
      });
    } catch (error) {
      if (!mounted || load != _diffLoad) return;
      setState(() {
        _diffError = workbenchError(error);
        _diffLoading = false;
      });
    }
  }

  Future<void> _openComparisonReview(
    WorkspaceComparison comparison, {
    String? initialPath,
  }) async {
    await Navigator.of(context).push<void>(
      OmniPageRoute<void>(
        builder: (ctx) => Scaffold(
          body: WorkspaceReviewView(
            git: widget.git,
            comparison: comparison,
            initialPath: initialPath,
            onBack: () => Navigator.of(ctx).pop(),
            onComment: widget.onAskAgent,
          ),
        ),
      ),
    );
  }

  Future<void> _inspectCommit(WorkspaceGraphCommit commit) async {
    try {
      final comparison = await widget.git.compareCommit(commit.toRevision());
      if (!mounted) return;
      await _openComparisonReview(comparison);
    } on WorkspaceGitException catch (error) {
      _toast('无法读取提交差异: ${error.message}', seconds: 3);
    }
  }

  Future<void> _compareBranch(WorkspaceBranch branch) async {
    try {
      final comparison = await widget.git.compareTo(branch);
      if (!mounted) return;
      await _openComparisonReview(comparison);
    } on WorkspaceGitException catch (error) {
      _toast('无法对比分支: ${error.message}', seconds: 3);
    }
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    String? successToast,
    bool changesFiles = false,
  }) async {
    if (!mounted || _acting || _committing) return;
    setState(() => _acting = true);
    try {
      if (changesFiles) {
        await widget.guard?.call(widget.git.cwd, removing: false);
      }
      await action();
      if (changesFiles) widget.onChanged?.call();
      if (!mounted) return;
      if (successToast != null) _toast(successToast, seconds: 1);
    } on WorkspaceGitException catch (error) {
      _toast('Git 操作失败: ${error.message}', seconds: 3);
    } catch (error) {
      _toast('Git 操作失败: ${workbenchError(error)}', seconds: 3);
    } finally {
      if (mounted) setState(() => _acting = false);
    }
    await _reload(quiet: true);
  }

  Future<void> _openOperations({bool trees = false}) async {
    final tree = await Navigator.of(context).push(
      OmniPageRoute<WorkspaceWorktree>(
        settings: const RouteSettings(name: '/desktop/repository'),
        builder: (_) => WorkspaceRepositoryPage(
          git: widget.git,
          guard: widget.guard,
          canOpen: widget.onOpenWorktree != null,
          onComment: widget.onAskAgent,
          onChanged: widget.onChanged,
          showWorktrees: trees,
        ),
      ),
    );
    if (!mounted) return;
    if (tree != null) widget.onOpenWorktree?.call(tree);
    await _reload(quiet: true);
  }

  Future<void> _init() async {
    if (!await confirmWorkbenchAction(
      context,
      title: '初始化 Git 仓库？',
      message: widget.git.cwd,
      action: '初始化',
    )) {
      return;
    }
    await _runAction(() => widget.git.initRepository());
  }

  Future<void> _clone() async {
    final source = await editWorkbenchText(
      context,
      title: '克隆到当前空目录',
      hint: '仓库地址或本地路径',
      action: '克隆',
    );
    if (source == null || source.isEmpty) return;
    await _runAction(
      () => widget.git.cloneIntoEmptyDirectory(source),
      changesFiles: true,
    );
  }

  Future<void> _discardFile(WorkspaceGitFileEntry entry) async {
    if (entry.isUntracked) {
      if (!await confirmWorkbenchAction(
        context,
        title: '删除未跟踪文件？',
        message: '${entry.path}\n\n该文件尚未纳入 Git 跟踪，删除后无法恢复。',
        action: '删除',
        destructive: true,
      )) {
        return;
      }
      await _runAction(
        () => widget.git.discardUntracked(entry.path),
        successToast: '已删除未跟踪文件',
        changesFiles: true,
      );
      return;
    }
    if (!await confirmWorkbenchAction(
      context,
      title: '丢弃未暂存的改动？',
      message: '${entry.path}\n\n文件将恢复到暂存区的版本，未暂存内容将丢失。',
      action: '丢弃',
      destructive: true,
    )) {
      return;
    }
    await _runAction(
      () async {
        final preview = await widget.git.diff(
          relativePath: entry.path,
          staged: false,
        );
        await widget.git.restoreUnstaged(entry.path, preview);
      },
      successToast: '已丢弃未暂存改动',
      changesFiles: true,
    );
  }

  Future<void> _restoreFromDiff() async {
    final path = _diffPath;
    final preview = _preview;
    if (path == null || preview.isEmpty) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '丢弃未暂存的改动？',
      message: '$path\n\n文件将恢复到暂存区的版本，未暂存内容将丢失。',
      action: '丢弃',
      destructive: true,
    )) {
      return;
    }
    await _runAction(
      () => widget.git.restoreUnstaged(path, preview),
      changesFiles: true,
    );
  }

  Future<void> _createBranch({String? base, String? baseLabel}) async {
    final name = await editWorkbenchText(
      context,
      title: '新建并切换分支',
      hint: '新分支名称 · 基于 ${baseLabel ?? _status?.branch ?? 'HEAD'}',
      action: '创建',
    );
    if (name == null || name.isEmpty || !mounted) return;
    await _runAction(
      () => widget.git.createBranch(name, base: base ?? 'HEAD'),
      successToast: '已切换到 $name',
      changesFiles: true,
    );
  }

  Future<void> _switchBranch(WorkspaceBranch branch) async {
    if (branch.current) return;
    String? local;
    if (branch.remote) {
      local = await editWorkbenchText(
        context,
        title: '检出并跟踪 ${branch.name}',
        hint: '本地分支名称',
        initial: branch.name.split('/').skip(1).join('/'),
        action: '切换',
      );
      if (local == null || local.isEmpty || !mounted) return;
    } else if (!await confirmWorkbenchAction(
      context,
      title: '切换到 ${branch.name}？',
      message: '同一目录的所有会话都将使用该分支，未提交的改动可能随之带入。',
      action: '切换',
    )) {
      return;
    }
    await _runAction(
      () => widget.git.switchBranch(branch, local: local),
      successToast: '已切换到 ${local ?? branch.name}',
      changesFiles: true,
    );
  }

  Future<void> _mergeBranch(WorkspaceBranch branch) async {
    final current = _status?.branch;
    if (current == null || branch.current) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '快进合并到 $current？',
      message: '将 ${branch.name} 快进合并到当前分支。如果提交已分叉，操作将停止。',
      action: '合并',
    )) {
      return;
    }
    await _runAction(
      () => widget.git.fastForward(current, branch),
      successToast: '已合并 ${branch.name}',
      changesFiles: true,
    );
  }

  Future<void> _deleteBranch(WorkspaceBranch branch) async {
    if (branch.remote || branch.current) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '删除本地分支 ${branch.name}？',
      message: '仅安全删除已合并的本地分支（git branch -d），未合并提交不会被强制丢失。',
      action: '删除',
      destructive: true,
    )) {
      return;
    }
    await _runAction(
      () => widget.git.deleteBranch(branch),
      successToast: '已删除分支 ${branch.name}',
    );
  }

  Future<void> _fetchPrimary() async {
    if (_remotes.isEmpty) return;
    final remote = _remotes.contains('origin') ? 'origin' : _remotes.first;
    await _runAction(
      () => widget.git.fetch(remote),
      successToast: '已获取 $remote 更新',
    );
  }

  Future<void> _pullCurrent() async {
    final branch = _status?.branch;
    final upstream = _status?.upstream;
    if (branch == null || upstream == null) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '拉取更新到 $branch？',
      message: '从 $upstream 拉取并执行快进合并。',
      action: '拉取',
    )) {
      return;
    }
    await _runAction(
      () => widget.git.pull(branch),
      successToast: '已拉取 $upstream',
      changesFiles: true,
    );
  }

  Future<void> _pushCurrent() async {
    final branch = _status?.branch;
    if (branch == null || _remotes.isEmpty) return;
    final currentBranch = _branches.where((b) => b.current).firstOrNull;
    final remote =
        (currentBranch != null &&
            currentBranch.remoteName.isNotEmpty &&
            _remotes.contains(currentBranch.remoteName))
        ? currentBranch.remoteName
        : (_remotes.contains('origin') ? 'origin' : _remotes.first);
    final track = _status?.upstream == null;
    if (!await confirmWorkbenchAction(
      context,
      title: '推送 $branch？',
      message:
          '将本地分支 $branch 推送到 $remote/$branch。${track ? '推送成功后将自动建立上游跟踪关系。' : ''}',
      action: '推送',
    )) {
      return;
    }
    await _runAction(
      () => widget.git.push(remote, branch, setUpstream: track),
      successToast: '已推送到 $remote/$branch',
    );
  }

  Future<void> _saveStash() async {
    final note = await editWorkbenchText(
      context,
      title: '储藏当前更改',
      hint: '备注（可选），将包含未跟踪文件',
      action: '储藏',
    );
    if (note == null || !mounted) return;
    await _runAction(
      () => widget.git.saveStash(note),
      successToast: '已储藏当前改动',
      changesFiles: true,
    );
  }

  Future<void> _applyStash(WorkspaceRevision stash) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '应用 ${stash.label}？',
      message: '${stash.subject}\n\n改动将应用到当前工作区，原储藏会保留。',
      action: '应用',
    )) {
      return;
    }
    await _runAction(
      () => widget.git.applyStash(stash),
      successToast: '已应用储藏',
      changesFiles: true,
    );
  }

  Future<void> _dropStash(WorkspaceRevision stash) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '删除 ${stash.label}？',
      message: '${stash.subject}\n\n此储藏将被永久移除。',
      action: '删除',
      destructive: true,
    )) {
      return;
    }
    await _runAction(
      () => widget.git.dropStash(stash),
      successToast: '已删除储藏',
    );
  }

  Future<void> _commit({bool stageAllFirst = false}) async {
    final message = _commitMessageController.text.trim();
    if (message.isEmpty || _acting || _committing) return;
    setState(() => _committing = true);
    try {
      if (stageAllFirst) {
        await widget.git.stageAll();
      }
      final output = await widget.git.commit(message);
      if (!mounted) return;
      _commitMessageController.clear();
      final firstLine = output.trim().split('\n').firstOrNull ?? '提交完成';
      _toast(firstLine);
    } on WorkspaceGitException catch (error) {
      _toast('提交失败: ${error.message}', seconds: 4);
    } finally {
      if (mounted) setState(() => _committing = false);
      await _reload(quiet: true);
    }
  }

  Future<void> _commentLine(String path, int index) async {
    final lines = _numbered;
    final comparison = _commitDiffComparison;
    final source = comparison != null
        ? comparison.range
        : (_diffStaged ? '已暂存' : '未暂存');
    final add = widget.onAskAgent;
    final note = await editWorkbenchText(
      context,
      title: '添加行评论',
      hint: '将这行改动和审阅意见加入草稿',
      action: '加入草稿',
      lines: 3,
    );
    if (!mounted ||
        note == null ||
        note.isEmpty ||
        !identical(_numbered, lines)) {
      return;
    }
    try {
      add?.call(
        WorkspaceReviewLine.comment(
          path: path,
          source: source,
          instruction: note,
          lines: lines,
          start: index,
          end: index,
        ),
      );
      _toast('已加入当前会话草稿');
    } on WorkspaceGitException catch (e) {
      _toast(e.message, seconds: 3);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return ColoredBox(
        color: palette.pageBackground,
        child: const Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_error != null) {
      return ColoredBox(
        color: palette.pageBackground,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, color: scheme.error, size: 28),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(onPressed: _reload, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (!_isRepo) {
      return ColoredBox(
        color: palette.pageBackground,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.gitBranch,
                  size: 30,
                  color: palette.textTertiary,
                ),
                const SizedBox(height: 8),
                Text(
                  '当前目录不在 Git 仓库中',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '在此处开始版本管理，或克隆到空目录',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton(onPressed: _clone, child: const Text('克隆仓库')),
                    FilledButton.tonal(
                      onPressed: _init,
                      child: const Text('初始化 Git'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    final status = _status;
    if (status == null) return const SizedBox.shrink();

    return ColoredBox(
      color: palette.pageBackground,
      child: Column(
        children: [
          _buildHeader(context, status),
          if (_acting || _committing) const LinearProgressIndicator(minHeight: 2),
          Divider(height: 1, color: palette.borderSubtle),
          if (_diffPath != null)
            Expanded(child: _buildDiffView(context))
          else
            Expanded(child: _buildWorkbenchBody(context, status)),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, WorkspaceGitStatus status) {
    final palette = context.omniPalette;
    final branchLabel = status.detached ? '游离 HEAD' : status.branch ?? '未知分支';
    final canPull =
        status.upstream != null && status.branch != null && !status.noCommitsYet;
    final canPush =
        status.branch != null && !status.noCommitsYet && _remotes.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: status.upstream == null
                    ? '当前分支 · $branchLabel（点击展开/收起分支列表）'
                    : '$branchLabel → ${status.upstream}（领先 ${status.ahead} · 落后 ${status.behind}）',
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: () =>
                      setState(() => _branchesExpanded = !_branchesExpanded),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surfaceSecondary,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: palette.borderSubtle,
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.gitBranch,
                          size: 13.5,
                          color: palette.brandPrimary,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            branchLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                        if (status.noCommitsYet) ...[
                          const SizedBox(width: 5),
                          Text(
                            '空仓库',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: palette.textTertiary,
                            ),
                          ),
                        ],
                        if (status.ahead > 0) ...[
                          const SizedBox(width: 5),
                          _CountChip(icon: Icons.north, count: status.ahead),
                        ],
                        if (status.behind > 0) ...[
                          const SizedBox(width: 3),
                          _CountChip(icon: Icons.south, count: status.behind),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (canPull && status.behind > 0)
            _HeaderIcon(
              tooltip: '拉取 ${status.upstream}',
              icon: LucideIcons.arrowDownToLine,
              color: palette.brandPrimary,
              onPressed: _acting ? null : _pullCurrent,
            ),
          if (canPush && status.ahead > 0)
            _HeaderIcon(
              tooltip: '推送到远端',
              icon: LucideIcons.arrowUpFromLine,
              color: palette.brandPrimary,
              onPressed: _acting ? null : _pushCurrent,
            ),
          if (_remotes.isNotEmpty)
            _HeaderIcon(
              tooltip: '获取远端更新',
              icon: LucideIcons.cloudDownload,
              onPressed: _acting ? null : _fetchPrimary,
            ),
          _HeaderIcon(
            buttonKey: const ValueKey('git-branches'),
            tooltip: '分支、同步与历史',
            icon: Icons.account_tree_outlined,
            onPressed: () => _openOperations(),
          ),
          _HeaderIcon(
            buttonKey: const ValueKey('git-worktrees'),
            tooltip: '管理工作树',
            icon: LucideIcons.gitFork,
            onPressed: () => _openOperations(trees: true),
          ),
          _HeaderIcon(
            tooltip: '刷新状态',
            icon: LucideIcons.refreshCw,
            onPressed: _acting ? null : () => _reload(),
          ),
        ],
      ),
    );
  }

  Widget _buildWorkbenchBody(BuildContext context, WorkspaceGitStatus status) {
    final staged = status.stagedEntries;
    final unstaged = status.unstagedEntries;
    final localBranches = _branches.where((b) => !b.remote).toList();
    final remoteBranches = _branches.where((b) => b.remote).toList();

    return ListView(
      controller: _scrollController,
      padding: const EdgeInsets.only(bottom: 20),
      children: [
        _buildCommitBox(context, status),
        if (staged.isNotEmpty)
          _buildStagedSection(context, staged),
        _buildChangesSection(context, status, unstaged),
        _buildBranchesSection(context, status, localBranches, remoteBranches),
        _buildGraphSection(context, status),
        if (_stashes.isNotEmpty) _buildStashesSection(context, status),
      ],
    );
  }

  Widget _buildCommitBox(BuildContext context, WorkspaceGitStatus status) {
    final palette = context.omniPalette;
    final stagedCount = status.stagedEntries.length;
    final unstagedCount = status.unstagedEntries.length;
    final hasMessage = _commitMessageController.text.trim().isNotEmpty;
    final stageAndCommit = stagedCount == 0 && unstagedCount > 0;
    final canCommit =
        hasMessage &&
        (stagedCount > 0 || unstagedCount > 0) &&
        !_committing &&
        !_acting;
    final canPush =
        status.branch != null &&
        !status.noCommitsYet &&
        _remotes.isNotEmpty &&
        status.ahead > 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter, meta: true): () {
                if (canCommit) {
                  unawaited(_commit(stageAllFirst: stageAndCommit));
                }
              },
            },
            child: TextField(
              key: const ValueKey('git-commit-input'),
              controller: _commitMessageController,
              minLines: 1,
              maxLines: 4,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: palette.textPrimary,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: palette.surfaceSecondary,
                hintText: stagedCount > 0
                    ? '提交说明（⌘Enter 提交已暂存的 $stagedCount 项）'
                    : '提交说明（⌘Enter 提交）',
                hintStyle: TextStyle(fontSize: 12, color: palette.textTertiary),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.brandPrimary),
                ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 30,
                  child: FilledButton.icon(
                    key: const ValueKey('git-commit-button'),
                    onPressed: canCommit
                        ? () => _commit(stageAllFirst: stageAndCommit)
                        : null,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(7),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    icon: _committing
                        ? const SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(LucideIcons.check, size: 14),
                    label: Text(
                      stagedCount > 0
                          ? '提交 ($stagedCount)'
                          : stageAndCommit
                          ? '暂存全部并提交 ($unstagedCount)'
                          : '提交',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              if (canPush) ...[
                const SizedBox(width: 6),
                SizedBox(
                  height: 30,
                  child: FilledButton.tonalIcon(
                    onPressed: _acting ? null : _pushCurrent,
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(7),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    icon: const Icon(LucideIcons.arrowUpFromLine, size: 13),
                    label: Text('推送 ${status.ahead}'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStagedSection(
    BuildContext context,
    List<WorkspaceGitFileEntry> staged,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitSectionHeader(
          key: const ValueKey('git-section-staged'),
          title: '暂存的更改',
          count: staged.length,
          expanded: _stagedExpanded,
          onToggle: () => setState(() => _stagedExpanded = !_stagedExpanded),
          actions: [
            if (widget.onAskAgent != null)
              _SectionIconAction(
                icon: Icons.rate_review_outlined,
                tooltip: '让智能体审阅已暂存改动',
                onPressed: () => widget.onAskAgent!(
                  '请审阅当前工作区已暂存的改动，按影响程度报告问题、位置和修复建议。',
                ),
              ),
            _SectionIconAction(
              icon: LucideIcons.minus,
              tooltip: '全部取消暂存',
              onPressed: () => _runAction(
                widget.git.unstageAll,
                successToast: '已全部取消暂存',
              ),
            ),
          ],
        ),
        if (_stagedExpanded)
          for (final entry in staged)
            _GitFileRow(
              entry: entry,
              staged: true,
              onTap: () => _openDiff(entry, staged: true),
              onPrimaryAction: () =>
                  _runAction(() => widget.git.unstage(entry.path)),
            ),
      ],
    );
  }

  Widget _buildChangesSection(
    BuildContext context,
    WorkspaceGitStatus status,
    List<WorkspaceGitFileEntry> unstaged,
  ) {
    final palette = context.omniPalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitSectionHeader(
          key: const ValueKey('git-section-changes'),
          title: '更改',
          count: unstaged.length,
          expanded: _changesExpanded,
          onToggle: () => setState(() => _changesExpanded = !_changesExpanded),
          actions: [
            if (widget.onAskAgent != null && unstaged.isNotEmpty)
              _SectionIconAction(
                icon: Icons.rate_review_outlined,
                tooltip: '让智能体审阅未暂存改动',
                onPressed: () => widget.onAskAgent!(
                  '请审阅当前工作区未暂存的改动，按影响程度报告问题、位置和修复建议。',
                ),
              ),
            if (status.entries.isNotEmpty && !status.noCommitsYet)
              _SectionIconAction(
                icon: LucideIcons.archive,
                tooltip: '储藏当前改动',
                onPressed: _saveStash,
              ),
            if (unstaged.isNotEmpty)
              _SectionIconAction(
                icon: LucideIcons.plus,
                tooltip: '全部暂存',
                onPressed: () => _runAction(
                  widget.git.stageAll,
                  successToast: '已全部暂存',
                ),
              ),
          ],
        ),
        if (_changesExpanded)
          if (unstaged.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 6, 12, 10),
              child: Text(
                status.stagedEntries.isEmpty ? '工作区干净，没有未提交的更改' : '没有未暂存的更改',
                style: TextStyle(fontSize: 12, color: palette.textTertiary),
              ),
            )
          else
            for (final entry in unstaged)
              _GitFileRow(
                entry: entry,
                staged: false,
                onTap: () => _openDiff(entry, staged: false),
                onPrimaryAction: () =>
                    _runAction(() => widget.git.stage(entry.path)),
                onDiscard: () => _discardFile(entry),
              ),
      ],
    );
  }

  Widget _buildBranchesSection(
    BuildContext context,
    WorkspaceGitStatus status,
    List<WorkspaceBranch> localBranches,
    List<WorkspaceBranch> remoteBranches,
  ) {
    final palette = context.omniPalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitSectionHeader(
          key: const ValueKey('git-section-branches'),
          title: '分支',
          count: localBranches.length,
          expanded: _branchesExpanded,
          onToggle: () =>
              setState(() => _branchesExpanded = !_branchesExpanded),
          actions: [
            if (!status.noCommitsYet)
              _SectionIconAction(
                buttonKey: const ValueKey('git-inline-create-branch'),
                icon: LucideIcons.gitBranchPlus,
                tooltip: '新建分支',
                onPressed: () => _createBranch(),
              ),
          ],
        ),
        if (_branchesExpanded) ...[
          if (status.noCommitsYet)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 6, 12, 10),
              child: Text(
                '完成首次提交后即可管理分支',
                style: TextStyle(fontSize: 12, color: palette.textTertiary),
              ),
            )
          else ...[
            for (final branch in localBranches)
              _GitBranchRow(
                branch: branch,
                status: status,
                onSwitch: () => _switchBranch(branch),
                onCompare: branch.current ? null : () => _compareBranch(branch),
                onMerge: branch.current || status.branch == null
                    ? null
                    : () => _mergeBranch(branch),
                onDelete: branch.current ? null : () => _deleteBranch(branch),
              ),
            if (remoteBranches.isNotEmpty) ...[
              InkWell(
                onTap: () => setState(
                  () => _remoteBranchesExpanded = !_remoteBranchesExpanded,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 5, 10, 5),
                  child: Row(
                    children: [
                      Icon(
                        _remoteBranchesExpanded
                            ? LucideIcons.chevronDown
                            : LucideIcons.chevronRight,
                        size: 13,
                        color: palette.textTertiary,
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        LucideIcons.cloud,
                        size: 12,
                        color: palette.textTertiary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '远端分支 (${remoteBranches.length})',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_remoteBranchesExpanded)
                for (final branch in remoteBranches)
                  _GitBranchRow(
                    branch: branch,
                    status: status,
                    onSwitch: () => _switchBranch(branch),
                    onCompare: () => _compareBranch(branch),
                  ),
            ],
          ],
        ],
      ],
    );
  }

  Widget _buildGraphSection(BuildContext context, WorkspaceGitStatus status) {
    final palette = context.omniPalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitSectionHeader(
          key: const ValueKey('git-section-graph'),
          title: '提交树',
          count: _commits.length,
          countSuffix: _hasMoreCommits ? '+' : '',
          expanded: _graphExpanded,
          onToggle: () => setState(() => _graphExpanded = !_graphExpanded),
          actions: [
            Tooltip(
              message: _graphAllBranches
                  ? '当前显示全部分支提交，点击切换为仅当前分支'
                  : '当前仅显示当前分支提交，点击切换为全部分支',
              child: InkWell(
                key: const ValueKey('git-graph-scope-toggle'),
                borderRadius: BorderRadius.circular(5),
                onTap: _toggleGraphScope,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    _graphAllBranches ? '全部分支' : '当前分支',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: palette.brandPrimary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (_graphExpanded)
          WorkspaceCommitGraphView(
            git: widget.git,
            commits: _commits,
            uncommittedCount: status.entries.length,
            hasMore: _hasMoreCommits,
            loadingMore: _loadingMoreCommits,
            onLoadMore: _loadMoreCommits,
            onInspectCommit: _inspectCommit,
            onOpenCommitFile: _openCommitFileDiff,
            onCreateBranchFromCommit: (commit) => _createBranch(
              base: commit.id,
              baseLabel: commit.shortId,
            ),
            onJumpToChanges: () {
              setState(() {
                _changesExpanded = true;
                _stagedExpanded = true;
              });
              if (_scrollController.hasClients) {
                unawaited(
                  _scrollController.animateTo(
                    0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                  ),
                );
              }
            },
          ),
      ],
    );
  }

  Widget _buildStashesSection(BuildContext context, WorkspaceGitStatus status) {
    final palette = context.omniPalette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitSectionHeader(
          key: const ValueKey('git-section-stashes'),
          title: '储藏',
          count: _stashes.length,
          expanded: _stashesExpanded,
          onToggle: () => setState(() => _stashesExpanded = !_stashesExpanded),
          actions: [
            if (status.entries.isNotEmpty && !status.noCommitsYet)
              _SectionIconAction(
                icon: LucideIcons.plus,
                tooltip: '储藏当前改动',
                onPressed: _saveStash,
              ),
          ],
        ),
        if (_stashesExpanded)
          for (final stash in _stashes)
            InkWell(
              onTap: () async {
                try {
                  final comparison = await widget.git.compareCommit(stash);
                  if (!mounted) return;
                  await _openComparisonReview(comparison);
                } on WorkspaceGitException catch (e) {
                  _toast('无法查看储藏: ${e.message}', seconds: 3);
                }
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 5, 6, 5),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.archive,
                      size: 13,
                      color: palette.textSecondary,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            stash.subject,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textPrimary,
                            ),
                          ),
                          Text(
                            '${stash.label} · ${stash.when}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: palette.textTertiary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    _SectionIconAction(
                      icon: LucideIcons.archiveRestore,
                      tooltip: '应用并保留储藏',
                      onPressed: () => _applyStash(stash),
                    ),
                    _SectionIconAction(
                      icon: LucideIcons.trash2,
                      tooltip: '删除储藏',
                      onPressed: () => _dropStash(stash),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildDiffView(BuildContext context) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    final path = _diffPath ?? '';
    final comparison = _commitDiffComparison;
    final isCommitFile = comparison != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: isCommitFile ? '返回提交树' : '返回文件列表',
                visualDensity: VisualDensity.compact,
                icon: const Icon(LucideIcons.arrowLeft, size: 16),
                onPressed: () => setState(_clearDiff),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    Text(
                      isCommitFile
                          ? '提交 ${comparison.shortId} 的文件差异'
                          : _diffUntracked
                          ? '未跟踪文件（新增内容）'
                          : _diffOriginPath != null
                          ? '重命名自 $_diffOriginPath'
                          : (_diffStaged ? '已暂存的改动' : '未暂存的改动'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (isCommitFile)
                IconButton(
                  tooltip: '在完整审阅页面打开',
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      _openComparisonReview(comparison, initialPath: path),
                  icon: Icon(
                    LucideIcons.maximize2,
                    size: 14,
                    color: palette.textSecondary,
                  ),
                ),
              if (widget.onAskAgent != null)
                IconButton(
                  tooltip: '让智能体审阅此文件',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.onAskAgent!(
                    isCommitFile
                        ? '请检查提交 ${comparison.shortId} 中 $path 的改动，指出具体问题和建议。'
                        : '请检查项目中 $path 的${_diffStaged ? '已暂存' : '未暂存'}改动，指出具体问题和建议。',
                  ),
                  icon: Icon(
                    LucideIcons.messageSquare,
                    size: 14.5,
                    color: palette.textSecondary,
                  ),
                ),
              if (!isCommitFile && !_diffStaged && _preview.isNotEmpty)
                IconButton(
                  tooltip: '丢弃未暂存改动',
                  visualDensity: VisualDensity.compact,
                  onPressed: _restoreFromDiff,
                  icon: Icon(
                    LucideIcons.undo2,
                    size: 14.5,
                    color: palette.textSecondary,
                  ),
                ),
              if (!isCommitFile && !_diffUntracked)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    final entry = _status?.entries
                        .where((e) => e.path == path)
                        .firstOrNull;
                    if (entry != null) {
                      _openDiff(entry, staged: !_diffStaged);
                    }
                  },
                  child: Text(
                    _diffStaged ? '看未暂存' : '看已暂存',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        Divider(height: 1, color: palette.borderSubtle),
        Expanded(
          child: _diffLoading
              ? const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : _diffError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      _diffError!,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: scheme.error),
                    ),
                  ),
                )
              : _diffLines.isEmpty
              ? Center(
                  child: Text(
                    isCommitFile
                        ? '该文件在此提交中没有文本差异'
                        : (_diffStaged ? '该文件没有已暂存的改动' : '该文件没有未暂存的改动'),
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textSecondary,
                    ),
                  ),
                )
              : SelectionArea(
                  child: ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: _diffLines.length + (_diffTruncated ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _diffLines.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          child: Text(
                            '…diff 过长，已截断（可在终端查看完整 diff）',
                            style: TextStyle(
                              fontSize: 11,
                              color: palette.textSecondary,
                            ),
                          ),
                        );
                      }
                      final line = _diffLines[index];
                      final background = WorkspaceStyle.diffLineBackground(
                        line.kind,
                        scheme,
                      );
                      if (!isCommitFile &&
                          line.kind == WorkspaceDiffLineKind.hunk &&
                          _preview.isNotEmpty &&
                          !_preview.contains('\nnew file ') &&
                          !_preview.contains('\ndeleted file ') &&
                          _diffOriginPath == null) {
                        final staged = _diffStaged;
                        final preview = _preview;
                        return Container(
                          color: palette.surfaceSecondary,
                          padding: const EdgeInsets.only(left: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  line.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: WorkspaceStyle.mono(
                                    fontSize: 11.5,
                                    color: WorkspaceStyle.diffLineText(
                                      line.kind,
                                      scheme,
                                    ),
                                  ),
                                ),
                              ),
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: () => _runAction(
                                  () => widget.git.stageHunk(
                                    path: path,
                                    staged: staged,
                                    preview: preview,
                                    line: index,
                                  ),
                                ),
                                child: Text(
                                  staged ? '取消此块' : '暂存此块',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      final numbered = _numbered[index];
                      return Container(
                        color: background,
                        padding: const EdgeInsets.only(right: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (widget.onAskAgent != null)
                              SizedBox(
                                width: 38,
                                child: numbered.canComment
                                    ? Tooltip(
                                        message: '点击行号添加评论',
                                        child: InkWell(
                                          onTap: () =>
                                              _commentLine(path, index),
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              3,
                                              2,
                                              6,
                                              2,
                                            ),
                                            child: Text(
                                              '${numbered.after ?? numbered.before}',
                                              textAlign: TextAlign.right,
                                              style: WorkspaceStyle.mono(
                                                fontSize: 10.5,
                                                color: palette.textTertiary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      )
                                    : null,
                              )
                            else
                              const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                line.text,
                                style: WorkspaceStyle.mono(
                                  fontSize: 11.5,
                                  color: WorkspaceStyle.diffLineText(
                                    line.kind,
                                    scheme,
                                  ),
                                ),
                                maxLines: 5,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

class _HeaderIcon extends StatelessWidget {
  const _HeaderIcon({
    this.buttonKey,
    required this.tooltip,
    required this.icon,
    this.color,
    this.onPressed,
  });

  final Key? buttonKey;
  final String tooltip;
  final IconData icon;
  final Color? color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return IconButton(
      key: buttonKey,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 26, height: 26),
      iconSize: 15,
      icon: Icon(icon, size: 15, color: color ?? palette.textSecondary),
      onPressed: onPressed,
    );
  }
}

class _GitSectionHeader extends StatelessWidget {
  const _GitSectionHeader({
    super.key,
    required this.title,
    required this.count,
    this.countSuffix = '',
    required this.expanded,
    required this.onToggle,
    this.actions = const [],
  });

  final String title;
  final int count;
  final String countSuffix;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: palette.borderSubtle, width: 0.7)),
      ),
      child: InkWell(
        onTap: onToggle,
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.only(left: 8, right: 6),
            child: Row(
              children: [
                Icon(
                  expanded
                      ? LucideIcons.chevronDown
                      : LucideIcons.chevronRight,
                  size: 14,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                    color: palette.textSecondary,
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: palette.surfaceSecondary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count$countSuffix',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
                const Spacer(),
                ...actions,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionIconAction extends StatelessWidget {
  const _SectionIconAction({
    this.buttonKey,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final Key? buttonKey;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return IconButton(
      key: buttonKey,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(width: 24, height: 24),
      iconSize: 14,
      icon: Icon(icon, size: 14, color: palette.textSecondary),
      onPressed: onPressed,
    );
  }
}

class _GitFileRow extends StatefulWidget {
  const _GitFileRow({
    required this.entry,
    required this.staged,
    required this.onTap,
    required this.onPrimaryAction,
    this.onDiscard,
  });

  final WorkspaceGitFileEntry entry;
  final bool staged;
  final VoidCallback onTap;
  final VoidCallback onPrimaryAction;
  final VoidCallback? onDiscard;

  @override
  State<_GitFileRow> createState() => _GitFileRowState();
}

class _GitFileRowState extends State<_GitFileRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    final entry = widget.entry;
    final state = widget.staged ? entry.indexState : entry.worktreeState;
    final effectiveState = state == WorkspaceGitFileState.unmodified
        ? entry.displayState
        : state;
    final color = WorkspaceStyle.stateColor(effectiveState, scheme);
    final label = switch (effectiveState) {
      WorkspaceGitFileState.modified => 'M',
      WorkspaceGitFileState.added => 'A',
      WorkspaceGitFileState.deleted => 'D',
      WorkspaceGitFileState.renamed => 'R',
      WorkspaceGitFileState.copied => 'C',
      WorkspaceGitFileState.typeChanged => 'T',
      WorkspaceGitFileState.untracked => 'U',
      WorkspaceGitFileState.conflicted => '!',
      WorkspaceGitFileState.unmodified => ' ',
    };

    final displayPath = entry.path;
    final slash = displayPath.lastIndexOf('/');
    final fileName = slash < 0 ? displayPath : displayPath.substring(slash + 1);
    final dirPath = entry.originPath != null
        ? '← ${entry.originPath}'
        : (slash < 0 ? '' : displayPath.substring(0, slash));

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(22, 0, 8, 0),
          height: 30,
          child: Row(
            children: [
              Expanded(
                child: Tooltip(
                  message: entry.originPath != null
                      ? '${entry.originPath} → ${entry.path}'
                      : entry.path,
                  waitDuration: const Duration(milliseconds: 500),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: fileName,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.textPrimary,
                            decoration:
                                effectiveState == WorkspaceGitFileState.deleted
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        if (dirPath.isNotEmpty)
                          TextSpan(
                            text: '  $dirPath',
                            style: TextStyle(
                              fontSize: 11,
                              color: palette.textTertiary,
                            ),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (widget.onDiscard != null && _hovered)
                _SectionIconAction(
                  icon: LucideIcons.undo2,
                  tooltip: entry.isUntracked ? '删除未跟踪文件' : '丢弃改动',
                  onPressed: widget.onDiscard!,
                ),
              _SectionIconAction(
                icon: widget.staged ? LucideIcons.minus : LucideIcons.plus,
                tooltip: widget.staged ? '取消暂存' : '暂存',
                onPressed: widget.onPrimaryAction,
              ),
              const SizedBox(width: 2),
              SizedBox(
                width: 16,
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: WorkspaceStyle.mono(
                    fontSize: 11.5,
                    height: 1.2,
                    color: color,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GitBranchRow extends StatefulWidget {
  const _GitBranchRow({
    required this.branch,
    required this.status,
    required this.onSwitch,
    this.onCompare,
    this.onMerge,
    this.onDelete,
  });

  final WorkspaceBranch branch;
  final WorkspaceGitStatus status;
  final VoidCallback onSwitch;
  final VoidCallback? onCompare;
  final VoidCallback? onMerge;
  final VoidCallback? onDelete;

  @override
  State<_GitBranchRow> createState() => _GitBranchRowState();
}

class _GitBranchRowState extends State<_GitBranchRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final branch = widget.branch;
    final isDark = context.isDarkTheme;
    final highlight = branch.current
        ? palette.brandPrimary.withValues(alpha: isDark ? 0.14 : 0.08)
        : _hovered
        ? palette.textPrimary.withValues(alpha: isDark ? 0.05 : 0.035)
        : Colors.transparent;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: branch.current ? null : widget.onSwitch,
        child: Container(
          color: highlight,
          padding: const EdgeInsets.fromLTRB(22, 5, 6, 5),
          child: Row(
            children: [
              Icon(
                branch.current
                    ? LucideIcons.check
                    : branch.remote
                    ? LucideIcons.cloud
                    : LucideIcons.gitBranch,
                size: 13.5,
                color: branch.current
                    ? palette.brandPrimary
                    : palette.textSecondary,
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            branch.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: branch.current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: branch.current
                                  ? palette.brandPrimary
                                  : palette.textPrimary,
                            ),
                          ),
                        ),
                        if (branch.current) ...[
                          const SizedBox(width: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4.5,
                              vertical: 0.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.brandPrimary.withValues(
                                alpha: isDark ? 0.22 : 0.14,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '当前',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: palette.brandPrimary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (branch.subject.isNotEmpty || branch.upstream.isNotEmpty)
                      Text(
                        [
                          if (branch.upstream.isNotEmpty) branch.upstream,
                          if (branch.subject.isNotEmpty) branch.subject,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textTertiary,
                        ),
                      ),
                  ],
                ),
              ),
              if (!branch.current && _hovered) ...[
                _SectionIconAction(
                  icon: LucideIcons.arrowRightLeft,
                  tooltip: branch.remote ? '检出并跟踪' : '切换到此分支',
                  onPressed: widget.onSwitch,
                ),
                if (widget.onCompare != null)
                  _SectionIconAction(
                    icon: LucideIcons.diff,
                    tooltip: '与当前分支对比',
                    onPressed: widget.onCompare!,
                  ),
                if (widget.onMerge != null)
                  _SectionIconAction(
                    icon: LucideIcons.gitMerge,
                    tooltip: '快进合并到当前分支',
                    onPressed: widget.onMerge!,
                  ),
                if (widget.onDelete != null)
                  _SectionIconAction(
                    icon: LucideIcons.trash2,
                    tooltip: '安全删除分支',
                    onPressed: widget.onDelete!,
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({required this.icon, required this.count});

  final IconData icon;
  final int count;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 10, color: palette.textSecondary),
        const SizedBox(width: 1),
        Text(
          '$count',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: palette.textSecondary,
          ),
        ),
      ],
    );
  }
}
