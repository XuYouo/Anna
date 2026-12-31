import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/settings_ui.dart';

import 'workspace_git.dart';
import 'workspace_git_graph.dart';
import 'workspace_review_view.dart';

import 'package:ui/desktop/shell/desktop_detail.dart';

typedef WorkspaceMutationGuard = Future<void> Function(
  String path, {
  required bool removing,
});

enum _Section {
  branches('分支'),
  trees('工作树'),
  remotes('同步'),
  history('历史'),
  stashes('储藏');

  const _Section(this.title);
  final String title;
}

class WorkspaceRepositoryPage extends StatefulWidget {
  const WorkspaceRepositoryPage({
    super.key,
    required this.git,
    this.guard,
    this.canOpen = false,
    this.onComment,
    this.onChanged,
    this.showWorktrees = false,
  });
  final WorkspaceGit git;
  final bool canOpen;
  final ValueChanged<String>? onComment;
  final bool showWorktrees;
  final WorkspaceMutationGuard? guard;
  final VoidCallback? onChanged;

  @override
  State<WorkspaceRepositoryPage> createState() =>
      _WorkspaceRepositoryPageState();
}

class _WorkspaceRepositoryPageState extends State<WorkspaceRepositoryPage> {
  late _Section _section = widget.showWorktrees
      ? _Section.trees
      : _Section.branches;
  WorkspaceGit get git => widget.git;
  bool _busy = false;
  String? _error;
  String? _notice;
  WorkspaceGitStatus? _status;
  List<WorkspaceBranch> _branches = [];
  List<WorkspaceWorktree> _worktrees = [];
  List<String> _remotes = [];
  List<WorkspaceGraphCommit> _graphCommits = [];
  bool _hasMoreGraph = false;
  List<WorkspaceRevision> _stashes = [];
  int _graphLimit = _pageSize;
  WorkspaceComparison? _comparison;
  String? _comparisonInitialPath;
  static const _pageSize = 50;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _refresh() async {
    final status = await git.status();
    final (branches, trees, remotes) = await (
      git.branches(),
      git.worktrees(),
      git.remotes(),
    ).wait;
    _status = status;
    _branches = branches;
    _worktrees = trees;
    _remotes = remotes;
    if (_section == _Section.history) {
      if (status.noCommitsYet) {
        _graphCommits = [];
        _hasMoreGraph = false;
      } else {
        final raw = await git.commitGraph(
          allBranches: true,
          limit: _graphLimit + 1,
        );
        _hasMoreGraph = raw.length > _graphLimit;
        _graphCommits = raw.take(_graphLimit).toList(growable: false);
      }
    } else if (_section == _Section.stashes) {
      _stashes = await git.revisions(stash: true);
    }
  }

  Future<void> _run({
    Future<void> Function()? action,
    String? notice,
    bool changesFiles = false,
    String? removing,
  }) async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      if (changesFiles || removing != null) {
        await widget.guard?.call(
          removing ?? git.cwd,
          removing: removing != null,
        );
      }
      if (!mounted) return;
      await action?.call();
      if (mounted) _notice = notice;
    } catch (e) {
      _error = workbenchError(e);
    } finally {
      if (changesFiles) widget.onChanged?.call();
      if (mounted) {
        try {
          await _refresh();
        } catch (e) {
          _error ??= workbenchError(e);
        }
      }
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  Future<void> _create({
    required bool tree,
    WorkspaceBranch? from,
    String? baseCommit,
    String? baseLabel,
  }) async {
    final name = await editWorkbenchText(
      context,
      title: tree ? '新建工作树' : '新建并切换分支',
      hint: '新分支名称 · 基于 ${baseLabel ?? from?.name ?? _status?.branch ?? 'HEAD'}',
      action: '创建',
    );
    if (name == null || name.isEmpty || !mounted) return;
    final base = baseCommit ?? from?.commit ?? 'HEAD';
    if (!tree) {
      await _run(
        action: () => git.createBranch(name, base: base),
        changesFiles: true,
        notice: '已切换到 $name',
      );
      return;
    }
    WorkspaceWorktree? created;
    await _run(
      action: () async {
        created = await git.addWorktree(name, base: base);
      },
      notice: '已创建 $name',
    );
    if (mounted && created != null) {
      setState(() {
        _section = _Section.trees;
      });
      if (widget.canOpen &&
          await confirmWorkbenchAction(
            context,
            title: '在工作树中新建会话？',
            message: '${created!.path}\n\n工作树仅包含已提交的文件。',
            action: '新建会话',
          ) &&
          mounted) {
        Navigator.of(context).pop(created);
      }
    }
  }

  Future<void> _switch(WorkspaceBranch b) async {
    String? local;
    if (b.remote) {
      local = await editWorkbenchText(
        context,
        title: '跟踪 ${b.name}',
        hint: '本地分支名称',
        initial: b.name.split('/').skip(1).join('/'),
        action: '切换',
      );
      if (local == null || local.isEmpty) return;
    } else if (!await confirmWorkbenchAction(
      context,
      title: '切换到 ${b.name}？',
      message: '同一目录的所有会话都将使用该分支，未提交的改动可能随之带入。',
      action: '切换',
    )) {
      return;
    }
    await _run(
      action: () => git.switchBranch(b, local: local),
      changesFiles: true,
      notice: '已切换分支',
    );
  }

  Future<void> _merge(WorkspaceBranch b) async {
    final branch = _status?.branch;
    if (branch == null) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '合并到 $branch？',
      message: '从 ${b.name} 快进合并。如果提交已分叉，操作将停止。',
      action: '合并',
    )) {
      return;
    }
    await _run(
      action: () => git.fastForward(branch, b),
      changesFiles: true,
      notice: '已合并 ${b.name}',
    );
  }

  Future<void> _remove(WorkspaceWorktree tree) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '移除工作树？',
      message: '${tree.path}\n\n这将删除该目录，保留分支与会话历史。仅可移除干净且未使用的附加工作树。',
      action: '移除',
      destructive: true,
    )) {
      return;
    }
    await _run(
      action: () => git.removeWorktree(tree),
      removing: tree.path,
      notice: '工作树已移除，分支已保留',
    );
  }

  Future<void> _push(String remote) async {
    final branch = _status?.branch;
    if (branch == null) return;
    final track = _status?.upstream == null;
    if (!await confirmWorkbenchAction(
      context,
      title: '推送 $branch？',
      message:
          '将本地分支 $branch 推送到 $remote/$branch。${track ? '推送成功后将设置跟踪关系。' : ''}',
      action: '推送',
    )) {
      return;
    }
    await _run(
      action: () => git.push(remote, branch, setUpstream: track),
      notice: '已推送至 $remote/$branch',
    );
  }

  Future<void> _pull() async {
    final branch = _status?.branch;
    if (branch == null) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '更新分支 $branch？',
      message: '拉取 ${_status?.upstream}，仅执行快进合并。',
      action: '拉取',
    )) {
      return;
    }
    await _run(
      action: () => git.pull(branch),
      notice: '已更新 $branch',
      changesFiles: true,
    );
  }

  Future<void> _addRemote() async {
    final name = await editWorkbenchText(
      context,
      title: '远端名称',
      initial: _remotes.isEmpty ? 'origin' : '',
      action: '下一步',
    );
    if (!mounted || name == null || name.isEmpty) return;
    final url = await editWorkbenchText(
      context,
      title: '添加远端 $name',
      hint: 'HTTPS、SSH 地址或本地路径',
      action: '添加',
    );
    if (url != null && url.isNotEmpty) {
      await _run(action: () => git.addRemote(name, url), notice: '已添加 $name');
    }
  }

  Future<void> _saveStash() async {
    final name = await editWorkbenchText(
      context,
      title: '储藏改动并清理工作区',
      hint: '备注（可选），包含未跟踪文件',
      action: '储藏',
    );
    if (name == null) return;
    await _run(
      action: () => git.saveStash(name),
      notice: '已储藏当前改动',
      changesFiles: true,
    );
  }

  Future<void> _applyStash(WorkspaceRevision saved) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '应用 ${saved.label}？',
      message: '${saved.subject}\n\n改动将应用到当前工作区，可能需要处理合并冲突。原储藏会保留。',
      action: '应用',
    )) {
      return;
    }
    await _run(
      action: () => git.applyStash(saved),
      notice: '已应用并保留原储藏',
      changesFiles: true,
    );
  }

  Future<void> _showCommit(
    WorkspaceRevision revision, {
    String? initialPath,
  }) async {
    await _run(
      action: () async {
        _comparison = await git.compareCommit(revision);
        _comparisonInitialPath = initialPath;
      },
    );
  }

  Future<void> _compare(WorkspaceBranch branch) async {
    await _run(
      action: () async {
        _comparison = await git.compareTo(branch);
        _comparisonInitialPath = null;
      },
    );
  }

  Widget _action(
    IconData icon,
    String title,
    VoidCallback onTap, {
    String? detail,
    Widget? trailing,
  }) => OmniSettingsTile(
    title: title,
    icon: icon,
    subtitle: detail,
    onTap: onTap,
    trailing: trailing,
    translateText: false,
    padding: const EdgeInsets.fromLTRB(6, 11, 6, 11),
  );
  Widget _icon(IconData icon, String tooltip, VoidCallback onTap) => IconButton(
    tooltip: tooltip,
    visualDensity: VisualDensity.compact,
    onPressed: onTap,
    icon: Icon(icon, size: 16),
  );
  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );

  List<Widget> _rows(WorkspaceGitStatus status) {
    switch (_section) {
      case _Section.branches:
        return [
          if (!status.noCommitsYet)
            _action(
              LucideIcons.gitBranchPlus,
              '新建分支',
              () => _create(tree: false),
            ),
          if (status.noCommitsYet) _hint('完成首次提交后即可管理分支。'),
          for (final b in _branches)
            _action(
              b.current
                  ? LucideIcons.check
                  : b.remote
                  ? LucideIcons.cloud
                  : LucideIcons.gitBranch,
              b.name,
              b.current
                  ? () => _create(tree: false, from: b)
                  : () => _switch(b),
              detail: [
                if (b.current) '当前',
                if (b.upstream.isNotEmpty) b.upstream,
                b.subject,
              ].join(' · '),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!b.current)
                    _icon(LucideIcons.gitCompare, '与当前分支对比', () => _compare(b)),
                  if (!b.current && status.branch != null)
                    _icon(LucideIcons.gitMerge, '快进合并到当前分支', () => _merge(b)),
                  _icon(
                    LucideIcons.gitFork,
                    '基于此分支创建工作树',
                    () => _create(tree: true, from: b),
                  ),
                ],
              ),
            ),
        ];
      case _Section.trees:
        return [
          if (!status.noCommitsYet)
            _action(
              LucideIcons.gitFork,
              '新建工作树',
              () => _create(tree: true),
              detail: '从当前提交创建独立分支，不包含未提交的改动',
            ),
          for (final tree in _worktrees)
            OmniSettingsTile(
              icon: tree.current ? LucideIcons.check : LucideIcons.folderGit2,
              translateText: false,
              title: [
                tree.branch ?? '游离 HEAD',
                if (tree.primary) '主工作树',
                if (tree.current) '当前',
                if (tree.locked) '已锁定',
                if (tree.prunable) '目录已移除',
              ].join(' · '),
              subtitle: tree.path,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              onTap: widget.canOpen && !tree.bare && !tree.prunable
                  ? () => Navigator.pop(context, tree)
                  : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.canOpen && !tree.bare && !tree.prunable)
                    _icon(
                      LucideIcons.messageSquarePlus,
                      '在此工作树新建会话',
                      () => Navigator.pop(context, tree),
                    ),
                  if (tree.removable)
                    _icon(LucideIcons.trash2, '移除干净的工作树', () => _remove(tree)),
                ],
              ),
            ),
        ];
      case _Section.remotes:
        return [
          _action(LucideIcons.plus, '添加远端', _addRemote),
          if (status.upstream != null && status.branch != null)
            _action(
              LucideIcons.arrowDownToLine,
              '拉取 ${status.upstream}',
              _pull,
              detail: '仅快进 · 领先 ${status.ahead} · 落后 ${status.behind}',
            ),
          for (final remote in _remotes)
            _action(
              LucideIcons.cloud,
              remote,
              () =>
                  _run(action: () => git.fetch(remote), notice: '已获取 $remote'),
              detail: '获取并清理过时的远端引用',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _icon(
                    LucideIcons.refreshCw,
                    '获取 $remote',
                    () => _run(
                      action: () => git.fetch(remote),
                      notice: '已获取 $remote',
                    ),
                  ),
                  if (status.branch != null && !status.noCommitsYet)
                    _icon(
                      LucideIcons.arrowUpFromLine,
                      '推送到 $remote/${status.branch}',
                      () => _push(remote),
                    ),
                ],
              ),
            ),
          if (_remotes.isEmpty) _hint('尚未配置远端。添加后可获取分支或推送当前分支。'),
        ];
      case _Section.history:
        return [
          WorkspaceCommitGraphView(
            git: git,
            commits: _graphCommits,
            uncommittedCount: status.entries.length,
            hasMore: _hasMoreGraph,
            onLoadMore: () {
              _graphLimit += _pageSize;
              _run();
            },
            onInspectCommit: (commit) => _showCommit(commit.toRevision()),
            onOpenCommitFile: (comparison, path) => setState(() {
              _comparison = comparison;
              _comparisonInitialPath = path;
            }),
            onCreateBranchFromCommit: (commit) => _create(
              tree: false,
              baseCommit: commit.id,
              baseLabel: commit.shortId,
            ),
          ),
        ];
      case _Section.stashes:
        final rows = _stashes;
        return [
          if (status.entries.isNotEmpty && !status.noCommitsYet)
            _action(
              LucideIcons.archive,
              '储藏当前改动',
              _saveStash,
              detail: '包含已暂存、未暂存和未跟踪文件',
            ),
          if (rows.isEmpty) _hint('没有储藏记录'),
          for (final r in rows)
            _action(
              LucideIcons.archive,
              r.subject,
              () => _showCommit(r),
              detail: '${r.label} · ${r.author} · ${r.when}',
              trailing: _icon(
                LucideIcons.archiveRestore,
                '应用并保留储藏',
                () => _applyStash(r),
              ),
            ),
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final comparison = _comparison;
    if (comparison != null) {
      return Scaffold(
        body: WorkspaceReviewView(
          git: git,
          comparison: comparison,
          initialPath: _comparisonInitialPath,
          onBack: () => setState(() {
            _comparison = null;
            _comparisonInitialPath = null;
          }),
          onComment: widget.onComment,
        ),
      );
    }
    return Scaffold(
      body: DesktopDetailPane(
        title: 'Git 与工作树',
        insetTrafficLights: true,
        leading: DesktopBackButton(
          label: '返回会话',
          onTap: () => Navigator.pop(context),
        ),
        actions: [
          IconButton(
            tooltip: '刷新状态',
            icon: const Icon(LucideIcons.refreshCw, size: 16),
            onPressed: _busy ? null : () => _run(),
          ),
        ],
        subtitle: status == null
            ? git.cwd
            : '${status.branch ?? '游离 HEAD'} · ${git.cwd}',
        busy: _busy,
        error: _error,
        child: AbsorbPointer(
          absorbing: _busy,
          child: Column(
            children: [
              OmniSegmentedSlider<_Section>(
                value: _section,
                options: [
                  for (final s in _Section.values)
                    OmniSegmentedOption(value: s, label: s.title),
                ],
                onChanged: (next) {
                  setState(() {
                    _section = next;
                    _graphLimit = _pageSize;
                  });
                  _run();
                },
              ),
              if (_notice != null) _hint(_notice!),
              Expanded(
                child: ListView(
                  key: ValueKey(_section),
                  children: [
                    if (status != null) ..._rows(status),
                    if (_error != null)
                      _action(LucideIcons.refreshCw, '刷新状态', () => _run()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
